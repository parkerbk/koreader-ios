--[[--
The native library, KOReader's home screen on iOS (platform/ios/LibraryScreen.swift).

It covers the file browser, which stays as it is underneath: file operations,
the menu and plugins keep working on it. What the library shows comes from the
same places as KOReader's own screens: Cover Browser's database for metadata
and covers, each book's settings for progress, ReadHistory and ReadCollection.

Books are read once and kept between visits; coming back from a book only
rereads that book, then looks for files that came or went.
--]]

local BookDetails = require("bookdetails")
local BookInfo = require("apps/filemanager/filemanagerbookinfo")
local BookList = require("ui/widget/booklist")
local CloudMerge = require("cloudmerge")
local CloudSync = require("cloudsync")
local DataStorage = require("datastorage")
local Device = require("device")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local Event = require("ui/event")
local NativeBridge = require("ui/nativebridge")
local Hardcover = require("hardcover")
local NativeScreen = require("ui/widget/nativescreen")
local ReadCollection = require("readcollection")
local ReadHistory = require("readhistory")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local md5 = require("ffi/sha2").md5
local time = require("ui/time")
local util = require("util")
local _ = require("gettext")

ffi.cdef[[
bool ko_ios_touched_within(double seconds);
bool ko_ios_cover_from_data(const char *id, const char *out, const void *data, size_t size);
void ko_ios_cover_from_file(const char *id, const char *out, const char *path);
]]

-- Sharp on an iPad's large covers; Cover Browser scales it down for its own views.
local COVER_SPECS = { max_cover_w = 600, max_cover_h = 900 }
local MAX_DEPTH = 8
-- KOReader's own folders, which sit next to the books on iOS.
local DATA_FOLDERS = {
    Backups = true,
    cache = true, clipboard = true, data = true, docsettings = true, fonts = true,
    hashdocsettings = true, help = true, history = true, ota = true, patches = true,
    plugins = true, screenshots = true, scripts = true, settings = true, styletweaks = true,
}

local events = {} -- what the user did, below

local NativeLibrary = NativeScreen:extend{
    name = "nativelibrary",
    screen = "library",
    is_cover = true,

    instance = nil,
    -- Kept between visits
    books = {}, -- path -> what the library shows of it
    files = {}, -- path -> { mtime, added }
    calibre_lists = {}, -- path of a metadata.calibre -> { mtime, paths }
    covers_in_work = {}, -- path -> true while iOS makes its cover
}

local function clean(text)
    if text == nil or text == "" then return end
    return util.fixUtf8(tostring(text), "�")
end

--- Metadata is whatever the book says: JSON has no infinity or NaN, and one
-- would take the whole library's snapshot down with it.
local function number(value, max)
    value = tonumber(value)
    if value and value == value and value >= 0 and value <= max then return value end
end

local function splitLines(text)
    if not text or text == "" then return end
    local items = {}
    for item in text:gmatch("[^\n]+") do
        item = util.trim(item)
        if item ~= "" then table.insert(items, clean(item)) end
    end
    return #items > 0 and items or nil
end

function NativeLibrary.isEnabled()
    return Device:hasNativeMenu() and G_reader_settings:nilOrTrue("native_library")
end

--- Called when the file browser opens: at launch, and on leaving a book.
function NativeLibrary.attach(file_manager)
    if NativeLibrary.instance then
        NativeLibrary.instance:close()
    end
    if NativeLibrary.isEnabled() then
        NativeLibrary.open(file_manager)
    end
end

function NativeLibrary.open(file_manager)
    if NativeLibrary.instance then return end
    local library = NativeLibrary:new{ ui = file_manager }
    NativeLibrary.instance = library
    UIManager:show(library)
end

--- iOS moves the app's folder when it updates the app. The loader corrects the
-- paths in KOReader's settings; Cover Browser's database has them too.
local function relocateBookInfo(manager)
    local container = "/Containers/Data/Application/"
    local here = ffiUtil.realpath(DataStorage:getDataDir())
    if not here:find(container, 1, true) then return end
    manager:openDbConnection()
    local stmt = manager.db_conn:prepare([[
        UPDATE OR REPLACE bookinfo
        SET directory = ? || substr(directory, instr(directory, '/Documents/') + 10)
        WHERE instr(directory, ?) > 0 AND instr(directory, '/Documents/') > 0 AND instr(directory, ?) <> 1;]])
    stmt:bind(here, container, here .. "/"):step()
    stmt:close()
end

local book_info_manager
function NativeLibrary.getBookInfoManager()
    if not book_info_manager then
        local ok, manager = pcall(require, "bookinfomanager")
        if not ok then -- Cover Browser is turned off
            local path = package.path
            package.path = "plugins/coverbrowser.koplugin/?.lua;" .. path
            ok, manager = pcall(require, "bookinfomanager")
            package.path = path
        end
        if not ok then
            logger.err("nativelibrary: no book info", manager)
            return
        end
        book_info_manager = manager
        local moved, err = pcall(relocateBookInfo, manager)
        if not moved then logger.warn("nativelibrary: can't update paths", err) end
    end
    return book_info_manager
