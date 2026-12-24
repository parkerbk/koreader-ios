--[[--
Opens books that other apps hand over (iOS only, see platform/ios/IncomingFiles.swift).
They are in the library's Books folder by the time they get here.
--]]

local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local T = require("ffi/util").template
local _ = require("gettext")

ffi.cdef[[
void ko_ios_incoming_start(const char *folder, const char *formats);
]]

-- Several files shared at once come one by one.
local SETTLE_S = 0.5

local IncomingFiles = { books = {} }

local function openBook(path)
    local ReaderUI = require("apps/reader/readerui")
    local reader = ReaderUI.instance
    if not reader then
        ReaderUI:showReader(path, nil, true)
    elseif reader.document and reader.document.file ~= path then
        reader:switchDocument(path)
    end
end

--- Opens the book read last. Not from the "lastfile" setting, which isn't saved
-- yet if the app was closed while reading.
local function continueReading()
    for _, item in ipairs(require("readhistory").hist) do
        if lfs.attributes(item.file, "mode") == "file" then
            openBook(item.file)
            return
        end
    end
end

local function settle()
    local books = IncomingFiles.books
    IncomingFiles.books = {}
    local NativeLibrary = require("apps/filemanager/nativelibrary")
    if NativeLibrary.instance then NativeLibrary.instance:refreshSoon() end
    if #books == 1 then
        openBook(books[1])
    elseif #books > 1 then
        UIManager:show(require("ui/widget/infomessage"):new{
            text = T(_("Added %1 books to your library."), #books),
            timeout = 3,
        })
    end
end

function IncomingFiles:start()
    local NativeLibrary = require("apps/filemanager/nativelibrary")
    NativeScreen.listen("incoming", function(event, values)
        if event == "book" then
            table.insert(self.books, values.path)
            UIManager:unschedule(settle)
            UIManager:scheduleIn(SETTLE_S, settle)
        elseif event == "link" then
            -- From ReadingIntents.swift.
            if values.url == "koreader://continue" then continueReading() end
        elseif event == "failed" then
            UIManager:show(require("ui/widget/infomessage"):new{
                text = values.reason == "format" and T(_("KOReader can't read “%1”."), values.name)
                    or T(_("“%1” couldn't be added: %2"), values.name, values.reason),
            })
        end
    end)
    ffi.C.ko_ios_incoming_start(NativeLibrary.getBooksDir(), table.concat(NativeLibrary.getFormats(), " "))
end

return IncomingFiles
