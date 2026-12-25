--[[--
Runs native screens' handlers when they have something for Lua (iOS only).

A native screen queues what the user did and calls `ko_ios_bridge_notify` with
its channel (platform/ios/NativeBridge.swift). That posts an SDL user event,
which the SDL device passes here; @{drain} then runs the handlers of the
channels with work, and each handler empties its screen's own queue.

Native sheets also need to know when a KOReader widget opens or closes above
them, so they can step aside: @{watchStack} handlers run on the tick after
UIManager shows or closes a widget.
]]

local bit = require("bit")
local ffi = require("ffi")

ffi.cdef[[
uint32_t ko_ios_bridge_take(void);
]]

local NativeBridge = {
    -- Channels are bits, and match the ones the native screens notify.
    MENU = 1,   -- ios_menu.m: the menu and settings sheets
    DIALOG = 2, -- ios_dialog.m: alerts and forms
    BARS = 4,   -- ReaderBars.swift: the reader's top and bottom bars
    LIST = 8,   -- NativeList.swift: table of contents, bookmarks, search results
    EDIT_MENU = 16, -- EditMenu.swift: the edit menu at a selection
    GOTO = 32,  -- GotoSheet.swift: go to a page
    RICH = 64,  -- RichSheet.swift: footnotes, Wikipedia results
    SCREEN = 128, -- NativeScreen.swift: appearance, library, iCloud, statistics
    SYSTEM = 256, -- SystemAppearance in AppearanceSheet.swift: iOS went light or dark
    SPEECH = 512, -- ios_tts.m: the voice is at another word

    handlers = {}, -- channel -> { [fn] = true }
    stack_watchers = {}, -- fn -> true
    stack_check_scheduled = false,
}

--- Runs `fn` whenever `channel` has work, until @{off} is called with it.
function NativeBridge:on(channel, fn)
    local set = self.handlers[channel]
    if not set then
        set = {}
        self.handlers[channel] = set
    end
    set[fn] = true
end

function NativeBridge:off(channel, fn)
    local set = self.handlers[channel]
    if set then
        set[fn] = nil
    end
end

--- Called by the SDL device when the native side posts its wake-up event.
function NativeBridge:drain()
    local pending = ffi.C.ko_ios_bridge_take()
    if pending == 0 then return end
    for channel, set in pairs(self.handlers) do
        if bit.band(pending, channel) ~= 0 then
            -- Copied, since a handler may close its screen and call off().
            local fns = {}
            for fn in pairs(set) do
                table.insert(fns, fn)
            end
            for _, fn in ipairs(fns) do
                fn()
            end
        end
    end
end

--- Runs `fn` after widgets are shown or closed, until @{unwatchStack}.
function NativeBridge:watchStack(fn)
    self.stack_watchers[fn] = true
end

function NativeBridge:unwatchStack(fn)
    self.stack_watchers[fn] = nil
end

--- Called by UIManager before it shows or closes a widget.
function NativeBridge:stackChanged()
    if self.stack_check_scheduled or not next(self.stack_watchers) then
        return
    end
    self.stack_check_scheduled = true
    -- UIManager calls this before it changes the stack: look once it has.
    require("ui/uimanager"):nextTick(function()
        self.stack_check_scheduled = false
        local fns = {}
        for fn in pairs(self.stack_watchers) do
            table.insert(fns, fn)
        end
        for _, fn in ipairs(fns) do
            fn()
        end
    end)
end

return NativeBridge
