--[[--
The text of a PDF or DjVu as someone would read it: words in order, without the
running headers and page numbers, with hyphenated words put back together and
paragraphs told apart. Only the text that's in the file: scanned pages without
any have none here.

    local paged_text = PagedText:new{ document = document }
    for _, word in ipairs(paged_text:getWords(12)) do print(word.text) end
    local passages = paged_text:find("Juliet", 12)
--]]

local PagedText = {}
PagedText.__index = PagedText

local WORD_PAGES = 8 -- how many pages' words to keep; their text is all kept
local EDGE_LINES = 2 -- how many lines at the top and at the bottom can be a header
local CONTEXT_BYTES = 1000
local STEP_S = 0.05 -- how long to work before letting the app go on
local NEIGHBORS = { -2, -1, 1, 2 }

local SOFT_HYPHEN = "\194\173"

function PagedText:new(o)
    o = setmetatable(o or {}, self)
    o.words = {}
    o.word_pages = {}
    o.texts = {}
    o.edges = {}
    return o
end

local function getLines(self, page)
    local lines = {}
    if not self.document.getPageTextBoxes then return lines end
    for _, line in ipairs(self.document:getPageTextBoxes(page) or {}) do
        if #line > 0 and line.x0 and line.y0 then table.insert(lines, line) end
    end
    return lines
end

local function lineText(line)
    local words = {}
    for i, box in ipairs(line) do words[i] = box.word or "" end
    return table.concat(words, " ")
end

--- What a header has in common with the next page's: all but the numbers.
local function headerKey(text)
    text = text:lower():gsub("%d+", ""):gsub("[%s%p]+", " "):match("^%s*(.-)%s*$")
    -- Roman numerals, of a preface.
    if text:find("^[ivxlc]+$") then text = "" end
    return text
end

--- The lines nearest the top and the bottom of a page.
local function getEdges(self, page, lines)
    if self.edges[page] then return self.edges[page] end
    lines = lines or getLines(self, page)
    local by_height = {}
    for i, line in ipairs(lines) do by_height[i] = line end
    table.sort(by_height, function(a, b)
        if a.y0 ~= b.y0 then return a.y0 < b.y0 end
        return a.x0 < b.x0
    end)
    local edges = {}
    for i, line in ipairs(by_height) do
        if i <= EDGE_LINES or i > #by_height - EDGE_LINES then
            table.insert(edges, { y = line.y0, h = line.y1 - line.y0, key = headerKey(lineText(line)) })
        end
    end
    self.edges[page] = edges
    return edges
end

--- Whether a line is a page number, or at the same place on a page nearby.
local function isHeader(self, page, line)
    local key
    for _, edge in ipairs(getEdges(self, page)) do
        if edge.y == line.y0 then
            key = headerKey(lineText(line))
            break
        end
    end
    if not key then return false end
    if key == "" then return lineText(line):find("%w") ~= nil end
    local count = self.document:getPageCount()
    for _, offset in ipairs(NEIGHBORS) do
        local other = page + offset
        if other >= 1 and other <= count then
            for _, edge in ipairs(getEdges(self, other)) do
                if edge.key == key and math.abs(edge.y - line.y0) < 1.5 * (line.y1 - line.y0) then return true end
            end
        end
    end
    return false
end

local function overlap(a, b)
    return math.min(a.x1, b.x1) - math.max(a.x0, b.x0) > 0
end