end

function NativeLibrary.genMenuItem(file_manager)
    return {
        text = _("Library as home screen"),
        checked_func = NativeLibrary.isEnabled,
        callback = function(touchmenu_instance)
            G_reader_settings:flipNilOrTrue("native_library")
            touchmenu_instance:closeMenu()
            if NativeLibrary.isEnabled() then
                NativeLibrary.open(file_manager)
            elseif NativeLibrary.instance then
                NativeLibrary.instance:close()
            end
        end,
    }
end

--- Where added and downloaded books go: never next to KOReader's own files,
-- some of which it runs.
function NativeLibrary.getBooksDir()
    -- The home folder may have been deleted or renamed since it was chosen.
    local home = ffiUtil.realpath(filemanagerutil.getHomeFolder()) or ffiUtil.realpath(DataStorage:getDataDir())
    return home .. "/Books"
end

function NativeLibrary.getFormats()
    local formats = {}
    for extension in pairs(DocumentRegistry:getExtensions()) do
        if not DocumentRegistry:isImageFile("a." .. extension) then
            table.insert(formats, extension)
        end
    end
    return formats
end

-- Finding books

local function getRoots()
    local roots = { filemanagerutil.getHomeFolder() }
    for _, folder in ipairs(G_reader_settings:readSetting("ios_cloud_folders") or {}) do
        if folder.path then table.insert(roots, folder.path) end
    end
    return roots
end

local function findFiles()
    local found = {}
    local data_dir = ffiUtil.realpath(DataStorage:getDataDir())
    local function walk(dir, depth)
        local ok, iter, dir_obj = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, dir_obj do
            if name:sub(1, 1) ~= "." and not name:match("%.sdr$") and not name:match("^KOReader Backup.*%.zip$")
                    and not (dir == data_dir and (DATA_FOLDERS[name] or name:match("%.log$"))) then
                local path = dir .. "/" .. name
                local attr = lfs.attributes(path)
                if attr and attr.mode == "directory" then
                    if depth < MAX_DEPTH then walk(path, depth + 1) end
                elseif attr and attr.mode == "file" and DocumentRegistry:hasProvider(path)
                        and not DocumentRegistry:isImageFile(path) then
                    found[path] = { mtime = attr.modification, added = attr.change, size = attr.size }
                end
            end
        end
    end
    for _, root in ipairs(getRoots()) do
        root = ffiUtil.realpath(root)
        if root then walk(root, 0) end
    end
    return found
end

--- When each book first showed up: iOS's file dates change with every copy,
-- and when a book is opened.
-- Their ids for iCloud are kept with them.
local function openStore()
    return require("luasettings"):open(DataStorage:getSettingsDir() .. "/library.lua")
end

local function storeKey(path, file)
    return path:match("([^/]+)$") .. ":" .. file.size
end

local function setAddedTimes(found)
    local store = openStore()
    local known, known_ids = store:readSetting("added", {}), store:readSetting("ids", {})
    local added, ids, changed = {}, {}, false
    for path, file in pairs(found) do
        local key = storeKey(path, file)
        if not known[key] then changed = true end
        file.added = known[key] or file.added
        file.id = known_ids[key]
        added[key] = file.added
        ids[key] = file.id
    end
    if changed then
        store:saveSetting("added", added)
        store:saveSetting("ids", ids)
        store:flush()
    end
end

local function saveIds()
    local store = openStore()
    local ids = {}
    for path, file in pairs(NativeLibrary.files) do
        ids[storeKey(path, file)] = file.id
    end
    store:saveSetting("ids", ids)
    store:flush()
end

local function getOpenedTimes()
    local opened = {}
    for _, item in ipairs(ReadHistory.hist) do
        opened[item.file] = item.time
    end
    return opened
end

--- KOReader takes any book with a settings file as being read, but rating a
-- book or marking it as unread leaves one too.
local function getStatus(state)
    if not state.been_opened then return "new" end
    if state.status == "reading" and (state.percent_finished or 0) == 0 then return "new" end
    return state.status
end

local covers_dir = DataStorage:getDataDir() .. "/cache/library"

local function coverPath(path, file)
    -- By name, not by folder: the app's folder moves when the app is updated.
    local name = path:match("([^/]+)$")
    -- One the user chose makes for a new name, or the old picture would stay on screen.
    local custom = DocSettings:findCustomCoverFile(path)
    local version = custom and string.format("-%s-%s", lfs.attributes(custom, "size"), lfs.attributes(custom, "modification")) or ""
    return string.format("%s/%s.jpg", covers_dir, md5(name .. file.size .. "-" .. file.mtime .. version))
end

