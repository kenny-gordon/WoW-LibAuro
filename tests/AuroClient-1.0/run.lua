-- Offline tests: loads AuroClient-1.0 against mock client profiles.
-- Usage (from the LibAuro folder):  lua tests/AuroClient-1.0/run.lua

local root = (arg and arg[0] or ""):match("^(.-)tests[/\\]AuroClient%-1%.0[/\\]run%.lua$") or ""

local function loadInto(path, env)
    local chunk, err
    if setfenv then
        chunk, err = loadfile(root .. path)
        if chunk then setfenv(chunk, env) end
    else
        chunk, err = loadfile(root .. path, "t", env)
    end
    assert(chunk, err)
    chunk()
end

-- Build a fresh global environment for one client profile.
local function client(interface, globals)
    local env = {}
    for k, v in pairs(_G) do env[k] = v end
    env.strmatch = string.match
    env.LibStub = nil
    env.GetBuildInfo = function() return "x", "60000", "Dec 1 2026", interface end
    env.GetNormalizedRealmName = function() return "MyRealm" end
    for k, v in pairs(globals or {}) do env[k] = v end
    env._G = env
    loadInto("LibStub/LibStub.lua", env)
    loadInto("AuroClient-1.0/AuroClient-1.0.lua", env)
    return env.LibStub("AuroClient-1.0"), env
end

LOCKED = false
local passed, failed = 0, 0
local function test(name, f)
    local ok, err = pcall(f)
    if ok then passed = passed + 1 else failed = failed + 1; print("FAIL " .. name .. ": " .. tostring(err)) end
end
local function eq(a, b, msg)
    if a ~= b then error((msg or "") .. " expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end

---------------------------------------------------------------------------
-- Profiles
---------------------------------------------------------------------------
local nativeAuras = {
    { name = "Fort", spellId = 1, applications = 0 },
    { name = "Int", spellId = 2, applications = 0 },
    { name = "Kings", spellId = 3, applications = 0 },
}

local RETAIL = {
    C_Spell = { GetSpellName = function(id) return "Spell" .. id end },
    C_UnitAuras = { GetAuraDataByIndex = function(unit, i) return nativeAuras[i] end },
    C_ChatInfo = {
        RegisterAddonMessagePrefix = function() return true end,
        InChatMessagingLockdown = function() return LOCKED end,
    },
    GetMouseFoci = function() return { "focusFrame" } end,
    issecretvalue = function(v) return v == "SECRET" end,
}

-- Forever: modern (Midnight-based) client with secret values and no realm suffixes.
local FOREVER = {
    C_UnitAuras = RETAIL.C_UnitAuras,
    GetMouseFoci = RETAIL.GetMouseFoci,
    issecretvalue = RETAIL.issecretvalue,
}

-- Old-style client: legacy globals only.
local LEGACY = {
    UnitAura = function(unit, i, filter)
        if i <= 2 then return "Aura" .. i, 5, 2, "Magic", 30, 100, "player", false, false, 100 + i end
    end,
    GetMouseFocus = function() return "legacyFocus" end,
}

---------------------------------------------------------------------------
-- Tests
---------------------------------------------------------------------------
local R = client(120107, RETAIL)
local F = client(16001, FOREVER)
local E = client(11509, LEGACY)
local P = client(50504, LEGACY)

test("flavor detection", function()
    eq(R.Client.flavor, "RETAIL"); eq(F.Client.flavor, "FOREVER")
    eq(E.Client.flavor, "CLASSIC_ERA"); eq(P.Client.flavor, "CLASSIC_PROG")
end)

test("every currently playable client is detected", function()
    local expected = {
        [11509] = "CLASSIC_ERA",   -- Classic Era, Season of Discovery, Hardcore
        [16001] = "FOREVER",       -- WoW: Forever
        [20506] = "CLASSIC_PROG",  -- Burning Crusade Anniversary
        [38002] = "CLASSIC_PROG",  -- Wrath: Titan Reforged (China)
        [50504] = "CLASSIC_PROG",  -- Mists Classic
        [120107] = "RETAIL",       -- Retail (Midnight)
        [120200] = "RETAIL",       -- Retail PTR
    }
    for interface, flavor in pairs(expected) do
        eq(client(interface, LEGACY).Client.flavor, flavor, tostring(interface))
    end
end)

-- Titan Reforged's API set is not confirmed: mock a mixed one (modern aura
-- API, legacy mouse focus, no lockdown API, no secret values) and check that
-- feature detection, not the flavor, decides each helper.
test("Titan Reforged: helpers follow the APIs present", function()
    local T = client(38002, {
        C_UnitAuras = RETAIL.C_UnitAuras,
        GetMouseFocus = LEGACY.GetMouseFocus,
    })
    eq(T.Aura.GetByIndex, RETAIL.C_UnitAuras.GetAuraDataByIndex)
    eq(T.Aura.ForEach("player", "HELPFUL", function() end), 3)
    eq(T.UI.GetMouseFocus(), "legacyFocus")
    eq(T.Supports("Chat.InLockdown"), false); eq(T.Chat.InLockdown(), false)
    eq(T.Secret.IsSecret("SECRET"), false)
    eq(T.Client.Has("SecretValues"), false)
end)

