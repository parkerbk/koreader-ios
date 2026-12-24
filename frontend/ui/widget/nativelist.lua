--[[--
A list shown in a native iOS sheet (see platform/ios/NativeList.swift).

The widget sits in UIManager's stack, unpainted, like NativeTouchMenu: the
sheet steps aside while one of KOReader's own widgets is above it, and comes
back when that closes.

    local list = NativeList:new{
        key = "toc",             -- a new key resets expansion and scrolling
        title = "Contents",
        style = "tree",          -- rows carry depth; or "plain"
        rows = { { id = 1, text = "Chapter 1", trailing = "3", depth = 1 } },
        scroll_to = 1,
        searchable = true,
        row_actions = { { id = 1, title = "Delete", symbol = "trash", destructive = true } },
        swipe_actions = { 1 },
        menu = { { id = 1, title = "Classic list", symbol = "list.bullet" } },
        on_select = function(row_id) end,   -- the sheet has already gone
        on_action = function(action_id, row_id) end, -- row_id is 0 for menu items
    }
    UIManager:show(list)

By default a tap or Close takes the list down. With `stays_open = true` a tap
leaves the sheet up, and with `on_dismiss` set, Close calls it instead of
closing (the sheet has gone; `updateVisibility()` brings it back).

Change fields and call `list:update()` to refresh it in place.
--]]

local NativeBridge = require("ui/nativebridge")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Geom = require("ui/geometry")
local ffi = require("ffi")
local json = require("json")

ffi.cdef[[
void ko_ios_list_show(const char *json);
void ko_ios_list_set_visible(bool visible);
void ko_ios_list_close(void);
int32_t ko_ios_list_poll(int32_t *row, int32_t *action);
]]

local EV_SELECT, EV_ACTION, EV_DISMISSED = 1, 2, 3

local NativeList = WidgetContainer:extend{
    name = "nativelist",
    over_cover = true, -- see NativeScreen
    key = "list",
    title = "",
    style = "plain",
}

function NativeList:init()
    self.dimen = Geom:new{ w = 0, h = 0 }
    self.poll_row = ffi.new("int32_t[1]")
    self.poll_action = ffi.new("int32_t[1]")
    self.drain_func = function() self:drain() end
    self.stack_func = function() self:updateVisibility() end
end

function NativeList:paintTo() end

-- JSON has no empty array: leave empty lists out.
local function nonEmpty(t)
    if t and #t > 0 then return t end
end

function NativeList:update()
    -- A hidden list sends its rows when it comes back (updateVisibility).
    if self.closed or not self.sheet_visible then return end
    ffi.C.ko_ios_list_show(json.encode{
        key = self.key,
        title = self.title,
        subtitle = self.subtitle,
        style = self.style,
        rows = nonEmpty(self.rows),
        row_actions = nonEmpty(self.row_actions),
        swipe_actions = nonEmpty(self.swipe_actions),
        menu = nonEmpty(self.menu),
        searchable = self.searchable and true or false,
        stays_open = self.stays_open and true or false,
        scroll_to = self.scroll_to,
        empty = self.empty,
        dark = G_reader_settings:isTrue("night_mode"),
    })
end

--- Whether the sheet should be up: nothing KOReader draws is above it
-- (toasts can stay under it, and native dialogs show on top of it).
function NativeList:isOnTop()
    local n = 1
    local widget = UIManager:getNthTopWidget(n)
    while widget do
        if widget == self then
            return true
        end
        if not widget.toast and not widget.invisible and not widget.native_dialog_id then
            return false
        end
        n = n + 1
        widget = UIManager:getNthTopWidget(n)
    end
    return false
end

function NativeList:updateVisibility()
    if self.closed then return end
    local on_top = self:isOnTop()
    if on_top ~= self.sheet_visible then
        self.sheet_visible = on_top
        if on_top then
            -- There is one sheet: with lists stacked, the top one owns it.
            NativeList.owner = self
            -- Rows changed while hidden, or another list used the sheet.
            self:update()
            ffi.C.ko_ios_list_set_visible(true)
        elseif NativeList.owner == self then
            NativeList.owner = nil
            ffi.C.ko_ios_list_set_visible(false)
        end
    end
end

function NativeList:handleListEvent(event, row, action)
    if event == EV_DISMISSED then
        if self.on_dismiss then
            self.sheet_visible = false
            self.on_dismiss()
        else
            self:close()
        end
    elseif event == EV_SELECT and self.stays_open then
        if self.on_select then
            self.on_select(row)
        end
    elseif event == EV_SELECT then
        -- The sheet has dismissed itself: close before jumping, so the
        -- page repaints under nothing.
        self:close()
        if self.on_select then
            self.on_select(row)
        end
    elseif event == EV_ACTION then
        if self.on_action then
            self.on_action(action, row)
        end
    end
end

function NativeList:drain()
    -- With lists stacked, events belong to the one showing the sheet.
    if not self.sheet_visible then return end
    local event = ffi.C.ko_ios_list_poll(self.poll_row, self.poll_action)
    while event ~= 0 and not self.closed do
        self:handleListEvent(event, self.poll_row[0], self.poll_action[0])
        event = ffi.C.ko_ios_list_poll(self.poll_row, self.poll_action)
    end
end

function NativeList:close()
    if not self.closed then
        UIManager:close(self)
    end
end

function NativeList:onShow()
    NativeBridge:on(NativeBridge.LIST, self.drain_func)
    NativeBridge:watchStack(self.stack_func)
    self:updateVisibility()
    self:drain()
end

function NativeList:onCloseWidget()
    self.closed = true
    NativeBridge:off(NativeBridge.LIST, self.drain_func)
    NativeBridge:unwatchStack(self.stack_func)
    -- Leave the sheet alone if a list above this one has it.
    if NativeList.owner == self or NativeList.owner == nil then
        NativeList.owner = nil
        ffi.C.ko_ios_list_close()
    end
    if self.on_close then
        self.on_close()
    end
end

return NativeList
