describe("Spoken words", function()
    local SpokenWords
    setup(function()
        package.path = "plugins/readaloud.koplugin/?.lua;" .. package.path
        SpokenWords = require("spokenwords")
    end)

    -- Which word is said at the given place, by its text.
    local function say(raw, words, said)
        local text = SpokenWords.clean(raw)
        local location = text:find(said, 1, true) - 1
        local first, last = SpokenWords.at(SpokenWords.locate(text, words), location, #said)
        return first, last
    end

    it("cleans what a voice would read out", function()
        assert.are.equal(" Don't go, he said. ", SpokenWords.clean("“Don’t go—he said.” "))
    end)
    it("finds words around quotes and dashes", function()
        local words = { "Don’t", "go", "he", "said" }
        assert.are.equal(1, (say("“Don’t go—he said.”", words, "Don't")))
        assert.are.equal(3, (say("“Don’t go—he said.”", words, "he")))
        assert.are.equal(4, (say("“Don’t go—he said.”", words, "said")))
    end)
    it("tells the same word apart by its place", function()
        local text = "the cat and the dog"
        local found = SpokenWords.locate(text, { "the", "cat", "and", "the", "dog" })
        assert.are.equal(1, (SpokenWords.at(found, 0, 3)))
        assert.are.equal(4, (SpokenWords.at(found, 12, 3)))
    end)
    it("counts as iOS does, in UTF-16 units", function()
        -- é is one unit and two bytes, the emoji two units and four bytes.
        local found = SpokenWords.locate("Café 😀 noir", { "Café", "noir" })
        assert.are.same({ { word = 1, from = 0, to = 4 }, { word = 2, from = 8, to = 12 } }, found)
    end)
    it("marks all the words of a range", function()
        local found = SpokenWords.locate("a well-known fact", { "a", "well", "known", "fact" })
        local first, last = SpokenWords.at(found, 2, 10)
        assert.are.equal(2, first)
        assert.are.equal(3, last)
    end)
    it("carries on after a word it can't find", function()
        local found = SpokenWords.locate("one three four", { "one", "two", "three", "four" })
        assert.are.equal(3, #found)
        assert.are.equal(4, (SpokenWords.at(found, 10, 4)))
    end)
    it("doesn't jump ahead to a later copy of a word", function()
        local found = SpokenWords.locate("we saw a long and winding road to the sea", { "sea", "we", "saw" })
        assert.are.equal(2, found[1].word)
    end)
    it("tells paragraphs and headings apart", function()
        local path = "/body[1]/DocFragment[1]/body[1]/"
        local heading = SpokenWords.getBlock(path .. "h1[1]/text()[1].9")
        assert.are.equal(path .. "h1[1]", heading)
        assert.is_false(heading == SpokenWords.getBlock(path .. "p[1]/text()[1].0"))
        assert.is_false(SpokenWords.getBlock(path .. "p[1]/text().4") == SpokenWords.getBlock(path .. "p[2]/text().0"))
        -- Italics in the middle of a sentence don't end it.
        assert.are.equal(SpokenWords.getBlock(path .. "p[1]/text()[1].9"),
            SpokenWords.getBlock(path .. "p[1]/i[1]/text().0"))
    end)
    it("has nothing for a pause", function()
        assert.is_nil((SpokenWords.at(SpokenWords.locate("yes, no", { "yes", "no" }), 3, 1)))
    end)
end)
