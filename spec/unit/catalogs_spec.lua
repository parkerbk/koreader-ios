describe("Catalogs", function()
    local isOwn
    setup(function()
        isOwn = require("apps/filemanager/catalogorigin")
    end)

    it("should give the login to the catalog's own server only", function()
        local root = "http://books.local:8080/opds"
        assert.is_true(isOwn("http://books.local:8080/get/1", root))
        assert.is_true(isOwn("http://BOOKS.local:8080/get/1", root))
        assert.is_false(isOwn("http://books.local/get/1", root))
        assert.is_false(isOwn("https://books.local:8080/get/1", root))
        assert.is_false(isOwn("http://other.local:8080/get/1", root))
        assert.is_false(isOwn("http://books.local.evil.com:8080/", root))
        assert.is_false(isOwn(nil, root))
    end)

    it("should follow a server to https, not back", function()
        assert.is_true(isOwn("https://a.b/x", "http://a.b/opds"))
        assert.is_true(isOwn("https://a.b:443/x", "https://a.b/opds"))
        assert.is_false(isOwn("http://a.b/x", "https://a.b/opds"))
    end)
end)