test("TBC Anniversary: legacy aura adapter", function()
    local B = client(20506, LEGACY)
    eq(B.Aura.GetBuff("player", 1).name, "Aura1")
    eq(B.Supports("Aura.ForEach"), true)
end)

test("native aura query is passed through untouched", function()
    eq(R.Aura.GetByIndex, RETAIL.C_UnitAuras.GetAuraDataByIndex)
end)

test("Client.Has", function()
    eq(R.Client.Has("C_Spell"), true)
    eq(R.Client.Has("C_Spell.GetSpellName"), true)
    eq(R.Client.Has("SecretValues"), true)
    eq(E.Client.Has("C_Spell"), false)
    eq(E.Client.Has("SecretValues"), false)
end)

test("Client.Has picks up APIs added after load", function()
    local S, env = client(120107, RETAIL)
    eq(S.Client.Has("C_LateAddon.Thing"), false)
    env.C_LateAddon = { Thing = function() end }
    eq(S.Client.Has("C_LateAddon.Thing"), true)
end)

test("NormalizeName", function()
    eq(R.Client.NormalizeName("Bob"), "Bob-MyRealm")
    eq(R.Client.NormalizeName("Bob-Other Realm"), "Bob-OtherRealm")
    eq(F.Client.NormalizeName("Bob"), "Bob")
    eq(R.Client.NormalizeName(""), nil)
end)

