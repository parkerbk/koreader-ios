--[[--
Lets a `Menu` scroll on iOS instead of turning pages (see platform/ios/ScrollList.swift).

The Menu stays as it is: its title bar, its handlers, its items. A native list
lies over its rows and footer, for file browsers, book lists and plugins that
draw their books with Cover Browser. Taps and holds go to `menu:onMenuSelect` and
`menu:onMenuHold`, as from the rows below.

The Menu still has a page. It follows the scrolling once that rests, because
covers are read and downloaded for the page a Menu is on, and because that's
where a list opens again.

The native list steps aside while one of KOReader's own widgets is above it.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local NativeBridge = require("ui/nativebridge")
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local json = require("json")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

ffi.cdef[[
void ko_ios_scroll_list_show(const char *json);
void ko_ios_scroll_list_refresh(void);
void ko_ios_scroll_list_set_visible(bool visible);
void ko_ios_scroll_list_cover(const char *json, const uint8_t *data, int32_t width, int32_t height, int32_t stride);
bool ko_ios_touched_within(double seconds);
]]

local PAUSE_S = 0.005 -- between two covers
local TOUCHED_RETRY_S = 0.2
local PENDING_RETRY_S = 1 -- for books that are being read
local PENDING_TRIES = 30

local ScrollList = {
    lists = {}, -- menu -> what's known about it
    owner = nil, -- the one on screen
}

function ScrollList.isEnabled()
    return Device:hasNativeMenu() and G_reader_settings:nilOrTrue("scroll_lists")
end

--- Whether a Menu draws its rows in a way the native list can show. One with
-- rows of its own kind has its own updateItems.
function ScrollList.canShow(menu)
    if not ScrollList.isEnabled() or menu.is_popout or menu.items_max_lines or menu.native_mirror
            or menu.native_list and not menu.native_list_off then
        return false
    end
    if menu._updateItemsBuildUI then return true end
    local FileChooser = package.loaded["ui/widget/filechooser"]
    return menu.updateItems == require("ui/widget/menu").updateItems
        or FileChooser ~= nil and menu.updateItems == FileChooser.updateItems
end

local function stringOf(value)
    if type(value) == "function" then value = value() end
    if value == nil or value == "" then return nil end
    return tostring(value)
end

--- The book's file, or what stands for it with Cover Browser.
local function fileOf(item)
    if item.is_file or item.file then return item.file or item.path end
end
ScrollList.fileOf = fileOf

--- What the native list needs to know of each item.
function ScrollList.rowsOf(menu)
    local rows, seen = {}, {}
    local with_covers = menu._updateItemsBuildUI and menu._do_cover_images ~= false
    for i, item in ipairs(menu.item_table) do
        local text = stringOf(item.text) or ""
        local file = fileOf(item)
        local id = file or item.path or text
        -- Twice in a list, as a book in the history can be.
        seen[id] = (seen[id] or 0) + 1
        if seen[id] > 1 then id = id .. "#" .. seen[id] end
        local is_up = item.is_go_up or item._readest_is_back
        if is_up then -- the arrow has a symbol of its own
            text = util.trim(text:gsub("\u{2B06}", ""):gsub("\u{21A9}", ""))
        end
        rows[i] = {
            id = id,
            text = text,
            author = stringOf(item.author),
            trailing = stringOf(item.mandatory_func or item.mandatory),
            kind = is_up and "up" or file and "book" or item.path and "folder" or nil,
            cover = with_covers and file ~= nil or nil,
            dim = item.dim or nil,
            bold = (item.bold or menu.item_table.current == i) or nil,
            cloud = item._readest_cloud_only or nil,
        }
    end
    return rows
end

local function hostOf(menu)
    return menu.show_parent or menu
end

local function isOnStack(widget)
    local n = 1
    local other = UIManager:getNthTopWidget(n)
    while other do
        if other == widget then return true end
        n = n + 1
        other = UIManager:getNthTopWidget(n)
    end
    return false
end

local function isOnTop(widget)
    local n = 1
    local other = UIManager:getNthTopWidget(n)
    while other do
        if other == widget then return true end
        if not other.toast and not other.invisible and not other.native_dialog_id and not other.over_cover then
            return false
        end
        n = n + 1
        other = UIManager:getNthTopWidget(n)
    end
    return false
end

-- Painting is what gives rows their place: without it they'd all be at the top
-- left, and take the taps on the title there.
local function paintBlank(part, bb, x, y)
    part.paintTo = nil
    part:paintTo(bb, x, y)
    part.paintTo = paintBlank
    local size = part:getSize()
    bb:paintRect(x, y, size.w, size.h, Blitbuffer.COLOR_WHITE)
end

--- Leaves a blank under the native list, or shows the rows and the footer again.
local function hideRows(menu, hide)
    menu.item_group.paintTo = hide and paintBlank or nil
    menu.page_info.paintTo = hide and paintBlank or nil
end

-- The rows and the footer, from the top left of what KOReader draws.
local function frameOf(menu)
    local frame = menu[1].dimen
    if not frame or not frame.w or frame.w == 0 then return end
    local top = menu.title_bar and not menu.no_title and menu.title_bar:getHeight() or 0
    return { x = frame.x, y = frame.y + top, w = frame.w, h = frame.h - top }
end

local function send(menu, list)
    local frame = frameOf(menu)
    if not frame then -- not painted yet
        if not list.frame_scheduled then
            list.frame_scheduled = true
            UIManager:scheduleIn(0.05, function()
                list.frame_scheduled = false
                if ScrollList.owner == menu then ScrollList.show(menu) end
            end)
        end
        return
    end
    local title_widget = menu.title_bar and menu.title_bar.title_widget
    local title = title_widget and title_widget.text -- the title bar's own can be an old one
    local snapshot = {
        -- A folder is the same list in a new file browser.
        key = menu.path and table.concat({ menu.name or "", menu.path }, "\n")
            or table.concat({ tostring(menu), title or "", #menu.item_table_stack }, "\n"),
        frame = frame,
        rows = ScrollList.rowsOf(menu),
        style = menu._updateItemsBuildUI and menu.display_mode_type == "mosaic" and "grid" or "list",
        columns = menu.nb_cols,
        dark = G_reader_settings:isTrue("night_mode"),
    }
    if #snapshot.rows == 0 then snapshot.rows = nil end -- JSON has no empty array
    local text = json.encode(snapshot)
    local is_new = ScrollList.sent ~= text
    ScrollList.sent = text
    if snapshot.key ~= list.key or menu.page ~= list.page then
        snapshot.scroll_to = (menu.page - 1) * menu.perpage
        list.key = snapshot.key
        list.page = menu.page
        text = json.encode(snapshot)
        is_new = true
    end
    if is_new then
        ffi.C.ko_ios_scroll_list_show(text)
    else
        -- Something else is new, most likely a cover.
        ffi.C.ko_ios_scroll_list_refresh()
    end
end

function ScrollList.show(menu)
    local list = ScrollList.lists[menu]
    if not list then return end
    hideRows(menu, true)
    send(menu, list)
end

local function setOwner(menu)
    local old = ScrollList.owner
    if old == menu then return end
    ScrollList.owner = menu
    ScrollList.sent = nil
    ScrollList.wanted, ScrollList.pending = {}, {}
    if old then
        hideRows(old, false)
        if isOnStack(hostOf(old)) then UIManager:setDirty(hostOf(old), "ui") end
    end
    if menu then
        ScrollList.show(menu)
        UIManager:setDirty(hostOf(menu), "ui")
    end
    ffi.C.ko_ios_scroll_list_set_visible(menu ~= nil)
end

--- After something was shown or closed.
local function check()
    local top
    for menu in pairs(ScrollList.lists) do
        local host = hostOf(menu)
        if not isOnStack(host) or not ScrollList.canShow(menu) then
            ScrollList.lists[menu] = nil
        elseif isOnTop(host) then
            top = menu
        end
    end
    setOwner(top)
    if not next(ScrollList.lists) then NativeBridge:unwatchStack(check) end
end

--- Called by a Menu that has laid out its page.
function ScrollList.update(menu)
    if not ScrollList.canShow(menu) then
        if ScrollList.lists[menu] then check() end
        return
    end
    if ScrollList.syncing == menu then
        -- It only followed the scrolling, and its rows are new objects.
        ScrollList.lists[menu].page = menu.page
        return
    end
    if not ScrollList.lists[menu] then
        -- The file browser makes a new one when the screen's size changes.
        for other in pairs(ScrollList.lists) do
            if hostOf(other) == hostOf(menu) then ScrollList.lists[other] = nil end
        end
        ScrollList.lists[menu] = {}
        NativeBridge:watchStack(check)
        NativeScreen.listen("scroll_list", ScrollList.onEvent)
        UIManager:nextTick(check) -- it's laid out before it's shown
    elseif ScrollList.owner == menu then
        hideRows(menu, true)
        if not ScrollList.update_scheduled then
            ScrollList.update_scheduled = true
            UIManager:nextTick(function()
                ScrollList.update_scheduled = false
                if ScrollList.owner then ScrollList.show(ScrollList.owner) end
            end)
        end
    end
end

function ScrollList.genMenuItem(file_manager)
    return {
        text = _("Scroll through lists of books"),
        checked_func = ScrollList.isEnabled,
        callback = function()
            G_reader_settings:flipNilOrTrue("scroll_lists")
            file_manager.file_chooser:updateItems(1, true)
        end,
        help_text = _("Instead of turning their pages."),
    }
end

local function goToPage(menu, page)
    if page < 1 or page > menu.page_num or page == menu.page then return end
    ScrollList.syncing = menu
    local ok, err = xpcall(menu.onGotoPage, debug.traceback, menu, page)
    ScrollList.syncing = nil
    if not ok then logger.err("scrolllist:", err) end
    hideRows(menu, true)
end

-- What Cover Browser knows about a book, and how far it's been read.
local function describe(menu, row_id, item)
    local file = fileOf(item)
    local manager = require("apps/filemanager/nativelibrary").getBookInfoManager()
    local info = manager and manager:getBookInfo(file, true)
    if manager and not info then return end -- it's still to be read
    info = info or {}
    local cover = info.cover_bb
    local values = { id = row_id }
    if not info.ignore_meta then
        values.title, values.author = info.title, info.authors
    end
    if menu.getBookInfo then
        local book = menu.getBookInfo(file)
        values.percent = book and book.percent_finished
        values.status = book and book.status
    end
    -- The cover may still come: it's being downloaded, or only the details were read.
    local waits = not cover and (item._readest_cloud_only or manager and not info.cover_fetched)
    return values, cover, waits
end

local function sendCover(values, cover)
    if not cover then
        ffi.C.ko_ios_scroll_list_cover(json.encode(values), nil, 0, 0, 0)
        return
    end
    local w, h = cover:getWidth(), cover:getHeight()
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
    bb:blitFrom(cover, 0, 0, 0, 0, w, h)
    ffi.C.ko_ios_scroll_list_cover(json.encode(values), ffi.cast("const uint8_t *", bb.data), w, h, tonumber(bb.stride))
    bb:free()
end

local work, retry

local function workSoon(delay)
    if ScrollList.is_working then return end
    ScrollList.is_working = true
    UIManager:scheduleIn(delay, work)
end

--- One cover at a time, so that the list keeps scrolling.
work = function()
    ScrollList.is_working = false
    local menu = ScrollList.owner
    if not menu or #ScrollList.wanted == 0 then return end
    local wanted = table.remove(ScrollList.wanted, 1)
    local item = menu.item_table[wanted.index]
    if item and fileOf(item) then
        local ok, values, cover, waits = pcall(describe, menu, wanted.id, item)
        if not ok then
            logger.warn("scrolllist: can't show", wanted.index, values)
        else
            if values then sendCover(values, cover) end
            if not values or waits then
                table.insert(ScrollList.pending, wanted)
                retry()
            end
        end
    end
    workSoon(PAUSE_S)
end

--- Books without details yet are read, and covers downloaded, for the Menu's
-- page: it goes to where the first that's missing is.
retry = function()
    if ScrollList.retry_scheduled then return end
    ScrollList.retry_scheduled = true
    UIManager:scheduleIn(PENDING_RETRY_S, function()
        ScrollList.retry_scheduled = false
        local menu, pending = ScrollList.owner, ScrollList.pending
        if not menu or #pending == 0 then return end
        if ffi.C.ko_ios_touched_within(TOUCHED_RETRY_S) then return retry() end
        ScrollList.pending = {}
        local first, on_page
        for _i, wanted in ipairs(pending) do
            wanted.tries = (wanted.tries or 0) + 1
            if wanted.tries <= PENDING_TRIES then
                table.insert(ScrollList.wanted, wanted)
                local page = math.ceil(wanted.index / menu.perpage)
                first = first or page
                on_page = on_page or page == menu.page
            end
        end
        if first and not on_page then goToPage(menu, first) end
        workSoon(0)
    end)
end

local events = {}

function events.tap(menu, values, item)
    menu:onMenuSelect(item)
end

function events.hold(menu, values, item)
    menu:onMenuHold(item)
end

--- The covers in view that aren't there yet. It replaces what was asked before.
function events.want(menu, values)
    ScrollList.wanted, ScrollList.pending = {}, {}
    for _i, row in ipairs(values.rows) do
        table.insert(ScrollList.wanted, { index = row.index + 1, id = row.id })
    end
    workSoon(0)
end

--- The scrolling has come to rest.
function events.rest(menu, values)
    goToPage(menu, math.ceil((values.index + 1) / menu.perpage))
end

function ScrollList.onEvent(event, values)
    local menu = ScrollList.owner
    if not menu or not events[event] then return end
    local item
    if event == "tap" or event == "hold" then
        -- The list may have changed since it was drawn.
        item = menu.item_table[values.index + 1]
        if not item or stringOf(item.text) ~= (values.text ~= "" and values.text or nil) then return end
    end
    local ok, err = xpcall(events[event], debug.traceback, menu, values, item)
    if not ok then logger.err("scrolllist:", event, err) end
end

return ScrollList
