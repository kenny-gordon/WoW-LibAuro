-- AuroCodec-1.0: serialization, compression and channel encoding with
-- hard limits on everything decoded from untrusted input.
local MAJOR, MINOR = "AuroCodec-1.0", 2
assert(LibStub, MAJOR .. " requires LibStub")
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

local unpack = unpack or table.unpack
local FORMAT = 1
local MAX_INTEGER = 9007199254740992 -- 2^53
local DEFAULT_DEPTH, MAX_DEPTH = 32, 128
local DEFAULT_ITEMS, MAX_ITEMS = 65536, 4194304
local DEFAULT_BYTES, MAX_BYTES = 1048576, 16777216
local MAX_REFS = 65536
local WINDOW, RING, MIN_MATCH, MAX_MATCH = 65535, 65536, 4, 65535
local WORK, DEFAULT_WORK_PER_FRAME, MAX_JOBS = 4096, 32768, 32
local SMALL = 16 -- tags 16..255 hold the integers 0..239
-- Packed data starts with a method byte: 0 stored, 1 LZ77, 3 LZ77 + Huffman
-- (all Lua), 2 native (C_EncodingUtil CBOR + Deflate).
local NATIVE_METHOD = 2
-- Computed, not written as a literal, so no interpreter can fold away the sign.
local NEGATIVE_ZERO = -1 / math.huge

-- A newer copy refills the same table, so callers that cached it stay current.
lib.limits = lib.limits or {}
for key in pairs(lib.limits) do lib.limits[key] = nil end
for key, value in pairs({maxDepth = MAX_DEPTH, maxItems = MAX_ITEMS, maxBytes = MAX_BYTES,
    defaultDepth = DEFAULT_DEPTH, defaultItems = DEFAULT_ITEMS, defaultBytes = DEFAULT_BYTES}) do lib.limits[key] = value end

local state = lib.state or {}
lib.state = state
state.serial = state.serial or 0
state.jobs = state.jobs or {}

local function err(code, message, retryable)
    return {code = code, message = message, retryable = retryable or false}
end

local function fail(code, message) error({codecError = err(code, message)}, 0) end

local function protect(fn, ...)
    local ok, a, b = pcall(fn, ...)
    if ok then return true, a, b end
    if type(a) == "table" and a.codecError then return false, a.codecError end
    error(a, 0)
end

-- Secret values (Retail 12.x) raise on most operations, so every public entry
-- point refuses them before touching them.
local function secret(...)
    if type(issecretvalue) ~= "function" then return false end
    for i = 1, select("#", ...) do
        if issecretvalue((select(i, ...))) then return true end
    end
    return false
end

-- Strings from outside: real strings only.
local function bytes(value) return type(value) == "string" and not secret(value) end

local function limit(value, default, maximum)
    if value == nil then return default end
    if secret(value) then return nil end
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0 or value < 1 or value > maximum then return nil end
    return value
end

