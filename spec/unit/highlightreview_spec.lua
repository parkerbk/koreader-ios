describe("Highlight review", function()
    local HighlightReview
    setup(function()
        HighlightReview = require("highlightreview")
    end)

    local function make(...)
        local highlights = {}
        for book, count in ipairs({...}) do
            for i = 1, count do
                table.insert(highlights, { key = book .. "-" .. i, book = "book" .. book, day = "2026-01-01" })
            end
        end
        return highlights
    end
    local function keys(list)
        local result = {}
        for i, highlight in ipairs(list) do result[i] = highlight.key end
        return result
    end

    it("takes five, no more than two from a book", function()
        local by_book = {}
        local list, has_more = HighlightReview.today({}, make(20, 20, 20), "2026-12-25")
        assert.are.equal(5, #list)
        assert.is_true(has_more)
        for _, highlight in ipairs(list) do by_book[highlight.book] = (by_book[highlight.book] or 0) + 1 end
        for _, count in pairs(by_book) do assert.is_true(count <= 2) end
    end)
    it("fills the day from one book when that's all there is", function()
        assert.are.equal(5, #HighlightReview.today({}, make(9), "2026-12-25"))
        local list, has_more = HighlightReview.today({}, make(3), "2026-12-25")
        assert.are.equal(3, #list)
        assert.is_false(has_more)
    end)
    it("keeps the same ones all day", function()
        local state, highlights = {}, make(10, 10, 10)
        local first = keys(HighlightReview.today(state, highlights, "2026-12-25"))
        state.done = true
        assert.are.same(first, keys(HighlightReview.today(state, highlights, "2026-12-25")))
        assert.is_true(state.done)
        HighlightReview.today(state, highlights, "2026-12-26")
        assert.is_nil(state.done)
    end)
    it("shows everything before anything comes back", function()
        local state, highlights, seen = {}, make(10, 10), {}
        for day = 1, 4 do
            for _, highlight in ipairs((HighlightReview.today(state, highlights, "2026-12-0" .. day))) do
                assert.is_nil(seen[highlight.key])
                seen[highlight.key] = day
            end
        end
        for _, highlight in ipairs((HighlightReview.today(state, highlights, "2026-12-05"))) do
            assert.are.equal(1, seen[highlight.key])
        end
    end)
    it("adds more when asked", function()
        local state, highlights = {}, make(4, 4)
        local first = keys(HighlightReview.today(state, highlights, "2026-12-25"))
        local list, has_more = HighlightReview.today(state, highlights, "2026-12-25", true)
        assert.are.equal(8, #list)
        assert.is_false(has_more)
        for i, key in ipairs(first) do assert.are.equal(key, list[i].key) end
    end)
    it("leaves out what was deleted, and what was made today", function()
        local state, highlights = {}, make(2, 2)
        HighlightReview.today(state, highlights, "2026-12-25")
        table.remove(highlights, 1)
        local list = HighlightReview.today(state, highlights, "2026-12-25")
        assert.are.equal(3, #list)
        assert.is_nil(state.shown["1-1"])
        assert.are.equal(0, #HighlightReview.today({}, { { key = "a", book = "b", day = "2026-12-25" } }, "2026-12-25"))
    end)
end)
