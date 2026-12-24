--[[--
The reader's lists in a native sheet: table of contents, bookmarks and search
results (see ui/widget/nativelist and platform/ios/NativeList.swift).

Each owner (ReaderToc, ReaderBookmark, ReaderSearch) calls in here when native
menus are on. Selecting a row does what a tap in KOReader's list does. The
"KOReader list" menu item opens the classic list for its extra tools: chapter
lengths, hidden flows, filters, selection, sorting.
--]]

local Device = require("device")
local Event = require("ui/event")
local NativeList = require("ui/widget/nativelist")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local T = require("ffi/util").template

local ReaderNativeLists = {}

local ACTION_CLASSIC = 1
local ACTION_SHARE = 2

local function classicMenuItem()
    return { id = ACTION_CLASSIC, title = _("KOReader list"), symbol = "list.bullet.rectangle" }
end

--- Runs the owner's own list once, skipping the native one.
local function showClassic(owner, method)
    owner.native_list_skip = true
    local ok, err = pcall(owner[method], owner)
    owner.native_list_skip = nil
    if not ok then error(err) end
end

-- Table of contents

function ReaderNativeLists.showToc(toc)
    toc:fillToc()
    -- Titles and page labels: the indent is only for KOReader's own list.
    local saved_indent = toc.toc_indent
    toc.toc_indent = saved_indent or 0
    toc:updateChaptersDisplayedTitlePageNumber()
    toc.toc_indent = saved_indent

    local current = toc:getTocIndexByPage(toc.ui:getCurrentPage())
    local rows = {}
    for i, v in ipairs(toc.toc) do
        rows[i] = {
            id = i,
            text = v.text or "",
            trailing = v.mandatory and tostring(v.mandatory) or nil,
            depth = v.depth or 1,
            current = i == current or nil,
        }
    end

    local list
    list = NativeList:new{
        key = "toc",
        title = toc:getTitle(),
        style = "tree",
        rows = rows,
        scroll_to = current,
        searchable = #rows > 0,
        empty = _("No table of contents"),
        menu = { classicMenuItem() },
        on_select = function(id)
            local item = toc.toc[id]
            if not item then return end
            toc.ui.link:addCurrentLocationToStack()
            if item.xpointer then
                toc.ui:handleEvent(Event:new("GotoXPointer", item.xpointer, item.xpointer))
            else
                toc.ui:handleEvent(Event:new("GotoPage", item.page))
            end
        end,
        on_action = function(action)
            if action == ACTION_CLASSIC then
                list:close()
                showClassic(toc, "onShowToc")
            end
        end,
    }
    UIManager:show(list)
    return true
end

-- Bookmarks and highlights

local B_EDIT_NOTE, B_DELETE, B_DETAILS = 11, 12, 13

local BOOKMARK_SYMBOLS = {
    bookmark = "bookmark.fill",
    highlight = "highlighter",
    note = "note.text",
}

--- "Dec 24, 2026" for KOReader's "2026-12-24 10:31:22".
local function formatDate(datetime)
    local y, m, d = tostring(datetime):match("^(%d+)-(%d+)-(%d+)")
    return y and os.date("%b %d, %Y", os.time{ year = y, month = m, day = d, hour = 12 }) or datetime
end

local function bookmarkRows(bookmark)
    local annotations = bookmark.ui.annotation.annotations
    local current_string = bookmark:getBookmarkPageString(bookmark:getCurrentPageNumber())
    local rows, current = {}, nil
    for i, a in ipairs(annotations) do
        local btype = bookmark.getBookmarkType(a)
        local page = bookmark:getBookmarkPageString(a.page)
        local text = a.text
        if btype == "bookmark" or not text or text == "" then
            text = a.chapter or T(_("Page %1"), page)
        end
        local row = {
            id = i,
            text = text,
            detail = a.note,
            caption = formatDate(a.datetime),
            trailing = page,
            symbol = BOOKMARK_SYMBOLS[btype],
        }
        if page == current_string then
            row.current = true
            current = current or i
        end
        rows[i] = row
    end
    if not current and #rows > 0 then
        -- The last one before this page.
        current = math.max(1, math.min(#rows,
            bookmark.ui.annotation:getInsertionIndex({ page = bookmark:getCurrentPageNumber() }) - 1))
    end
    return rows, current
end

