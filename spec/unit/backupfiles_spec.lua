describe("Backup files", function()
    local BackupFiles
    setup(function()
        package.loaded["ffi/util"] = package.loaded["ffi/util"] or { orderedPairs = pairs }
        BackupFiles = require("backupfiles")
    end)

    it("knows what belongs in a backup", function()
        local getKind = BackupFiles.getKind
        assert.are.equal("lua", getKind("settings.reader.lua"))
        assert.are.equal("lua", getKind("settings/gestures.lua"))
        assert.are.equal("sqlite", getKind("settings/statistics.sqlite3"))
        assert.are.equal("lua", getKind("Books/A Book.sdr/metadata.epub.lua"))
        assert.are.equal("image", getKind("Books/A Book.sdr/cover.jpg"))
        assert.are.equal("css", getKind("styletweaks/mine.css"))
    end)
    it("leaves everything else out", function()
        for _, path in ipairs{ "/etc/passwd", "../settings.reader.lua", "Books/../x.sdr/a.lua", "plugins/x.koplugin/main.lua",
                "plugins/x.sdr/a.lua", "scripts/x.lua", "Books/book.epub", ".ko_container", "main.lua", "settings/a/b.lua",
                "settings/bookinfo_cache.sqlite3", "a.sdr/cover.lua/x", "a.sdr\\..\\x.lua" } do
            assert.is_nil(BackupFiles.getKind(path))
        end
    end)
    it("keeps data as it is", function()
        local data = { a = 1, ["b c"] = { true, "two\nlines \"quoted\"", 0.25 }, [3] = false }
        assert.are.same(data, BackupFiles.readData(BackupFiles.clean("history.lua", BackupFiles.writeData(data))))
    end)
    it("keeps a file that is a list of entries", function()
        local text = 'LookupEntry{ ["index"] = 1, ["data"] = { "a" } }\nLookupEntry{ ["index"] = 2 }\n'
        local _, entries = BackupFiles.readData(BackupFiles.clean("settings/lookup_history.lua", text))
        assert.are.same({
            { name = "LookupEntry", data = { index = 1, data = { "a" } } },
            { name = "LookupEntry", data = { index = 2 } },
        }, entries)
    end)
    it("reads all that Lua's own %q writes", function()
        local text = {}
        for i = 0, 255 do text[i + 1] = string.char(i) end
        text = table.concat(text) .. "1\0002\r\n\\n"
        assert.are.same({ text, -1.5, 1e20, 0.1 }, BackupFiles.readData("-- /a/path\nreturn "
            .. string.format("{ %q, -1.5, 1e+20, [4] = 0.1, }\n", text)))
        assert.are.same({ a = 1, b = { "x" } }, BackupFiles.readData("return { a = 1; b = { 'x' }, c = nil --[[ LOOP: ]] }"))
    end)
    it("refuses code", function()
        for _, text in ipairs{ "os.execute('ls') return {}", "return { f = function() end }", "return require('ffi')",
                "while true do end", "XEntry{ f = XEntry }", "XEntry(5)", "return 5", "return {} os.exit()",
                "return { ('x'):rep(9) }", "return { 1 + 1 }", "return " .. ("{"):rep(99) .. ("}"):rep(99), "return { x }", "return { 'a }", "not lua", "\27LJ" } do
            assert.is_nil(BackupFiles.clean("history.lua", text))
        end
    end)
    it("changes settings on the way", function()
        local text = BackupFiles.clean("settings.reader.lua", "return { device_id = 'old', x = 1 }", function(path, data)
            data.device_id = "new"
        end)
        assert.are.same({ device_id = "new", x = 1 }, BackupFiles.readData(text))
    end)
    it("wants a real database", function()
        assert.is_nil(BackupFiles.clean("settings/statistics.sqlite3", "hello"))
        assert.are.equal("SQLite format 3\0abc", BackupFiles.clean("settings/statistics.sqlite3", "SQLite format 3\0abc"))
    end)
end)
