--[[--
Subprocesses on iOS, which has no fork(): the child runs inside the app.

Most children wait for a server, which used to freeze the app until it answered.
So a child runs as a coroutine, and when it makes an HTTP request, iOS does that
in the background (platform/ios/BackgroundHTTP.swift) while the app goes on. The
child continues once there's an answer.

Callers see what they would of a real one: `isSubProcessDone` is false until the
child has ended, and what it writes to its pipe can be read after that. Anything
else a child does, such as reading a book's cover, still runs in one go, and so
do the requests iOS can't take over (see @{describe}).

A forked child has its own copy of all variables. Here only the network timeouts
and `socket.tcp`, which children are known to change, are kept apart.

Requests made without a subprocess go through iOS too. Lua has to wait for those,
but native screens go on meanwhile (see `ko_ios_run_loop`).
--]]

local ffi = require("ffi")
local json = require("json")
local ltn12 = require("ltn12")
local socket_url = require("socket.url")

-- How often to see whether a request is done.
local POLL_S = 0.1
local CHUNK = 64 * 1024

local WAIT = {} -- what a child yields while its request runs

-- LuaSocket sets these itself, and iOS wants to as well.
local OWN_HEADERS = {
    ["connection"] = true, ["content-length"] = true, ["host"] = true, ["te"] = true, ["transfer-encoding"] = true,
}

local Subprocess = {
    jobs = {}, -- pid -> job, for children waiting for an answer
    fds = {}, -- what the parent reads from -> job
    current = nil, -- the job whose child is running right now
    -- Above any real process id, so that asking the system about one that has
    -- ended says there's no such process.
    last_pid = 0x40000000,
}

-- What a child may change without the app noticing, by module.
local PRIVATE = {
    { "socket.http", "TIMEOUT" },
    { "ssl.https", "TIMEOUT" },
    { "socketutil", "block_timeout" },
    { "socketutil", "total_timeout" },
    { "socket", "tcp" },
}

local function getPrivate()
    local values = {}
    for i, place in ipairs(PRIVATE) do
        local module = package.loaded[place[1]]
        values[i] = type(module) == "table" and module[place[2]] or nil
    end
    return values
end

local function setPrivate(values)
    for i, place in ipairs(PRIVATE) do
        local module = package.loaded[place[1]]
        if type(module) == "table" and values[i] ~= nil then module[place[2]] = values[i] end
    end
end

-- Requests

local function lowerHeaders(headers)
    local out = {}
    for name, value in pairs(headers or {}) do
        name = tostring(name):lower()
        if not OWN_HEADERS[name] then out[name] = tostring(value) end
    end
    return out
end

local function basicAuth(user, password)
    return "Basic " .. (require("mime").b64(user .. ":" .. password))
end

--- What iOS needs to know to make a LuaSocket request, or nil to leave it to
-- LuaSocket, for what has no counterpart there.
local function describe(module, reqt)
    if type(reqt.url) ~= "string" or reqt.create or reqt.proxy or package.loaded["socket.http"].PROXY
            or reqt.verify == "none" or reqt.cafile or reqt.capath
            or reqt.key or reqt.certificate then
        return
    end
    local parsed = socket_url.parse(reqt.url)
    if not parsed or (parsed.scheme ~= "https" and parsed.scheme ~= "http") or not parsed.host then return end
    local method = reqt.method or "GET"
    local headers = lowerHeaders(reqt.headers)
    local user, password = reqt.user or parsed.user, reqt.password or parsed.password
    if user and password and not headers["authorization"] then
        headers["authorization"] = basicAuth(user, socket_url.unescape(password))
    end
    parsed.user, parsed.password, parsed.userinfo, parsed.authority = nil, nil, nil, nil
    headers["user-agent"] = headers["user-agent"] or package.loaded["socket.http"].USERAGENT
    headers["accept-encoding"] = headers["accept-encoding"] or "identity"
    local redirects = 0
    if reqt.redirect ~= false and not reqt.source and (method == "GET" or method == "HEAD") then
        redirects = reqt.maxredirects or (reqt.maxredirects == false and 20 or 5)
    end
    parsed.fragment = nil
    local timeout = module.TIMEOUT
    return {
        url = socket_url.build(parsed),
        method = method,
        headers = headers,
        timeout = timeout and timeout > 0 and timeout or 60,
        redirects = redirects,
    }
