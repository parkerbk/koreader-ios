describe("LocalDay", function()
    local LocalDay = require("localday")

    local function dayOf(time, from, to)
        local changes, last = LocalDay.getChanges(from, to)
        local offset = last
        for _, change in ipairs(changes) do
            if time < change.before then offset = change.offset break end
        end
        return LocalDay.toString(math.floor((time + offset) / 86400))
    end

    it("should agree with the system for every hour of three years", function()
        local from, to = 1704067200, 1798761600 -- 2024 to 2026
        local changes, last = LocalDay.getChanges(from, to)
        local index, wrong = 1, 0
        for time = from, to, 1800 do
            while changes[index] and time >= changes[index].before do index = index + 1 end
            local offset = changes[index] and changes[index].offset or last
            if LocalDay.toString(math.floor((time + offset) / 86400)) ~= os.date("%Y-%m-%d", time) then
                wrong = wrong + 1
            end
        end
        assert.are.equal(0, wrong)
    end)

    it("should be exact to the second where the offset changes", function()
        local from, to = 1704067200, 1798761600
        for _, change in ipairs((LocalDay.getChanges(from, to))) do
            for time = change.before - 2, change.before + 2 do
                assert.are.equal(os.date("%Y-%m-%d", time), dayOf(time, from, to))
            end
        end
    end)

    it("should cope with a single moment", function()
        local changes = LocalDay.getChanges(1790000000, 1790000000)
        assert.are.equal(0, #changes)
        local sql = LocalDay.toSQL("start_time", 1790000000, 1790000000)
        assert.is_true(sql:match("^%(start_time %+ %-?%d+%) / 86400$") ~= nil)
    end)
end)
