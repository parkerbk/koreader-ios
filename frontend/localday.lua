--[[--
Which local day a time falls on, for whole tables at once.

SQLite's strftime(…, 'localtime') asks the system for the time zone on every
row, which takes longer than everything else in the query. The offset from UTC
only changes twice a year at most, so it's found once here and becomes plain
arithmetic in SQL.
--]]

local DAY_S = 24 * 60 * 60
local STEP_S = 7 * DAY_S -- no zone changes its offset twice in a week

local LocalDay = {}

--- Seconds to add to UTC to get the local time.
local function getOffset(time)
    local here, utc = os.date("*t", time), os.date("!*t", time)
    local days = here.yday - utc.yday
    if days > 1 then days = -1 elseif days < -1 then days = 1 end -- around New Year
    return days * DAY_S + (here.hour - utc.hour) * 3600 + (here.min - utc.min) * 60 + here.sec - utc.sec
end

--- When the offset changes between two times, and what it is before that.
-- @treturn table { { before = time, offset = seconds }, … }
-- @treturn number the offset after the last change
function LocalDay.getChanges(from, to)
    local changes = {}
    local offset = getOffset(from)
    local time = from
    while time < to do
        local next_time = math.min(time + STEP_S, to)
        local next_offset = getOffset(next_time)
        if next_offset ~= offset then
            local low, high = time, next_time
            while high - low > 1 do
                local middle = math.floor((low + high) / 2)
                if getOffset(middle) == offset then low = middle else high = middle end
            end
            table.insert(changes, { before = high, offset = offset })
            offset = next_offset
        end
        time = next_time
    end
    return changes, offset
end

--- An SQL expression for the number of the local day a column's time is on.
function LocalDay.toSQL(column, from, to)
    local changes, last = LocalDay.getChanges(from, to)
    local offset = string.format("%d", last)
    if #changes > 0 then
        local cases = {}
        for _, change in ipairs(changes) do
            table.insert(cases, string.format("WHEN %s < %d THEN %d", column, change.before, change.offset))
        end
        offset = string.format("CASE %s ELSE %d END", table.concat(cases, " "), last)
    end
    return string.format("(%s + %s) / %d", column, offset, DAY_S)
end

--- The day with that number, like 2026-12-24.
function LocalDay.toString(number)
    return os.date("!%Y-%m-%d", number * DAY_S)
end

return LocalDay
