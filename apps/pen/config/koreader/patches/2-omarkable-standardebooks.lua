-- omarkable (apps/pen): downloads from Standard Ebooks in KOReader's OPDS catalog.
-- Standard Ebooks answers a download link with a thank-you page unless the reader is a Patrons
-- Circle member (the catalog's username); the page's meta refresh carries the real link with a
-- short-lived download token. KOReader would save that page as the book, so this patch fetches the
-- page first and hands KOReader the token link, as a browser does (apps/pen/books.sh does the same
-- for the starter library). Other catalogs, and Standard Ebooks with a username, are untouched; when
-- the page has no token link, KOReader gets the original link.
-- Whatever KOReader then saves is checked before it counts as the book: a file that is not a ZIP
-- (the thank-you page, because the request above failed or the page changed) is read for its token
-- link and downloaded once more from there; a page again is deleted with a message, so a web page
-- never stays in the library as an EPUB and KOReader never offers to open one.
-- Installed by omarkable-pen into ~/.config/koreader/patches/ (KOReader's user patches, priority 2:
-- after the UI is up).
-- SPDX-License-Identifier: MIT

local ok, OPDSBrowser = pcall(require, "opdsbrowser")
if not ok then
    -- The OPDS plugin's folder is on package.path only once its plugin is loaded.
    package.path = package.path .. ";plugins/opds.koplugin/?.lua"
    ok, OPDSBrowser = pcall(require, "opdsbrowser")
end
if not ok or type(OPDSBrowser) ~= "table" or type(OPDSBrowser.downloadFile) ~= "function" then return end
if OPDSBrowser._omarkable_standardebooks then return end
OPDSBrowser._omarkable_standardebooks = true

local SE_DOWNLOAD = "^https://standardebooks%.org/ebooks/[^?#]+/downloads/[^/?#]+$"

local function log(level, ...)
    local logok, logger = pcall(require, "logger")
    if logok then logger[level](...) end
end

-- The token link in a thank-you page, or nil.
local function link_in(page)
    if type(page) ~= "string" or page:sub(1, 2) == "PK" then return nil end
    local link = page:match('http%-equiv="refresh"%s+content="%d+;%s*url=([^"]+)"')
    if not link then return nil end
    link = link:gsub("&amp;", "&")
    if link:sub(1, 1) == "/" then link = "https://standardebooks.org" .. link end
    if not link:match("^https://standardebooks%.org/ebooks/[^?#]+%?download%-token=") then return nil end
    return link
end

local function token_link(remote_url)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local body = {}
    socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT or 10, socketutil.LARGE_TOTAL_TIMEOUT or 30)
    local code = socket.skip(1, http.request{
        url = remote_url,
        headers = { ["Accept-Encoding"] = "identity" },
        sink = ltn12.sink.table(body),
    })
    socketutil:reset_timeout()
    if code ~= 200 then return nil, "HTTP " .. tostring(code) end
    return link_in(table.concat(body))
end

local function is_zip(path)
    local f = io.open(path, "rb")
    if not f then return false end
    local head = f:read(2)
    f:close()
    return head == "PK"
end

local function tell(text)
    local uiok, UIManager = pcall(require, "ui/uimanager")
    local msgok, InfoMessage = pcall(require, "ui/widget/infomessage")
    if uiok and msgok then UIManager:show(InfoMessage:new{ text = text }) end
end

local downloadFile = OPDSBrowser.downloadFile
function OPDSBrowser:downloadFile(local_path, remote_url, username, password, caller_callback)
    if type(remote_url) ~= "string" or not remote_url:match(SE_DOWNLOAD) or (username ~= nil and username ~= "") then
        return downloadFile(self, local_path, remote_url, username, password, caller_callback)
    end
    local fine, link, why = pcall(token_link, remote_url)
    local followed = fine and link ~= nil
    if followed then
        log("info", "omarkable: Standard Ebooks: downloading through the token link")
        remote_url = link
    else
        log("warn", "omarkable: Standard Ebooks: no token link before the download:", fine and why or link)
    end
    local saved = false
    local function check(path)   -- KOReader calls it after every 200
        if is_zip(path) then
            saved = true
            if caller_callback then return caller_callback(path) end
            return
        end
        local f = io.open(path, "rb")
        local page = f and f:read("*a")
        if f then f:close() end
        os.remove(path)
        local next_link = not followed and link_in(page)
        if next_link then
            followed = true
            log("info", "omarkable: Standard Ebooks: KOReader got the thank-you page, following its token link")
            downloadFile(self, path, next_link, username, password, check)
            return
        end
        log("warn", "omarkable: Standard Ebooks sent a web page instead of the book; deleted", path)
        tell("Standard Ebooks sent a web page instead of the book, so nothing was saved. Please try again in a minute.")
    end
    local ok = downloadFile(self, local_path, remote_url, username, password, check)
    return ok and saved
end
