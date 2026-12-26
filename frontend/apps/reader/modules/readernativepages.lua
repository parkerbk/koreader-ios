--[[--
All pages of the book as small pictures, by chapter, in place of the page browser
(platform/ios/PagesScreen.swift).

KOReader draws those in a forked process, which can turn to any page it likes.
iOS has no fork(), but crengine can draw another page and go back before anything
is shown. The screen asks for the pages in view, and they are drawn one at a time
with time for touches in between.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local Event = require("ui/event")
local NativeScreen = require("ui/widget/nativescreen")
local RenderImage = require("ui/renderimage")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local logger = require("logger")

ffi.cdef[[
void ko_ios_page_thumbnail(int32_t page, const uint8_t *data, int32_t width, int32_t height, int32_t stride);
bool ko_ios_touched_within(double seconds);
]]

local PAUSE_S = 0.005 -- between two pages
local RETRY_S = 0.3 -- when the book is being laid out, or the grid is scrolled by hand
local MAX_CHAPTER_DEPTH = 1

local NativePages = {}

--- A page as it looks in the book, no larger than asked, in RGBA.
function NativePages:draw(page, max_width, max_height)
    local document = self.ui.document
    local bb
    if self.ui.rolling then
        bb = document:drawPageImage(page)
        if not bb then return end
        local scale = math.min(max_width / bb:getWidth(), max_height / bb:getHeight())
        bb = RenderImage:scaleBlitBuffer(bb, bb:getWidth() * scale, bb:getHeight() * scale)
    else
        local size = document:getNativePageDimensions(page)
        local scale = math.min(max_width / size.w, max_height / size.h)
        -- As in the file: not reflowed, cropped or zoomed.
        local tile = require("document/document").renderPage(document, page, nil, scale, 0, -1, 1)
        if not tile then return end
        bb = tile.bb:copy() -- the document cache has the other
    end
    if bb:getType() ~= Blitbuffer.TYPE_BBRGB32 then
        local rgb = Blitbuffer.new(bb:getWidth(), bb:getHeight(), Blitbuffer.TYPE_BBRGB32)
        rgb:blitFrom(bb, 0, 0, 0, 0, bb:getWidth(), bb:getHeight())
        bb:free()
        bb = rgb
    end
    local width, height = bb:getWidth(), bb:getHeight()
    local tint, softness, text_color = self.ui.view:getPageTint()
    if text_color then
        bb:mapRectRGB(0, 0, width, height, text_color, tint)
    elseif tint then
        if softness and softness > 0 then bb:lightenRect(0, 0, width, height, softness) end
        bb:multiplyRectRGB(0, 0, width, height, tint)
    end
    if G_reader_settings:isTrue("night_mode") then bb:invertRect(0, 0, width, height) end
    return bb
end

--- Draws the next page that's wanted, and comes back for the others.
function NativePages:work()
    self.is_working = false
    if self.closed or #self.wanted == 0 then return end
    local rolling = self.ui.rolling
    if ffi.C.ko_ios_touched_within(0.05)
            or rolling and (rolling.rendering_state or self.ui.document:getPartialRerenderingsCount() > 0) then
        return self:workSoon(RETRY_S)
    end
    local page = table.remove(self.wanted, 1)
    local ok, bb = pcall(self.draw, self, page, self.width, self.height)
    if ok and bb then
        ffi.C.ko_ios_page_thumbnail(page, ffi.cast("const uint8_t *", bb.data), bb:getWidth(), bb:getHeight(),
            tonumber(bb.stride))
        bb:free()
    elseif not ok then
        logger.warn("page thumbnail", page, bb)
    end
    self:workSoon(PAUSE_S)
end

function NativePages:workSoon(seconds)
    if self.is_working or self.closed then return end
    self.is_working = true
    UIManager:scheduleIn(seconds, self.work_func)
end

--- Chapters by their first page, without the smaller parts of a deep contents.
function NativePages:getChapters()
    local chapters = {}
    local toc = self.ui.toc
    if not toc then return chapters end
    toc:fillToc()
    local depths = {}
    for _, item in ipairs(toc.toc or {}) do depths[item.depth] = (depths[item.depth] or 0) + 1 end
    -- A single top entry is the book itself.
    local depth = MAX_CHAPTER_DEPTH
    if depths[1] == 1 and depths[2] then depth = 2 end
    for _, item in ipairs(toc.toc or {}) do
        local last = chapters[#chapters]
        if item.depth <= depth and item.page and item.page >= (last and last.page or 1) then
            if last and last.page == item.page then
                last.title = last.title .. " · " .. item.title
            else
                table.insert(chapters, { title = item.title, page = item.page })
            end
        end
    end
    return chapters
end

function NativePages:getMarks()
    local bookmarks, highlights, seen = {}, {}, {}
    for _, item in ipairs(self.ui.annotation and self.ui.annotation.annotations or {}) do
        local page = self.ui.rolling and self.ui.document:getPageFromXPointer(item.page) or item.page
        local list = item.drawer and highlights or bookmarks
        local key = (item.drawer and "h" or "b") .. tostring(page)
        if type(page) == "number" and not seen[key] then
            seen[key] = true
            table.insert(list, page)
        end
    end
    return bookmarks, highlights
end

-- An empty table would be sent as an object.
local function orNil(list)
    return #list > 0 and list or nil
end

function NativePages:getSnapshot()
    local document = self.ui.document
    local pages = document:getPageCount()
    local width, height = Screen:getWidth(), Screen:getHeight()
    if self.ui.paging then
        local size = document:getNativePageDimensions(self.ui:getCurrentPage())
        width, height = size.w, size.h
    elseif document:getVisiblePageCount() == 2 then
        width = width / 2
    end
    local bookmarks, highlights = self:getMarks()
    return {
        page = self.ui:getCurrentPage(),
        pages = pages,
        aspect = width / height,
        chapters = orNil(self:getChapters()),
        bookmarks = orNil(bookmarks),
        highlights = orNil(highlights),
    }
end

function NativePages:show(ui)
    local pages = setmetatable({ ui = ui, wanted = {} }, { __index = self })
    pages.work_func = function() pages:work() end
    local snapshot = pages:getSnapshot()
    local screen
    screen = NativeScreen:new{
        name = "readernativepages",
        screen = "pages",
        snapshot = function() return snapshot end,
        on_event = function(event, values)
            if event == "want" then
                pages.wanted, pages.width, pages.height = values.pages, values.width, values.height
                pages:workSoon(0)
            elseif event == "goto" then
                screen:close()
                ui.link:addCurrentLocationToStack()
                ui:handleEvent(Event:new("GotoPage", values.page))
            end
        end,
        on_close = function()
            pages.closed = true
            UIManager:unschedule(pages.work_func)
        end,
    }
    UIManager:show(screen)
    return screen
end

return NativePages
