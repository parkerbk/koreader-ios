--[[--
Tells the Hardcover part of the app how far a book is (platform/ios/Hardcover.swift),
which passes it on if the user has linked the book.
--]]

local ffi = require("ffi")

ffi.cdef[[void ko_ios_hardcover_note(const char *id, const char *status, double percent, int rating);]]

local Hardcover = {}

--- @param settings the book's DocSettings
-- @string id its partial MD5
-- @number percent where it is, if that's newer than in the settings
function Hardcover.note(settings, id, percent)
    if type(id) ~= "string" then return end
    local summary = settings:readSetting("summary") or {}
    percent = tonumber(percent or settings:readSetting("percent_finished"))
    local status = summary.status or percent and "reading" or "new"
    ffi.C.ko_ios_hardcover_note(id, status, percent or 0, tonumber(summary.rating) or 0)
end

--- The ISBN among a book's identifiers, without hyphens.
function Hardcover.getISBN(identifiers)
    if type(identifiers) ~= "string" then return end
    local short
    for number in identifiers:gmatch("[%dXx%-]+") do
        number = number:gsub("%-", ""):upper()
        if number:match("^97[89]%d%d%d%d%d%d%d%d%d%d$") then return number end
        if number:match("^%d%d%d%d%d%d%d%d%d[%dX]$") then short = short or number end
    end
    return short
end

return Hardcover
