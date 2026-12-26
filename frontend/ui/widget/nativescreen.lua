--[[--
A native iOS screen that Lua feeds and listens to (platform/ios/NativeScreen.swift).

    local screen = NativeScreen:new{
        screen = "appearance",           -- a name NativeScreen.swift knows
        snapshot = function() return { ... } end,
        on_event = function(event, values) end,
        on_close = function() end,       -- optional
    }
    UIManager:show(screen)

The widget sits on UIManager's stack, unpainted, while the screen is up. The
screen steps aside while one of KOReader's own widgets is above it, and comes
back when that closes. `update()` sends a fresh snapshot.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local NativeBridge = require("ui/nativebridge")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffi = require("ffi")
local json = require("json")
local logger = require("logger")

ffi.cdef[[
void ko_ios_screen_update(const char *name, const char *json, bool dark);
void ko_ios_screen_set_visible(const char *name, bool visible);
const char *ko_ios_screen_next_event(void);
]]

local NativeScreen = WidgetContainer:extend{
    name = "nativescreen",
    screen = nil,
    shown = {}, -- screen name -> widget, for passing events on
    listeners = {}, -- the same for what isn't a screen: name -> function
}

-- One queue serves every screen, so one handler empties it.
local function drain()
    while true do
        local event = ffi.C.ko_ios_screen_next_event()
        if event == nil then break end
        local ok, values = pcall(json.decode, ffi.string(event))
        local widget = ok and NativeScreen.shown[values.screen]
        if widget then
            widget:handleScreenEvent(values.event, values)
        elseif ok and NativeScreen.listeners[values.screen] then
            NativeScreen.listeners[values.screen](values.event, values)
        end
    end
end

--- Takes events from native code that has no screen, such as iCloud's.
function NativeScreen.listen(name, fn)
    NativeScreen.listeners[name] = fn
    NativeBridge:on(NativeBridge.SCREEN, drain)
end

function NativeScreen:init()
    self.dimen = Geom:new{ w = 0, h = 0 }
    self.stack_func = function() self:updateVisibility() end
end

--- A cover hides all of KOReader's own drawing, so there's none under it: a blank
-- page, which nothing of can show through or at an edge.
function NativeScreen:paintTo(bb)
    if self.covers_fullscreen then
        bb:paintRect(0, 0, bb:getWidth(), bb:getHeight(), Blitbuffer.COLOR_WHITE)
    end
end

function NativeScreen:update()
    -- A hidden screen gets its snapshot when it comes back.
    if self.closed or not self.sheet_visible then return end
    ffi.C.ko_ios_screen_update(self.screen, json.encode(self.snapshot()),
        G_reader_settings:isTrue("night_mode"))
end

--- Updates once, however many things changed this tick.
function NativeScreen:updateSoon()
    if self.update_scheduled then return end
    self.update_scheduled = true
    UIManager:nextTick(function()
        self.update_scheduled = false
        self:update()
    end)
end

--- Whether nothing KOReader draws is above it. Toasts, native dialogs and
-- other native screens can be: they show on top of it by themselves.
function NativeScreen:isOnTop()
    local n = 1
    local widget = UIManager:getNthTopWidget(n)
    while widget do
        if widget == self then return true end
        if not widget.toast and not widget.invisible and not widget.native_dialog_id
                and not (self.is_cover and widget.over_cover) then
            return false
        end
        n = n + 1
        widget = UIManager:getNthTopWidget(n)
    end
    return false
end

function NativeScreen:updateVisibility()
    if self.closed then return end
    local on_top = self:isOnTop()
    if on_top == self.sheet_visible then return end
    self.sheet_visible = on_top
    if self.is_cover then
        self.covers_fullscreen = on_top
        UIManager:setDirty("all", "ui")
    end
    if on_top then
        self:update()
    end
    ffi.C.ko_ios_screen_set_visible(self.screen, on_top)
end

function NativeScreen:handleScreenEvent(event, values)
    if event == "dismissed" then
        self.sheet_visible = false
        self:close()
        return
    end
    local ok, err = xpcall(self.on_event, debug.traceback, event, values)
    if not ok then
        logger.err("nativescreen:", self.screen, event, err)
    end
end

-- Night mode changed, from wherever: the screen follows it.
function NativeScreen:onSetNightMode()
    self:updateSoon()
end
NativeScreen.onToggleNightMode = NativeScreen.onSetNightMode

function NativeScreen:close()
    if not self.closed then
        UIManager:close(self)
    end
end

function NativeScreen:onShow()
    NativeScreen.shown[self.screen] = self
    NativeBridge:on(NativeBridge.SCREEN, drain)
    NativeBridge:watchStack(self.stack_func)
    self:updateVisibility()
end

function NativeScreen:onCloseWidget()
    self.closed = true
    NativeBridge:unwatchStack(self.stack_func)
    if NativeScreen.shown[self.screen] == self then
        NativeScreen.shown[self.screen] = nil
        ffi.C.ko_ios_screen_set_visible(self.screen, false)
    end
    if self.on_close then
        self.on_close()
    end
end

return NativeScreen
