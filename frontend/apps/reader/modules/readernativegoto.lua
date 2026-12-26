--[[--
Go to a page in a native sheet (platform/ios/GotoSheet.swift), in place of
ReaderGoto's input dialog and SkimToWidget.

The sheet has a page field (a page number, a page label, +n/-n, or n%), a
slider that turns the page as it moves, and previous/next buttons. The widget
sits on UIManager's stack, unpainted, while the sheet is up, so the page under
it repaints as it changes.
--]]

local Event = require("ui/event")
local Geom = require("ui/geometry")
local NativeBridge = require("ui/nativebridge")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffi = require("ffi")
local json = require("json")
local _ = require("gettext")
local T = require("ffi/util").template

ffi.cdef[[
void ko_ios_goto_show(const char *json);
void ko_ios_goto_close(void);
int32_t ko_ios_goto_poll(int32_t *number, char *text, int32_t cap);
]]

local EV_SLIDE, EV_SUBMIT, EV_PIN, EV_GOTO_PINNED, EV_BACK, EV_DISMISSED, EV_STEP, EV_PAGES = 1, 2, 3, 4, 5, 6, 7, 8
local TEXT_CAP = 256

local ReaderNativeGoto = WidgetContainer:extend{
    name = "readernativegoto",
    covers_fullscreen = false,
    ui = nil,
    goto_module = nil, -- the ReaderGoto that opened it
}

function ReaderNativeGoto:init()
    self.dimen = Geom:new{ w = 0, h = 0 }
    self.poll_number = ffi.new("int32_t[1]")
    self.poll_text = ffi.new("char[?]", TEXT_CAP)
    self.drain_func = function() self:drain() end
    self.start_page = self.ui:getCurrentPage()
end

function ReaderNativeGoto:paintTo() end

function ReaderNativeGoto:snapshot()
    local ui = self.ui
    local document = ui.document
    local page = ui:getCurrentPage()
    local pages = document:getPageCount()
    local percent = pages > 0 and math.floor(page / pages * 100 + 0.5) or 0
    local label, start_label, status
    local pagemap = ui.pagemap
    if pagemap and pagemap:wantsPageLabels() then
        label = pagemap:getCurrentPageLabel(true)
        status = T(_("Page %1 of %2 · %3%"), label, pagemap:getLastPageLabel(true), percent)
        start_label = self.start_label
    else
        status = T(_("Page %1 of %2 · %3%"), page, pages, percent)
    end
    local chapter = ui.toc and ui.toc:getTocTitleByPage(page) or nil
    return {
        page = page,
        pages = pages,
        label = label,
        status = status,
        chapter = chapter ~= "" and chapter or nil,
        start_page = self.start_page,
        start_label = start_label,
        has_pinned = ui.doc_settings:has("pinned_page"),
        dark = G_reader_settings:isTrue("night_mode"),
    }
end

function ReaderNativeGoto:update()
    if self.closed then return end
    ffi.C.ko_ios_goto_show(json.encode(self:snapshot()))
end

function ReaderNativeGoto:onShow()
    local pagemap = self.ui.pagemap
    if pagemap and pagemap:wantsPageLabels() then
        self.start_label = pagemap:getCurrentPageLabel(true)
    end
    -- Going back from the link stack returns here, as from the go-to dialog.
    self.ui.link:addCurrentLocationToStack()
    NativeBridge:on(NativeBridge.GOTO, self.drain_func)
    self:update()
end

function ReaderNativeGoto:gotoPage(page)
    if page ~= self.ui:getCurrentPage() then
        self.ui:handleEvent(Event:new("GotoPage", page))
    end
end

function ReaderNativeGoto:drain()
    -- While the slider moves only the last position matters.
    local slide_to
    local event = ffi.C.ko_ios_goto_poll(self.poll_number, self.poll_text, TEXT_CAP)
    while event ~= 0 and not self.closed do
        local number = self.poll_number[0]
        if event == EV_SLIDE then
            slide_to = number
        else
            if slide_to then
                self:gotoPage(slide_to)
                slide_to = nil
            end
            self:handleGotoEvent(event, number, ffi.string(self.poll_text))
        end
        event = ffi.C.ko_ios_goto_poll(self.poll_number, self.poll_text, TEXT_CAP)
    end
    if slide_to and not self.closed then
        self:gotoPage(slide_to)
    end
    -- Wait for the page to settle before reading it back.
    UIManager:nextTick(function() self:update() end)
end

function ReaderNativeGoto:handleGotoEvent(event, number, text)
    local goto_module = self.goto_module
    if event == EV_SUBMIT then
        local before = self.ui:getCurrentPage()
        local percent = text:match("^%s*([%d%.]+)%s*%%%s*$")
        if percent then
            goto_module:gotoPercent(tonumber(percent))
        else
            goto_module:gotoPage(text)
        end
        if self.ui:getCurrentPage() == before then
            UIManager:show(require("ui/widget/notification"):new{
                text = T(_("No page %1."), text),
            })
        end
    elseif event == EV_STEP then
        self.ui:handleEvent(Event:new("GotoRelativePage", number))
    elseif event == EV_PIN then
        goto_module:onPinPage()
    elseif event == EV_GOTO_PINNED then
        goto_module:onGoToPinnedPage()
    elseif event == EV_BACK then
        self:gotoPage(self.start_page)
    elseif event == EV_PAGES then
        self:close()
        self.ui:handleEvent(Event:new("ShowPageBrowser"))
    elseif event == EV_DISMISSED then
        self:close(true)
    end
end

function ReaderNativeGoto:close(from_sheet)
    if self.closed then return end
    self.from_sheet = from_sheet
    UIManager:close(self)
end

function ReaderNativeGoto:onCloseWidget()
    self.closed = true
    NativeBridge:off(NativeBridge.GOTO, self.drain_func)
    if not self.from_sheet then
        ffi.C.ko_ios_goto_close()
    end
    if self.goto_module and self.goto_module.native_goto == self then
        self.goto_module.native_goto = nil
    end
end

return ReaderNativeGoto
