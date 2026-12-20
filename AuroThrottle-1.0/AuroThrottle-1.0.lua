-- AuroThrottle-1.0: single-packet addon-message throttler.
-- Fair between priorities and prefixes, follows the client's per-prefix
-- allowance and chat lockdown, retries client throttling with backoff, and
-- reports every accepted message exactly once. Other addons' sends are counted
-- through post-hooks (hooksecurefunc), which never replace or block anything.
local MAJOR, MINOR = "AuroThrottle-1.0", 1
assert(LibStub, MAJOR .. " requires LibStub")
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

-- Bandwidth model: a bucket refilled at CPS characters per second up to BURST.
-- Each message costs its prefix and text length plus OVERHEAD, the same
-- accounting ChatThrottleLib uses, so the two share one budget.
local CPS, BURST, OVERHEAD, MAX_TEXT = 800, 4000, 40, 255
-- Per-prefix allowance (as reported for current clients; the server may change
-- it): PREFIX_BURST messages up front, refilled at PREFIX_RATE per second.
-- Whispers outside instances are exempt.
local PREFIX_BURST, PREFIX_RATE = 10, 1
-- Hard caps: per prefix lane, whole queue, and queued text bytes.
local MAX_LANE, MAX_QUEUED, MAX_BYTES = 256, 2048, 524288
-- Client throttle handling: per-prefix pause doubling from 1 s up to 16 s,
-- and a message that is throttled MAX_THROTTLED times fails.
local BACKOFF_MIN, BACKOFF_MAX, MAX_THROTTLED = 1, 16, 8
-- Chat lockdown: when a send reports lockdown, sending pauses and is retried
-- after LOCKDOWN_PROBE seconds unless the restriction event says it ended.
local LOCKDOWN_PROBE = 5
local MAX_SENDS_PER_TICK, MAINTENANCE = 16, 1
-- Weighted rotation: ALERT 4, NORMAL 2, BULK 1. Empty priorities are skipped,
-- so BULK always gets at least one send in seven while others are busy.
local CYCLE = {"ALERT", "ALERT", "ALERT", "ALERT", "NORMAL", "NORMAL", "BULK"}
local PRIORITIES = {"ALERT", "NORMAL", "BULK"}
local CHANNELS = {WHISPER = "name", CHANNEL = "number", GUILD = "none", OFFICER = "none",
    PARTY = "none", RAID = "none", INSTANCE_CHAT = "none"}

-- A newer copy refills the same table, so callers that cached it stay current.
lib.limits = lib.limits or {}
for key in pairs(lib.limits) do lib.limits[key] = nil end
for key, value in pairs({cps = CPS, burst = BURST, overhead = OVERHEAD, maxText = MAX_TEXT, maxLane = MAX_LANE,
    maxQueued = MAX_QUEUED, maxBytes = MAX_BYTES, maxThrottled = MAX_THROTTLED,
    prefixBurst = PREFIX_BURST, prefixRate = PREFIX_RATE}) do lib.limits[key] = value end

local state = lib.state or {}
lib.state = state
state.serial = state.serial or 0
state.avail = state.avail or BURST
state.queued = state.queued or 0
state.bytes = state.bytes or 0
state.cycle = state.cycle or 0
state.handles = state.handles or {}
state.paused = state.paused or {}
state.allowance = state.allowance or {}
state.priorities = state.priorities or {}
for _, name in ipairs(PRIORITIES) do
    state.priorities[name] = state.priorities[name] or {lanes = {}, byPrefix = {}, cursor = 0}
end
state.callbackQueue = state.callbackQueue or {}
state.frame = state.frame or CreateFrame("Frame")

local function err(code, message, retryable, nativeResult)
    return {code = code, message = message, retryable = retryable or false, nativeResult = nativeResult}
end