--- What the library shows of a book.
function NativeLibrary:describe(path, file, opened)
    local manager = self.getBookInfoManager()
    local info = manager and manager:getBookInfo(path)
    local props = BookInfo.extendProps(info, path)
    local state = BookList.getBookInfo(path)
    local folder = path:match("^(.*)/[^/]+$")
    local home = ffiUtil.realpath(filemanagerutil.getHomeFolder())
    local cover = coverPath(path, file)
    local percent, status = number(state.percent_finished, 1), getStatus(state)
    -- Read further on another device since.
    local device
    if file.id and CloudSync:positionsOn() then
        local others = CloudSync:getOthers(file.id)
        local own = CloudSync:getOwn(file.id)
        local newest = CloudMerge.newestPosition(others)
        local own_time = own and own.position and own.position.time or opened or 0
        if newest and newest.position.time > own_time then
            percent, device, opened = newest.position.percent, newest.name, newest.position.time
            if status == "new" then status = "reading" end
        end
        local newest_status = CloudMerge.newestStatus(others)
        if newest_status and newest_status.status and newest_status.status_time > (own and own.status_time or 0) then
            status = newest_status.status
        end
    end
    return {
        path = path,
        id = file.id,
        device = clean(device),
        cloud = CloudSync:getPlace(file.id),
        title = clean(props.display_title),
        authors = splitLines(props.authors),
        series = clean(props.series),
        series_index = number(props.series_index, 1e6),
        genres = splitLines(props.keywords),
        folder = folder ~= home and folder ~= self.getBooksDir() and clean(folder:match("([^/]+)$")) or nil,
        status = status,
        percent = percent,
        rating = state.rating and state.rating > 0 and number(state.rating, 5) or nil,
        pages = number(state.pages or props.pages, 1e6),
        notes = state.has_annotations and true or nil,
        added = file.added,
        opened = opened,
        format = (path:match("%.([^.]+)$") or ""):upper(),
        cover = lfs.attributes(cover, "mode") == "file" and cover or nil,
    }
end

--- Fills `books` and `files` if no library has been shown yet.
function NativeLibrary:load()
    if not NativeLibrary.loaded then self:gather() end
end

function NativeLibrary:gather()
    local found = findFiles()
    setAddedTimes(found)
    local opened = getOpenedTimes()
    local books = {}
    for path, file in pairs(found) do
        local old = NativeLibrary.files[path]
        local book = NativeLibrary.books[path]
        local state = BookList.getBookInfo(path)
        if old and old.mtime == file.mtime then -- the store has ids only after a scan
            file.scanned = old.scanned
            file.seeded = old.seeded
            file.id = file.id or old.id
        end
        -- What it was described from, to tell whether it has to be again.
        file.from = string.format("%s %s %s %s", opened[path], state.percent_finished, getStatus(state),
            CloudSync:getPlace(file.id))
        if not book or not old or old.mtime ~= file.mtime or old.from ~= file.from then
            book = self:describe(path, file, opened[path])
        end
        books[path] = book
    end
    NativeLibrary.books = books
    NativeLibrary.files = found
    NativeLibrary.loaded = true
end

--- Looks for books that came, went or changed.
function NativeLibrary:refresh()
    if self.closed then return end
    self:gather()
    self.send_books = true
    self:update()
    self:startScan()
    self:offerBooks()
end

--- What the user changed in a book's details, and the cover they chose.
local function getChanges(path)
    local settings_file = DocSettings:findCustomMetadataFile(path)
    return settings_file and DocSettings.openSettingsFile(settings_file):readSetting("custom_props") or {},
        DocSettings:findCustomCoverFile(path), settings_file
end

--- Takes over details that were changed on another device. One book at a time:
-- each is read again.
function NativeLibrary:takeDetails()
    if self.scanning or not self.sheet_visible then return end
    for path, file in pairs(NativeLibrary.files) do
        local details = file.id and CloudSync:getNewDetails(file.id)
        if details then
            local edit = {}
            for _, key in ipairs(BookDetails.KEYS) do edit[key] = BookDetails.plain(key, details.props[key]) end
            self:changeDetails(path, edit, details.cover or "")
            CloudSync:tookDetails(file.id, details)
            UIManager:scheduleIn(0.1, self.details_func)
            return
        end
    end
end