--- A book's highlights and notes as text, for sharing.
--- A book's highlights and notes as text to share, or nil if it has none.
function ReaderNativeLists.highlightsText(bookmark)
    local props = bookmark.ui.doc_props
    local parts = { props.display_title }
    if props.authors then parts[1] = parts[1] .. "\n" .. props.authors:gsub("\n", ", ") end
    local chapter
    for _, a in ipairs(bookmark.ui.annotation.annotations) do
        if a.drawer and a.text and a.text ~= "" then
            if a.chapter and a.chapter ~= chapter then
                chapter = a.chapter
                table.insert(parts, chapter)
            end
            local text = T("“%1” (%2)", a.text, bookmark:getBookmarkPageString(a.page))
            if a.note and a.note ~= "" then text = text .. "\n" .. T(_("Note: %1"), a.note) end
            table.insert(parts, text)
        end
    end
    return #parts > 1 and table.concat(parts, "\n\n") or nil
end

function ReaderNativeLists.showBookmarks(bookmark)
    local list
    local function refresh()
        if not list or list.closed then return end
        list.rows, list.scroll_to = bookmarkRows(bookmark)
        list.title = T(_("Bookmarks (%1)"), #list.rows)
        list:update()
    end
    local rows, current = bookmarkRows(bookmark)
    list = NativeList:new{
        key = "bookmarks",
        title = T(_("Bookmarks (%1)"), #rows),
        rows = rows,
        scroll_to = current,
        searchable = #rows > 0,
        empty = _("No bookmarks or highlights"),
        row_actions = {
            { id = B_EDIT_NOTE, title = _("Edit note"), symbol = "square.and.pencil" },
            { id = B_DETAILS, title = _("Details"), symbol = "info.circle" },
            { id = B_DELETE, title = _("Delete"), symbol = "trash", destructive = true },
        },
        swipe_actions = { B_DELETE, B_EDIT_NOTE },
        menu = {
            ReaderNativeLists.highlightsText(bookmark) and { id = ACTION_SHARE, title = _("Share Highlights"), symbol = "square.and.arrow.up" }
                or classicMenuItem(),
            ReaderNativeLists.highlightsText(bookmark) and classicMenuItem() or nil,
        },
        on_select = function(id)
            local a = bookmark.ui.annotation.annotations[id]
            if not a then return end
            bookmark.ui.link:addCurrentLocationToStack()
            bookmark:gotoBookmark(a.page, a.pos0)
        end,
        on_action = function(action, id)
            if action == ACTION_CLASSIC then
                list:close()
                showClassic(bookmark, "onShowBookmark")
                return
            end
            if action == ACTION_SHARE then
                Device:doShareText(ReaderNativeLists.highlightsText(bookmark))
                return
            end
            local a = bookmark.ui.annotation.annotations[id]
            if not a then return end
            if action == B_EDIT_NOTE then
                -- Without a KOReader list open, these take an annotation index.
                bookmark:setBookmarkNote(id, nil, nil, refresh)
            elseif action == B_DELETE then
                bookmark:removeItem(a, id)
                refresh()
            elseif action == B_DETAILS then
                bookmark:showBookmarkDetails(id)
            end
        end,
    }
    -- A note edited or a highlight deleted from the details view.
    list.stack_func = function()
        list:updateVisibility()
        if list.sheet_visible then
            refresh()
        end
    end
    UIManager:show(list)
    return true
end

-- Search results

function ReaderNativeLists.showSearchResults(search)
    local results = search.findall_results
    local current_page = search.ui:getCurrentPage()
    local rows, current = {}, nil
    for i, item in ipairs(results) do
        local matched = (item.matched_word_prefix or "") .. (item.matched_text or "") .. (item.matched_word_suffix or "")
        local before = item.prev_text or ""
        if before ~= "" and not before:find("%s$") then
            before = before .. " "
        end
        local after = item.next_text or ""
        if after ~= "" and not after:find("^[%s%p]") then
            after = " " .. after
        end
        local pageno = search.ui.rolling and search.ui.document:getPageFromXPointer(item.start) or item.start
        rows[i] = {
            id = i,
            parts = { before, matched, after },
            trailing = tostring(item.mandatory or search.ui.annotation:getPageRef(item.start, pageno) or pageno),
        }
        if pageno <= current_page then
            current = i
        end
    end
    current = search.findall_results_item_index or current or 1
    if rows[current] then
        rows[current].current = true
    end

    -- ReaderSearch's result navigation reads the list from here.
    search.result_menu = {
        item_table = results,
        close_callback = function() end,
        getFirstVisibleItemIndex = function() return current end,
    }

    UIManager:show(NativeList:new{
        key = "search:" .. tostring(search.last_search_hash),
        title = T(_("Search results (%1)"), #rows),
        subtitle = T(_("Query: %1"), search.last_search_text),
        rows = rows,
        scroll_to = current,
        searchable = #rows > 0,
        empty = _("No results in the document"),
        on_select = function(id)
            if not results[id] then return end
            search.findall_results_item_index = id
            search:gotoResultsItem(id, true)
        end,
    })
    return true
end

return ReaderNativeLists
