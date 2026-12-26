describe("Hardcover", function()
    local Hardcover
    setup(function() Hardcover = require("hardcover") end)

    it("should find a book's ISBN", function()
        assert.are.equal("9780141439471", Hardcover.getISBN("uuid:1b2c\nISBN:978-0-14-143947-1"))
        assert.are.equal("9780141439471", Hardcover.getISBN("isbn:0141439475 urn:isbn:9780141439471"))
        assert.are.equal("080442957X", Hardcover.getISBN("0-8044-2957-X"))
        assert.is_nil(Hardcover.getISBN("http://www.gutenberg.org/84"))
        assert.is_nil(Hardcover.getISBN(nil))
    end)
end)
