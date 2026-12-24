--[[--
The end of a book, and "Book status", as a native sheet (iOS only, see
platform/ios/BookStatusSheet.swift). ReaderStatus asks it before showing its own.
--]]

local BookList = require("ui/widget/booklist")
local Device = require("device")
local NativeScreen = require("ui/widget/nativescreen")
local ReaderNativeLists = require("apps/reader/modules/readernativelists")
local UIManager = require("ui/uimanager")
local UpNext = require("upnext")
local logger = require("logger")

local ReaderNativeStatus = {}

--- Time, days and first day spent on the open book.
local function getReadingTime(ui)
    local statistics = ui.statistics
    if not statistics or not statistics.id_curr_book then return end
    local ok, result = pcall(function()
        statistics:insertDB() -- what was read since it last saved
        return require("ui/readingstats").getBook(statistics.id_curr_book)
    end)
    if ok then return result end
    logger.warn("readernativestatus: no statistics", result)
end

local function getNext(path)
    local NativeLibrary = require("apps/filemanager/nativelibrary")
    if not NativeLibrary.isEnabled() then return end
    NativeLibrary:load()
    local next_path, reason = UpNext.choose(NativeLibrary.books, path)
    local book = next_path and NativeLibrary.books[next_path]
    if not book then return end
    return {
        path = next_path,
        title = book.title,
        author = book.authors and table.concat(book.authors, ", "),
        cover = book.cover,
        reason = reason,
    }
end

--- Shows the sheet for the open book. `at_end` is whether its last page was turned.
function ReaderNativeStatus.show(status, at_end, close_callback)
    local ui = status.ui
    local path = ui.document.file
    local settings = ui.doc_settings
    local summary = settings:readSetting("summary") or {}
    settings:saveSetting("summary", summary)
    local highlights, notes = ui.annotation:getNumberOfHighlightsAndNotes()
    local time = getReadingTime(ui) or {}
    local up_next = at_end and getNext(path) or nil
    local props = ui.doc_props
    local NativeLibrary = require("apps/filemanager/nativelibrary")
    local known = NativeLibrary.books[path]

    local screen
    local events = {}

    local function modified()
        summary.modified = os.date("%Y-%m-%d")
    end

    function events.set_status(values)
        if values.status == summary.status then return end
        summary.status = values.status
        modified()
        BookList.setBookInfoCacheProperty(path, "status", summary.status)
    end
    function events.set_rating(values)
        summary.rating = values.rating > 0 and values.rating or nil
        modified()
        BookList.setBookInfoCacheProperty(path, "rating", values.rating)
    end
    function events.set_review(values)
        summary.note = values.text ~= "" and values.text or nil
        modified()
    end

    -- These leave the sheet, and most of them the book. Waiting a tick keeps
    -- the reader in one piece until it has handled the event.
    local function leave(fn)
        return function(values)
            close_callback = nil
            screen:close()
            UIManager:nextTick(function() fn(values) end)
        end
    end
    events.open_next = leave(function() if up_next then ui:switchDocument(up_next.path) end end)
    events.beginning = leave(function() ui.gotopage:onGoToBeginning() end)
    events.library = leave(function() status:openFileBrowser() end)
    events.delete = leave(function() status:deleteFile() end)
    function events.share()
        Device:doShareText(ReaderNativeLists.highlightsText(ui.bookmark))
    end

    screen = NativeScreen:new{
        name = "end_document", -- what ReaderStatus looks for, so as not to show it twice
        screen = "status",
        snapshot = function()
            return {
                at_end = at_end or false,
                title = props.display_title,
                author = props.authors and props.authors:gsub("\n", ", ") or nil,
                cover = known and known.cover,
                status = summary.status or "reading",
                rating = summary.rating or 0,
                review = summary.note,
                seconds = time.seconds,
                days = time.days,
                since = time.since,
                highlights = highlights > 0 and highlights or nil,
                notes = notes > 0 and notes or nil,
                up_next = up_next,
            }
        end,
        on_event = function(event, values)
            if not events[event] then return end
            events[event](values)
            screen:updateSoon()
        end,
        on_close = function()
            if close_callback then UIManager:nextTick(close_callback) end
        end,
    }
    UIManager:show(screen)
    return true
end

return ReaderNativeStatus
