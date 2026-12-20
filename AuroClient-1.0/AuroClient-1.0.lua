--[[
AuroClient-1.0
Small cross-client helpers for World of Warcraft addons: client detection,
secret-value safety, safe aura iteration, addon chat lockdown and mouse focus.

Scope: only things that still differ between current clients or that Midnight
made unsafe. The C_AddOns, C_Container, C_Spell, C_Item and C_CurrencyInfo
namespaces exist on the current clients (unconfirmed on Titan Reforged), so call
them directly, guarded with Client.Has where unsure.

Design rules:
  * Depends only on LibStub. No SavedVariables, no frames, no events, no hooks.
  * Never writes to Blizzard globals. Everything lives on the library table.
  * Resolved once, at load time, except where noted.
  * Upgrade-safe: a newer copy reuses and refills the module tables.
  * lib.Supports("Module.Func") reports whether a native implementation exists.
]]

local MAJOR, MINOR = "AuroClient-1.0", 1
local lib = LibStub:NewLibrary(MAJOR, MINOR)
if not lib then return end

local _G = _G
local type, pcall, pairs, error, tonumber = type, pcall, pairs, error, tonumber
local strmatch, strfind, gmatch = string.match, string.find, string.gmatch

-- Module tables are reused when a newer copy of the library loads, and filled
-- in again, so addons that cached `lib.Client` (or any module) in a local see
-- the upgraded functions. Stale entries from the older copy are removed.
local function module(name)
    local t = lib[name]
    if type(t) ~= "table" then
        t = {}
        lib[name] = t
    else
        for k in pairs(t) do t[k] = nil end
    end
    return t
end

local supported = module("supported")

function lib.Supports(name)
    return supported[name] == true
end

-- Look up a dotted global path such as "C_UnitAuras.GetAuraDataByIndex".
local function resolve(path)
    local node = _G
    for part in gmatch(path, "[^%.]+") do
        if type(node) ~= "table" then return nil end
        node = node[part]
    end
    return node
end

local function fn(path)
    local f = resolve(path)
    if type(f) == "function" then return f end
    return nil
end

local issecretvalue = fn("issecretvalue")
local function isSecret(v)
    return issecretvalue ~= nil and issecretvalue(v) and true or false
end

---------------------------------------------------------------------------
-- Client
---------------------------------------------------------------------------
local Client = module("Client")

do
    local getBuildInfo = fn("GetBuildInfo")
    local version, build, date, interface
    if getBuildInfo then version, build, date, interface = getBuildInfo() end
    interface = tonumber(interface) or 0
    Client.version = version
    Client.build = tonumber(build)
    Client.date = date
    Client.interface = interface

    -- Interface ranges:
    --   >= 100000         RETAIL       (e.g. 120107, PTR 120200)
    --   16000 - 19999     FOREVER      (e.g. 16001)
    --   < 20000 (other)   CLASSIC_ERA  (e.g. 11509)
    --   20000 - 99999     CLASSIC_PROG (e.g. 20506, 38002, 50504)
    local flavor
    if interface >= 100000 then
        flavor = "RETAIL"
    elseif interface >= 16000 and interface < 20000 then
        flavor = "FOREVER"
    elseif interface < 20000 then
        flavor = "CLASSIC_ERA"
    else
        flavor = "CLASSIC_PROG"
    end
    Client.flavor = flavor
    Client.isRetail = flavor == "RETAIL"
    Client.isForever = flavor == "FOREVER"
    Client.isClassicEra = flavor == "CLASSIC_ERA"
    Client.isClassicProg = flavor == "CLASSIC_PROG"
end

local hasCache = {}

-- Client.Has("C_EncodingUtil"), Client.Has("C_Spell.GetSpellName"),
-- Client.Has("SecretValues").
local special = {
    SecretValues = function() return type(_G.issecretvalue) == "function" end,
}

-- Checked on each call; only positive answers are cached, because
-- load-on-demand Blizzard addons can add APIs after this library loads.
function Client.Has(feature)
    if type(feature) ~= "string" or feature == "" then return false end
    if hasCache[feature] then return true end
    local result
    if special[feature] then
        result = special[feature]() and true or false
    else
        result = resolve(feature) ~= nil
    end
    if result then hasCache[feature] = true end
    return result
end

-- On FOREVER, names are returned verbatim: no realm suffix is invented.
-- Elsewhere, returns "Name-Realm" with the realm normalized (no spaces or
-- hyphens), using the player's realm when none is given.
function Client.NormalizeName(name)
    if isSecret(name) or type(name) ~= "string" or name == "" then return nil end
    if Client.isForever then return name end
    if strfind(name, "-", 1, true) then
        local n, realm = strmatch(name, "^([^%-]+)%-(.+)$")
        if n and realm then return n .. "-" .. realm:gsub("[%s%-]", "") end
        return name
    end
    local getRealm = _G.GetNormalizedRealmName
    local realm = type(getRealm) == "function" and getRealm() or nil
    if isSecret(realm) or type(realm) ~= "string" or realm == "" then return name end
    return name .. "-" .. realm
end

---------------------------------------------------------------------------
-- Secret: values Retail and Forever can mark as secret during combat. Never
-- compare, do math on, or concatenate a value before these helpers clear it.
---------------------------------------------------------------------------
local Secret = module("Secret")

