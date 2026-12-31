-- omarkable (apps/pen): more from KOReader's OPDS catalogs.
-- 1. CCEL, the Christian Classics Ethereal Library (ccel.org), has no OPDS feed (checked 2026-12-30:
--    /opds, /opds.xml and /catalog.opds answer 404, and so does its OpenSearch link /ccelsearch.xml).
--    Its page of every work it offers as ePub, https://ccel.org/index/format/epub, is read as the
--    catalog: one request when the catalog opens (kept for 30 minutes), each work becomes a book with
--    its ePub link (https://ccel.org/ccel/<a>/<author>/<work>/cache/<work>.epub, the link of its own
--    "Available formats" box), and Search filters that list on the tablet with no request at all.
--    ccel.org's robots.txt lets every agent in (crawl delay 10 s); its copyright page allows personal
--    use. A page that cannot be read is KOReader's own "Cannot get catalog info".
-- 2. Internet Archive downloads: archive.org sends each download on to one of its data servers, and
--    those answer HTTP 500 now and then (2026-12-30: dn760100.eu and dn760003.eu, to curl as well;
--    the next request worked). A failed archive.org download is tried again quietly, twice, 2 s
--    apart, before KOReader's own try (which shows its message when that fails too).
-- 3. The download buttons of a book: Internet Archive's "sample" link, its web reader page
--    (text/html), is left out (KOReader saved that page as an .htm book); its buttons, all titled
--    "Internet Archive", show the file type (PDF) instead; and a book offered both as EPUB and PDF
--    shows its EPUB buttons first.
-- Installed by omarkable-pen into ~/.config/koreader/patches/ (KOReader's user patches, priority 2:
-- after the UI is up), beside 2-omarkable-opds-search.lua and 2-omarkable-standardebooks.lua.
-- SPDX-License-Identifier: MIT

local ok, OPDSBrowser = pcall(require, "opdsbrowser")
if not ok then
    -- The OPDS plugin's folder is on package.path only once its plugin is loaded.
    package.path = package.path .. ";plugins/opds.koplugin/?.lua"
    ok, OPDSBrowser = pcall(require, "opdsbrowser")
end
if not ok or type(OPDSBrowser) ~= "table" or type(OPDSBrowser.parseFeed) ~= "function"
        or type(OPDSBrowser.downloadFile) ~= "function" or type(OPDSBrowser.showDownloads) ~= "function" then
    return
end
if OPDSBrowser._omarkable_opds_catalogs then return end
OPDSBrowser._omarkable_opds_catalogs = true

local CCEL_LIST = "https://ccel.org/index/format/epub"
local CCEL_KEEP = 30 * 60      -- seconds the list is kept
local IA_QUIET_TRIES = 2       -- quiet tries before KOReader's own
local IA_PAUSE = 2             -- seconds between tries
local OPEN_ACCESS = "http://opds-spec.org/acquisition/open-access"

local function log(level, ...)
    local logok, logger = pcall(require, "logger")
    if logok then logger[level](...) end
end

local function host_of(u)
    local h = type(u) == "string" and u:match("^[Hh][Tt][Tt][Pp][Ss]?://([^/:?#@]+)")
    return h and h:lower()
end

local function is_archive(u)
    local h = host_of(u)
    return h == "archive.org" or (h ~= nil and h:sub(-12) == ".archive.org")
end

-- 1. CCEL ------------------------------------------------------------------------------------

-- The words of a CCEL catalog address: "" for the list itself, the search words, or nil (not CCEL).
local function ccel_query(u)
    if type(u) ~= "string" then return nil end
    local rest = u:match("^[Hh][Tt][Tt][Pp][Ss]?://[Ww]*%.?[Cc][Cc][Ee][Ll]%.[Oo][Rr][Gg](/.*)$")
    if not rest then return nil end
    local path, q = rest:match("^([^?#]*)%??([^#]*)")
    if path ~= "/index/format/epub" and path ~= "/index/format/epub/" then return nil end
    local words = q:match("^query=(.*)$") or q:match("&query=(.*)$") or ""
    words = words:gsub("&.*$", ""):gsub("%+", " "):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    return words
end

local ENTITY = { amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " " }
local function clean(s)
    s = s:gsub("<[^>]*>", "")
    s = s:gsub("&#[xX](%x+);", function(h) local n = tonumber(h, 16); return n and n < 128 and string.char(n) or "" end)
    s = s:gsub("&#(%d+);", function(d) local n = tonumber(d); return n and n < 128 and string.char(n) or "" end)
    s = s:gsub("&(%a+);", function(e) return ENTITY[e] or "" end)
    return (s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- Every work on CCEL's ePub page: { title, author (or nil), epub }.
local function ccel_works(page)
    local works = {}
    for block in page:gmatch('<p class="List2">(.-)</p>') do
        local who, work, title = block:match('<a href="/ccel/([%w_%-]+)/([%w_%-]+)%.html">(.-)</a>')
        if who then
            local author = block:match('class="authorName">.-<a[^>]*>(.-)</a>')
            works[#works + 1] = {
                title = clean(title),
                author = author and clean(author) or nil,
                epub = "https://ccel.org/ccel/" .. who:sub(1, 1) .. "/" .. who .. "/" .. work .. "/cache/" .. work .. ".epub",
            }
        end
    end
    return works
end

local kept = { at = nil, works = nil }
local function ccel_list()
    if kept.works and kept.at and os.time() - kept.at < CCEL_KEEP then return kept.works end
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local body = {}
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT or 10, socketutil.LARGE_TOTAL_TIMEOUT or 30)
    local code = socket.skip(1, http.request{
        url = CCEL_LIST,
        headers = { ["Accept-Encoding"] = "identity" },
        sink = ltn12.sink.table(body),
    })
    socketutil:reset_timeout()
    if code ~= 200 then error("CCEL: HTTP " .. tostring(code)) end
    local works = ccel_works(table.concat(body))
    if #works == 0 then error("CCEL: no works in " .. CCEL_LIST) end
    kept.at, kept.works = os.time(), works
    return works
