describe("ReaderCloudSync", function()
    local ReaderCloudSync, noted
    setup(function()
        package.loaded["cloudsync"] = {
            positionsOn = function() return false end,
            listen = function() end,
            unlisten = function() end,
        }
        package.loaded["hardcover"] = { note = function(_, _, percent) table.insert(noted, percent) end }
        package.loaded["ui/uimanager"] = { unschedule = function() end, nextTick = function() end }
        package.loaded["ui/widget/nativescreen"] = {}
        package.loaded["ui/widget/booklist"] = {}
        package.loaded["gettext"] = function(text) return text end
        package.loaded["json"] = {}
        package.loaded["ffi"] = { cdef = function() end, C = { ko_ios_notice_hide = function() end } }
        ReaderCloudSync = require("apps/reader/modules/readercloudsync")
    end)

    local function open()
        noted = {}
        local ui = { document = { info = { number_of_pages = 10 } }, doc_settings = { readSetting = function() return "id" end } }
        ui.rolling = {
            getLastProgress = function() return "/a" end,
            -- As the real one: it needs the document.
            getLastPercent = function() return 5 / ui.document.info.number_of_pages end,
        }
        return ReaderCloudSync:new{ ui = ui }, ui
    end

    it("should survive the save that comes after the book is closed", function()
        local sync, ui = open()
        sync:onReaderReady()
        sync:onCloseDocument()
        ui.document = nil
        sync:onSaveSettings()
        assert.are.same({ 0.5 }, noted)
    end)

    it("should survive a save before the book is ready", function()
        local sync, ui = open()
        ui.document = nil
        sync:onSaveSettings()
        assert.are.same({}, noted)
    end)
end)
