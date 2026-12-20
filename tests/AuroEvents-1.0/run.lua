-- Offline tests for AuroEvents-1.0. Usage (from the LibAuro folder): lua tests/AuroEvents-1.0/run.lua
-- Needs the sibling AuroThrottle-1.0, AuroComm-1.0 and AuroCodec-1.0 folders.
local here = (arg and arg[0] or ""):match("^(.-)run%.lua$") or ""
local H = dofile(here .. "../harness.lua")
local root = H.root()
local suite = H.suite("AuroEvents-1.0")
local test, eq = suite.test, H.eq
local FILES = {"AuroThrottle-1.0/AuroThrottle-1.0.lua", "AuroComm-1.0/AuroComm-1.0.lua",
    "AuroCodec-1.0/AuroCodec-1.0.lua", "AuroEvents-1.0/AuroEvents-1.0.lua"}
local LIBSTUB = "LibStub/LibStub.lua"

local function member(world, name, authorize, profile)
    local client = world:client(name, FILES, profile)
    local Events = client.env.LibStub("AuroEvents-1.0")
    local result = {client = client, errors = {}, received = {}}
    result.bus = assert(Events:Register("Raid", {
        protocol = 1,
        authorize = authorize or function() return true end,
        onError = function(failure, ctx) result.errors[#result.errors + 1] = {failure = failure, ctx = ctx} end,
    }))
    return result
end

local function pair(definition)
    local world = H.world(root, LIBSTUB)
    local alice, bob = member(world, "Alice"), member(world, "Bob")
    for _, m in ipairs({alice, bob}) do
        assert(m.bus:Define("cooldown", definition or {}))
        m.bus:On("cooldown", function(value, ctx) m.received[#m.received + 1] = {value = value, ctx = ctx} end)
    end
    return world, alice, bob
end

local GUILD = {channel = "GUILD"}

test("published events reach subscribers", function()
    local world, alice, bob = pair()
    assert(alice.bus:Publish("cooldown", {spell = 31884, remaining = 120.5}, GUILD))
    assert(world:runUntil(function() return #bob.received == 1 end, 5))
    local entry = bob.received[1]
    eq(entry.value.spell, 31884); eq(entry.value.remaining, 120.5)
    eq(entry.ctx.event, "cooldown"); eq(entry.ctx.peer, "Alice")
    eq(#alice.received, 0, "no echo to the sender")
end)

test("OFFICER and INSTANCE_CHAT event routes send and receive", function()
    for _, channel in ipairs({"OFFICER", "INSTANCE_CHAT"}) do
        local world, alice, bob = pair()
        assert(alice.bus:Publish("cooldown", {channel = channel}, {channel = channel}))
        assert(world:runUntil(function() return #bob.received == 1 end, 5))
        eq(bob.received[1].value.channel, channel)
        eq(bob.received[1].ctx.channel, channel)
        eq(alice.client.sent[1].channel, channel)
    end
end)

test("GROUP events go to the current group channel", function()
    local world, alice, bob = pair()
    local env = alice.client.env
    local inRaid
    env.IsInGroup = function() return inRaid ~= nil end
    env.IsInRaid = function() return inRaid end
    local ok, failure = alice.bus:Publish("cooldown", 1, {channel = "GROUP"})
    assert(not ok and failure.code == "E_ARGUMENT", "not in a group")
    inRaid = false
    assert(alice.bus:Publish("cooldown", 2, {channel = "GROUP"}))
    assert(world:runUntil(function() return #bob.received == 1 end, 5))
    eq(bob.received[1].ctx.channel, "PARTY")
    world:run(2)
    inRaid = true
    assert(alice.bus:Publish("cooldown", 3, {channel = "GROUP"}))
    assert(world:runUntil(function() return #bob.received == 2 end, 5))
    eq(bob.received[2].ctx.channel, "RAID")
end)

test("undefined events are refused when sent and ignored when received", function()
    local world, alice, bob = pair()
    local ok, failure = alice.bus:Publish("unknown", 1, GUILD)
    assert(not ok and failure.code == "E_ARGUMENT")
    assert(alice.bus:Define("newEvent"))
    assert(alice.bus:Publish("newEvent", 1, GUILD))
    world:run(2)
    eq(#bob.received, 0); eq(#bob.errors, 0, "an older peer silently ignores new events")
end)

test("rapid publishes coalesce to the latest value", function()
    local world, alice, bob = pair({interval = 1})
    assert(alice.bus:Publish("cooldown", 0, GUILD))
    local _, note = alice.bus:Publish("cooldown", 1, GUILD)
    eq(note, "coalesced", "publishes in the same frame merge")
    world:step()
    for i = 2, 11 do assert(alice.bus:Publish("cooldown", i, GUILD)) end
    world:run(0.5)
    eq(#bob.received, 1, "first value goes at once")
    eq(bob.received[1].value, 1)
    world:run(2)
    eq(#bob.received, 2, "one more after the interval")
    eq(bob.received[2].value, 11, "only the latest value")
end)

test("different keys and routes do not coalesce", function()
    local world, alice, bob = pair({interval = 5})
    assert(alice.bus:Publish("cooldown", "a", GUILD, {key = 1}))
    assert(alice.bus:Publish("cooldown", "b", GUILD, {key = 2}))
    assert(alice.bus:Publish("cooldown", "c", {channel = "WHISPER", target = "Bob"}, {key = 1}))
    world:run(2)
    eq(#bob.received, 3)
end)

test("values that do not fit one packet are refused", function()
    local _, alice = pair()
    local ok, failure = alice.bus:Publish("cooldown", string.rep("x", 300), GUILD)
    assert(not ok and failure.code == "E_OVERSIZE")
    ok, failure = alice.bus:Publish("cooldown", {fn = print}, GUILD)
    assert(not ok and failure.code == "E_UNSUPPORTED")
end)

test("validators reject bad values before handlers run", function()
    local world = H.world(root, LIBSTUB)
    local alice, bob = member(world, "Alice"), member(world, "Bob")
    assert(alice.bus:Define("cooldown"))
    assert(bob.bus:Define("cooldown", {validate = function(value) return type(value) == "number" and value >= 0 end}))
    bob.bus:On("cooldown", function(value) bob.received[#bob.received + 1] = value end)
    assert(alice.bus:Publish("cooldown", -5, GUILD))
    assert(alice.bus:Publish("cooldown", 7, GUILD, {key = "other"}))
    world:run(2)
    eq(#bob.received, 1); eq(bob.received[1], 7)
    eq(bob.errors[1].failure.code, "E_REJECTED")
end)

test("undecodable or oversized values are reported as malformed", function()
    local world = H.world(root, LIBSTUB)
    local bob = member(world, "Bob")
    assert(bob.bus:Define("cooldown", {maxItems = 4}))
    bob.bus:On("cooldown", function(value) bob.received[#bob.received + 1] = value end)
    local mallory = world:client("Mallory", {FILES[1], FILES[2], FILES[3]})
    local raw = assert(mallory.env.LibStub("AuroComm-1.0"):Register("Raid", {protocol = 1,
        authorize = function() return true end, onMessage = function() end, onError = function() end}))
    local Codec = mallory.env.LibStub("AuroCodec-1.0")
    local function send(payload) assert(raw:Send("cooldown", payload, GUILD, {onComplete = function() end})) end
    send("garbage")
    send(assert(Codec:Serialize({1, 2, 3, 4, 5})))
    send(assert(Codec:Serialize({1, 2})))
    world:run(3)
    eq(#bob.received, 1)
    eq(#bob.errors, 2)
    eq(bob.errors[1].failure.code, "E_MALFORMED"); eq(bob.errors[2].failure.code, "E_MALFORMED")
end)

test("senders beyond the burst are dropped until it refills", function()
    local world = H.world(root, LIBSTUB)
    local bob = member(world, "Bob")
    assert(bob.bus:Define("cooldown", {interval = 2, burst = 1}))
    bob.bus:On("cooldown", function(value) bob.received[#bob.received + 1] = value end)
    local mallory = world:client("Mallory", {FILES[1], FILES[2], FILES[3]})
    local raw = assert(mallory.env.LibStub("AuroComm-1.0"):Register("Raid", {protocol = 1,
        authorize = function() return true end, onMessage = function() end, onError = function() end}))
    local Codec = mallory.env.LibStub("AuroCodec-1.0")
    for i = 1, 5 do assert(raw:Send("cooldown", assert(Codec:Serialize(i)), GUILD, {onComplete = function() end})) end
    world:run(1.5)
    eq(#bob.received, 1)
    world:run(1)
    assert(raw:Send("cooldown", assert(Codec:Serialize(9)), GUILD, {onComplete = function() end}))
    world:run(1)
    eq(#bob.received, 2, "accepted again once a token refills")
end)

test("handlers can be removed and one failing handler does not stop the rest", function()
    local world, alice, bob = pair()
    local calls, caught = {}, 0
    world.errorHandler = function() caught = caught + 1 end
    bob.bus:On("cooldown", function() error("handler failure") end)
    local token = bob.bus:On("cooldown", function() calls[#calls + 1] = "removed" end)
    bob.bus:On("cooldown", function() calls[#calls + 1] = "kept" end)
    assert(bob.bus:Off(token))
    local again, failure = bob.bus:Off(token)
    assert(not again and failure.code == "E_NOT_FOUND")
    assert(alice.bus:Publish("cooldown", 1, GUILD))
    world:run(2)
    world.errorHandler = nil
    eq(caught, 1); eq(#calls, 1); eq(calls[1], "kept")
    eq(#bob.received, 1, "the original handler still ran")
end)

test("closing drops unsent events", function()
    local world, alice, bob = pair({interval = 10})
    assert(alice.bus:Publish("cooldown", 1, GUILD))
    world:run(1)
    assert(alice.bus:Publish("cooldown", 2, GUILD))
    assert(alice.bus:Close())
    world:run(15)
    eq(#bob.received, 1)
    local ok, failure = alice.bus:Publish("cooldown", 3, GUILD)
    assert(not ok and failure.code == "E_CLOSED")
end)

test("unsent events are capped", function()
    local _, alice = pair({interval = 60})
    for i = 1, 256 do assert(alice.bus:Publish("cooldown", i, GUILD, {key = i})) end
    local ok, failure = alice.bus:Publish("cooldown", 0, GUILD, {key = 999})
    assert(not ok and failure.code == "E_QUEUE_FULL" and failure.retryable)
end)

test("events are not held up by a large transfer on the same client", function()
    local world, alice, bob = pair()
    local Transport = alice.client.env.LibStub("AuroComm-1.0")
    local bulk = assert(Transport:Register("Bulk", {protocol = 1, authorize = function() return true end,
        onMessage = function() end, onError = function() end}))
    assert(bulk:Send("data", string.rep("b", 60000), GUILD, {onComplete = function() end}))
    world:run(3)
    local start = world.now
    assert(alice.bus:Publish("cooldown", "urgent", GUILD, {priority = "ALERT"}))
    assert(world:runUntil(function() return #bob.received == 1 end, 10))
    assert(world.now - start < 1, "event took " .. (world.now - start) .. " s")
end)

test("authorization comes from the bus owner", function()
    local world = H.world(root, LIBSTUB)
    local alice = member(world, "Alice")
    local bob = member(world, "Bob", function(peer) return peer == "Carol" end)
    assert(alice.bus:Define("cooldown")); assert(bob.bus:Define("cooldown"))
    bob.bus:On("cooldown", function(value) bob.received[#bob.received + 1] = value end)
    assert(alice.bus:Publish("cooldown", 1, GUILD))
    world:run(2)
    eq(#bob.received, 0)
end)

test("values published during lockdown coalesce to one packet afterwards", function()
    local world, alice, bob = pair()
    alice.client.lockdown = true
    for i = 1, 10 do assert(alice.bus:Publish("cooldown", i, GUILD)) world:run(1) end
    world:run(30)
    eq(#alice.client.sent, 0)
    alice.client.lockdown = false
    world:run(3)
    local packets = 0
    for _, p in ipairs(alice.client.sent) do if p.prefix == "Raid" then packets = packets + 1 end end
    eq(packets, 1, "one packet")
    eq(#bob.received, 1); eq(bob.received[1].value, 10, "carrying the latest value")
end)

test("non-table definitions and options return E_ARGUMENT", function()
    local _, alice = pair()
    local ok, failure = alice.bus:Define("other", 5)
    assert(not ok and failure.code == "E_ARGUMENT")
    ok, failure = alice.bus:Publish("cooldown", 1, GUILD, "options")
    assert(not ok and failure.code == "E_ARGUMENT")
end)

-- Wrath: Titan Reforged (38002). Its API set is unconfirmed, so it is tested in
-- two shapes: C_ChatInfo without the newer functions, and the pre-8.0 globals only.
local TITAN = {{name = "Titan", options = {}}, {name = "Titan (globals only)", options = {globalsOnly = true}}}

for _, shape in ipairs(TITAN) do
    test(shape.name .. ": events flow without the newer APIs", function()
        local world = H.world(root, LIBSTUB)
        local alice = member(world, "Alice", nil, H.titan(shape.options))
        local bob = member(world, "Bob", nil, H.titan(shape.options))
        local got = {}
        for _, m in ipairs({alice, bob}) do assert(m.bus:Define("cooldown", {interval = 1})) end
        bob.bus:On("cooldown", function(value) got[#got + 1] = value end)
        assert(alice.bus:Publish("cooldown", {spell = 1, remaining = 5}, GUILD))
        assert(alice.bus:Publish("cooldown", {spell = 1, remaining = 4}, GUILD))
        assert(world:runUntil(function() return #got == 1 end, 5))
        eq(got[1].remaining, 4, "coalesced to the latest value")
        eq(#alice.errors + #bob.errors, 0, "no errors")
    end)
end


test("secret values are refused, never raised", function()
    local world, alice = pair()
    local s = H.secrets(alice.client.env)
    local function failsWith(code, fn, ...)
        local ok, result, failure = pcall(fn, alice.bus, ...)
        assert(ok, "no raw error: " .. tostring(result))
        return result == nil and failure.code == code
    end
    assert(failsWith("E_UNSUPPORTED", alice.bus.Publish, "cooldown", {hp = s.number}, GUILD), "secret value")
    assert(failsWith("E_ARGUMENT", alice.bus.Publish, s.text, 1, GUILD), "secret event")
    assert(failsWith("E_ARGUMENT", alice.bus.Publish, "cooldown", 1, GUILD, {key = s.text}), "secret key")
    assert(failsWith("E_ARGUMENT", alice.bus.Publish, "cooldown", 1, {channel = "WHISPER", target = s.text}),
        "secret target")
    assert(failsWith("E_ARGUMENT", alice.bus.Define, "other", {interval = s.number}), "secret interval")
    assert(failsWith("E_ARGUMENT", alice.bus.Define, s.text), "secret event name")
    assert(failsWith("E_ARGUMENT", alice.bus.On, s.text, function() end), "secret subscription")
end)

test("an upgrade refills the same Bus table and keeps buses working", function()
    local world, alice, bob = pair()
    local Events = alice.client.env.LibStub("AuroEvents-1.0")
    local Bus = Events.Bus
    Bus.Stale = true
    H.upgrade(alice.client.env, root .. FILES[4], "AuroEvents-1.0")
    assert(alice.client.env.LibStub("AuroEvents-1.0") == Events and Events.Bus == Bus, "same tables")
    eq(Bus.Stale, nil, "stale methods are removed")
    assert(alice.bus:Publish("cooldown", {spell = 2}, GUILD), "existing buses still publish")
    assert(world:runUntil(function() return #bob.received == 1 end, 5), "and deliver")
end)

suite.finish()
