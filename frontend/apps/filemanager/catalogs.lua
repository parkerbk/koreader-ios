--[[--
OPDS catalogs as shelves in the native library (platform/ios/CatalogViews.swift).

The OPDS plugin does the work: this has its browser read and parse feeds without
its widget, and shares its list of catalogs, so a catalog added in one shows up in
the other. A calibre library is one of these too, through calibre's Content server.

What takes a server runs as a "subprocess", which on iOS is a coroutine that
pauses while iOS does the request (device/sdl/iossubprocess.lua). So it can write
to the same variables as the rest.
--]]

local DocumentRegistry = require("document/documentregistry")
local NativeScreen = require("ui/widget/nativescreen")
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local isOwn = require("apps/filemanager/catalogorigin")
local json = require("json")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local ltn12 = require("ltn12")
local util = require("util")
local _ = require("gettext")
local T = ffiUtil.template

ffi.cdef[[void ko_ios_catalogs_update(const char *json);]]

local MAX_SUMMARY = 4000
-- Its feeds point to a description of its search that's gone.
local GUTENBERG_SEARCH = "https://www.gutenberg.org/ebooks/search.opds/?query=%s"

local Catalogs = {
    browsers = {}, -- catalog's address -> the plugin's browser, with its cookies and login
    items = {}, -- number -> { browser, item, links }, what a book in a list was
    downloads = {}, -- number of an item -> "busy", or the file
}

local function clean(value)
    if type(value) ~= "string" or value == "" then return end
    return util.fixUtf8(value, "�")
end

local function send(values)
    ffi.C.ko_ios_catalogs_update(json.encode(values))
end

--- The OPDS plugin, if it's enabled.
function Catalogs:getPlugin()
    local ui = require("apps/filemanager/filemanager").instance
    local plugin = ui and ui.opds
    if plugin then plugin:loadSettings() end
    return plugin
end

function Catalogs:saveServers(plugin)
    plugin.updated = true
    plugin:onFlushSettings()
    self:sendServers()
end

