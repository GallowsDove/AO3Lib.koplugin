local T = require("ffi/util").template
local Updates = require("ao3lib.updates.checks")
local Limit = require("ao3lib.ao3.rate_limit")
local Store = require("ao3lib.updates.store")
local M = {}
local UI = require("ui/uimanager")
local session, queue = {}, {}
local batch = {}
local subscribers = {}
local running, suspended, explicit_stop = false, false, false
local active_entry
local parked
local generation = 0
local notification_sent = true
local function notify(event, entry, previous_status)
    for callback in pairs(subscribers) do
        pcall(callback, session, event, entry, previous_status)
    end
end
local function id(entry)
    return tostring(entry.work.id) .. "\n" .. tostring(entry.work.path)
end
local function pendingIds()
    local out = {}
    if active_entry then out[#out + 1] = id(active_entry) end
    for _, entry in ipairs(queue) do
        out[#out + 1] = id(entry)
    end
    return out
end
local function requeueActive()
    if active_entry then
        table.insert(queue, 1, active_entry)
        active_entry = nil
    end
    session.active_entry = nil
end
local function keys(set)
    local out = {}
    for key in pairs(set) do
        out[#out + 1] = key
    end
    return out
end
local function parkedState()
    if not parked then return end
    local pending = {}
    for _, entry in ipairs(parked.queue) do
        pending[#pending + 1] = id(entry)
    end
    return {
        pending = pending,
        batch = keys(parked.batch),
        done = parked.done,
        total = parked.total,
        pause_reason = parked.pause_reason,
        retry_at = parked.retry_at,
        notification_sent = parked.notification_sent,
    }
end
local CHECKPOINT_WORKS, CHECKPOINT_SECONDS = 10, 30
local unsaved, last_save = 0, os.time()
local writing, queued
local function snapshot()
    return {
        version = 1,
        entries = session.entries,
        pending = pendingIds(),
        busy = running,
        operation = "check",
        pause_reason = session.pause_reason,
        retry_at = session.retry_at,
        auto_resume = session.operation == "check" and session.auto_resume,
        explicit_stop = explicit_stop,
        done = session.done or 0,
        total = session.total or 0,
        batch = keys(batch),
        parked = parkedState(),
    }
end
local function checkpoint()
    if not session.entries or #session.entries == 0 then return end
    -- Build the next snapshot only when the previous worker finishes. The
    -- queue and its mutable entries must describe the same point in time.
    if writing then
        queued = true
        return
    end
    unsaved, last_save = 0, os.time()
    local token = {}
    writing = token
    local ok = Store.save(snapshot(), function()
        if writing ~= token then return end
        writing = nil
        if queued then
            queued = nil
            checkpoint()
        end
    end)
    if not ok then writing = nil end
end
-- The review screen also changes results directly (apply, clear, retry save).
M.checkpoint = checkpoint
local function compact(entry)
    -- Only changed works need both metadata copies to apply an update.
    if entry.status == "current" then
        entry.remote = nil
        entry.local_work = nil
    end
end
local function showComplete()
    if notification_sent then return end
    notification_sent = true
    local changed, failed = 0, 0
    for _, entry in ipairs(session.entries) do
        if batch[id(entry)] then
            if entry.status == "update" or entry.status == "updated" or entry.status == "review" then
                changed = changed + 1
            end
            if entry.status == "error" or entry.status == "unavailable" then failed = failed + 1 end
        end
    end
    local _ = require("gettext")
    local text = T(_("%1 changed works; %2 checks failed"), changed, failed)
    local Notice = require("ui/widget/notification")
    UI:show(Notice:new({ text = text, timeout = 3 }))
end
local function connected()
    local ok, Network = pcall(require, "ui/network/manager")
    return not ok or not Network.isConnected or Network:isConnected()
end
local schedule = function(delay, fn)
    UI:scheduleIn(delay, fn)
end
local function restoreParked()
    if not parked then return end
    local retry_at = session.retry_at
    queue, batch = parked.queue, parked.batch
    session.done, session.total = parked.done, parked.total
    session.pause_reason = parked.pause_reason or "Stopped by user."
    session.retry_at = math.max(retry_at or 0, parked.retry_at or 0)
    if session.retry_at == 0 then session.retry_at = nil end
    notification_sent = parked.notification_sent
    explicit_stop = true
    parked = nil
end
local function persistResumeState()
    local state = Store.load()
    if type(state) ~= "table" then return end
    local works = {}
    for _, entry in ipairs(state.entries or {}) do
        compact(entry)
        entry.selected = false
        if entry.work then works[#works + 1] = entry.work end
    end
    session = Updates.new(works, { entries = state.entries })
    local byid = {}
    for _, entry in ipairs(session.entries) do
        byid[id(entry)] = entry
    end
    local function restoreQueue(pending)
        local restored = {}
        for _, key in ipairs(pending or {}) do
            local entry = byid[key]
            -- Rechecking would discard the reading state waiting to be saved.
            if entry and entry.status ~= "state_error" then restored[#restored + 1] = entry end
        end
        return restored
    end
    queue = restoreQueue(state.pending)
    for _, key in ipairs(state.batch or state.pending or {}) do
        batch[key] = true
    end
    if type(state.parked) == "table" then
        local saved = state.parked
        parked = {
            queue = restoreQueue(saved.pending),
            batch = {},
            done = saved.done,
            total = saved.total,
            pause_reason = saved.pause_reason,
            retry_at = saved.retry_at,
            notification_sent = saved.notification_sent,
        }
        for _, key in ipairs(saved.batch or {}) do
            parked.batch[key] = true
        end
    end
    if #queue > 0 then session.pause_reason = "Update checks were interrupted and are ready to resume." end
    session.retry_at = state.retry_at
    -- Older snapshots copied the shared review session's operation. A paused
    -- check queue could therefore be marked as a download. Require Continue
    -- for ambiguous queues and only ever resume them as metadata checks.
    session.operation = "check"
    explicit_stop = state.explicit_stop or state.operation == "update"
    if not explicit_stop and state.auto_resume and session.retry_at and #queue > 0 then
        session.auto_resume = true
        session.pause_reason = state.pause_reason
    end
    session.done = state.done or 0
    session.total = state.total or 0
    notification_sent = #queue == 0
    if #queue == 0 then restoreParked() end
end
persistResumeState()
local retry_timer
local function cancelTimer()
    if retry_timer and UI.unschedule then UI:unschedule(retry_timer) end
    retry_timer = nil
end
local function startNext()
    if running or session.busy or suspended or explicit_stop or session.closed then return end
    -- Review may have replaced a queued work while checks were paused.
    while queue[1] and queue[1].status == "state_error" do
        table.remove(queue, 1)
        session.total = session.total - 1
    end
    if #queue == 0 then
        showComplete()
        restoreParked()
        checkpoint()
        notify()
        return
    end
    -- Another worker may have received a 429 while this queue was between
    -- checks. Re-read the shared deadline on wake, before requesting Wi-Fi.
    local limit = Limit.active()
    if limit and (not session.auto_resume or limit.retry_at > session.retry_at) then
        cancelTimer()
        session.retry_at = math.max(session.retry_at or 0, limit.retry_at)
        session.auto_resume = true
        session.pause_reason = Limit.message(limit)
        checkpoint()
        notify()
    end
    if session.auto_resume then
        local remaining = session.retry_at - os.time()
        if remaining > 0 then
            if not retry_timer then
                local function wake()
                    if retry_timer ~= wake then return end
                    retry_timer = nil
                    startNext()
                end
                retry_timer = wake
                schedule(remaining, wake)
            end
            return
        end
        cancelTimer()
        session.auto_resume = nil
        session.retry_at = nil
        -- A background retry must never open the Wi-Fi prompt.
        if not connected() then
            session.pause_reason = "AO3 update checks paused because Wi-Fi is disconnected."
            checkpoint()
            notify()
            return
        end
    end
    if session.retry_at and os.time() < session.retry_at then return end
    if not connected() then
        session.pause_reason = "AO3 update checks paused because Wi-Fi is disconnected."
        if session.done == 0 then
            running = true
            session.busy = true
            local token = generation
            local manager = require("ui/network/manager")
            if manager.runWhenConnected then
                manager:runWhenConnected(function()
                    if token ~= generation or suspended or explicit_stop then return end
                    running = false
                    session.busy = false
                    session.pause_reason = nil
                    startNext()
                end)
            else
                running = false
                session.busy = false
            end
        else
            running = false
            session.busy = false
        end
        checkpoint()
        notify()
        return
    end
    local Network = require("ui/network/manager")
    if Network.runWhenConnected and not connected() then return end
    -- A restored or reconnected queue can still carry its previous pause
    -- message. Once a request starts it is no longer paused.
    session.pause_reason = nil
    session.retry_at = nil
    running = true
    session.busy = true
    local token = generation
    local entry = table.remove(queue, 1)
    active_entry = entry
    session.active_entry = entry
    session.operation = "check"
    notify("start", entry)
    schedule(0, function()
        if token ~= generation or suspended or session.closed then return end
        require("ao3lib.ao3.background").wrap(function()
            local ok, result = pcall(Updates.check, entry.work)
            if token ~= generation or suspended or session.closed then return end
            if not ok and require("ao3lib.ao3.background").isCancelled(result) then
                requeueActive()
                running = false
                session.busy = false
                checkpoint()
                notify()
                return
            end
            local failure = ok and result and result.failure
            if
                (not ok or not result or result.status == "error")
                and not (failure and failure.status == 429)
                and not connected()
            then
                requeueActive()
                running = false
                session.busy = false
                session.pause_reason = "AO3 update checks paused because Wi-Fi is disconnected."
                checkpoint()
                notify()
                return
            end
            -- A throttled check has no result yet, even on the last work.
            if failure and failure.status == 429 then
                local now = os.time()
                local deadline = failure.retry_at or now + (Limit.delay(failure.response_headers, now) or 60)
                requeueActive()
                running = false
                session.busy = false
                session.pause_reason = result.error or "AO3 rate limit reached."
                session.retry_at = math.max(deadline, now + require("ao3lib.updates.pacing").delay("check"))
                session.auto_resume = true
                checkpoint()
                startNext()
                notify()
                return
            end
            active_entry = nil
            session.active_entry = nil
            local previous_status = entry.status
            session.done = (session.done or 0) + 1
            if ok then
                for k in pairs(entry) do
                    entry[k] = nil
                end
                for k, v in pairs(result) do
                    entry[k] = v
                end
                compact(entry)
            else
                entry.status = "error"
                entry.error = tostring(result)
                entry.failure = { error = entry.error }
            end
            if entry.failure and entry.failure.status == 404 then entry.status = "unavailable" end
            if entry.failure and entry.failure.retry_later then
                session.pause_reason = entry.error or "AO3 asked us to retry later."
                local headers = entry.failure.response_headers or {}
                session.retry_at = os.time() + (tonumber(headers["retry-after"] or headers["Retry-After"]) or 60)
            end
            if #queue == 0 then
                running = false
                session.busy = false
                startNext()
            elseif session.pause_reason then
                running = false
                session.busy = false
                checkpoint()
                notify()
            else
                unsaved = unsaved + 1
                if unsaved >= CHECKPOINT_WORKS or os.time() - last_save >= CHECKPOINT_SECONDS then checkpoint() end
                notify("result", entry, previous_status)
                schedule(require("ao3lib.updates.pacing").delay("check"), function()
                    if token ~= generation then return end
                    running = false
                    session.busy = false
                    startNext()
                end)
            end
        end, {
            silent = true,
            detached = true,
            valid = function()
                return token == generation and not suspended and not session.closed
            end,
        })
    end)
end
function M.add(works)
    if not session or not session.entries then session = Updates.new({}) end
    local index = {}
    for _, entry in ipairs(session.entries) do
        index[id(entry)] = entry
    end
    for _, work in pairs(works or {}) do
        local key = tostring(work.id) .. "\n" .. tostring(work.path)
        if not index[key] then
            local entry = { work = work, status = "unchecked", selected = false }
            session.entries[#session.entries + 1] = entry
            index[key] = entry
        elseif not running and index[key].status ~= "unchecked" then
            -- A comparison is only valid for the EPUB fingerprint it checked.
            -- Keep the entry identity so any paused queue still refers to it.
            local entry = index[key]
            local checked = Updates.new({ work }, { entries = { entry } }).entries[1]
            if checked ~= entry then
                for field in pairs(entry) do
                    entry[field] = nil
                end
                for field, value in pairs(checked) do
                    entry[field] = value
                end
            end
        end
    end
    notify()
    return session
end
function M.check(targets)
    if not session or not session.entries then M.add(targets or {}) end
    if session.retry_at and os.time() < session.retry_at then
        local _ = require("gettext")
        return nil, T(_("AO3 requested a pause. Try again in %1 seconds."), math.ceil(session.retry_at - os.time()))
    end
    cancelTimer()
    session.auto_resume = nil
    if not running and #queue == 0 and not active_entry then batch = {} end
    if not running then
        session.pause_reason = nil
        session.retry_at = nil
        session.operation = "check"
    end
    explicit_stop = false
    notification_sent = false
    local seen = {}
    if active_entry then seen[id(active_entry)] = true end
    for _, e in ipairs(queue) do
        seen[id(e)] = true
    end
    for _, entry in ipairs(targets or {}) do
        local matched
        for _, candidate in ipairs(session.entries) do
            if candidate == entry or id(candidate) == id(entry) then
                matched = candidate
                break
            end
        end
        matched = matched or entry
        batch[id(matched)] = true
        if not seen[id(matched)] then
            queue[#queue + 1] = matched
            seen[id(matched)] = true
        end
    end
    if not running then session.done = 0 end
    session.total = (session.done or 0) + #queue + (active_entry and 1 or 0)
    checkpoint()
    startNext()
    return true
end
-- Retry a subset without consuming the paused batch. Both queues are saved,
-- so suspend or exit during a retry cannot discard the original work list.
function M.retry(targets)
    if running or session.busy then return nil, "An update check is already running." end
    if session.retry_at and os.time() < session.retry_at then
        local _ = require("gettext")
        return nil, T(_("AO3 requested a pause. Try again in %1 seconds."), math.ceil(session.retry_at - os.time()))
    end
    if parked then return nil, "Continue the paused retry before starting another." end
    if #queue > 0 then
        parked = {
            queue = queue,
            batch = batch,
            done = session.done,
            total = session.total,
            pause_reason = session.pause_reason,
            retry_at = session.retry_at,
            notification_sent = notification_sent,
        }
        queue = {}
        batch = {}
    end
    return M.check(targets)
end
function M.pending()
    return queue
end
function M.get()
    return session
end
function M.busy()
    return running
end
function M.overlayState()
    if suspended or explicit_stop or session.operation ~= "check" then return end
    if running and active_entry then return session.done or 0, session.total or 0, false end
    if session.pause_reason and (#queue > 0 or session.retry_at) then
        return session.done or 0, session.total or 0, true
    end
    if session.busy then return session.done or 0, session.total or 0, false end
end
function M.subscribe(callback)
    subscribers[callback] = true
    return function()
        subscribers[callback] = nil
    end
end
function M.stop()
    cancelTimer()
    session.auto_resume = nil
    generation = generation + 1
    requeueActive()
    running = false
    session.busy = false
    explicit_stop = true
    session.pause_reason = "Stopped by user."
    checkpoint()
    notify()
end
function M.suspend()
    suspended = true
    if session.busy and session.operation == "update" then
        M.flush()
        return
    end
    cancelTimer()
    generation = generation + 1
    requeueActive()
    running = false
    session.busy = false
    M.flush()
    notify()
end
function M.resume()
    suspended = false
    if not explicit_stop and #queue > 0 then
        if session.pause_reason and session.pause_reason:find("disconnected", 1, true) then
            session.pause_reason = nil
        end
        startNext()
    end
end
function M.flush()
    if not session.entries or #session.entries == 0 then return true end
    if unsaved == 0 and not writing and not Store.error then return true end
    writing, queued = nil, nil
    local ok, err = Store.flush(snapshot())
    if ok then
        unsaved, last_save = 0, os.time()
    end
    return ok, err
end
if session.auto_resume then startNext() end
local overlay_ok, overlay_err = pcall(function()
    require("ao3lib.ui.update_overlay").attach(M)
end)
if not overlay_ok then
    pcall(function()
        require("ao3lib.core.logger").warn("AO3 update overlay unavailable:", overlay_err)
    end)
end
return M
