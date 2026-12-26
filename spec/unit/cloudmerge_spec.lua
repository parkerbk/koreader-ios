describe("CloudMerge", function()
    local CloudMerge
    setup(function()
        CloudMerge = require("cloudmerge")
    end)

    local function mark(time, page, more)
        local annotation = { datetime = time, page = page, drawer = "lighten", pos0 = page, pos1 = page .. "-end" }
        for k, v in pairs(more or {}) do annotation[k] = v end
        return annotation
    end

    it("should pick the newest position", function()
        local newest = CloudMerge.newestPosition{
            { name = "a", position = { time = 10 } },
            { name = "b", position = { time = 30 } },
            { name = "c" },
        }
        assert.are.equal("b", newest.name)
        assert.is_nil(CloudMerge.newestPosition{ { name = "c" } })
    end)

    it("should add another device's highlights", function()
        local merged, changed = CloudMerge.annotations({ mark("1", "/a") }, {}, { { annotations = { mark("2", "/b") } } })
        assert.are.equal(2, #merged)
        assert.is_true(changed)
    end)

    it("should leave things alone when nothing is new", function()
        local own = { mark("1", "/a") }
        local merged, changed = CloudMerge.annotations(own, {}, { { annotations = { mark("1", "/a") } } })
        assert.are.equal(1, #merged)
        assert.is_false(changed)
    end)

    it("should keep the latest edit", function()
        local merged = CloudMerge.annotations({ mark("1", "/a", { note = "old", datetime_updated = "3" }) }, {},
            { { annotations = { mark("1", "/a", { note = "new", datetime_updated = "5" }) } } })
        assert.are.equal("new", merged[1].note)
        merged = CloudMerge.annotations({ mark("1", "/a", { note = "mine", datetime_updated = "7" }) }, {},
            { { annotations = { mark("1", "/a", { note = "new", datetime_updated = "5" }) } } })
        assert.are.equal("mine", merged[1].note)
    end)

    it("should not bring a deleted highlight back", function()
        local before = { annotations = { mark("1", "/a"), mark("2", "/b") } }
        local deleted = CloudMerge.findDeleted(before, { mark("2", "/b") }, "4")
        assert.are.equal("4", deleted["1|/a"])
        local merged, changed = CloudMerge.annotations({ mark("2", "/b") }, deleted, { before })
        assert.are.equal(1, #merged)
        assert.is_false(changed)
    end)

    it("should delete what another device deleted", function()
        local merged, changed = CloudMerge.annotations({ mark("1", "/a") }, {}, { { deleted = { ["1|/a"] = "4" } } })
        assert.are.equal(0, #merged)
        assert.is_true(changed)
    end)

    it("should keep a highlight edited after it was deleted elsewhere", function()
        local merged = CloudMerge.annotations({ mark("1", "/a", { datetime_updated = "9" }) }, {},
            { { deleted = { ["1|/a"] = "4" } } })
        assert.are.equal(1, #merged)
    end)

    it("should forget a deletion that was undone", function()
        local before = { deleted = { ["1|/a"] = "4" } }
        assert.is_nil(CloudMerge.findDeleted(before, { mark("1", "/a") }, "5")["1|/a"])
    end)

    it("should show the same text highlighted on two devices once", function()
        local merged = CloudMerge.annotations({ mark("1", "/a") }, {}, { { annotations = { mark("2", "/a") } } })
        assert.are.equal(1, #merged)
    end)

    it("should start a book over everywhere", function()
        local other = {
            position = { time = 50, percent = 0.6, at = "/body/p[9]" }, status = "complete", status_time = 50,
            annotations = { { datetime = "2026-01-01 10:00:00", page = "/body/p[3]" } },
            deleted = { ["x|y"] = "2025-01-01 10:00:00" },
        }
        local state = CloudMerge.startOver({ other }, 100, "2026-02-01 10:00:00")
        assert.are.equal(state, CloudMerge.newestPosition({ other, state }))
        assert.are.equal(state, CloudMerge.newestStatus({ other, state }))
        assert.are.equal(0, state.position.percent)
        assert.are.equal("2025-01-01 10:00:00", state.deleted["x|y"])
        local merged = CloudMerge.annotations({}, state.deleted, { other })
        assert.are.equal(0, #merged)
        merged = CloudMerge.annotations(other.annotations, other.deleted, { state })
        assert.are.equal(0, #merged)
    end)
    it("should take the details changed last, and changed back too", function()
        local old = { details = { time = 5, props = { title = "Old" } } }
        local new = { details = { time = 9, props = {} } }
        assert.are.equal(new, CloudMerge.newestDetails({ {}, old, new }))
        assert.are.equal(old, CloudMerge.newestDetails({ old, {} }))
        assert.is_nil(CloudMerge.newestDetails({ {} }))
    end)

    it("should not mix pages with xpointers", function()
        local merged = CloudMerge.annotations({ mark("1", "/a") }, {}, { { annotations = { mark("2", 5) } } })
        assert.are.equal(1, #merged)
    end)
end)