function Catalogs:sendServers()
    local plugin = self:getPlugin()
    local servers = {}
    for i, server in ipairs(plugin and plugin.servers or {}) do
        if clean(server.url) then
            table.insert(servers, {
                id = i,
                title = clean(server.title) or clean(server.url),
                url = clean(server.url),
                username = clean(server.username),
                has_password = server.password and server.password ~= "" or nil,
                login = self:getLogin(server),
            })
        end
    end
    send{ enabled = plugin ~= nil, servers = #servers > 0 and servers or nil }
end

--- The plugin's browser for a catalog, without a widget.
function Catalogs:getBrowser(server)
    local browser = self.browsers[server.url]
    if not browser then
        local OPDSBrowser = require("opdsbrowser")
        browser = setmetatable({}, { __index = OPDSBrowser })
        -- Reading a feed may take others, such as the one that says how to search.
        -- Only the first has to be there.
        browser.parseFeed = function(this, url)
            local feed = OPDSBrowser.parseFeed(this, url)
            this.has_feed = this.has_feed or feed ~= nil
            return feed
        end
        browser.showFetchError = function(this, text)
            if not this.has_feed then this.failure = this.failure or text end
        end
        -- Shared by all lists of the catalog, each of which has a browser over this one.
        -- Everything the catalog asks for goes through here. Its login is for its own
        -- server, wherever the links in its feeds lead.
        local client = browser:getHttpClient()
        browser.http_client = {
            request = function(_, request)
                if not isOwn(request.url, server.url) then
                    request.username, request.password = nil, nil
                end
                return client:request(request)
            end,
        }
        browser:getCatalogCache()
        self.browsers[server.url] = browser
    end
    browser.root_catalog_username = server.username
    browser.root_catalog_password = server.password
    browser.root_catalog_raw_names = server.raw_names
    return browser
end

--- Runs `fn` where it may wait for a server. `failed` gets what went wrong.
local function run(fn, failed)
    local ok = ffiUtil.runInSubProcess(function()
        local done, err = xpcall(fn, debug.traceback)
        if not done then
            logger.warn("catalogs:", err)
            failed(_("Something went wrong with this catalog."))
        end
    end)
    if not ok then failed(_("This can't be done right now.")) end
end

--- The files a book comes in that KOReader opens, EPUB first.
local function getLinks(browser, item)
    local links, seen = {}, {}
    for _, link in ipairs(item.acquisitions or {}) do
        -- No loans, nor comics that are streamed by the page.
        local filetype = link.href and not link.count and link.type ~= "borrow" and browser.getFiletype(link)
        if filetype and not seen[link.href] then
            seen[link.href] = true
            table.insert(links, { href = link.href, filetype = filetype:lower(), title = clean(link.title), size = tonumber(link.size) })
        end
    end
    local order = {}
    for i, link in ipairs(links) do order[link] = (link.filetype == "epub" and 0 or 1000) + i end
    table.sort(links, function(a, b) return order[a] < order[b] end)
    return links
end

function Catalogs:describe(browser, item)
    local links = getLinks(browser, item)
    local is_book = links[1] or item.thumbnail or item.image or #(item.acquisitions or {}) > 0
    if not is_book and not item.url then return end
    local id = #self.items + 1
    self.items[id] = { browser = browser, item = item, links = links }
    local formats = {}
    for i, link in ipairs(links) do
        local count = 0
        for _, other in ipairs(links) do if other.filetype == link.filetype then count = count + 1 end end
        -- Several EPUBs, say: only their titles tell them apart.
        formats[i] = { id = i, name = link.filetype:upper(), note = count > 1 and link.title or nil, size = link.size }
    end
    local summary = clean(item.content)
    summary = summary and util.trim(util.htmlToPlainTextIfHtml(summary)
        :gsub("\r", ""):gsub("\194\160", " "):gsub("[ \t]*\n[ \t]*", "\n"):gsub("\n\n\n+", "\n\n"))
    if summary and #summary > MAX_SUMMARY then
        summary = util.fixUtf8(summary:sub(1, MAX_SUMMARY), "") .. "…"
    end
    local author = item.author ~= _("Unknown Author") and clean(item.author) or nil
    return {
        id = id,
        title = clean(item.title) or clean(item.text) or _("Unknown"),
        author = author,
        summary = summary ~= "" and summary or nil,
        image = clean(item.image) or clean(item.thumbnail),
        thumbnail = clean(item.thumbnail) or clean(item.image),
        url = not links[1] and clean(item.url) or nil,
        formats = formats[1] and formats or nil,
    }
end

local events = {}

--- Reads one page of a catalog. `key` names the list it's for.
function events:fetch(values)
    local plugin = self:getPlugin()
    local server = plugin and plugin.servers[values.server]
    local function fail(text) send{ page = { key = values.key, error = text } } end
    if not server then return fail(_("This catalog isn't there anymore.")) end
    local url = values.url
    if values.search then
        local query = util.urlEncode(values.search)
        url = url:gsub("%%s", function() return query end)
    elseif url:find("%s", 1, true) then
        -- A catalog that's nothing but a search.
        return send{ page = { key = values.key, search = url } }
    end
    local browser = setmetatable({}, { __index = self:getBrowser(server) })
    run(function()
        local list = browser:genItemTableFromURL(url)
        if browser.failure then return fail(browser.failure) end
        local entries = {}
        for _, item in ipairs(list) do
            local entry = self:describe(browser, item)
            if entry then table.insert(entries, entry) end
        end
        send{ page = {
            key = values.key,
            entries = entries[1] and entries or nil,
            next = list.hrefs and list.hrefs.next ~= url and list.hrefs.next or nil,
            search = clean(browser.search_url) or clean(browser.alt_search_url)
                or url:match("^https?://[%w.]*gutenberg%.org/") and GUTENBERG_SEARCH or nil,
        } }
    end, fail)
end

--- A name for the book's file that's free in the library.
local function getPath(browser, item, link, folder)
    local name
    if browser.root_catalog_raw_names then
        name = browser:getServerFileName(link.href, link.filetype)
    else
        local author = item.author ~= _("Unknown Author") and clean(item.author) or nil
        name = (author and author .. " - " or "") .. (clean(item.title) or _("Unknown")) .. "." .. link.filetype
    end
    name = util.replaceAllInvalidChars(util.getSafeFilename(name, folder, 120)):gsub("^%.+", "")
    -- Whatever the server calls it, it has to be a book.
    if (util.getFileNameSuffix(name) or ""):lower() ~= link.filetype then name = name .. "." .. link.filetype end
    local stem, number = name:sub(1, -#link.filetype - 2), 2
    while lfs.attributes(folder .. "/" .. name) do
        name = string.format("%s %d.%s", stem, number, link.filetype)
        number = number + 1
    end
    return folder .. "/" .. name
end

--- Downloads a book to the library.
function events:download(values)
    local id = values.id
    local entry = self.items[id]
    local link = entry and entry.links[values.format]
    if not link or self.downloads[id] == "busy" then return end
    local function finish(path, text)
        self.downloads[id] = path
        send{ download = { id = id, path = path, error = text } }
        if path and self.on_download then self.on_download(path) end
    end
    local folder = self.getBooksDir()
    if not DocumentRegistry:hasProvider("book." .. link.filetype) then return finish(nil, _("KOReader can't read this kind of file.")) end
    self.downloads[id] = "busy"
    local part
    local function fail(text)
        if part then os.remove(part) end
        finish(nil, text)
    end
    run(function()
        local socketutil = require("socketutil")
        local browser = entry.browser
        util.makePath(folder)
        local path = getPath(browser, entry.item, link, folder)
        part = path .. ".part"
        local file, err = io.open(part, "wb")
        if not file then return fail(err) end
        local block_timeout, total_timeout = socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
        local code, _headers, status = browser:getHttpClient():request{
            url = link.href,
            headers = { ["Accept-Encoding"] = "identity" },
            sink = ltn12.sink.file(file),
            username = browser.root_catalog_username,
            password = browser.root_catalog_password,
        }
        socketutil:reset_timeout()
        if code ~= 200 then
            pcall(file.close, file) -- the sink closes it only at the end of a body
            return fail(socketutil.describe_error(code, block_timeout, total_timeout)
                or T(_("The server answered: %1"), tostring(status or code)))
        end
        if (lfs.attributes(part, "size") or 0) == 0 then return fail(_("The file was empty.")) end
        os.rename(part, path)
        finish(path)
    end, fail)
end

--- Adds a catalog, or changes one.
function events:save(values)
    local plugin = self:getPlugin()
    if not plugin then return end
    local url = util.trim(values.url or "")
    if url == "" then return end
    if not url:match("^%a+://") then url = "http://" .. url end
    local old = values.id and plugin.servers[values.id]
    local server = {}
    for key, value in pairs(old or {}) do server[key] = value end
    server.title = values.title ~= "" and values.title or url:match("^%a+://([^/:]+)") or url
    server.username = values.username ~= "" and values.username or nil
    -- The form doesn't get to see the password: nil means it's the same.
    if values.password then server.password = values.password ~= "" and values.password or nil end
    -- To another server only with a password given for it.
    if old and old.url ~= url then
        server.last_download = nil
        if not values.password then server.password = nil end
    end
    server.url = url
    if old then self.browsers[old.url] = nil end
    self.browsers[url] = nil
    plugin.servers[old and values.id or #plugin.servers + 1] = server
    self:saveServers(plugin)
end

function events:delete(values)
    local plugin = self:getPlugin()
    local server = plugin and plugin.servers[values.id]
    if not server or server.url ~= values.url then return end
    self.browsers[server.url] = nil
    table.remove(plugin.servers, values.id)
    self:saveServers(plugin)
end

function events:list()
    self:sendServers()
end

--- Listens to the library's screen. `on_download(path)` hears of new books.
function Catalogs:start(get_books_dir, on_download)
    self.getBooksDir, self.on_download = get_books_dir, on_download
    NativeScreen.listen("catalogs", function(event, values)
        if events[event] then events[event](self, values) end
    end)
end

--- The login for the pictures of a catalog, which the screen loads itself.
function Catalogs:getLogin(server)
    if server.username and server.password then
        return "Basic " .. require("mime").b64(server.username .. ":" .. server.password)
    end
end

return Catalogs
