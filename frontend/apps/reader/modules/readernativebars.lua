--[[--
The reader's native top and bottom bars on iOS (see platform/ios/ReaderBars.swift).

A tap in the middle of the page, or at its top or bottom, shows the bars. The
top bar goes back to the library and opens the table of contents, search,
bookmarks, the settings sheet and the main menu; the bottom bar shows the
chapter, a position slider, the page and the time left in the chapter.

Each button sends an event the reader already handles, so plugins listening
for them keep working. The menu and settings sheet stay one tap away: Aa and
More in the bars, and a swipe down from the top still opens the menu.
--]]

local Event = require("ui/event")
local NativeBridge = require("ui/nativebridge")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffi = require("ffi")
local json = require("json")
local T = require("ffi/util").template
local _ = require("gettext")

ffi.cdef[[
void ko_ios_bars_update(const char *json);
void ko_ios_bars_set_visible(bool visible);
int ko_ios_bars_poll(double *value);
void ko_ios_widget_reading(const char *path, const char *title, double percent, double seconds, int goal);
]]

-- Matches BarAction in ReaderBars.swift.
local ACTION_LIBRARY = 1
local ACTION_CONTENTS = 2
local ACTION_SEARCH = 3
local ACTION_BOOKMARK = 4
local ACTION_TYPOGRAPHY = 5
local ACTION_MENU = 6
local ACTION_GOTO_PROGRESS = 7
local ACTION_DISMISSED = 8
local ACTION_GOTO_PAGE = 9
local ACTION_READ_ALOUD = 10

-- What the read aloud button does, by the state of the voice (see ios_tts.m).
local READ_ALOUD = { [0] = "start", [1] = "pause", [2] = "resume" }

-- A tap in this part of the page shows the bars (as ratios of the screen).
local CENTER = { x = 1/3, y = 1/4, w = 1/3, h = 1/2 }

local ReaderNativeBars = WidgetContainer:extend{
    name = "nativebars",
    visible = false,
}

function ReaderNativeBars:init()
    self.poll_value = ffi.new("double[1]")
    self.drain_func = function() self:drain() end
    self.stack_func = function() self:onStackChanged() end
    NativeBridge:on(NativeBridge.BARS, self.drain_func)
    NativeBridge:watchStack(self.stack_func)
end

function ReaderNativeBars:onReaderReady()
    require("ui/pageappearance"):matchBezel(true)
    self:takeOverTaps()
end

--- Points the reader's menu, settings and status line taps at the bars, and
-- makes a tap in the middle of the page show them instead of turning it.
function ReaderNativeBars:takeOverTaps()
    local bars = self
    local ui = self.ui
    if ui.menu then
        ui.menu.onTapShowMenu = function() return bars:toggle() end
    end
    if ui.config then
        ui.config.onTapShowConfigMenu = function() return bars:toggle() end
    end
    if ui.footer then
        -- Tapping where the hidden status line would be used to bring it back.
        -- Someone who turned it on keeps KOReader's taps on it.
        local tap_footer = ui.footer.TapFooter
        ui.footer.TapFooter = function(footer, ges)
            if not footer.view.footer_visible then
                return bars:toggle()
            end
            return tap_footer(footer, ges)
        end
    end
    -- Readers re-register their page-turn zones when settings change, which
    -- replaces the handler wrapped below, so wrap it again each time.
    if not ui.native_bars_register then
        local register = ui.registerTouchZones
        ui.native_bars_register = register
        ui.registerTouchZones = function(this, zones)
            register(this, zones)
            bars:wrapForwardTap()
        end
    end
    self:wrapForwardTap()
end

function ReaderNativeBars:wrapForwardTap()
    local zone = self.ui._zones and self.ui._zones.tap_forward
    if not zone or zone.native_bars_wrapped then return end
    local turn_page = zone.handler
    zone.handler = function(ges)
        if ges and ges.pos and self:isCenter(ges.pos) then
            return self:toggle()
        end
        return turn_page(ges)
    end
    zone.native_bars_wrapped = true
end

function ReaderNativeBars:isCenter(pos)
    local Screen = require("device").screen
    local w, h = Screen:getWidth(), Screen:getHeight()
    return pos.x >= w * CENTER.x and pos.x < w * (CENTER.x + CENTER.w)
        and pos.y >= h * CENTER.y and pos.y < h * (CENTER.y + CENTER.h)
end

function ReaderNativeBars:toggle()
    self:setVisible(not self.visible)
    return true
end

function ReaderNativeBars:setVisible(visible)
    if visible == self.visible then return end
    self.visible = visible
    if visible then
        self:update()
    end
    ffi.C.ko_ios_bars_set_visible(visible)
end

--- Sends what the bars show.
function ReaderNativeBars:update()
    if not self.visible or not self.ui.document then return end
    local ui = self.ui
    local pageno = ui:getCurrentPage()
    local pages = ui.document:getPageCount()
    local snapshot = {
        title = ui.doc_props and ui.doc_props.display_title or "",
        chapter = ui.toc and ui.toc:getTocTitleByPage(pageno) or "",
        page = self:pageText(pageno, pages),
        progress = pages > 0 and pageno / pages or 0,
        time_left = self:timeLeftText(pageno),
        bookmarked = ui.view.dogear_visible and true or false,
        night = G_reader_settings:isTrue("night_mode"),
        read_aloud = ui.readaloud and ui.readaloud.source and READ_ALOUD[ui.readaloud:getState()],
    }
    ffi.C.ko_ios_bars_update(json.encode(snapshot))
