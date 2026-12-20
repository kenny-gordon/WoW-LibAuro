-- AuroEvents-1.0: small, frequent addon events (cooldowns, states, pings)
-- over AuroComm's single-packet lane. Events are declared up front,
-- coalesced so only the latest value is sent, rate limited both ways, and
-- decoded with tight limits.
local MAJOR, MINOR = "AuroEvents-1.0", 2
assert(LibStub, MAJOR .. " requires LibStub")
local Transport = LibStub("AuroComm-1.0", true)
local Codec = LibStub("AuroCodec-1.0", true)
local Throttle = LibStub("AuroThrottle-1.0", true)
assert(Transport, MAJOR .. " requires AuroComm-1.0")
assert(Codec, MAJOR .. " requires AuroCodec-1.0")
assert(Throttle, MAJOR .. " requires AuroThrottle-1.0")
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

local MAX_SLOTS, MAX_HANDLERS, MAX_INBOUND = 256, 64, 4096
local MAX_INTERVAL, RETRY, PRUNE_EVERY = 3600, 0.5, 10
local DEFAULT_DEPTH, MAX_DEPTH, DEFAULT_ITEMS, MAX_ITEMS = 8, 32, 256, 4096
local DEFAULT_BURST, MAX_BURST = 8, 64
local PACKET = 255
local CHANNEL = {
    WHISPER = true, GUILD = true, OFFICER = true, PARTY = true, RAID = true, INSTANCE_CHAT = true,
}
local PRIORITY = {ALERT = true, NORMAL = true, BULK = true}

local state = lib.state or {}
lib.state = state
state.buses = state.buses or {}
state.frame = state.frame or CreateFrame("Frame")

local function err(code, message, retryable)
    return {code = code, message = message, retryable = retryable or false}
end

local function report(fn, failure, ctx)
    if not fn then return end
    C_Timer.After(0, function()
        local ok, problem = pcall(fn, failure, ctx)
        if not ok then geterrorhandler()(problem) end
    end)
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

local function eventName(value)
    return plain(value, 16) and value:match("^[%w_]+$") ~= nil
end

local function bounded(value, default, low, high)
    if value == nil then return default end
    if secret(value) or type(value) ~= "number" or value ~= value or value < low or value > high then return nil end
    return value
end

-- "GROUP" needs an AuroComm with GroupChannel (MINOR 3+), which picks the
-- group channel when the event is sent.
local function validRoute(route)
    if type(route) ~= "table" or secret(route.channel) then return false end
    if route.channel == "GROUP" then return Transport.GroupChannel ~= nil and route.target == nil end
    return CHANNEL[route.channel]
        and (route.channel == "WHISPER" and plain(route.target, 100) or (route.channel ~= "WHISPER" and route.target == nil))
end

-- A newer copy empties and refills the same method table.
local Bus = lib.Bus or {}
for key in pairs(Bus) do Bus[key] = nil end
Bus.__index = Bus
lib.Bus = Bus
for _, bus in pairs(state.buses) do setmetatable(bus, Bus) end

function lib:Register(prefix, options)
    if type(options) ~= "table" or type(options.authorize) ~= "function" or type(options.onError) ~= "function" then
        return nil, err("E_ARGUMENT", "Invalid prefix, protocol, or callbacks.")
    end
    local bus = {prefix = prefix, onError = options.onError, defs = {}, handlers = {}, tokens = {},
        slots = {}, slotCount = 0, lastSent = {}, inbound = {}, inboundCount = 0, serial = 0}
    local endpoint, failure = Transport:Register(prefix, {
        protocol = options.protocol, authorize = options.authorize, onError = options.onError,
        version = options.version, maxMessageBytes = PACKET,
        onMessage = function(message, ctx) bus:Deliver(message, ctx) end,
    })
    if not endpoint then return nil, failure end
    bus.endpoint = endpoint
    setmetatable(bus, Bus)
    state.buses[prefix] = bus
    return bus
end

