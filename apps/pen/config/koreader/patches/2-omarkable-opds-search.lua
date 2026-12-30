-- omarkable (apps/pen): search in KOReader's OPDS catalogs when a catalog's search description is
-- gone. A catalog announces its search with an OpenSearch description link; KOReader v2026.07.1
-- fetches it with the request it uses for catalogs, so a missing description shows "Catalog not
-- found." each time the catalog opens and leaves a Search entry that only reloads the catalog.
-- Project Gutenberg's feeds still link https://www.gutenberg.org/catalog/osd-books.xml, which
-- answers 404 (checked 2026-12-29), so opening Project Gutenberg said "Catalog not found." and its
-- search found nothing. This patch:
--   1. reads the description quietly (no message when it is missing);
--   2. when it cannot be read, uses the search address a known catalog documents (Project
--      Gutenberg: /ebooks/search.opds/?query=...), so the description coming back wins again;
--   3. drops a Search entry that has no place for the words (it only reloaded the catalog), and
--      uses the catalog's own search template link instead when it has one (what KOReader does
--      since its #16133).
-- Installed by omarkable-pen into ~/.config/koreader/patches/ (KOReader's user patches, priority 2:
-- after the UI is up), beside 2-omarkable-standardebooks.lua.
-- SPDX-License-Identifier: MIT

local ok, OPDSBrowser = pcall(require, "opdsbrowser")
if not ok then
    -- The OPDS plugin's folder is on package.path only once its plugin is loaded.
    package.path = package.path .. ";plugins/opds.koplugin/?.lua"
    ok, OPDSBrowser = pcall(require, "opdsbrowser")
end
if not ok or type(OPDSBrowser) ~= "table" or type(OPDSBrowser.getSearchTemplate) ~= "function" then return end
if OPDSBrowser._omarkable_opds_search then return end
OPDSBrowser._omarkable_opds_search = true

local ATOM = "application/atom%+xml"
local GUTENBERG = "https://www.gutenberg.org/ebooks/search.opds/?query=%s"
-- Search addresses of catalogs whose description cannot be read, by host.
local KNOWN = {
    ["www.gutenberg.org"] = GUTENBERG,
    ["gutenberg.org"] = GUTENBERG,
    ["m.gutenberg.org"] = GUTENBERG,
}

local function log(level, ...)
    local logok, logger = pcall(require, "logger")
    if logok then logger[level](...) end
end

local function host_of(u)
    local h = type(u) == "string" and u:match("^[Hh][Tt][Tt][Pp][Ss]?://([^/:?#@]+)")
    return h and h:lower()
end

-- The description's Atom search template with %s for the words, or nil; never shows a message.
local function described(self, osd_url)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local body = {}
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT or 10, socketutil.LARGE_TOTAL_TIMEOUT or 30)
    local code = socket.skip(1, http.request{
        url = osd_url,
        headers = { ["Accept-Encoding"] = "identity" },
        sink = ltn12.sink.table(body),
        user = self.root_catalog_username,
        password = self.root_catalog_password,
    })
    socketutil:reset_timeout()
    if code ~= 200 then return nil, "HTTP " .. tostring(code) end
    local xml = table.concat(body)
    if xml:sub(1, 1) ~= "<" then return nil, "not XML" end
    local parsed = require("opdsparser"):parse(xml)
    local desc = type(parsed) == "table" and parsed.OpenSearchDescription
    local urls = type(desc) == "table" and desc.Url
    if type(urls) ~= "table" then return nil, "no Url" end
    if urls.template then urls = { urls } end
    for _, c in ipairs(urls) do
        if type(c) == "table" and type(c.type) == "string" and type(c.template) == "string"
                and c.type:find(self.search_template_type or ATOM) then
            return (c.template:gsub("{searchTerms}", "%%s"))
        end
    end
    return nil, "no Atom template"
end

function OPDSBrowser:getSearchTemplate(osd_url)
    local fine, template, why = pcall(described, self, osd_url)
    if fine and template then return template end
    local known = KNOWN[host_of(osd_url)]
    log("info", "omarkable: OPDS search description not read:", osd_url, fine and why or template,
        known and "using the known search address" or "no search")
    return known
end

local generate = OPDSBrowser.genItemTableFromCatalog
if type(generate) == "function" then
    function OPDSBrowser:genItemTableFromCatalog(catalog, item_url)
        local item_table = generate(self, catalog, item_url)
        if type(self.search_url) == "string" and not self.search_url:find("%s", 1, true) then
            -- No template: KOReader made the catalog's own address the search address.
            self.search_url = nil
            local feed = type(catalog) == "table" and (catalog.feed or catalog)
            local links = type(feed) == "table" and type(feed.link) == "table" and feed.link or {}
            for _, link in ipairs(links) do
                if type(link) == "table" and type(link.type) == "string" and type(link.rel) == "string"
                        and type(link.href) == "string" and link.type:find(self.search_template_type or ATOM)
                        and link.rel:find("search") and link.href:find("{searchTerms}", 1, true) then
                    self.search_url = require("socket.url").absolute(item_url, (link.href:gsub("{searchTerms}", "%%s")))
                    break
                end
            end
        end
        return item_table
    end
end
