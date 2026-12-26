--[[--
How the states of one book on several devices become one (see cloudsync.lua).

Each device writes only its own state, so there is nothing to lock and nothing
to resolve: these functions read them all and the newest wins. They only work
on plain tables, and have a test in spec/unit/cloudmerge_spec.lua.

A state:

    {
        device = "id", name = "iPad",
        position = { time = 1766590000, percent = 0.42, at = "/body/…" or 12 },
        status = "reading", rating = 4, status_time = 1766590000,
        annotations = { … },            -- KOReader's own
        deleted = { [key] = "2026-12-24 10:00:00" },
        removed = 1766590000,           -- deleted from iCloud, everywhere
        details = { time = 1766590000,  -- what the user changed in the book's details
            props = { title = … }, cover = "custom-….jpg" },
        book = { title = …, file = … },
    }
--]]

local CloudMerge = {}

--- The state with the newest position, or nil if none has one.
function CloudMerge.newestPosition(states)
    local newest
    for _, state in ipairs(states) do
        local position = state.position
        if position and position.time and (not newest or position.time > newest.position.time) then
            newest = state
        end
    end
    return newest
end

--- The state whose status and rating were set last.
function CloudMerge.newestStatus(states)
    local newest
    for _, state in ipairs(states) do
        if state.status_time and (not newest or state.status_time > newest.status_time) then
            newest = state
        end
    end
    return newest
end

--- The state in which the book's details or cover were changed last. One in
-- which they were changed back counts too: it has no props and no cover.
function CloudMerge.newestDetails(states)
    local newest
    for _, state in ipairs(states) do
        if state.details and (not newest or state.details.time > newest.details.time) then
            newest = state
        end
    end
    return newest
end

--- When the book was last deleted everywhere, unless it was read or added since.
function CloudMerge.removedTime(states)
    local removed
    for _, state in ipairs(states) do
        if state.removed and (not removed or state.removed > removed) then
            removed = state.removed
        end
    end
    return removed
end

--- Names an annotation the same on every device: when and where it was made
-- stays as it was when its note, color or text is edited.
function CloudMerge.key(annotation)
    return tostring(annotation.datetime) .. "|" .. tostring(annotation.page)
end

local function changedAt(annotation)
    return annotation.datetime_updated or annotation.datetime or ""
end

local function samePlace(a, b)
    if type(a) == "table" and type(b) == "table" then
        return a.page == b.page and a.x == b.x and a.y == b.y
    end
    return a == b
end

--- Whether two annotations mark the same text, made separately on two devices.
local function sameText(a, b)
    if not a.drawer and not b.drawer then return a.page == b.page end -- page bookmarks
    return a.drawer and b.drawer and samePlace(a.pos0, b.pos0) and samePlace(a.pos1, b.pos1)
end

--- What to write to start a book over: the newest position is its beginning,
-- it has no status or rating, and every highlight there is counts as deleted.
function CloudMerge.startOver(states, now, now_string)
    local deleted = {}
    for _, state in ipairs(states) do
        for key, time in pairs(state.deleted or {}) do
            if not deleted[key] or time > deleted[key] then deleted[key] = time end
        end
    end
    for _, state in ipairs(states) do
        for _, annotation in ipairs(state.annotations or {}) do
            deleted[CloudMerge.key(annotation)] = now_string
        end
    end
    return {
        -- A page number fits any book here: where it isn't one, the percentage counts.
        position = { time = now, percent = 0, at = 1 },
        status = false, rating = false, status_time = now,
        annotations = {}, deleted = deleted,
    }
end

--- What this device has deleted: annotations it had when it last wrote its
-- state, and doesn't have now. Markers it wrote before are kept.
function CloudMerge.findDeleted(before, now, now_string)
    local deleted = {}
    for key, time in pairs(before and before.deleted or {}) do
        deleted[key] = time
    end
    local have = {}
    for _, annotation in ipairs(now) do
        have[CloudMerge.key(annotation)] = true
    end
    for _, annotation in ipairs(before and before.annotations or {}) do
        local key = CloudMerge.key(annotation)
        if not have[key] then deleted[key] = deleted[key] or now_string end
    end
    -- Undone, or made again.
    for key in pairs(have) do deleted[key] = nil end
    return deleted
end

--- Merges other devices' annotations into this device's.
-- @return the merged list, and whether it differs from `own`
function CloudMerge.annotations(own, own_deleted, states)
    local kind = own[1] and type(own[1].page) -- xpointers don't fit pages, or the other way around
    local deleted = {}
    local function addDeleted(from)
        for key, time in pairs(from or {}) do
            if not deleted[key] or time > deleted[key] then deleted[key] = time end
        end
    end
    addDeleted(own_deleted)
    for _, state in ipairs(states) do addDeleted(state.deleted) end

    local order, by_key, changed = {}, {}, false
    for _, annotation in ipairs(own) do
        local key = CloudMerge.key(annotation)
        if not by_key[key] then table.insert(order, key) end
        by_key[key] = annotation
    end
    for _, state in ipairs(states) do
        for _, annotation in ipairs(state.annotations or {}) do
            kind = kind or type(annotation.page)
            if type(annotation.page) == kind then
                local key = CloudMerge.key(annotation)
                local mine = by_key[key]
                if mine then
                    if changedAt(annotation) > changedAt(mine) then
                        by_key[key] = annotation
                        changed = true
                    end
                else
                    local duplicate
                    for _, other in ipairs(order) do
                        if sameText(by_key[other], annotation) then
                            duplicate = true
                            break
                        end
                    end
                    if not duplicate and not (deleted[key] and deleted[key] >= changedAt(annotation)) then
                        by_key[key] = annotation
                        table.insert(order, key)
                        changed = true
                    end
                end
            end
        end
    end

    local merged = {}
    for _, key in ipairs(order) do
        local annotation = by_key[key]
        if deleted[key] and deleted[key] >= changedAt(annotation) then
            changed = true
        else
            table.insert(merged, annotation)
        end
    end
    return merged, changed
end

return CloudMerge
