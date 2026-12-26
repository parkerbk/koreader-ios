describe("Paged text", function()
    local PagedText
    setup(function() PagedText = require("pagedtext") end)

    -- A line of words of 10 by 10, 5 apart.
    local function line(x, y, text, height)
        local boxes = { x0 = x, y0 = y, y1 = y + (height or 10) }
        for word in text:gmatch("%S+") do
            table.insert(boxes, { x0 = x, y0 = y, x1 = x + #word * 5, y1 = y + (height or 10), word = word })
            x = x + #word * 5 + 3
        end
        boxes.x1 = x - 3
        return boxes
    end
    local function open(...)
        local pages = { ... }
        return PagedText:new{ document = {
            getPageCount = function() return #pages end,
            getPageTextBoxes = function(_, page) return pages[page] end,
        } }
    end

    it("leaves out running headers and page numbers", function()
        local text = open(
            { line(50, 20, "A Long Story 1"), line(50, 60, "It began."), line(50, 72, "It went on."), line(50, 84, "And on."), line(200, 700, "i") },
            { line(50, 20, "A Long Story 2"), line(50, 60, "Then it"), line(50, 72, "ended there."), line(50, 84, "Truly."), line(200, 700, "2") })
        assert.are.equal("It began. It went on. And on.", (text:getText(1):gsub("\n", " ")))
        assert.are.equal("Then it ended there. Truly.", (text:getText(2):gsub("\n", " ")))
    end)
    it("keeps a first line that no other page has", function()
        local text = open({ line(50, 20, "Chapter one") }, { line(50, 20, "It began") })
        assert.are.equal("Chapter one", text:getText(1))
    end)
    it("puts hyphenated words together", function()
        local text = open({ line(50, 60, "It was a won-"), line(50, 72, "derful day for well-"), line(50, 84, "Known people") })
        assert.are.equal("It was a wonderful day for well- Known people", (text:getText(1):gsub("\n", " ")))
        assert.is_true(text:getWords(1)[4].is_split)
    end)
    it("tells paragraphs apart by an indent, a gap or a short line", function()
        local text = open({
            line(50, 60, "The first paragraph is this long one"),
            line(50, 72, "and it carries on to a second line"),
            line(65, 84, "Indented is the start of the second one"),
            line(50, 96, "which carries on as well to be longer"),
            line(50, 120, "after a gap comes a third that is longish"),
            line(50, 132, "short."),
            line(50, 144, "Then a fourth starts with a big letter"),
        })
        local _, breaks = text:getText(1):gsub("\n", "")
        assert.are.equal(3, breaks)
    end)
    it("doesn't break a paragraph at the end of a column", function()
        local text = open({
            line(50, 60, "the left column has a sentence that"), line(50, 72, "goes on at the top of the"),
            line(300, 60, "right column and ends there for now"), line(300, 72, "with more."),
        })
        assert.is_nil((text:getText(1):find("\n")))
    end)
    it("finds a name as a whole word, over lines and pages", function()
        local text = open(
            { line(50, 60, "We met Anna"), line(50, 72, "Karenina at noon. Annabel left.") },
            { line(50, 60, "ANNA KARENINA'S train was late"), line(50, 72, "again") })
        local found = text:find("Anna Karenina", 2, 3)
        assert.are.equal(2, #found)
        assert.are.equal("We met ", found[1].before)
        assert.are.equal("Anna Karenina at noon. Annabel", found[1].text)
        assert.are.equal(2, found[2].page)
        assert.are.equal(2, #text:find("Anna", 2))
        assert.are.equal(1, #text:find("Anna Karenina", 1))
    end)
    it("finds the word at a position", function()
        local text = open({ line(50, 60, "one two three"), line(50, 72, "four five six") })
        assert.are.equal(2, text:getWordAt(1, { x = 70, y = 65 }))
        assert.are.equal(6, text:getWordAt(1, { x = 500, y = 75 }))
    end)
    it("gets pages ready in steps, and can be stopped", function()
        local clock, later, is_done = 0, nil, false
        local function now() clock = clock + 0.04 return clock end
        local function schedule(func) later = func end
        local pages = { { line(50, 60, "a") }, { line(50, 60, "b") }, { line(50, 60, "c") }, { line(50, 60, "d") } }
        local stop = open(unpack(pages)):prepare(4, schedule, now, function() is_done = true end)
        assert.is_false(is_done)
        for _ = 1, 9 do later() end
        assert.is_true(is_done)
        is_done = false
        stop = open(unpack(pages)):prepare(4, schedule, now, function() is_done = true end)
        stop()
        later()
        assert.is_false(is_done)
        assert.is_nil(open(unpack(pages)):prepare(4, schedule, function() return 0 end, function() is_done = true end))
        assert.is_true(is_done)
    end)
    it("has nothing for a scan", function()
        local text = open({})
        assert.are.equal("", text:getText(1))
        assert.are.equal(0, #text:getWords(1))
    end)
end)