end

local function readAll(source)
    local chunks = {}
    while true do
        local chunk, err = source()
        if not chunk then
            if err then return nil, err end
            return table.concat(chunks)
        end
        table.insert(chunks, chunk)
    end
end

local function deliver(path, sink)
    local file = path and io.open(path, "rb")
    local ok, err = true, nil
    while ok do
        local chunk = file and file:read(CHUNK)
        if not chunk then break end
        ok, err = sink(chunk)
    end
    if file then file:close() end
    if ok then ok, err = sink(nil) end
    return ok, err
end

--- Makes the request for the child of `job`, or for the app when that's just a
-- table. The first result is false when LuaSocket has to.
function Subprocess:request(job, module, reqt)
    local order = describe(module, reqt)
    if not order then return false end
    local body
    if reqt.source then
        local err
        body, err = readAll(reqt.source)
        if not body then return true, nil, err end
    end
    local id = self.http.start(json.encode(order), body)
    if id == 0 then
        if body then reqt.source = ltn12.source.string(body) end
        return false
    end
    job.request = id
    -- LuaSocket's "block" timeout is order.timeout. This is the end of all patience.
    local total = package.loaded["socketutil"] and package.loaded["socketutil"].total_timeout or -1
    job.deadline = total > 0 and self.now() + order.timeout + total or nil
    if job.co then
        coroutine.yield(WAIT)
    else
        while not self:takeAnswer(job) do self.sleep(0.01) end
    end
    local answer = job.answer
    job.answer = nil
    if answer.error == "insecure" then
        -- Refused before anything was sent. LuaSocket isn't as strict.
        if body then reqt.source = ltn12.source.string(body) end
        return false
    end
    if answer.error then
        if answer.file then os.remove(answer.file) end
        return true, nil, answer.error
    end
    local ok, err = true, nil
    if reqt.response_headers then -- KOReader's addition to LuaSocket
        local skip, sink = reqt.response_headers(answer.status, answer.headers or {}, "HTTP/1.1 " .. answer.status)
        if skip then
            if answer.file then os.remove(answer.file) end
            return true, 1, answer.status, answer.headers or {}, "HTTP/1.1 " .. answer.status
        end
        reqt.sink = sink or reqt.sink
    end
    if order.method ~= "HEAD" and answer.status ~= 204 and answer.status ~= 304 then
        ok, err = deliver(answer.file, reqt.sink or ltn12.sink.null())
    end
    if answer.file then os.remove(answer.file) end
    if not ok then return true, nil, err end
    return true, 1, answer.status, answer.headers or {}, "HTTP/1.1 " .. answer.status
end

--- Replaces `request` of a LuaSocket or LuaSec module, for children only.
function Subprocess:wrapRequest(name)
    local module = package.loaded[name]
    if type(module) ~= "table" or module.request == self.wrapped[name] then return end
    local original = module.request
    module.request = function(reqt, body)
        local job = self.current
        if not job then
            -- What shows its progress has to see the data as it comes.
            local socketutil = package.loaded["socketutil"]
            if self.isInBackground() or type(reqt) == "table" and reqt.sink and type(socketutil) == "table"
                    and socketutil.progress_sinks and socketutil.progress_sinks[reqt.sink] then
                return original(reqt, body)
            end
            job = {}
        -- A coroutine of the child's own can't be paused from here.
        elseif coroutine.running() ~= job.co then
            return original(reqt, body)
        end
        local is_simple, chunks, full = type(reqt) == "string", {}, reqt
        if is_simple then
            full = { url = reqt, sink = ltn12.sink.table(chunks) }
            if body then
                full.method = "POST"
                full.source = ltn12.source.string(body)
                full.headers = { ["content-type"] = "application/x-www-form-urlencoded" }
            end
        end
        local is_done, ok, code, headers, status = self:request(job, module, full)
        if not is_done then
            -- iOS ends an app whose main thread is stuck in the background.
            if job.co and self.isInBackground() then return nil, "timeout" end
            return original(reqt, body)
        end
        if ok and is_simple then ok = table.concat(chunks) end
        return ok, code, headers, status
    end
    self.wrapped[name] = module.request
