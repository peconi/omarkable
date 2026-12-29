-- omarkable's KOReader defaults merged into a user's own settings (apps/pen). omarkable-pen runs it
-- with KOReader's own luajit before KOReader starts (never while one runs, which rewrites its
-- files on exit):
--   luajit omarkable-defaults.lua KOREADER_DIR HOME STATE_FILE
-- 1. settings/opds.lua, KOReader's OPDS catalog list: missing, it is written with KOReader's own
--    catalogs (Standard Ebooks among them); present without Standard Ebooks, that one is added at
--    the end and nothing else changes. A catalog the user removed later is not added again: the
--    state file records that it was offered.
-- 2. settings.reader.lua: download_dir (where catalog downloads land) is set to ~/Documents/Books
--    once when the user has none; a user's own choice stays.
-- 3. settings.reader.lua: the global document defaults (Render mode book, L/R margins 20, top and
--    bottom 15), each once and only where the user has no global value of his own.
-- A file that does not load is left alone. Every write goes to a temp file, is read back and
-- compared with what was meant, and only then renamed into place.
-- SPDX-License-Identifier: MIT

local kodir, home, state = arg[1], arg[2], arg[3]
if not (kodir and home and state) then
    io.stderr:write("usage: omarkable-defaults.lua KOREADER_DIR HOME STATE_FILE\n")
    os.exit(2)
end

