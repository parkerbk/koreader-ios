--[[--
X-Ray and recaps, written by Apple's on-device model (iOS only, see
platform/ios/BookAssistant.swift). This side finds the text: never more of the
open book than the reader has reached, and earlier books of the series only
once they're finished. PDFs work if they have text (see @{pagedtext}).
--]]

local DataStorage = require("datastorage")
local EpubText = require("epubtext")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local NativeScreen = require("ui/widget/nativescreen")
local PagedText = require("pagedtext")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffi = require("ffi")
local util = require("util")
local time = require("ui/time")
local _ = require("gettext")

ffi.cdef[[
bool ko_ios_assistant_available(void);
bool ko_ios_dictionary_has(const char *term);
]]

local CONTEXT_WORDS = 40 -- on each side of a name
local MAX_HITS = 2000
local MAX_PASSAGES = 24
local FEW_PASSAGES = 5
local MAX_NAME = 80
local NEARBY_PAGES = 30 -- of a PDF, to look for a word in
-- Most of KOReader's own ways to be lenient (see ReaderSearch), and whole words.
local SEARCH_FLAGS = 0x00FF + 0x1000

-- The same, but telling accents and capitals apart.
local SEARCH_FLAGS_EXACT = 0x1000

local ReaderAssistant = WidgetContainer:extend{}

function ReaderAssistant:init()
    if not ffi.C.ko_ios_assistant_available() then return end
    if self.ui.paging then
        if not self.ui.document.getPageTextBoxes then return end -- a picture
        self.paged_text = PagedText:new{ document = self.ui.document }
    end
    self.available = true
    self.ui.menu:registerToMainMenu(self)
    self.ui.highlight:addToHighlightDialog("08_xray", function(highlight)
        local name = util.cleanupSelectedText(highlight.selected_text.text)
        return {
            text = _("X-Ray"),
            enabled = #name > 1 and #name <= MAX_NAME,
            callback = function()
                highlight:onClose()
                self:showXRay(name)
            end,
        }
    end)
end

function ReaderAssistant:addToMainMenu(menu_items)
    menu_items.story_so_far = {
        text = _("The story so far"),
        sorting_hint = "navi",
        callback = function() self:showRecap() end,
    }
    if #self:getEarlierBooks() > 0 then
        menu_items.earlier_books = {
            text = _("Previously in this series"),
            sorting_hint = "navi",
            callback = function() self:showEarlierBooks() end,
        }
    end
end

--- Whether a held word is a name the dictionary doesn't have, in which case
-- X-Ray opens for it instead. A word that's also in the book without its
-- capital is just the start of a sentence.
function ReaderAssistant:takeName(word)
    if not self.available or not word:find("^%u") or word:find("%s") or ffi.C.ko_ios_dictionary_has(word) then
        return false
    end
    if self.paged_text then
        if self.paged_text:hasWord(word:lower(), self:getLastPage(), NEARBY_PAGES) then return false end
    elseif self.ui.document:findAllText(word:lower(), false, 0, 1, false, SEARCH_FLAGS_EXACT) then
        return false
    end
    self.ui.highlight:clear()
    self:showXRay(word)
    return true
end

--- Where the pages on screen end, or nil if that's the end of the book.
function ReaderAssistant:getEnd()
    local document = self.ui.document
    local next_page = document:getCurrentPage() + document:getVisiblePageCount()
    if next_page <= document:getPageCount() then return document:getPageXPointer(next_page) end
end