end

function ReaderNativeBars:pageText(pageno, pages)
    local pagemap = self.ui.pagemap
    if pagemap and pagemap:wantsPageLabels() then
        local label = pagemap:getCurrentPageLabel(true)
        local last = pagemap:getLastPageLabel(true)
        if label and last then
            return T(_("Page %1 of %2"), label, last)
        end
    end
    local document = self.ui.document
    if document:hasHiddenFlows() then
        local flow = document:getPageFlow(pageno)
        return T(_("Page %1 of %2"), document:getPageNumberInFlow(pageno),
            document:getTotalPagesInFlow(flow))
    end
    return T(_("Page %1 of %2"), pageno, pages)
end

function ReaderNativeBars:timeLeftText(pageno)
    local statistics = self.ui.statistics
    if not statistics or not statistics.getTimeForPages then return "" end
    -- Until there's a reading speed, the estimate would be 00:00.
    local avg_time = statistics.avg_time
    if not avg_time or avg_time ~= avg_time or avg_time <= 0 then return "" end
    local left = self.ui.toc and self.ui.toc:getChapterPagesLeft(pageno, true)
    local in_chapter = left ~= nil and left > 0
    if not in_chapter then
        -- On a chapter's last page, the book's remainder says more than 00:00.
        left = self.ui.document:getTotalPagesLeft(pageno)
    end
    if not left or left <= 0 then return "" end
    if left * avg_time < 60 then
        -- The clock format would read 00:00.
        return in_chapter and _("Under a minute left in chapter") or _("Under a minute left in book")
    end
    local minutes = math.floor(left * avg_time / 60 + 0.5)
    local time
    if minutes < 60 then
        time = T(_("%1 min"), minutes)
    elseif minutes < 600 then
        time = T(_("%1 hr %2 min"), math.floor(minutes / 60), minutes % 60)
    else
        time = T(_("%1 hr"), math.floor(minutes / 60 + 0.5))
    end
    if in_chapter then
        return T(_("%1 left in chapter"), time)
    end
    return T(_("%1 left in book"), time)
end

function ReaderNativeBars:drain()
    local action = ffi.C.ko_ios_bars_poll(self.poll_value)
    while action ~= 0 do
        self:handleAction(action, self.poll_value[0])
        action = ffi.C.ko_ios_bars_poll(self.poll_value)
    end
end

function ReaderNativeBars:handleAction(action, value)
    if action ~= ACTION_BOOKMARK and action ~= ACTION_GOTO_PROGRESS then
        -- The bars hid themselves.
        self.visible = false
    end
    local ui = self.ui
    if action == ACTION_LIBRARY then
        ui:handleEvent(Event:new("Home"))
    elseif action == ACTION_CONTENTS then
        ui:handleEvent(Event:new("ShowToc"))
    elseif action == ACTION_SEARCH then
        ui:handleEvent(Event:new("ShowFulltextSearchInput"))
    elseif action == ACTION_BOOKMARK then
        ui:handleEvent(Event:new("ToggleBookmark"))
        UIManager:nextTick(function() self:update() end)
    elseif action == ACTION_TYPOGRAPHY then
        require("apps/reader/modules/readernativeappearance"):show(ui)
    elseif action == ACTION_MENU then
        ui:handleEvent(Event:new("ShowMenu"))
    elseif action == ACTION_GOTO_PROGRESS then
        ui:handleEvent(Event:new("GotoPercent", value * 100))
    elseif action == ACTION_GOTO_PAGE then
        ui:handleEvent(Event:new("ShowGotoDialog"))
    elseif action == ACTION_READ_ALOUD then
        ui:handleEvent(Event:new("ToggleReadAloud"))
    end
end

--- Steps aside when a KOReader widget opens over the book.
function ReaderNativeBars:onStackChanged()
    if not self.visible then return end
    local top = UIManager:getTopmostVisibleWidget()
    if top and top ~= self.ui and not top.toast and not top.native_dialog_id then
        self:setVisible(false)
    end
end

function ReaderNativeBars:onPageUpdate()
    self:update()
end

function ReaderNativeBars:onPosUpdate()
    self:update()
end

--- Tells the Continue Reading widget where this book is (see WidgetFeed.swift).
-- By now the statistics have been saved, so today's minutes are right.
function ReaderNativeBars:onAppBackground()
    local document = self.ui.document
    if not document then return end
    local pages = document:getPageCount()
    local today = require("ui/readingstats").getToday()
    ffi.C.ko_ios_widget_reading(document.file, self.ui.doc_props and self.ui.doc_props.display_title or "",
        pages > 0 and self.ui:getCurrentPage() / pages or 0, today.seconds, today.goal)
end

function ReaderNativeBars:onCloseDocument()
    self:setVisible(false)
end

function ReaderNativeBars:onCloseWidget()
    require("ui/pageappearance"):matchBezel(false)
    self:setVisible(false)
    NativeBridge:off(NativeBridge.BARS, self.drain_func)
    NativeBridge:unwatchStack(self.stack_func)
end

return ReaderNativeBars