local function later(fn, a, b)
    if not fn then return end
    state.callbackQueue[#state.callbackQueue + 1] = {fn = fn, a = a, b = b}
    if state.callbacksScheduled then return end
    state.callbacksScheduled = true
    C_Timer.After(0, function()
        local pending = state.callbackQueue
        state.callbackQueue, state.callbacksScheduled = {}, false
        for _, callback in ipairs(pending) do
            local ok, failure = pcall(callback.fn, callback.a, callback.b)
            if not ok then geterrorhandler()(failure) end
        end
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

---------------------------------------------------------------------------
-- Send results. Named enum values are used when the client has them; the
-- numbers are the documented values for clients that lack the enum.
---------------------------------------------------------------------------
local RESULT = Enum and Enum.SendAddonMessageResult or {}
local function code(name, fallback) return RESULT[name] or fallback end
local SUCCESS = code("Success", 0)
local OUTCOME = {
    [code("AddonMessageThrottle", 3)] = {"throttled"},
    [code("ChannelThrottle", 8)] = {"throttled"},
    [code("AddOnMessageLockdown", 11)] = {"lockdown"},
    [code("InvalidPrefix", 1)] = {"error", "E_UNAVAILABLE", "The prefix is not registered or not allowed."},
    [code("NotInGroup", 5)] = {"error", "E_ARGUMENT", "Not in a group for this channel."},
    [code("NotInGuild", 10)] = {"error", "E_ARGUMENT", "Not in a guild."},
    [code("TargetOffline", 12)] = {"error", "E_OFFLINE", "The whisper target is offline."},
}

-- Older clients return nothing or a boolean; newer ones an enum value.
local function classify(ok, result)
    if not ok then return "error", "E_NATIVE_SEND", "Client rejected addon message: " .. tostring(result) end
    if result == nil or result == true or result == SUCCESS then return "sent" end
    local outcome = OUTCOME[result]
    if outcome then return outcome[1], outcome[2], outcome[3], result end
    return "error", "E_NATIVE_SEND", "Client rejected addon message: " .. tostring(result), result
end

---------------------------------------------------------------------------
-- Account and lockdown state
---------------------------------------------------------------------------
local function interface()
    local version = GetBuildInfo and select(4, GetBuildInfo())
    return tonumber(version) or 0
end

-- Reported: trial and veteran accounts cannot send addon messages on Retail
-- 12.1.7+ and on WoW: Forever 1.60.1+.
function lib:IsRestrictedAccount()
    local trial = (IsTrialAccount and IsTrialAccount()) or (IsVeteranTrialAccount and IsVeteranTrialAccount())
    if not trial then return false end
    local build = interface()
    return build >= 120107 or (build >= 16001 and build < 20000)
end

local RESTRICTION = Enum and Enum.AddOnRestrictionType
local RESTRICTION_STATE = Enum and Enum.AddOnRestrictionState
local CHAT_RESTRICTION = RESTRICTION and RESTRICTION.Chat
local INACTIVE = RESTRICTION_STATE and RESTRICTION_STATE.Inactive or 0

function lib:IsLocked()
    if state.lockedByEvent then return true end
    if state.probeAt and GetTime() < state.probeAt then return true end
    if C_ChatInfo and type(C_ChatInfo.InChatMessagingLockdown) == "function" then
        local ok, locked = pcall(C_ChatInfo.InChatMessagingLockdown)
        if ok and locked == true then return true end
    end
    return false
end

local function inInstance()
    if type(IsInInstance) ~= "function" then return false end
    local inside = IsInInstance()
    return inside and true or false
end

---------------------------------------------------------------------------
-- Queue
---------------------------------------------------------------------------
local function settle(item, ok, info)
    if item.settled then return end
    item.settled = true
    state.handles[item.handle] = nil
    local lane = item.lane
    for i = 1, #lane.items do
        if lane.items[i] == item then table.remove(lane.items, i); break end
    end
    state.queued, state.bytes = state.queued - 1, state.bytes - #item.text
    if #lane.items == 0 then
        local priority = state.priorities[item.priority]
        if priority.byPrefix[lane.prefix] == lane then priority.byPrefix[lane.prefix] = nil end
        for i = #priority.lanes, 1, -1 do
            if priority.lanes[i] == lane then
                table.remove(priority.lanes, i)
                if priority.cursor >= i then priority.cursor = priority.cursor - 1 end
            end
        end
    end
    later(item.onResult, ok, info)
end

local function expire(item)
    if lib:IsLocked() then
        settle(item, false, err("E_LOCKDOWN", "Chat lockdown outlasted the deadline.", true))
    else
        settle(item, false, err("E_TIMEOUT", "Message expired before it was sent.", true))
    end
end

function lib:Send(prefix, text, channel, target, options)
    options = options or {}
    if secret(prefix, text, channel, target)
        or (type(options) == "table" and secret(options.priority, options.deadline)) then
        return nil, err("E_ARGUMENT", "Invalid prefix, text, channel, target, or options.")
    end
    local kind = CHANNELS[channel]
    local number = tonumber(target)
    if not plain(prefix, 16) or type(text) ~= "string" or #text > MAX_TEXT or text:find("\0", 1, true)
        or not kind or type(options) ~= "table"
        or (kind == "name" and not plain(target, 100))
        or (kind == "number" and not (number and number % 1 == 0 and number >= 1))
        or (kind == "none" and target ~= nil)
        or (options.priority ~= nil and not state.priorities[options.priority])
        or (options.onResult ~= nil and type(options.onResult) ~= "function")
        or (options.deadline ~= nil and (type(options.deadline) ~= "number" or options.deadline ~= options.deadline)) then
        return nil, err("E_ARGUMENT", "Invalid prefix, text, channel, target, or options.")
    end
    if self:IsRestrictedAccount() then
        return nil, err("E_UNAVAILABLE", "This account type cannot send addon messages.")
    end
    local name = options.priority or "NORMAL"
    local priority = state.priorities[name]
    local lane = priority.byPrefix[prefix]
    if state.queued >= MAX_QUEUED or state.bytes + #text > MAX_BYTES or (lane and #lane.items >= MAX_LANE) then
        return nil, err("E_QUEUE_FULL", "Throttle queue is full.", true)
    end
    if not lane then
        lane = {prefix = prefix, items = {}}
        priority.byPrefix[prefix] = lane
        priority.lanes[#priority.lanes + 1] = lane
    end
    state.serial = state.serial + 1
    local handle = "T" .. state.serial
    local item = {handle = handle, prefix = prefix, text = text, channel = channel, target = target,
        onResult = options.onResult, deadline = options.deadline, attempts = 0, throttled = 0,
        lane = lane, priority = name}
    lane.items[#lane.items + 1] = item
    state.handles[handle] = item
    state.queued, state.bytes = state.queued + 1, state.bytes + #text
    state.frame:Show()
    return handle
end

function lib:Cancel(handle)
    local item = state.handles[handle]
    if not item then return nil, err("E_NOT_FOUND", "Message is not queued.") end
    settle(item, false, err("E_CANCELLED", "Message cancelled before it was sent."))
    return true
end

function lib:GetStats()
    return {queued = state.queued, bytes = state.bytes, available = math.floor(math.max(0, state.avail)),
        locked = self:IsLocked(), foreign = state.foreign or 0}
end

local function refill(now)
    state.avail = math.min(BURST, state.avail + math.max(0, now - (state.stamp or now)) * CPS)
    state.stamp = now
end

-- Internal: called after any send this library did not make itself, so other
-- addons' traffic (ChatThrottleLib's included) uses up the shared budget.
function lib:_Foreign(prefix, text)
    if state.selfSending then return end
    refill(GetTime())
    local cost
    if secret(prefix, text) then
        cost = 16 + MAX_TEXT + OVERHEAD -- cannot be measured, so charge the most a message can cost
    else
        cost = #tostring(prefix or "") + #tostring(text or "") + OVERHEAD
    end
    state.avail = state.avail - cost
    state.foreign = (state.foreign or 0) + cost
end

local function allowance(prefix, now)
    local bucket = state.allowance[prefix]
    if not bucket then
        bucket = {tokens = PREFIX_BURST, stamp = now}
        state.allowance[prefix] = bucket
    end
    bucket.tokens = math.min(PREFIX_BURST, bucket.tokens + math.max(0, now - bucket.stamp) * PREFIX_RATE)
    bucket.stamp = now
    return bucket
end

local function exempt(item, instance)
    return item.channel == "WHISPER" and not instance
end

local function headOf(priority, now, instance)
    local count = #priority.lanes
    for step = 1, count do
        local index = (priority.cursor + step - 1) % count + 1
        local lane = priority.lanes[index]
        local head = lane.items[1]
        local pause = state.paused[lane.prefix]
        if head and not (pause and now < pause.untilTime)
            and (exempt(head, instance) or allowance(lane.prefix, now).tokens >= 1) then
            return head, index
        end
    end
end

local function maintain(now)
    state.nextMaintenance = now + MAINTENANCE
    local expired = {}
    for _, item in pairs(state.handles) do
        if item.deadline and now >= item.deadline then expired[#expired + 1] = item end
    end
    for _, item in ipairs(expired) do expire(item) end
    for prefix, pause in pairs(state.paused) do
        if now >= pause.untilTime + BACKOFF_MAX * 2 then state.paused[prefix] = nil end
    end
    for prefix, bucket in pairs(state.allowance) do
        if now - bucket.stamp > PREFIX_BURST / PREFIX_RATE * 2 and not state.priorities.NORMAL.byPrefix[prefix]
            and not state.priorities.ALERT.byPrefix[prefix] and not state.priorities.BULK.byPrefix[prefix] then
            state.allowance[prefix] = nil
        end
    end
end

-- Internal: driven by the library's frame.
function lib:_Tick()
    local now = GetTime()
    refill(now)
    if now >= (state.nextMaintenance or 0) then maintain(now) end
    if state.probeAt and now >= state.probeAt then state.probeAt = nil end
    if self:IsLocked() then return end
    local instance = inInstance()
    for _ = 1, MAX_SENDS_PER_TICK do
        local item, laneIndex, priority
        for _ = 1, #CYCLE do
            state.cycle = state.cycle % #CYCLE + 1
            priority = state.priorities[CYCLE[state.cycle]]
            item, laneIndex = headOf(priority, now, instance)
            if item then break end
        end
        if not item then break end
        local cost = #item.prefix + #item.text + OVERHEAD
        if item.deadline and now >= item.deadline then
            expire(item)
        elseif state.avail < cost then
            state.cycle = state.cycle - 1 -- the same slot goes first when bandwidth returns
            break
        else
            priority.cursor = laneIndex
            item.attempts = item.attempts + 1
            local send = C_ChatInfo and C_ChatInfo.SendAddonMessage or SendAddonMessage
            local outcome, failureCode, message, native
            if type(send) ~= "function" then
                outcome, failureCode, message = "error", "E_UNAVAILABLE", "SendAddonMessage is unavailable."
            else
                state.selfSending = true
                outcome, failureCode, message, native = classify(pcall(send, item.prefix, item.text, item.channel, item.target))
                state.selfSending = false
            end
            if outcome == "sent" then
                state.avail = state.avail - cost
                state.paused[item.prefix] = nil
                if not exempt(item, instance) then
                    local bucket = allowance(item.prefix, now)
                    bucket.tokens = bucket.tokens - 1
                end
                settle(item, true, {attempts = item.attempts})
            elseif outcome == "lockdown" then
                -- The message stays at the head of its lane; nothing is sent
                -- until the lockdown ends or the probe interval passes.
                state.probeAt = now + LOCKDOWN_PROBE
                break
            elseif outcome == "throttled" then
                item.throttled = item.throttled + 1
                local pause = state.paused[item.prefix] or {}
                pause.backoff = math.min(BACKOFF_MAX, pause.backoff and pause.backoff * 2 or BACKOFF_MIN)
                pause.untilTime = now + pause.backoff
                state.paused[item.prefix] = pause
                if item.throttled >= MAX_THROTTLED then
                    settle(item, false, err("E_THROTTLED", "The client kept throttling this prefix.", true, native))
                end
            else
                settle(item, false, err(failureCode, message, false, native))
            end
        end
    end
    if state.queued == 0 then state.frame:Hide() end
end

local function onEvent(_, event, restriction, restrictionState)
    if event == "ADDON_RESTRICTION_STATE_CHANGED" and CHAT_RESTRICTION and restriction == CHAT_RESTRICTION then
        -- Use the payload: the restriction query is not yet updated while this fires.
        state.lockedByEvent = restrictionState ~= INACTIVE
        if not state.lockedByEvent then state.probeAt = nil end
        if state.queued > 0 then state.frame:Show() end
    end
end

-- Post-hooks run after the original call with the same arguments; they are
-- installed once per session and reach the current library table, so newer
-- copies keep working. Where a namespaced function exists the global alias is
-- not hooked too, so nothing is counted twice.
local function hook(owner, name, prefixArg, textArg)
    if type(owner) ~= "table" or type(owner[name]) ~= "function" then return false end
    hooksecurefunc(owner, name, function(...)
        -- This runs inside the other addon's call: an error must never escape into it.
        local args = {...}
        local ok, problem = pcall(lib._Foreign, lib, prefixArg and args[prefixArg] or "", args[textArg])
        if not ok and type(geterrorhandler) == "function" then geterrorhandler()(problem) end
    end)
    return true
end

if not state.hooked and type(hooksecurefunc) == "function" then
    state.hooked = true
    local env = _G
    if not hook(C_ChatInfo, "SendAddonMessage", 1, 2) then hook(env, "SendAddonMessage", 1, 2) end
    hook(C_ChatInfo, "SendAddonMessageLogged", 1, 2)
    if not hook(C_ChatInfo, "SendChatMessage", nil, 1) then hook(env, "SendChatMessage", nil, 1) end
    if not hook(C_BattleNet, "SendGameData", 2, 3) then hook(env, "BNSendGameData", 2, 3) end
end

state.frame:SetScript("OnUpdate", function() lib:_Tick() end)
state.frame:SetScript("OnEvent", onEvent)
-- Older clients do not know this event; registering it there raises an error.
pcall(state.frame.RegisterEvent, state.frame, "ADDON_RESTRICTION_STATE_CHANGED")
if state.queued == 0 then state.frame:Hide() end
