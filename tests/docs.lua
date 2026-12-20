-- Checks the docs against the repository. Usage (from the LibAuro folder):
--   lua tests/docs.lua
-- Needs git on PATH. Fails when:
--   * a relative link points at a missing file or a missing heading;
--   * a docs page isn't reachable by links from README.md;
--   * a quoted path such as `tests/harness.lua` doesn't exist;
--   * the README's client table and LibAuro.toc list different interfaces.

local root = (arg and arg[0] or ""):match("^(.-)tests[/\\]docs%.lua$") or ""

local function read(path)
    local file = io.open(root .. path, "rb")
    if not file then return nil end
    local text = file:read("*a")
    file:close()
    return text
end

local listing = assert(io.popen('git -C "' .. (root ~= "" and root or ".") .. '" ls-files'))
local tracked, pages = {}, {}
for path in listing:lines() do
    tracked[path] = true
    if path:match("%.md$") then pages[#pages + 1] = path end
end
listing:close()
assert(tracked["README.md"], "git listed no files; run this from the LibAuro folder")
table.sort(pages)

local problems = {}
local function problem(message) problems[#problems + 1] = message end

-- Resolves "a/b/../c" style paths relative to the page's folder.
local function resolve(page, target)
    local parts = {}
    for part in ((page:match("^(.*)/") or "") .. "/" .. target):gmatch("[^/]+") do
        if part == ".." then parts[#parts] = nil
        elseif part ~= "." then parts[#parts + 1] = part end
    end
    return table.concat(parts, "/")
end

-- GitHub's heading anchors: lower case, punctuation dropped, spaces to dashes.
local anchorCache = {}
local function anchors(path)
    if anchorCache[path] then return anchorCache[path] end
    local set, inCode = {}, false
    for line in ((read(path) or "") .. "\n"):gmatch("(.-)\r?\n") do
        if line:match("^```") then inCode = not inCode end
        local heading = not inCode and line:match("^#+%s+(.-)%s*$")
        if heading then
            local slug = heading:lower():gsub("[^%w%s%-_]", ""):gsub("%s", "-")
            set[slug] = true
        end
    end
    anchorCache[path] = set
    return set
end

local function isFolder(path)
    for name in pairs(tracked) do
        if name:sub(1, #path + 1) == path .. "/" then return true end
    end
    return false
end

local linksFrom = {}
for _, page in ipairs(pages) do
    local text = read(page) or ""
    linksFrom[page] = {}
    for target in text:gmatch("%]%(([^)%s]+)%)") do
        if not target:match("^%a+:") then
            local file, anchor = target:match("^([^#]*)#?(.*)$")
            local path = file == "" and page or resolve(page, file)
            if not tracked[path] and not isFolder(path) then
                problem(page .. ": link to missing " .. target)
            elseif anchor ~= "" and path:match("%.md$") and not anchors(path)[anchor] then
                problem(page .. ": no heading for " .. target)
            elseif path:match("%.md$") then
                linksFrom[page][#linksFrom[page] + 1] = path
            end
        end
    end
    for quoted in text:gmatch("`([%w_%-%./]+)`") do
        if quoted:find("/", 1, true) and quoted:match("%.%a+$") and not quoted:match("^%.%.?/")
            and not tracked[quoted] then
            problem(page .. ": `" .. quoted .. "` doesn't exist")
        end
    end
end

-- Every page must be reachable from README.md.
local seen, queue = {["README.md"] = true}, {"README.md"}
while #queue > 0 do
    local page = table.remove(queue)
    for _, target in ipairs(linksFrom[page] or {}) do
        if not seen[target] then
            seen[target] = true
            queue[#queue + 1] = target
        end
    end
end
for _, page in ipairs(pages) do
    if not seen[page] then problem(page .. ": no link reaches this page from README.md") end
end

-- The README's client table must list the TOC's interfaces.
local function sorted(set)
    local list = {}
    for value in pairs(set) do list[#list + 1] = value end
    table.sort(list)
    return table.concat(list, ", ")
end
local tocLine = assert((read("LibAuro.toc") or ""):match("## Interface:%s*([^\r\n]+)"), "LibAuro.toc has no Interface line")
local toc, readme = {}, {}
for number in tocLine:gmatch("%d+") do toc[number] = true end
local section = assert((read("README.md") or ""):match("\n## Supported clients\n(.-)\n## "), "README has no Supported clients section")
for number in section:gmatch("\n|[^|\n]+|%s*(%d+)%s*|") do readme[number] = true end
if sorted(toc) ~= sorted(readme) then
    problem("README.md: Supported clients lists " .. sorted(readme) .. " but LibAuro.toc has " .. sorted(toc))
end

for _, message in ipairs(problems) do print("FAIL " .. message) end
print(("docs: %d pages, %d problems"):format(#pages, #problems))
if #problems > 0 then os.exit(1) end
