-- omarkable (apps/pen): "Search all catalogs" in KOReader's OPDS catalog list. KOReader v2026.07.1
-- searches one catalog at a time; this patch adds one entry at the top of the catalog list (and in
-- the list's menu) that asks once for the words, searches every catalog in the list one after
-- another (each catalog's OpenSearch template or its {searchTerms} link, Project Gutenberg's through
-- 2-omarkable-opds-search.lua), and shows ONE list: each book as "Title - Author [Catalog]", grouped
-- by catalog in the list's order. Tapping a book opens KOReader's own download choices with that
-- catalog's login, so downloads work exactly as inside that catalog. At the end, one line per catalog
-- that gave no books: "X: nothing found", "X: same search as Y", "X: no search", "X: no answer".
-- A catalog gets 15 s for all its requests together; one that does not answer never blocks the rest.
-- No animation: one progress message (tap it to stop), then the list.
-- Installed by omarkable-pen into ~/.config/koreader/patches/ (KOReader's user patches, priority 2:
-- after the UI is up), beside 2-omarkable-opds-search.lua. It changes no upstream file.
-- SPDX-License-Identifier: MIT

local ok, OPDSBrowser = pcall(require, "opdsbrowser")
if not ok then
    -- The OPDS plugin's folder is on package.path only once its plugin is loaded.
    package.path = package.path .. ";plugins/opds.koplugin/?.lua"
    ok, OPDSBrowser = pcall(require, "opdsbrowser")
end
if not ok or type(OPDSBrowser) ~= "table" then return end
for _, name in ipairs{ "genItemTableFromRoot", "genItemTableFromCatalog", "genItemTableFromCatalog2", "parseFeed",
        "onMenuSelect", "onMenuHold", "onReturn", "showOPDSMenu", "deleteCatalog", "editCatalogFromInput" } do
    if type(OPDSBrowser[name]) ~= "function" then return end -- another KOReader: leave it as it is
end
if OPDSBrowser._omarkable_search_all then return end

local UIManager = require("ui/uimanager")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = require("ffi/util").template

local SearchAll = {
    timeout = 15,          -- seconds per catalog, all of its requests together
    max_per_catalog = 25,  -- books kept per catalog (about its first page)
    last_query = nil,
}
OPDSBrowser._omarkable_search_all = SearchAll

local TITLE = _("Search all catalogs")
local ACCEPT = OPDSBrowser.opds20_feed or "application/opds+json, application/atom+xml;profile=opds-catalog, */*"
local GUTENBERG_HOSTS = { ["www.gutenberg.org"] = true, ["gutenberg.org"] = true, ["m.gutenberg.org"] = true }

local function now() return require("socket").gettime() end

local function host_of(u)
    local h = type(u) == "string" and u:match("^[Hh][Tt][Tt][Pp][Ss]?://([^/:?#@]+)")
    return h and h:lower()
end

local function has_template(u) return type(u) == "string" and u:find("%s", 1, true) ~= nil end

-- GET u within budget seconds with KOReader's HTTP stack. Returns the body, or nil and why.
-- Never shows a message (KOReader's fetchFeed shows one for every failure).
function SearchAll.fetch(u, user, password, budget)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    budget = math.max(1, budget or SearchAll.timeout)
    local sink = {}
    socketutil:set_timeout(budget, budget)
    local fine, code = pcall(function()
        return socket.skip(1, http.request{
            url = u,
            method = "GET",
            headers = { ["Accept-Encoding"] = "identity", ["Accept"] = ACCEPT },
            sink = socketutil.table_sink and socketutil.table_sink(sink) or ltn12.sink.table(sink),
            user = user,
            password = password,
        })
    end)
    socketutil:reset_timeout()
    if not fine then return nil, tostring(code) end
    if code ~= 200 then return nil, (type(code) == "number" and "HTTP " or "") .. tostring(code) end
    local body = table.concat(sink)
    if body == "" then return nil, "empty" end
    return body
end

-- A stand-in for the browser that searches one catalog: KOReader's own feed parsing and item
-- building (so the books carry the same acquisitions as inside the catalog), quiet, within the
-- catalog's deadline, and with that catalog's login. The browser itself is not changed.
local function worker_for(browser, server, deadline)
    local w = setmetatable({
        root_catalog_title = server.title,
        root_catalog_username = server.username,
        root_catalog_password = server.password,
        root_catalog_raw_names = server.raw_names,
        sync = false,
        search_url = nil,
        facet_groups = nil,
    }, { __index = browser })
    function w:fetchFeed(item_url, headers_only)
        if headers_only then return nil end -- no HEAD request: parseFeed then reads the feed directly
        local left = deadline - now()
        if left <= 0 then return nil end
        return (SearchAll.fetch(item_url, self.root_catalog_username, self.root_catalog_password, left))
    end
    -- Other patches fetch with KOReader's LARGE timeouts (the search patch's description, the
    -- catalogs patch's CCEL list): within this catalog, those are what is left of its time.
    local function in_budget(fn, ...)
        local left = deadline - now()
        if left <= 0 then return nil end
        local socketutil = require("socketutil")
        local block, total = socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT
        socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT = math.max(1, left), math.max(1, left)
        local res = { pcall(fn, ...) }
        socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT = block, total
        if not res[1] then logger.info("omarkable: search all:", server.title, res[2]); return nil end
        return unpack(res, 2)
    end
    function w:getSearchTemplate(osd_url) return in_budget(OPDSBrowser.getSearchTemplate, self, osd_url) end
    function w:parseFeed(item_url) return in_budget(OPDSBrowser.parseFeed, self, item_url) end
    return w
end

local function items_of(w, feed, item_url)
    if feed.is_opds2 then return w:genItemTableFromCatalog2(feed, item_url) end
    return w:genItemTableFromCatalog(feed, item_url)
end

local function clean(s)
    return type(s) == "string" and (s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")) or nil
end

-- "Title - Author [Catalog]"
local function label(item, server)
    local title = clean(item.title) or clean(item.text) or _("Unknown")
    local author = clean(item.author)
    if author == _("Unknown Author") then author = nil end
    if not author and GUTENBERG_HOSTS[host_of(server.url)] then
        -- Project Gutenberg's search puts the author in the entry's content.
        local c = clean(item.content)
        -- (Its sorted lists put the download count there instead: "1344 downloads".)
        if c and #c < 120 and not c:find("[<\n]") and not c:find("^%d+ downloads?$") then author = c end
    end
    return (author and author ~= "" and (title .. " - " .. author) or title) .. " [" .. tostring(server.title) .. "]"
end

-- The search address KOReader would use for this catalog (%s for the words), or nil.
function SearchAll.template(browser, server, deadline)
    if has_template(server.url) then return server.url end -- a catalog that is itself a search
    local w = worker_for(browser, server, deadline)
    local feed = w:parseFeed(server.url)
    if not feed then return nil, "noanswer" end
    items_of(w, feed, server.url)
    if has_template(w.search_url) then return w.search_url end
    return nil, now() >= deadline and "noanswer" or "nosearch"
end

-- Searches one catalog. Returns { status = "ok" | "none" | "nosearch" | "noanswer", items, template }.
function SearchAll.searchCatalog(browser, server, query, timeout, searched)
    local deadline = now() + (timeout or SearchAll.timeout)
    local template, why = SearchAll.template(browser, server, deadline)
    if not template then return { status = why } end
    if searched and searched[template] then return { status = "same", same = searched[template], template = template } end
    local words = util.urlEncode(query)
    local search_url = template:gsub("%%s", function() return words end)
    local w = worker_for(browser, server, deadline)
    local feed = w:parseFeed(search_url)
    if not feed then return { status = "noanswer", template = template } end
    local items = {}
    local found = items_of(w, feed, search_url)
    local start = type(found.hrefs) == "table" and found.hrefs.start
    for _, item in ipairs(found) do
        local book = type(item.acquisitions) == "table" and item.acquisitions[1] ~= nil
        local page = type(item.url) == "string"
        -- Left out: a row that only opens another search (Project Gutenberg's "Authors", "Subjects")
        -- and one that leads back to the catalog's start (Project Gutenberg's "No records found.").
        if book or (page and not item.url:find("search", 1, true) and item.url ~= server.url and item.url ~= start) then
            local entry = {}
            for k, v in pairs(item) do entry[k] = v end
            entry.idx = nil
            entry.text = label(item, server)
            entry.omk_catalog = server
            items[#items + 1] = entry
            if #items >= SearchAll.max_per_catalog then break end
        end
    end
    return { status = #items > 0 and "ok" or "none", items = items, template = template }
end

local NOTES = {
    { "none", _("%1: nothing found") },
    { "same", _("%1: same search as %2") },
    { "nosearch", _("%1: no search") },
    { "stopped", _("%1: not searched") },
    { "noanswer", _("%1: no answer") },
}

-- One list: the books grouped by catalog, then one line per catalog that gave none.
function SearchAll.itemTable(results)
    local t = {}
    for _, r in ipairs(results) do
        if r.status == "ok" then
            for _, item in ipairs(r.items) do t[#t + 1] = item end
        end
    end
    for _, note in ipairs(NOTES) do
        for _, r in ipairs(results) do
            if r.status == note[1] then
                t[#t + 1] = { text = T(note[2], tostring(r.server.title), tostring(r.same)), omk_note = true }
            end
        end
    end
    return t
end

-- Searches every catalog of the list, one after another, with a progress message.
function OPDSBrowser:omkSearchAll(query)
    local Trapper = require("ui/trapper")
    local servers = self.servers or {}
    local results, searched, stopped = {}, {}, false
    for i, server in ipairs(servers) do
        if not stopped and not Trapper:info(T(_("Searching all catalogs for \u{201C}%1\u{201D}\n\n%2 of %3: %4\n\nTap to stop."),
                query, i, #servers, tostring(server.title))) then
            stopped = true
        end
        local r
        if stopped then
            r = { status = "stopped" }
        else
            local fine, res = pcall(SearchAll.searchCatalog, self, server, query, SearchAll.timeout, searched)
            if not fine then logger.warn("omarkable: search all:", server.title, res) end
            r = fine and type(res) == "table" and res or { status = "noanswer" }
            if r.template and not searched[r.template] then searched[r.template] = server.title end
        end
        r.server = server
        results[i] = r
    end
    Trapper:clear()
    self:omkShowSearchAll(query, SearchAll.itemTable(results))
end

function OPDSBrowser:omkShowSearchAll(query, item_table)
    local title = T(_("Search all: %1"), query)
    local top = self.paths[#self.paths]
    if top and top.omk_search_all then table.remove(self.paths) end -- a new search from the results
    table.insert(self.paths, { title = title, omk_search_all = item_table }) -- no url: never fetched
    self.catalog_title = title
    self.search_url = nil
    self.facet_groups = nil
    self:switchItemTable(title, item_table)
    self:omkSearchAllButton()
end

function OPDSBrowser:omkSearchAllButton()
    self:setTitleBarLeftIcon("appbar.search")
    self.onLeftButtonTap = function() self:omkSearchAllDialog() end
end

-- One query box: KOReader's own InputDialog, so its keyboard works as for every other search.
function OPDSBrowser:omkSearchAllDialog()
    local InputDialog = require("ui/widget/inputdialog")
    local NetworkMgr = require("ui/network/manager")
    local Trapper = require("ui/trapper")
    local dialog
    dialog = InputDialog:new{
        title = TITLE,
        input = SearchAll.last_query,
        input_hint = _("Alexandre Dumas"),
        description = T(_("Searches the %1 catalogs of this list, one after another."), #(self.servers or {})),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function() UIManager:close(dialog) end,
                },
                {
                    text = _("Search"),
                    is_enter_default = true,
                    callback = function()
                        local query = clean(dialog:getInputText())
                        if not query or query == "" then return end
                        UIManager:close(dialog)
                        SearchAll.last_query = query
                        NetworkMgr:runWhenConnected(function()
                            Trapper:wrap(function() self:omkSearchAll(query) end)
                        end)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- The entry at the top of the catalog list. KOReader's root list code counts rows from "Downloads"
-- at row 1 (catalog n at row n + 1), so every call that uses a row number gets it without our row.
local function has_entry(self)
    local first = type(self.item_table) == "table" and self.item_table[1]
    return type(self.paths) == "table" and #self.paths == 0 and type(first) == "table" and first.omk_search_all_entry == true
end

local function shifted(item)
    return setmetatable({ idx = item.idx - 1 }, { __index = item })
end

local genRoot = OPDSBrowser.genItemTableFromRoot
function OPDSBrowser:genItemTableFromRoot()
    local item_table = genRoot(self)
    table.insert(item_table, 1, { text = "\u{f002} " .. TITLE, omk_search_all_entry = true })
    return item_table
end

local onMenuSelect = OPDSBrowser.onMenuSelect
function OPDSBrowser:onMenuSelect(item)
    if type(item) ~= "table" then return onMenuSelect(self, item) end
    if item.omk_search_all_entry then
        self:omkSearchAllDialog()
        return true
    end
    if item.omk_note then return true end
    if item.omk_catalog then
        local server = item.omk_catalog
        self.root_catalog_title = server.title
        self.root_catalog_username = server.username
        self.root_catalog_password = server.password
        self.root_catalog_raw_names = server.raw_names
        local top = self.paths[#self.paths]
        if top and top.omk_search_all then top.omk_selected = item.idx end
        if item.acquisitions and item.acquisitions[1] then
            return onMenuSelect(self, item) -- KOReader's own download choices
        end
        -- A result that is a catalog page (Project Gutenberg's book pages): open it as KOReader does.
        self.catalog_title = clean(item.title) or item.text
        require("ui/network/manager"):runWhenConnected(function() self:updateCatalog(item.url) end)
        return true
    end
    if has_entry(self) and type(item.idx) == "number" then return onMenuSelect(self, shifted(item)) end
    return onMenuSelect(self, item)
end

local onMenuHold = OPDSBrowser.onMenuHold
function OPDSBrowser:onMenuHold(item)
    if type(item) == "table" and (item.omk_search_all_entry or item.omk_note or item.omk_catalog) then return true end
    if type(item) == "table" and has_entry(self) and type(item.idx) == "number" then
        return onMenuHold(self, shifted(item))
    end
    return onMenuHold(self, item)
end

-- deleteCatalog and editCatalogFromInput change self.item_table by row number: run them on the
-- list without our row, then put it back (both refreshes land in the same screen update).
local function without_entry(fn, refresh)
    return function(self, ...)
        local entry = has_entry(self) and table.remove(self.item_table, 1)
        local res = { pcall(fn, self, ...) }
        if entry then
            table.insert(self.item_table, 1, entry)
            local itemnumber = refresh(self, ...)
            if itemnumber then self:switchItemTable(nil, self.item_table, itemnumber) end
        end
        if not res[1] then error(res[2], 0) end
        return unpack(res, 2)
    end
end
OPDSBrowser.deleteCatalog = without_entry(OPDSBrowser.deleteCatalog, function() return -1 end)
OPDSBrowser.editCatalogFromInput = without_entry(OPDSBrowser.editCatalogFromInput, function(self, _fields, item, no_refresh)
    if no_refresh then return nil end
    return item and -1 or #self.item_table -- a new catalog: the page of the last row, where it was added
end)

local onReturn = OPDSBrowser.onReturn
function OPDSBrowser:onReturn()
    local n = #self.paths
    local top = self.paths[n]
    if top and top.omk_search_all then -- leaving the results: back to the catalog list
        self:init()
        return true
    end
    local below = self.paths[n - 1]
    if below and below.omk_search_all then -- back from a result's page: the same results, no new search
        table.remove(self.paths)
        self.catalog_title = below.title
        self.search_url = nil
        self.facet_groups = nil
        self:switchItemTable(below.title, below.omk_search_all, below.omk_selected or -1)
        self:omkSearchAllButton()
        return true
    end
    return onReturn(self)
end

-- The catalog list's menu (top left) gets the same entry first.
local showOPDSMenu = OPDSBrowser.showOPDSMenu
function OPDSBrowser:showOPDSMenu()
    local ButtonDialog = require("ui/widget/buttondialog")
    local own_new = rawget(ButtonDialog, "new")
    local base_new = ButtonDialog.new
    local browser, dialog = self, nil
    ButtonDialog.new = function(cls, o)
        ButtonDialog.new = own_new
        if type(o) == "table" and type(o.buttons) == "table" then
            table.insert(o.buttons, 1, { {
                text = "\u{f002} " .. TITLE,
                align = "left",
                callback = function()
                    if dialog then UIManager:close(dialog) end
                    browser:omkSearchAllDialog()
                end,
            } })
            table.insert(o.buttons, 2, {})
        end
        dialog = base_new(cls, o)
        return dialog
    end
    local fine, err = pcall(showOPDSMenu, self)
    ButtonDialog.new = own_new
    if not fine then error(err, 0) end
end
