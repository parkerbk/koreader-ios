--[[--
Backup and restore: settings, highlights and statistics in one file (iOS only,
see platform/ios/BackupScreen.swift).

A restore is only unpacked here. The files in use can't be changed under a
running KOReader, so ios_loader.m puts them in place at the next start.
--]]

local Archiver = require("ffi/archiver")
local BackupFiles = require("backupfiles")
local DataStorage = require("datastorage")
local Event = require("ui/event")
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local json = require("json")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local MANIFEST = "KOReader backup.json"
local VERSION = 1
local MAX_FILE = 256 * 1024 * 1024
local MAX_TOTAL = 1024 * 1024 * 1024
-- Not taken from a backup. What makes this device itself (two with one id would
-- overwrite each other in iCloud), and where KOReader looks for code to run.
local OWN_SETTINGS = { "extra_plugin_paths", "device_id", "cloud_device_name", "cloud_positions", "cloud_library", "cloud_wifi_only" }

local NativeBackup = {}

local function dataDir() return DataStorage:getFullDataDir() end

--- Every file under the data folder that goes in a backup.
local function findFiles()
    local root, files = dataDir(), {}
    local function walk(folder)
        for name in lfs.dir(root .. "/" .. folder) do
            if name:sub(1, 1) ~= "." then
                local path = folder == "" and name or folder .. "/" .. name
                local mode = lfs.symlinkattributes(root .. "/" .. path, "mode")
                if mode == "directory" then
                    walk(path)
                elseif mode == "file" and BackupFiles.getKind(path) then
                    table.insert(files, path)
                end
            end
        end
    end
    walk("")
    table.sort(files)
    return files
end

--- Writes a backup. Returns true, or nil and what went wrong.
function NativeBackup.write(destination)
    UIManager:broadcastEvent(Event:new("FlushSettings"))
    G_reader_settings:flush()
    local writer = Archiver.Writer:new{}
    if not writer:open(destination, "zip") then return nil, writer.err end
    writer:setZipCompression("deflate")
    local books = 0
    local files = findFiles()
    for _, path in ipairs(files) do
        if path:find("%.sdr/metadata%.[^/]*%.lua$") then books = books + 1 end
    end
    local ok = writer:addFileFromMemory(MANIFEST, json.encode{
        app = "KOReader",
        version = VERSION,
        created = os.time(),
        device = require("cloudsync"):getDeviceName(),
        books = books,
    })
    for _, path in ipairs(files) do
        if not ok then break end
        local content = util.readFromFile(dataDir() .. "/" .. path, "rb")
        -- One that has just gone is no reason to stop.
        if content then
            ok = writer:addFileFromMemory(path, content, lfs.attributes(dataDir() .. "/" .. path, "modification"))
        end
    end
    local err = writer.err
    writer:close()
    if not ok then
        os.remove(destination)
        return nil, err or "?"
    end
    return true
end

--- The manifest of a backup, or nil if it isn't one.
local function readManifest(reader)
    for entry in reader:iterate() do
        if entry.path == MANIFEST and entry.mode == "file" and entry.size < 65536 then
            local ok, manifest = pcall(json.decode, reader:extractToMemory(entry.index) or "")
            if ok and type(manifest) == "table" and manifest.app == "KOReader" and tonumber(manifest.version) then
                return manifest
            end
            return
        end
    end
end

function NativeBackup.inspect(path)
    local reader = Archiver.Reader:new()
    if not reader:open(path) then return end
    local manifest = readManifest(reader)
    reader:close()
    if not manifest then return nil, "not_backup" end
    if manifest.version > VERSION then return nil, "too_new" end
    return {
        created = tonumber(manifest.created) or 0,
        device = type(manifest.device) == "string" and manifest.device or nil,
        books = tonumber(manifest.books) or 0,
    }
end

--- Unpacks a backup for the next start.
function NativeBackup.stage(path)
    local staging = dataDir() .. "/.restore"
    if lfs.attributes(staging, "mode") then ffiUtil.purgeDir(staging) end
    local reader = Archiver.Reader:new()
    if not reader:open(path) then return nil, reader.err end
    local function keepOwn(name, data)
        if name ~= "settings.reader.lua" then return end
        for _, key in ipairs(OWN_SETTINGS) do data[key] = G_reader_settings:readSetting(key) end
    end
    local count, total, err = 0, 0, nil
    for entry in reader:iterate() do
        local name = entry.path
        if entry.mode == "file" and BackupFiles.getKind(name) then
            local size = tonumber(entry.size)
            total = total + size
            if size > MAX_FILE or total > MAX_TOTAL then
                err = "too big"
                break
            end
            local content = size > 0 and reader:extractToMemory(entry.index)
            local clean = content and BackupFiles.clean(name, content, keepOwn)
            if clean then
                local target = staging .. "/files/" .. name
                local ok
                ok, err = util.makePath(ffiUtil.dirname(target))
                if ok then ok, err = util.writeToFile(clean, target) end
                if not ok then break end
                err = nil
                count = count + 1
            else
                logger.warn("backup: left out", name)
            end
        end
    end
    err = err or reader.err
    reader:close()
    if not err and count == 0 then err = "empty" end
    -- The loader only acts on a finished one.
    if not err then
        local ok
        ok, err = util.writeToFile("1", staging .. "/ready")
        if ok then return true end
    end
    ffiUtil.purgeDir(staging)
    return nil, tostring(err)
end

function NativeBackup:show()
    local screen
    local state = {}
    local folder = DataStorage:getDataDir() .. "/cache/backup"
    local chosen
    local picked = 0

    local events = {}
    function events.create()
        -- Only the last one is kept here: it has been shared by the time another is made.
        if lfs.attributes(folder, "mode") then ffiUtil.purgeDir(folder) end
        util.makePath(folder)
        local path = ffiUtil.realpath(folder) .. "/KOReader Backup " .. os.date("%Y-%m-%d") .. ".zip"
        local ok, err = self.write(path)
        state = ok and { file = path, made = (state.made or 0) + 1 } or { error = "write", reason = err }
    end
    function events.choose(values)
        local info, err = self.inspect(values.path)
        chosen = info and values.path
        if info then
            -- So that picking the same file again asks again.
            picked = picked + 1
            info.pick = picked
        end
        state = info and { found = info } or { error = err or "not_backup" }
    end
    function events.cancel()
        chosen, state = nil, {}
    end
    function events.restore()
        if not chosen then return end
        -- A way back.
        local backups = dataDir() .. "/Backups"
        util.makePath(backups)
        local ok, err = self.write(backups .. "/Before Restore " .. os.date("%Y-%m-%d %H.%M") .. ".zip")
        if ok then ok, err = self.stage(chosen) end
        chosen = nil
        state = ok and { restored = true } or { error = "restore", reason = err }
    end
    function events.quit()
        screen:close()
        UIManager:quit(0)
    end

    screen = NativeScreen:new{
        name = "nativebackup",
        screen = "backup",
        over_cover = true,
        snapshot = function() return { state = state } end,
        on_event = function(event, values)
            if events[event] then
                events[event](values)
                screen:updateSoon()
            end
        end,
    }
    UIManager:show(screen)
end

return NativeBackup