end

--- Has all requests go through iOS from now on. Called once LuaSocket is loaded.
function Subprocess:wrapRequests()
    if not self.wrapped then return end
    self:wrapRequest("socket.http")
    self:wrapRequest("ssl.https")
end

--- Whether the request of `job` is over; `job.answer` then says how it went.
function Subprocess:takeAnswer(job)
    local answer = self.http.take(job.request)
    if answer then
        local ok, values = pcall(json.decode, answer)
        job.answer = ok and values or { error = "closed" }
    elseif job.deadline and self.now() > job.deadline then
        self.http.cancel(job.request)
        job.answer = { error = "timeout" }
    else
        return false
    end
    job.request = nil
    return true
end

-- Children

function Subprocess:finish(job, err)
    self.jobs[job.pid] = nil
    if job.read_fd then self.fds[job.read_fd] = nil end
    if job.write_fd then
        self.pipe.close(job.write_fd)
        job.write_fd = nil
    end
    job.done = true
    self.log("subprocess done %s", err and tostring(err) or "")
end

--- Runs a child until it ends or waits for an answer.
function Subprocess:step(job, ...)
    self:wrapRequests()
    local outer, outer_values, os_exit = self.current, getPrivate(), os.exit
    if job.values then setPrivate(job.values) end
    self.current = job
    -- Children that end with os.exit() or ffi.C._exit() mean themselves, not
    -- the app. See platform/ios/ios_exit.c for _exit.
    os.exit = function() end -- luacheck: ignore 122
    self.setInlineChild(true)
    local ok, result = coroutine.resume(job.co, ...)
    self.setInlineChild(outer ~= nil)
    os.exit = os_exit -- luacheck: ignore 122
    self.current = outer
    job.values = getPrivate()
    setPrivate(outer_values)
    if not ok then
        print("error in inline 'subprocess' (iOS):", debug.traceback(job.co, tostring(result)))
        self:finish(job, result)
    elseif coroutine.status(job.co) == "dead" then
        self:finish(job)
    elseif result ~= WAIT then
        self:finish(job, "yielded")
    end
end

--- Lets a child continue if its answer has come.
function Subprocess:poll(job)
    if job.done or self.current then return end
    if self:takeAnswer(job) then self:step(job) end
end

function Subprocess:tick()
    self.is_ticking = false
    local jobs = {} -- a child that ends leaves the list
    for _, job in pairs(self.jobs) do table.insert(jobs, job) end
    for _, job in ipairs(jobs) do self:poll(job) end
    self:tickSoon()
end

function Subprocess:tickSoon()
    if self.is_ticking or not next(self.jobs) then return end
    self.is_ticking = true
    self.schedule(POLL_S, function() self:tick() end)
end

function Subprocess:run(func, with_pipe)
    -- iOS ends an app in the background that's busy for long, which a child may
    -- be. Fail like a fork would; callers try again later.
    if self.isInBackground() then
        self.log("subprocess refused in the background %s", self.describe(func))
        return false, "no subprocess in the iOS background"
    end
    local job = {}
    if with_pipe then
        job.read_fd, job.write_fd = self.pipe.open()
        if not job.read_fd then return false, job.write_fd end
    end
    self.log("subprocess %s", self.describe(func))
    self.last_pid = self.last_pid + 1
    job.pid = self.last_pid
    job.co = coroutine.create(func)
    self.jobs[job.pid] = job
    if job.read_fd then self.fds[job.read_fd] = job end
    self:step(job, job.pid, job.write_fd)
    self:tickSoon()
    return job.pid, job.read_fd
