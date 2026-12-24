--[[--
What a backup may hold, and making sure that's all a restored one does.

KOReader's settings files are Lua code that it runs to read them. Those from a
backup are never run: they're read here as plain data and written out again.
--]]

local dump = require("dump")

-- More than any settings file needs.
local MAX_SIZE = 32 * 1024 * 1024
local MAX_DEPTH = 50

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
    if path:find("[%c\\;?]") or path:find("^/") or path:find("//", 1, true) then return end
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

-- Reading data

local ESCAPES = { a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v" }

--- Reads the plain values that KOReader writes, and nothing else: there's no
-- way in here to call anything.
local Parser = {}
Parser.__index = Parser

function Parser:fail(what) error({ backup = what .. " at " .. self.at }, 0) end

--- Moves past spaces and comments.
function Parser:skip()
    while true do
        self.at = self.text:find("[^%s]", self.at) or #self.text + 1
        if self.text:sub(self.at, self.at + 1) ~= "--" then return end
        local open = self.text:match("^%-%-%[(=*)%[", self.at)
        local _, last
        if open then
            _, last = self.text:find("]" .. open .. "]", self.at, true)
        else
            last = self.text:find("\n", self.at, true)
        end
        self.at = (last or #self.text) + 1
    end
end

--- Takes this pattern if it's next.
function Parser:take(pattern)
    self:skip()
    local found = self.text:match("^" .. pattern, self.at)
    if found then self.at = self.at + #found end
    return found
end

function Parser:string()
    local quote = self:take("[\"']")
    if not quote then return end
    local parts = {}
    while true do
        local stop = self.text:find("[\\\n" .. quote .. "]", self.at)
        if not stop then self:fail("open string") end
        table.insert(parts, self.text:sub(self.at, stop - 1))
        local char = self.text:sub(stop, stop)
        self.at = stop + 1
        if char == quote then return table.concat(parts) end
        if char == "\n" then self:fail("open string") end
        local digits = self.text:match("^%d%d?%d?", self.at)
        local hex = self.text:match("^x(%x%x)", self.at)
        if digits then
            if tonumber(digits) > 255 then self:fail("escape") end
            table.insert(parts, string.char(tonumber(digits)))
            self.at = self.at + #digits
        elseif hex then
            table.insert(parts, string.char(tonumber(hex, 16)))
            self.at = self.at + 3
        else
            local escaped = self.text:sub(self.at, self.at)
            if escaped == "" then self:fail("open string") end
            if escaped:find("%a") and not ESCAPES[escaped] then self:fail("escape") end
            table.insert(parts, ESCAPES[escaped] or escaped)
            self.at = self.at + 1
        end
    end
end

--- Returns whether there is a value, and the value, which can be nil.
function Parser:value(depth)
    if self:take("{") then return true, self:table(depth + 1) end
    local text = self:string()
    if text then return true, text end
    local number = self:take("%-?%.?%d[%w%.]*[%+%-]?%d*")
    if number then
        local value = tonumber(number)
        if not value then self:fail("number") end
        return true, value
    end
    local start = self.at
    local word = self:take("%-?[%a_][%w_]*")
    if word == "true" then return true, true end
    if word == "false" then return true, false end
    -- How dump() writes numbers that can't be read back.
    if word == "nil" or word == "inf" or word == "-inf" or word == "nan" or word == "-nan" then return true, nil end
    self.at = start
    return false
end

function Parser:table(depth)
    if depth > MAX_DEPTH then self:fail("too deep") end
    local result, index = {}, 1
    while not self:take("}") do
        local key
        if self:take("%[") then
            local found
            found, key = self:value(depth)
            if not found or key == nil or type(key) == "table" or not self:take("%]") or not self:take("=") then
                self:fail("key")
            end
        else
            local start = self.at
            key = self:take("[%a_][%w_]*")
            if key and not self:take("=") then
                key = nil
                self.at = start
            end
        end
        local found, value = self:value(depth)
        if not found then self:fail("value") end
        if key == nil then
            key = index
            index = index + 1
        end
        result[key] = value
        if not self:take("[,;]") then
            if not self:take("}") then self:fail("end of table") end
            break
        end
    end
    return result
end

--- The table a settings file holds, or nil if it's anything but data.
-- For a file in LuaData's format, which adds to its end, the second value is a
-- list of its entries instead: { name = "LookupHistoryEntry", data = {…} }.
function BackupFiles.readData(text)
    if #text > MAX_SIZE then return end
    local parser = setmetatable({ text = text, at = 1 }, Parser)
    local ok, data, entries = pcall(function()
        if parser:take("return%f[^%w_]") then
            if not parser:take("{") then parser:fail("table") end
            local result = parser:table(1)
            parser:take(";")
            parser:skip()
            if parser.at <= #text then parser:fail("more") end
            return result
        end
        local list = {}
        repeat
            local name = parser:take("%a%w*Entry%f[^%w_]")
            if not name or not parser:take("{") then parser:fail("entry") end
            table.insert(list, { name = name, data = parser:table(1) })
            parser:skip()
        until parser.at > #text
        return nil, list
    end)
    if ok then return data, entries end
end

function BackupFiles.writeData(data)
    return "return " .. dump(data, nil, true) .. "\n"
end

--- What to write for a file from a backup, or nil to leave it out.
-- `change(path, data)` can alter what a settings file holds.
function BackupFiles.clean(path, content, change)
    local kind = BackupFiles.getKind(path)
    if kind == "lua" then
        local data, entries = BackupFiles.readData(content)
        if entries then
            local lines = {}
            for i, entry in ipairs(entries) do lines[i] = entry.name .. dump(entry.data, nil, true) .. "\n" end
            return table.concat(lines)
        end
        if not data then return end
        if change then change(path, data) end
        return BackupFiles.writeData(data)
    elseif kind == "sqlite" then
        return content:sub(1, 16) == "SQLite format 3\0" and content or nil
    end
    return kind and content
end

return BackupFiles
