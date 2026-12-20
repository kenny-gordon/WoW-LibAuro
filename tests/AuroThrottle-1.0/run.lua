-- Offline tests for AuroThrottle-1.0. Usage (from the LibAuro folder): lua tests/AuroThrottle-1.0/run.lua
local here = (arg and arg[0] or ""):match("^(.-)run%.lua$") or ""
local H = dofile(here .. "../harness.lua")
local root = H.root()
local suite = H.suite("AuroThrottle-1.0")
local test, eq = suite.test, H.eq
local FILES = {"AuroThrottle-1.0/AuroThrottle-1.0.lua"}

local function setup()
    local world = H.world(root)
    local client = world:client("Alice", FILES)
    return world, client, client.env.LibStub("AuroThrottle-1.0")
end

test("callbacks are asynchronous and report success", function()
    local world, client, T = setup()
    local results = {}
    local handle = assert(T:Send("Pfx", "hello", "GUILD", nil, {onResult = function(ok, info)
        results[#results + 1] = {ok = ok, info = info}
    end}))
    assert(type(handle) == "string")
    eq(#results, 0, "no callback inside Send")
    world:step(); world:step()
    eq(#results, 1, "one callback")
    assert(results[1].ok and results[1].info.attempts == 1)
    eq(#client.sent, 1, "native sends")
    eq(client.sent[1].text, "hello")
end)

test("arguments are validated", function()
    local _, _, T = setup()
    local function rejected(...)
        local handle, failure = T:Send(...)
        return handle == nil and failure.code == "E_ARGUMENT"
    end
    assert(rejected("Pfx", "a\0b", "GUILD"), "NUL")
    assert(rejected("Pfx", string.rep("x", 256), "GUILD"), "too long")
    assert(rejected("Pfx", "x", "SAY"), "unknown channel")
    assert(rejected("Pfx", "x", "WHISPER"), "whisper needs a target")
    assert(rejected("Pfx", "x", "GUILD", "Bob"), "group channels take no target")
    assert(rejected("Pfx", "x", "CHANNEL", "general"), "channel target is a number")
    assert(rejected("Pfx", "x", "GUILD", nil, {priority = "URGENT"}), "priority")
    assert(rejected("much-too-long-prefix", "x", "GUILD"), "prefix length")
    assert(T:Send("Pfx", string.rep("x", 255), "GUILD"), "255 bytes fit")
    assert(T:Send("Pfx", "x", "CHANNEL", 5), "numbered channel")
end)

test("bandwidth follows the bucket after the burst", function()
    local world, client, T = setup()
    local text = string.rep("x", 255)
    -- Whispers outside instances skip the per-prefix allowance, so only
    -- bandwidth limits them.
    for _ = 1, 100 do assert(T:Send("Pfx", text, "WHISPER", "Bob", {priority = "BULK"})) end
    world:step(0.01)
    local burst = #client.sent
    eq(burst, math.floor(4000 / 295), "burst sends")
    local before = #client.sent
    world:run(10, 0.1)
    local rate = (#client.sent - before) / 10
    assert(rate > 2.4 and rate < 2.9, "sustained rate near 800/295 per second, got " .. rate)
end)

test("bulk traffic is not starved by alerts", function()
    local world, client, T = setup()
    local text = string.rep("x", 200)
    for _ = 1, 200 do T:Send("Alert", text, "WHISPER", "Bob", {priority = "ALERT"}) end
    for _ = 1, 20 do T:Send("Bulk", text, "WHISPER", "Bob", {priority = "BULK"}) end
    world:run(30, 0.1)
    local bulk, alert = 0, 0
    for _, packet in ipairs(client.sent) do
        if packet.prefix == "Bulk" then bulk = bulk + 1 else alert = alert + 1 end
    end
    assert(bulk >= 10, "bulk got " .. bulk .. " of " .. (bulk + alert))
    assert(alert > bulk * 3, "alert keeps the larger share")
end)

test("prefixes in one priority take turns", function()
    local world, client, T = setup()
    for i = 1, 10 do T:Send("Busy", "busy" .. i, "GUILD") end
    T:Send("Quiet", "quiet", "GUILD")
    world:step()
    local position
    for i, packet in ipairs(client.sent) do if packet.prefix == "Quiet" then position = i end end
    assert(position and position <= 2, "quiet prefix sent at position " .. tostring(position))
    local busy = {}
    for _, packet in ipairs(client.sent) do if packet.prefix == "Busy" then busy[#busy + 1] = packet.text end end
    for i = 1, #busy do eq(busy[i], "busy" .. i, "order within a prefix") end
end)

test("client throttling backs off, retries and eventually fails", function()
    local world, client, T = setup()
    local throttle = 2
    client.nativeResult = function()
        if throttle > 0 then throttle = throttle - 1; return 3 end
    end
    local result
    T:Send("Pfx", "retry", "GUILD", nil, {onResult = function(ok, info) result = {ok = ok, info = info} end})
    world:step()
    eq(#client.sent, 0, "first attempt throttled")
    world:run(0.5)
    eq(#client.sent, 0, "paused for the backoff")
    world:run(4)
    eq(#client.sent, 1, "retried after backoff")
    world:step()
    assert(result.ok and result.info.attempts == 3)

    client.nativeResult = function() return 3 end
    local failure
    T:Send("Pfx", "never", "GUILD", nil, {onResult = function(ok, info) failure = not ok and info end})
    world:run(200, 0.25)
    assert(failure and failure.code == "E_THROTTLED" and failure.retryable)
end)

test("throttling one prefix does not pause others", function()
    local world, client, T = setup()
    client.nativeResult = function(prefix) if prefix == "Slow" then return 3 end end
    T:Send("Slow", "a", "GUILD")
    T:Send("Fast", "b", "GUILD")
    world:step(); world:step()
    eq(#client.sent, 1)
    eq(client.sent[1].prefix, "Fast")
end)

test("native failures are reported, not retried", function()
    local world, client, T = setup()
    client.nativeResult = function() return 9 end
    local failure
    T:Send("Pfx", "x", "GUILD", nil, {onResult = function(ok, info) failure = info end})
    world:step(); world:step()
    eq(failure.code, "E_NATIVE_SEND")
    client.nativeResult = function() error("boom") end
    T:Send("Pfx", "y", "GUILD", nil, {onResult = function(ok, info) failure = info end})
    world:step(); world:step()
    assert(failure.code == "E_NATIVE_SEND" and failure.message:find("boom"))
    client.nativeResult = nil
    client.env.C_ChatInfo.SendAddonMessage = function() return false end
    T:Send("Pfx", "z", "GUILD", nil, {onResult = function(ok, info) failure = info end})
    world:step(); world:step()
    eq(failure.code, "E_NATIVE_SEND", "older clients returning false")
    local ok
    client.env.C_ChatInfo.SendAddonMessage = function() end
    T:Send("Pfx", "w", "GUILD", nil, {onResult = function(value) ok = value end})
    world:step(); world:step()
    eq(ok, true, "older clients returning nothing")
end)

test("cancel retracts queued messages exactly once", function()
    local world, client, T = setup()
    local results = {}
    local text = string.rep("x", 255)
    for _ = 1, 20 do T:Send("Pfx", text, "GUILD") end
    local handle = T:Send("Pfx", "late", "GUILD", nil, {onResult = function(ok, info) results[#results + 1] = info end})
    assert(T:Cancel(handle))
    local again, failure = T:Cancel(handle)
    assert(not again and failure.code == "E_NOT_FOUND")
    world:run(20)
    eq(#results, 1)
    eq(results[1].code, "E_CANCELLED")
    for _, packet in ipairs(client.sent) do assert(packet.text ~= "late") end
end)

test("deadlines expire queued messages", function()
    local world, _, T = setup()
    local text = string.rep("x", 255)
    for _ = 1, 40 do T:Send("Pfx", text, "GUILD") end
    local failure
    T:Send("Pfx", "late", "GUILD", nil, {deadline = world.now + 2, onResult = function(ok, info) failure = info end})
    world:run(5)
    eq(failure and failure.code, "E_TIMEOUT")
end)

test("queue limits are enforced per prefix and overall", function()
    local _, _, T = setup()
    for _ = 1, 256 do assert(T:Send("Pfx", "x", "GUILD")) end
    local handle, failure = T:Send("Pfx", "x", "GUILD")
    assert(not handle and failure.code == "E_QUEUE_FULL" and failure.retryable)
    assert(T:Send("Other", "x", "GUILD"), "another prefix still has room")
    assert(T:Send("Pfx", "x", "GUILD", nil, {priority = "BULK"}), "lanes are per priority")
    eq(T:GetStats().queued, 258)
end)

test("an upgraded copy keeps the queue", function()
    local world, client, T = setup()
    local text = string.rep("x", 255)
    local done = 0
    for _ = 1, 30 do T:Send("Pfx", text, "GUILD", nil, {onResult = function() done = done + 1 end}) end
    world:step()
    local f = assert(io.open(root .. FILES[1], "rb"))
    local source = f:read("*a"); f:close()
    local upgraded = source:gsub('"AuroThrottle%-1%.0", 1', '"AuroThrottle-1.0", 2', 1)
    assert(upgraded ~= source, "the upgrade test must load a newer MINOR")
    local chunk = setfenv and loadstring(upgraded) or load(upgraded, "upgrade", "t", client.env)
    if setfenv then setfenv(chunk, client.env) end
    chunk()
    assert(client.env.LibStub("AuroThrottle-1.0") == T)
    world:run(30)
    eq(done, 30, "every message settles once after the upgrade")
    local before = T:GetStats().foreign
    client.env.C_ChatInfo.SendAddonMessage("Ace", "x", "GUILD")
    eq(T:GetStats().foreign - before, 3 + 1 + 40, "hooks are installed once")
end)

test("group traffic follows the per-prefix allowance", function()
    local world, client, T = setup()
    for i = 1, 40 do assert(T:Send("Pfx", "g" .. i, "GUILD")) end
    for i = 1, 5 do assert(T:Send("Other", "o" .. i, "GUILD")) end
    world:step()
    local function count(prefix)
        local n = 0
        for _, p in ipairs(client.sent) do if p.prefix == prefix then n = n + 1 end end
        return n
    end
    eq(count("Pfx"), 10, "ten up front")
    eq(count("Other"), 5, "allowances are per prefix")
    world:run(10)
    local sent = count("Pfx")
    assert(sent >= 19 and sent <= 21, "about one per second afterwards, got " .. sent)
end)

test("whispers are exempt outside instances only", function()
    local world, client, T = setup()
    for i = 1, 20 do assert(T:Send("Pfx", "w" .. i, "WHISPER", "Bob")) end
    world:step()
    eq(#client.sent, 16, "only the per-tick cap applies")
    client.inInstance = true
    for i = 1, 20 do assert(T:Send("Pfy", "w" .. i, "WHISPER", "Bob")) end
    world:run(1)
    local inside = 0
    for _, p in ipairs(client.sent) do if p.prefix == "Pfy" then inside = inside + 1 end end
    assert(inside >= 10 and inside <= 11, "inside an instance the allowance applies, got " .. inside)
end)

test("send results map to specific errors", function()
    local world, client, T = setup()
    local cases = {[12] = {"E_OFFLINE", false}, [5] = {"E_ARGUMENT", false}, [10] = {"E_ARGUMENT", false},
        [1] = {"E_UNAVAILABLE", false}, [9] = {"E_NATIVE_SEND", false}}
    for result, expected in pairs(cases) do
        client.nativeResult = function() return result end
        local failure
        assert(T:Send("P" .. result, "x", "WHISPER", "Bob", {onResult = function(_, info) failure = info end}))
        world:step(); world:step()
        eq(failure.code, expected[1], "result " .. result)
        eq(failure.retryable, expected[2])
        eq(failure.nativeResult, result, "raw result attached")
    end
end)

test("a lockdown result pauses sending and keeps the message first", function()
    local world, client, T = setup()
    local locked = true
    client.nativeResult = function() if locked then return 11 end end
    local order = {}
    for i = 1, 3 do
        assert(T:Send("Pfx", "m" .. i, "GUILD", nil, {onResult = function(ok) order[#order + 1] = ok and i end}))
    end
    world:step()
    eq(#client.sent, 0)
    eq(T:IsLocked(), true)
    world:run(3)
    eq(#client.sent, 0, "no sends while locked")
    locked = false
    world:run(4)
    eq(#client.sent, 3, "resumes after the probe interval")
    eq(client.sent[1].text, "m1", "nothing was skipped or reordered")
    world:step()
    eq(#order, 3)
end)

test("restriction events pause and resume immediately", function()
    local world, client, T = setup()
    world:fire(client, "ADDON_RESTRICTION_STATE_CHANGED", 5, 2)
    assert(T:Send("Pfx", "held", "GUILD"))
    world:run(10)
    eq(#client.sent, 0)
    world:fire(client, "ADDON_RESTRICTION_STATE_CHANGED", 1, 0)
    world:run(1)
    eq(#client.sent, 0, "other restriction types do not end a chat lockdown")
    world:fire(client, "ADDON_RESTRICTION_STATE_CHANGED", 5, 0)
    world:step()
    eq(#client.sent, 1)
    client.lockdown = true
    assert(T:Send("Pfx", "queried", "GUILD"))
    world:run(1)
    eq(#client.sent, 1, "the lockdown query also pauses")
    client.lockdown = false
    world:step()
    eq(#client.sent, 2)
end)

test("a deadline passing during lockdown reports E_LOCKDOWN", function()
    local world, client, T = setup()
    client.lockdown = true
    local failure
    assert(T:Send("Pfx", "x", "GUILD", nil, {deadline = world.now + 2, onResult = function(_, info) failure = info end}))
    world:run(4)
    eq(failure and failure.code, "E_LOCKDOWN")
    eq(failure.retryable, true)
end)

test("restricted accounts are refused up front", function()
    local _, client, T = setup()
    client.trial = true
    local handle, failure = T:Send("Pfx", "x", "GUILD")
    assert(not handle and failure.code == "E_UNAVAILABLE")
    client.interface = 11509
    assert(T:Send("Pfx", "x", "GUILD"), "Classic Era trials are not reported as restricted")
end)

test("other addons' sends use up the shared budget", function()
    local world, client, T = setup()
    local native = client.env.C_ChatInfo.SendAddonMessage
    for _ = 1, 20 do native("Ace", string.rep("x", 255), "WHISPER", "Bob") end
    eq(T:GetStats().foreign, 20 * (3 + 255 + 40), "counted with ChatThrottleLib's formula")
    assert(T:Send("Pfx", "mine", "WHISPER", "Bob"))
    world:run(1)
    local mine = 0
    for _, p in ipairs(client.sent) do if p.prefix == "Pfx" then mine = mine + 1 end end
    eq(mine, 0, "held back while the budget is overdrawn")
    world:run(3)
    mine = 0
    for _, p in ipairs(client.sent) do if p.prefix == "Pfx" then mine = mine + 1 end end
    eq(mine, 1, "sent once the budget refills")
end)

test("own sends are not counted twice and chat messages count", function()
    local world, client, T = setup()
    for i = 1, 5 do assert(T:Send("Pfx", "m" .. i, "WHISPER", "Bob")) end
    world:run(1)
    eq(#client.sent, 5)
    eq(T:GetStats().foreign, 0, "the library's own sends are not foreign")
    client.env.SendChatMessage("hello raid", "RAID")
    eq(T:GetStats().foreign, 10 + 40)
    eq(client.chat, 1, "the original function still ran")
end)

-- Wrath: Titan Reforged (38002). Its API set is unconfirmed, so it is tested in
-- two shapes: C_ChatInfo without the newer functions, and the pre-8.0 globals only.
local TITAN = {{name = "Titan", options = {}}, {name = "Titan (globals only)", options = {globalsOnly = true}}}

for _, shape in ipairs(TITAN) do
    test(shape.name .. ": loads, sends and degrades without the newer APIs", function()
        local world = H.world(root)
        local client = world:client("Alice", FILES, H.titan(shape.options))
        local T = assert(client.env.LibStub("AuroThrottle-1.0"), "loaded")
        eq(T:IsLocked(), false, "never locked without the lockdown query or event")
        client.trial = true
        eq(T:IsRestrictedAccount(), false, "trial gating does not apply to 38002")
        client.trial = false
        local done = 0
        for i = 1, 3 do
            assert(T:Send("Pfx", "m" .. i, "GUILD", nil, {onResult = function(ok) if ok then done = done + 1 end end}))
        end
        world:run(1)
        eq(#client.sent, 3, "sent through the available send function")
        eq(done, 3, "results reported")
        eq(T:GetStats().foreign, 0, "own sends are not foreign")
        local send = shape.options.globalsOnly and client.env.SendAddonMessage or client.env.C_ChatInfo.SendAddonMessage
        send("Ace", "x", "GUILD")
        eq(T:GetStats().foreign, 3 + 1 + 40, "other addons' sends are hooked")
        client.env.SendChatMessage("hi", "RAID")
        eq(T:GetStats().foreign, (3 + 1 + 40) + (2 + 40), "chat sends are hooked; missing functions are skipped")
    end)
end

test("Titan: a lockdown result is still detected without the enums", function()
    local world = H.world(root)
    local client = world:client("Alice", FILES, H.titan())
    local T = client.env.LibStub("AuroThrottle-1.0")
    local locked = true
    client.nativeResult = function() if locked then return 11 end end
    assert(T:Send("Pfx", "m", "GUILD"))
    world:step()
    eq(T:IsLocked(), true, "result 11 starts the probe")
    locked = false
    world:run(6)
    eq(#client.sent, 1, "sent after the probe")
    eq(T:IsLocked(), false)
end)


test("an error in the hook never reaches the other addon's call", function()
    local world, client, T = setup()
    local reported = {}
    world.errorHandler = function(e) reported[#reported + 1] = e end
    T._Foreign = function() error("broken accounting") end
    local ok = pcall(client.env.C_ChatInfo.SendAddonMessage, "Ace", "x", "GUILD")
    assert(ok, "the other addon's call completes")
    ok = pcall(client.env.SendChatMessage, "hi", "RAID")
    assert(ok, "chat sends complete too")
    eq(#reported, 2, "each error goes to the error handler")
    eq(#client.sent, 1, "the original send still ran")
end)

test("secret values are refused or charged in full, never raised", function()
    local world, client, T = setup()
    local s = H.secrets(client.env)
    local function rejected(...)
        local ok, handle, failure = pcall(T.Send, T, ...)
        assert(ok, "no raw error: " .. tostring(handle))
        return handle == nil and failure.code == "E_ARGUMENT"
    end
    assert(rejected(s.text, "x", "GUILD"), "secret prefix")
    assert(rejected("Pfx", s.text, "GUILD"), "secret text")
    assert(rejected("Pfx", "x", s.text), "secret channel")
    assert(rejected("Pfx", "x", "WHISPER", s.text), "secret target")
    assert(rejected("Pfx", "x", "CHANNEL", s.number), "secret channel number")
    assert(rejected("Pfx", "x", "GUILD", nil, {deadline = s.number}), "secret deadline")
    assert(rejected("Pfx", "x", "GUILD", nil, {priority = s.text}), "secret priority")
    local ok = pcall(client.env.SendChatMessage, s.text, "RAID")
    assert(ok, "secret text in another addon's send does not raise")
    eq(T:GetStats().foreign, 16 + 255 + 40, "charged as the largest possible message")
end)

test("an upgrade refills the same limits table", function()
    local _, client, T = setup()
    local limits = T.limits
    limits.stale = true
    H.upgrade(client.env, root .. FILES[1], "AuroThrottle-1.0")
    assert(client.env.LibStub("AuroThrottle-1.0") == T, "same library table")
    assert(T.limits == limits, "same limits table")
    eq(limits.stale, nil, "stale fields are removed")
    eq(limits.cps, 800, "values are refilled")
end)

suite.finish()