--- The last page on the screen of a PDF.
function ReaderAssistant:getLastPage()
    local pages = self.ui.view:getCurrentPageList()
    return pages[#pages] or self.ui:getCurrentPage()
end

--- Calls `func` once the text of a PDF's pages so far has been read, which can
-- take a few seconds in a long one.
function ReaderAssistant:whenRead(func)
    if not self.paged_text then return func() end
    local message, stop
    stop = self.paged_text:prepare(self:getLastPage(), function(step) UIManager:nextTick(step) end,
        function() return time.to_s(time.monotonic()) end,
        function()
            stop = nil
            if message then UIManager:close(message) end
            func()
        end)
    if not stop then return end
    self.stop_reading = stop
    message = InfoMessage:new{
        text = _("Reading the pages so far…"),
        dismiss_callback = function() if stop then stop() end end,
    }
    UIManager:show(message)
end

function ReaderAssistant:onCloseDocument()
    if self.stop_reading then self.stop_reading() end
end

function ReaderAssistant:getPagedPassages(name)
    local passages = self.paged_text:find(name, self:getLastPage(), CONTEXT_WORDS, MAX_HITS)
    for _, passage in ipairs(passages) do
        passage.length = #util.splitToChars(passage.matched)
    end
    return passages
end

function ReaderAssistant:getPassages(name, page_end)
    if self.paged_text then return self:getPagedPassages(name) end
    local document = self.ui.document
    local passages = {}
    for _, hit in ipairs(document:findAllText(name, true, CONTEXT_WORDS, MAX_HITS, false, SEARCH_FLAGS) or {}) do
        if page_end and document:compareXPointers(hit.start, page_end) ~= 1 then break end
        local after = (hit.matched_word_prefix or "") .. (hit.matched_text or "") .. (hit.matched_word_suffix or "")
        after = after .. (hit.next_text and (hit.next_text:find("^[%s%p]") and "" or " ") .. hit.next_text or "")
        local page = document:getPageFromXPointer(hit.start)
        if page_end and page >= document:getCurrentPage() then
            -- What follows could be on a page that hasn't been read.
            local rest = document:getTextFromXPointers(hit.start, page_end)
            rest = rest and rest.text or rest
            if type(rest) == "string" and #rest < #after then after = rest end
        end
        table.insert(passages, {
            before = hit.prev_text or "",
            text = after, -- from the name on
            length = #util.splitToChars(hit.matched_text or ""),
            page = page,
            xpointer = hit.start,
        })
    end
    return passages
end

--- The first mentions, the latest, and some from in between, one a page.
local function pick(all)
    local passages = {}
    for _, passage in ipairs(all) do
        local last = passages[#passages]
        if not last or last.page ~= passage.page then table.insert(passages, passage) end
    end
    if #passages <= MAX_PASSAGES then return passages end
    local picked = {}
    for i = 1, MAX_PASSAGES do
        picked[i] = passages[1 + math.floor((i - 1) * (#passages - 1) / (MAX_PASSAGES - 1) + 0.5)]
    end
    return picked
end

function ReaderAssistant:showXRay(name)
    self:whenRead(function() self:findXRay(name) end)
end

function ReaderAssistant:findXRay(name)
    name = name:gsub("^[%s%p]+", ""):gsub("[%s%p]+$", "")
    -- As in a play's "MERCUTIO".
    if name:find("^%u%u%u%u+$") then name = name:sub(1, 1) .. name:sub(2):lower() end
    local page_end = not self.paged_text and self:getEnd()
    local passages = self:getPassages(name, page_end)
    if #passages < FEW_PASSAGES then
        -- "Elizabeth Bennet" is mostly called Elizabeth.
        local best = passages
        for word in name:gmatch("%S+") do
            if word ~= name and #word > 3 and word:find("^%u") then
                local more = self:getPassages(word, page_end)
                if #more > #best then best = more end
            end
        end
        passages = best
    end
    if #passages == 0 then
        UIManager:show(InfoMessage:new{ text = _("This name isn’t mentioned up to this page.") })
        return
    end
    local total = #passages
    passages = pick(passages)
    local rows = {}
    for i, passage in ipairs(passages) do
        rows[i] = {
            before = passage.before,
            text = passage.text,
            length = passage.length,
            page = passage.page,
            chapter = self.ui.toc:getTocTitleByPage(passage.page),
        }
    end
    self:show({
        kind = "xray",
        title = name,
        passages = rows,
        total = total,
        language = self.ui.doc_props.language,
    }, function(values)
        local passage = passages[values.index]
        if not passage then return end
        self.ui.link:addCurrentLocationToStack()
        if passage.xpointer then
            self.ui:handleEvent(Event:new("GotoXPointer", passage.xpointer, passage.xpointer))
        else
            self.ui:handleEvent(Event:new("GotoPage", passage.page))
        end
    end)
end

--- Shows a screen. Texts go through files: a whole book is too much for a snapshot.
function ReaderAssistant:show(snapshot, on_goto, files)
    local screen
    screen = NativeScreen:new{
        name = "readerassistant",
        screen = "assistant",
        snapshot = function() return snapshot end,
        on_event = function(event, values)
            if event == "goto" and on_goto then
                screen:close()
                on_goto(values)
            end
        end,
        on_close = function()
            for _, file in ipairs(files or {}) do os.remove(file) end
        end,
    }
    UIManager:show(screen)
end

local function writeText(index, text)
    local folder = DataStorage:getDataDir() .. "/cache/assistant"
    util.makePath(folder)
    local path = string.format("%s/%d.txt", folder, index)
    return util.writeToFile(text, path) and path or nil
end

function ReaderAssistant:showRecap()
    self:whenRead(function() self:startRecap() end)
end

--- The text of the open book, up to the end of the page.
function ReaderAssistant:getTextSoFar()
    if self.paged_text then return self.paged_text:getTextOfPages(1, self:getLastPage()) end
    local document = self.ui.document
    local page_end = self:getEnd()
    -- To the end of the last page, when there's no next one.
    local text = document:getTextFromXPointers(document:getPageXPointer(1),
        page_end or document:getPageXPointer(document:getPageCount()))
    return text and text.text or text
end

function ReaderAssistant:startRecap()
    local text = self:getTextSoFar()
    local file = type(text) == "string" and text:find("%S") and writeText(1, text)
    if not file then
        UIManager:show(InfoMessage:new{ text = _("There’s nothing to recap yet.") })
        return
    end
    self:show({
        kind = "recap",
        title = _("The Story So Far"),
        books = { { title = self.ui.doc_props.display_title, file = file } },
        language = self.ui.doc_props.language,
    }, nil, { file })
end

--- The finished books before this one in its series, in order.
function ReaderAssistant:getEarlierBooks()
    local series, index = self.ui.doc_props.series, tonumber(self.ui.doc_props.series_index)
    if not series or not index then return {} end
    local NativeLibrary = require("apps/filemanager/nativelibrary")
    if not NativeLibrary.isEnabled() then return {} end
    NativeLibrary:gather() -- one may have just been finished
    local books = {}
    for _, book in pairs(NativeLibrary.books) do
        if book.series and book.series:lower() == series:lower() and book.series_index and book.series_index < index
                and book.status == "complete" and (book.format == "EPUB" or book.format == "PDF") then
            table.insert(books, book)
        end
    end
    table.sort(books, function(a, b) return a.series_index < b.series_index end)
    return books
end

--- All the text of a PDF that isn't open.
local function readPdf(path)
    local ok, text = pcall(function()
        local pdf = require("ffi/mupdf").openDocument(path)
        if pdf:needsPassword() then
            pdf:close()
            return
        end
        local count = pdf:getPages()
        local result = PagedText:new{ document = {
            getPageCount = function() return count end,
            getPageTextBoxes = function(_, number)
                local page = pdf:openPage(number)
                local lines = page:getPageText()
                page:close()
                return lines
            end,
        } }:getTextOfPages(1, count)
        pdf:close()
        return result
    end)
    return ok and text and text:find("%S") and text or nil
end

function ReaderAssistant:showEarlierBooks()
    local books, files = {}, {}
    for i, book in ipairs(self:getEarlierBooks()) do
        local text = book.format == "PDF" and readPdf(book.path) or book.format == "EPUB" and EpubText.read(book.path)
        local file = text and writeText(i, text)
        if file then
            table.insert(books, { title = book.title, file = file })
            table.insert(files, file)
        end
    end
    if #books == 0 then
        UIManager:show(InfoMessage:new{ text = _("The earlier books can’t be read. PDFs that are scans have no text.") })
        return
    end
    self:show({
        kind = "recap",
        title = _("Previously"),
        books = books,
        language = self.ui.doc_props.language,
    }, nil, files)
end

return ReaderAssistant
