--[[--
Counts days of reading in a row.
--]]

-- Less than this isn't a day of reading.
local MIN_DAY_S = 60

local ReadingStreak = {}

--- A number for a day like 2026-12-24, one higher each day. Worked out here
-- because asking the system hundreds of times takes long enough to notice.
local function dayNumber(day)
    local y, m, d = day:match("(%d+)-(%d+)-(%d+)")
    y, m, d = tonumber(y), tonumber(m), tonumber(d)
    -- Years from March on, so that a leap day comes last.
    if m < 3 then y, m = y - 1, m + 12 end
    return 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400)
        + math.floor((153 * (m - 3) + 2) / 5) + d
end

--- Days in a row up to today, or to yesterday while today has none yet,
-- and the longest run ever. `days` maps day -> { seconds = … }.
function ReadingStreak.getStreaks(days, today)
    local list = {}
    for day, value in pairs(days) do
        if value.seconds >= MIN_DAY_S then table.insert(list, dayNumber(day)) end
    end
    table.sort(list)
    local now = dayNumber(today)
    local current, best, length, previous = 0, 0, 0, nil
    for _, number in ipairs(list) do
        length = previous == number - 1 and length + 1 or 1
        best = math.max(best, length)
        if number == now or number == now - 1 then current = length end
        previous = number
    end
    return current, best
end

return ReadingStreak
