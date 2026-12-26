--[[--
The page's background, text softness and automatic night mode on iOS.

Settings:

- `page_tint`: the day background as "RRGGBB", nil for white (also set by the
  Page color menu).
- `page_tint_night`: the night background, nil for black.
- `page_template`, `page_template_night`: the reading template in use by day and
  by night, nil for none. It goes before the background and softness, which stay
  as they were for when it's turned off.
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
local _ = require("gettext")

ffi.cdef[[
int32_t ko_ios_system_is_dark(void);
bool ko_ios_app_is_active(void);
]]

local DEFAULT_FROM, DEFAULT_TO = 21 * 60, 7 * 60

local PageAppearance = {}

--- Background, text color and extra text weight for the light one reads in.
PageAppearance.templates = {
    { id = "daylight", name = _("Daylight"), use = _("Bright rooms"), background = "F6F1E3", text = "242424" },
    { id = "outdoors", name = _("Outdoors"), use = _("Direct sun"), background = "FAFAFA", text = "000000", weight = 0.5 },
    { id = "long_read", name = _("Long read"), use = _("Long sessions"), background = "E6ECE2", text = "1F2620" },
    { id = "bedtime", name = _("Bedtime"), use = _("Low light"), background = "18181A", text = "C8C4B8", night = true },
}

local function rgb(hex)
    return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
end

local function templateKey(night)
    return night and "page_template_night" or "page_template"
end

--- The template in use by day or by night, if any.
function PageAppearance:getTemplate(night)
    local id = G_reader_settings:readSetting(templateKey(night))
    if not id then return end
    for _, template in ipairs(self.templates) do
        if template.id == id and (template.night or false) == (night or false) then return template end
    end
end

--- Uses a template from now on, or none (nil), for the day or for the night.
function PageAppearance:setTemplate(night, id)
    G_reader_settings:saveSetting(templateKey(night), id)
end

--- How much bolder than its own weight a book's text is for now. Never saved
-- with the book.
function PageAppearance:getExtraWeight()
    local template = self:getTemplate(G_reader_settings:isTrue("night_mode"))
    return template and template.weight or 0
end

function PageAppearance:getBackground(night)
    local template = self:getTemplate(night)
    if template then return template.background end
    if night then
        return G_reader_settings:readSetting("page_tint_night") or "000000"
    end
    return G_reader_settings:readSetting("page_tint") or "FFFFFF"
end

--- Also leaves the template.
function PageAppearance:setBackground(night, hex)
    self:setTemplate(night, nil)
    if night then
        G_reader_settings:saveSetting("page_tint_night", hex ~= "000000" and hex or nil)
    else
        G_reader_settings:saveSetting("page_tint", hex ~= "FFFFFF" and hex or nil)
    end
end

function PageAppearance:getSoftness()
    return G_reader_settings:readSetting("page_softness") or 0
end

--- Leaves the template in use now, whose text has a color of its own, and keeps
-- its background.
function PageAppearance:setSoftness(value)
    local night = G_reader_settings:isTrue("night_mode")
    if self:getTemplate(night) then
        self:setBackground(night, self:getBackground(night))
    end
    G_reader_settings:saveSetting("page_softness", value > 0 and value or nil)
end

--- The color to multiply the page by, and how much to lighten it first. Nil
-- when the page stays as it's drawn, black on white. With a template, the colors
-- that white and black become: the first and the third value.
-- Night mode inverts the page after this, so a night background goes in inverted.
function PageAppearance:getTint()
    local night = G_reader_settings:isTrue("night_mode")
    local hex = self:getBackground(night)
    local template = self:getTemplate(night)
    if template then
        local r, g, b = rgb(hex)
        local text_r, text_g, text_b = rgb(template.text)
        if night then
            r, g, b = 255 - r, 255 - g, 255 - b
            text_r, text_g, text_b = 255 - text_r, 255 - text_g, 255 - text_b
        end
        return Blitbuffer.ColorRGB24(r, g, b), nil, Blitbuffer.ColorRGB24(text_r, text_g, text_b)
    end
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
