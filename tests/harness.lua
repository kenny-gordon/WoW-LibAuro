-- Offline WoW client mock shared by the LibAuro test suites. Runs on Lua 5.1-5.4.
-- A world holds a clock, timers and several clients; addon messages a client sends
-- are delivered to the others on the next step, like the real network.
local H = {}

function H.root()
    local script = arg and arg[0] or ""
    local dir = script:match("^(.-)tests[/\\][^/\\]+[/\\]run%.lua$")
    return dir or ""
end

function H.load(path, env)
    local chunk, failure
    if setfenv then
        chunk, failure = loadfile(path)
        if chunk then setfenv(chunk, env) end
    else
        chunk, failure = loadfile(path, "t", env)
    end
    assert(chunk, failure)
    return chunk()
end

-- Loads a library file again with its MINOR raised by one, as a newer embedded
-- copy would be. Fails if the substitution did not happen.
function H.upgrade(env, path, major)
    local f = assert(io.open(path, "rb"))
    local source = f:read("*a"); f:close()
    local pattern = '"' .. major:gsub("%p", "%%%0") .. '", (%d+)'
    local upgraded, count = source:gsub(pattern, function(minor)
        return '"' .. major .. '", ' .. (tonumber(minor) + 1)
    end, 1)
    assert(count == 1, "the upgrade must load a newer MINOR")
    local chunk = setfenv and loadstring(upgraded) or load(upgraded, "upgrade", "t", env)
    if setfenv then setfenv(chunk, env) end
    return chunk()
end

-- Mock secret values for a client: they claim to be a string or number, as
-- the client's do, but raise on any use, so a missing guard shows up as a raw
-- Lua error. issecretvalue recognizes them.
function H.secrets(env)
    local function boom() error("attempt to use a secret value", 2) end
    local meta = {__len = boom, __index = boom, __newindex = boom, __concat = boom, __tostring = boom,
        __lt = boom, __le = boom, __call = boom, __add = boom, __sub = boom, __mul = boom, __div = boom,
        __mod = boom, __unm = boom, __pow = boom}
    local text, number = setmetatable({}, meta), setmetatable({}, meta)
    local kinds = {[text] = "string", [number] = "number"}
    local realType = type
    env.type = function(value) return kinds[value] or realType(value) end
    env.issecretvalue = function(value) return kinds[value] ~= nil end
    return {text = text, number = number}
end

-- Wrath: Titan Reforged (China, interface 38002). Its API set is unconfirmed,
-- so this profile removes everything newer that the libraries can use: the
-- chat-lockdown query and event, every Enum table, C_EncodingUtil,
-- Battle.net game data, logged and namespaced chat sends, and the veteran-trial
-- query. With globalsOnly, C_ChatInfo is gone too and only the pre-8.0 globals
-- remain (sends return nothing, as on old clients).
function H.titan(options)
    options = options or {}
    return function(env, client)
        client.interface = 38002
        local chat = env.C_ChatInfo
        chat.InChatMessagingLockdown = nil
        env.Enum = nil
        env.C_EncodingUtil, env.C_BattleNet, env.BNSendGameData = nil, nil, nil
        env.IsVeteranTrialAccount = nil
        if options.globalsOnly then
            env.C_ChatInfo = nil
            env.RegisterAddonMessagePrefix = chat.RegisterAddonMessagePrefix
            env.SendAddonMessage = function(...) chat.SendAddonMessage(...) end
        end
        local create = env.CreateFrame
        env.CreateFrame = function(...)
            local frame = create(...)
            local register = frame.RegisterEvent
            function frame:RegisterEvent(event)
                if event == "ADDON_RESTRICTION_STATE_CHANGED" then
                    error('Attempt to register unknown event "' .. event .. '"')
                end
                return register(self, event)
            end
            return frame
        end
    end
end

