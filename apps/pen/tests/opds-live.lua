-- Live check of KOReader's OPDS catalogs with KOReader's own HTTP stack (LuaSocket, LuaSec and its
-- CA bundle), its OPDS parser and omarkable's search patch, without its UI. Run on the device from
-- KOReader's folder, as the session user:
--   cd /usr/local/lib/omarkable/koreader/lib/koreader &&
--     ./luajit /path/opds-live.lua OPDS_LUA SEARCH_PATCH [QUERY] [CATALOG_TITLE]
-- OPDS_LUA is a settings/opds.lua (read only, never written); for every catalog in it this prints the
-- HTTP status, the feed kind and its entry count, and the search address KOReader will use; with a
-- QUERY it searches each catalog (or only CATALOG_TITLE) and prints the first results with their
-- download types. Exit status 1 when a catalog does not open. Network only; nothing is saved.
-- SPDX-License-Identifier: MIT

local opds_lua, patch_file, query, only = arg[1], arg[2], arg[3], arg[4]
if not (opds_lua and patch_file) then
    io.stderr:write("usage: luajit opds-live.lua OPDS_LUA SEARCH_PATCH [QUERY] [CATALOG_TITLE]\n")
    os.exit(2)
end
require("setupkoenv")
-- socketutil reads the device model for its user agent; the device itself is not started here.
package.loaded["device"] = { model = "omarkable" }
package.path = package.path .. ";plugins/opds.koplugin/?.lua"
local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local url = require("socket.url")
local OPDSParser = require("opdsparser")
local JSON = require("json")

local ACCEPT = "application/opds+json, application/atom+xml;profile=opds-catalog, */*" -- opdsbrowser.lua
local function fetch(u, user, password)
    local sink = {}
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    local code, headers, status = socket.skip(1, http.request{
        url = u, method = "GET",
        headers = { ["Accept-Encoding"] = "identity", ["Accept"] = ACCEPT },
        sink = ltn12.sink.table(sink), user = user, password = password,
    })
    socketutil:reset_timeout()
    return code, table.concat(sink), headers, status
end
local function parse(body)
    local c = body:sub(1, 1)
    if c == "<" then return OPDSParser:parse(body), "atom" end
    if c == "{" then
        local ok, t = pcall(JSON.decode, body)
        if ok then return t, "opds2" end
    end
    return nil, "not a feed"
end

-- A stand-in OPDSBrowser holding only what the patch and the search logic use.
local Browser = {
    search_type = "application/opensearchdescription%+xml",
    search_template_type = "application/atom%+xml",
    getSearchTemplate = function() return nil end,
    genItemTableFromCatalog = function(self, catalog, item_url) return {} end,
}
package.loaded["opdsbrowser"] = Browser
dofile(patch_file)

-- The search address KOReader v2026.07.1 derives (opdsbrowser.lua genItemTableFromCatalog[2]).
local function search_url(feed, kind, item_url)
    if kind == "opds2" then
        for _, link in ipairs(feed.links or {}) do
            local rel = type(link.rel) == "table" and link.rel[1] or link.rel
            if rel == "search" and link.href then
                if link.href:gsub("{.*}", ""):find("query") then
                    return url.absolute(item_url, (link.href:gsub("{.*}", "%%s")))
                end
                return url.absolute(item_url, (link.href:gsub("{.*}", "%?query=%%s")))
            end
        end
        return nil
    end
    local f = feed.feed or feed
    Browser.search_url = nil
    for _, link in ipairs(f.link or {}) do
        if link.type and link.href and link.type:find(Browser.search_type) then
            -- KOReader's build_href(nil) gives the catalog's own address; the patch then drops it.
            local template = Browser:getSearchTemplate(url.absolute(item_url, link.href))
            Browser.search_url = template and url.absolute(item_url, template) or item_url
            break
        end
    end
    if not Browser.search_url then
        for _, link in ipairs(f.link or {}) do
            if link.type and link.href and link.rel and link.type:find(Browser.search_template_type) and link.rel:find("search") then
                Browser.search_url = url.absolute(item_url, (link.href:gsub("{searchTerms}", "%%s")))
            end
        end
    end
    Browser:genItemTableFromCatalog(feed, item_url)
    return Browser.search_url
end

local function entries(feed, kind)
    local out = {}
    if kind == "opds2" then
        local pubs = {}
        for _, p in ipairs(feed.publications or {}) do pubs[#pubs + 1] = p end
        for _, g in ipairs(feed.groups or {}) do for _, p in ipairs(g.publications or {}) do pubs[#pubs + 1] = p end end
        for _, n in ipairs(feed.navigation or {}) do out[#out + 1] = { title = n.title, kind = "nav" } end
        for _, p in ipairs(pubs) do
            local types = {}
            for _, l in ipairs(p.links or {}) do
                local rel = type(l.rel) == "table" and l.rel[1] or l.rel or ""
                if rel:find("acquisition") then types[#types + 1] = tostring(l.type) .. (l.href and l.href ~= "" and "" or "(no link)") end
            end
            out[#out + 1] = { title = p.metadata and p.metadata.title, kind = table.concat(types, ",") }
        end
        return out
    end
    local f = feed.feed or feed
    for _, e in ipairs(f.entry or {}) do
        local types = {}
        for _, l in ipairs(e.link or {}) do
            if l.rel and l.rel:find("acquisition") then types[#types + 1] = tostring(l.type) end
        end
        local title = e.title
        if type(title) == "table" then
            local parts = {}
            for _, v in pairs(title) do if type(v) == "string" then parts[#parts + 1] = v end end
            title = table.concat(parts, " ")
        end
        out[#out + 1] = { title = tostring(title), kind = #types > 0 and table.concat(types, ",") or "nav", href = e.link and e.link[1] and e.link[1].href }
    end
    return out
end

local t = dofile(opds_lua)
local bad = 0
for _, s in ipairs(t.servers or {}) do
    if not only or s.title == only then
        local code, body, _, status = fetch(s.url, s.username, s.password)
        local feed, kind = nil, "-"
        if code == 200 then feed, kind = parse(body) end
        local list = feed and entries(feed, kind) or {}
        local su = feed and search_url(feed, kind, s.url)
        local okc = code == 200 and feed ~= nil and #list > 0
        if not okc then bad = bad + 1 end
        print(string.format("%s %s | %s | HTTP %s | %s, %d entries | search: %s", okc and "OPEN" or "FAIL",
            s.title, s.url, tostring(code), kind, #list, tostring(su)))
        if not okc and code ~= 200 then print("     " .. tostring(status)) end
        if query and su and okc then
            local q = su:gsub("%%s", function() return (query:gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end)) end)
            local qc, qb = fetch(q, s.username, s.password)
            local qf, qk = nil, "-"
            if qc == 200 then qf, qk = parse(qb) end
            local res = qf and entries(qf, qk) or {}
            print(string.format("     search %q: HTTP %s, %d results (%s)", query, tostring(qc), #res, q))
            for i = 1, math.min(#res, 12) do
                print(string.format("       %2d. %s [%s]%s", i, tostring(res[i].title), res[i].kind, res[i].href and (" " .. res[i].href) or ""))
            end
        end
    end
end
os.exit(bad == 0 and 0 or 1)
