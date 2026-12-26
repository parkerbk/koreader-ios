--[[--
Syncs reading positions, highlights and the library through iCloud (iOS only).

Everything here works on a local mirror of the iCloud folder's `Sync`, one
folder per book named by its partial MD5, with one file per device:

    settings/cloud/Sync/<book>/<device>.json    see cloudmerge.lua
    settings/cloud/Sync/<book>/cover.jpg
    settings/cloud/Sync/<book>/custom-<md5>.jpg     a cover the user chose

platform/ios/CloudStore.swift copies this device's files up and the others'
down. This device only ever writes its own.

apps/reader/modules/readercloudsync.lua keeps the open book in step, and
apps/filemanager/nativelibrary.lua shows what's in iCloud and not here.
--]]

local BookDetails = require("bookdetails")
local CloudMerge = require("cloudmerge")
local DataStorage = require("datastorage")
local DocumentRegistry = require("document/documentregistry")
local NativeScreen = require("ui/widget/nativescreen")
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local json = require("json")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

ffi.cdef[[
void ko_ios_cloud_start(const char *mirror, const char *device);
void ko_ios_cloud_use_account(void);
void ko_ios_cloud_push(void);
void ko_ios_cloud_upload(const char *book, const char *path, const char *name, bool wifi_only);
void ko_ios_cloud_download(const char *book, const char *name, const char *folder);
void ko_ios_cloud_remove(const char *name);
const char *ko_ios_device_name(void);
]]

local CloudSync = {
    state = "starting", -- ready, signed_out, unavailable, other_account
    files = {}, -- name in iCloud's Books -> { size, uploaded, progress }
    moving = {}, -- book id -> "up" or "down"
    waiting = {}, -- book id -> true, for Wi-Fi
    last_error = nil,
    last_change = nil, -- when something last came in
    listeners = {}, -- fn(what, values) -> true
    cache = {}, -- path -> { mtime, state }
}

-- Settings

function CloudSync:positionsOn()
    return (self.state == "ready" or self.state == "signed_out") and G_reader_settings:nilOrTrue("cloud_positions")
end

function CloudSync:libraryOn()
    return self.state == "ready" and G_reader_settings:isTrue("cloud_library")
end

function CloudSync:getDeviceName()
    return G_reader_settings:readSetting("cloud_device_name") or self.system_name or "iOS"
end

function CloudSync:start()
    self.device = G_reader_settings:readSetting("device_id")
    self.system_name = ffi.string(ffi.C.ko_ios_device_name())
    self.mirror = ffiUtil.realpath(DataStorage:getSettingsDir()) .. "/cloud"
    util.makePath(self.mirror .. "/Sync")
    NativeScreen.listen("cloud", function(event, values) self:onEvent(event, values) end)
    ffi.C.ko_ios_cloud_start(self.mirror, self.device)
end

--- Calls `fn(what, values)` when something changes, until `unlisten`.
function CloudSync:listen(fn) self.listeners[fn] = true end
function CloudSync:unlisten(fn) self.listeners[fn] = nil end

function CloudSync:notify(what, values)
    local fns = {}
    for fn in pairs(self.listeners) do table.insert(fns, fn) end
    for _, fn in ipairs(fns) do
        local ok, err = xpcall(fn, debug.traceback, what, values)
        if not ok then logger.err("cloudsync:", what, err) end
    end
end

function CloudSync:onEvent(event, values)
    if event == "status" then
        self.state = values.state
        self.files = {}
        for _, file in ipairs(values.files or {}) do
            self.files[file.name] = file
        end
        self.listed = values.state == "ready"
    elseif event == "new_account" then
        self.cache, self.infos, self.last_change = {}, nil, nil
    elseif event == "changed" then
        self.last_change = os.time()
        local books = {}
        for _, path in ipairs(values.paths) do
            local id = path:match("^Sync/([^/]+)/")
            if id then books[id] = true end
        end
        self.infos = nil
        self:notify("changed", { books = books })
        return
    elseif event == "uploaded" or event == "downloaded" or event == "failed" then
        self.moving[values.id] = nil
        self.waiting[values.id] = nil
        self.last_error = values.error
        if values.error then logger.warn("cloudsync:", values.during, values.error) end
    elseif event == "waiting" then
        self.moving[values.id] = nil
        self.waiting[values.id] = true
    end
    self:notify(event, values)
end

-- States

--- Whether a name can be a folder in Sync: ids come from files other devices wrote.
local function isId(id)
    return type(id) == "string" and id:match("^%x+$") ~= nil and #id == 32
end

function CloudSync:getDir(id)
    return self.mirror .. "/Sync/" .. id
