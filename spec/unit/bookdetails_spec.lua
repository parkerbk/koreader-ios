describe("BookDetails", function()
    local BookDetails
    local original = {
        title = "The Harbour Light", authors = "Anna Verrill\nIvo Marsh", series = "Harbour", series_index = 1,
        description = "<p>A <b>short</b> book.</p>",
    }

    setup(function()
        BookDetails = require("bookdetails")
    end)

    it("should keep nothing when nothing was changed", function()
        local values = {}
        for _, key in ipairs(BookDetails.KEYS) do values[key] = BookDetails.plain(key, original[key]) end
        assert.are.same({}, BookDetails.getCustom(original, values))
    end)

    it("should keep only what differs", function()
        assert.are.same({ title = "Harbour Light", series_index = 1.5 }, BookDetails.getCustom(original, {
            title = " Harbour Light ", authors = "Anna Verrill\n\n Ivo Marsh \n", series = "Harbour", series_index = "1,5",
        }))
    end)

    it("should go back to the book's own for an empty field", function()
        assert.are.same({}, BookDetails.getCustom(original, { title = "", authors = " \n", description = "" }))
    end)

    it("should ignore a number that isn't one", function()
        for _, text in ipairs({ "one", "-1", "inf", "nan", "1e99" }) do
            assert.are.same({}, BookDetails.getCustom(original, { series_index = text }))
        end
    end)

    it("should add what the book doesn't have", function()
        assert.are.same({ keywords = "Sea\nWinter" }, BookDetails.getCustom({}, { keywords = "Sea\nWinter", series = "" }))
    end)
end)