-- definition: validate(value, ctx) -> boolean; interval: seconds between sends
-- of one event/key/route; burst: on receipt each sender may deliver this many
-- of the event at once, refilled at two per interval (keys travel inside the
-- value, so the receiver limits per sender and event); maxDepth and maxItems
-- bound decoding.
function Bus:Define(event, definition)
    if self.closed then return nil, err("E_CLOSED", "Bus is closed.") end
    if definition ~= nil and type(definition) ~= "table" then
        return nil, err("E_ARGUMENT", "Invalid event name or definition.")
    end
    definition = definition or {}
    local interval = bounded(definition.interval, 0, 0, MAX_INTERVAL)
    local depth = bounded(definition.maxDepth, DEFAULT_DEPTH, 1, MAX_DEPTH)
    local items = bounded(definition.maxItems, DEFAULT_ITEMS, 1, MAX_ITEMS)
    local burst = bounded(definition.burst, DEFAULT_BURST, 1, MAX_BURST)
    if not eventName(event) or type(definition) ~= "table" or not interval or not depth or not items or not burst
        or depth % 1 ~= 0 or items % 1 ~= 0 or burst % 1 ~= 0
        or (definition.validate ~= nil and type(definition.validate) ~= "function") then
        return nil, err("E_ARGUMENT", "Invalid event name or definition.")
    end
    self.defs[event] = {interval = interval, burst = burst, maxDepth = depth, maxItems = items,
        validate = definition.validate}
    self.handlers[event] = self.handlers[event] or {}
    return true
end

