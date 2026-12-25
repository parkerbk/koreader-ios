--[[--
Daily Highlights: a few highlights from all the books in the library, once a
day (iOS only, see platform/ios/HighlightReview.swift).
--]]

local BookList = require("ui/widget/booklist")
local DataStorage = require("datastorage")
local HighlightReview = require("highlightreview")
local LuaSettings = require("luasettings")
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local util = require("util")

local HighlightReviewScreen = {}

-- The library asks with every snapshot, so it's only read once.
local store
local function openStore()
    store = store or LuaSettings:open(DataStorage:getSettingsDir() .. "/highlight_review.lua")
    return store
end

local function today()
    return os.date("%Y-%m-%d")
end

local function clean(text)
    if type(text) ~= "string" then return end
    text = util.trim(util.fixUtf8(text, "�"))
    return text ~= "" and text or nil
end

--- Whether today's have been seen.
function HighlightReviewScreen.isDone()
    local state = openStore():readSetting("state")
    return state and state.day == today() and state.done or false
end

--- Every highlight with text in the library's books.
-- @tparam table books path -> what the library shows of it
-- @tparam table files path -> what it knows of its file
local function gather(books, files)
    local highlights = {}
    for path, book in pairs(books) do
        if book.notes and BookList.hasBookBeenOpened(path) then
            -- By id where there's one: a book keeps it when it's moved or renamed.
            local id = files[path] and files[path].id or path:match("([^/]+)$")
            local ok, annotations = pcall(function()
                return BookList.getDocSettings(path):readSetting("annotations")
            end)
            if not ok then logger.warn("highlightreview: can't read", path, annotations) end
            for _, a in ipairs(ok and annotations or {}) do
                local text = a.drawer and clean(a.text)
                if text then
                    local note = clean(a.note)
                    table.insert(highlights, {
                        key = string.format("%s %s", id, a.datetime or text:sub(1, 80)),
                        book = path,
                        day = tostring(a.datetime or ""):sub(1, 10),
                        text = text,
                        note = note and clean(util.htmlToPlainTextIfHtml(note)),
                        chapter = clean(a.chapter),
                        page = a.page,
                        pos0 = a.pos0,
                    })
                end
            end
        end
    end
    return highlights
end

--- `library` is the native library, which the screen opens over.
function HighlightReviewScreen:show(library)
    local books = library.books
    local highlights = gather(books, library.files)
    local state = openStore():readSetting("state", {})
    local list, has_more = HighlightReview.today(state, highlights, today())
    store:saveSetting("state", state)
    store:flush()

    local screen
    screen = NativeScreen:new{
        name = "highlightreview",
        screen = "review",
        over_cover = true,
        snapshot = function()
            local rows = {}
            for i, highlight in ipairs(list) do
                local book = books[highlight.book]
                rows[i] = {
                    id = i,
                    text = highlight.text,
                    note = highlight.note,
                    chapter = highlight.chapter,
                    day = highlight.day ~= "" and highlight.day or nil,
                    title = book.title,
                    author = book.authors and table.concat(book.authors, ", ") or nil,
                    cover = book.cover,
                }
            end
            return { highlights = #rows > 0 and rows or nil, has_more = has_more }
        end,
        on_event = function(event, values)
            if event == "done" then
                if state.done then return end
                state.done = true
                store:flush()
                library:updateSoon()
            elseif event == "more" then
                list, has_more = HighlightReview.today(state, highlights, state.day, true)
                store:flush()
                screen:updateSoon()
            elseif event == "open" then
                local highlight = list[values.id]
                if not highlight then return end
                screen:close()
                library.events.open(library, {
                    path = highlight.book,
                    after_open = function(ui)
                        ui.link:addCurrentLocationToStack()
                        ui.bookmark:gotoBookmark(highlight.page, highlight.pos0)
                    end,
                })
            end
        end,
    }
    UIManager:show(screen)
end

return HighlightReviewScreen