local SE = { title = "Standard Ebooks", url = "https://standardebooks.org/feeds/opds" }
-- KOReader v2026.07.1's own list (plugins/opds.koplugin/main.lua, default_servers), the list a new
-- KOReader starts with; apps/pen/install.sh pins that release.
local KO_SERVERS = {
    { title = "Project Gutenberg", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" },
    { title = "Standard Ebooks", url = "https://standardebooks.org/feeds/opds" },
    { title = "ManyBooks", url = "http://manybooks.net/opds/index.php" },
    { title = "Internet Archive", url = "https://bookserver.archive.org/" },
    { title = "textos.info (Spanish)", url = "https://www.textos.info/catalogo.atom" },
    { title = "Gallica (French)", url = "https://gallica.bnf.fr/opds" },
}

local function log(msg) io.stderr:write("omarkable-pen: KOReader defaults: " .. msg .. "\n") end

-- Loads a settings file as data only (no globals): a table, or nil and "absent" or "unreadable".
local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil, "absent" end
    local src = f:read("*a")
    f:close()
    local chunk
    if setfenv then
        chunk = loadstring(src, "=" .. path)
        if chunk then setfenv(chunk, {}) end
    else
        chunk = load(src, "=" .. path, "t", {})
    end
    if not chunk then return nil, "unreadable" end
    local ok, t = pcall(chunk)
    if ok and type(t) == "table" then return t end
    return nil, "unreadable"
end

-- KOReader's own layout (frontend/dump.lua): sorted keys, four spaces per level.
local function number(v)
    if v ~= v then return "0/0" end
    if v == math.huge then return "1/0" end
    if v == -math.huge then return "-1/0" end
    if v == math.floor(v) and math.abs(v) < 2^53 then return string.format("%d", v) end
    return string.format("%.17g", v)
end
local function keyorder(a, b)
    local ta, tb = type(a), type(b)
    if ta ~= tb then return ta < tb end
    if ta == "number" or ta == "string" then return a < b end
    return tostring(a) < tostring(b)
end
local function serialize(v, indent, out)
    local t = type(v)
    if t == "string" then
        out[#out + 1] = string.format("%q", v)
    elseif t == "number" then
        out[#out + 1] = number(v)
    elseif t == "boolean" then
        out[#out + 1] = tostring(v)
    elseif t == "table" then
        local keys = {}
        for k in pairs(v) do
            local tk = type(k)
            if tk ~= "string" and tk ~= "number" and tk ~= "boolean" then error("key of type " .. tk) end
            keys[#keys + 1] = k
        end
        table.sort(keys, keyorder)
        out[#out + 1] = "{\n"
        for _, k in ipairs(keys) do
            out[#out + 1] = indent .. "    ["
            serialize(k, "", out)
            out[#out + 1] = "] = "
            serialize(v[k], indent .. "    ", out)
            out[#out + 1] = ",\n"
        end
        out[#out + 1] = indent .. "}"
    else
        error("value of type " .. t)
    end
end
local function same(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) == "number" and a ~= a then return b ~= b end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do if not same(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
local function write(path, t)
    local out = { "-- " .. path .. " (KOReader's settings; omarkable added its defaults)\nreturn " }
    local ok, err = pcall(serialize, t, "", out)
    if not ok then log(path .. ": not written (" .. tostring(err) .. ")"); return false end
    out[#out + 1] = "\n"
    local tmp = path .. ".omk-tmp"
    local f = io.open(tmp, "wb")
    if not f then log(path .. ": cannot write"); return false end
    f:write(table.concat(out))
    f:close()
    local back = read(tmp)
    if not back or not same(back, t) then
        os.remove(tmp)
        log(path .. ": not written (the copy did not read back the same)")
        return false
    end
    local renamed, rerr = os.rename(tmp, path)
    if not renamed then os.remove(tmp); log(path .. ": " .. tostring(rerr)); return false end
    return true
end

-- Without the record, a catalog the user removes would come back: change nothing then.
do
    local f = io.open(state, "ab")
    if not f then log("cannot write " .. state .. ": nothing changed"); os.exit(0) end
    f:close()
end
local done = {}
do
    local f = io.open(state, "rb")
    if f then
        for line in f:lines() do done[line] = true end
        f:close()
    end
end
local function record(key)
    if done[key] then return end
    done[key] = true
    local f = io.open(state, "ab")
    if f then f:write(key .. "\n"); f:close() end
end

-- 1. The catalogs.
local function has_se(servers)
    for _, s in pairs(servers) do
        if type(s) == "table" and type(s.url) == "string" and s.url:lower():find("standardebooks.org", 1, true) then
            return true
        end
    end
    return false
end
local opds_path = kodir .. "/settings/opds.lua"
local opds, why = read(opds_path)
if why == "absent" then
    local servers = {}
    for i, s in ipairs(KO_SERVERS) do servers[i] = { title = s.title, url = s.url } end
    if not has_se(servers) then servers[#servers + 1] = { title = SE.title, url = SE.url } end
    if write(opds_path, { servers = servers }) then record("opds-standard-ebooks") end
elseif opds then
    if type(opds.servers) ~= "table" then opds.servers = nil end
    if has_se(opds.servers or {}) then
        record("opds-standard-ebooks")
    elseif not done["opds-standard-ebooks"] then
        local servers = opds.servers or {}
        servers[#servers + 1] = { title = SE.title, url = SE.url }
        opds.servers = servers
        if write(opds_path, opds) then record("opds-standard-ebooks"); log("added Standard Ebooks to the OPDS catalogs") end
    end
else
    log(opds_path .. " does not load: left alone")
end

-- 2. Where catalog downloads land.
local reader_path = kodir .. "/settings.reader.lua"
local reader = read(reader_path)
if reader then
    local changed = false
    if reader.download_dir == nil and not done["download-dir"] then
        reader.download_dir = home .. "/Documents/Books"
        changed = true
    end
    -- 3. KOReader's global document defaults, what its own "Set as default" (a hold on an option in
    --    the bottom menu) writes: Render mode book, left and right margins 20, top and bottom 15 (the
    --    owner, 2026-12-29). KOReader v2026.07.1's own: web (readertypeset.lua gives a new book 3 when
    --    no global value is set), {10, 10}, 15 and 15. Only where the user has no global value of his
    --    own, and once: a value is never written again after it was applied. A book already opened
    --    keeps the values in its own settings (its .sdr sidecar), which this never reads.
    for _, d in ipairs({
        { "copt_block_rendering_mode", 2 },          -- creoptions.lua: 0 legacy, 1 flat, 2 book, 3 web
        { "copt_h_page_margins", { 20, 20 } },       -- L/R Margins (DCREREADER_CONFIG_H_MARGIN_SIZES_X_LARGE)
        { "copt_t_page_margin", 15 },                -- Top Margin
        { "copt_b_page_margin", 15 },                -- Bottom Margin
    }) do
        local key, value = d[1], d[2]
        if reader[key] == nil and not done[key] then
            reader[key] = type(value) == "table" and { value[1], value[2] } or value
            changed = true
        end
    end
    if not changed or write(reader_path, reader) then
        record("download-dir")
        for _, key in ipairs({ "copt_block_rendering_mode", "copt_h_page_margins", "copt_t_page_margin", "copt_b_page_margin" }) do
            record(key)
        end
    end
end
