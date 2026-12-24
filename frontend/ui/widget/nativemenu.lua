--[[--
Shows a plain KOReader `Menu` in the native list sheet (NativeList.swift).

A menu opts in with `native_list = true`. On a device with the native menu
the Menu stays in UIManager's stack, unpainted, and a NativeList above it
mirrors its rows. Taps, holds, the title bar's left button and Close go back
to the Menu's own handlers, so callers keep working unchanged:

  - tapping a row calls `menu:onMenuSelect(item)`;
  - "More options" on a row calls `menu:onMenuHold(item)`, when the menu has
    hold handling;
  - the title bar's left button becomes an item in the More menu;
  - Close calls `menu:onClose()`, which goes back up a sub-list or closes.

The More menu's "KOReader list" item turns the mirror off and shows the
Menu as KOReader draws it.

Menus whose rows are drawn differently (covers, custom widgets) must not
opt in.
--]]

local Device = require("device")
local NativeList = require("ui/widget/nativelist")
local UIManager = require("ui/uimanager")
local _ = require("gettext")

-- Row actions and menu items share one id space.
local ACTION_HOLD = 1
local MENU_LEFT_BUTTON = 11
local MENU_CLASSIC = 12

-- The title bar's left button, by icon.
local LEFT_BUTTONS = {
    ["check"] = { title = _("Done"), symbol = "checkmark" },
    ["plus"] = { title = _("Add"), symbol = "plus" },
    ["appbar.menu"] = { title = _("Options"), symbol = "slider.horizontal.3" },
}

local NativeMenu = {}

local function stringOf(value)
    if value == nil then return nil end
    if type(value) == "function" then value = value() end
    if value == nil or value == "" then return nil end
    return tostring(value)
end

local function rowsOf(menu)
    local rows, current = {}, nil
    for i, item in ipairs(menu.item_table) do
        local text = stringOf(item.text) or ""
        local trailing = stringOf(item.mandatory_func and item.mandatory_func() or item.mandatory)
        if item.sub_item_table then
            trailing = trailing or "›"
        end
        local is_current = item.bold or i == menu.item_table.current or i == menu.itemnumber
        rows[i] = {
            id = i,
            text = text,
            trailing = trailing,
            current = is_current or nil,
        }
        if is_current and not current then
            current = i
        end
    end
    return rows, current
end

local function hasHold(menu)
    local Menu = require("ui/widget/menu")
    return menu.onMenuHold ~= Menu.onMenuHold
end

function NativeMenu.wanted(menu)
    return menu.native_list and not menu.native_list_off and Device:hasNativeMenu()
end

--- Called from Menu:onShow.
function NativeMenu.attach(menu)
    if menu.native_mirror then return end
    -- The widget in the stack: the Menu, or a container that holds it.
    local host = menu.show_parent or menu
    menu.native_host = host
    menu.native_saved = { paintTo = rawget(host, "paintTo"), covers_fullscreen = host.covers_fullscreen }
    host.paintTo = function() end
    host.covers_fullscreen = false
    host.over_cover = true -- see NativeScreen
    menu.native_title = menu.native_title or menu.title
    menu.native_subtitle = menu.native_subtitle or menu.subtitle

    local list
    list = NativeList:new{
        stays_open = true,
        on_select = function(id)
            local item = menu.item_table[id]
            if item then
                menu:onMenuSelect(item)
            end
            NativeMenu.reshow(menu)
        end,
        on_action = function(action, id)
            if action == ACTION_HOLD then
                local item = menu.item_table[id]
                if item then
                    menu:onMenuHold(item)
                end
            elseif action == MENU_LEFT_BUTTON then
                menu:onLeftButtonTap()
            elseif action == MENU_CLASSIC then
                NativeMenu.detach(menu, true)
            end
        end,
        on_dismiss = function()
            menu:onClose()
            NativeMenu.reshow(menu)
        end,
        on_close = function()
            if menu.native_mirror == list then
                menu.native_mirror = nil
            end
        end,
    }
    menu.native_mirror = list
    NativeMenu.fill(menu)
    UIManager:show(list)
end

--- Copies the Menu's rows and title into the native list.
function NativeMenu.fill(menu)
    local list = menu.native_mirror
    if not list then return end
    local rows, current = rowsOf(menu)
    list.key = "menu:" .. tostring(menu) .. ":" .. #menu.item_table_stack
    list.title = menu.native_title or ""
    list.subtitle = menu.native_subtitle ~= "" and menu.native_subtitle or nil
    list.rows = rows
    list.scroll_to = current
    list.searchable = #rows > 8
    list.row_actions = hasHold(menu) and {
        { id = ACTION_HOLD, title = _("More options"), symbol = "ellipsis.circle" },
    } or nil
    local items = {}
    local icon = menu.title_bar_left_icon
    if icon and menu.onLeftButtonTap ~= require("ui/widget/menu").onLeftButtonTap then
        local left = LEFT_BUTTONS[icon] or LEFT_BUTTONS["appbar.menu"]
        table.insert(items, { id = MENU_LEFT_BUTTON, title = left.title, symbol = left.symbol })
    end
    table.insert(items, { id = MENU_CLASSIC, title = _("KOReader list"), symbol = "list.bullet.rectangle" })
    list.menu = items
end

--- Called from Menu:switchItemTable.
function NativeMenu.refresh(menu, new_title, new_subtitle)
    if new_title then menu.native_title = new_title end
    if new_subtitle then menu.native_subtitle = new_subtitle end
    if menu.native_mirror then
        NativeMenu.fill(menu)
        menu.native_mirror:update()
    end
end

--- After a tap or Close: the sheet comes back if the Menu is still up and
-- nothing else opened over it.
function NativeMenu.reshow(menu)
    local list = menu.native_mirror
    if list and not list.closed then
        list:updateVisibility()
    end
end

--- Turns the mirror off. With `classic`, the Menu draws itself from now on.
function NativeMenu.detach(menu, classic)
    local list = menu.native_mirror
    menu.native_mirror = nil
    if classic then
        menu.native_list_off = true
        local host = menu.native_host
        if host and menu.native_saved then
            host.paintTo = menu.native_saved.paintTo
            host.covers_fullscreen = menu.native_saved.covers_fullscreen
            host.over_cover = nil
            menu.native_saved = nil
        end
        if menu.title_bar then
            if menu.native_title then menu.title_bar:setTitle(menu.native_title, true) end
            if menu.native_subtitle then menu.title_bar:setSubTitle(menu.native_subtitle, true) end
        end
        UIManager:setDirty(host, "ui")
    end
    if list then
        list:close()
    end
end

return NativeMenu
