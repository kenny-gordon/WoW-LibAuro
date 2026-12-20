-- Offline tests for AuroComm-1.0. Usage (from the LibAuro folder): lua tests/AuroComm-1.0/run.lua
-- Needs the sibling AuroThrottle-1.0 folder.
local here = (arg and arg[0] or ""):match("^(.-)run%.lua$") or ""
local H = dofile(here .. "../harness.lua")
local root = H.root()
local suite = H.suite("AuroComm-1.0")
local test, eq = suite.test, H.eq
local FILES = {"AuroThrottle-1.0/AuroThrottle-1.0.lua", "AuroComm-1.0/AuroComm-1.0.lua"}
local LIBSTUB = "LibStub/LibStub.lua"
local ALLOWED = {["Alice"] = true, ["Bob"] = true}

local function peer(world, name, options)
    local client = world:client(name, FILES, options and options.profile)
    local comm = client.env.LibStub("AuroComm-1.0")
    local result = {client = client, comm = comm, messages = {}, errors = {}, versions = {},
        throttle = client.env.LibStub("AuroThrottle-1.0")}
    options = options or {}
    result.endpoint = assert(comm:Register(options.prefix or "Test", {
        protocol = options.protocol or 1,
        maxMessageBytes = options.maxMessageBytes,
        authorize = options.authorize or function(sender) return ALLOWED[sender] end,
        onMessage = function(message, ctx) result.messages[#result.messages + 1] = {message = message, ctx = ctx} end,
        onError = function(failure) result.errors[#result.errors + 1] = failure end,
        version = options.version,
    }))
    return result
end

local function pair(options)
    local world = H.world(root, LIBSTUB)
    return world, peer(world, "Alice", options), peer(world, "Bob", options)
end

local function noop() end
local function adler(text)
    local a, b = 1, 0
    for i = 1, #text do a = (a + text:byte(i)) % 65521; b = (b + a) % 65521 end
    return string.format("%04x%04x", b, a)
end
local function payloadOf(entry) return entry and entry.message.payload end

-- Builds a data packet by hand for malformed-input tests.
local function packet(fields, data)
    return table.concat({"W1", "D", fields.id or "abc-1", fields.index or 1, fields.bytes or #data,
        fields.digest or "00000000", fields.type or "data", fields.receipt or "0", fields.protocol or 1}, "|") .. "|" .. data
end

test("callbacks are asynchronous and progress precedes completion", function()
    local world, alice = pair()
    local order = {}
    assert(alice.endpoint:Send("ordered", "x", {channel = "GUILD"}, {
        onProgress = function() order[#order + 1] = "progress" end,
        onComplete = function(result) order[#order + 1] = result.delivery end,
    }))
    eq(#order, 0, "no callback inside Send")
    world:run(1)
    eq(order[1], "progress"); eq(order[2], "sent")
end)

test("OFFICER and INSTANCE_CHAT routes send and receive", function()
    for _, channel in ipairs({"OFFICER", "INSTANCE_CHAT"}) do
        local world, alice, bob = pair()
        local ok, failure = alice.endpoint:Send("channel", channel, {channel = channel, target = "Bob"}, {
            onComplete = noop,
        })
        assert(not ok and failure.code == "E_ARGUMENT", channel .. " rejects a target")
        assert(alice.endpoint:Send("channel", channel, {channel = channel}, {onComplete = noop}))
        assert(world:runUntil(function() return #bob.messages == 1 end, 5))
        eq(bob.messages[1].message.payload, channel)
        eq(bob.messages[1].ctx.channel, channel)
        eq(alice.client.sent[1].channel, channel)
    end
end)

test("GROUP picks INSTANCE_CHAT, RAID or PARTY, and fails outside a group", function()
    local world, alice, bob = pair()
    local env = alice.client.env
    local function group(instance, raid, party)
        env.LE_PARTY_CATEGORY_INSTANCE = 2
        env.IsInGroup = function(category) if category == 2 then return instance end return party or raid end
        env.IsInRaid = function() return raid end
    end
    group(false, false, false)
    eq(alice.comm:GroupChannel(), nil)
    local ok, failure = alice.endpoint:Send("g", "x", {channel = "GROUP"}, {onComplete = noop})
    assert(not ok and failure.code == "E_ARGUMENT", "not in a group")
    ok, failure = alice.endpoint:Send("g", "x", {channel = "GROUP", target = "Bob"}, {onComplete = noop})
    assert(not ok and failure.code == "E_ARGUMENT", "GROUP takes no target")
    for _, case in ipairs({{false, false, true, "PARTY"}, {false, true, true, "RAID"}, {true, true, true, "INSTANCE_CHAT"}}) do
        group(case[1], case[2], case[3])
        eq(alice.comm:GroupChannel(), case[4])
        local before = #bob.messages
        assert(alice.endpoint:Send("g", case[4], {channel = "GROUP"}, {onComplete = noop}))
        assert(world:runUntil(function() return #bob.messages == before + 1 end, 5))
        eq(bob.messages[#bob.messages].ctx.channel, case[4])
    end
    assert(alice.comm:SendCommMessage("Test", "g", "compat", "GROUP", nil, {onComplete = noop}))
    group(false, false, false)
    ok, failure = alice.comm:SendCommMessage("Test", "g", "x", "GROUP", nil, {onComplete = noop})
    assert(not ok and failure.code == "E_ARGUMENT")
end)

test("GROUP uses member counts on clients without IsInGroup", function()
    local world, alice = pair()
    local env = alice.client.env
    env.IsInGroup, env.IsInRaid, env.LE_PARTY_CATEGORY_INSTANCE = nil, nil, nil
    local raid, party = 0, 0
    env.GetNumRaidMembers = function() return raid end
    env.GetNumPartyMembers = function() return party end
    eq(alice.comm:GroupChannel(), nil)
    party = 2; eq(alice.comm:GroupChannel(), "PARTY")
    raid = 10; eq(alice.comm:GroupChannel(), "RAID")
end)

test("RegisterComm and SendCommMessage use LibAuro callbacks and default authorization", function()
    local world = H.world(root, LIBSTUB)
    local received, failures = {}, {}
    local aliceClient = world:client("Alice", FILES)
    local bobClient = world:client("Bob", FILES)
    local deniedClient = world:client("Charlie", FILES)
    local aliceComm = aliceClient.env.LibStub("AuroComm-1.0")
    local bobComm = bobClient.env.LibStub("AuroComm-1.0")
    local deniedComm = deniedClient.env.LibStub("AuroComm-1.0")
    local deniedMessages = 0
    assert(aliceComm:RegisterComm("Compat", {
        onMessage = function(message, ctx) received[#received + 1] = {message = message, ctx = ctx} end,
        onError = function(failure) failures[#failures + 1] = failure end,
    }))
    assert(bobComm:RegisterComm("Compat", {
        onMessage = function(message, ctx) received[#received + 1] = {message = message, ctx = ctx} end,
        onError = function(failure) failures[#failures + 1] = failure end,
    }))
    assert(deniedComm:RegisterComm("Compat", {
        authorize = function() return false end,
        onMessage = function() deniedMessages = deniedMessages + 1 end,
        onError = function(failure) failures[#failures + 1] = failure end,
    }))
    local completed
    assert(aliceComm:SendCommMessage("Compat", "notice", "hello", "INSTANCE_CHAT", nil, {
        onComplete = function() completed = true end,
    }))
    assert(world:runUntil(function() return completed and #received == 1 end, 5))
    eq(received[1].message.type, "notice")
    eq(received[1].message.payload, "hello")
    eq(received[1].ctx.channel, "INSTANCE_CHAT")
    eq(received[1].ctx.peer, "Alice")
    eq(#failures, 0)
    local secondCompleted
    assert(aliceComm:SendCommMessage("Compat", "notice", "blocked", "OFFICER", nil, {
        onComplete = function() secondCompleted = true end,
    }))
    assert(world:runUntil(function() return secondCompleted and #received == 2 end, 5))
    eq(deniedMessages, 0, "an explicit authorize callback can deny a peer")
    local ok, failure = aliceComm:SendCommMessage("Missing", "notice", "hello", "GUILD", nil, {
        onComplete = noop,
    })
    assert(not ok and failure.code == "E_NOT_FOUND")
    ok, failure = aliceComm:SendCommMessage("invalid prefix", "notice", "hello", "GUILD", nil, {
        onComplete = noop,
    })
    assert(not ok and failure.code == "E_ARGUMENT")
end)

test("binary whisper with receipt round-trips", function()
    local world, alice, bob = pair()
    local bytes = {}
    for i = 0, 255 do bytes[#bytes + 1] = string.char(i) end
    local sample = table.concat(bytes) .. "|W1|D|\001\001\0\0" .. table.concat(bytes)
    local delivery
    assert(alice.endpoint:Send("binary", sample, {channel = "WHISPER", target = "Bob"}, {
        receipt = true, onComplete = function(result) delivery = result.delivery end,
    }))
    assert(world:runUntil(function() return delivery end, 30))
    eq(delivery, "received")
    eq(#bob.messages, 1)
    assert(payloadOf(bob.messages[1]) == sample, "payload intact")
    eq(bob.messages[1].message.type, "binary")
    for _, p in ipairs(alice.client.sent) do assert(#p.text <= 255) end
end)

test("packets carry far more than the old 120 bytes", function()
    local world, alice, bob = pair()
    local text = string.rep("The quick brown fox jumps over the lazy dog. ", 120)
    local done
    assert(alice.endpoint:Send("ledger", text, {channel = "GUILD"}, {onComplete = function() done = true end}))
    assert(world:runUntil(function() return done and #bob.messages == 1 end, 120))
    eq(payloadOf(bob.messages[1]), text)
    local average = #text / #alice.client.sent
    assert(average >= 185, "average payload per packet " .. average)
end)

test("unauthorized senders and own echoes are ignored", function()
    local world, alice, bob = pair()
    local carol = peer(world, "Carol")
    assert(carol.endpoint:Send("data", "spam", {channel = "GUILD"}, {onComplete = noop}))
    world:run(2)
    eq(#bob.messages, 0, "Carol is not authorized")
    eq(#alice.messages, 0)
    world:inject(alice.client, "Test", packet({id = "self-1", digest = adler("echo")}, "echo"), "GUILD", "Alice")
    world:run(1)
    eq(#alice.messages, 0, "own messages are dropped")
end)

test("duplicate packets deliver once", function()
    local world, alice, bob = pair()
    assert(alice.endpoint:Send("data", string.rep("d", 600), {channel = "GUILD"}, {onComplete = noop}))
    assert(world:runUntil(function() return #bob.messages == 1 end, 30))
    for _, p in ipairs(alice.client.sent) do world:inject(bob.client, "Test", p.text, "GUILD", "Alice") end
    world:run(2)
    eq(#bob.messages, 1)
end)

test("cancel reports once and unknown IDs are refused", function()
    local world, alice = pair()
    local failures = {}
    local id = assert(alice.endpoint:Send("data", string.rep("c", 3000), {channel = "GUILD"}, {
        onComplete = function() error("cancelled request completed") end,
        onError = function(failure) failures[#failures + 1] = failure end,
    }))
    assert(alice.endpoint:Cancel(id))
    local again, failure = alice.endpoint:Cancel(id)
    assert(not again and failure.code == "E_NOT_FOUND")
    world:run(3)
    eq(#failures, 1); eq(failures[1].code, "E_CANCELLED")
end)

test("cancel withdraws a packet still waiting in the throttle", function()
    local world, alice = pair()
    for _ = 1, 14 do assert(alice.throttle:Send("Other", string.rep("x", 255), "GUILD")) end
    world:step()
    local before = #alice.client.sent
    local id = assert(alice.endpoint:Send("data", "withdraw me", {channel = "GUILD"}, {onComplete = noop, onError = noop}))
    world:step()
    assert(alice.endpoint:Cancel(id))
    world:run(10)
    for i = before + 1, #alice.client.sent do
        assert(alice.client.sent[i].prefix ~= "Test", "the cancelled packet was not sent")
    end
end)

test("native failures surface as E_NATIVE_SEND", function()
    local world, alice = pair()
    alice.client.nativeResult = function() return 9 end
    local failure
    assert(alice.endpoint:Send("data", "x", {channel = "GUILD"}, {onComplete = noop,
        onError = function(value) failure = value end}))
    world:run(2)
    eq(failure and failure.code, "E_NATIVE_SEND")
end)

test("size limits and the single-packet option", function()
    local _, alice = pair()
    local ok, failure = alice.endpoint:Send("data", string.rep("x", 262145), {channel = "GUILD"}, {onComplete = noop})
    assert(not ok and failure.code == "E_OVERSIZE")
    local id = assert(alice.endpoint:Send("data", string.rep("x", 262144), {channel = "GUILD"}, {onComplete = noop, onError = noop}))
    assert(alice.endpoint:Cancel(id))
    ok, failure = alice.endpoint:Send("data", string.rep("x", 240), {channel = "GUILD"}, {single = true, onComplete = noop})
    assert(not ok and failure.code == "E_OVERSIZE")
    assert(alice.endpoint:FitsSinglePacket("data", string.rep("x", 150)))
    assert(not alice.endpoint:FitsSinglePacket("data", string.rep("\0", 150)), "escaping doubles NULs")
    id = assert(alice.endpoint:Send("data", string.rep("x", 150), {channel = "GUILD"}, {single = true, onComplete = noop}))
    assert(id)
end)

test("deadlines are checked up front and during the transfer", function()
    local world, alice = pair()
    local ok, failure = alice.endpoint:Send("data", string.rep("x", 2000), {channel = "GUILD"}, {
        deadline = world.now + 0.5, onComplete = noop})
    assert(not ok and failure.code == "E_DEADLINE")
    for _ = 1, 14 do assert(alice.throttle:Send("Other", string.rep("x", 255), "GUILD", nil, {priority = "ALERT"})) end
    local late
    assert(alice.endpoint:Send("data", string.rep("x", 2000), {channel = "GUILD"}, {
        deadline = world.now + 3, onComplete = function() error("late transfer completed") end,
        onError = function(value) late = value end}))
    world:run(5)
    assert(late and (late.code == "E_DEADLINE" or late.code == "E_TIMEOUT"), tostring(late and late.code))
end)

test("revoking canSend stops a transfer", function()
    local world, alice = pair()
    local allowed, failure = true, nil
    local sentBefore = #alice.client.sent
    assert(alice.endpoint:Send("data", string.rep("x", 3000), {channel = "WHISPER", target = "Bob"}, {
        canSend = function(ctx) return allowed and ctx.messageType == "data" end,
        onComplete = function() error("revoked transfer completed") end,
        onError = function(value) failure = value end}))
    world:run(0.3)
    allowed = false
    world:run(3)
    eq(failure and failure.code, "E_CANCELLED")
    assert(#alice.client.sent - sentBefore < 16, "transfer stopped early")
end)

test("version checks report peers", function()
    local version = {release = "1.2.3", build = 4, onVersion = function() end}
    local world = H.world(root, LIBSTUB)
    local alice = peer(world, "Alice", {version = {release = "1.2.3", build = 4,
        onVersion = function(report) world.report = report end}})
    peer(world, "Bob", {version = {release = "1.3.0", build = 1, onVersion = version.onVersion}})
    local reports
    assert(alice.endpoint:CheckVersions({channel = "GUILD"}, {onComplete = function(result) reports = result.reports end}))
    world:run(20)
    eq(reports, 1)
    eq(world.report.comparison, 1)
    eq(world.report.compatible, true)
end)

test("conflicting fragments are malformed and incomplete ones time out", function()
    local world, _, bob = pair()
    world:inject(bob.client, "Test", packet({id = "x-1", bytes = 300}, string.rep("a", 160)), "GUILD", "Alice")
    world:inject(bob.client, "Test", packet({id = "x-1", bytes = 300}, string.rep("b", 160)), "GUILD", "Alice")
    world:run(1)
    eq(bob.errors[#bob.errors].code, "E_MALFORMED")
    world:inject(bob.client, "Test", packet({id = "x-2", bytes = 300}, string.rep("a", 160)), "GUILD", "Alice")
    world:run(125, 0.5)
    eq(bob.errors[#bob.errors].code, "E_TIMEOUT")
    eq(#bob.messages, 0)
end)

test("parts may not claim more bytes or fragments than declared", function()
    local world, _, bob = pair()
    world:inject(bob.client, "Test", packet({id = "y-1", bytes = 100}, string.rep("a", 90)), "GUILD", "Alice")
    world:inject(bob.client, "Test", packet({id = "y-1", bytes = 100, index = 2}, string.rep("a", 20)), "GUILD", "Alice")
    world:run(1)
    eq(bob.errors[#bob.errors].code, "E_MALFORMED", "sum beyond declared bytes")
    local errorsBefore = #bob.errors
    world:inject(bob.client, "Test", packet({id = "y-2", bytes = 100, index = 3}, "a"), "GUILD", "Alice")
    world:run(1)
    eq(#bob.errors, errorsBefore, "an impossible index is ignored")
    world:inject(bob.client, "Test", packet({id = "y-3", bytes = 3, index = 2, digest = adler("cab")}, "ab"), "GUILD", "Alice")
    world:inject(bob.client, "Test", packet({id = "y-3", bytes = 3, index = 1, digest = adler("cab")}, "c"), "GUILD", "Alice")
    world:run(1)
    eq(#bob.messages, 0, "index 2 is beyond the fragment bound for 3 bytes")
end)

test("non-canonical frames are rejected", function()
    local world, _, bob = pair()
    -- Each input has a correct length and checksum for what a lenient decoder
    -- would produce, so only the specific strictness rule can reject it.
    local hello = adler("hello world")
    assert(hello:upper() ~= hello)
    local inputs = {
        packet({id = "z-1", bytes = 1, digest = adler("a")}, "a\001"),      -- dangling escape
        packet({id = "z-2", bytes = 2, digest = adler("a\"")}, "a\001b"),   -- escape of a byte that needs none
        packet({id = "z-3", bytes = 2, digest = adler("a\0")}, "a\0"),      -- raw NUL
        packet({id = "z-4", bytes = "011", digest = hello}, "hello world"), -- leading zero
        packet({id = "z-5", digest = hello:upper()}, "hello world"),       -- uppercase digest
        packet({id = "much-too-long-identifier-for-wire-x", digest = hello}, "hello world"),
        "E2|D|123-4|1|1|1|1|data|0|1|YQ==",                                 -- obsolete wire format
        packet({id = "z-6", receipt = "1", digest = hello}, "hello world"), -- receipt outside a whisper
    }
    for _, text in ipairs(inputs) do world:inject(bob.client, "Test", text, "GUILD", "Alice") end
    world:run(1)
    eq(#bob.messages, 0)
    eq(#bob.errors, 0, "non-canonical frames are dropped before any record exists")
    world:inject(bob.client, "Test", packet({id = "ok-1", bytes = 3, digest = adler("a\0\001")}, "a\001@\001A"), "GUILD", "Alice")
    world:inject(bob.client, "Test", packet({id = "ok-2", digest = hello}, "hello world"), "GUILD", "Alice")
    world:run(1)
    eq(#bob.messages, 2, "the canonical forms are accepted")
    eq(payloadOf(bob.messages[1]), "a\0\001")
end)

test("fragments with a gap are rejected even when the byte count matches", function()
    local world, _, bob = pair()
    local whole = string.rep("a", 100) .. string.rep("b", 100)
    world:inject(bob.client, "Test", packet({id = "g-1", bytes = 200, index = 1, digest = adler(whole)}, string.rep("a", 100)), "GUILD", "Alice")
    world:inject(bob.client, "Test", packet({id = "g-1", bytes = 200, index = 3, digest = adler(whole)}, string.rep("b", 100)), "GUILD", "Alice")
    world:run(1)
    eq(#bob.messages, 0)
    eq(bob.errors[1] and bob.errors[1].message, "Fragments do not cover the transfer.")
end)

test("authorization is rechecked after reassembly", function()
    local world = H.world(root, LIBSTUB)
    local trusted = true
    local alice = peer(world, "Alice")
    local bob = peer(world, "Bob", {authorize = function(sender) return trusted and sender == "Alice" end})
    assert(alice.endpoint:Send("data", string.rep("r", 6000), {channel = "GUILD"}, {onComplete = noop}))
    -- Payloads over 4096 bytes are verified over several updates after the last
    -- fragment arrives; revoke inside that window.
    assert(world:runUntil(function() return #bob.comm.state.verifyQueue > 0 end, 60))
    trusted = false
    world:run(30)
    eq(#bob.messages, 0, "revoked during verification")
end)

test("the express lane hands at most four packets to the throttle at once", function()
    local world, alice = pair()
    for _ = 1, 14 do assert(alice.throttle:Send("Other", string.rep("x", 255), "GUILD")) end
    world:step()
    local before = alice.throttle:GetStats().queued
    for i = 1, 10 do assert(alice.endpoint:Send("ping", "p" .. i, {channel = "GUILD"}, {onComplete = noop})) end
    world:step()
    local onWire = 0
    for _, p in ipairs(alice.client.sent) do if p.prefix == "Test" then onWire = onWire + 1 end end
    eq(alice.throttle:GetStats().queued - before + onWire, 4)
end)

test("closing withdraws control replies waiting in the throttle", function()
    local world = H.world(root, LIBSTUB)
    local bob = peer(world, "Bob", {version = {release = "1.0.0", build = 1, onVersion = noop},
        authorize = function() return true end})
    for _ = 1, 14 do assert(bob.throttle:Send("Other", string.rep("x", 255), "GUILD")) end
    world:step()
    world:inject(bob.client, "Test", "W1|Q|abc-1", "GUILD", "Alice")
    world:step()
    eq(bob.throttle:GetStats().queued > 0, true)
    assert(bob.endpoint:Close())
    world:run(10)
    for _, p in ipairs(bob.client.sent) do assert(p.prefix ~= "Test", "reply was withdrawn") end
end)

test("checksums are verified", function()
    local world, _, bob = pair()
    world:inject(bob.client, "Test", packet({id = "c-1", digest = "00000001"}, "hello"), "GUILD", "Alice")
    world:run(1)
    eq(#bob.messages, 0)
    eq(bob.errors[#bob.errors].code, "E_MALFORMED")
end)

test("one sender cannot reserve the whole incoming pool", function()
    local world = H.world(root, LIBSTUB)
    local bob = peer(world, "Bob", {authorize = function() return true end})
    for i = 1, 8 do world:inject(bob.client, "Test", packet({id = "m-" .. i, bytes = 400}, string.rep("a", 160)), "GUILD", "Mallory") end
    world:run(0.5)
    eq(#bob.errors, 0, "eight partial transfers are allowed")
    world:inject(bob.client, "Test", packet({id = "m-9", bytes = 400}, string.rep("a", 160)), "GUILD", "Mallory")
    world:run(0.5)
    eq(bob.errors[1] and bob.errors[1].code, "E_QUEUE_FULL")
    world:inject(bob.client, "Test", packet({id = "n-1", bytes = 400}, string.rep("a", 160)), "GUILD", "Carol")
    world:run(0.5)
    eq(#bob.errors, 1, "other senders keep their share")
end)

test("small messages overtake a large transfer", function()
    local world, alice, bob = pair()
    assert(alice.endpoint:Send("bulk", string.rep("b", 50000), {channel = "GUILD"}, {onComplete = noop}))
    world:run(2)
    assert(alice.endpoint:Send("ping", "ping", {channel = "GUILD"}, {onComplete = noop}))
    local start = world.now
    assert(world:runUntil(function()
        for _, entry in ipairs(bob.messages) do if entry.message.type == "ping" then return true end end
    end, 10))
    assert(world.now - start < 1.5, "ping took " .. (world.now - start) .. " s")
end)

test("endpoints take turns on the bulk lane", function()
    local world = H.world(root, LIBSTUB)
    local alice = peer(world, "Alice")
    local second = assert(alice.comm:Register("Second", {protocol = 1, authorize = function() return true end,
        onMessage = noop, onError = noop}))
    assert(alice.endpoint:Send("data", string.rep("x", 1000), {channel = "GUILD"}, {onComplete = noop}))
    assert(alice.endpoint:Send("data", string.rep("x", 1000), {channel = "GUILD"}, {onComplete = noop}))
    assert(second:Send("data", string.rep("y", 1000), {channel = "GUILD"}, {onComplete = noop}))
    world:run(2)
    assert(alice.client.sent[1].prefix ~= alice.client.sent[2].prefix, "prefixes alternate")
end)

test("a failing callback does not suppress the terminal callback", function()
    local world, alice = pair()
    local caught, survived = {}, false
    world.errorHandler = function(failure) caught[#caught + 1] = failure end
    assert(alice.endpoint:Send("cb", "x", {channel = "GUILD"}, {
        onProgress = function() error("expected callback failure") end,
        onComplete = function() survived = true end}))
    world:run(1)
    world.errorHandler = nil
    assert(#caught == 1 and survived)
end)

test("closing drops queued control replies", function()
    local world = H.world(root, LIBSTUB)
    local bob = peer(world, "Bob", {version = {release = "1.0.0", build = 1, onVersion = noop},
        authorize = function() return true end})
    world:inject(bob.client, "Test", "W1|Q|abc-1", "GUILD", "Alice")
    assert(bob.endpoint:Close())
    world:run(5)
    eq(#bob.client.sent, 0)
    eq(#bob.errors, 0)
end)

test("large transfers verify incrementally", function()
    local world, alice, bob = pair({maxMessageBytes = 262144})
    local parts = {}
    for i = 1, 6000 do parts[i] = string.char(i % 256) end
    local payload = table.concat(parts) .. string.rep("z", 30000)
    local done
    assert(alice.endpoint:Send("big", payload, {channel = "WHISPER", target = "Bob"}, {
        receipt = true, onComplete = function(result) done = result.delivery end}))
    assert(world:runUntil(function() return done end, 600, 0.25))
    eq(done, "received")
    assert(payloadOf(bob.messages[1]) == payload)
end)

test("hyphenated realms: receipts, echoes and version replies still match", function()
    local world = H.world(root, LIBSTUB)
    world.realm = "Azjol-Nerub"
    local alice = peer(world, "Alice", {version = {release = "1.0.0", build = 1, onVersion = noop},
        authorize = function() return true end})
    local bob = peer(world, "Bob", {version = {release = "1.0.0", build = 1, onVersion = noop},
        authorize = function() return true end})
    local delivery
    assert(alice.endpoint:Send("data", "hi", {channel = "WHISPER", target = "Bob"}, {
        receipt = true, onComplete = function(result) delivery = result.delivery end}))
    assert(world:runUntil(function() return delivery end, 10))
    eq(delivery, "received", "receipt from Bob-AzjolNerub matches target Bob")
    delivery = nil
    assert(alice.endpoint:Send("data", "again", {channel = "WHISPER", target = "Bob-Azjol-Nerub"}, {
        receipt = true, onComplete = function(result) delivery = result.delivery end}))
    assert(world:runUntil(function() return delivery end, 10))
    eq(delivery, "received", "a display-form target matches the normalized sender")
    eq(bob.messages[1].ctx.peer, "Alice-AzjolNerub")
    world:inject(alice.client, "Test", alice.client.sent[1].text, "GUILD", "Alice-AzjolNerub")
    world:run(1)
    eq(#alice.messages, 0, "own echo with the normalized realm is dropped")
    local reports
    assert(alice.endpoint:CheckVersions({channel = "WHISPER", target = "Bob"}, {
        onComplete = function(result) reports = result.reports end}))
    world:run(20)
    eq(reports, 1, "targeted version reply is accepted")
end)

test("internal timers stand still during chat lockdown", function()
    local world, alice, bob = pair()
    alice.client.lockdown = true
    local delivery, failure
    assert(alice.endpoint:Send("data", string.rep("l", 1000), {channel = "WHISPER", target = "Bob"}, {
        receipt = true, onComplete = function(result) delivery = result.delivery end,
        onError = function(value) failure = value end}))
    world:run(300, 0.25)
    eq(failure, nil, "no timeout while locked")
    eq(#alice.client.sent, 0)
    alice.client.lockdown = false
    assert(world:runUntil(function() return delivery end, 30))
    eq(delivery, "received")
    eq(payloadOf(bob.messages[1]), string.rep("l", 1000))
end)

test("a caller deadline passing during lockdown reports E_LOCKDOWN", function()
    local world, alice = pair()
    alice.client.lockdown = true
    local failure
    assert(alice.endpoint:Send("data", "x", {channel = "GUILD"}, {deadline = world.now + 3,
        onComplete = noop, onError = function(value) failure = value end}))
    world:run(5)
    eq(failure and failure.code, "E_LOCKDOWN")
end)

test("restricted accounts cannot send and skip automatic replies", function()
    local world, alice, bob = pair({version = {release = "1.0.0", build = 1, onVersion = noop}})
    alice.client.trial = true
    local ok, failure = alice.endpoint:Send("data", "x", {channel = "GUILD"}, {onComplete = noop})
    assert(not ok and failure.code == "E_UNAVAILABLE")
    ok, failure = alice.endpoint:CheckVersions({channel = "GUILD"}, {onComplete = noop})
    assert(not ok and failure.code == "E_UNAVAILABLE")
    alice.client.trial = false
    bob.client.trial = true
    assert(alice.endpoint:Send("data", "receipt please", {channel = "WHISPER", target = "Bob"},
        {receipt = true, onComplete = noop, onError = noop}))
    assert(alice.endpoint:CheckVersions({channel = "GUILD"}, {onComplete = noop}))
    world:run(20)
    eq(#bob.messages, 1, "a restricted account still receives")
    eq(#bob.client.sent, 0, "but sends no receipt or version reply")
    eq(#bob.errors, 0, "and reports nothing")
end)

test("a rejected transfer is reported once", function()
    local world = H.world(root, LIBSTUB)
    local alice = peer(world, "Alice", {protocol = 2})
    local bob = peer(world, "Bob", {protocol = 1})
    assert(alice.endpoint:Send("data", string.rep("p", 2000), {channel = "GUILD"}, {onComplete = noop}))
    world:run(30)
    assert(#alice.client.sent > 5)
    eq(#bob.errors, 1)
    eq(bob.errors[1].code, "E_PROTOCOL")
end)

test("deadline checks account for the group allowance", function()
    local _, alice = pair()
    local payload = string.rep("g", 8000) -- about 40 packets
    local now = alice.client.env.GetTime()
    local ok, failure = alice.endpoint:Send("data", payload, {channel = "GUILD"}, {deadline = now + 15, onComplete = noop})
    assert(not ok and failure.code == "E_DEADLINE", "group: about 30 s after the first ten packets")
    local id = assert(alice.endpoint:Send("data", payload, {channel = "WHISPER", target = "Bob"},
        {deadline = now + 15, onComplete = noop, onError = noop}), "whispers are paced at 0.25 s")
    assert(alice.endpoint:Cancel(id))
    alice.client.inInstance = true
    ok, failure = alice.endpoint:Send("data", payload, {channel = "WHISPER", target = "Bob"}, {deadline = now + 15, onComplete = noop})
    assert(not ok and failure.code == "E_DEADLINE", "inside an instance whispers use the allowance too")
end)

test("prefix registration accepts only a confirmed result", function()
    local world = H.world(root, LIBSTUB)
    local client = world:client("Alice", FILES)
    local env, comm = client.env, client.env.LibStub("AuroComm-1.0")
    env.Enum = env.Enum or {}
    env.Enum.RegisterAddonMessagePrefixResult = {Success = 0, DuplicatePrefix = 1, InvalidPrefix = 2, MaxPrefixes = 3}
    local registered = {}
    local result
    env.C_ChatInfo.RegisterAddonMessagePrefix = function() return result end
    env.C_ChatInfo.IsAddonMessagePrefixRegistered = function(prefix) return registered[prefix] == true end
    local function register(prefix)
        return comm:Register(prefix, {protocol = 1, authorize = noop, onMessage = noop, onError = noop})
    end
    for _, value in ipairs({true, 0}) do
        result = value
        local endpoint = assert(register("Ok" .. tostring(value)), "accepts " .. tostring(value))
        endpoint:Close()
    end
    for _, value in ipairs({false, 2, 3}) do
        result = value
        local ok, failure = register("No" .. tostring(value))
        assert(not ok and failure.code == "E_UNAVAILABLE", "refuses " .. tostring(value))
    end
    result = 1
    local ok, failure = register("Dup")
    assert(not ok and failure.code == "E_UNAVAILABLE", "a duplicate it cannot confirm is refused")
    registered.Dup = true
    assert(register("Dup"), "a duplicate the client confirms is accepted")
end)

test("an upgraded copy keeps a transfer in flight", function()
    local world, alice, bob = pair()
    local done
    assert(alice.endpoint:Send("upgrade", string.rep("u", 3000), {channel = "WHISPER", target = "Bob"}, {
        receipt = true, onComplete = function(result) done = result.delivery end}))
    world:run(1)
    local f = assert(io.open(root .. FILES[2], "rb"))
    local source = f:read("*a"); f:close()
    local upgraded, count = source:gsub('"AuroComm%-1%.0", (%d+)', function(minor)
        return '"AuroComm-1.0", ' .. (tonumber(minor) + 1)
    end, 1)
    assert(count == 1)
    local chunk = setfenv and loadstring(upgraded) or load(upgraded, "upgrade", "t", alice.client.env)
    if setfenv then setfenv(chunk, alice.client.env) end
    chunk()
    assert(alice.client.env.LibStub("AuroComm-1.0") == alice.comm)
    assert(world:runUntil(function() return done end, 60))
    eq(done, "received")
    eq(payloadOf(bob.messages[1]), string.rep("u", 3000))
end)

test("the frame sleeps when idle and wakes for work", function()
    local world, alice, bob = pair()
    local frame = alice.comm.state.frame
    assert(alice.endpoint:Send("data", "hello", {channel = "GUILD"}, {onComplete = noop}))
    eq(frame.shown, true)
    world:run(320, 0.5)
    eq(frame.shown, false, "asleep once duplicate and rate records expire")
    eq(bob.comm.state.frame.shown, false)
    assert(alice.endpoint:Send("data", "again", {channel = "GUILD"}, {onComplete = noop}))
    eq(frame.shown, true, "Send wakes it")
    assert(world:runUntil(function() return #bob.messages == 2 end, 10), "a sleeping receiver still receives")
    eq(payloadOf(bob.messages[2]), "again")
end)

-- Wrath: Titan Reforged (38002). Its API set is unconfirmed, so it is tested in
-- two shapes: C_ChatInfo without the newer functions, and the pre-8.0 globals only.
local TITAN = {{name = "Titan", options = {}}, {name = "Titan (globals only)", options = {globalsOnly = true}}}

for _, shape in ipairs(TITAN) do
    test(shape.name .. ": registers and delivers without the newer APIs", function()
        local world, alice, bob = pair({profile = H.titan(shape.options)})
        alice.client.trial = true -- trial gating does not apply to 38002
        local receipt, group
        assert(alice.endpoint:Send("big", string.rep("t", 1000), {channel = "WHISPER", target = "Bob"},
            {receipt = true, onComplete = function(result) receipt = result.delivery end}))
        assert(alice.endpoint:Send("small", "hi", {channel = "GUILD"},
            {onComplete = function(result) group = result.delivery end}))
        assert(world:runUntil(function() return receipt and group end, 60))
        eq(receipt, "received"); eq(group, "sent")
        eq(#bob.messages, 2, "both messages delivered")
        eq(alice.throttle:IsLocked(), false, "never locked")
        eq(#alice.errors + #bob.errors, 0, "no errors")
    end)
end


test("secret values in public arguments are refused, never raised", function()
    local world, alice = pair()
    local s = H.secrets(alice.client.env)
    local function rejected(fn, ...)
        local ok, id, failure = pcall(fn, alice.endpoint, ...)
        assert(ok, "no raw error: " .. tostring(id))
        return id == nil and failure.code == "E_ARGUMENT"
    end
    local send, opts = alice.endpoint.Send, {onComplete = noop}
    assert(rejected(send, s.text, "x", {channel = "GUILD"}, opts), "secret message type")
    assert(rejected(send, "t", s.text, {channel = "GUILD"}, opts), "secret payload")
    assert(rejected(send, "t", "x", {channel = s.text}, opts), "secret channel")
    assert(rejected(send, "t", "x", {channel = "WHISPER", target = s.text}, opts), "secret target")
    assert(rejected(send, "t", "x", {channel = "GUILD"}, {onComplete = noop, deadline = s.number}), "secret deadline")
    assert(rejected(send, "t", "x", {channel = "GUILD"}, {onComplete = noop, priority = s.text}), "secret priority")
    local ok, fits = pcall(alice.endpoint.FitsSinglePacket, alice.endpoint, "t", s.text)
    assert(ok and fits == false, "FitsSinglePacket says no")
    local ok2, id, failure = pcall(alice.comm.Register, alice.comm, s.text, {protocol = 1, authorize = noop,
        onMessage = noop, onError = noop})
    assert(ok2 and id == nil and failure.code == "E_ARGUMENT", "secret prefix")
end)

test("secret values in version queries are refused, never raised", function()
    local world = H.world(root, LIBSTUB)
    local alice = peer(world, "Alice", {version = {release = "1.0.0", build = 1, onVersion = noop}})
    local s = H.secrets(alice.client.env)
    for _, case in ipairs({{{channel = "WHISPER", target = s.text}, {onComplete = noop}},
                           {{channel = "GUILD"}, {onComplete = noop, deadline = s.number}}}) do
        local ok, id, failure = pcall(alice.endpoint.CheckVersions, alice.endpoint, case[1], case[2])
        assert(ok and id == nil and failure.code == "E_ARGUMENT", "refused cleanly")
    end
end)

test("an upgrade refills the same public tables", function()
    local world, alice, bob = pair()
    local comm, limits, Endpoint = alice.comm, alice.comm.limits, alice.comm.Endpoint
    limits.stale, Endpoint.Stale = true, true
    H.upgrade(alice.client.env, root .. FILES[2], "AuroComm-1.0")
    assert(alice.client.env.LibStub("AuroComm-1.0") == comm, "same library table")
    assert(comm.limits == limits and comm.Endpoint == Endpoint, "same limits and method tables")
    eq(limits.stale, nil, "stale limits removed"); eq(Endpoint.Stale, nil, "stale methods removed")
    assert(getmetatable(alice.endpoint) == Endpoint, "existing endpoints keep the method table")
    local done
    assert(alice.endpoint:Send("after", "x", {channel = "GUILD"}, {onComplete = function(r) done = r.delivery end}))
    assert(world:runUntil(function() return done end, 5), "existing endpoints still send")
end)

suite.finish()
