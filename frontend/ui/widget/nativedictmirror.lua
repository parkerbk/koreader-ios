--[[--
Shows a DictQuickLookup (on iOS, Wikipedia results) in the native rich-text
sheet (nativerichsheet.lua).

The DictQuickLookup stays on UIManager's stack, unpainted, and keeps doing the
work: the sheet shows its current result and sends its arrows and buttons back
to it. Closing either closes both.
--]]

local Device = require("device")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local C_ = _.pgettext

local NativeDictMirror = {}

-- Buttons the sheet does itself, or that only make sense in KOReader's window.
local SKIP = { prev_dict = true, next_dict = true, close = true, text_selection = true }

local SYMBOLS = {
    highlight = "highlighter",
    wikipedia = "doc.text",
    translate = "character.bubble",
    search = "magnifyingglass",
    copy = "doc.on.doc",
    save = "square.and.arrow.down",
    link = "link",
}

function NativeDictMirror.wanted(dql)
    return Device:hasNativeMenu() and not dql.native_mirror_off
end

local function buttonText(button)
    if button.text_func then
        return button.text_func()
    end
    return button.text
end

local function buildActions(dql)
    local actions = {}
    for __, row in ipairs(dql.native_button_rows or {}) do
        for __, button in ipairs(row) do
            local id = button.id
            if id and not SKIP[id] and button.callback then
                local action = {
                    title = buttonText(button),
                    symbol = SYMBOLS[id],
                    enabled = button.enabled,
                    callback = button.callback,
                }
                if id == "highlight" then
                    -- KOReader's callback relabels its own button: do that here.
                    action.title = dql.save_highlight and _("Unhighlight") or _("Highlight")
                    action.callback = function()
                        dql.save_highlight = not dql.save_highlight
                        NativeDictMirror.refresh(dql)
                    end
                elseif id == "wikipedia" and dql.is_wiki then
                    action.primary = true
                elseif id == "search" and dql.is_wiki then
                    action = nil -- languages, below
                end
                if action then
                    table.insert(actions, action)
                end
            end
        end
    end
    -- Wikipedia's Language button opens a list anchored to itself: give each
    -- language its own item instead.
    if dql.is_wiki and dql.wiki_languages and #dql.wiki_languages > 1 then
        for __, lang in ipairs(dql.wiki_languages) do
            if lang ~= dql.lang then
                table.insert(actions, {
                    title = C_("Wikipedia", "Language") .. ": " .. lang,
                    symbol = "globe",
                    callback = function()
                        dql.ui.wikipedia:setLastSelectedLanguage(lang)
                        dql:lookupWikipedia(false, nil, nil, lang)
                        dql:onClose(true)
                    end,
                })
            end
        end
    end
    return actions
end

local function fill(dql)
    local sheet = dql.native_sheet
    sheet.title = dql.displayword or dql.word or ""
    sheet.subtitle = dql.displaydictname
    if dql.is_html then
        sheet.html = dql.definition
        sheet.text = nil
    else
        sheet.html = nil
        sheet.text = dql.definition
    end
    sheet.large = dql.is_wiki_fullpage
    sheet.key = "dict:" .. tostring(dql) .. ":" .. tostring(dql.dict_index)
    sheet.has_previous = #dql.results > 1
    sheet.has_next = #dql.results > 1
    sheet.actions = buildActions(dql)
end

function NativeDictMirror.attach(dql)
    local NativeRichSheet = require("ui/widget/nativerichsheet")
    -- KOReader's window stays on the stack but draws nothing.
    dql.paintTo = function() end
    dql.covers_fullscreen = false
    local sheet = NativeRichSheet:new{
        on_previous = function() dql:onChangeToPrevDict() end,
        on_next = function() dql:onChangeToNextDict() end,
        on_dismiss = function()
            dql:onClose()
            -- KOReader leaves the highlight dialog open under a lookup made
            -- from it; the native menu closed when chosen, so bring it back
            -- once the last lookup is gone if the selection is still there.
            local highlight = dql.ui and dql.ui.highlight
            UIManager:nextTick(function()
                local DictQuickLookup = require("ui/widget/dictquicklookup")
                if highlight and highlight.hold_pos and highlight.selected_text
                        and #DictQuickLookup.window_list == 0 then
                    highlight:onShowHighlightMenu()
                end
            end)
        end,
        on_close = function() dql.native_sheet = nil end,
    }
    dql.native_sheet = sheet
    fill(dql)
    UIManager:show(sheet)
end

function NativeDictMirror.refresh(dql)
    if not dql.native_sheet then return end
    fill(dql)
    dql.native_sheet:update()
end

function NativeDictMirror.detach(dql)
    local sheet = dql.native_sheet
    if sheet then
        dql.native_sheet = nil
        sheet.on_close = nil
        sheet:close()
    end
end

return NativeDictMirror
