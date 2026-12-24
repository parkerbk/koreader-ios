--[[--
Reading goal, streak and statistics from the statistics plugin's database, for
the library's Home and the native statistics screen (iOS only, see
platform/ios/ReadingStats.swift).
--]]

local DataStorage = require("datastorage")
local LocalDay = require("localday")
local getStreaks = require("readingstreak").getStreaks
local NativeScreen = require("ui/widget/nativescreen")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local DB_PATH = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
local DEFAULT_GOAL = 20 -- minutes a day
local DAY_S = 24 * 60 * 60
local MIN_BOOK_S = 60
local TOP_BOOKS = 10

local ReadingStats = {}

--- Runs queries on the database, if there is one: fn(conn) -> result.
local function withDB(fn)
    if lfs.attributes(DB_PATH, "mode") ~= "file" then return end
    local ok, conn = pcall(require("lua-ljsqlite3/init").open, DB_PATH, "ro")
    if not ok then
        logger.warn("readingstats: can't open the database", conn)
        return
    end
    local result
    ok, result = pcall(fn, conn)
    conn:close()
    if not ok then
        logger.warn("readingstats:", result)
        return
    end
    return result
end

local function dayString(time)
    return os.date("%Y-%m-%d", time)
end

--- An SQL expression for the local day of what's in the database, or nil if it's empty.
local function getDaySQL(conn)
    local first, last = conn:rowexec("SELECT min(start_time), max(start_time) FROM page_stat_data;")
    return first and LocalDay.toSQL("start_time", tonumber(first), tonumber(last))
end

--- Seconds read by day.
local function getDays()
    local mtime = lfs.attributes(DB_PATH, "modification")
    if ReadingStats.days and ReadingStats.days_mtime == mtime then return ReadingStats.days end
    local days = withDB(function(conn)
        local result = {}
        local day = getDaySQL(conn)
        if not day then return result end
        local rows, count = conn:exec(string.format(
            "SELECT %s AS day, sum(duration) FROM page_stat_data GROUP BY day;", day))
        for i = 1, count or 0 do
            result[LocalDay.toString(tonumber(rows[1][i]))] = { seconds = tonumber(rows[2][i]) }
        end
        return result
    end) or {}
    ReadingStats.days, ReadingStats.days_mtime = days, mtime
    return days
end

--- Pages read, where one read again on another day counts again.
local function getPageCount()
    return withDB(function(conn)
        local day = getDaySQL(conn)
        return day and tonumber((conn:rowexec(string.format(
            "SELECT count(*) FROM (SELECT DISTINCT %s, id_book, page FROM page_stat_data);", day))))
    end) or 0
end

function ReadingStats.getGoal()
    return G_reader_settings:readSetting("reading_goal_minutes") or DEFAULT_GOAL
end

--- For the library's Home.
function ReadingStats.getToday()
    local days, today = getDays(), dayString()
    return {
        goal = ReadingStats.getGoal(),
        seconds = days[today] and days[today].seconds or 0,
        streak = getStreaks(days, today),
    }
end

--- What was spent on one book, by its id in the database.
function ReadingStats.getBook(id)
    return withDB(function(conn)
        local seconds, days, since = conn:rowexec(string.format([[
            SELECT sum(duration), count(DISTINCT date(start_time, 'unixepoch', 'localtime')), min(start_time)
            FROM page_stat_data WHERE id_book = %d;]], tonumber(id)))
        seconds = tonumber(seconds)
        if not seconds or seconds < MIN_BOOK_S then return end
        return { seconds = seconds, days = tonumber(days), since = tonumber(since) }
    end)
end

--- The books read the longest since a time.
local function getTopBooks(since)
    return withDB(function(conn)
        local books = {}
        local rows, count = conn:exec(string.format([[
            SELECT book.title, book.authors, book.md5, sum(page_stat_data.duration) AS seconds
            FROM page_stat_data JOIN book ON book.id = page_stat_data.id_book
            WHERE start_time >= %d GROUP BY book.id HAVING seconds >= %d
            ORDER BY seconds DESC LIMIT %d;]], since, MIN_BOOK_S, TOP_BOOKS))
        for i = 1, count or 0 do
            local authors = rows[2][i]
            table.insert(books, {
                title = rows[1][i],
                author = authors and authors ~= "N/A" and authors:gsub("\n", ", ") or nil,
                md5 = rows[3][i],
                seconds = tonumber(rows[4][i]),
            })
        end
        return books
    end) or {}
end

--- Books marked as finished this year, the latest first.
local function getFinished(year)
    local BookList = require("ui/widget/booklist")
    local NativeLibrary = require("apps/filemanager/nativelibrary")
    local finished = {}
    for path, book in pairs(NativeLibrary.books) do
        if book.status == "complete" and BookList.hasBookBeenOpened(path) then
            local summary = BookList.getDocSettings(path):readSetting("summary")
            local day = summary and summary.modified
            if type(day) == "string" and day:sub(1, 4) == year then
                table.insert(finished, { path = path, title = book.title, cover = book.cover, day = day })
            end
        end
    end
    table.sort(finished, function(a, b)
        if a.day ~= b.day then return a.day > b.day end
        return a.title < b.title
    end)
    return finished
end

--- Shows the statistics screen. `ui` is the file manager or the reader.
function ReadingStats:show(ui)
    local NativeLibrary = require("apps/filemanager/nativelibrary")
    local today = dayString()
    local days = getDays()
    local current, best = getStreaks(days, today)
    local list, seconds, pages = {}, 0, getPageCount()
    for day, value in pairs(days) do
        seconds = seconds + value.seconds
        table.insert(list, { day = day, seconds = value.seconds })
    end
    local covers = {}
    for path, file in pairs(NativeLibrary.files) do
        if file.id and NativeLibrary.books[path] then covers[file.id] = NativeLibrary.books[path].cover end
    end
    local books = getTopBooks(os.time() - 365 * DAY_S)
    for _, book in ipairs(books) do
        book.cover = book.md5 and covers[book.md5]
        book.md5 = nil
    end
    local finished = getFinished(today:sub(1, 4))

    local screen
    screen = NativeScreen:new{
        name = "readingstats",
        screen = "stats",
        over_cover = true,
        snapshot = function()
            return {
                goal = ReadingStats.getGoal(),
                today = today,
                streak = current,
                best_streak = best,
                days = #list > 0 and list or nil,
                seconds = seconds,
                pages = pages,
                books = #books > 0 and books or nil,
                finished = #finished > 0 and finished or nil,
                has_more = ui.statistics and true or nil,
            }
        end,
        on_event = function(event, values)
            if event == "set_goal" then
                G_reader_settings:saveSetting("reading_goal_minutes", math.max(5, math.min(values.minutes, 600)))
                if NativeLibrary.instance then NativeLibrary.instance:update() end
                screen:updateSoon()
            elseif event == "more" then
                screen:close()
                ui.statistics:onShowCalendarView()
            end
        end,
    }
    UIManager:show(screen)
end

return ReadingStats
