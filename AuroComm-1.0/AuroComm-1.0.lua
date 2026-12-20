-- AuroComm-1.0: defensive multipart addon-message transport.
local MAJOR, MINOR = "AuroComm-1.0", 3
assert(LibStub, MAJOR .. " requires LibStub")
local Throttle = LibStub("AuroThrottle-1.0", true)
assert(Throttle, MAJOR .. " requires AuroThrottle-1.0")
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

local endpoints = lib.endpoints or {}
lib.endpoints = endpoints
local state = lib.state or {}
lib.state = state

local WIRE = "W1"
local MAX_MESSAGE, DEFAULT_MESSAGE, MAX_TOTAL = 2097152, 262144, 4194304
-- The longest data header: "W1|D|" + id(32) + index(5) + bytes(7) + digest(8)
-- + type(16) + receipt(1) + protocol(4), each followed by "|".
local PACKET, MAX_HEADER, MAX_ID = 255, 85, 32
-- Every fragment but the last carries at least MIN_FRAGMENT payload bytes, even
-- when every byte needs escaping, which bounds how many parts a sender may claim.
local MIN_FRAGMENT = math.floor((PACKET - MAX_HEADER) / 2)
local MAX_PARTS = math.ceil(MAX_MESSAGE / MIN_FRAGMENT)
local MAX_QUEUE, HASH_WORK = 64, 4096
-- One sender may hold only a share of the incoming pool, so a single peer
-- declaring large transfers cannot starve everyone else.
local MAX_SENDER_TRANSFERS, MAX_SENDER_BYTES = 8, MAX_MESSAGE
local TIMEOUT, RETENTION, PACING, EXPRESS_INFLIGHT = 120, 300, 0.25, 4
local PRIORITY = {ALERT = true, NORMAL = true, BULK = true}
-- Group channels share the throttle's per-prefix allowance; whispers outside
-- instances are limited only by pacing. Lifetimes assume the slower rate.
local PREFIX_BURST, PREFIX_RATE = Throttle.limits.prefixBurst, Throttle.limits.prefixRate
local SLOWEST = math.max(PACING, 1 / PREFIX_RATE)
local MAX_REJECTED, MAX_RECENT = 1024, 1024
-- Incoming packet rate per sender: RATE_BURST packets, refilled at RATE_REFILL
-- per second, for at most MAX_RATE_PEERS senders.
local RATE_BURST, RATE_REFILL, MAX_RATE_PEERS = 40, 20, 1000
-- Version service: replies per peer at most every VERSION_REPLY_GAP seconds;
-- a query collects replies for VERSION_WINDOW seconds after it is sent.
local VERSION_REPLY_GAP, VERSION_WINDOW = 5, 15
local CHANNEL = {
    WHISPER = true, GUILD = true, OFFICER = true, PARTY = true, RAID = true, INSTANCE_CHAT = true,
}

-- A newer copy refills the same table, so callers that cached it stay current.
lib.limits = lib.limits or {}
for key in pairs(lib.limits) do lib.limits[key] = nil end
for key, value in pairs({packet = PACKET, maxMessage = MAX_MESSAGE, defaultMessage = DEFAULT_MESSAGE,
    maxTotal = MAX_TOTAL, maxQueue = MAX_QUEUE, pacing = PACING, timeout = TIMEOUT}) do lib.limits[key] = value end

local function err(code, message, retryable)
    return {code = code, message = message, retryable = retryable or false}
end

-- The least time the remaining packets can take: never faster than the
-- pacing, and never faster than the prefix allowance unless the traffic is
-- exempt from it (whispers outside instances), matching AuroThrottle.
local function minimumSeconds(channel, packets)
    local paced = (packets - 1) * PACING
    if channel == "WHISPER" and not (IsInInstance and IsInInstance()) then return paced end
    return math.max(paced, (packets - PREFIX_BURST) / PREFIX_RATE)
end