--- The usual distance from one line to the next.
local function getPitch(lines)
    local distances = {}
    for i = 2, #lines do
        local distance = lines[i].y0 - lines[i - 1].y0
        if distance > 0 and overlap(lines[i], lines[i - 1]) then table.insert(distances, distance) end
    end
    table.sort(distances)
    return distances[math.ceil(#distances / 2)]
end

local function getColumnEnd(lines, line)
    local right = line.x1
    for _, other in ipairs(lines) do
        if overlap(other, line) and other.x0 < line.x0 + (line.y1 - line.y0) * 4 then right = math.max(right, other.x1) end
    end
    return right
end

--- Whether a paragraph starts with a line, going by the one before it. The
-- first line of a column or page may well continue the last.
local function startsParagraph(lines, i, pitch)
    local line, previous = lines[i], lines[i - 1]
    if not previous or line.y0 <= previous.y0 or not overlap(line, previous) then return false end
    local height, last_height = line.y1 - line.y0, previous.y1 - previous.y0
    if math.abs(height - last_height) > 0.2 * math.max(height, last_height) then return true end
    if pitch and line.y0 - previous.y0 > 1.3 * pitch then return true end
    local following = lines[i + 1]
    if line.x0 - previous.x0 > 0.8 * height
            and (not following or following.y0 <= line.y0 or line.x0 - following.x0 > 0.8 * height) then
        return true
    end
    -- A line that stops short, and then a capital.
    local right = getColumnEnd(lines, previous)
    return previous.x1 < right - 0.25 * (right - previous.x0)
        and (line[1].word or ""):find("^[%p\128-\191\226]*%u") ~= nil
end

--- The words of a page, in reading order: `text`, `box`, `line` (a number to tell
-- lines apart), `starts` for the first of a paragraph, and `is_split` for the
-- first half of a hyphenated word, without its hyphen.
function PagedText:getWords(page)
    if self.words[page] then return self.words[page] end
    local all = getLines(self, page)
    getEdges(self, page, all)
    local lines = {}
    for _, line in ipairs(all) do
        if not isHeader(self, page, line) then table.insert(lines, line) end
    end
    local pitch = getPitch(lines)
    local words = {}
    for i, line in ipairs(lines) do
        local starts = startsParagraph(lines, i, pitch)
        for _, box in ipairs(line) do
            local text = (box.word or ""):gsub("%s+", "")
            if text ~= "" then
                table.insert(words, {
                    text = text,
                    line = i,
                    starts = starts or nil,
                    box = { x = box.x0, y = line.y0, w = box.x1 - box.x0, h = line.y1 - line.y0 },
                })
                starts = false
            end
        end
    end
    for i, word in ipairs(words) do
        local following = words[i + 1]
        -- Ends a line with a hyphen, and the next one goes on in lower case.
        local stem = word.text:match("^(.*%a)%-$") or word.text:match("^(.+)" .. SOFT_HYPHEN .. "$")
        if stem and (not following or (following.line ~= word.line and not following.starts
                and following.text:find("^%l"))) then
            if following then
                word.text, word.is_split = stem, true
            end
        end
    end
    self.words[page] = words
    table.insert(self.word_pages, page)
    if #self.word_pages > WORD_PAGES then self.words[table.remove(self.word_pages, 1)] = nil end
    return words
end

--- Puts words together again, from `from` to `to`.
function PagedText.join(words, from, to)
    local parts = {}
    for i = from or 1, to or #words do
        local word = words[i]
        if i > (from or 1) and not words[i - 1].is_split then table.insert(parts, word.starts and "\n" or " ") end
        table.insert(parts, word.text)
    end
    return table.concat(parts)
end

--- A page's text, with a line for each paragraph.
function PagedText:getText(page)
    if not self.texts[page] then self.texts[page] = PagedText.join(self:getWords(page)) end
    return self.texts[page]
end

--- The text of several pages.
function PagedText:getTextOfPages(from, to)
    local parts = {}
    for page = from, to do
        local text = self:getText(page)
        if text ~= "" then table.insert(parts, text) end
    end
    return table.concat(parts, "\n")
end

--- Gets the text of all pages up to `last_page` ready, a little at a time, and
-- then calls `callback`. Returns a function that stops it, or nil if it was all
-- there or quick enough.
function PagedText:prepare(last_page, schedule, now, callback)
    local page, is_stopped = 1, false
    local function step()
        if is_stopped then return end
        local start = now()
        while page <= last_page do
            self:getText(page)
            page = page + 1
            if now() - start > STEP_S then
                schedule(step)
                return true
            end
        end
        callback()
    end
    if step() then return function() is_stopped = true end end
end

--- The text around a place, as far as `count` words go.
local function takeWords(text, count, from_end)
    if from_end then
        local pos = #text + 1
        for _ = 1, count do
            local start = text:sub(1, pos - 1):find("%S+%s*$")
            if not start then break end
            pos = start
        end
        return text:sub(pos)
    end
    local pos = 0
    for _ = 1, count do
        local _, last = text:find("^%s*%S+", pos + 1)
        if not last then break end
        pos = last
    end
    return text:sub(1, pos)
end

--- Up to `size` bytes from the start or the end, without cutting a character.
local function clip(text, size, from_end)
    if #text <= size then return text end
    if from_end then return (text:sub(-size):gsub("^[\128-\191]+", "")) end
    return (text:sub(1, size):gsub("[\192-\255][\128-\191]*$", ""))
end

local function escape(text)
    return (text:gsub("%p", "%%%0"))
end

--- Finds a name in the pages up to `last_page`, as whole words and in any case.
-- @treturn table of `page`, `before`, `text` (from the name on), `matched`
function PagedText:find(name, last_page, context, max_hits)
    local found = {}
    -- A name can be spread over two lines, and be all capitals.
    local pattern = escape(name:lower()):gsub("%s+", "%%s+")
    for page = 1, last_page do
        local text = self:getText(page)
        local lower = text:lower() -- the same length: ASCII only
        local pos = 1
        while true do
            local first, last = lower:find(pattern, pos)
            if not first then break end
            pos = last + 1
            local before, after = lower:sub(first - 1, first - 1), lower:sub(last + 1, last + 1)
            if not before:find("[%w\128-\255]") and not after:find("[%w\195-\223]") then
                local head = clip(text:sub(1, first - 1), CONTEXT_BYTES, true)
                local tail = clip(text:sub(last + 1), CONTEXT_BYTES)
                if page > 1 and first <= 200 then head = clip(self:getText(page - 1), CONTEXT_BYTES, true) .. " " .. head end
                if page < last_page and #text - last <= 200 then
                    tail = tail .. " " .. clip(self:getText(page + 1), CONTEXT_BYTES)
                end
                local matched = text:sub(first, last)
                table.insert(found, {
                    page = page,
                    before = takeWords(head, context or 40, true):gsub("\n", " "),
                    text = matched:gsub("%s+", " ") .. takeWords(tail, context or 40):gsub("\n", " "),
                    matched = matched:gsub("%s+", " "),
                })
                if max_hits and #found >= max_hits then return found end
            end
        end
    end
    return found
end

--- Whether a page near `page` has a word just as it's given.
function PagedText:hasWord(word, page, reach)
    local pattern = "%f[%w]" .. escape(word) .. "%f[^%w]"
    for other = math.max(1, page - reach), page do
        if self:getText(other):find(pattern) then return true end
    end
    return false
end

--- The word of a page nearest to a position on it.
function PagedText:getWordAt(page, pos)
    local best, best_distance
    for i, word in ipairs(self:getWords(page)) do
        local box = word.box
        local dx = math.max(box.x - pos.x, 0, pos.x - box.x - box.w)
        local dy = math.max(box.y - pos.y, 0, pos.y - box.y - box.h)
        -- The same line counts for more than being close.
        local distance = dx + dy * 10
        if not best_distance or distance < best_distance then best, best_distance = i, distance end
    end
    return best
end

return PagedText