end

local function number(value, max)
    if type(value) == "number" and value == value and value >= 0 and value <= max then return value end
end

local function text(value)
    if type(value) == "string" and value ~= "" then return value end
end

--- Whether what's read as text in an annotation is that, if it's there.
local function hasTexts(annotation)
    for _, key in ipairs{ "datetime_updated", "drawer", "color", "text", "note", "chapter" } do
        if annotation[key] ~= nil and type(annotation[key]) ~= "string" then return false end
    end
    return true
end

--- The strings in a list, or nil.
local function texts(list)
    local found = {}
    for _, item in ipairs(type(list) == "table" and list or {}) do
        if text(item) then table.insert(found, item) end
    end
    return found[1] and found or nil
end

--- Keeps what a state should have, whatever the file says.
local function checkState(state)
    if type(state) ~= "table" then return end
    local checked = {
        device = text(state.device),
        name = text(state.name) or "another device",
        status_time = number(state.status_time, 1e11),
        rating = number(state.rating, 5),
        removed = number(state.removed, 1e11),
        annotations = {},
        deleted = {},
    }
    if state.status == "reading" or state.status == "complete" or state.status == "abandoned" then
        checked.status = state.status
    end
    local position = state.position
    if type(position) == "table" and number(position.time, 1e11) and number(position.percent, 1)
            and (type(position.at) == "string" or number(position.at, 1e6)) then
        checked.position = { time = position.time, percent = position.percent, at = position.at }
    end
    for _, annotation in ipairs(type(state.annotations) == "table" and state.annotations or {}) do
        if type(annotation) == "table" and type(annotation.datetime) == "string" and hasTexts(annotation)
                and (type(annotation.page) == "string" or number(annotation.page, 1e6)) then
            if type(annotation.ext) == "table" then
                -- Written as a list, since JSON has no numbers for keys.
                local ext = {}
                for _, item in ipairs(annotation.ext) do
                    if type(item) == "table" and number(item.page, 1e6) then ext[item.page] = item.value end
                end
                annotation.ext = next(ext) and ext or nil
            end
            table.insert(checked.annotations, annotation)
        end
    end
    for key, time in pairs(type(state.deleted) == "table" and state.deleted or {}) do
        if type(key) == "string" and type(time) == "string" then checked.deleted[key] = time end
    end
    local details = state.details
    if type(details) == "table" and number(details.time, 1e11) then
        checked.details = { time = details.time, props = {} }
        for _, key in ipairs(BookDetails.KEYS) do
            local value = type(details.props) == "table" and details.props[key]
            if key == "series_index" then
                checked.details.props[key] = number(value, 1e6)
            elseif text(value) and #value <= 100000 then
                checked.details.props[key] = value
            end
        end
        -- The name of a file: nothing but what noteDetails makes.
        if type(details.cover) == "string" and details.cover:match("^custom%-%x+%.jpg$") then
            checked.details.cover = details.cover
        end
    end
    local book = state.book
    if type(book) == "table" and text(book.file) and not book.file:find("/", 1, true) then
        checked.book = {
            file = book.file,
            title = text(book.title),
            authors = texts(book.authors),
            series = text(book.series),
            series_index = number(book.series_index, 1e6),
            genres = texts(book.genres),
            pages = number(book.pages, 1e6),
            size = number(book.size, 1e12),
            added = number(book.added, 1e11),
        }
    end
    return checked
end

function CloudSync:readState(path)
    local mtime = lfs.attributes(path, "modification")
    if not mtime then return end
    local cached = self.cache[path]
    if cached and cached.mtime == mtime then return cached.state end
    local file = io.open(path, "r")
    if not file then return end
    local content = file:read("*a")
    file:close()
    local ok, state = pcall(json.decode, content)
    state = ok and checkState(state) or nil
    if not state then logger.warn("cloudsync: can't read", path) end
    self.cache[path] = { mtime = mtime, state = state }
    return state
end

--- This device's state for a book, if it has one.
function CloudSync:getOwn(id)
    return isId(id) and self:readState(self:getDir(id) .. "/" .. self.device .. ".json") or nil
end

--- The other devices' states for a book.
function CloudSync:getOthers(id)
    local states = {}
    local dir = isId(id) and self:getDir(id)
    if not dir or lfs.attributes(dir, "mode") ~= "directory" then return states end
    for name in lfs.dir(dir) do
        if name:match("%.json$") and name ~= self.device .. ".json" then
            local state = self:readState(dir .. "/" .. name)
            if state then table.insert(states, state) end
        end
    end
    return states
end

