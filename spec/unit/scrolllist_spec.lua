describe("ScrollList", function()
    local ScrollList
    setup(function()
        package.loaded["ffi/blitbuffer"] = {}
        package.loaded["device"] = { hasNativeMenu = function() return true end }
        package.loaded["ui/nativebridge"] = {}
        package.loaded["ui/widget/nativescreen"] = {}
        package.loaded["ui/uimanager"] = {}
        package.loaded["json"] = {}
        package.loaded["ffi"] = { cdef = function() end }
        package.loaded["util"] = { trim = function(text) return (text:gsub("^%s+", ""):gsub("%s+$", "")) end }
        package.loaded["gettext"] = function(text) return text end
        package.loaded["ui/widget/menu"] = { updateItems = function() end }
        G_reader_settings = { nilOrTrue = function() return true end }
        ScrollList = require("ui/widget/scrolllist")
    end)

    it("should tell books, folders and the way up apart", function()
        local rows = ScrollList.rowsOf{ _updateItemsBuildUI = true, item_table = {
            { text = "\u{2B06} 作家", path = "/a/..", is_go_up = true },
            { text = "b/", path = "/a/b", mandatory = "2" },
            { text = "c", path = "/a/c.epub", is_file = true },
            { text = "d", file = "/d.epub" },
        } }
        assert.are.equal("up", rows[1].kind)
        assert.are.equal("作家", rows[1].text)
        assert.are.equal("folder", rows[2].kind)
        assert.is_nil(rows[2].cover)
        assert.are.equal("2", rows[2].trailing)
        assert.is_true(rows[3].cover)
        assert.are.equal("/d.epub", rows[4].id)
    end)

    it("should give a book that's there twice two ids", function()
        local rows = ScrollList.rowsOf{ item_table = { { text = "a", file = "/a" }, { text = "a", file = "/a" } } }
        assert.are.same({ "/a", "/a#2" }, { rows[1].id, rows[2].id })
        assert.is_nil(rows[1].cover) -- not without Cover Browser
    end)

    it("should leave menus with rows of their own alone", function()
        assert.is_true(ScrollList.canShow{ updateItems = package.loaded["ui/widget/menu"].updateItems })
        assert.is_false(ScrollList.canShow{ updateItems = function() end })
        assert.is_false(ScrollList.canShow{ _updateItemsBuildUI = true, is_popout = true })
        assert.is_false(ScrollList.canShow{ _updateItemsBuildUI = true, native_list = true })
    end)
end)
