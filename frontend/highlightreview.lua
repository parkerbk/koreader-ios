--[[--
Which highlights to bring back today. Plain tables in and out, so that it can be tested.

A highlight is { key = , book = , day = "2026-12-24", … }; `day` is when it was made.
The state, kept between days: { day = , keys = { … }, done = , shown = { key -> day } }.
--]]

local md5 = require("ffi/sha2").md5

local HighlightReview = {
    PER_DAY = 5,
    PER_BOOK = 2,
}

--- Adds to today's keys: never shown first, then shown the longest ago, in an
-- order that changes with the day.
local function add(state, highlights, today, count)
    local taken = {}
    for _, key in ipairs(state.keys) do taken[key] = true end
    local candidates = {}
    for _, highlight in ipairs(highlights) do
        if not taken[highlight.key] and highlight.day ~= today then
            table.insert(candidates, {
                key = highlight.key,
                book = highlight.book,
                shown = state.shown[highlight.key] or "",
                order = md5(today .. highlight.key),
            })
        end
    end
    table.sort(candidates, function(a, b)
        if a.shown ~= b.shown then return a.shown < b.shown end
        if a.order ~= b.order then return a.order < b.order end
        return a.key < b.key
    end)
    local by_book, left = {}, {}
    local function take(candidate)
        table.insert(state.keys, candidate.key)
        state.shown[candidate.key] = today
        count = count - 1
    end
    for _, candidate in ipairs(candidates) do
        if count == 0 then return end
        local n = by_book[candidate.book] or 0
        if n < HighlightReview.PER_BOOK then
            by_book[candidate.book] = n + 1
            take(candidate)
        else
            table.insert(left, candidate)
        end
    end
    for _, candidate in ipairs(left) do
        if count == 0 then return end
        take(candidate)
    end
end

--- Today's highlights, in the order to show them. Changes `state`; with `more`,
-- adds another day's worth.
-- @return the highlights, and whether there are others that could be added
function HighlightReview.today(state, highlights, today, more)
    local by_key = {}
    for _, highlight in ipairs(highlights) do by_key[highlight.key] = highlight end
    state.shown = state.shown or {}
    -- Deleted ones, and those of books that are gone, needn't be remembered.
    for key in pairs(state.shown) do
        if not by_key[key] then state.shown[key] = nil end
    end
    if state.day ~= today then
        state.day, state.keys, state.done = today, {}, nil
    end
    local keys = {}
    for _, key in ipairs(state.keys or {}) do
        if by_key[key] then table.insert(keys, key) end
    end
    state.keys = keys
    if #keys == 0 or more then
        add(state, highlights, today, HighlightReview.PER_DAY)
    end
    local result, taken = {}, {}
    for _, key in ipairs(state.keys) do
        table.insert(result, by_key[key])
        taken[key] = true
    end
    local has_more = false
    for _, highlight in ipairs(highlights) do
        if not taken[highlight.key] and highlight.day ~= today then has_more = true break end
    end
    return result, has_more
end

return HighlightReview
