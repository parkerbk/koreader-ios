--[[--
Counts days of reading in a row.
--]]

local DAY_S = 24 * 60 * 60
-- Less than this isn't a day of reading.
local MIN_DAY_S = 60

local ReadingStreak = {}

--- The day before, whatever daylight saving does.
local function dayBefore(day)
    local y, m, d = day:match("(%d+)-(%d+)-(%d+)")
    return os.date("%Y-%m-%d", os.time{ year = y, month = m, day = d, hour = 12 } - DAY_S)
end

--- Days in a row up to today, or to yesterday while today has none yet,
-- and the longest run ever. `days` maps day -> { seconds = … }.
function ReadingStreak.getStreaks(days, today)
    local function read(day) return days[day] and days[day].seconds >= MIN_DAY_S end
    local function run(day)
        local length = 0
        while read(day) do
            length = length + 1
            day = dayBefore(day)
        end
        return length
    end
    local current = run(read(today) and today or dayBefore(today))
    -- The longest run, from the oldest day on.
    local list = {}
    for day in pairs(days) do
        if read(day) then table.insert(list, day) end
    end
    table.sort(list)
    local best, length, previous = 0, 0, nil
    for _, day in ipairs(list) do
        length = previous and dayBefore(day) == previous and length + 1 or 1
        best = math.max(best, length)
        previous = day
    end
    return current, best
end

return ReadingStreak
