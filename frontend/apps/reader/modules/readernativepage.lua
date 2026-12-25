--[[--
What the page does on iOS beyond KOReader: page-turn animation, swipes the page
follows, drawing the next pages ahead, keeping the screen on while reading, page
turns from a keyboard, and the page's text for VoiceOver.
--]]

local BD = require("ui/bidi")
local Device = require("device")
local InputContainer = require("ui/widget/container/inputcontainer")
local Event = require("ui/event")
local SDL = require("ffi/SDL3")
local NativeBridge = require("ui/nativebridge")
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

ffi.cdef[[
void ko_ios_page_turn(int style, bool forward, bool spread);
void ko_ios_page_drag_allow(bool left, bool right, bool not_at_edges);
void ko_ios_page_drag_done(void);
void ko_ios_keep_awake(bool on);
bool ko_ios_voiceover_is_on(void);
void ko_ios_page_text(const char *text, const char *page);
]]

-- Without a page turn for this long, the screen may go to sleep.
local AWAKE_S = 10 * 60

-- How long after a turn the pages around the new one are drawn: once its
-- animation is over, so that it doesn't stutter.
local AHEAD_S = 0.3

-- Swipes along the top and bottom that KOReader's gestures may be set to use.
local EDGE_SWIPES = {
    "one_finger_swipe_top_edge_left", "one_finger_swipe_top_edge_right",
    "one_finger_swipe_bottom_edge_left", "one_finger_swipe_bottom_edge_right",
}

local STYLES = { fade = 0, slide = 1, curl = 2 }

local ReaderNativePage = InputContainer:extend{}

function ReaderNativePage:init()
    self.sleep_func = function() ffi.C.ko_ios_keep_awake(false) end
    self.text_func = function() self:sendText() end
    self.drag_func = function() self:updateDrag() end
    self.ahead_func = function() self:drawAhead() end
    -- PageUp, PageDown, Left and Right are KOReader's already.
    self.key_events = {
        NextPage = { { { " ", "Down" } }, event = "GotoViewRel", args = 1 },
        PreviousPage = { { "Up" }, event = "GotoViewRel", args = -1 },
        PreviousPageShift = { { "Shift", " " }, event = "GotoViewRel", args = -1 },
    }
end

function ReaderNativePage.getStyle()
    return G_reader_settings:readSetting("page_turn_style") or "curl"
end

function ReaderNativePage:stayAwake()
    UIManager:unschedule(self.sleep_func)
    if G_reader_settings:nilOrTrue("stay_awake") then
        ffi.C.ko_ios_keep_awake(true)
        UIManager:scheduleIn(AWAKE_S, self.sleep_func)
    else
        ffi.C.ko_ios_keep_awake(false)
    end
end

function ReaderNativePage:onReaderReady()
    self.ready = true
    self.page = self.ui:getCurrentPage()
    self:stayAwake()
    NativeScreen.listen("page", function(event, values)
        if not self.ready then return end
        if event == "turn" then
            self.ui:handleEvent(Event:new("GotoViewRel", values.by))
        elseif event == "controls" then
            self.ui.nativebars:toggle()
        elseif event == "voiceover" then
            self:sendText()
        elseif event == "drag" then
            self:onDrag(values.left)
        elseif event == "drag_cancelled" then
            self:onDragCancelled()
        end
    end)
    NativeBridge:watchStack(self.drag_func)
    self:updateDrag()
    self:drawAheadSoon()
    self:sendTextSoon()
end

-- VoiceOver

function ReaderNativePage:getText()
    local document = self.ui.document
    local page = self.ui:getCurrentPage()
    if self.ui.rolling then
        local from = document:getXPointer()
        local to = self:isPaged() and document:getPageXPointer(page + document:getVisiblePageCount())
        if not to then
            to = document:getPageXPointer(page + 1) or document:getPageXPointer(document:getPageCount())
        end
        return document:getTextFromXPointers(from, to, false)
    end
    local lines = {}
    for _, line in ipairs(document:getPageTextBoxes(page) or {}) do
        local words = {}
        for _, word in ipairs(line) do table.insert(words, word.word) end
        table.insert(lines, table.concat(words, " "))
    end
    return table.concat(lines, "\n")
end

function ReaderNativePage:sendText()
    if not self.ready then return end
    if not ffi.C.ko_ios_voiceover_is_on() then
        ffi.C.ko_ios_page_text(nil, "")
        return
    end
    local ok, text = pcall(self.getText, self)
    text = ok and text and util.trim(text) or ""
    if text == "" then text = _("This page has no text.") end
    ffi.C.ko_ios_page_text(text, T(_("Page %1 of %2"), self.ui:getCurrentPage(), self.ui.document:getPageCount()))
end

function ReaderNativePage:sendTextSoon()
    UIManager:unschedule(self.text_func)
    UIManager:scheduleIn(0.1, self.text_func)
end

-- Swipes: PageTurn.swift moves a picture of the page with the finger, over the
-- page it goes to. So the page is turned when the swipe starts, and turned back
-- if the finger lets go early.

--- How far to go for a swipe to the left or right.
function ReaderNativePage:getSwipeDiff(left)
    if BD.flipDirectionIfMirroredUILayout(left and "west" or "east") == "east" then left = false else left = true end
    if self.ui.view.inverse_reading_order then left = not left end
    return left and 1 or -1
end

