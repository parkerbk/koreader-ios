--[[--
What the page does on iOS beyond KOReader: page-turn animation, keeping the
screen on while reading, and page turns from a keyboard.
--]]

local Device = require("device")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")

ffi.cdef[[
void ko_ios_page_turn(bool slide, bool forward);
void ko_ios_keep_awake(bool on);
]]

-- Without a page turn for this long, the screen may go to sleep.
local AWAKE_S = 10 * 60

local ReaderNativePage = InputContainer:extend{}

function ReaderNativePage:init()
    self.sleep_func = function() ffi.C.ko_ios_keep_awake(false) end
    -- PageUp, PageDown, Left and Right are KOReader's already.
    self.key_events = {
        NextPage = { { { " ", "Down" } }, event = "GotoViewRel", args = 1 },
        PreviousPage = { { "Up" }, event = "GotoViewRel", args = -1 },
        PreviousPageShift = { { "Shift", " " }, event = "GotoViewRel", args = -1 },
    }
end

function ReaderNativePage.getStyle()
    return G_reader_settings:readSetting("page_turn_style") or "slide"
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
    -- The new page is decided but not drawn yet. Only turns to the next or
    -- previous page (or two) move, not jumps.
    local style = self.getStyle()
    if style ~= "none" and from and math.abs(page - from) <= 2 and self:isPaged() and not Device.screen_saver_mode then
        local forward = page > from
        if self.ui.view.inverse_reading_order then forward = not forward end
        ffi.C.ko_ios_page_turn(style == "slide", forward)
    end
end

function ReaderNativePage:onPosUpdate()
    if self.ready then self:stayAwake() end
end
ReaderNativePage.onAnnotationsModified = ReaderNativePage.onPosUpdate
ReaderNativePage.onAppForeground = ReaderNativePage.onPosUpdate

function ReaderNativePage:onDocumentRerendered()
    self.page = self.ui:getCurrentPage() -- numbered anew
end

function ReaderNativePage:onCloseDocument()
    self.ready = false
    UIManager:unschedule(self.sleep_func)
    ffi.C.ko_ios_keep_awake(false)
end

return ReaderNativePage
