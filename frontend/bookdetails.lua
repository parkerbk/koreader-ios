--[[--
A book's details as the user edits them, against what the book itself says.
Only differences are kept, the way KOReader's custom metadata does.
]]

local util = require("util")

local BookDetails = {
    KEYS = { "title", "authors", "series", "series_index", "keywords", "description" },
}

--- As shown in the form: plain text, one author or genre on each line.
function BookDetails.plain(key, value)
    if value == nil then return "" end
    if key == "description" then value = util.htmlToPlainTextIfHtml(value) end
    if type(value) == "number" then value = string.format("%.6g", value) end
    return (util.trim(util.fixUtf8(tostring(value), "�")))
end

local function normalize(key, text)
    text = util.trim(text)
    if key == "series_index" then
        local number = tonumber((text:gsub(",", ".")))
        if not number or number ~= number or number < 0 or number > 1e6 then return end
        return number
    elseif key == "authors" or key == "keywords" then
        local lines = {}
        for line in text:gmatch("[^\r\n]+") do
            line = util.trim(line)
            if line ~= "" then table.insert(lines, line) end
        end
        text = table.concat(lines, "\n")
    elseif key == "title" or key == "series" then
        text = text:gsub("%s*[\r\n]+%s*", " ")
    end
    return text ~= "" and text or nil
end

--- What to keep: the values that aren't empty and aren't what the book says.
function BookDetails.getCustom(original, values)
    local custom = {}
    for _, key in ipairs(BookDetails.KEYS) do
        local value = type(values[key]) == "string" and normalize(key, values[key]) or nil
        if value and BookDetails.plain(key, value) ~= BookDetails.plain(key, original[key]) then
            custom[key] = value
        end
    end
    return custom
end

return BookDetails