--- The page `diff` turns away, or nil at either end of the book.
function ReaderNativePage:getPageAt(diff)
    local document = self.ui.document
    local page = self.ui:getCurrentPage()
    for _i = 1, document:getVisiblePageNumberCount() do
        page = diff > 0 and document:getNextPage(page) or document:getPrevPage(page)
        if page <= 0 then return nil end
    end
    return page
end

function ReaderNativePage:canDrag()
    return self.ready and self.ui.rolling and self:isPaged() and self.getStyle() ~= "none"
        and G_reader_settings:nilOrFalse("page_turns_disable_swipe")
        -- These start like a swipe and go on in another direction.
        and G_reader_settings:nilOrFalse("multiswipes_enabled")
        and UIManager:getTopmostVisibleWidget() == self.ui
end

--- Tells the native side which swipes it can take. KOReader gets the others.
function ReaderNativePage:updateDrag()
    if not self:canDrag() then
        ffi.C.ko_ios_page_drag_allow(false, false, false)
        return
    end
    local gestures = self.ui.gestures and self.ui.gestures.gestures or {}
    local not_at_edges = false
    for _, name in ipairs(EDGE_SWIPES) do
        if gestures[name] and next(gestures[name]) then not_at_edges = true end
    end
    ffi.C.ko_ios_page_drag_allow(self:getPageAt(self:getSwipeDiff(true)) ~= nil,
        self:getPageAt(self:getSwipeDiff(false)) ~= nil, not_at_edges)
end

function ReaderNativePage:onDrag(left)
    self.drag_from = self.ui:getCurrentPage()
    self:turnUnderPicture(function()
        self.ui:handleEvent(Event:new("GotoViewRel", self:getSwipeDiff(left)))
    end)
end

function ReaderNativePage:onDragCancelled()
    local page = self.drag_from
    if page then
        self:turnUnderPicture(function() self.ui.rolling:_gotoPage(page) end)
    end
    -- The picture stays until the old page is back under it.
    ffi.C.ko_ios_page_drag_done()
end

function ReaderNativePage:turnUnderPicture(turn)
    self.dragging = true
    turn()
    self.dragging = false
    UIManager:forceRePaint()
end

-- Drawing ahead

function ReaderNativePage:drawAheadSoon()
    UIManager:unschedule(self.ahead_func)
    if self.ui.rolling then UIManager:scheduleIn(AHEAD_S, self.ahead_func) end
end

--- Draws the next page, then the previous one, each in a tick of its own.
function ReaderNativePage:drawAhead()
    local document = self.ui.document
    if not self.ready or not self:isPaged() or not document.drawPageAhead
            -- Pages are laid out as they're drawn, or the whole book is about to be.
            or self.ui.rolling.rendering_state or document:getPartialRerenderingsCount() > 0
            -- The clock in the book's header would be late.
            or document:getHeaderHeight() > 0
            or SDL.isInIOSBackground() then
        return
    end
    local pages = {}
    for _, diff in ipairs{ 1, -1 } do
        table.insert(pages, self:getPageAt(diff))
    end
    for _, page in ipairs(pages) do
        if document:drawPageAhead(page, pages) then
            UIManager:scheduleIn(0.02, self.ahead_func)
            return
        end
    end
end

function ReaderNativePage:onAppBackground()
    UIManager:unschedule(self.ahead_func)
    -- Several full-screen pictures, and iOS ends the largest apps first.
    if self.ui.document._dropPagesAhead then self.ui.document._dropPagesAhead() end
end

function ReaderNativePage:isPaged()
    if self.ui.paging then return not self.ui.view.page_scroll end
    return self.ui.view.view_mode == "page"
end

function ReaderNativePage:onPageUpdate(page)
    local from = self.page
    self.page = page
    if not self.ready or type(page) ~= "number" or page == from then return end
    self:stayAwake()
    self:sendTextSoon()
    self:updateDrag()
    self:drawAheadSoon()
    if self.dragging then return end
    -- The new page is decided but not drawn yet. Only turns to the next or
    -- previous page (or two) move, not jumps.
    local style = self.getStyle()
    if style ~= "none" and from and math.abs(page - from) <= 2 and self:isPaged() and not Device.screen_saver_mode then
        local forward = page > from
        if self.ui.view.inverse_reading_order then forward = not forward end
        local spread = self.ui.rolling and self.ui.document:getVisiblePageCount() == 2
        ffi.C.ko_ios_page_turn(STYLES[style] or 0, forward, spread or false)
    end
end

function ReaderNativePage:onPosUpdate()
    if not self.ready then return end
    self:stayAwake()
    self:sendTextSoon()
    self:updateDrag()
    self:drawAheadSoon()
end
ReaderNativePage.onAnnotationsModified = ReaderNativePage.onPosUpdate
ReaderNativePage.onAppForeground = ReaderNativePage.onPosUpdate

function ReaderNativePage:onDocumentRerendered()
    self.page = self.ui:getCurrentPage() -- numbered anew
    self:updateDrag()
    self:drawAheadSoon()
end

function ReaderNativePage:onCloseDocument()
    self.ready = false
    UIManager:unschedule(self.sleep_func)
    UIManager:unschedule(self.text_func)
    UIManager:unschedule(self.ahead_func)
    NativeBridge:unwatchStack(self.drag_func)
    ffi.C.ko_ios_page_drag_allow(false, false, false)
    ffi.C.ko_ios_keep_awake(false)
    ffi.C.ko_ios_page_text(nil, "")
end

return ReaderNativePage
