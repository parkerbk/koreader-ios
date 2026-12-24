--[[--
A sheet of formatted text in native iOS (see platform/ios/RichSheet.swift):
footnotes, and Wikipedia results.

Like NativeList, the widget sits on UIManager's stack, unpainted; the sheet
steps aside while one of KOReader's own widgets is above it, and comes back
when that closes. There is one sheet: the topmost NativeRichSheet owns it.

    local sheet = NativeRichSheet:new{
        key = "footnote",       -- a new key starts the sheet at its first detent
        title = "Footnote",
        subtitle = nil,
        html = "<p>…</p>",      -- or text = "…"
        large = false,          -- start at the large detent
        compact = false,        -- start at a short detent
        actions = {
            { title = "Go to note", symbol = "arrow.down.doc", primary = true,
              callback = function() end },
        },
        on_previous = function() end, -- either set: previous/next arrows
        on_next = function() end,
        on_dismiss = function() end,  -- Close or swipe; default: close
        on_close = function() end,    -- the widget closed, however
    }
    UIManager:show(sheet)

Change fields and call `sheet:update()` to refresh it in place.
--]]

local NativeBridge = require("ui/nativebridge")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Geom = require("ui/geometry")
local ffi = require("ffi")
local json = require("json")

ffi.cdef[[
void ko_ios_rich_show(const char *json);
void ko_ios_rich_set_visible(bool visible);
void ko_ios_rich_close(void);
int32_t ko_ios_rich_poll(int32_t *number);
]]

local EV_ACTION, EV_PREVIOUS, EV_NEXT, EV_DISMISSED = 1, 2, 3, 4

local NativeRichSheet = WidgetContainer:extend{
    name = "nativerichsheet",
    over_cover = true, -- see NativeScreen
    covers_fullscreen = false,
    key = "rich",
    title = "",
}

function NativeRichSheet:init()
    self.dimen = Geom:new{ w = 0, h = 0 }
    self.poll_number = ffi.new("int32_t[1]")
    self.drain_func = function() self:drain() end
    self.stack_func = function() self:updateVisibility() end
end

function NativeRichSheet:paintTo() end

function NativeRichSheet:update()
    if self.closed or not self.sheet_visible then return end
    local actions
    for i, action in ipairs(self.actions or {}) do
        actions = actions or {}
        local enabled = action.enabled
        if action.enabled_func then
            enabled = action.enabled_func()
        end
        actions[i] = {
            id = i,
            title = action.title,
            symbol = action.symbol,
            primary = action.primary or nil,
            enabled = enabled ~= false,
        }
    end
    local has_nav = self.on_previous or self.on_next
    ffi.C.ko_ios_rich_show(json.encode{
        key = self.key,
        title = self.title,
        subtitle = self.subtitle,
        html = self.html,
        text = self.text,
        actions = actions,
        has_previous = has_nav and (self.has_previous and true or false) or nil,
        has_next = has_nav and (self.has_next and true or false) or nil,
        large = self.large and true or false,
        compact = self.compact and true or false,
        dark = G_reader_settings:isTrue("night_mode"),
    })
end

--- Whether the sheet should be up: nothing KOReader draws is above it.
function NativeRichSheet:isOnTop()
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

function NativeRichSheet:updateVisibility()
    if self.closed then return end
    local on_top = self:isOnTop()
    if on_top ~= self.sheet_visible then
        self.sheet_visible = on_top
        if on_top then
            NativeRichSheet.owner = self
            self:update()
            ffi.C.ko_ios_rich_set_visible(true)
        elseif NativeRichSheet.owner == self then
            NativeRichSheet.owner = nil
            ffi.C.ko_ios_rich_set_visible(false)
        end
    end
end

function NativeRichSheet:drain()
    if not self.sheet_visible then return end
    local event = ffi.C.ko_ios_rich_poll(self.poll_number)
    while event ~= 0 and not self.closed do
        local number = self.poll_number[0]
        if event == EV_ACTION then
            local action = self.actions and self.actions[number]
            if action and action.callback then
                action.callback()
            end
        elseif event == EV_PREVIOUS then
            if self.on_previous then self.on_previous() end
        elseif event == EV_NEXT then
            if self.on_next then self.on_next() end
        elseif event == EV_DISMISSED then
            self.sheet_visible = false
            if NativeRichSheet.owner == self then
                NativeRichSheet.owner = nil
            end
            if self.on_dismiss then
                self.on_dismiss()
            else
                self:close()
            end
        end
        event = ffi.C.ko_ios_rich_poll(self.poll_number)
    end
end

function NativeRichSheet:close()
    if not self.closed then
        UIManager:close(self)
    end
end

function NativeRichSheet:onShow()
    NativeBridge:on(NativeBridge.RICH, self.drain_func)
    NativeBridge:watchStack(self.stack_func)
    self:updateVisibility()
end

function NativeRichSheet:onCloseWidget()
    self.closed = true
    NativeBridge:off(NativeBridge.RICH, self.drain_func)
    NativeBridge:unwatchStack(self.stack_func)
    -- Leave the sheet alone if one above this one has it.
    if NativeRichSheet.owner == self or NativeRichSheet.owner == nil then
        NativeRichSheet.owner = nil
        ffi.C.ko_ios_rich_close()
    end
    if self.on_close then
        self.on_close()
    end
end

return NativeRichSheet