do
    local canaccesstable = fn("canaccesstable")
    local issecrettable = fn("issecrettable")

    Secret.IsSecret = isSecret

    function Secret.CanAccessTable(t)
        if Secret.IsSecret(t) or type(t) ~= "table" then return false end
        if canaccesstable then return canaccesstable(t) and true or false end
        if issecrettable then return not issecrettable(t) end
        return true
    end

    function Secret.Number(v, fallback)
        if Secret.IsSecret(v) or type(v) ~= "number" then return fallback end
        return v
    end

    function Secret.String(v, fallback)
        if Secret.IsSecret(v) or type(v) ~= "string" then return fallback end
        return v
    end

    function Secret.Boolean(v, fallback)
        if Secret.IsSecret(v) or type(v) ~= "boolean" then return fallback end
        return v
    end
end

---------------------------------------------------------------------------
-- Aura: C_UnitAuras.GetAuraDataByIndex signature and AuraData shape, with a
-- UnitAura adapter for any client that lacks it.
---------------------------------------------------------------------------
local Aura = module("Aura")

do
    local byIndex = fn("C_UnitAuras.GetAuraDataByIndex")
    if not byIndex then
        local legacy = fn("UnitAura")
        if legacy then
            byIndex = function(unit, index, filter)
                local name, icon, count, dispelType, duration, expirationTime, source,
                      isStealable, showPersonal, spellId, canApply, isBoss, fromPlayer,
                      showAll, timeMod = legacy(unit, index, filter)
                if not name then return nil end
                return {
                    name = name, icon = icon, applications = count or 0,
                    dispelName = dispelType, duration = duration,
                    expirationTime = expirationTime, sourceUnit = source,
                    isStealable = isStealable, nameplateShowPersonal = showPersonal,
                    spellId = spellId, canApplyAura = canApply, isBossAura = isBoss,
                    isFromPlayerOrPlayerPet = fromPlayer, nameplateShowAll = showAll,
                    timeMod = timeMod,
                    isHelpful = type(filter) == "string" and strfind(filter, "HELPFUL", 1, true) ~= nil,
                    isHarmful = type(filter) == "string" and strfind(filter, "HARMFUL", 1, true) ~= nil,
                }
            end
        end
    end
    local function none() return nil end
    supported["Aura.GetByIndex"] = byIndex ~= nil
    supported["Aura.GetBuff"] = byIndex ~= nil
    supported["Aura.GetDebuff"] = byIndex ~= nil
    supported["Aura.ForEach"] = byIndex ~= nil
    Aura.GetByIndex = byIndex or none

    -- "HELPFUL" or "HARMFUL", plus the caller's extra filter when it is a
    -- non-empty string.
    local function withBase(base, filter)
        if type(filter) == "string" and filter ~= "" then return base .. "|" .. filter end
        return base
    end

    function Aura.GetBuff(unit, index, filter)
        if not byIndex then return nil end
        return byIndex(unit, index, withBase("HELPFUL", filter))
    end

    function Aura.GetDebuff(unit, index, filter)
        if not byIndex then return nil end
        return byIndex(unit, index, withBase("HARMFUL", filter))
    end

    local MAX_AURAS = 255
    local CanAccessTable = Secret.CanAccessTable

    -- Calls callback(aura, index) for each aura on `unit` matching `filter`.
    -- Return true from the callback to stop. Inaccessible (secret) aura
    -- tables are skipped; a query that errors ends the scan instead of
    -- raising. Returns the number of auras visited.
    function Aura.ForEach(unit, filter, callback)
        if type(callback) ~= "function" then
            error("AuroClient-1.0: Aura.ForEach(unit, filter, callback): callback must be a function", 2)
        end
        if not byIndex then return 0 end
        local visited = 0
        for index = 1, MAX_AURAS do
            local ok, aura = pcall(byIndex, unit, index, filter)
            if not ok or aura == nil then break end
            if CanAccessTable(aura) then
                visited = visited + 1
                if callback(aura, index) then break end
            end
        end
        return visited
    end
end

---------------------------------------------------------------------------
-- Chat: addon chat lockdown.
---------------------------------------------------------------------------
local Chat = module("Chat")

do
    -- True while the client blocks addon chat (Midnight: instance encounters,
    -- active keystones, PvP matches). False on clients without the API.
    -- Deliberately not based on C_ChatInfo.AreOutgoingAddonChatMessagesRestricted,
    -- which Forever 1.60.1 reports as true in the open world while sends succeed.
    local lockdown = fn("C_ChatInfo.InChatMessagingLockdown")
    supported["Chat.InLockdown"] = lockdown ~= nil
    function Chat.InLockdown()
        if not lockdown then return false end
        local ok, locked = pcall(lockdown)
        return ok and locked == true
    end
end

---------------------------------------------------------------------------
-- UI: mouse focus (GetMouseFoci replaced GetMouseFocus on modern clients).
---------------------------------------------------------------------------
local UI = module("UI")

do
    local foci = fn("GetMouseFoci")
    local focus = fn("GetMouseFocus")
    supported["UI.GetMouseFocus"] = (foci or focus) ~= nil
    if foci then
        function UI.GetMouseFocus()
            local list = foci()
            return type(list) == "table" and list[1] or nil
        end
    else
        UI.GetMouseFocus = focus or function() return nil end
    end
end
