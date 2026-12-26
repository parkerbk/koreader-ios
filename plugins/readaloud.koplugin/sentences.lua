--[[--
What ends a sentence, for the sources of read aloud.
--]]

local Sentences = {
    MAX_WORDS = 80, -- in one sentence
}

-- Words whose period doesn't end the sentence.
local ABBREVIATIONS = {}
for word in ("mr mrs ms dr prof st sr jr vs etc inc ltd no fig e.g i.e"):gmatch("%S+") do
    ABBREVIATIONS[word] = true
end

--- Whether a word, without its period, is one that's written with a period.
function Sentences.isAbbreviation(word)
    word = word:lower()
    return ABBREVIATIONS[word] or #word == 1
end

--- Whether a word is the last of a sentence, by the marks at its end.
function Sentences.isLast(word)
    for _, mark in ipairs({ "”", "’", "»" }) do word = word:gsub(mark, "\"") end
    word = word:gsub("[\"')%]]+$", "")
    if word:find("[!?]$") or word:find("…$") then return true end
    if word:sub(-1) ~= "." then return false end
    return not Sentences.isAbbreviation(word:sub(1, -2):gsub("^[%p\128-\191\226]+", ""))
end

return Sentences
