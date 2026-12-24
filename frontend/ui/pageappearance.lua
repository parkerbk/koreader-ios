--[[--
The page's background, text softness and automatic night mode on iOS.

Settings:

- `page_tint`: the day background as "RRGGBB", nil for white (also set by the
  Page color menu).
- `page_tint_night`: the night background, nil for black.
- `page_softness`: 0 to 0.6, how far the text fades toward the background.
- `auto_night`: nil, "system", "sun" or "hours".
- `auto_night_from`, `auto_night_to`: minutes after midnight, for "hours".
- `auto_night_last`: what the schedule last asked for. Night mode only follows
  the schedule when that changes, so switching it by hand holds until the next
  change, as it does in iOS.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Event = require("ui/event")
local NativeBridge = require("ui/nativebridge")
local ffi = require("ffi")

ffi.cdef[[
int32_t ko_ios_system_is_dark(void);
bool ko_ios_app_is_active(void);
]]

local DEFAULT_FROM, DEFAULT_TO = 21 * 60, 7 * 60

local PageAppearance = {}

local function rgb(hex)
    return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
end

function PageAppearance:getBackground(night)
    if night then
        return G_reader_settings:readSetting("page_tint_night") or "000000"
    end
    return G_reader_settings:readSetting("page_tint") or "FFFFFF"
end

function PageAppearance:setBackground(night, hex)
    if night then
        G_reader_settings:saveSetting("page_tint_night", hex ~= "000000" and hex or nil)
    else
        G_reader_settings:saveSetting("page_tint", hex ~= "FFFFFF" and hex or nil)
    end
end

function PageAppearance:getSoftness()
    return G_reader_settings:readSetting("page_softness") or 0
end

--- The color to multiply the page by, and how much to lighten it first. Nil
-- when the page stays as it's drawn, black on white.
-- Night mode inverts the page after this, so a night background goes in inverted.
function PageAppearance:getTint()
    local night = G_reader_settings:isTrue("night_mode")
    local hex = self:getBackground(night)
    local softness = self:getSoftness()
    if softness == 0 and hex == (night and "000000" or "FFFFFF") then return end
    local r, g, b = rgb(hex)
    if night then
        r, g, b = 255 - r, 255 - g, 255 - b
    end
    return Blitbuffer.ColorRGB24(r, g, b), softness
end

--- Has the strips beside the page, in the screen's safe area, match it.
function PageAppearance:matchBezel(on)
    local Screen = require("device").screen
    Screen.bezel_color = on and function()
        return rgb(self:getBackground(G_reader_settings:isTrue("night_mode")))
    end or nil
end

-- Automatic night mode

local SunTime
--- Sunrise and sunset today, in minutes after midnight. Nil without a location,
-- or where the sun doesn't rise or set today.
function PageAppearance:getSunTimes()
    local latitude = G_reader_settings:readSetting("autowarmth_latitude")
    local longitude = G_reader_settings:readSetting("autowarmth_longitude")
    if not latitude or not longitude then return end
    -- A copy of its own: AutoWarmth's keeps state in the module.
    SunTime = SunTime or dofile("plugins/autowarmth.koplugin/suntime.lua")
    SunTime:setPosition("", latitude, longitude, SunTime:getTimezoneOffset(),
        G_reader_settings:readSetting("autowarmth_altitude") or 0, true)
    SunTime:setAdvanced()
    SunTime:setDate()
    SunTime:calculateTimes()
    if not SunTime.rise or not SunTime.set then return end
    return math.floor(SunTime.rise * 60 + 0.5) % 1440, math.floor(SunTime.set * 60 + 0.5) % 1440
end

function PageAppearance:getHours()
    return G_reader_settings:readSetting("auto_night_from") or DEFAULT_FROM,
        G_reader_settings:readSetting("auto_night_to") or DEFAULT_TO
end

--- Whether `now` is in the night that runs from `from` to `to`, which can cross
-- midnight. All in minutes after midnight.
function PageAppearance.isWithin(now, from, to)
    if from == to then return false end
    if from < to then
        return now >= from and now < to
    end
    return now >= from or now < to
end

--- Whether it should be night now. Nil when nothing decides it.
function PageAppearance:isNightNow()
    local mode = G_reader_settings:readSetting("auto_night")
    if mode == "system" then
        local dark = ffi.C.ko_ios_system_is_dark()
        if dark < 0 then return end
        return dark == 1
    end
    local from, to
    if mode == "hours" then
        from, to = self:getHours()
    elseif mode == "sun" then
        local rise, set = self:getSunTimes()
        from, to = set, rise
    end
    if not from then return end
    local now = os.date("*t")
    return self.isWithin(now.hour * 60 + now.min, from, to)
end

function PageAppearance:check()
    if not G_reader_settings:has("auto_night") or not ffi.C.ko_ios_app_is_active() then return end
    local night = self:isNightNow()
    if night == nil or night == G_reader_settings:readSetting("auto_night_last") then return end
    require("ui/uimanager"):broadcastEvent(Event:new("SetNightMode", night))
    -- While a book is still opening nobody hears that: the next check tries again.
    if G_reader_settings:isTrue("night_mode") == night then
        G_reader_settings:saveSetting("auto_night_last", night)
    end
end

--- Turns automatic night mode on ("system", "sun" or "hours") or off (nil).
function PageAppearance:setAutoNight(mode)
    G_reader_settings:saveSetting("auto_night", mode)
    self:restartSchedule()
end

--- Applies the schedule now, whatever was switched by hand before.
function PageAppearance:restartSchedule()
    G_reader_settings:delSetting("auto_night_last")
    self:check()
end

--- Called once, by the SDL device.
function PageAppearance:start(UIManager)
    -- Follow the device until someone chooses otherwise.
    if G_reader_settings:hasNot("auto_night") and G_reader_settings:hasNot("night_mode") then
        G_reader_settings:saveSetting("auto_night", "system")
    end
    NativeBridge:on(NativeBridge.SYSTEM, function() self:check() end)
    local function tick()
        self:check()
        -- Sooner at launch, until there's a window to ask and a screen to change.
        local decided = not G_reader_settings:has("auto_night") or G_reader_settings:has("auto_night_last")
        UIManager:scheduleIn(decided and 60 or 0.5, tick)
    end
    -- Once the reader or file browser is up to hear it.
    UIManager:nextTick(tick)
end

return PageAppearance