--- Sends books that aren't in iCloud yet there, once they've been read.
function NativeLibrary:offerBooks()
    if self.scanning then return end
    if CloudSync:positionsOn() then
        local opened = getOpenedTimes()
        for path, file in pairs(NativeLibrary.files) do
            if file.id and not file.seeded then
                file.seeded = true
                if BookList.hasBookBeenOpened(path) then CloudSync:seed(file.id, path, opened[path]) end
                -- Changed before sync was on.
                local own = CloudSync:getOwn(file.id)
                if not own or not own.details then
                    local props, cover, settings_file = getChanges(path)
                    local changed = settings_file or cover
                    if changed then
                        CloudSync:noteDetails(file.id, props, cover, lfs.attributes(changed, "modification"))
                    end
                end
            end
        end
        self:takeDetails()
    end
    if not CloudSync:libraryOn() then return end
    local home = ffiUtil.realpath(filemanagerutil.getHomeFolder()) .. "/"
    for path, book in pairs(NativeLibrary.books) do
        local file = NativeLibrary.files[path]
        -- Folders added from Files are synced by whoever owns them.
        if file.id and path:sub(1, #home) == home then
            CloudSync:offer(file.id, path, {
                title = book.title, authors = book.authors, series = book.series, series_index = book.series_index,
                genres = book.genres, pages = book.pages, size = file.size, added = file.added,
            }, book.cover)
        end
    end
end

--- Books in iCloud that aren't here, as the library shows them.
function NativeLibrary:getElsewhere()
    local local_ids = {}
    for _, file in pairs(NativeLibrary.files) do
        if file.id then local_ids[file.id] = true end
    end
    local books = {}
    for _, item in ipairs(CloudSync:getElsewhere(local_ids)) do
        local states = CloudSync:getAll(item.id)
        local position, status = CloudMerge.newestPosition(states), CloudMerge.newestStatus(states)
        local book = item.book
        local changed = CloudMerge.newestDetails(states)
        if changed then
            book = setmetatable({}, { __index = item.book })
            local props = changed.details.props
            book.title, book.series, book.series_index = props.title, props.series, props.series_index
            for key, from in pairs{ authors = "authors", genres = "keywords" } do
                if props[from] then
                    book[key] = {}
                    for line in props[from]:gmatch("[^\n]+") do table.insert(book[key], line) end
                end
            end
        end
        table.insert(books, {
            path = "cloud:" .. item.id,
            title = clean(book.title) or clean(item.file),
            authors = book.authors, series = book.series, series_index = book.series_index, genres = book.genres,
            status = status and status.status or position and "reading" or "new",
            percent = position and position.position.percent,
            opened = position and position.position.time,
            rating = status and status.rating,
            pages = book.pages,
            added = book.added or 0,
            format = (item.file:match("%.([^.]+)$") or ""):upper(),
            cover = CloudSync:getCover(item.id),
            cloud = CloudSync.moving[item.id] == "down" and "down" or "only",
        })
    end
    return books
end

function NativeLibrary:refreshSoon()
    UIManager:unschedule(self.refresh_func)
    UIManager:scheduleIn(0.3, self.refresh_func)
end

--- Rereads one book after something here changed it.
function NativeLibrary:bookChanged(path)
    local file = NativeLibrary.files[path]
    if not file then return end
    NativeLibrary.books[path] = self:describe(path, file, getOpenedTimes()[path])
    self:sendBook(path)
end

function NativeLibrary:sendBook(path)
    self.changed = self.changed or {}
    self.changed[path] = true
    if not self.send_scheduled then
        self.send_scheduled = true
        UIManager:scheduleIn(self.scanning and 0.5 or 0, self.send_func)
    end
end

-- Reading metadata and covers, one book at a time

--- Whether Cover Browser's database still has to read this book, or read a larger cover.
function NativeLibrary:needsReading(path, file)
    local manager = self.getBookInfoManager()
    local info = manager:getBookInfo(path)
    if not info then return true end
    if info.in_progress and tonumber(info.in_progress) > 0 then return true end
    if info.unsupported then return false end
    -- iOS makes most covers (see takeCover), which the database doesn't know about.
    if not info.cover_fetched and not self.covers_in_work[path]
            and not lfs.attributes(coverPath(path, file), "mode") then return true end
    if info.filemtime and tonumber(info.filemtime) ~= file.mtime then return true end
    return info.has_cover and manager.isCachedCoverInvalid(info, COVER_SPECS) or false
end

--- Has iOS make the cover of a book that's being read, on a thread of its own.
-- Returns false when that's not possible, or there's no cover.
local function takeCover(path, file, document)
    if file.cover_failed then return false end
    util.makePath(covers_dir)
    local out = coverPath(path, file)
    local from = DocSettings:findCustomCoverFile(path) or path:lower():match("%.pdf$") and path
    if from then
        ffi.C.ko_ios_cover_from_file(path, out, from)
    else
        if not document.getCoverPageImageData then return false end
        local data, size = document:getCoverPageImageData()
        if not data or not size then return false end
        local ok = ffi.C.ko_ios_cover_from_data(path, out, data, size)
        ffi.C.free(data)
        if not ok then return false end
    end
    NativeLibrary.covers_in_work[path] = true
    return true
end

--- iOS is done with a cover. What it can't read, KOReader may.
function NativeLibrary:onCoverMade(path, ok)
    self.covers_in_work[path] = nil
    local file = NativeLibrary.files[path]
    if not file then return end
    if ok then
        self:bookChanged(path)
    elseif not file.cover_failed then
        file.cover_failed = true
        self:readAgain(path)
    end
end

local function saveCover(path, file)
    local info = NativeLibrary.getBookInfoManager():getBookInfo(path, true)
    local custom = DocSettings:findCustomCoverFile(path)
    local cover_bb = info and info.cover_bb
    if custom then
        local custom_bb = require("ui/renderimage"):renderImageFile(custom)
        if custom_bb then
            if cover_bb then cover_bb:free() end
            cover_bb = custom_bb
        end
    end
    if not cover_bb then return end
    util.makePath(covers_dir)
    local ok = cover_bb:writeToFile(coverPath(path, file), "jpg", 85)
    cover_bb:free()
    return ok
end

--- What the book itself says, without the user's changes.
function NativeLibrary:getOriginalProps(path)
    local custom_file = DocSettings:findCustomMetadataFile(path)
    local info
    if custom_file then -- the database has the changes in it
        info = DocSettings.openSettingsFile(custom_file):readSetting("doc_props")
    else
        local manager = self.getBookInfoManager()
        info = manager and manager:getBookInfo(path)
    end
    local props = {}
    for _, key in ipairs(BookInfo.props) do props[key] = info and info[key] or nil end
    props.pages = info and tonumber(info.pages) or nil
    return props
end

--- Reads one book's details and cover anew.
function NativeLibrary:readAgain(path)
    UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", path))
    local manager = self.getBookInfoManager()
    if manager then
        local ok, err = pcall(function()
            manager:extractBookInfo(path, COVER_SPECS)
            saveCover(path, NativeLibrary.files[path])
        end)
        if not ok then logger.warn("nativelibrary: can't read", path, err) end
        if not self.scanning then manager:restoreCreCache() end
    end
    self:bookChanged(path)
end

function NativeLibrary:startScan()
    if not self.getBookInfoManager() or self.scanning then return end
    local queue = {}
    for path, book in pairs(NativeLibrary.books) do
        local file = NativeLibrary.files[path]
        if not file.scanned then
            if book.cover and file.id and not self:needsReading(path, file) then
                file.scanned = true
            else
                table.insert(queue, path)
            end
        end
    end
    if #queue == 0 then return end
    -- What's on screen first: books in progress, then new ones.
    table.sort(queue, function(a, b)
        local book_a, book_b = NativeLibrary.books[a], NativeLibrary.books[b]
        return (book_a.opened or book_a.added) > (book_b.opened or book_b.added)
    end)
    self.scan_queue = queue
    self.scan_index = 1
    self.scan_read = nil
    self.scanning = true
    UIManager:preventStandby()
    self:update()
    UIManager:nextTick(self.scan_func)
end

function NativeLibrary:scanNext()
    if not self.scanning then return end
    local path = self.scan_queue[self.scan_index]
    if not path then
        self:stopScan()
        saveIds()
        self:refresh() -- other devices may know these books
        return
    end
    if ffi.C.ko_ios_touched_within(1) then
        -- Reading a book holds up the whole app, and the user may be scrolling.
        UIManager:scheduleIn(0.25, self.scan_func)
        return
    end
    -- The first book needs the engine, whose start takes longer than any book.
    local start = time.now()
    while require("document/credocument"):engineInitStep() do
        if time.now() - start > time.ms(5) then
            UIManager:scheduleIn(0.01, self.scan_func)
            return
        end
    end
    local file = NativeLibrary.files[path]
    -- Two steps, since each holds up the app: read the book, then save its cover.
    if file and self.scan_read ~= path then
        self.scan_read = path
        local ok, needed = pcall(function()
            if not self:needsReading(path, file) then return false end
            self.did_read = true
            self.getBookInfoManager():extractBookInfo(path, {
                max_cover_w = COVER_SPECS.max_cover_w,
                max_cover_h = COVER_SPECS.max_cover_h,
                take = function(document) return takeCover(path, file, document) end,
            })
            return true
        end)
        if not ok then
            logger.warn("nativelibrary: can't read", path, needed)
            file.scan_failed = true
        end
        if needed then
            UIManager:scheduleIn(0.01, self.scan_func)
            return
        end
    end
    self.scan_index = self.scan_index + 1
    self.scan_read = nil
    if file then
        if not file.scan_failed then
            local ok, err = pcall(function()
                if not self.covers_in_work[path] and not lfs.attributes(coverPath(path, file), "mode") then
                    saveCover(path, file)
                end
                file.id = file.id or util.partialMD5(path)
            end)
            if not ok then logger.warn("nativelibrary: can't read", path, err) end
        end
        file.scan_failed = nil
        file.scanned = true
        self:bookChanged(path)
    end
    -- Leave room between them for whatever else the app has to do.
    UIManager:scheduleIn(0.05, self.scan_func)
end

function NativeLibrary:stopScan()
    if not self.scanning then return end
    self.scanning = false
    UIManager:unschedule(self.scan_func)
    UIManager:allowStandby()
    if self.did_read then
        self.did_read = false
        self.getBookInfoManager():restoreCreCache()
    end
end

-- The screen

function NativeLibrary:init()
    NativeScreen.init(self)
    self.refresh_func = function() self:refresh() end
    self.scan_func = function() self:scanNext() end
    self.details_func = function() if not self.closed then self:takeDetails() end end
    self.catalogs = require("apps/filemanager/catalogs")
    self.catalogs:start(self.getBooksDir, function()
        self:refreshSoon()
    end)
    self.catalogs_func = function() if not self.closed then self.catalogs:sendServers() end end
    NativeScreen.listen("covers", function(_, values) self:onCoverMade(values.id, values.ok) end)
    self.send_func = function()
        self.send_scheduled = false
        self:update()
    end
    self.snapshot = function() return self:makeSnapshot() end
    self.cloud_func = function(what, values) self:onCloud(what, values) end
    self.on_event = function(event, values)
        local handler = self.events[event]
        if handler then
            handler(self, values)
        else
            logger.warn("nativelibrary: unknown event", event)
        end
    end
    self.stack_func = function()
        local was_visible = self.sheet_visible
        self:updateVisibility()
        if self.closed then return end
        -- KOReader's own menu, which has catalogs too, may have been above it.
        if self.sheet_visible and not was_visible then self.catalogs_func() end
        if not self.sheet_visible and not require("apps/filemanager/filemanager").instance then
            self:close() -- a book is open
        elseif self.sheet_visible and NativeLibrary.loaded then
            -- Whatever closed may have renamed, moved or deleted something.
            self:refreshSoon()
        end
    end
end

function NativeLibrary:makeSnapshot()
    local result = {
        books_dir = NativeLibrary.getBooksDir(),
        formats = NativeLibrary.getFormats(),
        left = self.scanning and #self.scan_queue - self.scan_index + 1 or nil,
        loading = not NativeLibrary.loaded or nil,
        detail = self.detail,
        cloud_library = CloudSync:libraryOn() or nil,
        reading = require("ui/readingstats").getToday(),
        reviewed = require("ui/highlightreviewscreen").isDone(),
    }
    if self.send_books then
        self.send_books = false
        self.changed = nil
        result.books = {}
        for _, book in pairs(NativeLibrary.books) do
            table.insert(result.books, book)
        end
        for _, book in ipairs(self:getElsewhere()) do
            table.insert(result.books, book)
        end
        if #result.books == 0 then
            result.books = nil
            result.is_empty = true
        end
    elseif self.changed then
        result.changed = {}
        for path in pairs(self.changed) do
            table.insert(result.changed, NativeLibrary.books[path])
        end
        self.changed = nil
    end
    local collections = {}
    for name in pairs(ReadCollection.coll) do
        local files = {}
        for _, item in ipairs(ReadCollection:getOrderedCollection(name)) do
            if NativeLibrary.books[item.file] then table.insert(files, item.file) end
        end
        local is_favorites = name == ReadCollection.default_collection_name
        table.insert(collections, {
            name = name,
            title = is_favorites and _("Favorites") or clean(name),
            files = #files > 0 and files or nil,
            order = ReadCollection.coll_settings[name].order or 0,
            fixed = is_favorites or nil,
        })
    end
    local from_calibre = self:getCalibreBooks()
    if from_calibre[1] then
        table.insert(collections, { name = "calibre:", title = "Calibre", files = from_calibre, order = 1e9, fixed = true })
    end
    table.sort(collections, function(a, b) return a.order < b.order end)
    result.collections = #collections > 0 and collections or nil
    return result
end

--- The books calibre put on this device, by the list it keeps next to them.
function NativeLibrary:getCalibreBooks()
    local found, seen = {}, {}
    local home = ffiUtil.realpath(filemanagerutil.getHomeFolder())
    for _, folder in ipairs{ home, self.getBooksDir(), G_reader_settings:readSetting("inbox_dir") } do
        for _, name in ipairs{ "metadata.calibre", ".metadata.calibre" } do
            local list = folder .. "/" .. name
            local mtime = lfs.attributes(list, "modification")
            if mtime then
                local cached = NativeLibrary.calibre_lists[list]
                if not cached or cached.mtime ~= mtime then
                    local ok, books = pcall(require("rapidjson").load_calibre, list)
                    cached = { mtime = mtime, paths = {} }
                    for _, book in ipairs(ok and type(books) == "table" and books or {}) do
                        if type(book.lpath) == "string" then table.insert(cached.paths, folder .. "/" .. book.lpath) end
                    end
                    NativeLibrary.calibre_lists[list] = cached
                end
                for _, path in ipairs(cached.paths) do
                    if NativeLibrary.books[path] and not seen[path] then
                        seen[path] = true
                        table.insert(found, path)
                    end
                end
            end
        end
    end
    return found
end

function NativeLibrary:onShow()
    self.send_books = NativeLibrary.loaded
    NativeScreen.onShow(self)
    CloudSync:listen(self.cloud_func)
    -- The screen appears with what it had, and catches up a moment later.
    UIManager:nextTick(self.refresh_func)
    -- Later: the file browser and its plugins aren't up yet.
    UIManager:nextTick(self.catalogs_func)
end

function NativeLibrary:onCloseWidget()
    self:stopScan()
    UIManager:unschedule(self.refresh_func)
    UIManager:unschedule(self.catalogs_func)
    UIManager:unschedule(self.send_func)
    CloudSync:unlisten(self.cloud_func)
    if NativeLibrary.instance == self then
        NativeLibrary.instance = nil
    end
    NativeScreen.onCloseWidget(self)
end

function NativeLibrary:onCloud(what, values)
    if what == "new_account" then
        for _, file in pairs(NativeLibrary.files) do file.seeded, file.from = nil, nil end
    elseif what == "changed" then
        for _, file in pairs(NativeLibrary.files) do
            if file.id and values.books[file.id] then file.from = nil end
        end
    elseif what == "downloaded" and self.open_after == values.id then
        self.open_after = nil
        if self.sheet_visible then
            self:refresh()
            events.open(self, { path = ffiUtil.realpath(values.path) or values.path })
            return
        end
    elseif what == "failed" then
        self.open_after = nil
        UIManager:show(require("ui/widget/infomessage"):new{
            text = values.during == "downloaded" and _("The book couldn't be downloaded from iCloud. Check your connection and try again.")
                or _("A book couldn't be copied to iCloud. Your iCloud storage may be full."),
        })
    end
    self:refreshSoon()
end

function NativeLibrary:onAppForeground()
    self:refreshSoon()
end

function NativeLibrary:onBookMetadataChanged()
    -- A new title or cover doesn't touch the book's file.
    for path, file in pairs(NativeLibrary.files) do
        file.scanned = nil
        NativeLibrary.books[path] = nil
        if DocSettings:findCustomCoverFile(path) then
            os.remove(coverPath(path, file))
        end
    end
    self:refreshSoon()
end

-- What the user did

NativeLibrary.events = events

--- Gets a book that's only in iCloud.
function events:download(values)
    local id = values.path:match("^cloud:(.*)$")
    local name = id and (id:match("^file:(.*)$") or CloudSync:getCloudFile(id))
    if name then
        CloudSync:download(id, name, self.getBooksDir())
        self.send_books = true
    end
    self:update()
end

function events:open(values)
    if values.path:match("^cloud:") then
        self.open_after = values.path:match("^cloud:(.*)$")
        events.download(self, values)
        return
    end
    if lfs.attributes(values.path, "mode") ~= "file" then
        self:refresh()
        return
    end
    self:stopScan()
    UIManager:unschedule(self.refresh_func)
    local manager = self.getBookInfoManager()
    if manager and manager:isExtractingInBackground() then
        manager:terminateBackgroundJobs() -- the file browser's own
    end
    -- Seamless: the library stays up until the first page is ready.
    require("apps/reader/readerui"):showReader(values.path, nil, true, nil, values.after_open)
end

--- Everything about one book that would be too much to send for all of them.
function events:describe(values)
    local path = values.path
    if path:match("^cloud:") then
        self.detail = nil
        self:update()
        return
    end
    local manager = self.getBookInfoManager()
    local props = BookInfo.extendProps(manager and manager:getBookInfo(path), path)
    local summary, stats
    if BookList.hasBookBeenOpened(path) then
        local settings = BookList.getDocSettings(path)
        summary = settings:readSetting("summary")
        stats = settings:readSetting("stats")
    end
    local names = {}
    for name in pairs(ReadCollection:getCollectionsWithFile(path)) do
        table.insert(names, name)
    end
    local original = self:getOriginalProps(path)
    local edit, custom = {}, {}
    for _, key in ipairs(BookDetails.KEYS) do
        edit[key] = BookDetails.plain(key, props[key])
        custom[key] = edit[key] ~= BookDetails.plain(key, original[key]) or nil
    end
    local doc_props = BookList.hasBookBeenOpened(path) and BookList.getDocSettings(path):readSetting("doc_props")
    self.detail = {
        path = path,
        id = NativeLibrary.files[path] and NativeLibrary.files[path].id,
        isbn = Hardcover.getISBN(props.identifiers or doc_props and doc_props.identifiers),
        edit = edit,
        edited = next(custom) and true or nil,
        custom_cover = DocSettings:findCustomCoverFile(path) and true or nil,
        can_reset = BookList.hasBookBeenOpened(path) and true or nil,
        synced = CloudSync:positionsOn() and true or nil,
        description = props.description and clean(util.htmlToPlainTextIfHtml(props.description)) or nil,
        language = clean(props.language),
        size = lfs.attributes(path, "size"),
        file = clean(path:match("([^/]+)$")),
        review = summary and clean(summary.note),
        highlights = stats and stats.highlights,
        notes = stats and stats.notes,
        collections = #names > 0 and names or nil,
    }
    self:update()
end

function events:set_status(values)
    local path = values.path
    if values.status == "new" then
        filemanagerutil.resetDocumentSettings(path)
    else
        local settings = BookList.getDocSettings(path)
        local summary = settings:readSetting("summary") or {}
        summary.status = values.status
        filemanagerutil.saveSummary(settings, summary)
        BookList.setBookInfoCacheProperty(path, "status", values.status)
    end
    CloudSync:noteStatus(NativeLibrary.files[path].id, values.status,
        (BookList.getDocSettings(path):readSetting("summary") or {}).rating)
    Hardcover.note(BookList.getDocSettings(path), NativeLibrary.files[path].id)
    self:bookChanged(path)
end

function events:set_rating(values)
    local settings = BookList.getDocSettings(values.path)
    local summary = settings:readSetting("summary") or {}
    summary.rating = values.rating > 0 and values.rating or nil
    -- Rating a book that hasn't been read doesn't start it.
    filemanagerutil.saveSummary(settings, summary)
    BookList.setBookInfoCacheProperty(values.path, "rating", values.rating)
    CloudSync:noteStatus(NativeLibrary.files[values.path].id, summary.status, summary.rating)
    Hardcover.note(settings, NativeLibrary.files[values.path].id)
    self:bookChanged(values.path)
end

function events:collect(values)
    if values.on then
        if not ReadCollection.coll[values.collection] then
            ReadCollection:addCollection(values.collection)
        end
        ReadCollection:addItem(values.path, values.collection)
        ReadCollection:write({ [values.collection] = true })
    else
        ReadCollection:removeItem(values.path, values.collection)
    end
    events.describe(self, values)
end

function events:add_collection(values)
    local name = util.trim(values.name)
    if name == "" or ReadCollection.coll[name] then return end
    ReadCollection:addCollection(name)
    ReadCollection:write({ [name] = true })
    self:update()
end

function events:remove_collection(values)
    if values.name == ReadCollection.default_collection_name then return end
    ReadCollection:removeCollection(values.name)
    ReadCollection:write()
    self:update()
end

--- Deletes the file here. With `everywhere`, from iCloud too; without, a book
-- that's in iCloud stays there and can be downloaded again.
function events:delete(values)
    local id = values.path:match("^cloud:(%x+)$") or (NativeLibrary.files[values.path] or {}).id
    if values.everywhere and id and CloudSync:libraryOn() then
        CloudSync:deleteEverywhere(id)
        if values.path:match("^cloud:") then
            self:refresh()
            return
        end
    end
    -- The library has already asked.
    if self.ui:deleteFile(values.path, true) then
        NativeLibrary.books[values.path] = nil
        NativeLibrary.files[values.path] = nil
        self.send_books = true
        self:update()
        self.ui:onRefresh()
    end
end

function events:imported()
    self:refresh()
    self.ui:onRefresh()
end

function events:reload()
    self:refresh()
end

--- Values are the form's texts; `cover` is an image to copy, or "" for the book's own.
--- Changes a book's details and its cover. `edit` has them all, as in the form;
-- `cover` is a picture, or "" for the book's own.
function NativeLibrary:changeDetails(path, edit, cover)
    local file = NativeLibrary.files[path]
    if edit then
        local settings_file = DocSettings:findCustomMetadataFile(path)
        local manager = self.getBookInfoManager()
        if not settings_file and not (manager and manager:getBookInfo(path)) then
            self:readAgain(path) -- to know what's been changed
        end
        local settings = DocSettings.openSettingsFile(settings_file)
        local original = self:getOriginalProps(path)
        local custom = BookDetails.getCustom(original, edit)
        custom.language = (settings:readSetting("custom_props") or {}).language -- not in the form
        if next(custom) then
            settings:saveSetting("doc_props", original)
            settings:saveSetting("custom_props", custom)
            settings:flushCustomMetadata(path)
        elseif settings_file then
            os.remove(settings_file)
            DocSettings.removeSidecarDir(util.splitFilePathName(settings_file))
        end
    end
    if cover then
        os.remove(coverPath(path, file))
        local old = DocSettings:findCustomCoverFile(path)
        if old then
            os.remove(old)
            DocSettings.removeSidecarDir(util.splitFilePathName(old))
        end
        if cover ~= "" then DocSettings:flushCustomCover(path, cover) end
    end
    self:readAgain(path)
end

function events:set_details(values)
    local path = values.path
    local file = NativeLibrary.files[path]
    if not file then return end
    self:changeDetails(path, values.edit, values.cover)
    if values.cover and values.cover ~= "" then os.remove(values.cover) end
    local props, cover = getChanges(path)
    CloudSync:noteDetails(file.id, props, cover)
    events.describe(self, values)
end

function events:rename(values)
    self.ui:showRenameFileDialog(values.path, true)
end

function events:open_with(values)
    self.ui:showOpenWithDialog(values.path)
end

--- Starts a book over. Its edited details and cover stay: they can be undone
-- where they're edited. The library has already asked.
function events:reset(values)
    local path = values.path
    local file = NativeLibrary.files[path]
    if not file then return end
    DocSettings:open(path):purge(nil, { doc_settings = true })
    BookList.setBookInfoCacheProperty(path, "been_opened", false)
    require("readhistory"):fileSettingsPurged(path)
    CloudSync:noteReset(file.id)
    self:bookChanged(path)
    events.describe(self, values)
end

function events:file_browser()
    self:close()
end

function events:stats()
    require("ui/readingstats"):show(self.ui)
end

function events:review()
    require("ui/highlightreviewscreen"):show(self)
end

function events:backup()
    require("ui/nativebackup"):show()
end

function events:icloud()
    require("ui/nativecloudsettings"):show()
end

function events:menu()
    self.ui.menu:onShowMenu()
end

function events:add_cloud_folder()
    local picker = self.ui.iosfilepicker
    if picker then picker:startPicker() end
end

return NativeLibrary
