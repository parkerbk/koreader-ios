describe("Reading streaks", function()
    local getStreaks
    setup(function()
        getStreaks = require("readingstreak").getStreaks
    end)

    local function days(...)
        local result = {}
        for _, day in ipairs({...}) do result[day] = { seconds = 600 } end
        return result
    end

    it("counts up to today", function()
        local current, best = getStreaks(days("2026-03-07", "2026-03-08", "2026-03-09"), "2026-03-09")
        assert.are.equal(3, current)
        assert.are.equal(3, best)
    end)
    it("keeps the streak until today is over", function()
        assert.are.equal(2, (getStreaks(days("2026-10-31", "2026-11-01"), "2026-11-02")))
        assert.are.equal(0, (getStreaks(days("2026-10-31", "2026-11-01"), "2026-11-03")))
    end)
    it("goes over the ends of months and years", function()
        assert.are.equal(3, (getStreaks(days("2026-12-31", "2027-01-01", "2027-01-02"), "2027-01-02")))
    end)
    it("finds the longest run", function()
        local current, best = getStreaks(days("2026-01-01", "2026-01-02", "2026-01-03", "2026-02-01"), "2026-02-01")
        assert.are.equal(1, current)
        assert.are.equal(3, best)
    end)
    it("doesn't count a glance", function()
        local current, best = getStreaks({ ["2026-01-01"] = { seconds = 20 } }, "2026-01-01")
        assert.are.equal(0, current)
        assert.are.equal(0, best)
    end)
end)