test("Aura.ForEach native + legacy + early stop", function()
    eq(R.Aura.ForEach("player", "HELPFUL", function() end), 3)
    local names = {}
    E.Aura.ForEach("player", "HARMFUL", function(a) names[#names + 1] = a.name end)
    eq(#names, 2); eq(names[1], "Aura1")
    eq(R.Aura.ForEach("player", "HELPFUL", function(a) return a.name == "Int" end), 2)
end)

test("Aura legacy shape", function()
    local a = E.Aura.GetDebuff("target", 1)
    eq(a.applications, 2); eq(a.dispelName, "Magic"); eq(a.spellId, 101); eq(a.isHarmful, true)
end)

test("Aura.ForEach survives errors", function()
    local X = client(120107, { C_UnitAuras = { GetAuraDataByIndex = function() error("boom") end } })
    eq(X.Aura.ForEach("player", "HELPFUL", function() end), 0)
end)

test("Secret helpers", function()
    eq(R.Secret.IsSecret("SECRET"), true)
    eq(R.Secret.Number("SECRET", 0), 0)
    eq(R.Secret.Number(5, 0), 5)
    eq(E.Secret.IsSecret("SECRET"), false)
end)

test("Supports() and safe fallbacks", function()
    eq(R.Supports("Aura.ForEach"), true)
    local N = client(11509, {})
    eq(N.Supports("Aura.ForEach"), false)
    eq(N.Aura.ForEach("player", "HELPFUL", function() end), 0)
    eq(N.Aura.GetBuff("player", 1), nil)
    eq(N.Supports("UI.GetMouseFocus"), false)
    eq(N.UI.GetMouseFocus(), nil)
    eq(N.Supports("Removed.Thing"), false)
end)

test("obsolete wrappers are gone", function()
    eq(R.Container, nil); eq(R.Spell, nil); eq(R.Item, nil)
    eq(R.AddOns, nil); eq(R.Currency, nil)
end)

test("UI", function()
    eq(R.UI.GetMouseFocus(), "focusFrame")
    eq(E.UI.GetMouseFocus(), "legacyFocus")
end)

test("Chat.InLockdown", function()
    LOCKED = true
    eq(R.Chat.InLockdown(), true)
    LOCKED = false
    eq(R.Chat.InLockdown(), false)
    eq(R.Supports("Chat.InLockdown"), true)
    eq(E.Chat.InLockdown(), false)
    eq(E.Supports("Chat.InLockdown"), false)
end)

test("Forever has secret values", function()
    eq(F.Secret.IsSecret("SECRET"), true)
    eq(F.Client.Has("SecretValues"), true)
end)

test("does not write Blizzard globals", function()
    local _, env = client(11509, LEGACY)
    eq(env.C_UnitAuras, nil); eq(env.C_ChatInfo, nil); eq(env.GetMouseFoci, nil)
end)

-- Load a copy of the library with a higher MINOR into an existing environment,
-- the way a newer embedded copy loads after an older one in game.
local function upgrade(env)
    local f = assert(io.open(root .. "AuroClient-1.0/AuroClient-1.0.lua", "rb"))
    local source = f:read("*a"); f:close()
    local newer, count = source:gsub('"AuroClient%-1%.0", 1\n', '"AuroClient-1.0", 2\n', 1)
    assert(count == 1, "MINOR substitution did not happen")
    local chunk
    if setfenv then chunk = assert(loadstring(newer)); setfenv(chunk, env)
    else chunk = assert(load(newer, "=upgrade", "t", env)) end
    chunk()
end

test("upgrade keeps module tables, so cached locals see new code", function()
    local S, env = client(120107, RETAIL)
    local cachedClient, cachedAura, cachedSecret = S.Client, S.Aura, S.Secret
    local oldForEach = S.Aura.ForEach
    S.Client.staleField = true
    upgrade(env)
    local U = env.LibStub("AuroClient-1.0")
    eq(U, S, "same library table")
    eq(U.Client, cachedClient); eq(U.Aura, cachedAura); eq(U.Secret, cachedSecret)
    eq(cachedAura.ForEach ~= oldForEach, true, "functions replaced")
    eq(cachedClient.staleField, nil, "stale entries removed")
    eq(cachedClient.flavor, "RETAIL")
    eq(U.Supports("Aura.ForEach"), true)
    eq(select(2, env.LibStub:GetLibrary("AuroClient-1.0")), 2)
end)

test("bad input never raises where a fallback exists", function()
    eq(R.Client.Has(nil), false); eq(R.Client.Has(42), false); eq(R.Client.Has(""), false)
    eq(R.Client.NormalizeName("SECRET"), nil)
    eq(R.Client.NormalizeName(42), nil)
    eq(E.Aura.GetBuff("player", 1, 42).name, "Aura1")
    eq(E.Aura.GetBuff("player", 1, {}).name, "Aura1")
    eq(E.Aura.GetDebuff("player", 1, {}).isHarmful, true)
    eq(E.Aura.GetByIndex("player", 1, 42).isHelpful, false)
    eq(E.Aura.GetByIndex("player", 1, {}).isHelpful, false)
end)

test("secret realm name is not concatenated", function()
    local S = client(120107, { issecretvalue = RETAIL.issecretvalue, GetNormalizedRealmName = function() return "SECRET" end })
    eq(S.Client.NormalizeName("Bob"), "Bob")
end)

test("ForEach rejects a missing callback with a clear error", function()
    local ok, err = pcall(R.Aura.ForEach, "player", "HELPFUL", nil)
    eq(ok, false)
    eq(tostring(err):find("callback must be a function", 1, true) ~= nil, true, tostring(err))
end)

test("loads without GetBuildInfo, and tolerates GetMouseFoci returning nil", function()
    local S = client(120107, { GetMouseFoci = function() return nil end })
    eq(S.UI.GetMouseFocus(), nil)
    local env = {}
    for k, v in pairs(_G) do env[k] = v end
    env.LibStub = nil; env._G = env; env.strmatch = string.match
    loadInto("LibStub/LibStub.lua", env)
    loadInto("AuroClient-1.0/AuroClient-1.0.lua", env)
    local N = env.LibStub("AuroClient-1.0")
    eq(N.Client.interface, 0); eq(N.Client.flavor, "CLASSIC_ERA")
end)

test("LibStub refuses same/older minor", function()
    local _, env = client(120107, RETAIL)
    eq(env.LibStub:NewLibrary("AuroClient-1.0", 1), nil)
end)

print(("AuroClient-1.0: %d passed, %d failed"):format(passed, failed))
if failed > 0 then os.exit(1) end