end

local function words_of(s)
    local w = {}
    for word in s:lower():gmatch("[%w\128-\255]+") do w[#w + 1] = word end
    return w
end

-- The catalog as an OPDS 2 feed (KOReader's genItemTableFromCatalog2 reads it).
local function ccel_catalog(query)
    local words = words_of(query)
    local pubs = {}
    for _, w in ipairs(ccel_list()) do
        local hay = (w.title .. " " .. (w.author or "")):lower()
        local all = true
        for _, word in ipairs(words) do
            if not hay:find(word, 1, true) then all = false; break end
        end
        if all then
            pubs[#pubs + 1] = {
                metadata = { title = w.title, author = w.author and { name = w.author } or nil },
                links = { { rel = OPEN_ACCESS, type = "application/epub+zip", href = w.epub } },
            }
        end
    end
    return {
        is_opds2 = true,
        metadata = { title = #words > 0 and ("CCEL: " .. query) or "CCEL" },
        links = { { rel = "search", type = "application/opds+json", href = CCEL_LIST .. "{?query}", templated = true } },
        publications = pubs,
    }
end

local parseFeed = OPDSBrowser.parseFeed
function OPDSBrowser:parseFeed(item_url)
    local query = ccel_query(item_url)
    if query == nil then return parseFeed(self, item_url) end
    return ccel_catalog(query)
end

-- 2. Internet Archive downloads ------------------------------------------------------------------

local function quiet_get(local_path, remote_url, username, password)
    local f = io.open(local_path, "w")
    if not f then return nil end
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    local fine, code = pcall(function()
        return socket.skip(1, http.request{
            url = remote_url,
            headers = { ["Accept-Encoding"] = "identity" },
            sink = ltn12.sink.file(f),
            user = username,
            password = password,
        })
    end)
    socketutil:reset_timeout()
    return fine and code or nil
end

local function pause(s)
    local sok, socket = pcall(require, "socket")
    if sok and type(socket.sleep) == "function" then socket.sleep(s) end
end

local downloadFile = OPDSBrowser.downloadFile
function OPDSBrowser:downloadFile(local_path, remote_url, username, password, caller_callback)
    if not is_archive(remote_url) then
        return downloadFile(self, local_path, remote_url, username, password, caller_callback)
    end
    for try = 1, IA_QUIET_TRIES do
        local code = quiet_get(local_path, remote_url, username, password)
        if code == 200 then
            if caller_callback then caller_callback(local_path) end
            return true
        end
        os.remove(local_path)
        -- Only a server error or no answer (LuaSocket's error text instead of a status) is worth
        -- another try; any other status goes to KOReader's own try.
        if type(code) == "number" and code < 500 then break end
        log("warn", "omarkable: Internet Archive download failed (", tostring(code), "), try", try, "of", IA_QUIET_TRIES + 1)
        pause(IA_PAUSE)
    end
    return downloadFile(self, local_path, remote_url, username, password, caller_callback)
end

-- 3. The download buttons ------------------------------------------------------------------------

local function bare(href)
    return type(href) == "string" and href:lower():gsub("[?#].*$", "") or ""
end
local function is_epub(a)
    return (type(a.type) == "string" and a.type:find("application/epub%+zip") ~= nil)
        or bare(a.href):sub(-5) == ".epub"
end
local function is_pdf(a)
    return (type(a.type) == "string" and a.type:find("application/pdf") ~= nil)
        or bare(a.href):sub(-4) == ".pdf" or a.href and a.href:lower():find("glob_pattern=%*%.pdf$") ~= nil
end
local function is_ia_page(a)
    return a.type == "text/html" and is_archive(a.href) and (a.href:match("^[^?#]-://[^/]+/details/") ~= nil)
end

local function arranged(acquisitions)
    local kept_list, epubs, others, has_pdf = {}, {}, {}, false
    for _, a in ipairs(acquisitions) do
        if type(a) == "table" and not is_ia_page(a) then
            if a.title == "Internet Archive" and is_archive(a.href) then
                local copy = {}
                for k, v in pairs(a) do copy[k] = v end
                copy.title = nil   -- KOReader then labels the button with the file type
                a = copy
            end
            kept_list[#kept_list + 1] = a
        elseif type(a) ~= "table" then
            kept_list[#kept_list + 1] = a
        end
    end
    for _, a in ipairs(kept_list) do
        if type(a) == "table" and is_pdf(a) then has_pdf = true end
    end
    for _, a in ipairs(kept_list) do
        if has_pdf and type(a) == "table" and is_epub(a) then epubs[#epubs + 1] = a else others[#others + 1] = a end
    end
    for _, a in ipairs(others) do epubs[#epubs + 1] = a end
    return epubs
end

local showDownloads = OPDSBrowser.showDownloads
function OPDSBrowser:showDownloads(item)
    if type(item) == "table" and type(item.acquisitions) == "table" then
        local fine, list = pcall(arranged, item.acquisitions)
        if fine then item.acquisitions = list end
    end
    return showDownloads(self, item)
end