function CloudSync:getAll(id)
    local states = self:getOthers(id)
    table.insert(states, self:getOwn(id)) -- nothing if there's none
    return states
end

--- Writes this device's state for a book. `changes` replaces whole fields;
-- false removes one.
function CloudSync:writeOwn(id, changes)
    if not isId(id) or not self.mirror then return end
    local state = {}
    for key, value in pairs(self:getOwn(id) or {}) do state[key] = value end
    for key, value in pairs(changes) do
        if value == false then value = nil end
        state[key] = value
    end
    state.device = self.device
    state.name = self:getDeviceName()
    local out = {}
    for key, value in pairs(state) do out[key] = value end
    out.annotations = {}
    for _, annotation in ipairs(state.annotations or {}) do
        if type(annotation.ext) == "table" then
            local copy, ext = {}, {}
            for key, value in pairs(annotation) do copy[key] = value end
            for page, value in pairs(annotation.ext) do table.insert(ext, { page = page, value = value }) end
            copy.ext = ext
            annotation = copy
        end
        table.insert(out.annotations, annotation)
    end
    local ok, content = pcall(json.encode, out)
    if not ok then
        logger.err("cloudsync: can't write", id, content)
        return
    end
    local dir = self:getDir(id)
    util.makePath(dir)
    local path = dir .. "/" .. self.device .. ".json"
    local file = io.open(path .. ".new", "w")
    if not file then return end
    file:write(content)
    file:close()
    os.rename(path .. ".new", path)
    self.cache[path] = nil
    self.infos = nil
    ffi.C.ko_ios_cloud_push()
end

--- The status or rating of a book changed outside the reader.
function CloudSync:noteStatus(id, status, rating)
    if self:positionsOn() and isId(id) then
        self:writeOwn(id, { status = status ~= "new" and status or false, rating = rating or false, status_time = os.time() })
    end
end

--- The details or cover of a book were changed here, or changed back.
-- `props` are the ones that differ from the book's own, `cover` is a JPEG.
function CloudSync:noteDetails(id, props, cover, time)
    if not self:positionsOn() or not isId(id) then return end
    local details = { time = time or os.time(), props = {} }
    for _, key in ipairs(BookDetails.KEYS) do details.props[key] = props[key] end
    if cover and lfs.attributes(cover, "size") < 16 * 1024 * 1024 then
        local file = io.open(cover, "rb")
        if file then
            -- Named by what's in it, so that a file never changes.
            local name = "custom-" .. require("ffi/sha2").md5(file:read("*a")) .. ".jpg"
            file:close()
            local dir = self:getDir(id)
            util.makePath(dir)
            if not lfs.attributes(dir .. "/" .. name) then ffiUtil.copyFile(cover, dir .. "/" .. name) end
            details.cover = name
        end
    end
    self:writeOwn(id, { details = details })
end

--- Details changed on another device since this one's: { time, props, cover },
-- with the path of the cover. Nil when there are none, or the cover isn't here yet.
function CloudSync:getNewDetails(id)
    if not self:positionsOn() or not isId(id) then return end
    local newest = CloudMerge.newestDetails(self:getOthers(id))
    local own = self:getOwn(id)
    if not newest or own and own.details and own.details.time >= newest.details.time then return end
    local details = newest.details
    local cover = details.cover and self:getDir(id) .. "/" .. details.cover
    if cover and lfs.attributes(cover, "mode") ~= "file" then return end
    return { time = details.time, props = details.props, cover = cover }
end

--- This device has another's details now.
function CloudSync:tookDetails(id, details)
    self:writeOwn(id, { details = { time = details.time, props = details.props,
        cover = details.cover and details.cover:match("([^/]+)$") } })
end

--- A book was reset. Without this, it would take everything back from here.
function CloudSync:noteReset(id)
    if self:positionsOn() and isId(id) then
        self:writeOwn(id, CloudMerge.startOver(self:getAll(id), os.time(), os.date("%Y-%m-%d %H:%M:%S")))
    end
end

--- Writes what a book's settings say, for one read before sync was turned on.
function CloudSync:seed(id, path, opened)
    if not self:positionsOn() or not isId(id) then return end
    local own = self:getOwn(id)
    if own and (own.position or own.status_time) then return end
    local settings = require("docsettings"):open(path)
    local summary = settings:readSetting("summary") or {}
    local percent = number(settings:readSetting("percent_finished"), 1)
    local at = settings:readSetting("last_xpointer") or settings:readSetting("last_page")
    local changes = {}
    if at and percent and percent > 0 and opened then
        changes.position = { at = at, percent = percent, time = opened }
        changes.annotations = settings:readSetting("annotations")
    end
    if summary.status or summary.rating then
        changes.status = summary.status
        changes.rating = summary.rating
        changes.status_time = opened or os.time()
    end
    if next(changes) then self:writeOwn(id, changes) end
