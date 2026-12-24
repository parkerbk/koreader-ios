describe("Up next", function()
    local choose
    setup(function()
        choose = require("upnext").choose
    end)

    it("prefers the next in the series", function()
        local books = {
            a = { series = "Harbour", series_index = 1, status = "reading" },
            b = { series = "Harbour", series_index = 3, status = "new" },
            c = { series = "harbour", series_index = 2, status = "new" },
            d = { status = "reading", percent = 0.5, opened = 99 },
        }
        local path, reason = choose(books, "a")
        assert.are.equal("c", path)
        assert.are.equal("series", reason)
        books.c.status = "complete"
        assert.are.equal("b", (choose(books, "a")))
    end)
    it("doesn't go back in a series", function()
        local path, reason = choose({
            a = { series = "Harbour", series_index = 2 },
            b = { series = "Harbour", series_index = 1, status = "new", added = 1 },
        }, "a")
        assert.are.equal("b", path)
        assert.are.equal("new", reason)
    end)
    it("then the book read last, then the newest", function()
        local books = {
            a = {},
            b = { status = "reading", percent = 0.2, opened = 5 },
            c = { status = "reading", percent = 0.2, opened = 7 },
            d = { status = "reading", percent = 0.99, opened = 9 },
            e = { status = "new", added = 3 },
            f = { status = "new", added = 4 },
            g = { status = "abandoned", opened = 20 },
        }
        local path, reason = choose(books, "a")
        assert.are.equal("c", path)
        assert.are.equal("started", reason)
        books.b, books.c = nil, nil
        assert.are.equal("f", (choose(books, "a")))
    end)
    it("has nothing when everything is read", function()
        assert.is_nil(choose({ a = {}, b = { status = "complete" } }, "a"))
        assert.is_nil(choose({}, "a"))
    end)
end)
