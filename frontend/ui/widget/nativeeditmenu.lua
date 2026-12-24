--[[--
The system edit menu at a selection on the page (see
platform/ios/EditMenu.swift), in place of a ButtonDialog of text actions.

The widget sits on UIManager's stack, unpainted, for as long as the menu is up.
A tap, hold or swipe anywhere on the page closes it, as tapping outside a
ButtonDialog does.

    local menu = NativeEditMenu:new{
        rect = Geom:new{ x = 10, y = 200, w = 300, h = 40 }, -- screen pixels
        items = {
            { title = "Copy", callback = function() end },
            { title = "Delete", destructive = true, callback = function() end },
        },
        on_dismiss = function() end, -- closed without choosing an item
    }
    UIManager:show(menu)

When an item is chosen the menu has gone: the widget closes, then calls the
item's callback.
--]]

local Device = require("device")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local NativeBridge = require("ui/nativebridge")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local json = require("json")
local Screen = Device.screen

ffi.cdef[[
void ko_ios_editmenu_show(const char *json);
void ko_ios_editmenu_dismiss(int32_t menu);
int32_t ko_ios_editmenu_poll(int32_t *menu, int32_t *item);
]]

local EV_SELECT, EV_DISMISSED = 1, 2

-- Each menu gets its own number, so events from one that's going away
-- aren't taken for the next one's.
local next_menu_id = 0
local open_menus = {} -- menu id -> widget

local poll_menu = ffi.new("int32_t[1]")
local poll_item = ffi.new("int32_t[1]")

-- One drain for every menu, so a menu going away doesn't eat the events of
-- the one after it.
local function drain()
    local event = ffi.C.ko_ios_editmenu_poll(poll_menu, poll_item)
    while event ~= 0 do
        local menu = open_menus[poll_menu[0]]
        if menu then
            menu:handleMenuEvent(event, poll_item[0])
        end
        event = ffi.C.ko_ios_editmenu_poll(poll_menu, poll_item)
    end
end

local NativeEditMenu = InputContainer:extend{
    name = "nativeeditmenu",
    covers_fullscreen = false,
    items = nil,
    rect = nil,
    on_dismiss = nil,
}

function NativeEditMenu.wanted()
    return Device:hasNativeMenu()
end

function NativeEditMenu:init()
    next_menu_id = next_menu_id + 1
    self.menu_id = next_menu_id
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local range = self.dimen
    self.ges_events = {
        TapOutside = { GestureRange:new{ ges = "tap", range = range } },
        HoldOutside = { GestureRange:new{ ges = "hold", range = range } },
        SwipeOutside = { GestureRange:new{ ges = "swipe", range = range } },
    }
end

function NativeEditMenu:paintTo() end

function NativeEditMenu:onShow()
    open_menus[self.menu_id] = self
    NativeBridge:on(NativeBridge.EDIT_MENU, drain)
    local items = {}
    for i, item in ipairs(self.items) do
        table.insert(items, {
            id = i,
            title = item.title,
            symbol = item.symbol,
            destructive = item.destructive or nil,
        })
    end
    local rect = self.rect or Geom:new{ x = self.dimen.w / 2, y = self.dimen.h / 2, w = 1, h = 1 }
    -- KOReader's screen lies within the safe area, the menu's view doesn't.
    local SDL = require("ffi/SDL3")
    ffi.C.ko_ios_editmenu_show(json.encode{
        menu = self.menu_id,
        items = items,
        x = rect.x + SDL.safe_left,
        y = rect.y + SDL.safe_top,
        w = rect.w,
        h = rect.h,
        screen_w = Screen:getWidth() + SDL.safe_left + SDL.safe_right,
        screen_h = Screen:getHeight() + SDL.safe_top + SDL.safe_bottom,
        dark = G_reader_settings:isTrue("night_mode"),
    })
end

function NativeEditMenu:handleMenuEvent(event, item_id)
    if self.done then return end
    if event == EV_SELECT then
        local item = self.items[item_id]
        self:finish()
        if item and item.callback then
            item.callback()
        end
    elseif event == EV_DISMISSED then
        self:dismissed()
    end
end

--- Closes the widget; the native menu has gone, or is told to go.
function NativeEditMenu:finish()
    if self.done then return end
    self.done = true
    UIManager:close(self)
end

function NativeEditMenu:dismissed()
    if self.done then return end
    self:finish()
    if self.on_dismiss then
        self.on_dismiss()
    end
end

function NativeEditMenu:onTapOutside()
    self:dismissed()
    return true
end
NativeEditMenu.onHoldOutside = NativeEditMenu.onTapOutside
NativeEditMenu.onSwipeOutside = NativeEditMenu.onTapOutside

function NativeEditMenu:onCloseWidget()
    self.done = true
    open_menus[self.menu_id] = nil
    if next(open_menus) == nil then
        NativeBridge:off(NativeBridge.EDIT_MENU, drain)
    end
    ffi.C.ko_ios_editmenu_dismiss(self.menu_id)
end

return NativeEditMenu