end

--- Runs a child to its end, with the app waiting for it.
function Subprocess:waitFor(job)
    while not job.done and not self.current do
        self:poll(job)
        if not job.done then self.sleep(0.01) end
    end
end

function Subprocess:terminate(job)
    if job.request then self.http.cancel(job.request) end
    self:finish(job, "terminated")
end

--- Takes over the subprocess functions of ffi/util.
function Subprocess:install(util, system)
    self.wrapped = {}
    for name, value in pairs(system) do self[name] = value end

    util.runInSubProcess = function(func, with_pipe) return self:run(func, with_pipe) end

    local isSubProcessDone = util.isSubProcessDone
    util.isSubProcessDone = function(pid, wait)
        local job = self.jobs[pid]
        if not job then return isSubProcessDone(pid, wait) end
        if wait then self:waitFor(job) else self:poll(job) end
        return job.done or false
    end

    local terminateSubProcess = util.terminateSubProcess
    util.terminateSubProcess = function(pid)
        local job = self.jobs[pid]
        if job then return self:terminate(job) end
        return terminateSubProcess(pid)
    end

    -- The pipe is a file, which has an end before the child has written it all.
    local getNonBlockingReadSize = util.getNonBlockingReadSize
    util.getNonBlockingReadSize = function(fd)
        local job = self.fds[fd]
        if job then self:poll(job) end
        if job and not job.done then return 0 end
        return getNonBlockingReadSize(fd)
    end
    local readAllFromFD = util.readAllFromFD
    util.readAllFromFD = function(fd)
        local job = self.fds[fd]
        if job then self:waitFor(job) end
        return readAllFromFD(fd)
    end
end

--- The parts that need iOS.
function Subprocess.getSystem(isInBackground)
    local C = ffi.C
    require("ffi/posix_h")
    ffi.cdef[[
    int ko_ios_http_start(const char *json, const char *body, size_t size);
    const char *ko_ios_http_take(int id);
    void ko_ios_http_cancel(int id);
    void ko_ios_run_loop(double seconds);
    void ko_ios_set_inline_child(int on);
    int mkstemp(char *);
    int unlink(const char *);
    ]]
    local util = require("ffi/util")
    local logger = require("logger")
    return {
        http = {
            start = function(order, body) return C.ko_ios_http_start(order, body, body and #body or 0) end,
            take = function(id)
                local answer = C.ko_ios_http_take(id)
                return answer ~= nil and ffi.string(answer) or nil
            end,
            cancel = function(id) C.ko_ios_http_cancel(id) end,
        },
        -- A file rather than a real pipe, which would block the app once full.
        pipe = {
            open = function()
                local name = ((os.getenv("TMPDIR") or "/tmp") .. "/koreader-pipeXXXXXX"):gsub("//+", "/")
                local path = ffi.new("char[?]", #name + 1, name)
                local write_fd = C.mkstemp(path)
                if write_fd < 0 then return nil, "mkstemp failed: " .. ffi.string(C.strerror(ffi.errno())) end
                local read_fd = C.open(path, 0) -- O_RDONLY
                C.unlink(path) -- it lives on until both are closed
                if read_fd < 0 then
                    C.close(write_fd)
                    return nil, "can't open the pipe's file"
                end
                return read_fd, write_fd
            end,
            close = function(fd) C.close(fd) end,
        },
        setInlineChild = function(on) C.ko_ios_set_inline_child(on and 1 or 0) end,
        isInBackground = isInBackground,
        schedule = function(seconds, fn) require("ui/uimanager"):scheduleIn(seconds, fn) end,
        sleep = function(seconds) C.ko_ios_run_loop(seconds) end,
        now = os.time,
        log = function(fmt, ...) logger.dbg(string.format(fmt, ...)) end,
        describe = function(func)
            local info = debug.getinfo(func, "S")
            return string.format("%s:%d", info.short_src, info.linedefined)
        end,
    }
end

return Subprocess