local function varint(n)
    local bytes = {}
    repeat
        local b = n % 128
        n = math.floor((n - b) / 128)
        bytes[#bytes + 1] = n > 0 and b + 128 or b
    until n == 0
    return string.char(unpack(bytes))
end

-- Canonical little-endian base-128: at most eight groups, no trailing zero group.
local function readVarint(data, pos)
    local value, scale = 0, 1
    for i = 0, 7 do
        local b = data:byte(pos + i)
        if not b then fail("E_MALFORMED", "Unexpected end of data.") end
        if b < 128 then
            if b == 0 and i > 0 then fail("E_MALFORMED", "Non-canonical length.") end
            return value + b * scale, pos + i + 1
        end
        value, scale = value + (b - 128) * scale, scale * 128
    end
    fail("E_MALFORMED", "Length is too long.")
end

---------------------------------------------------------------------------
-- Serializer
---------------------------------------------------------------------------
local KEY_ORDER = {boolean = 1, number = 2, string = 3}
local function keyLess(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return KEY_ORDER[ta] < KEY_ORDER[tb] end
    if ta == "boolean" then return not a and b end
    return a < b
end

local function isInteger(value)
    return value == value and value % 1 == 0 and value > -MAX_INTEGER and value < MAX_INTEGER
        and not (value == 0 and 1 / value < 0)
end

local function writeValue(w, value, depth)
    w.work = w.work + 1
    if w.tick and w.work % WORK == 0 then w.tick() end
    if secret(value) then fail("E_UNSUPPORTED", "Secret values cannot be serialized.") end
    local out, kind = w.out, type(value)
    if kind == "nil" then out[#out + 1] = "\0"
    elseif kind == "boolean" then out[#out + 1] = value and "\2" or "\1"
    elseif kind == "number" then
        if isInteger(value) then
            if value >= 0 and value < 240 then out[#out + 1] = string.char(SMALL + value)
            elseif value >= 0 then out[#out + 1] = "\3" .. varint(value)
            else out[#out + 1] = "\4" .. varint(-value) end
        else
            local text
            if value ~= value then text = "nan"
            elseif value == math.huge then text = "inf"
            elseif value == -math.huge then text = "-inf"
            elseif value == 0 then text = "-0"
            else text = string.format("%.17g", value) end
            out[#out + 1] = "\5" .. varint(#text) .. text
        end
    elseif kind == "string" then
        local ref = w.refs[value]
        if ref then out[#out + 1] = "\7" .. varint(ref)
        else
            out[#out + 1] = "\6" .. varint(#value)
            out[#out + 1] = value
            if #value >= 2 and w.refCount < MAX_REFS then
                w.refCount = w.refCount + 1
                w.refs[value] = w.refCount
            end
        end
    elseif kind == "table" then
        if depth >= w.maxDepth then fail("E_LIMIT", "Table nesting exceeds maxDepth.") end
        if w.visiting[value] then fail("E_UNSUPPORTED", "Tables with cycles cannot be serialized.") end
        w.visiting[value] = true
        local n = 0
        while rawget(value, n + 1) ~= nil do n = n + 1 end
        local keys = {}
        for k in next, value do
            if secret(k) then fail("E_UNSUPPORTED", "Secret values cannot be serialized.") end
            if not (type(k) == "number" and k % 1 == 0 and k >= 1 and k <= n) then
                local kt = type(k)
                if kt ~= "string" and kt ~= "boolean" and kt ~= "number" then
                    fail("E_UNSUPPORTED", "Table keys must be strings, numbers or booleans.")
                end
                keys[#keys + 1] = k
            end
        end
        if w.deterministic then table.sort(keys, keyLess) end
        out[#out + 1] = "\8" .. varint(n) .. varint(#keys)
        for i = 1, n do writeValue(w, rawget(value, i), depth + 1) end
        for _, k in ipairs(keys) do
            writeValue(w, k, depth + 1)
            writeValue(w, rawget(value, k), depth + 1)
        end
        w.visiting[value] = nil
    else
        fail("E_UNSUPPORTED", "Cannot serialize a " .. kind .. ".")
    end
end

local function serialize(value, options, tick)
    local w = {out = {string.char(FORMAT)}, refs = {}, refCount = 0, visiting = {}, work = 0, tick = tick,
        maxDepth = options.maxDepth, deterministic = options.deterministic}
    writeValue(w, value, 0)
    return table.concat(w.out)
end

local function readValue(r, depth)
    r.work = r.work + 1
    if r.tick and r.work % WORK == 0 then r.tick() end
    local data = r.data
    local tag = data:byte(r.pos)
    if not tag then fail("E_MALFORMED", "Unexpected end of data.") end
    r.pos = r.pos + 1
    if tag >= SMALL then return tag - SMALL end
    if tag == 0 then return nil end
    if tag == 1 then return false end
    if tag == 2 then return true end
    if tag == 3 or tag == 4 then
        local n
        n, r.pos = readVarint(data, r.pos)
        if n >= MAX_INTEGER or (tag == 3 and n < 240) or (tag == 4 and n == 0) then
            fail("E_MALFORMED", "Non-canonical integer.")
        end
        return tag == 3 and n or -n
    end
    if tag == 5 then
        local length
        length, r.pos = readVarint(data, r.pos)
        if length < 1 or length > 32 then fail("E_MALFORMED", "Invalid number.") end
        local text = data:sub(r.pos, r.pos + length - 1)
        if #text ~= length then fail("E_MALFORMED", "Unexpected end of data.") end
        r.pos = r.pos + length
        if text == "nan" then return 0 / 0 end
        if text == "inf" then return math.huge end
        if text == "-inf" then return -math.huge end
        if text == "-0" then return NEGATIVE_ZERO end
        local n = text:match("^%-?%d+%.?%d*[eE]?[%+%-]?%d*$") and tonumber(text)
        if not n or n ~= n or n == math.huge or n == -math.huge or isInteger(n) then
            fail("E_MALFORMED", "Invalid number.")
        end
        return n
    end
    if tag == 6 then
        local length
        length, r.pos = readVarint(data, r.pos)
        if length > #data - r.pos + 1 then fail("E_MALFORMED", "Unexpected end of data.") end
        local text = data:sub(r.pos, r.pos + length - 1)
        r.pos = r.pos + length
        if length >= 2 and r.refCount < MAX_REFS then
            r.refCount = r.refCount + 1
            r.refs[r.refCount] = text
        end
        return text
    end
    if tag == 7 then
        local index
        index, r.pos = readVarint(data, r.pos)
        local text = r.refs[index]
        if not text then fail("E_MALFORMED", "Invalid string reference.") end
        return text
    end
    if tag == 8 then
        if depth >= r.maxDepth then fail("E_LIMIT", "Table nesting exceeds maxDepth.") end
        local n, h
        n, r.pos = readVarint(data, r.pos)
        h, r.pos = readVarint(data, r.pos)
        r.items = r.items + n + h
        if r.items > r.maxItems then fail("E_LIMIT", "Value has more than maxItems entries.") end
        if n + 2 * h > #data - r.pos + 1 then fail("E_MALFORMED", "Unexpected end of data.") end
        local t = {}
        for i = 1, n do
            local v = readValue(r, depth + 1)
            if v == nil then fail("E_MALFORMED", "Nil inside an array.") end
            t[i] = v
        end
        for _ = 1, h do
            local k = readValue(r, depth + 1)
            local kt = type(k)
            if (kt ~= "string" and kt ~= "number" and kt ~= "boolean") or k ~= k
                or (kt == "number" and k % 1 == 0 and k >= 1 and k <= n + 1) or rawget(t, k) ~= nil then
                fail("E_MALFORMED", "Invalid or duplicate table key.")
            end
            local v = readValue(r, depth + 1)
            if v == nil then fail("E_MALFORMED", "Nil table value.") end
            t[k] = v
        end
        return t
    end
    fail("E_MALFORMED", "Unknown type tag.")
end

local function deserialize(data, limits, tick)
    if data:byte(1) ~= FORMAT then fail("E_MALFORMED", "Unknown serialization format.") end
    local r = {data = data, pos = 2, refs = {}, refCount = 0, items = 0, work = 0, tick = tick,
        maxDepth = limits.maxDepth, maxItems = limits.maxItems}
    local value = readValue(r, 0)
    if r.pos ~= #data + 1 then fail("E_MALFORMED", "Trailing data.") end
    return value
end

---------------------------------------------------------------------------
-- Compression. compress finds LZ77 tokens: a literal run, then (unless the
-- output is complete) a match of MIN_MATCH or more bytes from the last
-- WINDOW. The tokens are written two ways and the smaller result is kept:
--   method 1: varints, simple and fast to decode;
--   method 3: the same tokens Huffman coded, like Deflate (about a third
--             smaller on typical serialized data).
-- Stored (method 0) is used when neither is smaller than the input.
---------------------------------------------------------------------------
local LZ_METHOD, HUFFMAN_METHOD = 1, 3
local MAX_BITS = 15
-- Alphabets: literal bytes, and number codes for literal runs, match lengths
-- and distances. A number below 4 is its own code; a larger one is coded by
-- its top two bits, with the rest sent as extra bits (as in Deflate). Runs
-- reach MAX_BYTES = 2^24, the largest number, which needs code 48.
local LITERALS, NUMBERS = 256, 50

local function tokenize(data, tick)
    local n = #data
    local runs, starts, lengths, distances = {}, {}, {}, {}
    local head, prev = {}, {}
    local litStart, i, rotate, last, work = 1, 1, WINDOW, n - MIN_MATCH + 1, 0
    while i <= last do
        work = work + 1
        if tick and work % WORK == 0 then tick() end
        if i >= rotate then prev, head, rotate = head, {}, i + WINDOW end
        local key = data:sub(i, i + MIN_MATCH - 1)
        local candidate = head[key] or prev[key]
        head[key] = i
        if candidate and i - candidate <= WINDOW then
            local length, maxLength = MIN_MATCH, math.min(MAX_MATCH, n - i + 1)
            while length + 16 <= maxLength
                and data:sub(candidate + length, candidate + length + 15) == data:sub(i + length, i + length + 15) do
                length = length + 16
            end
            while length < maxLength and data:byte(candidate + length) == data:byte(i + length) do
                length = length + 1
            end
            local t = #runs + 1
            runs[t], starts[t], lengths[t], distances[t] = i - litStart, litStart, length, i - candidate
            for j = i + 1, math.min(i + length - 1, last, i + 32) do head[data:sub(j, j + MIN_MATCH - 1)] = j end
            i = i + length
            litStart = i
        else
            i = i + 1
        end
    end
    local t = #runs + 1
    runs[t], starts[t] = n - litStart + 1, litStart
    return runs, starts, lengths, distances
end

local function encodeLZ(data, runs, starts, lengths, distances)
    local out = {string.char(LZ_METHOD), varint(#data)}
    for t = 1, #runs do
        out[#out + 1] = varint(runs[t])
        out[#out + 1] = data:sub(starts[t], starts[t] + runs[t] - 1)
        if lengths[t] then
            out[#out + 1] = varint(lengths[t] - MIN_MATCH)
            out[#out + 1] = varint(distances[t])
        end
    end
    return table.concat(out)
end

-- Number code and its extra bits: below 4 the number itself; otherwise
-- 2 * floor(log2 x) plus the bit under the top one, then the bits below that.
local function numberCode(x)
    if x < 4 then return x, 0, 0 end
    local top, power = 1, 2
    while power * 2 <= x do top, power = top + 1, power * 2 end
    local half = power / 2
    local second = x - power >= half and 1 or 0
    return 2 * top + second, top - 1, x - power - second * half
end

-- Huffman code lengths of at most MAX_BITS for the counts; symbols that never
-- occur get 0. If the tree is too deep, the counts are flattened and it is
-- built again.
local function codeLengths(counts, size)
    while true do
        local leaves = {}
        for s = 0, size - 1 do
            if (counts[s] or 0) > 0 then leaves[#leaves + 1] = {weight = counts[s], symbol = s} end
        end
        local lengths = {}
        for s = 0, size - 1 do lengths[s] = 0 end
        if #leaves == 1 then lengths[leaves[1].symbol] = 1 end
        if #leaves <= 1 then return lengths end
        table.sort(leaves, function(a, b)
            return a.weight < b.weight or (a.weight == b.weight and a.symbol < b.symbol)
        end)
        -- Two queues: sorted leaves and merged nodes, which come out in order.
        local merged, li, mi = {}, 1, 1
        local function take()
            local leaf, node = leaves[li], merged[mi]
            if leaf and (not node or leaf.weight <= node.weight) then li = li + 1; return leaf end
            mi = mi + 1
            return node
        end
        for _ = 1, #leaves - 1 do
            local a, b = take(), take()
            local node = {weight = a.weight + b.weight}
            a.parent, b.parent = node, node
            merged[#merged + 1] = node
        end
        local deepest = 0
        for _, leaf in ipairs(leaves) do
            local depth, node = 0, leaf
            while node.parent do depth, node = depth + 1, node.parent end
            lengths[leaf.symbol] = depth
            if depth > deepest then deepest = depth end
        end
        if deepest <= MAX_BITS then return lengths end
        for s = 0, size - 1 do
            if (counts[s] or 0) > 0 then counts[s] = math.floor(counts[s] / 2) + 1 end
        end
    end
end

-- Canonical codes (as in Deflate), bit-reversed because bits are written
-- lowest first.
local function canonicalCodes(lengths, size)
    local perLength, next = {}, {}
    for len = 0, MAX_BITS do perLength[len] = 0 end
    for s = 0, size - 1 do perLength[lengths[s]] = perLength[lengths[s]] + 1 end
    perLength[0] = 0
    local code = 0
    for len = 1, MAX_BITS do
        code = (code + perLength[len - 1]) * 2
        next[len] = code
    end
    local codes = {}
    for s = 0, size - 1 do
        local len = lengths[s]
        if len > 0 then
            local value, reversed = next[len], 0
            next[len] = value + 1
            for _ = 1, len do
                local bit = value % 2
                reversed, value = reversed * 2 + bit, (value - bit) / 2
            end
            codes[s] = reversed
        end
    end
    return codes
end

local function encodeHuffman(data, runs, starts, lengths, distances, tick)
    local alphabets = {{size = LITERALS, counts = {}}, {size = NUMBERS, counts = {}},
        {size = NUMBERS, counts = {}}, {size = NUMBERS, counts = {}}}
    local L, R, M, D = alphabets[1], alphabets[2], alphabets[3], alphabets[4]
    local function count(alphabet, symbol) alphabet.counts[symbol] = (alphabet.counts[symbol] or 0) + 1 end
    for t = 1, #runs do
        count(R, (numberCode(runs[t])))
        for k = starts[t], starts[t] + runs[t] - 1 do count(L, data:byte(k)) end
        if lengths[t] then
            count(M, (numberCode(lengths[t] - MIN_MATCH)))
            count(D, (numberCode(distances[t])))
        end
        if tick and t % WORK == 0 then tick() end
    end
    local out, buffer, buffered = {string.char(HUFFMAN_METHOD), varint(#data)}, {}, 0
    local acc, bits = 0, 0
    local function write(value, n)
        acc, bits = acc + value * 2 ^ bits, bits + n
        while bits >= 8 do
            local b = acc % 256
            acc, bits = (acc - b) / 256, bits - 8
            buffered = buffered + 1
            buffer[buffered] = b
            if buffered == WORK then
                out[#out + 1] = string.char(unpack(buffer, 1, buffered))
                buffered = 0
            end
        end
    end
    for _, alphabet in ipairs(alphabets) do
        alphabet.lengths = codeLengths(alphabet.counts, alphabet.size)
        alphabet.codes = canonicalCodes(alphabet.lengths, alphabet.size)
        for s = 0, alphabet.size - 1 do write(alphabet.lengths[s], 4) end
    end
    local function symbol(alphabet, s) write(alphabet.codes[s], alphabet.lengths[s]) end
    local function number(alphabet, x)
        local code, extraBits, extra = numberCode(x)
        symbol(alphabet, code)
        if extraBits > 0 then write(extra, extraBits) end
    end
    for t = 1, #runs do
        number(R, runs[t])
        for k = starts[t], starts[t] + runs[t] - 1 do symbol(L, data:byte(k)) end
        if lengths[t] then
            number(M, lengths[t] - MIN_MATCH)
            number(D, distances[t])
        end
        if tick and t % WORK == 0 then tick() end
    end
    if bits > 0 then write(0, 8 - bits) end
    if buffered > 0 then out[#out + 1] = string.char(unpack(buffer, 1, buffered)) end
    return table.concat(out)
end

local function compress(data, tick)
    local runs, starts, lengths, distances = tokenize(data, tick)
    local best = "\0" .. varint(#data) .. data
    local lz = encodeLZ(data, runs, starts, lengths, distances)
    if #lz < #best then best = lz end
    -- The Huffman tables cost about 200 bytes, so tiny inputs skip them.
    if #lz > 256 then
        local huffman = encodeHuffman(data, runs, starts, lengths, distances, tick)
        if #huffman < #best then best = huffman end
    end
    return best
end

-- Shared by both decoders: put appends a byte, copy a back-reference (read
-- from a ring buffer), count says how many bytes are out. Output is built in
-- chunks of WORK bytes. Closures over locals keep the byte loop fast.
local function newOutput(total, tick)
    local ring, chunks, buffer, count, buffered = {}, {}, {}, 0, 0
    local function put(b)
        ring[count % RING] = b
        count, buffered = count + 1, buffered + 1
        buffer[buffered] = b
        if buffered == WORK then
            chunks[#chunks + 1] = string.char(unpack(buffer, 1, buffered))
            buffered = 0
            if tick then tick() end
        end
    end
    local function copy(length, distance)
        if distance < 1 or distance > count or distance > WINDOW or count + length > total then
            fail("E_MALFORMED", "Invalid match.")
        end
        for _ = 1, length do put(ring[(count - distance) % RING]) end
    end
    local function finish()
        if buffered > 0 then chunks[#chunks + 1] = string.char(unpack(buffer, 1, buffered)) end
        return table.concat(chunks)
    end
    return put, copy, function() return count end, finish
end

local function decompressLZ(data, pos, total, tick)
    local put, copy, count, finish = newOutput(total, tick)
    local size, work = #data, 0
    while true do
        local literal
        literal, pos = readVarint(data, pos)
        if count() + literal > total or pos + literal - 1 > size then fail("E_MALFORMED", "Literal overruns the data.") end
        for k = pos, pos + literal - 1 do put(data:byte(k)) end
        pos = pos + literal
        if count() == total then break end
        local length, distance
        length, pos = readVarint(data, pos)
        distance, pos = readVarint(data, pos)
        copy(length + MIN_MATCH, distance)
        work = work + 1
        if tick and work % WORK == 0 then tick() end
    end
    if pos ~= size + 1 then fail("E_MALFORMED", "Trailing data.") end
    return finish()
end

-- Decoding table for canonical code lengths: counts per length and the
-- symbols in code order. Over-full length sets are malformed.
local function decodeTable(lengths, size)
    local perLength, offsets, symbols = {}, {}, {}
    for len = 1, MAX_BITS do perLength[len] = 0 end
    for s = 0, size - 1 do
        if lengths[s] > 0 then perLength[lengths[s]] = perLength[lengths[s]] + 1 end
    end
    local left, offset = 1, 0
    for len = 1, MAX_BITS do
        left = left * 2 - perLength[len]
        if left < 0 then fail("E_MALFORMED", "Invalid code lengths.") end
        offsets[len], offset = offset, offset + perLength[len]
    end
    for s = 0, size - 1 do
        local len = lengths[s]
        if len > 0 then
            symbols[offsets[len]] = s
            offsets[len] = offsets[len] + 1
        end
    end
    return {perLength = perLength, symbols = symbols}
end

local function decompressHuffman(data, pos, total, tick)
    local put, copy, count, finish = newOutput(total, tick)
    local size, work = #data, 0
    local byte, bitsLeft = 0, 0
    local function bit()
        if bitsLeft == 0 then
            if pos > size then fail("E_MALFORMED", "Unexpected end of data.") end
            byte, bitsLeft = data:byte(pos), 8
            pos = pos + 1
        end
        local b = byte % 2
        byte, bitsLeft = (byte - b) / 2, bitsLeft - 1
        return b
    end
    local function read(n)
        local value, scale = 0, 1
        for _ = 1, n do value, scale = value + bit() * scale, scale * 2 end
        return value
    end
    local tables = {}
    for i, size in ipairs({LITERALS, NUMBERS, NUMBERS, NUMBERS}) do
        local lengths = {}
        for s = 0, size - 1 do lengths[s] = read(4) end
        tables[i] = decodeTable(lengths, size)
    end
    local L, R, M, D = tables[1], tables[2], tables[3], tables[4]
    local function symbol(t)
        local code, first, index, perLength = 0, 0, 0, t.perLength
        for len = 1, MAX_BITS do
            code = code + bit()
            local n = perLength[len]
            if code - first < n then return t.symbols[index + code - first] end
            index, first, code = index + n, (first + n) * 2, code * 2
        end
        fail("E_MALFORMED", "Invalid code.")
    end
    local function number(t)
        local code = symbol(t)
        if code < 4 then return code end
        local top = math.floor(code / 2)
        if top > 24 then fail("E_MALFORMED", "Invalid number code.") end
        local power = 2 ^ top
        return power + (code % 2) * power / 2 + read(top - 1)
    end
    while true do
        local literal = number(R)
        if count() + literal > total then fail("E_MALFORMED", "Literal overruns the data.") end
        for _ = 1, literal do put(symbol(L)) end
        if count() == total then break end
        local length = number(M) + MIN_MATCH
        copy(length, number(D))
        work = work + 1
        if tick and work % WORK == 0 then tick() end
    end
    if pos ~= size + 1 or byte ~= 0 then fail("E_MALFORMED", "Trailing data.") end
    return finish()
end

local function decompress(data, maxBytes, tick)
    local method = data:byte(1)
    if method ~= 0 and method ~= LZ_METHOD and method ~= HUFFMAN_METHOD then
        fail("E_MALFORMED", "Unknown compression method.")
    end
    local total, pos = readVarint(data, 2)
    if total > maxBytes then fail("E_LIMIT", "Decompressed size exceeds maxBytes.") end
    if method == 0 then
        if #data - pos + 1 ~= total then fail("E_MALFORMED", "Stored length mismatch.") end
        return data:sub(pos)
    end
    if method == LZ_METHOD then return decompressLZ(data, pos, total, tick) end
    return decompressHuffman(data, pos, total, tick)
end

---------------------------------------------------------------------------
-- Channel and printable encodings
---------------------------------------------------------------------------
local ESCAPE = "\001"

local function encodeChannel(data)
    if not data:find(ESCAPE, 1, true) and not data:find("\0", 1, true) then return data end
    local out = {}
    for i = 1, #data do
        local b = data:byte(i)
        out[i] = (b == 0 or b == 1) and ESCAPE .. string.char(b + 64) or string.char(b)
    end
    return table.concat(out)
end

local function decodeChannel(text)
    if text:find("\0", 1, true) then return nil end
    if not text:find(ESCAPE, 1, true) then return text end
    local bad = false
    local decoded = text:gsub(ESCAPE .. "(.?)", function(c)
        local b = c ~= "" and c:byte() - 64
        if b == 0 or b == 1 then return string.char(b) end
        bad = true
        return ""
    end)
    if bad then return nil end
    return decoded
end

local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local values = {}
for i = 1, #alphabet do values[alphabet:sub(i, i)] = i - 1 end

local function encodePrintable(text)
    local result = {}
    for i = 1, #text, 3 do
        local a, b, c = text:byte(i, i + 2)
        local n = a * 65536 + (b or 0) * 256 + (c or 0)
        local x, y = math.floor(n / 262144) % 64, math.floor(n / 4096) % 64
        local z, w = math.floor(n / 64) % 64, n % 64
        result[#result + 1] = alphabet:sub(x + 1, x + 1) .. alphabet:sub(y + 1, y + 1)
            .. (b and alphabet:sub(z + 1, z + 1) or "=")
            .. (c and alphabet:sub(w + 1, w + 1) or "=")
    end
    return table.concat(result)
end

-- Strict: only canonical padded base64 is accepted.
local function decodePrintable(text)
    if #text % 4 ~= 0 then return nil end
    local result = {}
    for i = 1, #text, 4 do
        local a, b, c, d = text:sub(i, i), text:sub(i + 1, i + 1), text:sub(i + 2, i + 2), text:sub(i + 3, i + 3)
        local x, y, z, w = values[a], values[b], values[c], values[d]
        if not x or not y or (not z and c ~= "=") or (not w and d ~= "=")
            or (c == "=" and (d ~= "=" or y % 16 ~= 0))
            or (d == "=" and c ~= "=" and z % 4 ~= 0)
            or ((c == "=" or d == "=") and i + 3 ~= #text) then return nil end
        local n = x * 262144 + y * 4096 + (z or 0) * 64 + (w or 0)
        result[#result + 1] = string.char(math.floor(n / 65536) % 256)
            .. (z and string.char(math.floor(n / 256) % 256) or "")
            .. (w and string.char(n % 256) or "")
    end
    return table.concat(result)
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------
local function serializeOptions(options)
    if options ~= nil and type(options) ~= "table" then return nil end
    options = options or {}
    if secret(options.deterministic, options.native) then return nil end
    local depth = limit(options.maxDepth, DEFAULT_DEPTH, MAX_DEPTH)
    if not depth or (options.deterministic ~= nil and type(options.deterministic) ~= "boolean")
        or (options.native ~= nil and type(options.native) ~= "boolean") then return nil end
    return {maxDepth = depth, deterministic = options.deterministic, native = options.native}
end

local function decodeLimits(limits)
    if limits ~= nil and type(limits) ~= "table" then return nil end
    limits = limits or {}
    if secret(limits.allowNative) then return nil end
    local depth = limit(limits.maxDepth, DEFAULT_DEPTH, MAX_DEPTH)
    local items = limit(limits.maxItems, DEFAULT_ITEMS, MAX_ITEMS)
    local bytes = limit(limits.maxBytes, DEFAULT_BYTES, MAX_BYTES)
    if not depth or not items or not bytes
        or (limits.allowNative ~= nil and type(limits.allowNative) ~= "boolean") then return nil end
    return {maxDepth = depth, maxItems = items, maxBytes = bytes, allowNative = limits.allowNative}
end

local BAD_OPTIONS = err("E_ARGUMENT", "Invalid options or limits.")

function lib:Serialize(value, options)
    options = serializeOptions(options)
    if not options then return nil, BAD_OPTIONS end
    local ok, result = protect(serialize, value, options)
    if not ok then return nil, result end
    return result
end

function lib:Deserialize(data, limits)
    limits = decodeLimits(limits)
    if not limits or not bytes(data) then return nil, BAD_OPTIONS end
    if #data > limits.maxBytes then return nil, err("E_LIMIT", "Input exceeds maxBytes.") end
    local ok, value = protect(deserialize, data, limits)
    if not ok then return nil, value end
    return true, value
end

function lib:Compress(data)
    if not bytes(data) then return nil, BAD_OPTIONS end
    if #data > MAX_BYTES then return nil, err("E_LIMIT", "Input exceeds the compression limit.") end
    return compress(data)
end

function lib:Decompress(data, limits)
    limits = decodeLimits(limits)
    if not limits or not bytes(data) then return nil, BAD_OPTIONS end
    local ok, result = protect(decompress, data, limits.maxBytes)
    if not ok then return nil, result end
    return result
end

---------------------------------------------------------------------------
-- Native fast path: C_EncodingUtil (CBOR + Deflate) where the client has it.
-- Faster and usually smaller, but its decoder has no output limit, so it is
-- only used for decoding when the caller passes allowNative.
---------------------------------------------------------------------------
local function nativeAvailable()
    local util = C_EncodingUtil
    return type(util) == "table" and type(util.SerializeCBOR) == "function"
        and type(util.DeserializeCBOR) == "function" and type(util.CompressString) == "function"
        and type(util.DecompressString) == "function"
end

local function deflate()
    return Enum and Enum.CompressionMethod and Enum.CompressionMethod.Deflate or 0
end

local function packNative(value)
    if not nativeAvailable() then fail("E_UNAVAILABLE", "C_EncodingUtil is not available on this client.") end
    local ok, packed = pcall(function()
        return C_EncodingUtil.CompressString(C_EncodingUtil.SerializeCBOR(value), deflate())
    end)
    if not ok or type(packed) ~= "string" then fail("E_UNSUPPORTED", "C_EncodingUtil could not pack the value: " .. tostring(packed)) end
    return string.char(NATIVE_METHOD) .. packed
end

local function unpackNative(data, limits)
    if not limits.allowNative then
        fail("E_UNSUPPORTED", "Natively packed data is decoded only with allowNative = true.")
    end
    if not nativeAvailable() then fail("E_UNAVAILABLE", "C_EncodingUtil is not available on this client.") end
    if #data - 1 > limits.maxBytes then fail("E_LIMIT", "Input exceeds maxBytes.") end
    local ok, raw = pcall(C_EncodingUtil.DecompressString, data:sub(2), deflate())
    if not ok or type(raw) ~= "string" then fail("E_MALFORMED", "Native decompression failed.") end
    -- The client has already allocated the output; this only stops further work.
    if #raw > limits.maxBytes then fail("E_LIMIT", "Decompressed size exceeds maxBytes.") end
    local value
    ok, value = pcall(C_EncodingUtil.DeserializeCBOR, raw)
    if not ok then fail("E_MALFORMED", "Native deserialization failed.") end
    return value
end

local function pack(value, options, tick)
    if options.native then return packNative(value) end
    local serialized = serialize(value, options, tick)
    if #serialized > MAX_BYTES then fail("E_LIMIT", "Serialized value exceeds the compression limit.") end
    return compress(serialized, tick)
end

local function unpackValue(data, limits, tick)
    if data:byte(1) == NATIVE_METHOD then return unpackNative(data, limits) end
    return deserialize(decompress(data, limits.maxBytes, tick), limits, tick)
end

function lib:Pack(value, options)
    options = serializeOptions(options)
    if not options then return nil, BAD_OPTIONS end
    local ok, result = protect(pack, value, options)
    if not ok then return nil, result end
    return result
end

function lib:Unpack(data, limits)
    limits = decodeLimits(limits)
    if not limits or not bytes(data) then return nil, BAD_OPTIONS end
    local ok, value = protect(unpackValue, data, limits)
    if not ok then return nil, value end
    return true, value
end

function lib:EncodeChannel(data)
    if not bytes(data) then return nil, BAD_OPTIONS end
    return encodeChannel(data)
end

function lib:DecodeChannel(text)
    if not bytes(text) then return nil, BAD_OPTIONS end
    local decoded = decodeChannel(text)
    if not decoded then return nil, err("E_MALFORMED", "Invalid channel encoding.") end
    return decoded
end

function lib:EncodePrintable(data)
    if not bytes(data) then return nil, BAD_OPTIONS end
    return encodePrintable(data)
end

function lib:DecodePrintable(text)
    if not bytes(text) then return nil, BAD_OPTIONS end
    local decoded = decodePrintable(text)
    if not decoded then return nil, err("E_MALFORMED", "Invalid printable encoding.") end
    return decoded
end

---------------------------------------------------------------------------
-- Asynchronous work: runs in a coroutine, resumed on later frames, so large
-- values never stall a frame. Callbacks always run on a later frame.
---------------------------------------------------------------------------
-- WoW runs Lua 5.1, which cannot yield across pcall, metamethods or C calls
-- (gsub callbacks, table.sort comparators). The work functions call tick only
-- from plain Lua loops; keep it that way. The offline tests run on Lua 5.4,
-- which allows such yields, so they would not catch a regression here.
local function runAsync(body, onSuccess, onFailure, workPerFrame)
    local active = 0
    for _ in pairs(state.jobs) do active = active + 1 end
    if active >= MAX_JOBS then return nil, err("E_QUEUE_FULL", "Too many codec jobs are running.", true) end
    state.serial = state.serial + 1
    local handle = "C" .. state.serial
    local job = {}
    job.co = coroutine.create(function() return body(coroutine.yield) end)
    state.jobs[handle] = job
    local resumes = math.max(1, math.floor(workPerFrame / WORK))
    local function deliver(fn, value)
        local ok, failure = pcall(fn, value)
        if not ok then geterrorhandler()(failure) end
    end
    local function step()
        if state.jobs[handle] ~= job then return end
        for _ = 1, resumes do
            local ok, result = coroutine.resume(job.co)
            if coroutine.status(job.co) == "dead" then
                state.jobs[handle] = nil
                if ok then deliver(onSuccess, result)
                elseif type(result) == "table" and result.codecError then deliver(onFailure, result.codecError)
                else
                    geterrorhandler()(result)
                    deliver(onFailure, err("E_INTERNAL", tostring(result)))
                end
                return
            end
        end
        C_Timer.After(0, step)
    end
    C_Timer.After(0, step)
    return handle
end

local function asyncArgs(callback, options)
    return type(callback) == "function" and (options == nil or type(options) == "table")
        and limit(options and options.workPerFrame, DEFAULT_WORK_PER_FRAME, 16777216)
end

-- callback(packed) or callback(nil, failure)
function lib:PackAsync(value, options, callback)
    local work = asyncArgs(callback, options)
    local parsed = serializeOptions(options and {maxDepth = options.maxDepth, deterministic = options.deterministic,
        native = options.native})
    if not work or not parsed then return nil, BAD_OPTIONS end
    return runAsync(function(tick) return pack(value, parsed, tick) end,
        function(packed) callback(packed) end, function(failure) callback(nil, failure) end, work)
end

-- callback(true, value) or callback(nil, failure)
function lib:UnpackAsync(data, limits, callback)
    local work = asyncArgs(callback, limits)
    local parsed = decodeLimits(limits and {maxDepth = limits.maxDepth, maxItems = limits.maxItems,
        maxBytes = limits.maxBytes, allowNative = limits.allowNative})
    if not work or not parsed or not bytes(data) then return nil, BAD_OPTIONS end
    return runAsync(function(tick) return unpackValue(data, parsed, tick) end,
        function(value) callback(true, value) end, function(failure) callback(nil, failure) end, work)
end

function lib:CancelAsync(handle)
    if not state.jobs[handle] then return nil, err("E_NOT_FOUND", "Job is not running.") end
    state.jobs[handle] = nil
    return true
end
