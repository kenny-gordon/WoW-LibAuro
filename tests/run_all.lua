-- Runs every library's offline tests, then the docs check (tests/docs.lua).
-- Usage (from the LibAuro folder):  lua tests/run_all.lua
-- Each tests/<Library>/run.lua must run from the LibAuro folder and exit
-- non-zero when a test fails.

local libraries = {
    "AuroThrottle-1.0",
    "AuroComm-1.0",
    "AuroCodec-1.0",
    "AuroEvents-1.0",
    "AuroClient-1.0",
}

-- The interpreter running this script, so every suite uses the same Lua.
local lua = arg and arg[-1] or "lua"
local root = (arg and arg[0] or ""):match("^(.-)tests[/\\]run_all%.lua$") or ""

local function succeeded(a, b, c)
    if type(a) == "number" then return a == 0 end -- Lua 5.1
    return a == true and b == "exit" and c == 0   -- Lua 5.2+
end

local failedSuites, missing = {}, {}
for _, name in ipairs(libraries) do
    local script = root .. "tests/" .. name .. "/run.lua"
    local file = io.open(script, "r")
    if not file then
        missing[#missing + 1] = name
    else
        file:close()
        print("== " .. name)
        local command = ('"%s" "%s"'):format(lua, script)
        -- cmd.exe strips the outer quotes of a command that starts with one.
        if package.config:sub(1, 1) == "\\" then command = '"' .. command .. '"' end
        if not succeeded(os.execute(command)) then
            failedSuites[#failedSuites + 1] = name
        end
    end
end

print("== docs")
local docsCommand = ('"%s" "%s"'):format(lua, root .. "tests/docs.lua")
if package.config:sub(1, 1) == "\\" then docsCommand = '"' .. docsCommand .. '"' end
if not succeeded(os.execute(docsCommand)) then failedSuites[#failedSuites + 1] = "docs" end

print("")
if #missing > 0 then print("No tests found for: " .. table.concat(missing, ", ")) end
if #failedSuites > 0 then
    print("FAILED: " .. table.concat(failedSuites, ", "))
    os.exit(1)
end
print(("All %d suites and the docs check passed."):format(#libraries - #missing))
if #missing > 0 then os.exit(1) end