function Bus:On(event, handler)
    if self.closed then return nil, err("E_CLOSED", "Bus is closed.") end
    if secret(event) or not self.defs[event] or type(handler) ~= "function" then
        return nil, err("E_ARGUMENT", "Event is not defined or handler is not a function.")
    end
    local list = self.handlers[event]
    if #list >= MAX_HANDLERS then return nil, err("E_QUEUE_FULL", "Too many handlers for this event.") end
    self.serial = self.serial + 1
    local token = self.serial
    list[#list + 1] = {token = token, fn = handler}
    self.tokens[token] = event
    return token
end

function Bus:Off(token)
    local event = self.tokens[token]
    if not event then return nil, err("E_NOT_FOUND", "Handler is not registered.") end
    self.tokens[token] = nil
    local list = self.handlers[event]
    for i = #list, 1, -1 do if list[i].token == token then table.remove(list, i) end end
    return true
end

-- Publishing again before a pending value is sent replaces it (latest wins).
-- Returns true, or true plus "coalesced" when an unsent value was replaced.
function Bus:Publish(event, value, route, options)
    if self.closed then return nil, err("E_CLOSED", "Bus is closed.") end
    if options ~= nil and type(options) ~= "table" then
        return nil, err("E_ARGUMENT", "Event is not defined, or the route or options are invalid.")
    end
    options = options or {}
    if secret(event, options.key, options.priority) then
        return nil, err("E_ARGUMENT", "Event is not defined, or the route or options are invalid.")
    end
    local def = self.defs[event]
    local keyType = type(options.key)
    if not def or not validRoute(route) or type(options) ~= "table"
        or (options.key ~= nil and keyType ~= "string" and keyType ~= "number")
        or (options.priority ~= nil and not PRIORITY[options.priority])
        or (options.canSend ~= nil and type(options.canSend) ~= "function") then
        return nil, err("E_ARGUMENT", "Event is not defined, or the route or options are invalid.")
    end
    if route.channel == "GROUP" and not Transport:GroupChannel() then
        return nil, err("E_ARGUMENT", "Not in a group.")
    end
    local payload, failure = Codec:Serialize(value, {maxDepth = def.maxDepth})
    if not payload then return nil, failure end
    if not self.endpoint:FitsSinglePacket(event, payload) then
        return nil, err("E_OVERSIZE", "Event value does not fit in one packet; send it with AuroComm.")
    end
    local slotKey = table.concat({event, tostring(options.key or ""), route.channel,
        route.target and route.target:lower() or ""}, "\031")
    local slot = self.slots[slotKey]
    if slot then
        slot.payload, slot.priority, slot.canSend = payload, options.priority, options.canSend
        return true, "coalesced"
    end
    if self.slotCount >= MAX_SLOTS then return nil, err("E_QUEUE_FULL", "Too many unsent events.", true) end
    self.serial = self.serial + 1
    local now = GetTime()
    local last = self.lastSent[slotKey]
    self.slots[slotKey] = {key = slotKey, event = event, payload = payload, seq = self.serial,
        route = {channel = route.channel, target = route.target}, priority = options.priority,
        canSend = options.canSend, due = last and math.max(now, last + def.interval) or now}
    self.slotCount = self.slotCount + 1
    state.frame:Show()
    return true
end

function Bus:CheckVersions(route, options)
    if self.closed then return nil, err("E_CLOSED", "Bus is closed.") end
    return self.endpoint:CheckVersions(route, options)
end

function Bus:Close()
    if self.closed then return nil, err("E_CLOSED", "Bus is closed.") end
    self.closed = true
    self.slots, self.slotCount = {}, 0
    if state.buses[self.prefix] == self then state.buses[self.prefix] = nil end
    self.endpoint:Close()
    return true
end

-- Called by the transport (already asynchronously) for each received event.
function Bus:Deliver(message, ctx)
    if self.closed then return end
    local event = message.type
    local def = self.defs[event]
    if not def then return end -- unknown events are ignored, so peers can add new ones
    if def.interval > 0 then
        local key = tostring(ctx.peer):lower() .. "\031" .. event
        local now, bucket = GetTime(), self.inbound[key]
        if not bucket then
            if self.inboundCount >= MAX_INBOUND then return end
            self.inboundCount = self.inboundCount + 1
            bucket = {tokens = def.burst, stamp = now}
            self.inbound[key] = bucket
        end
        bucket.tokens = math.min(def.burst, bucket.tokens + (now - bucket.stamp) * 2 / def.interval)
        bucket.stamp = now
        if bucket.tokens < 1 then return end
        bucket.tokens = bucket.tokens - 1
    end
    ctx.event = event
    local ok, value = Codec:Deserialize(message.payload, {maxDepth = def.maxDepth, maxItems = def.maxItems, maxBytes = PACKET})
    if not ok then
        report(self.onError, err("E_MALFORMED", "Event value could not be decoded: " .. value.message), ctx)
        return
    end
    if def.validate then
        local called, accepted = pcall(def.validate, value, ctx)
        if not called then geterrorhandler()(accepted); return end
        if not accepted then
            report(self.onError, err("E_REJECTED", "Event value failed validation."), ctx)
            return
        end
    end
    local handlers = {}
    for i, entry in ipairs(self.handlers[event]) do handlers[i] = entry.fn end
    for _, fn in ipairs(handlers) do
        local called, problem = pcall(fn, value, ctx)
        if not called then geterrorhandler()(problem) end
    end
end

local function noop() end

local function flush(bus, now)
    -- While chat is locked nothing would leave anyway; keeping values here lets
    -- them keep coalescing, so only the latest goes out when the lockdown ends.
    if Throttle:IsLocked() then return end
    local due = {}
    for _, slot in pairs(bus.slots) do
        if now >= slot.due then due[#due + 1] = slot end
    end
    table.sort(due, function(a, b) return a.seq < b.seq end)
    for _, slot in ipairs(due) do
        local id, failure = bus.endpoint:Send(slot.event, slot.payload, slot.route, {
            single = true, priority = slot.priority or "NORMAL", canSend = slot.canSend,
            onComplete = noop, onError = bus.onError,
        })
        if id then
            bus.slots[slot.key], bus.slotCount = nil, bus.slotCount - 1
            bus.lastSent[slot.key] = now
        elseif failure.retryable then
            slot.due = now + RETRY
        else
            bus.slots[slot.key], bus.slotCount = nil, bus.slotCount - 1
            report(bus.onError, failure, {prefix = bus.prefix, direction = "outgoing", event = slot.event,
                channel = slot.route.channel, peer = slot.route.target, phase = "sending"})
        end
    end
end

local function prune(bus, now)
    for key, stamp in pairs(bus.lastSent) do
        if now - stamp > MAX_INTERVAL then bus.lastSent[key] = nil end
    end
    for key, bucket in pairs(bus.inbound) do
        if now - bucket.stamp > MAX_INTERVAL then bus.inbound[key], bus.inboundCount = nil, bus.inboundCount - 1 end
    end
end

-- Internal: driven by the library's frame.
function lib:_Tick()
    local now, pending = GetTime(), 0
    local maintain = now >= (state.nextPrune or 0)
    if maintain then state.nextPrune = now + PRUNE_EVERY end
    for _, bus in pairs(state.buses) do
        if maintain then prune(bus, now) end
        flush(bus, now)
        pending = pending + bus.slotCount
    end
    if pending == 0 and not maintain then state.frame:Hide() end
end

state.frame:SetScript("OnUpdate", function() lib:_Tick() end)
