--[[--
What a backup may hold, and making sure that's all a restored one does.

KOReader's settings files are Lua code that it runs to read them, so a file from
a backup is only used once it has been read in a sandbox and written out again
as plain data.
--]]

local dump = require("dump")

-- More than any settings file needs. Stops one that never ends.
local MAX_INSTRUCTIONS = 2e8

local BackupFiles = {}

local TOP_FILES = {
    ["settings.reader.lua"] = "lua",
    ["defaults.custom.lua"] = "lua",
    ["history.lua"] = "lua",
    ["settings/statistics.sqlite3"] = "sqlite",
    ["settings/vocabulary_builder.sqlite3"] = "sqlite",
}
local COVERS = { jpg = true, jpeg = true, png = true, webp = true, gif = true, bmp = true, svg = true }

--- What kind of file this path inside the data folder is, or nil if it doesn't
-- belong in a backup.
function BackupFiles.getKind(path)
    if path:find("[%c\\]") or path:find("^/") or path:find("//", 1, true) then return end
    for part in path:gmatch("[^/]+") do
        if part:sub(1, 1) == "." then return end -- hidden, or ..
    end
    if TOP_FILES[path] then return TOP_FILES[path] end
    local top = path:match("^([^/]+)/")
    if top == "plugins" or top == "scripts" or top == "cache" or top == "Inbox" then return end
    if path:find("^settings/[^/]+%.lua$") then return "lua" end
    if path:find("^styletweaks/.+%.css$") then return "css" end
    local name = path:match("%.sdr/([^/]+)$")
    if not name then return end
    if name:find("%.lua$") then return "lua" end
    if name:find("^cover%.") and COVERS[name:match("%.(%w+)$"):lower()] then return "image" end
end

local function isData(value, depth)
    local kind = type(value)
    if kind == "table" then
        if depth > 50 then return false end
        for k, v in pairs(value) do
            if type(k) == "table" or not isData(k, depth + 1) or not isData(v, depth + 1) then return false end
        end
        return true
    end
    return kind == "string" or kind == "number" or kind == "boolean"
end

--- The table a settings file holds, or nil if it's anything but data.
function BackupFiles.readData(text)
    if text:byte(1) == 27 then return end -- compiled
    local chunk = loadstring(text, "=backup")
    if not chunk then return end
    setfenv(chunk, {})
    if jit then jit.off(chunk, true) end -- or the hook isn't called
    local ok, data = pcall(function()
        debug.sethook(function() error("too long") end, "", MAX_INSTRUCTIONS)
        return chunk()
    end)
    debug.sethook()
    if ok and type(data) == "table" and isData(data, 0) then return data end
end

function BackupFiles.writeData(data)
    return "return " .. dump(data, nil, true) .. "\n"
end

--- What to write for a file from a backup, or nil to leave it out.
-- `change(path, data)` can alter what a settings file holds.
function BackupFiles.clean(path, content, change)
    local kind = BackupFiles.getKind(path)
    if kind == "lua" then
        local data = BackupFiles.readData(content)
        if not data then return end
        if change then change(path, data) end
        return BackupFiles.writeData(data)
    elseif kind == "sqlite" then
        return content:sub(1, 16) == "SQLite format 3\0" and content or nil
    end
    return kind and content
end

return BackupFiles
