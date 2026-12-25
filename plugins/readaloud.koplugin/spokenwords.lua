--[[--
What the voice is given to say, and which words of the page that is.

The voice reports where it is as a range in the text it was given, counted in
UTF-16 units. That text isn't quite the book's (see @{clean}), so the words of
the page are looked up in it, in order.
--]]

local SpokenWords = {}

-- Marks that voices can say by name, especially alone at the end of a sentence.
local SILENT_MARKS = { "“", "”", "„", "‟", "«", "»", "‹", "›", "\"", "‘", "*", "_", "#", "~", "|", "➔", "→" }
local PAUSE_MARKS = { "—", "–" }

-- How far past the last word found the next may start, in bytes: punctuation
-- and spaces. Further on, it's another word that happens to be the same.
local MAX_GAP = 16

--- Leaves only what should be heard. A right single quote stays as an
-- apostrophe, which it is far more often than not.
function SpokenWords.clean(text)
    for _i, mark in ipairs(SILENT_MARKS) do
        text = text:gsub(mark:gsub("%p", "%%%0"), " ")
    end
    for _i, mark in ipairs(PAUSE_MARKS) do
        text = text:gsub(mark, ", ")
    end
    text = text:gsub("’%s", " "):gsub("’$", ""):gsub("’", "'")
    return (text:gsub("%s+", " "))
end

-- Elements that start on a line of their own.
local BLOCKS = {}
for name in ([[address article aside blockquote body caption center dd div dl dt figcaption figure footer form
        h1 h2 h3 h4 h5 h6 header hr li main nav ol p pre section subtitle table td th title tr ul v]]):gmatch("%S+") do
    BLOCKS[name] = true
end

--- The paragraph, heading or the like that an xpointer is in, as the start of
-- its path. The book's text has no sign of where one ends and the next begins.
function SpokenWords.getBlock(xpointer)
    local block_end = 0
    for name, component_end in xpointer:gmatch("/([%w_:%-]+)[^/]*()") do
        if BLOCKS[name:lower()] then block_end = component_end - 1 end
    end
    return xpointer:sub(1, block_end)
end

--- How many UTF-16 units a piece of UTF-8 takes.
local function utf16Length(text)
    local length = 0
    for i = 1, #text do
        local byte = text:byte(i)
        if byte >= 0xF0 then
            length = length + 2
        elseif byte < 0x80 or byte >= 0xC0 then
            length = length + 1
        end
    end
    return length
end

--- Finds the words of the page in the text the voice has.
-- @string text what the voice was given
-- @tparam {string,...} words the page's words, in order
-- @treturn table for each word found, its number and its range in UTF-16 units:
-- `{ word = 1, from = 0, to = 5 }`, `to` being the first unit after it
function SpokenWords.locate(text, words)
    local found = {}
    local pos, units = 1, 0 -- where the last word found ended, in bytes and units
    local missed = 0
    for i, word in ipairs(words) do
        word = SpokenWords.clean(word):match("^%s*(.-)%s*$")
        if word ~= "" then
            local first, last = text:find(word, pos, true)
            if first and first - pos <= MAX_GAP + missed then
                local from = units + utf16Length(text:sub(pos, first - 1))
                local to = from + utf16Length(word)
                table.insert(found, { word = i, from = from, to = to })
                pos, units, missed = last + 1, to, 0
            else
                missed = missed + #word + MAX_GAP
            end
        end
    end
    return found
end

--- The first and last word of a range the voice reports, or nil if it has none.
function SpokenWords.at(found, location, length)
    local first, last
    for _i, place in ipairs(found) do
        if place.from >= location + length then break end
        if place.to > location then
            first = first or place.word
            last = place.word
        end
    end
    return first, last
end

return SpokenWords