state.callbackQueue = state.callbackQueue or {}
local function later(fn, value, context)
    if not fn then return end
    state.callbackQueue[#state.callbackQueue + 1] = {fn = fn, value = value, context = context}
    if state.callbacksScheduled then return end
    state.callbacksScheduled = true
    C_Timer.After(0, function()
        local pending = state.callbackQueue
        state.callbackQueue, state.callbacksScheduled = {}, false
        for _, callback in ipairs(pending) do
            local ok, failure = pcall(callback.fn, callback.value, callback.context)
            if not ok then geterrorhandler()(failure) end
        end
    end)
end

local function context(endpoint, peer, channel, direction, id, phase, messageType)
    return {prefix = endpoint.prefix, peer = peer, channel = channel, direction = direction,
        requestID = id, phase = phase, messageType = messageType}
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

local function plain(value, limit)
    return not secret(value) and type(value) == "string" and #value > 0 and #value <= limit and not value:find("[%c|]")
end

-- Senders arrive as "Name-Realm" with the realm normalized (no spaces or
-- hyphens, e.g. "AzjolNerub"), so names are compared in that form.
local function normalRealm(realm)
    return type(realm) == "string" and (realm:gsub("[%s%-]", "")) or ""
end

local function peerKey(name)
    if not plain(name, 100) then return nil end
    local character, realm = name:match("^([^%-]+)%-(.+)$")
    if character then return (character .. "-" .. normalRealm(realm)):lower() end
    local own = normalRealm(GetNormalizedRealmName and GetNormalizedRealmName() or (GetRealmName and GetRealmName()))
    if own ~= "" then name = name .. "-" .. own end
    return name:lower()
end

local function validID(id)
    return type(id) == "string" and #id > 0 and #id <= MAX_ID and id:match("^[%w%-]+$") ~= nil
end

-- Adler-32 as eight lowercase hex digits; each half is formatted on its own so
-- no 32-bit integer conversion is needed.
local function digestOf(a, b) return string.format("%04x%04x", b, a) end

local function checksum(text)
    local a, b = 1, 0
    for i = 1, #text do
        a = (a + text:byte(i)) % 65521
        b = (b + a) % 65521
    end
    return digestOf(a, b)
end

local function hashStep(work)
    local last = math.min(#work.text, work.pos + HASH_WORK - 1)
    for i = work.pos, last do
        work.a = (work.a + work.text:byte(i)) % 65521
        work.b = (work.b + work.a) % 65521
    end
    work.pos = last + 1
    if work.pos > #work.text then return digestOf(work.a, work.b) end
end

-- Escape encoding: the client rejects NUL, so NUL and the escape byte itself are
-- sent as "\001" followed by the byte plus 64. Everything else passes through.
-- Add a byte (below 64) to ESCAPED if a client turns out to reject it.
local ESCAPED = {[0] = true, [1] = true}
local ESCAPE = "\001"

local function needsEscape(text)
    return text:find(ESCAPE, 1, true) or text:find("\0", 1, true)
end

local function encodedLength(text)
    local length = #text
    if not needsEscape(text) then return length end
    for i = 1, #text do
        if ESCAPED[text:byte(i)] then length = length + 1 end
    end
    return length
end

-- Encodes as many bytes from offset as fit in budget characters.
local function encodeChunk(payload, offset, budget)
    local window = payload:sub(offset, offset + budget - 1)
    if not needsEscape(window) then return window, #window end
    local out, n, used, i, runStart, last = {}, 0, 0, offset, offset, #payload
    while i <= last do
        local byte = payload:byte(i)
        if ESCAPED[byte] then
            if used + 2 > budget then break end
            if runStart < i then n = n + 1; out[n] = payload:sub(runStart, i - 1) end
            n = n + 1; out[n] = ESCAPE .. string.char(byte + 64)
            used, runStart = used + 2, i + 1
        else
            if used + 1 > budget then break end
            used = used + 1
        end
        i = i + 1
    end
    if runStart < i then n = n + 1; out[n] = payload:sub(runStart, i - 1) end
    return table.concat(out), i - offset
end

-- Decoding is strict: raw NUL, a dangling escape, or an escape of a byte that
-- did not need it all reject the packet, so each payload has one encoding.
local function decodeChunk(data)
    if data:find("\0", 1, true) then return nil end
    if not data:find(ESCAPE, 1, true) then return data end
    local bad = false
    local decoded = data:gsub(ESCAPE .. "(.?)", function(c)
        local byte = c ~= "" and c:byte() - 64
        if byte and byte >= 0 and ESCAPED[byte] then return string.char(byte) end
        bad = true
        return ""
    end)
    if bad then return nil end
    return decoded
end

local function integer(value, low, high)
    if secret(value) then return nil end
    local n = tonumber(value)
    if not n or n ~= n or n % 1 ~= 0 or n < low or n > high then return nil end
    return math.floor(n)
end

local function split(text)
    local fields = {}
    for item in (text .. "|"):gmatch("(.-)|") do fields[#fields + 1] = item end
    return fields
end

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"
local function base36(n)
    n = math.floor(n)
    if n <= 0 then return "0" end
    local out = ""
    while n > 0 do
        local d = n % 36
        out = DIGITS:sub(d + 1, d + 1) .. out
        n = math.floor(n / 36)
    end
    return out
end

state.serial = state.serial or 0
state.session = state.session or (base36(time()) .. "-" .. base36(math.random(0, 2147483646)))
local function nextID()
    state.serial = state.serial + 1
    return state.session .. "-" .. base36(state.serial)
end

state.pending = state.pending or {}
state.bulk = state.bulk or {}
state.express = state.express or {}
state.expressInflight = state.expressInflight or 0
state.inflight = state.inflight or {}
state.rejected = state.rejected or {}
state.rejectedCount = state.rejectedCount or 0
state.incoming = state.incoming or {}
state.incomingBytes = state.incomingBytes or 0
state.outgoingBytes = state.outgoingBytes or 0
state.recent = state.recent or {}
state.queries = state.queries or {}
state.rates = state.rates or {}
state.verifyQueue = state.verifyQueue or {}
state.frame = state.frame or CreateFrame("Frame")
local finishIncoming

local function dataHeader(job, index, digest)
    return table.concat({WIRE, "D", job.id, index, job.bytes, digest or job.digest or "00000000",
        job.messageType, job.options.receipt and "1" or "0", job.endpoint.protocol}, "|") .. "|"
end

local function wake() state.frame:Show() end

local function idle()
    return next(state.pending) == nil and next(state.queries) == nil and #state.express == 0
        and #state.bulk == 0 and next(state.inflight) == nil and next(state.incoming) == nil
        and #state.verifyQueue == 0 and next(state.recent) == nil and next(state.rates) == nil
        and next(state.rejected) == nil
end

local function removeFrom(list, job)
    for i = #list, 1, -1 do
        if list[i] == job then table.remove(list, i) end
    end
end

-- A packet still waiting in the throttle can be withdrawn; one already handed
-- to the client cannot.
local function retract(job)
    if job.inflight and job.handle then Throttle:Cancel(job.handle) end
end

local function finish(job, failure, delivery)
    if job.done then return end
    job.done = true
    retract(job)
    state.pending[job.id] = nil
    state.outgoingBytes = state.outgoingBytes - job.bytes
    removeFrom(state.bulk, job)
    removeFrom(state.express, job)
    local ctx = context(job.endpoint, job.target, job.channel, "outgoing", job.id, "terminal")
    if failure then later(job.options.onError or job.endpoint.onError, failure, ctx)
    else later(job.options.onComplete, {delivery = delivery}, ctx) end
end

local function queueControl(endpoint, channel, target, packet, messageType)
    if #state.express >= MAX_QUEUE then return nil, err("E_QUEUE_FULL", "Control queue is full.", true) end
    local options = {canSend = function(ctx) return endpoint.authorize(target, ctx) end}
    state.express[#state.express + 1] = {kind = "control", lane = "express", priority = "NORMAL",
        endpoint = endpoint, channel = channel, target = target, packet = packet, bytes = 0,
        id = nextID(), options = options, messageType = messageType, deadline = GetTime() + TIMEOUT,
        lifetime = GetTime() + TIMEOUT}
    wake()
    return true
end

local function releaseVersion(version, build)
    if type(version) ~= "string" then return nil end
    local major, minor, patch = version:match("^(%d+)%.(%d+)%.(%d+)$")
    major, minor, patch, build = integer(major, 0, 9999), integer(minor, 0, 9999),
        integer(patch, 0, 9999), integer(build, 0, 999999)
    if not major or not minor or not patch or not build then return nil end
    return {major, minor, patch, build}
end

local function finishQuery(query, failure)
    if query.done then return end
    query.done, state.queries[query.id] = true, nil
    if query.job then
        retract(query.job)
        removeFrom(state.express, query.job)
    end
    local ctx = context(query.endpoint, query.target, query.channel, "outgoing", query.id, "terminal")
    if failure then later(query.options.onError or query.endpoint.onError, failure, ctx)
    else later(query.options.onComplete, {reports = query.reports}, ctx) end
end

local function failQueued(job, failure)
    if job.query then
        job.done = true
        finishQuery(job.query, failure)
    elseif job.kind == "control" then
        job.done = true
        later(job.endpoint.onError, failure,
            context(job.endpoint, job.target, job.channel, "outgoing", job.id, "sending", job.messageType))
    else
        finish(job, failure)
    end
end

-- The throttle reports every accepted packet exactly once, so in-flight counts
-- are only released here.
local function sent(job, ok, failure)
    job.inflight = false
    state.inflight[job] = nil
    if job.lane == "express" then state.expressInflight = state.expressInflight - 1
    elseif state.bulkInflight == job then state.bulkInflight = nil end
    if job.done then return end
    if job.query and job.query.done then job.done = true; return end
    if not ok then
        failQueued(job, failure)
        return
    end
    job.idleDeadline = GetTime() + TIMEOUT
    if job.kind == "control" then
        job.done = true
        if job.query and not job.query.done then
            job.query.sent = true
            job.query.lifetime = GetTime() + VERSION_WINDOW
            job.query.deadline = math.min(job.query.lifetime, job.query.options.deadline or math.huge)
        end
        return
    end
    job.index = job.index + 1
    job.offset = job.offset + job.lastRaw
    later(job.options.onProgress, {sent = job.offset - 1, total = job.bytes},
        context(job.endpoint, job.target, job.channel, "outgoing", job.id, "sending"))
    if job.offset > job.bytes then
        if job.options.receipt then
            job.waiting = true
            job.idleDeadline = GetTime() + TIMEOUT + math.ceil(job.bytes / HASH_WORK) * PACING
        else
            finish(job, nil, "sent")
        end
    else
        state.bulk[#state.bulk + 1] = job
        wake()
    end
end

local function remainingPackets(job)
    local budget = PACKET - #dataHeader(job, job.index + 1)
    return math.max(1, math.ceil((job.bytes - job.offset + 1) / budget))
end

-- Returns false when the job was put back to try again later.
local function dispatch(job, now)
    if job.done or job.endpoint.closed or (job.query and job.query.done) then return true end
    if job.options.canSend then
        local ctx = context(job.endpoint, job.target, job.channel, "outgoing", job.id, "authorize", job.messageType)
        local ok, allowed = pcall(job.options.canSend, ctx)
        if not ok then
            geterrorhandler()(allowed)
            failQueued(job, err("E_AUTHORIZATION", "Send authorization failed."))
            return true
        end
        if not allowed then
            failQueued(job, err("E_CANCELLED", "Send authorization was revoked."))
            return true
        end
    end
    if now >= job.deadline then
        failQueued(job, err("E_TIMEOUT", job.kind == "control" and "Control message was not sent." or "Transfer timed out.", true))
        return true
    end
    if job.kind == "data" and job.lane == "bulk" and job.options.deadline
        and now + minimumSeconds(job.channel, remainingPackets(job)) >= job.options.deadline then
        finish(job, err("E_DEADLINE", "Transfer cannot fit in the remaining sharing window at the minimum pacing."))
        return true
    end
    if job.hash then
        local digest = hashStep(job.hash)
        job.idleDeadline = now + TIMEOUT
        if not digest then return false end
        job.hash, job.digest = nil, digest
    end
    local packet = job.packet
    if job.kind == "data" then
        local header = dataHeader(job, job.index + 1)
        local data
        data, job.lastRaw = encodeChunk(job.payload, job.offset, PACKET - #header)
        packet = header .. data
    end
    job.inflight = true
    if job.lane == "express" then state.expressInflight = state.expressInflight + 1
    else state.bulkInflight, state.nextSend = job, now + PACING end
    local handle, failure = Throttle:Send(job.endpoint.prefix, packet, job.channel, job.target, {
        priority = job.priority, deadline = job.options.deadline,
        onResult = function(ok, info) sent(job, ok, info) end,
    })
    if handle then
        job.handle, state.inflight[job] = handle, true
        return true
    end
    if job.lane == "express" then state.expressInflight = state.expressInflight - 1
    else state.bulkInflight = nil end
    job.inflight = false
    if failure.code == "E_QUEUE_FULL" then
        state.backoffUntil = now + 1
        return false
    end
    failQueued(job, failure)
    return true
end

-- Picks the first job from an endpoint other than the last one served.
local function take(list, lastPrefix)
    local selected = 1
    for i, candidate in ipairs(list) do
        if candidate.endpoint.prefix ~= lastPrefix then selected = i; break end
    end
    return table.remove(list, selected)
end

-- During chat lockdown the library's own timers stand still: lifetimes,
-- idle timeouts and incoming records are pushed back by the time spent locked.
-- Only the caller's deadline keeps running, and it then reports E_LOCKDOWN.
local function freeze(dt)
    local function shift(item)
        item.lifetime = item.lifetime + dt
        item.deadline = math.min(item.options.deadline or math.huge, item.lifetime)
    end
    for _, job in pairs(state.pending) do
        shift(job)
        job.idleDeadline = job.idleDeadline + dt
    end
    for _, query in pairs(state.queries) do
        shift(query)
        query.job.deadline = query.deadline
    end
    local controls = {}
    for _, job in ipairs(state.express) do controls[job] = true end
    for job in pairs(state.inflight) do controls[job] = true end
    for job in pairs(controls) do
        if job.kind == "control" and not job.query then shift(job) end
    end
    for _, record in pairs(state.incoming) do
        record.deadline, record.idleDeadline = record.deadline + dt, record.idleDeadline + dt
    end
end

local function expired(locked, message)
    if locked then return err("E_LOCKDOWN", "Chat lockdown outlasted the deadline.", true) end
    return err("E_TIMEOUT", message, true)
end

-- Internal: driven by the library's frame.
function lib:_Tick()
    local now = GetTime()
    local locked = Throttle:IsLocked()
    if locked and state.lastTick then freeze(now - state.lastTick) end
    state.lastTick = now
    if now >= (state.nextMaintenance or 0) then
        state.nextMaintenance = now + 1
        for _, job in pairs(state.pending) do
            if now >= job.deadline or now >= job.idleDeadline then
                finish(job, expired(locked, "Transfer timed out."))
            end
        end
        for _, query in pairs(state.queries) do
            if now >= query.deadline then
                if query.sent then finishQuery(query)
                else finishQuery(query, expired(locked, "Version query was not sent.")) end
            end
        end
        for i = #state.express, 1, -1 do
            local queued = state.express[i]
            if queued.kind == "control" and not queued.query and now >= queued.deadline then
                table.remove(state.express, i)
                queued.done = true
                later(queued.endpoint.onError, expired(locked, "Control message was not sent."),
                    context(queued.endpoint, queued.target, queued.channel, "outgoing", queued.id, "sending"))
            end
        end
        for key, expires in pairs(state.rejected) do
            if expires <= now then state.rejected[key], state.rejectedCount = nil, state.rejectedCount - 1 end
        end
        for key, record in pairs(state.incoming) do
            if now >= record.deadline or now >= record.idleDeadline then
                state.incoming[key] = nil
                state.incomingBytes = state.incomingBytes - record.bytes
                later(record.endpoint.onError, err("E_TIMEOUT", "Incoming transfer timed out.", true),
                    context(record.endpoint, record.sender, record.channel, "incoming", record.id, "receiving"))
            end
        end
        for key, expires in pairs(state.recent) do if expires <= now then state.recent[key] = nil end end
        for key, rate in pairs(state.rates) do if now - rate.stamp > RETENTION then state.rates[key] = nil end end
    end
    local verifying = table.remove(state.verifyQueue, 1)
    if verifying and state.incoming[verifying.key] == verifying then
        local digest = hashStep(verifying.hash)
        verifying.idleDeadline = now + TIMEOUT
        if digest then finishIncoming(verifying, digest)
        else state.verifyQueue[#state.verifyQueue + 1] = verifying end
    end
    if now < (state.backoffUntil or 0) then return end
    -- Express lane: single packets (small messages and control traffic), several
    -- in flight at once; the throttle paces them.
    for _ = 1, 8 do
        if state.expressInflight >= EXPRESS_INFLIGHT or #state.express == 0 then break end
        local job = take(state.express, state.lastExpress)
        state.lastExpress = job.endpoint.prefix
        if not dispatch(job, now) then table.insert(state.express, 1, job); break end
    end
    -- Bulk lane: one multipart packet in flight, rotating between endpoints.
    if not state.bulkInflight and now >= (state.nextSend or 0) and #state.bulk > 0 then
        local job = take(state.bulk, state.lastBulk)
        state.lastBulk = job.endpoint.prefix
        if not dispatch(job, now) then state.bulk[#state.bulk + 1] = job end
    end
    if idle() then
        state.frame:Hide()
        state.lastTick = nil -- an idle gap is not lockdown time
    end
end

state.frame:SetScript("OnUpdate", function() lib:_Tick() end)

-- A newer copy empties and refills the same method table.
local Endpoint = lib.Endpoint or {}
for key in pairs(Endpoint) do Endpoint[key] = nil end
Endpoint.__index = Endpoint
lib.Endpoint = Endpoint
for _, endpoint in pairs(endpoints) do setmetatable(endpoint, Endpoint) end

function lib:Register(prefix, options)
    if not plain(prefix, 16) or not prefix:match("^[%w_]+$") or type(options) ~= "table"
        or type(options.authorize) ~= "function" or type(options.onMessage) ~= "function"
        or type(options.onError) ~= "function" or not integer(options.protocol, 1, 9999)
        or (options.maxMessageBytes ~= nil and not integer(options.maxMessageBytes, 1, MAX_MESSAGE))
        or (options.version ~= nil and (type(options.version) ~= "table"
            or not releaseVersion(options.version.release, options.version.build)
            or type(options.version.onVersion) ~= "function")) then
        return nil, err("E_ARGUMENT", "Invalid prefix, protocol, or callbacks.")
    end
    if endpoints[prefix] then return nil, err("E_REGISTERED", "Prefix is already registered.") end
    -- Older clients have only the global; Wrath: Titan Reforged's API set is unconfirmed.
    local registerPrefix = C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix or RegisterAddonMessagePrefix
    if type(registerPrefix) ~= "function" then
        return nil, err("E_UNAVAILABLE", "Addon message prefix registration failed.")
    end
    local result = registerPrefix(prefix)
    local codes = Enum and Enum.RegisterAddonMessagePrefixResult
    local success = codes and codes.Success or 0
    local duplicate = codes and codes.DuplicatePrefix or 1
    local registered = result == true or result == success
    if result == duplicate then
        local check = C_ChatInfo and C_ChatInfo.IsAddonMessagePrefixRegistered or IsAddonMessagePrefixRegistered
        registered = type(check) == "function" and check(prefix) == true
    end
    if not registered then return nil, err("E_UNAVAILABLE", "Addon message prefix registration failed.") end
    local version = options.version and {release = options.version.release, build = options.version.build,
        onVersion = options.version.onVersion}
    local endpoint = setmetatable({prefix = prefix, protocol = integer(options.protocol, 1, 9999),
        authorize = options.authorize, onMessage = options.onMessage, onError = options.onError,
        maxMessageBytes = options.maxMessageBytes and integer(options.maxMessageBytes, 1, MAX_MESSAGE) or DEFAULT_MESSAGE,
        version = version}, Endpoint)
    endpoints[prefix] = endpoint
    return endpoint
end

-- Minimal convenience facade for addons migrating from AceComm-style calls.
-- It keeps Auro's message/context callbacks and transport options.
function lib:RegisterComm(prefix, options)
    if type(options) ~= "table" or type(options.onMessage) ~= "function"
        or type(options.onError) ~= "function"
        or (options.authorize ~= nil and type(options.authorize) ~= "function") then
        return nil, err("E_ARGUMENT", "Invalid prefix or compatibility callbacks.")
    end
    local protocol = options.protocol
    if protocol == nil then protocol = 1 end
    return self:Register(prefix, {
        protocol = protocol,
        authorize = options.authorize or function() return true end,
        onMessage = options.onMessage,
        onError = options.onError,
        maxMessageBytes = options.maxMessageBytes,
        version = options.version,
    })
end

function lib:SendCommMessage(prefix, messageType, payload, distribution, target, options)
    if secret(prefix, messageType, payload, distribution, target) then
        return nil, err("E_ARGUMENT", "Invalid prefix, message, or distribution.")
    end
    if not plain(prefix, 16) or not prefix:match("^[%w_]+$") or not (CHANNEL[distribution] or distribution == "GROUP") then
        return nil, err("E_ARGUMENT", "Invalid prefix or distribution.")
    end
    local endpoint = endpoints[prefix]
    if not endpoint then return nil, err("E_NOT_FOUND", "Prefix is not registered.") end
    return endpoint:Send(messageType, payload, {channel = distribution, target = target}, options)
end

-- The group channel the player can use now: INSTANCE_CHAT in an instance
-- group (dungeon finder, battlegrounds), else RAID, else PARTY; nil when not
-- in a group. Older clients lack IsInGroup/IsInRaid and use member counts.
function lib:GroupChannel()
    local instance = LE_PARTY_CATEGORY_INSTANCE
    if instance and IsInGroup and IsInGroup(instance) then return "INSTANCE_CHAT" end
    if IsInRaid then
        if IsInRaid() then return "RAID" end
    elseif GetNumRaidMembers and GetNumRaidMembers() > 0 then
        return "RAID"
    end
    if IsInGroup then
        if IsInGroup() then return "PARTY" end
    elseif GetNumPartyMembers and GetNumPartyMembers() > 0 then
        return "PARTY"
    end
    return nil
end

local function validRoute(route)
    return type(route) == "table" and CHANNEL[route.channel]
        and (route.channel == "WHISPER" and plain(route.target, 100) or (route.channel ~= "WHISPER" and route.target == nil))
end

-- Turns {channel = "GROUP"} into the group channel to use now. Any other
-- route is returned unchanged, for validRoute to check.
local function resolveRoute(route)
    if type(route) ~= "table" or route.channel ~= "GROUP" then return route end
    if route.target ~= nil then return nil end
    local channel = lib:GroupChannel()
    if not channel then return nil, err("E_ARGUMENT", "Not in a group.") end
    return {channel = channel}
end

local function validDeadline(deadline)
    return deadline == nil or (type(deadline) == "number" and deadline == deadline
        and deadline ~= math.huge and deadline > GetTime())
end

-- True when payload is certain to travel as one packet for this message type,
-- whatever request ID it is given.
function Endpoint:FitsSinglePacket(messageType, payload)
    if secret(messageType, payload) or type(messageType) ~= "string" or type(payload) ~= "string"
        or #payload > PACKET then return false end
    local header = 5 + (MAX_ID + 1) + 2 + (#tostring(#payload) + 1) + 9 + (#messageType + 1) + 2
        + (#tostring(self.protocol) + 1)
    return encodedLength(payload) <= PACKET - header
end

function Endpoint:Send(messageType, payload, route, options)
    options = options or {}
    if self.closed then return nil, err("E_CLOSED", "Endpoint is closed.") end
    if secret(messageType, payload) or (type(route) == "table" and secret(route.channel, route.target))
        or (type(options) == "table" and secret(options.priority, options.deadline, options.receipt, options.single)) then
        return nil, err("E_ARGUMENT", "Invalid message, route, or options.")
    end
    local resolved, notInGroup = resolveRoute(route)
    if notInGroup then return nil, notInGroup end
    route = resolved
    if not plain(messageType, 16) or not messageType:match("^[%w_]+$")
        or type(payload) ~= "string" or not validRoute(route) or type(options) ~= "table"
        or (options.receipt and route.channel ~= "WHISPER")
        or (options.receipt ~= nil and type(options.receipt) ~= "boolean")
        or (options.single ~= nil and type(options.single) ~= "boolean")
        or (options.priority ~= nil and not PRIORITY[options.priority])
        or (options.onError ~= nil and type(options.onError) ~= "function")
        or type(options.onComplete) ~= "function"
        or (options.canSend ~= nil and type(options.canSend) ~= "function")
        or not validDeadline(options.deadline)
        or (options.onProgress ~= nil and type(options.onProgress) ~= "function") then
        return nil, err("E_ARGUMENT", "Invalid message, route, or options.")
    end
    if #payload > self.maxMessageBytes then return nil, err("E_OVERSIZE", "Message exceeds endpoint limit.") end
    if Throttle:IsRestrictedAccount() then
        return nil, err("E_UNAVAILABLE", "This account type cannot send addon messages.")
    end
    local active = 0
    for _ in pairs(state.pending) do active = active + 1 end
    if active >= MAX_QUEUE or state.outgoingBytes + #payload > MAX_TOTAL then
        return nil, err("E_QUEUE_FULL", "Outgoing capacity exhausted.", true)
    end
    local now = GetTime()
    local job = {kind = "data", endpoint = self, messageType = messageType, payload = payload,
        bytes = #payload, channel = route.channel, target = route.target, index = 0, offset = 1,
        options = {receipt = options.receipt and true or false, onComplete = options.onComplete,
            onProgress = options.onProgress, onError = options.onError, canSend = options.canSend,
            deadline = options.deadline},
        digest = #payload <= HASH_WORK and checksum(payload) or nil,
        idleDeadline = now + TIMEOUT}
    job.id = nextID()
    local express = #payload <= PACKET and encodedLength(payload) <= PACKET - #dataHeader(job, 1)
    if options.single and not express then
        return nil, err("E_OVERSIZE", "Message does not fit in one packet.")
    end
    local packets = express and 1 or remainingPackets(job)
    if options.deadline and now + minimumSeconds(route.channel, packets) >= options.deadline then
        return nil, err("E_DEADLINE", "Transfer cannot fit in the remaining sharing window at the minimum pacing.", false)
    end
    if not job.digest then job.hash = {text = payload, pos = 1, a = 1, b = 0} end
    job.lane = express and "express" or "bulk"
    job.priority = options.priority or (express and "NORMAL" or "BULK")
    job.lifetime = now + TIMEOUT + packets * (route.channel == "WHISPER" and PACING or SLOWEST) * MAX_QUEUE
    job.deadline = math.min(options.deadline or math.huge, job.lifetime)
    state.outgoingBytes = state.outgoingBytes + job.bytes
    state.pending[job.id] = job
    if express then state.express[#state.express + 1] = job else state.bulk[#state.bulk + 1] = job end
    wake()
    return job.id
end

function Endpoint:CheckVersions(route, options)
    options = options or {}
    if self.closed then return nil, err("E_CLOSED", "Endpoint is closed.") end
    if (type(route) == "table" and secret(route.channel, route.target))
        or (type(options) == "table" and secret(options.deadline)) then
        return nil, err("E_ARGUMENT", "Invalid version query or version service is disabled.")
    end
    local resolved, notInGroup = resolveRoute(route)
    if notInGroup then return nil, notInGroup end
    route = resolved
    if not self.version or not validRoute(route) or type(options) ~= "table"
        or type(options.onComplete) ~= "function"
        or (options.canSend ~= nil and type(options.canSend) ~= "function")
        or not validDeadline(options.deadline)
        or (options.onError ~= nil and type(options.onError) ~= "function") then
        return nil, err("E_ARGUMENT", "Invalid version query or version service is disabled.")
    end
    if Throttle:IsRestrictedAccount() then
        return nil, err("E_UNAVAILABLE", "This account type cannot send addon messages.")
    end
    local count = 0
    for _ in pairs(state.queries) do count = count + 1 end
    if count >= MAX_QUEUE or #state.express >= MAX_QUEUE then return nil, err("E_QUEUE_FULL", "Query capacity exhausted.", true) end
    options = {onComplete = options.onComplete, onError = options.onError, canSend = options.canSend,
        deadline = options.deadline}
    local id = nextID()
    local query = {endpoint = self, id = id, channel = route.channel, target = route.target,
        options = options, lifetime = GetTime() + TIMEOUT, reports = 0, peers = {}}
    query.deadline = math.min(query.lifetime, options.deadline or math.huge)
    state.queries[id] = query
    query.job = {kind = "control", lane = "express", priority = "NORMAL", endpoint = self,
        channel = route.channel, target = route.target, packet = WIRE .. "|Q|" .. id,
        id = id, query = query, bytes = 0, options = options, messageType = "versionQuery", deadline = query.deadline}
    state.express[#state.express + 1] = query.job
    wake()
    return id
end

function Endpoint:Cancel(id)
    local job = state.pending[id]
    local query = state.queries[id]
    if job and job.endpoint == self then
        finish(job, err("E_CANCELLED", "Request cancelled. Packets the client already sent may still arrive."))
    elseif query and query.endpoint == self then
        finishQuery(query, err("E_CANCELLED", "Request cancelled. Packets the client already sent may still arrive."))
    else return nil, err("E_NOT_FOUND", "Request is not active.") end
    return true
end

function Endpoint:Close()
    if self.closed then return nil, err("E_CLOSED", "Endpoint is closed.") end
    self.closed, endpoints[self.prefix] = true, nil
    for _, job in pairs(state.pending) do if job.endpoint == self then self:Cancel(job.id) end end
    for _, query in pairs(state.queries) do if query.endpoint == self then self:Cancel(query.id) end end
    for i = #state.express, 1, -1 do
        local job = state.express[i]
        if job.endpoint == self and job.kind == "control" then
            job.done = true
            retract(job)
            table.remove(state.express, i)
        end
    end
    for job in pairs(state.inflight) do
        if job.endpoint == self and job.kind == "control" then
            retract(job)
            job.done = true
        end
    end
    for key, record in pairs(state.incoming) do
        if record.endpoint == self then
            state.incoming[key] = nil
            state.incomingBytes = state.incomingBytes - record.bytes
        end
    end
    return true
end

-- A transfer rejected as malformed, over capacity or for its protocol is
-- reported once; later fragments with the same key are dropped silently.
local function reject(key, endpoint, failure, ctx)
    if not state.rejected[key] and state.rejectedCount < MAX_REJECTED then
        state.rejected[key], state.rejectedCount = GetTime() + RETENTION, state.rejectedCount + 1
    end
    later(endpoint.onError, failure, ctx)
end

finishIncoming = function(record, digest)
    local key, endpoint, sender, channel = record.key, record.endpoint, record.sender, record.channel
    if state.incoming[key] ~= record then return end
    state.incoming[key] = nil
    state.incomingBytes = state.incomingBytes - record.bytes
    local ctx = context(endpoint, sender, channel, "incoming", record.id, "authorize", record.kind)
    if digest ~= record.digest then
        reject(key, endpoint, err("E_MALFORMED", "Transfer checksum mismatch."), ctx)
        return
    end
    local ok, allowed = pcall(endpoint.authorize, sender, ctx)
    if not ok then geterrorhandler()(allowed); return end
    if not allowed or endpoint.closed then return end
    local recentCount = 0
    for _ in pairs(state.recent) do recentCount = recentCount + 1 end
    if recentCount >= MAX_RECENT then
        later(endpoint.onError, err("E_QUEUE_FULL", "Receive duplicate cache is full.", true), ctx)
        return
    end
    state.recent[key] = GetTime() + RETENTION
    if record.receipt == "1" and not Throttle:IsRestrictedAccount() then
        local queued, failure = queueControl(endpoint, "WHISPER", sender, WIRE .. "|A|" .. record.id, "receipt")
        if not queued then later(endpoint.onError, failure, ctx) end
    end
    ctx.phase = "received"
    later(endpoint.onMessage, {type = record.kind, payload = record.payload}, ctx)
end

local function dropRecord(record)
    state.incoming[record.key] = nil
    state.incomingBytes = state.incomingBytes - record.bytes
end

-- Data packets: W1|D|id|index|bytes|digest|type|receipt|protocol|data, where
-- data is everything after the ninth separator and may itself contain "|".
local function parseData(text)
    local fields, pos = {WIRE, "D"}, 6
    for i = 3, 9 do
        local stop = text:find("|", pos, true)
        if not stop then return nil end
        fields[i] = text:sub(pos, stop - 1)
        pos = stop + 1
    end
    return fields, text:sub(pos)
end

-- Internal: called for CHAT_MSG_ADDON.
function lib:_Receive(prefix, text, channel, sender)
    if issecretvalue and (issecretvalue(prefix) or issecretvalue(text) or issecretvalue(channel) or issecretvalue(sender)) then return end
    local endpoint = endpoints[prefix]
    if not endpoint or type(text) ~= "string" or #text > PACKET or not plain(sender, 100) or not CHANNEL[channel] then return end
    local senderKey = peerKey(sender)
    local player = GetUnitName and GetUnitName("player", true)
    if player and senderKey == peerKey(player) then return end
    wake()
    if text:sub(1, 3) ~= WIRE .. "|" or text:sub(5, 5) ~= "|" then return end
    local op = text:sub(4, 4)
    local f, data
    if op == "D" then
        f, data = parseData(text)
        if not f then return end
    else
        f = split(text)
    end
    local kind = op == "D" and f[7] or (op == "Q" and "versionQuery"
        or (op == "V" and "versionReply" or (op == "A" and "receipt" or nil)))
    local ctx = context(endpoint, sender, channel, "incoming", f[3], "authorize", kind)
    local ok, authorized = pcall(endpoint.authorize, sender, ctx)
    if not ok then geterrorhandler()(authorized); return end
    if not authorized then return end
    local rateKey = prefix .. "\031" .. senderKey
    local rate = state.rates[rateKey]
    if not rate then
        local count = 0
        for _ in pairs(state.rates) do count = count + 1 end
        if count >= MAX_RATE_PEERS then return end
        rate = {tokens = RATE_BURST, stamp = GetTime()}
        state.rates[rateKey] = rate
    end
    rate.tokens = math.min(RATE_BURST, rate.tokens + math.max(0, GetTime() - rate.stamp) * RATE_REFILL)
    rate.stamp = GetTime()
    if rate.tokens < 1 then return end
    rate.tokens = rate.tokens - 1
    if op == "Q" and #f == 3 and endpoint.version and validID(f[3]) then
        if Throttle:IsRestrictedAccount() then return end
        if rate.query and GetTime() - rate.query < VERSION_REPLY_GAP then return end
        rate.query = GetTime()
        local packet = table.concat({WIRE, "V", f[3], endpoint.protocol,
            endpoint.version.release, endpoint.version.build}, "|")
        local queued, failure = queueControl(endpoint, "WHISPER", sender, packet, "versionReply")
        if not queued then later(endpoint.onError, failure, ctx) end
        return
    end
    if op == "V" and #f == 6 and channel == "WHISPER" and endpoint.version then
        local query, numbers = state.queries[f[3]], releaseVersion(f[5], f[6])
        local protocol = integer(f[4], 1, 9999)
        if not query or query.endpoint ~= endpoint or not numbers or not protocol
            or (query.target and peerKey(query.target) ~= senderKey) or query.peers[senderKey] then return end
        query.peers[senderKey], query.reports = true, query.reports + 1
        local ours, comparison = releaseVersion(endpoint.version.release, endpoint.version.build), 0
        for i = 1, 4 do
            if numbers[i] ~= ours[i] then comparison = numbers[i] > ours[i] and 1 or -1; break end
        end
        ctx.phase = "version"
        later(endpoint.version.onVersion, {release = f[5], build = numbers[4], comparison = comparison,
            protocol = protocol, compatible = protocol == endpoint.protocol}, ctx)
        return
    end
    if op == "A" and #f == 3 then
        local job = state.pending[f[3]]
        if job and job.endpoint == endpoint and job.waiting and channel == "WHISPER"
            and peerKey(job.target) == senderKey then finish(job, nil, "received") end
        return
    end
    if op ~= "D" or not validID(f[3]) or not plain(f[7], 16) or not f[7]:match("^[%w_]+$")
        or (f[8] ~= "0" and f[8] ~= "1") or (f[8] == "1" and channel ~= "WHISPER")
        or not f[6]:match("^[0-9a-f]+$") or #f[6] ~= 8 then return end
    local key = prefix .. "\031" .. senderKey .. "\031" .. f[3]
    if state.recent[key] or state.rejected[key] then return end
    if integer(f[9], 1, 9999) ~= endpoint.protocol then
        reject(key, endpoint, err("E_PROTOCOL", "Incompatible application protocol."), ctx)
        return
    end
    local index = integer(f[4], 1, MAX_PARTS)
    local bytes = integer(f[5], 0, endpoint.maxMessageBytes)
    local part = decodeChunk(data)
    if not index or not bytes or not part or tostring(index) ~= f[4] or tostring(bytes) ~= f[5]
        or index > math.max(1, math.ceil(bytes / MIN_FRAGMENT))
        or #part > bytes or (#part == 0 and bytes > 0) then return end
    local record = state.incoming[key]
    if not record then
        local active, senderActive, senderBytes = 0, 0, 0
        for _, other in pairs(state.incoming) do
            active = active + 1
            if other.senderKey == senderKey then
                senderActive, senderBytes = senderActive + 1, senderBytes + other.bytes
            end
        end
        if active >= MAX_QUEUE or state.incomingBytes + bytes > MAX_TOTAL
            or senderActive >= MAX_SENDER_TRANSFERS or senderBytes + bytes > MAX_SENDER_BYTES then
            reject(key, endpoint, err("E_QUEUE_FULL", "Incoming capacity exhausted.", true), ctx)
            return
        end
        record = {key = key, endpoint = endpoint, sender = sender, senderKey = senderKey, channel = channel, id = f[3], bytes = bytes,
            digest = f[6], kind = f[7], receipt = f[8], parts = {}, seen = 0, received = 0, maxIndex = 0,
            deadline = GetTime() + TIMEOUT + math.ceil(bytes / MIN_FRAGMENT) * SLOWEST * MAX_QUEUE,
            idleDeadline = GetTime() + TIMEOUT}
        state.incoming[key] = record
        state.incomingBytes = state.incomingBytes + bytes
    end
    if record.bytes ~= bytes or record.digest ~= f[6] or record.kind ~= f[7]
        or record.receipt ~= f[8] or record.channel ~= channel
        or (record.parts[index] and record.parts[index] ~= part)
        or (not record.parts[index] and record.received + #part > bytes) then
        dropRecord(record)
        reject(key, endpoint, err("E_MALFORMED", "Conflicting transfer fragments."), ctx)
        return
    end
    if record.verifying then return end
    if not record.parts[index] then
        record.parts[index], record.seen = part, record.seen + 1
        record.received = record.received + #part
        if index > record.maxIndex then record.maxIndex = index end
        record.idleDeadline = GetTime() + TIMEOUT
    end
    if record.received ~= bytes then return end
    -- Every byte has arrived; legitimate fragments are non-empty, so the parts
    -- must also be contiguous.
    if record.seen ~= record.maxIndex then
        dropRecord(record)
        reject(key, endpoint, err("E_MALFORMED", "Fragments do not cover the transfer."), ctx)
        return
    end
    record.payload = table.concat(record.parts)
    if #record.payload <= HASH_WORK then
        finishIncoming(record, checksum(record.payload))
    else
        record.verifying = true
        record.hash = {text = record.payload, pos = 1, a = 1, b = 0}
        state.verifyQueue[#state.verifyQueue + 1] = record
    end
end

state.frame:RegisterEvent("CHAT_MSG_ADDON")
state.frame:SetScript("OnEvent", function(_, _, ...) lib:_Receive(...) end)
