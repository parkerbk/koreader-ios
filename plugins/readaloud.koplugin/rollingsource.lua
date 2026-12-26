--[[--
Where read aloud gets the text of a reflowable book, by xpointer.

A source walks the book from its `cursor`, which is nil at the end. A place is
whatever it uses to say where something is; only the source looks inside one.
--]]

local Event = require("ui/event")
local Sentences = require("sentences")
local SpokenWords = require("spokenwords")
local _ = require("gettext")

local RollingSource = {}
RollingSource.__index = RollingSource

function RollingSource:new(o)
    return setmetatable(o, self)
end

function RollingSource:start(from)
    self.cursor = from or self.ui.document:getXPointer()
end

function RollingSource:fromSelection(selected)
    local is_ordered = self.ui.document:compareXPointers(selected.pos0, selected.pos1) ~= -1
    return is_ordered and selected.pos0 or selected.pos1
end

function RollingSource:toString(place) return place end
function RollingSource:fromString(place) return place end

function RollingSource:getNoTextMessage()
    return _("There's no text to read from here.")
end

--- Whether a gap between two words ends a sentence.
function RollingSource:endsSentence(gap, word_start, word_end, next_word)
    if gap:find("\n", 1, true) or SpokenWords.getBlock(word_end) ~= SpokenWords.getBlock(next_word) then
        return true
    end
    -- The space matters: it tells the end of a sentence from "3.14".
    if not gap:find("[.!?][\"')%]]*%s") and not gap:find("[.!?…][”’»]*%s") and not gap:find("…%s") then
        return false
    end
    if gap:sub(1, 1) == "." then
        return not Sentences.isAbbreviation(self.ui.document:getTextFromXPointers(word_start, word_end, false) or "")
    end
    return true
end

--- Reads one sentence from the cursor.
-- Returns its text and start and end, or nil at the end of the book.
function RollingSource:nextSentence()
    local document = self.ui.document
    local sentence_start = self.cursor
    local word_start = sentence_start
    local sentence_end
    for _i = 1, Sentences.MAX_WORDS do
        local word_end = document:getNextVisibleWordEnd(word_start)
        if not word_end then
            break
        end
        sentence_end = word_end
        local next_word = document:getNextVisibleWordStart(word_end)
        if not next_word then
            self.cursor = nil
            break
        end
        self.cursor = next_word
        -- Past the next word's first letter, or a paragraph break doesn't show.
        local gap = document:getTextFromXPointers(word_end, document:getNextVisibleChar(next_word), false) or ""
        if self:endsSentence(gap, word_start, word_end, next_word) then
            break
        end
        word_start = next_word
    end
    if not sentence_end then
        self.cursor = nil
        return
    end
    local text = document:getTextFromXPointers(sentence_start, self.cursor or sentence_end, false) or ""
    return text, sentence_start, sentence_end
end

function RollingSource:getBoxes(from, to)
    return self.ui.document:getScreenBoxesFromPositions(from, to, true)
end

function RollingSource:isOnPage(place)
    return self.ui.document:isXPointerInCurrentPage(place)
end

function RollingSource:goTo(place)
    self.ui:handleEvent(Event:new("GotoXPointer", place))
end

--- The words of a sentence: where they are, and their texts.
function RollingSource:getWords(from, to)
    local document = self.ui.document
    local places, texts = {}, {}
    local word_start = from
    for _i = 1, Sentences.MAX_WORDS do
        local word_end = word_start and document:getNextVisibleWordEnd(word_start)
        if not word_end then break end
        table.insert(places, { from = word_start, to = word_end })
        table.insert(texts, document:getTextFromXPointers(word_start, word_end, false) or "")
        if document:compareXPointers(word_end, to) ~= 1 then break end
        word_start = document:getNextVisibleWordStart(word_end)
    end
    return places, texts
end

return RollingSource