function H.world(root, libstub)
    local world = {now = 1000, timers = {}, clients = {}, wire = {}, delivering = {}}

    -- profile(env, client), if given, adjusts the client before the files load.
    function world:client(name, files, profile)
        local env = setmetatable({}, {__index = _G})
        env._G = env
        env.strmatch = string.match
        local client = {name = name, env = env, frames = {}, sent = {}}
        env.GetTime = function() return world.now end
        env.time = function() return 1800000000 end
        env.GetRealmName = function() return world.realm or "" end
        env.GetNormalizedRealmName = function() return world.realm and world.realm:gsub("[%s%-]", "") or nil end
        env.GetBuildInfo = function() return "12.1.7", "60000", "Dec 1 2026", client.interface or 120107 end
        env.IsInInstance = function() return client.inInstance or false, client.inInstance and "raid" or "none" end
        env.IsTrialAccount = function() return client.trial or false end
        env.IsVeteranTrialAccount = function() return false end
        env.GetUnitName = function() return name end
        env.C_Timer = {After = function(delay, fn)
            world.timers[#world.timers + 1] = {at = world.now + delay, fn = fn}
        end}
        env.geterrorhandler = function() return world.errorHandler or function(e) error(e, 0) end end
        -- Post-hook like the client's: the original runs first, then the hook.
        env.hooksecurefunc = function(owner, name, hookFn)
            if type(owner) == "string" then owner, name, hookFn = env, owner, name end
            local original = owner[name]
            owner[name] = function(...)
                local results = {n = select("#", ...), original(...)}
                hookFn(...)
                return (unpack or table.unpack)(results, 1, #results)
            end
        end
        env.SendChatMessage = function(text) client.chat = (client.chat or 0) + 1 end
        env.Enum = {SendAddonMessageResult = {Success = 0, InvalidPrefix = 1, InvalidMessage = 2,
            AddonMessageThrottle = 3, ChannelThrottle = 8, GeneralError = 9},
            AddOnRestrictionType = {Combat = 0, Encounter = 1, ChallengeMode = 2, PvPMatch = 3, Map = 4, Chat = 5},
            AddOnRestrictionState = {Inactive = 0, Activating = 1, Active = 2}}
        env.CreateFrame = function()
            local frame = {scripts = {}, shown = true, events = {}}
            function frame:SetScript(key, fn) self.scripts[key] = fn end
            function frame:RegisterEvent(event) self.events[event] = true end
            function frame:Show() self.shown = true end
            function frame:Hide() self.shown = false end
            client.frames[#client.frames + 1] = frame
            return frame
        end
        env.C_ChatInfo = {
            RegisterAddonMessagePrefix = function() return true end,
            InChatMessagingLockdown = function() return client.lockdown or false end,
            SendAddonMessage = function(prefix, text, channel, target)
                assert(type(text) == "string" and #text <= 255 and not text:find("\0", 1, true),
                    "the client would reject this message")
                if client.nativeResult then
                    local result = client.nativeResult(prefix, text, channel, target)
                    if result ~= nil and result ~= 0 then return result end
                end
                local packet = {sender = name, prefix = prefix, text = text, channel = channel,
                    target = target, at = world.now}
                world.wire[#world.wire + 1] = packet
                client.sent[#client.sent + 1] = packet
                world.delivering[#world.delivering + 1] = packet
                return 0
            end,
        }
        if profile then profile(env, client) end
        H.load(root .. (libstub or "LibStub/LibStub.lua"), env)
        for _, file in ipairs(files or {}) do H.load(root .. file, env) end
        world.clients[#world.clients + 1] = client
        return client
    end

    function world:fire(client, event, ...)
        for _, frame in ipairs(client.frames) do
            if frame.events[event] and frame.scripts.OnEvent then frame.scripts.OnEvent(frame, event, ...) end
        end
    end

    function world:inject(client, prefix, text, channel, sender)
        self:fire(client, "CHAT_MSG_ADDON", prefix, text, channel, sender)
    end

    function world:deliver()
        local packets = self.delivering
        self.delivering = {}
        for _, packet in ipairs(packets) do
            for _, client in ipairs(self.clients) do
                if client.name ~= packet.sender and not client.offline
                    and (packet.channel ~= "WHISPER" or packet.target == client.name
                        or packet.target:match("^([^%-]+)") == client.name) then
                    local realm = self.realm and self.realm:gsub("[%s%-]", "")
                    local sender = realm and packet.sender .. "-" .. realm or packet.sender
                    self:inject(client, packet.prefix, packet.text, packet.channel, sender)
                end
            end
        end
    end

    function world:step(dt)
        dt = dt or 0.05
        self.now = self.now + dt
        for _, client in ipairs(self.clients) do
            for _, frame in ipairs(client.frames) do
                if frame.shown and frame.scripts.OnUpdate then frame.scripts.OnUpdate(frame, dt) end
            end
        end
        self:deliver()
        local due, keep = {}, {}
        for _, timer in ipairs(self.timers) do
            if timer.at <= self.now then due[#due + 1] = timer else keep[#keep + 1] = timer end
        end
        self.timers = keep
        for _, timer in ipairs(due) do timer.fn() end
    end

    function world:run(seconds, dt)
        local stop = self.now + seconds
        while self.now < stop - 1e-9 do self:step(dt) end
    end

    function world:runUntil(predicate, seconds, dt)
        local stop = self.now + (seconds or 60)
        while not predicate() do
            if self.now >= stop then return false end
            self:step(dt)
        end
        return true
    end

    return world
end

function H.suite(title)
    local suite = {passed = 0, failed = 0}
    function suite.test(name, fn)
        local ok, failure = pcall(fn)
        if ok then suite.passed = suite.passed + 1
        else suite.failed = suite.failed + 1; print("FAIL " .. name .. ": " .. tostring(failure)) end
    end
    function suite.finish()
        print(string.format("%s: %d passed, %d failed", title, suite.passed, suite.failed))
        if suite.failed > 0 then os.exit(1) end
    end
    return suite
end

function H.eq(actual, expected, message)
    if actual ~= expected then
        error((message or "value") .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual), 2)
    end
end

return H
