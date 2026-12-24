--[[--
What the page does on iOS beyond KOReader: page-turn animation, keeping the
screen on while reading, page turns from a keyboard, and the page's text for
VoiceOver.
--]]

local Device = require("device")
local InputContainer = require("ui/widget/container/inputcontainer")
local Event = require("ui/event")
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

ffi.cdef[[
void ko_ios_page_turn(int style, bool forward, bool spread);
void ko_ios_keep_awake(bool on);
bool ko_ios_voiceover_is_on(void);
void ko_ios_page_text(const char *text, const char *page);
]]

-- Without a page turn for this long, the screen may go to sleep.
local AWAKE_S = 10 * 60

local STYLES = { fade = 0, slide = 1, curl = 2 }

local ReaderNativePage = InputContainer:extend{}

function ReaderNativePage:init()
    self.sleep_func = function() ffi.C.ko_ios_keep_awake(false) end
    self.text_func = function() self:sendText() end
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
        end
    end)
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
end
ReaderNativePage.onAnnotationsModified = ReaderNativePage.onPosUpdate
ReaderNativePage.onAppForeground = ReaderNativePage.onPosUpdate

function ReaderNativePage:onDocumentRerendered()
    self.page = self.ui:getCurrentPage() -- numbered anew
end

function ReaderNativePage:onCloseDocument()
    self.ready = false
    UIManager:unschedule(self.sleep_func)
    UIManager:unschedule(self.text_func)
    ffi.C.ko_ios_keep_awake(false)
    ffi.C.ko_ios_page_text(nil, "")
end

return ReaderNativePage
