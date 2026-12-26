--[[--
The native Appearance sheet: text, background and night mode
(platform/ios/AppearanceSheet.swift), opened by Aa in the reader's bars.

Changes go through the same events and settings as KOReader's own settings
sheet, which stays reachable as "All settings".
--]]

local Event = require("ui/event")
local NativeScreen = require("ui/widget/nativescreen")
local PageAppearance = require("ui/pageappearance")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local LEFT_ALIGN = "text_align_most_left"
-- What "Use for all books" copies from the book: KOReader's own defaults.
local TEXT_OPTIONS = {
    "font_size", "font_base_weight", "line_spacing", "h_page_margins",
    "t_page_margin", "b_page_margin", "visible_pages",
}

local ReaderNativeAppearance = {}

local function listFonts(ui)
    local cre = require("document/credocument"):engineInit()
    -- This also keeps KOReader's list of known and recently used fonts current.
    local faces = ui.font:sortFaceList(util.tableDeepCopy(cre.getFontFaces()))
    local recent = {}
    local used = G_reader_settings:readSetting("appearance_recent_fonts") or {}
    for _, face in ipairs(used) do recent[face] = true end
    local fonts = {}
    for _, face in ipairs(faces) do
        local file, index = cre.getFontFaceFilenameAndFaceIndex(face)
        if not file then
            file, index = cre.getFontFaceFilenameAndFaceIndex(face, nil, true)
        end
        table.insert(fonts, { name = face, file = file, index = index, recent = recent[face] })
    end
    table.sort(fonts, function(a, b) return a.name:lower() < b.name:lower() end)
    return fonts
end

local function rememberFont(face)
    local used = G_reader_settings:readSetting("appearance_recent_fonts") or {}
    local index = util.arrayContains(used, face)
    if index then table.remove(used, index) end
    table.insert(used, 1, face)
    while #used > 5 do table.remove(used) end
    G_reader_settings:saveSetting("appearance_recent_fonts", used)
end

local function sameValue(a, b)
    if type(a) == "table" and type(b) == "table" then return util.tableEquals(a, b) end
    return a == b
end

