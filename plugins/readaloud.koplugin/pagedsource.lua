--[[--
Where read aloud gets the text of a PDF or DjVu: a place is a page and the number
of a word on it. See @{rollingsource} for what a source does.
--]]

local Event = require("ui/event")
local Geom = require("ui/geometry")
local PagedText = require("pagedtext")
local Sentences = require("sentences")
local _ = require("gettext")

-- After this many pages without text, take it that no more is coming.
local MAX_EMPTY_PAGES = 20
local MARGIN = 12 -- above a line that's gone to, in the page's own units

local PagedSource = {}
PagedSource.__index = PagedSource

function PagedSource:new(o)
    o = setmetatable(o, self)
    o.text = PagedText:new{ document = o.ui.document }
    return o
end

--- The first word from a place on, over to later pages if there's none left.
function PagedSource:settle(page, index)
    local last = math.min(self.ui.document:getPageCount(), page + MAX_EMPTY_PAGES)
    while page <= last do
        if index <= #self.text:getWords(page) then return { page = page, index = index } end
        page, index = page + 1, 1
    end
end

function PagedSource:start(from)
    self.cursor = from or self:getTop()
end

--- The first word on the screen.
function PagedSource:getTop()
    local pages = self.ui.view:getCurrentPageList()
    for _i, page in ipairs(pages) do
        for index in ipairs(self.text:getWords(page)) do
            local place = { page = page, index = index }
            if self:isOnPage(place) then return place end
        end
    end
    local page = pages[#pages]
    return page and self:settle(page + 1, 1)
end

function PagedSource:fromSelection(selected)
    local pos = selected.pos0
    if self.ui.document:comparePositions(selected.pos0, selected.pos1) == -1 then pos = selected.pos1 end
    return { page = pos.page, index = self.text:getWordAt(pos.page, pos) or 1 }
end

function PagedSource:toString(place)
    return string.format("%d:%d", place.page, place.index)
end

function PagedSource:fromString(position)
    local page, index = position:match("^(%d+):(%d+)$")
    page, index = tonumber(page), tonumber(index)
    if page and page <= self.ui.document:getPageCount() then return { page = page, index = index } end
end

function PagedSource:getNoTextMessage()
    return _("There's no text to read from here. If the pages are scans, the file has only pictures of them.")
end

function PagedSource:nextSentence()
    local from = self:settle(self.cursor.page, self.cursor.index)
    if not from then
        self.cursor = nil
        return
    end
    local parts, to = {}, nil
    local place = from
    for _i = 1, Sentences.MAX_WORDS do
        local word = self.text:getWords(place.page)[place.index]
        to = place
        place = self:settle(place.page, place.index + 1)
        local following = place and self.text:getWords(place.page)[place.index]
        table.insert(parts, word.text)
        if not following or following.starts or Sentences.isLast(word.text) then break end
        if not word.is_split then table.insert(parts, " ") end
    end
    self.cursor = place
    return table.concat(parts), from, to
end

--- Calls `func` with each page a stretch is on and its first and last word there.
function PagedSource:eachPage(from, to, func)
    for page = from.page, to.page do
        local first = page == from.page and from.index or 1
        local last = page == to.page and to.index or #self.text:getWords(page)
        if first <= last then func(page, first, last) end
    end
end

local function center(page, word)
    return { page = page, x = word.box.x + word.box.w / 2, y = word.box.y + word.box.h / 2 }
end

function PagedSource:isReflowed()
    return self.ui.document.configurable.text_wrap == 1
end

--- The boxes of a stretch on a page, one for each line.
function PagedSource:getPageBoxes(page, first, last)
    local words = self.text:getWords(page)
    if self:isReflowed() then
        return self.ui.document:getPageBoxesFromPositions(page, center(page, words[first]), center(page, words[last])) or {}
    end
    local boxes, line = {}, nil
    for index = first, last do
        local word = words[index]
        if word.line == line then
            boxes[#boxes].w = word.box.x + word.box.w - boxes[#boxes].x
        else
            table.insert(boxes, Geom:new{ x = word.box.x, y = word.box.y, w = word.box.w, h = word.box.h })
            line = word.line
        end
    end
    return boxes
end

function PagedSource:getBoxes(from, to)
    local visible = {}
    for _i, page in ipairs(self.ui.view:getCurrentPageList()) do visible[page] = true end
    local boxes = {}
    self:eachPage(from, to, function(page, first, last)
        if not visible[page] then return end
        for _i, box in ipairs(self:getPageBoxes(page, first, last)) do
            local rect = self.ui.view:pageToScreenTransform(page, box)
            if rect then table.insert(boxes, rect) end
        end
    end)
    return boxes
end

--- Whether a word is on the screen, and not just the page it's on.
function PagedSource:isOnPage(place)
    local box = self:getBoxes(place, place)[1]
    local size = self.ui.view.dimen
    return box ~= nil and box.y >= 0 and box.y + box.h <= size.h
end

function PagedSource:goTo(place)
    local words = self.text:getWords(place.page)
    local word = words[place.index]
    local pos
    if word then
        local box = self:getPageBoxes(place.page, place.index, place.index)[1]
        -- To the start of its line, so that a page that's zoomed in stays put.
        for index = place.index, 1, -1 do
            if words[index].line ~= word.line then break end
            if box and not self:isReflowed() then box.x = words[index].box.x end
        end
        pos = box and { x = self:isReflowed() and 0 or math.max(0, box.x - MARGIN), y = math.max(0, box.y - MARGIN) }
    end
    self.ui:handleEvent(Event:new("GotoPage", place.page, pos))
end

function PagedSource:getWords(from, to)
    local places, texts = {}, {}
    self:eachPage(from, to, function(page, first, last)
        for index = first, last do
            local place = { page = page, index = index }
            table.insert(places, { from = place, to = place })
            table.insert(texts, self.text:getWords(page)[index].text)
        end
    end)
    return places, texts
end

return PagedSource
