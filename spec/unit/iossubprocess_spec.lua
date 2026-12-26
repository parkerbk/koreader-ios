describe("iOS subprocesses", function()
    local Subprocess, util, http, answers, started, scheduled, pipes, clock, background, blocking

    local function install()
        package.loaded["device/sdl/iossubprocess"] = nil
        Subprocess = require("device/sdl/iossubprocess")
        http = { TIMEOUT = 60, USERAGENT = "ua", request = function() blocking = blocking + 1 return 1, 200, {}, "blocking" end }
        package.loaded["socket.http"] = http
        package.loaded["ssl.https"] = { TIMEOUT = 60, request = http.request }
        package.loaded["socketutil"] = { block_timeout = 60, total_timeout = -1 }
        answers, started, scheduled, pipes, clock, background, blocking = {}, {}, {}, {}, 0, false, 0
        util = {
            isSubProcessDone = function() return true end,
            terminateSubProcess = function() end,
            getNonBlockingReadSize = function(fd) return #pipes[fd] end,
            readAllFromFD = function(fd) return pipes[fd] end,
        }
        Subprocess:install(util, {
            http = {
                start = function(order, body)
                    if order:find("refused", 1, true) then return 0 end
                    table.insert(started, { order = require("json").decode(order), body = body })
                    return #started
                end,
                take = function(id) return answers[id] end,
                cancel = function(id) started[id].cancelled = true end,
            },
            pipe = {
                open = function() pipes[7] = "" return 7, 8 end,
                close = function(fd) pipes.closed = fd end,
            },
            setInlineChild = function() end,
            isInBackground = function() return background end,
            schedule = function(_, fn) table.insert(scheduled, fn) end,
            sleep = function()
                clock = clock + 1
                if clock > 3 then answers[1] = '{"status":200}' end
            end,
            now = function() return clock end,
            log = function() end,
            describe = function() return "" end,
        })
    end

    local function tick()
        local fns = scheduled
        scheduled = {}
        for _, fn in ipairs(fns) do fn() end
    end

    local function answer(id, body, more)
        local path = (os.getenv("TMPDIR") or "/tmp") .. "/ko-subprocess-spec-" .. id
        local file = io.open(path, "wb")
        file:write(body)
        file:close()
        answers[id] = string.format('{"status":200,"headers":{"x-a":"b"},"file":"%s"%s}', path, more or "")
        return path
    end

    it("should run a child without requests at once", function()
        install()
        local ran
        local pid = util.runInSubProcess(function() ran = true end)
        assert.is_true(ran)
        assert.is_true(util.isSubProcessDone(pid))
        assert.are.equal(0, #scheduled)
    end)

    it("should go on while a child waits, then give it the answer", function()
        install()
        local out, code, headers
        local chunks = {}
        local pid = util.runInSubProcess(function()
            local ok, result
            ok, result, code, headers = pcall(http.request, {
                url = "https://a.b/c?d=e", method = "POST", headers = { Authorization = "x", ["Content-Length"] = 2 },
                source = require("ltn12").source.string("hi"), sink = require("ltn12").sink.table(chunks),
            })
            out = ok and result
        end)
        assert.is_false(util.isSubProcessDone(pid))
        assert.are.equal("hi", started[1].body)
        assert.are.equal("x", started[1].order.headers.authorization)
        assert.is_nil(started[1].order.headers["content-length"])
        assert.are.equal(0, started[1].order.redirects)
        tick()
        assert.is_nil(out)
        local path = answer(1, "body")
        tick()
        assert.are.equal(1, out)
        assert.are.equal(200, code)
        assert.are.equal("b", headers["x-a"])
        assert.are.equal("body", table.concat(chunks))
        assert.is_true(util.isSubProcessDone(pid))
        assert.is_nil(io.open(path))
        assert.are.equal(0, blocking)
        assert.are.equal(0, #scheduled)
    end)

    it("should keep children apart", function()
        install()
        local order = {}
        local function child(name, timeout)
            return function()
                http.TIMEOUT = timeout
                http.request("https://a.b/" .. name)
                table.insert(order, name .. http.TIMEOUT)
            end
        end
        util.runInSubProcess(child("one", 5))
        util.runInSubProcess(child("two", 9))
        assert.are.equal(60, http.TIMEOUT)
        assert.are.equal(5, started[1].order.timeout)
        assert.are.equal(9, started[2].order.timeout)
        answer(2, "")
        tick()
        answer(1, "")
        tick()
        assert.are.same({ "two9", "one5" }, order)
        assert.are.equal(60, http.TIMEOUT)
    end)

    it("should show nothing in the pipe until the child has ended", function()
        install()
        local pid, fd = util.runInSubProcess(function(_, write_fd)
            pipes[7] = "part"
            http.request("https://a.b/")
            pipes[7] = "part and rest"
            assert(write_fd == 8)
        end, true)
        assert.are.equal(0, util.getNonBlockingReadSize(fd))
        assert.is_false(util.isSubProcessDone(pid))
        assert.are.equal("part and rest", util.readAllFromFD(fd)) -- waits
        assert.are.equal(8, pipes.closed)
        assert.is_true(util.isSubProcessDone(pid, true))
    end)

    it("should pass errors on, and give up in the end", function()
        install()
        local err
        local function child()
            package.loaded["socketutil"].total_timeout = 10
            http.TIMEOUT = 5
            local _
            _, err = http.request("https://a.b/")
        end
        util.runInSubProcess(child)
        answers[1] = '{"error":"connection refused"}'
        tick()
        assert.are.equal("connection refused", err)
        util.runInSubProcess(child)
        clock = 16
        tick()
        assert.are.equal("timeout", err)
        assert.is_true(started[2].cancelled)
    end)

    it("should end a child", function()
        install()
        local after
        local pid = util.runInSubProcess(function() http.request("https://a.b/") after = true end)
        util.terminateSubProcess(pid)
        assert.is_true(util.isSubProcessDone(pid))
        assert.is_true(started[1].cancelled)
        answer(1, "")
        tick()
        assert.is_nil(after)
    end)

    it("should leave other requests to LuaSocket", function()
        install()
        util.runInSubProcess(function()
            http.request("ftp://a.b/")
            http.request{ url = "https://a.b/", verify = "none" }
            http.request("https://refused/")
            coroutine.wrap(function() http.request("https://a.b/") end)()
        end)
        assert.are.equal(4, blocking)
        assert.are.equal(0, #started)
    end)

    it("should wait for requests of the app itself", function()
        install()
        Subprocess:wrapRequests()
        local ok, code = http.request{ url = "http://u:p%20w@a.b/x" }
        assert.are.equal(1, ok)
        assert.are.equal(200, code)
        assert.are.equal("http://a.b/x", started[1].order.url)
        assert.are.equal("Basic " .. require("mime").b64("u:p w"), started[1].order.headers.authorization)
        assert.are.equal(0, blocking)
    end)

    it("should let the caller skip a body by its headers", function()
        install()
        Subprocess:wrapRequests()
        local got = {}
        answer(1, "moved")
        local _, code, headers = http.request{ url = "https://a.b/", redirect = false, sink = require("ltn12").sink.table(got),
            response_headers = function(status) return status == 200 end }
        assert.are.equal(200, code)
        assert.are.equal("b", headers["x-a"])
        assert.are.equal(0, #got)
        assert.are.equal(0, blocking)
    end)

    it("should leave the app's requests to LuaSocket when iOS refuses or can't show progress", function()
        install()
        Subprocess:wrapRequests()
        answers[1] = '{"error":"insecure"}'
        local request = { url = "http://a.b/", method = "POST", source = require("ltn12").source.string("body") }
        http.request(request)
        assert.are.equal(1, blocking)
        assert.are.equal("body", request.source())
        local sink = function() return 1 end
        package.loaded["socketutil"].progress_sinks = { [sink] = true }
        http.request{ url = "https://a.b/", sink = sink }
        assert.are.equal(2, blocking)
        background = true
        http.request("https://a.b/")
        assert.are.equal(3, blocking)
        assert.are.equal(1, #started)
    end)

    it("should never block in the background", function()
        install()
        local err
        util.runInSubProcess(function()
            http.request("https://a.b/")
            local _
            _, err = http.request("http://a.b/")
        end)
        background = true
        answer(1, "")
        tick()
        answers[2] = '{"error":"insecure"}' -- LuaSocket would have to
        tick()
        assert.are.equal("timeout", err)
        assert.are.equal(0, blocking)
        assert.is_false((util.runInSubProcess(function() end)))
    end)

    it("should survive a child that fails", function()
        install()
        local exit = os.exit
        local pid = util.runInSubProcess(function() os.exit(1) error("no") end)
        assert.is_true(util.isSubProcessDone(pid))
        assert.are.equal(exit, os.exit)
        assert.is_nil(Subprocess.current)
    end)
end)
