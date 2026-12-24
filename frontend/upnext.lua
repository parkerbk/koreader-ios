--[[--
What to read after a book. Plain tables in and out, so that it can be tested.
--]]

local UpNext = {}

-- A book read this far is as good as finished.
local NEARLY_DONE = 0.98

local function sameSeries(a, b)
    return a.series and b.series and a.series:lower() == b.series:lower()
end

--- books: path -> what the library knows of it (NativeLibrary:describe).
-- Returns the path to read next and why: "series", "started" or "new".
function UpNext.choose(books, current_path)
    local current = books[current_path]
    local best, best_reason, best_rank, best_value
    for path, book in pairs(books) do
        if path ~= current_path and book.status ~= "complete" then
            local reason, rank, value -- the lowest rank wins, then the lowest value
            if current and sameSeries(current, book) and current.series_index and book.series_index
                    and book.series_index > current.series_index then
                reason, rank, value = "series", 1, book.series_index
            elseif book.status == "reading" and (book.percent or 0) < NEARLY_DONE then
                reason, rank, value = "started", 2, -(book.opened or 0)
            elseif book.status == "new" then
                reason, rank, value = "new", 3, -(book.added or 0)
            end
            if rank and (not best or rank < best_rank or rank == best_rank
                    and (value < best_value or value == best_value and path < best)) then
                best, best_reason, best_rank, best_value = path, reason, rank, value
            end
        end
    end
    return best, best_reason
end

return UpNext
