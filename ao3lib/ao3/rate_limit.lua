-- HTTP workers are separate processes. Read the shared deadline before each
-- request, and serialize only the infrequent state changes across workers.
local M = {}
local filename, memory
local function path()
    if filename == nil then
        local ok, value = pcall(function()
            return require("ao3lib.core.persistent").path("rate_limit.bin")
        end)
        filename = ok and value or false
    end
    return filename
end

local function load()
    local file = path() and io.open(filename, "rb")
    if file then
        local bytes = file:read(4096)
        file:close()
        local ok, state = pcall(require("string.buffer").decode, bytes)
        if
            ok
            and type(state) == "table"
            and type(state.retry_at) == "number"
            and type(state.streak) == "number"
            and type(state.responses) == "number"
            and type(state.blocked) == "number"
        then
            if memory and memory.retry_at > state.retry_at and memory.retry_at > os.time() then return memory end
            return state
        end
    end
    return memory or { retry_at = 0, streak = 0, responses = 0, blocked = 0 }
end

local function lock(file)
    local ffi = require("ffi")
    ffi.cdef([[
        int ao3_fileno(void *) __asm__("fileno");
        int ao3_flock(int, int) __asm__("flock");
    ]])
    return ffi.C.ao3_flock(ffi.C.ao3_fileno(file), 2) == 0 -- LOCK_EX, released on close
end

local function change(update)
    local guard = path() and io.open(filename .. ".lock", "a")
    if guard then
        local ok, locked = pcall(lock, guard)
        if not ok or not locked then require("ao3lib.core.logger").warn("AO3 rate limit: shared lock unavailable") end
    end
    local state = load()
    update(state)
    memory = state
    if filename then
        local tmp = filename .. ".tmp"
        local file = io.open(tmp, "wb")
        local wrote = file and file:write(require("string.buffer").encode(state))
        local closed = file and file:close()
        if not (wrote and closed and os.rename(tmp, filename)) then
            os.remove(tmp)
            require("ao3lib.core.logger").warn("AO3 rate limit: could not save shared state")
        end
    end
    if guard then guard:close() end
    return state
end

local months =
    { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }
local function daysBefore(year)
    local y = year - 1
    return 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400)
end

-- HTTP dates are UTC, regardless of the reader's time zone or DST.
local function httpDate(value)
    local d, month, y, h, m, s = value:match("^%a%a%a, (%d%d) (%a%a%a) (%d%d%d%d) (%d%d):(%d%d):(%d%d) GMT$")
    local mo = months[month]
    if not mo then return end
    d, y, h, m, s = tonumber(d), tonumber(y), tonumber(h), tonumber(m), tonumber(s)
    local lengths = { 31, daysBefore(y + 1) - daysBefore(y) - 337, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
    if d < 1 or d > lengths[mo] or h > 23 or m > 59 or s > 59 then return end
    local days = daysBefore(y) - daysBefore(1970) + d - 1
    for i = 1, mo - 1 do
        days = days + lengths[i]
    end
    return ((days * 24 + h) * 60 + m) * 60 + s
end

function M.delay(headers, now)
    for k, v in pairs(headers or {}) do
        if type(k) == "string" and k:lower() == "retry-after" then
            local value = tostring(v):match("^%s*(.-)%s*$")
            local seconds = value:match("^%d+$") and tonumber(value)
            if seconds and seconds > 0 and seconds <= 2147483647 then return seconds end
            local stamp = httpDate(value)
            if stamp and stamp > now then return stamp - now end
        end
    end
end

function M.metrics()
    return load()
end

function M.active()
    local state = load()
    if state.retry_at > os.time() then return state end
end

function M.remaining(state)
    local T = require("ffi/util").template
    local _ = require("gettext")
    local seconds = math.max(0, state.retry_at - os.time())
    local duration = T(_("%1 min %2 sec"), math.floor(seconds / 60), seconds % 60)
    if state.estimated then return T(_("about %1"), duration) end
    return duration
end

function M.message(state)
    local T = require("ffi/util").template
    local _ = require("gettext")
    local when = os.date("%X", state.retry_at)
    if os.date("%x") ~= os.date("%x", state.retry_at) then when = os.date("%x %X", state.retry_at) end
    local text = T(
        _("AO3 rate limit (HTTP 429). Online requests are paused.\n\nTry again in %1 at %2."),
        M.remaining(state),
        when
    )
    if state.estimated then text = text .. "\n" .. _("AO3 supplied no usable retry time. This is an estimate.") end
    return text .. "\n\n" .. _("Your local library is still available.")
end

local function failure(state, headers)
    return {
        success = false,
        status = 429,
        retry_later = true,
        retry_at = state.retry_at,
        estimated = state.estimated,
        response_headers = headers or {},
        error = M.message(state),
    }
end

function M.received(headers)
    local now = os.time()
    local delay = M.delay(headers, now)
    local state = change(function(s)
        s.responses, s.last = s.responses + 1, now
        s.streak = s.streak + 1
        local seconds = delay or math.min(900, 60 * 2 ^ math.min(4, s.streak - 1))
        if now + seconds >= s.retry_at then
            s.retry_at, s.estimated = now + seconds, not delay
        end
    end)
    require("ao3lib.core.logger").info(
        "AO3 rate limit: HTTP 429",
        "seconds",
        state.retry_at - now,
        "estimated",
        tostring(state.estimated)
    )
    return failure(state, headers)
end

function M.blocked()
    if not M.active() then return end
    local state = change(function(s)
        s.blocked = s.blocked + 1
    end)
    require("ao3lib.core.logger").dbg("AO3 rate limit: request blocked, seconds remaining", state.retry_at - os.time())
    return failure(state, { ["retry-after"] = tostring(math.max(0, state.retry_at - os.time())) })
end

function M.success()
    local state = load()
    if state.streak > 0 and state.retry_at <= os.time() then
        change(function(s)
            if s.retry_at <= os.time() then
                s.streak, s.retry_at, s.estimated = 0, 0, nil
            end
        end)
        require("ao3lib.core.logger").dbg("AO3 rate limit: cooldown ended")
    end
end

return M