end

-- The library

--- What each book in Sync is: id -> { book, removed }.
function CloudSync:getInfos()
    if self.infos then return self.infos end
    local infos = {}
    for id in lfs.dir(self.mirror .. "/Sync") do
        if isId(id) then
            local states = self:getAll(id)
            local info = { removed = CloudMerge.removedTime(states) }
            for _, state in ipairs(states) do
                if state.book and (not info.book or self.files[state.book.file]) then info.book = state.book end
            end
            infos[id] = info
        end
    end
    self.infos = infos
    return infos
end

--- The name of a book's file in iCloud, if it's there.
function CloudSync:getCloudFile(id)
    local info = self:getInfos()[id]
    if info and info.book and self.files[info.book.file] then return info.book.file end
end

--- Where a book is: "cloud" (here too), "up", "down", "waiting" or nil.
function CloudSync:getPlace(id)
    if not id or not self:libraryOn() then return nil end
    if self.moving[id] then return self.moving[id] end
    if self.waiting[id] then return "waiting" end
    local name = self:getCloudFile(id)
    return name and (self.files[name].uploaded and "cloud" or "up") or nil
end

function CloudSync:getCover(id)
    local newest = CloudMerge.newestDetails(self:getAll(id))
    local custom = newest and newest.details.cover and self:getDir(id) .. "/" .. newest.details.cover
    if custom and lfs.attributes(custom, "mode") == "file" then return custom end
    local path = self:getDir(id) .. "/cover.jpg"
    return lfs.attributes(path, "mode") == "file" and path or nil
end

--- Books in iCloud that aren't on this device: a list of { id, file, book }.
function CloudSync:getElsewhere(local_ids)
    local books = {}
    if not self:libraryOn() then return books end
    local known = {}
    for id, info in pairs(self:getInfos()) do
        if info.book and self.files[info.book.file] then
            known[info.book.file] = true
            if not local_ids[id] then
                table.insert(books, { id = id, file = info.book.file, book = info.book })
            end
        end
    end
    -- Put there with the Files app.
    for name, file in pairs(self.files) do
        if not known[name] and DocumentRegistry:hasProvider(name) then
            table.insert(books, { id = "file:" .. name, file = name, book = { title = name:gsub("%.[^.]+$", ""), size = file.size } })
        end
    end
    return books
end

--- Copies a book from this device to iCloud, unless it's there or was deleted there.
-- `book` is what the other devices show until they have it.
function CloudSync:offer(id, path, book, cover)
    if not self:libraryOn() or not self.listed or not isId(id) then return end
    if self.moving[id] or self.waiting[id] or self:getCloudFile(id) then return end
    local info = self:getInfos()[id]
    if info and info.removed and info.removed >= (book.added or 0) then return end
    local name = path:match("([^/]+)$")
    if self.files[name] then
        if self.files[name].size == book.size then
            -- Another device is still telling us about it, or Files put it there.
            self:writeOwn(id, { book = book, removed = false })
            return
        end
        local stem, extension = name:match("^(.*)%.([^.]+)$")
        name = string.format("%s (%s).%s", stem or name, id:sub(1, 4), extension or "")
    end
    book.file = name
    self:writeOwn(id, { book = book, removed = false })
    if cover and not lfs.attributes(self:getDir(id) .. "/cover.jpg") then
        ffiUtil.copyFile(cover, self:getDir(id) .. "/cover.jpg")
    end
    self.moving[id] = "up"
    ffi.C.ko_ios_cloud_upload(id, path, name, G_reader_settings:nilOrTrue("cloud_wifi_only"))
end

--- Syncs with the account that's signed in now instead of the one before.
function CloudSync:useThisAccount()
    ffi.C.ko_ios_cloud_use_account()
end

--- Tries again what waited for Wi-Fi.
function CloudSync:retryWaiting()
    self.waiting = {}
    self.last_error = nil
    ffi.C.ko_ios_cloud_push()
end

function CloudSync:download(id, name, folder)
    -- The name comes from iCloud: only ever fetch books.
    if self.moving[id] or not DocumentRegistry:hasProvider(name) then return end
    self.moving[id] = "down"
    ffi.C.ko_ios_cloud_download(id, name, folder)
end

function CloudSync:deleteEverywhere(id)
    local name = self:getCloudFile(id)
    self:writeOwn(id, { removed = os.time() })
    if name then
        ffi.C.ko_ios_cloud_remove(name)
        self.files[name] = nil
    end
end

return CloudSync
