-- Test of omarkable's "Search all catalogs" KOReader patch with KOReader's own luajit, its real OPDS
-- browser (plugins/opds.koplugin/opdsbrowser.lua), OPDS parser, JSON, util and LuaSocket. Only the UI
-- widgets are stood in (no screen). HTTP answers come from recorded searches (fixtures/searchall:
-- Project Gutenberg, Standard Ebooks, Internet Archive, trimmed), except one catalog on a local socket
-- that accepts and never answers, which goes through the real HTTP stack and must time out.
-- Run from KOReader's folder:
--   cd <koreader> && ./luajit /path/searchall.lua PATCH_DIR FIXTURE_DIR
-- Prints one "ok"/"FAIL" line per case and "searchall: OK" at the end; exit status 1 on any FAIL.
-- SPDX-License-Identifier: MIT

local patch_dir, fixtures = arg[1], arg[2]
if not (patch_dir and fixtures) then
    io.stderr:write("usage: luajit searchall.lua PATCH_DIR FIXTURE_DIR\n")
    os.exit(2)
end
require("setupkoenv")
package.loaded["device"] = { model = "omarkable", hasEinkScreen = function() return true end }
package.path = package.path .. ";plugins/opds.koplugin/?.lua"

-- UI stand-ins: they record what KOReader would show.
local shown = {}
local function widget(name)
    local W = { name = name }
    W.__index = W
    function W:new(o)
        o = o or {}
        setmetatable(o, self)
        o.widget_name = name
        shown[#shown + 1] = o
        return o
    end
    function W:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
    return W
end
for _, m in ipairs{ "ui/widget/buttondialog", "ui/widget/checkbutton", "ui/widget/confirmbox",
        "ui/widget/infomessage", "ui/widget/multiinputdialog", "ui/widget/notification",
        "ui/widget/spinwidget", "ui/widget/textviewer" } do
    package.loaded[m] = widget(m)
end
local InputDialog = widget("ui/widget/inputdialog")
local typed = ""
function InputDialog:getInputText() return typed end
function InputDialog:onShowKeyboard() self.keyboard_shown = true end
package.loaded["ui/widget/inputdialog"] = InputDialog
package.loaded["ui/bidi"] = setmetatable({}, { __index = function() return function(s) return s end end })
package.loaded["ui/uimanager"] = {
    show = function(_, w) w.on_screen = true end,
    close = function(_, w) if type(w) == "table" then w.on_screen = false end end,
    nextTick = function(_, f) f() end, scheduleIn = function() end, forceRePaint = function() end,
    setDirty = function() end, preventStandby = function() end, allowStandby = function() end,
}
package.loaded["ui/network/manager"] = { runWhenConnected = function(_, f) f() end }
local progress, stop_at = {}, nil
package.loaded["ui/trapper"] = {
    wrap = function(_, f) return f() end,
    info = function(_, text) progress[#progress + 1] = text; return not (stop_at and #progress >= stop_at) end,
    clear = function() progress.cleared = true end,
}
package.loaded["document/documentregistry"] = { hasProvider = function(_, _, mime)
    return mime == "application/epub+zip" or mime == "application/pdf" end }
package.loaded["opdspse"] = {}
local Menu = {}
Menu.__index = Menu
function Menu:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
function Menu:new(o) o = setmetatable(o or {}, self); if o.init then o:init() end; return o end
local function number(t) for i, it in ipairs(t) do it.idx = i end end
function Menu:init() self.paths = {}; number(self.item_table) end
function Menu:switchItemTable(title, t, n)
    self.item_table = t; if title then self.title = title end; self.switched = (self.switched or 0) + 1
    self.itemnumber = n; number(t)
end
function Menu:setTitleBarLeftIcon(icon) self.left_icon = icon end
function Menu:onNextPage() end
package.loaded["ui/widget/menu"] = Menu

-- HTTP: recorded answers by address; everything else goes to the real LuaSocket stack.
local http = require("socket.http")
local real_request = http.request
local requests = {}
local recorded = {
    ["https://www.gutenberg.org/ebooks.opds/"] = "pg-root.xml",
    ["https://m.gutenberg.org/ebooks.opds/?format=opds"] = "pg-root.xml",
    ["https://www.gutenberg.org/catalog/osd-books.xml"] = 404, -- as on 2026-12-29
    ["https://www.gutenberg.org/ebooks/search.opds/?query=walden"] = "pg-walden.xml",
    ["https://standardebooks.org/feeds/opds"] = "se-root.json",
    ["https://standardebooks.org/feeds/opds/all?query=walden"] = "se-walden.json",
    ["https://archive.org/services/opds"] = "ia-root.json",
    ["https://archive.org/services/opds/catalog?query=walden&type=search"] = "ia-walden.json",
    ["https://old.example.org/opds"] = "nosearch.xml",
    ["https://www.gutenberg.org/ebooks/search.opds/?query=Athanasius%20incarnation"] = "pg-none.xml",
    ["https://ccel.org/index/format/epub"] = "../ccel-epub-list.html", -- the catalogs patch's CCEL list
}
http.request = function(reqt, body)
    if type(reqt) ~= "table" then return real_request(reqt, body) end
    requests[#requests + 1] = { url = reqt.url, user = reqt.user, password = reqt.password }
    local r = recorded[reqt.url]
    if r == nil then return real_request(reqt) end
    if type(r) == "number" then reqt.sink(nil); return 1, r, {}, "HTTP/1.1 " .. r end
    local f = assert(io.open(fixtures .. "/" .. r, "rb")); local data = f:read("*a"); f:close()
    reqt.sink(data); reqt.sink(nil)
    return 1, 200, { ["content-type"] = r:match("json$") and "application/opds+json" or "application/atom+xml" }, "HTTP/1.1 200 OK"
end

-- A catalog that accepts the connection and never answers.
local socket = require("socket")
local silent = assert(socket.bind("127.0.0.1", 0))
local _, port = silent:getsockname()
local BROKEN = "http://127.0.0.1:" .. port .. "/opds"

local fails = 0
local function check(name, cond, detail)
    if cond then print("ok   " .. name) else fails = fails + 1; print("FAIL " .. name .. (detail and ("\n     " .. tostring(detail)) or "")) end
end

-- KOReader's own plugin, then the patches in KOReader's order.
local OPDSBrowser = require("opdsbrowser")
-- (KOReader's natural order: opds-catalogs, opds-search, searchall.)
for _, p in ipairs{ "2-omarkable-opds-catalogs.lua", "2-omarkable-opds-search.lua", "2-omarkable-searchall.lua" } do
    local fine, err = pcall(dofile, patch_dir .. "/" .. p)
    check("patch loads: " .. p, fine, err)
end
local SA = OPDSBrowser._omarkable_search_all
check("the search-all patch is active", type(SA) == "table")
if type(SA) ~= "table" then print("searchall: FAIL"); os.exit(1) end
SA.timeout = 2 -- the test's per-catalog limit (15 s on the device)

local servers = {
    { title = "Project Gutenberg", url = "https://www.gutenberg.org/ebooks.opds/" },
    { title = "Broken Library", url = BROKEN },
    { title = "Standard Ebooks", url = "https://standardebooks.org/feeds/opds", username = "reader", password = "s3cret" },
    { title = "Old Library", url = "https://old.example.org/opds" },
    { title = "Internet Archive", url = "https://archive.org/services/opds" },
    { title = "Project Gutenberg - Search results", url = "https://m.gutenberg.org/ebooks.opds/?format=opds" },
}
local B = OPDSBrowser:new{ servers = servers, downloads = {}, settings = {}, _manager = { ui = {} }, title = "OPDS catalog" }
local function texts(t) local o = {} for i, it in ipairs(t) do o[i] = it.text end return o end
local function show(t) return table.concat(texts(t), " | ") end

-- The catalog list: our entry first, then KOReader's rows as they were.
check("catalog list: 'Search all catalogs' is the first row, then Downloads and the catalogs in order",
    B.item_table[1].text:find("Search all catalogs", 1, true) and B.item_table[2].text == "Downloads"
    and B.item_table[3].text == "Project Gutenberg" and B.item_table[8].text == "Project Gutenberg - Search results"
    and #B.item_table == 8, show(B.item_table))
shown = {}
B:showOPDSMenu()
local menu = shown[1]
check("catalog list menu: 'Search all catalogs' first, KOReader's own entries after it",
    menu and menu.buttons[1][1].text:find("Search all catalogs", 1, true) and menu.buttons[3][1].text == "Add catalog",
    menu and menu.buttons[1][1].text)

-- Tap the entry: KOReader's own InputDialog with its keyboard.
shown = {}
B:onMenuSelect(B.item_table[1])
local dialog = shown[1]
check("tapping it opens KOReader's InputDialog titled 'Search all catalogs', keyboard up",
    dialog and dialog.widget_name == "ui/widget/inputdialog" and dialog.title == "Search all catalogs" and dialog.keyboard_shown)
typed = "  walden "
shown, requests = {}, {}
local t0 = socket.gettime()
dialog.buttons[1][2].callback()
local took = socket.gettime() - t0
local list = B.item_table
print("     results: " .. show(list))

local function index_of(text) for i, it in ipairs(list) do if it.text == text then return i end end end
local pg = index_of("Walden - Henry David Thoreau [Project Gutenberg]")
local se = index_of("Walden - Henry David Thoreau [Standard Ebooks]")
local ia = index_of("A girl called Hank - Amelia Elizabeth Walden [Internet Archive]")
check("one list titled 'Search all: walden'", B.title == "Search all: walden" and B.paths[1] and B.paths[1].omk_search_all == list)
check("books from three catalogs, each 'Title - Author [Catalog]'", pg and se and ia, show(list))
check("grouped by catalog in the list's order (Gutenberg, Standard Ebooks, Internet Archive)", pg and se and ia and pg < se and se < ia)
check("Gutenberg's own rows that only open another search (Authors, Subjects) are left out",
    not index_of("Authors [Project Gutenberg]") and not index_of("Subjects [Project Gutenberg]"))
local n = #list
check("the end: nothing-found/same/no-search lines, then 'Broken Library: no answer' last",
    list[n].text == "Broken Library: no answer" and list[n - 1].text == "Old Library: no search"
    and list[n - 2].text == "Project Gutenberg - Search results: same search as Project Gutenberg",
    table.concat({ list[n - 2] and list[n - 2].text, list[n - 1] and list[n - 1].text, list[n].text }, " | "))
local notes_after_books, no_answer_rows, seen_note = true, 0, false
for _, it in ipairs(list) do
    if it.omk_note then seen_note = true elseif seen_note then notes_after_books = false end
    if it.text:find(": no answer", 1, true) then no_answer_rows = no_answer_rows + 1 end
end
check("every catalog line comes after all the books, one 'no answer' line only", notes_after_books and no_answer_rows == 1)
local after_broken = false
for _, r in ipairs(requests) do if r.url:find("standardebooks", 1, true) then after_broken = true end end
check("the catalog that never answers did not stop the ones after it", after_broken and se ~= nil)
check(string.format("timeout: the whole search took %.1f s with a %d s limit per catalog", took, SA.timeout),
    took < SA.timeout + 2.5 and took >= SA.timeout - 0.5)
local quiet = true
for _, w in ipairs(shown) do if w.widget_name == "ui/widget/infomessage" then quiet = false end end
check("no message box during the search (KOReader's 'Catalog not found.' never shows)", quiet)
check("progress: one message per catalog, cleared at the end",
    #progress == #servers and progress[3]:find("3 of 6: Standard Ebooks", 1, true) and progress.cleared, progress[3])
local se_auth = true
for _, r in ipairs(requests) do
    if r.url:find("standardebooks", 1, true) and r.user ~= "reader" then se_auth = false end
    if not r.url:find("standardebooks", 1, true) and r.user ~= nil then se_auth = false end
end
check("each catalog is asked with its own login only", se_auth)
check("the words go into the search address encoded and trimmed",
    (function() for _, r in ipairs(requests) do if r.url == "https://www.gutenberg.org/ebooks/search.opds/?query=walden" then return true end end end)())
check("tapping the menu button in the results opens a new search", B.left_icon == "appbar.search")

-- Tap a book: KOReader's own download choices, with that catalog's login.
local got
B.showDownloads = function(self, item) got = { item = item, title = self.root_catalog_title, user = self.root_catalog_username } end
B:onMenuSelect(list[se])
check("tapping a book opens KOReader's own download choices for it, as inside its catalog",
    got and got.item == list[se] and got.title == "Standard Ebooks" and got.user == "reader"
    and got.item.acquisitions[1] and got.item.acquisitions[1].href:find("%.epub$"))
B.showDownloads = nil

-- Tap a Gutenberg result (a book page): KOReader opens it; back gives the same results, no new search.
local opened
B.updateCatalog = function(self, u) opened = u; table.insert(self.paths, { url = u, title = self.catalog_title }); self:switchItemTable("page", {}) end
B:onMenuSelect(list[pg])
check("tapping a Gutenberg result opens its book page with Gutenberg's login",
    opened == "https://www.gutenberg.org/ebooks/26289.opds" and B.root_catalog_title == "Project Gutenberg", opened)
local before = #requests
B:onReturn()
check("back from that page: the same results, on the same row, no new request",
    B.item_table == list and #requests == before and B.itemnumber == pg and B.left_icon == "appbar.search")
B.updateCatalog = nil
B:onReturn()
check("back from the results: the catalog list with the entry first", #B.paths == 0 and B.item_table[1].omk_search_all_entry)

-- KOReader's row numbers still name the right catalog with our row at the top.
shown = {}
B:onMenuHold(B.item_table[5]) -- Standard Ebooks
local hold = shown[1]
check("holding a catalog shows KOReader's dialog for that catalog", hold and hold.title == "Standard Ebooks")
for _, row in ipairs(hold and hold.buttons or {}) do
    for _, b in ipairs(row) do if b.text == "Delete" then b.callback() end end
end
local confirm = shown[#shown]
if confirm and confirm.ok_callback then confirm.ok_callback() end
local aligned = true
for i, s in ipairs(servers) do if B.item_table[i + 2].text ~= s.title then aligned = false end end
check("Delete removes that catalog and no other; rows still match the catalogs",
    #servers == 5 and servers[3].title == "Old Library" and aligned and B.item_table[1].omk_search_all_entry, show(B.item_table))
-- What onMenuHold hands to KOReader's Edit for the row of Internet Archive (row 6): its row number
-- without our entry.
B:editCatalogFromInput({ "Archive", "https://archive.org/services/opds", "", "", false, false }, setmetatable({ idx = B.item_table[6].idx - 1 }, { __index = B.item_table[6] }))
aligned = true
for i, s in ipairs(servers) do if B.item_table[i + 2].text ~= s.title then aligned = false end end
check("Edit (KOReader's row number) changes that catalog only", servers[4].title == "Archive" and aligned and #servers == 5, show(B.item_table))
B:editCatalogFromInput({ "New", "https://new.example.org/opds", "", "", false, false })
check("Add appends a catalog below the others", servers[6].title == "New" and B.item_table[8].text == "New" and B.item_table[1].omk_search_all_entry)
local tapped
B.searchCatalog = function(_, u) tapped = u end
B.updateCatalog = function(_, u) tapped = u end
B:onMenuSelect(B.item_table[3])
check("tapping a catalog still opens that catalog", tapped == "https://www.gutenberg.org/ebooks.opds/" and B.root_catalog_title == "Project Gutenberg")

-- Project Gutenberg finding nothing answers with one row back to its start page.
B = OPDSBrowser:new{ servers = { servers[1] }, downloads = {}, settings = {}, _manager = { ui = {} } }
B:omkSearchAll("Athanasius incarnation")
check("Gutenberg's 'No records found.' row becomes 'Project Gutenberg: nothing found'",
    #B.item_table == 1 and B.item_table[1].text == "Project Gutenberg: nothing found", show(B.item_table))

-- CCEL, the catalog the catalogs patch makes from CCEL's ePub list, is searched like the others.
B = OPDSBrowser:new{ servers = { { title = "CCEL (Christian Classics Ethereal Library)", url = "https://ccel.org/index/format/epub" } },
    downloads = {}, settings = {}, _manager = { ui = {} } }
B:omkSearchAll("athanasius")
local ccel_book = B.item_table[1]
check("CCEL: its books in the list, labeled, each with its EPUB download",
    ccel_book and not ccel_book.omk_note and ccel_book.text:find("[CCEL (Christian Classics Ethereal Library)]", 1, true)
    and ccel_book.acquisitions[1] and ccel_book.acquisitions[1].href:find("%.epub$"), show(B.item_table))

-- Tap to stop: the rest is listed as not searched.
B = OPDSBrowser:new{ servers = { servers[1], servers[3] }, downloads = {}, settings = {}, _manager = { ui = {} } }
progress, stop_at = {}, 2
B:omkSearchAll("walden")
check("tap to stop: the catalogs not reached are listed as 'not searched'",
    B.item_table[#B.item_table].text == "Old Library: not searched", show(B.item_table))

silent:close()
print(fails == 0 and "searchall: OK" or ("searchall: FAIL (" .. fails .. ")"))
os.exit(fails == 0 and 0 or 1)
