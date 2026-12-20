-- Offline tests for AuroCodec-1.0. Usage (from the LibAuro folder): lua tests/AuroCodec-1.0/run.lua
local here = (arg and arg[0] or ""):match("^(.-)run%.lua$") or ""
local H = dofile(here .. "../harness.lua")
local root = H.root()
local suite = H.suite("AuroCodec-1.0")
local test, eq = suite.test, H.eq
local FILES = {"AuroCodec-1.0/AuroCodec-1.0.lua"}
local LIBSTUB = "LibStub/LibStub.lua"

local function setup()
    local world = H.world(root, LIBSTUB)
    local client = world:client("Alice", FILES)
    return world, client.env.LibStub("AuroCodec-1.0")
end

local function deepEqual(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) == "number" then
        if a ~= a then return b ~= b end
        if a == 0 and b == 0 then return 1 / a == 1 / b end
        return a == b
    end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do if not deepEqual(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

local function allBytes()
    local t = {}
    for i = 0, 255 do t[#t + 1] = string.char(i) end
    return table.concat(t)
end

local function roundTrip(C, value)
    local data = assert(C:Serialize(value))
    local ok, decoded = C:Deserialize(data)
    if not ok then error("deserialize failed: " .. tostring(decoded and decoded.message), 2) end
    return decoded, data
end

math.randomseed(12345)

test("values round-trip exactly", function()
    local _, C = setup()
    local samples = {
        false, true, 0, 1, 239, 240, 241, 65535, -1, -240, 9007199254740991, -9007199254740991,
        0.1, -0.0, 1 / 3, 1e300, -1e-300, 5e-324, 1e20, math.huge, -math.huge, 2 ^ 53, -(2 ^ 60),
        "", "a", allBytes(), string.rep("long ", 1000),
        {}, {1, 2, 3}, {a = 1, b = {c = {d = "deep"}}}, {[1] = "x", [3] = "sparse", [-1] = "neg", [0.5] = "frac"},
        {[true] = "yes", [false] = "no"}, {"repeat", "repeat", "repeat", key = "repeat"},
    }
    for i, value in ipairs(samples) do
        assert(deepEqual(roundTrip(C, value), value), "sample " .. i)
    end
    local decoded = roundTrip(C, nil)
    eq(decoded, nil)
    local nan = roundTrip(C, 0 / 0)
    assert(nan ~= nan, "NaN survives")
end)

test("random doubles keep every bit", function()
    local _, C = setup()
    for _ = 1, 2000 do
        local value = (math.random() - 0.5) * 10 ^ math.random(-300, 300)
        eq(roundTrip(C, value), value, "double")
    end
end)

test("repeated strings are stored once", function()
    local _, C = setup()
    local list = {}
    for i = 1, 200 do list[i] = {name = "Stormwind Guard", zone = "Elwynn Forest", level = i % 60} end
    local _, data = roundTrip(C, list)
    -- Without references each row repeats about 40 bytes of names; with them a
    -- row is the table header, four 2-byte references and a small integer.
    assert(#data < 200 * 16, "size " .. #data)
end)

test("unsupported values and limits are reported", function()
    local _, C = setup()
    local cycle = {}
    cycle.self = cycle
    local ok, failure = C:Serialize(cycle)
    assert(not ok and failure.code == "E_UNSUPPORTED")
    ok, failure = C:Serialize({fn = print})
    assert(not ok and failure.code == "E_UNSUPPORTED")
    ok, failure = C:Serialize({[{}] = 1})
    assert(not ok and failure.code == "E_UNSUPPORTED")
    local shared = {1}
    assert(C:Serialize({shared, shared}), "shared (acyclic) tables are fine")
    local deep = {}
    local cursor = deep
    for _ = 1, 40 do cursor.next = {}; cursor = cursor.next end
    ok, failure = C:Serialize(deep)
    assert(not ok and failure.code == "E_LIMIT", "default depth 32")
    local data = assert(C:Serialize(deep, {maxDepth = 64}))
    local decoded
    ok, decoded = C:Deserialize(data)
    assert(not ok and decoded.code == "E_LIMIT", "depth is limited on decode too")
    ok = C:Deserialize(data, {maxDepth = 64})
    assert(ok)
    local wide = {}
    for i = 1, 1000 do wide[i] = i end
    ok, failure = C:Deserialize(assert(C:Serialize(wide)), {maxItems = 999})
    assert(not ok and failure.code == "E_LIMIT")
    ok, failure = C:Serialize(1, {maxDepth = 0})
    assert(not ok and failure.code == "E_ARGUMENT")
end)

test("non-canonical encodings are rejected", function()
    local _, C = setup()
    local cases = {
        {"\1\3\5", "small integer in long form"},
        {"\1\4\0", "negative zero integer"},
        {"\1\3\128\0", "varint with a trailing zero group"},
        {"\1\3\240\129\0", "240 with a trailing zero group"},
        {"\1\8\0\2\6\1a\16\6\1a\17", "duplicate key"},
        {"\1\8\1\1\16\17\16", "array index in the hash part"},
        {"\1\8\1\1\16\18\16", "key n+1 in the hash part"},
        {"\1\16\16", "trailing data"},
        {"\2\16", "unknown format"},
        {"\1\9", "unknown tag"},
        {"\1\5\1\49", "integer written as float"},
        {"\1\5\4\48\120\49\48", "hex float"},
        {"\1\7\1", "string reference before definition"},
        {"\1\8\1\0\0", "nil in array part"},
    }
    for _, case in ipairs(cases) do
        local ok, failure = C:Deserialize(case[1])
        assert(not ok and failure.code == "E_MALFORMED", case[2])
    end
end)

test("corrupted serializations fail cleanly", function()
    local _, C = setup()
    local data = assert(C:Serialize({list = {1, 2, 3, "x", {y = 0.25}}, name = string.rep("n", 300), flag = true}))
    for length = 0, #data - 1 do
        local ok = C:Deserialize(data:sub(1, length))
        assert(not ok, "truncation at " .. length)
    end
    for _ = 1, 3000 do
        local position = math.random(1, #data)
        local mutated = data:sub(1, position - 1) .. string.char(math.random(0, 255)) .. data:sub(position + 1)
        local ok, value = C:Deserialize(mutated)
        assert(ok == true or (ok == nil and type(value) == "table" and value.code), "never throws")
    end
end)

test("deterministic output ignores insertion order", function()
    local _, C = setup()
    local a, b = {}, {}
    for i = 1, 50 do a["k" .. i] = i end
    for i = 50, 1, -1 do b["k" .. i] = i end
    a[true], b[true] = 1, 1
    a[2.5], b[2.5] = "x", "x"
    eq(assert(C:Serialize(a, {deterministic = true})), assert(C:Serialize(b, {deterministic = true})), "bytes")
end)

test("compression round-trips and shrinks repetitive data", function()
    local _, C = setup()
    local random = {}
    for i = 1, 5000 do random[i] = string.char(math.random(0, 255)) end
    local samples = {"", "a", "abcabcabcabc", string.rep("x", 100000), table.concat(random), allBytes():rep(50),
        string.rep("The quick brown fox. ", 2000)}
    local far = table.concat(random) .. string.rep("-", 70000) .. table.concat(random)
    samples[#samples + 1] = far
    for i, data in ipairs(samples) do
        local packed = assert(C:Compress(data))
        local unpacked = assert(C:Decompress(packed, {maxBytes = 1048576}))
        assert(unpacked == data, "sample " .. i)
        assert(#packed <= #data + 6, "never much bigger than stored")
    end
    assert(#assert(C:Compress(string.rep("x", 100000))) < 2000)
    assert(#assert(C:Compress(string.rep("The quick brown fox. ", 2000))) < 1500)
end)

test("decompression bombs stop before doing the work", function()
    local _, C = setup()
    local bomb = "\1" .. "\128\128\128\128\128\128\128\1" .. "\0"
    local ok, failure = C:Decompress(bomb)
    assert(not ok and failure.code == "E_LIMIT" or failure.code == "E_MALFORMED")
    local real = assert(C:Compress(string.rep("z", 2000000)))
    assert(#real < 40000)
    ok, failure = C:Decompress(real)
    assert(not ok and failure.code == "E_LIMIT", "default limit is 1 MiB")
    assert(C:Decompress(real, {maxBytes = 2000000}))
    ok, failure = C:Decompress(real, {maxBytes = 1999999})
    assert(not ok and failure.code == "E_LIMIT")
    ok, failure = C:Decompress(real, {maxBytes = 2 ^ 30})
    assert(not ok and failure.code == "E_ARGUMENT", "limit has a hard ceiling")
end)

local function varint(n)
    local out = {}
    repeat
        local b = n % 128
        n = math.floor((n - b) / 128)
        out[#out + 1] = string.char(n > 0 and b + 128 or b)
    until n == 0
    return table.concat(out)
end

test("crafted compressed streams are rejected quickly", function()
    local _, C = setup()
    local function malformed(data, label)
        local result, failure = C:Decompress(data)
        assert(result == nil and failure.code == "E_MALFORMED", label)
    end
    malformed("\1" .. varint(5) .. varint(1) .. "a" .. varint(2 ^ 40) .. varint(1), "match far past the declared size")
    local long = string.rep("a", 70000)
    malformed("\1" .. varint(70004) .. varint(70000) .. long .. varint(0) .. varint(66000), "distance beyond the window")
    malformed("\1" .. varint(4) .. varint(0) .. varint(0) .. varint(1), "match before any output")
    local packed = assert(C:Compress(string.rep("trailing ", 100)))
    malformed(packed .. "x", "trailing data")
    malformed("\0" .. varint(3) .. "ab", "stored length mismatch")
    malformed("\2" .. varint(0), "unknown method")
end)

test("corrupted compressed data fails cleanly", function()
    local _, C = setup()
    local packed = assert(C:Compress(string.rep("hello world ", 400) .. allBytes()))
    for length = 0, #packed - 1, 7 do
        assert(not C:Decompress(packed:sub(1, length)), "truncation at " .. length)
    end
    for _ = 1, 3000 do
        local position = math.random(1, #packed)
        local mutated = packed:sub(1, position - 1) .. string.char(math.random(0, 255)) .. packed:sub(position + 1)
        local result, failure = C:Decompress(mutated)
        assert(type(result) == "string" or (result == nil and failure.code), "never throws")
    end
end)

-- Roster-like records: the kind of data addons sync, where Huffman coding helps.
local function records(count)
    local classes = {"WARRIOR", "MAGE", "PRIEST", "ROGUE", "DRUID", "HUNTER", "WARLOCK", "PALADIN", "SHAMAN"}
    local list = {}
    for i = 1, count do
        list[i] = {name = "Player" .. i .. "-Realm", class = classes[i % 9 + 1], level = 60,
            gold = (i * 7919) % 99999, items = {(i * 31) % 30000, (i * 17) % 30000}, online = i % 3 == 0}
    end
    return list
end

test("Huffman coding shrinks records and decodes exactly", function()
    local _, C = setup()
    local data = assert(C:Serialize(records(400)))
    local packed = assert(C:Compress(data))
    eq(packed:byte(1), 3, "Huffman method chosen")
    assert(#packed < #data * 0.4, ("ratio %d / %d"):format(#packed, #data))
    eq(assert(C:Decompress(packed, {maxBytes = 1048576})), data)
    -- A literal run longer than the window, then repeats.
    local random = {}
    for i = 1, 70000 do random[i] = string.char(math.random(97, 102)) end
    local long = table.concat(random) .. data
    eq(assert(C:Decompress(assert(C:Compress(long)), {maxBytes = 1048576})), long)
    -- Data from before Huffman coding (method 1) still decodes.
    eq(assert(C:Decompress("\1" .. varint(8) .. varint(4) .. "abcd" .. varint(0) .. varint(4) .. varint(0))), "abcdabcd")
end)

test("crafted and corrupted Huffman streams fail cleanly", function()
    local _, C = setup()
    local function malformed(data, label)
        local result, failure = C:Decompress(data)
        assert(result == nil and failure.code == "E_MALFORMED", label)
    end
    malformed("\3" .. varint(10) .. string.rep("\17", 128), "over-full code lengths")
    malformed("\3" .. varint(10) .. string.rep("\0", 200), "no codes at all")
    local result, failure = C:Decompress("\3" .. varint(2 ^ 40))
    assert(not result and failure.code == "E_LIMIT", "size checked first")
    local packed = assert(C:Compress(assert(C:Serialize(records(200)))))
    eq(packed:byte(1), 3)
    malformed(packed .. "x", "trailing data")
    for length = 0, #packed - 1, 97 do
        assert(not C:Decompress(packed:sub(1, length)), "truncation at " .. length)
    end
    for _ = 1, 2000 do
        local position = math.random(1, #packed)
        local mutated = packed:sub(1, position - 1) .. string.char(math.random(0, 255)) .. packed:sub(position + 1)
        local value, problem = C:Decompress(mutated, {maxBytes = 1048576})
        assert(type(value) == "string" or (value == nil and problem.code), "never throws")
    end
end)

test("channel encoding is lossless and strict", function()
    local _, C = setup()
    local data = allBytes() .. "\0\1\0\1"
    local encoded = assert(C:EncodeChannel(data))
    assert(not encoded:find("\0", 1, true))
    eq(assert(C:DecodeChannel(encoded)), data)
    eq(C:EncodeChannel("plain"), "plain")
    for _, bad in ipairs({"a\0", "a\1", "a\1B"}) do
        local ok, failure = C:DecodeChannel(bad)
        assert(not ok and failure.code == "E_MALFORMED", bad)
    end
end)

test("printable encoding is lossless and strict", function()
    local _, C = setup()
    for _, data in ipairs({"", "a", "ab", "abc", allBytes()}) do
        local text = assert(C:EncodePrintable(data))
        assert(not text:find("[^%w%+/=]"))
        eq(assert(C:DecodePrintable(text)), data)
    end
    for _, bad in ipairs({"YQ=", "YR==", "Y===", "YQ==YQ==", "Y!=="}) do
        assert(not C:DecodePrintable(bad), bad)
    end
end)

test("pack and unpack combine both stages with limits", function()
    local _, C = setup()
    local value = {}
    for i = 1, 500 do value[i] = {id = i, name = "Item " .. (i % 10), tags = {"a", "b"}} end
    local packed = assert(C:Pack(value))
    local ok, decoded = C:Unpack(packed)
    assert(ok and deepEqual(decoded, value))
    assert(#packed < #assert(C:Serialize(value)), "compression helps")
    ok, decoded = C:Unpack(packed, {maxItems = 100})
    assert(not ok and decoded.code == "E_LIMIT")
    ok, decoded = C:Unpack(packed, {maxBytes = 1000})
    assert(not ok and decoded.code == "E_LIMIT")
end)

test("async work spreads across frames and matches the sync result", function()
    local world, C = setup()
    local value = {}
    for i = 1, 20000 do value[i] = {i, "row" .. i} end
    local packed, frames
    local start = world.now
    assert(C:PackAsync(value, {workPerFrame = 8192}, function(result, failure)
        assert(result, failure and failure.message)
        packed, frames = result, (world.now - start) / 0.05
    end))
    eq(packed, nil, "callback is not immediate")
    assert(world:runUntil(function() return packed end, 120))
    assert(frames > 5, "spread over " .. frames .. " frames")
    eq(packed, assert(C:Pack(value)))
    local unpacked
    assert(C:UnpackAsync(packed, {maxItems = 100000}, function(ok, result) unpacked = ok and result end))
    assert(world:runUntil(function() return unpacked end, 120))
    assert(deepEqual(unpacked, value))
    local falsy = "unset"
    assert(C:UnpackAsync(assert(C:Pack(false)), nil, function(ok, result) falsy = ok and result end))
    world:run(1)
    eq(falsy, false, "false is a valid unpacked value")
end)

test("async failures, cancellation and capacity", function()
    local world, C = setup()
    local failure
    assert(C:UnpackAsync("\1\5", nil, function(ok, result) failure = not ok and result end))
    world:run(1)
    eq(failure and failure.code, "E_MALFORMED")
    local called = false
    local handle = assert(C:PackAsync({1, 2, 3}, nil, function() called = true end))
    assert(C:CancelAsync(handle))
    world:run(1)
    eq(called, false)
    local again, notFound = C:CancelAsync(handle)
    assert(not again and notFound.code == "E_NOT_FOUND")
    local handles = {}
    for i = 1, 32 do handles[i] = assert(C:PackAsync(i, nil, function() end)) end
    local extra, full = C:PackAsync(33, nil, function() end)
    assert(not extra and full.code == "E_QUEUE_FULL")
    world:run(1)
    assert(C:PackAsync(34, nil, function() end), "capacity returns when jobs finish")
end)

-- A stand-in for C_EncodingUtil: only the wiring is tested here, not CBOR.
local function withNative(world, client)
    local store, count = {}, 0
    client.env.C_EncodingUtil = {
        SerializeCBOR = function(value) count = count + 1; store["cbor" .. count] = value; return "cbor" .. count end,
        DeserializeCBOR = function(text) local v = store[text]; if v == nil then error("bad cbor") end; return v end,
        CompressString = function(text) return "z" .. text end,
        DecompressString = function(text)
            if text == "zbomb" then return string.rep("b", 5000) end
            if text:sub(1, 1) ~= "z" then error("bad deflate") end
            return text:sub(2)
        end,
    }
end

test("native packing is opt-in on both ends", function()
    local world, C = setup()
    local client = world.clients[1]
    local ok, failure = C:Pack({1}, {native = true})
    assert(not ok and failure.code == "E_UNAVAILABLE", "no C_EncodingUtil")
    withNative(world, client)
    local packed = assert(C:Pack({a = 1}, {native = true}))
    eq(packed:byte(1), 2, "method byte marks native data")
    local decoded
    ok, decoded = C:Unpack(packed)
    assert(not ok and decoded.code == "E_UNSUPPORTED", "refused without allowNative")
    ok, decoded = C:Unpack(packed, {allowNative = true})
    assert(ok and decoded.a == 1)
    ok, decoded = C:Unpack(packed, {allowNative = true, maxBytes = 3})
    assert(not ok and decoded.code == "E_LIMIT", "compressed input size is checked")
    ok, decoded = C:Unpack("zbomb", {allowNative = true, maxBytes = 100})
    assert(not ok and decoded.code == "E_LIMIT", "output size is checked after native decompression")
    ok, decoded = C:Unpack("\2garbage", {allowNative = true})
    assert(not ok and decoded.code == "E_MALFORMED", "native errors are caught")
    ok, decoded = C:Unpack("\2zunknown", {allowNative = true})
    assert(not ok and decoded.code == "E_MALFORMED")
    local lua = assert(C:Pack({a = 1}))
    assert(lua:byte(1) ~= 2, "the Lua path is still the default")
    local async
    assert(C:UnpackAsync(packed, {allowNative = true}, function(done, value) async = done and value end))
    world:run(1)
    eq(async and async.a, 1, "async unpack handles native data")
end)

-- Wrath: Titan Reforged (38002). Its API set is unconfirmed, so it is tested in
-- two shapes: C_ChatInfo without the newer functions, and the pre-8.0 globals only.
local TITAN = {{name = "Titan", options = {}}, {name = "Titan (globals only)", options = {globalsOnly = true}}}

for _, shape in ipairs(TITAN) do
    test(shape.name .. ": the Lua path works and the native path reports E_UNAVAILABLE", function()
        local world = H.world(root, LIBSTUB)
        local client = world:client("Alice", FILES, H.titan(shape.options))
        local C = assert(client.env.LibStub("AuroCodec-1.0"), "loaded")
        local packed = assert(C:Pack({a = 1, b = {"x", "y"}}))
        local ok, value = C:Unpack(packed)
        assert(ok and value.a == 1 and value.b[2] == "y", "Lua round trip")
        local native, failure = C:Pack({1}, {native = true})
        assert(not native and failure.code == "E_UNAVAILABLE", "native pack")
        ok, failure = C:Unpack("zdata", {allowNative = true})
        assert(not ok and failure.code == "E_UNAVAILABLE", "native unpack")
        local async
        assert(C:PackAsync({1, 2, 3}, nil, function(result) async = result end))
        world:run(1)
        assert(async, "async still runs on C_Timer")
    end)
end


test("secret values are refused, never raised", function()
    local world = H.world(root, LIBSTUB)
    local client = world:client("Alice", FILES)
    local C = client.env.LibStub("AuroCodec-1.0")
    local s = H.secrets(client.env)
    local function failsWith(code, fn, ...)
        local ok, result, failure = pcall(fn, C, ...)
        assert(ok, "no raw error: " .. tostring(result))
        return result == nil and failure.code == code
    end
    assert(failsWith("E_UNSUPPORTED", C.Serialize, {1, s.text}), "secret value")
    assert(failsWith("E_UNSUPPORTED", C.Serialize, {[s.text] = 1, a = 2, b = 3}, {deterministic = true}),
        "secret key, before sorting")
    assert(failsWith("E_UNSUPPORTED", C.Pack, s.number), "secret number")
    for _, fn in ipairs({C.Deserialize, C.Decompress, C.Unpack, C.Compress, C.EncodeChannel, C.DecodeChannel,
                         C.EncodePrintable, C.DecodePrintable}) do
        assert(failsWith("E_ARGUMENT", fn, s.text), "secret input")
    end
    assert(failsWith("E_ARGUMENT", C.Unpack, "x", {maxBytes = s.number}), "secret limit")
    assert(failsWith("E_ARGUMENT", C.Serialize, 1, {maxDepth = s.number}), "secret option")
    assert(failsWith("E_ARGUMENT", C.UnpackAsync, s.text, nil, function() end), "secret async input")
end)

test("an upgrade refills the same limits table", function()
    local world = H.world(root, LIBSTUB)
    local client = world:client("Alice", FILES)
    local C = client.env.LibStub("AuroCodec-1.0")
    local limits = C.limits
    limits.stale = true
    H.upgrade(client.env, root .. FILES[1], "AuroCodec-1.0")
    assert(client.env.LibStub("AuroCodec-1.0") == C and C.limits == limits, "same tables")
    eq(limits.stale, nil, "stale fields are removed")
    eq(limits.maxDepth, 128, "values are refilled")
end)

suite.finish()