function ReaderNativeAppearance:show(ui)
    local sheet
    local locating = false
    local fonts_sent = false
    local has_text = ui.rolling ~= nil

    local function isDefaultText()
        local configurable = ui.document.configurable
        for _, name in ipairs(TEXT_OPTIONS) do
            if not sameValue(configurable[name], G_reader_settings:readSetting("copt_" .. name)) then
                return false
            end
        end
        return ui.font.font_face == G_reader_settings:readSetting("cre_font")
    end

    local function textSnapshot()
        local configurable = ui.document.configurable
        local h_margins = configurable.h_page_margins
        return {
            font = ui.font.font_face,
            size = configurable.font_size,
            weight = configurable.font_base_weight,
            line_spacing = configurable.line_spacing,
            side_margin = h_margins[1],
            top_margin = configurable.t_page_margin,
            justified = not ui.styletweak:isTweakEnabled(LEFT_ALIGN),
            columns = configurable.visible_pages or 1,
            automatic_columns = require("device"):getAutoVisiblePages() ~= nil,
            is_default = isDefaultText(),
        }
    end

    local function snapshot()
        local night = G_reader_settings:isTrue("night_mode")
        local from, to = PageAppearance:getHours()
        local rise, set = PageAppearance:getSunTimes()
        local result = {
            text = has_text and textSnapshot() or nil,
            fonts_dir = require("datastorage"):getDataDir() .. "/fonts",
            day = PageAppearance:getBackground(false),
            night = PageAppearance:getBackground(true),
            softness = PageAppearance:getSoftness(),
            templates = PageAppearance.templates,
            template = (PageAppearance:getTemplate(night) or {}).id,
            is_night = night,
            night_mode = G_reader_settings:readSetting("auto_night") or (night and "on" or "off"),
            night_from = from,
            night_to = to,
            sunset = set,
            sunrise = rise,
            locating = locating,
            page_turn = require("apps/reader/modules/readernativepage").getStyle(),
            stay_awake = G_reader_settings:nilOrTrue("stay_awake"),
        }
        if has_text and not fonts_sent then
            fonts_sent = true
            result.fonts = listFonts(ui)
        end
        return result
    end

    --- Sets a KOReader layout option as its own settings sheet does.
    local function setOption(name, value, event, arg)
        ui.document.configurable[name] = value
        ui:handleEvent(Event:new(event, arg == nil and value or arg))
    end

    local setters = {
        page_turn = function(style) G_reader_settings:saveSetting("page_turn_style", style) end,
        stay_awake = function(on)
            G_reader_settings:saveSetting("stay_awake", on)
            ui.nativepage:stayAwake()
        end,
        font = function(face)
            ui.font:onSetFont(face)
            ui.font:addToRecentlySelectedList(face)
            rememberFont(face)
        end,
        size = function(size) ui.font:onSetFontSize(math.min(size, 96)) end,
        weight = function(value) setOption("font_base_weight", value, "SetFontBaseWeight") end,
        line_spacing = function(value) setOption("line_spacing", value, "SetLineSpace") end,
        side_margin = function(value) setOption("h_page_margins", { value, value }, "SetPageHorizMargins") end,
        top_margin = function(value)
            ui.document.configurable.b_page_margin = value
            setOption("t_page_margin", value, "SetPageTopAndBottomMargin", { value, value })
        end,
        justified = function(on) ui.styletweak:onToggleStyleTweak({ LEFT_ALIGN, not on }, nil, true) end,
        columns = function(value) setOption("visible_pages", value, "SetVisiblePages") end,
        day = function(hex) PageAppearance:setBackground(false, hex) end,
        night = function(hex) PageAppearance:setBackground(true, hex) end,
        softness = function(value) PageAppearance:setSoftness(value) end,
        -- The one in use turns off, the others on.
        template = function(id)
            for _, template in ipairs(PageAppearance.templates) do
                if template.id == id then
                    local night = template.night or false
                    if night ~= G_reader_settings:isTrue("night_mode") then
                        PageAppearance:setTemplate(night, id)
                        UIManager:broadcastEvent(Event:new("SetNightMode", night))
                    else
                        local current = PageAppearance:getTemplate(night)
                        PageAppearance:setTemplate(night, (not current or current.id ~= id) and id or nil)
                    end
                end
            end
        end,
        night_mode = function(mode)
            if mode == "on" or mode == "off" then
                PageAppearance:setAutoNight(nil)
                UIManager:broadcastEvent(Event:new("SetNightMode", mode == "on"))
                return
            end
            -- AutoWarmth's schedule would fight over night mode, all it does on iOS.
            local autowarmth = ui.autowarmth
            if autowarmth and autowarmth.activate ~= 0 then
                autowarmth.activate = 0
                G_reader_settings:saveSetting("autowarmth_activate", 0)
                autowarmth:scheduleMidnightUpdate()
            end
            PageAppearance:setAutoNight(mode)
        end,
        night_from = function(minutes)
            G_reader_settings:saveSetting("auto_night_from", minutes)
            PageAppearance:restartSchedule()
        end,
        night_to = function(minutes)
            G_reader_settings:saveSetting("auto_night_to", minutes)
            PageAppearance:restartSchedule()
        end,
    }

    local events = {}
    function events.set(values)
        local setter = setters[values.key]
        if not setter then
            logger.warn("appearance: unknown setting", values.key)
            return
        end
        setter(values.value)
        if has_text then ui.font:updateExtraWeight() end
        UIManager:setDirty("all", "ui")
    end
    function events.locate()
        locating = true
        require("device"):requestLocation(function(latitude, longitude, altitude, err)
            locating = false
            if err then
                UIManager:show(require("ui/widget/infomessage"):new{
                    text = err == "denied"
                        and _("KOReader doesn't have permission to use your location. You can allow it in the iOS Settings app, under KOReader.")
                        or _("Couldn't get your location. Please try again."),
                })
            else
                -- Rounded to about a kilometre, all that sunset needs.
                G_reader_settings:saveSetting("autowarmth_latitude", tonumber(string.format("%.2f", latitude)))
                G_reader_settings:saveSetting("autowarmth_longitude", tonumber(string.format("%.2f", longitude)))
                if altitude then
                    G_reader_settings:saveSetting("autowarmth_altitude", math.floor(altitude + 0.5))
                end
                PageAppearance:restartSchedule()
            end
            sheet:update()
        end)
    end
    function events.fonts_added(values)
        local cre = require("document/credocument"):engineInit()
        for _, file in ipairs(values.files) do
            local ok, err = pcall(cre.registerFont, file)
            if not ok then logger.warn("appearance: can't use font", file, err) end
        end
        -- onSetFont looks fonts up in this list.
        local FontList = require("fontlist")
        FontList.fontlist = {}
        FontList:getFontList()
        fonts_sent = false
    end
    function events.make_default()
        local configurable = ui.document.configurable
        for _, name in ipairs(TEXT_OPTIONS) do
            G_reader_settings:saveSetting("copt_" .. name, util.tableDeepCopy({ configurable[name] })[1])
        end
        G_reader_settings:saveSetting("cre_font", ui.font.font_face)
        local tweaks = G_reader_settings:readSetting("style_tweaks") or {}
        tweaks[LEFT_ALIGN] = ui.styletweak:isTweakEnabled(LEFT_ALIGN) or nil
        G_reader_settings:saveSetting("style_tweaks", tweaks)
    end
    function events.all_settings()
        sheet:close()
        ui:handleEvent(Event:new("ShowConfigMenu"))
    end

    sheet = NativeScreen:new{
        name = "readernativeappearance",
        screen = "appearance",
        over_cover = true,
        snapshot = snapshot,
        on_event = function(event, values)
            if events[event] then
                events[event](values)
                if not sheet.closed then sheet:updateSoon() end
            end
        end,
    }
    UIManager:show(sheet)
end

return ReaderNativeAppearance
