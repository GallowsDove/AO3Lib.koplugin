local T = require("ffi/util").template
local UI = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local InfoMessage = require("ui/widget/infomessage")
local TextViewer = require("ui/widget/textviewer")
local Limit = require("ao3lib.ao3.rate_limit")
local Network = require("ao3lib.ao3.network")
local Updates = require("ao3lib.updates.checks")
local Scope = require("ao3lib.ui.update_scope")
local Filters = require("ao3lib.ui.library_filters")
local Format = require("ao3lib.core.format")
local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local M = {}
local previous
local previous_native
local function eligible(entry)
    return entry.remote and (entry.status == "update" or entry.status == "review")
end
local function statusLabel(entry, details)
    if entry.status == "updated" and entry.move_error then return _("Updated; move needs attention") end
    if entry.status == "updated" and (entry.missing_images or 0) > 0 then
        return T(_("Updated; %1 image(s) unavailable"), entry.missing_images)
    end
    local labels = {
        unchecked = _("Not checked"),
        update = _("Update available"),
        review = _("Review needed"),
        current = _("Up to date"),
        updated = _("Updated"),
        error = _("Failed"),
        unavailable = _("Unavailable or restricted"),
        state_error = _("EPUB updated; reading-state save failed"),
    }
    if entry.status == "update" and not details then
        if entry.native_only then return _("Native EPUB available") end
        local old, new, words = Updates.changeCounts(entry)
        local parts = {}
        if old and new and entry.local_work.chapters ~= entry.remote.chapters then
            local chapters = entry.remote.chapters
            local total = tonumber(chapters:match("/%s*(%d+)$"))
            if total == new then parts[#parts + 1] = _("Completed") .. " · " .. chapters end
            if new > old then
                parts[#parts + 1] = T(new - old == 1 and _("+%1 chapter") or _("+%1 chapters"), new - old)
            elseif total ~= new then
                parts[#parts + 1] = T(_("Chapters: %1 → %2"), entry.local_work.chapters, chapters)
            end
        end
        if words and words ~= 0 then
            if #parts == 0 then parts[1] = _("Text revised") end
            local delta = (words > 0 and "+" or "−") .. Format.integer(math.abs(words))
            parts[#parts + 1] = T(math.abs(words) == 1 and _("%1 word") or _("%1 words"), delta)
        end
        if #parts > 0 then return table.concat(parts, " · ") end
        for __, change in ipairs(entry.changes or {}) do
            if change:find(_("Words:"), 1, true) then return _("Text changed") end
            local date = change:match("→%s*(%d%d%d%d%-%d%d%-%d%d)$")
            if date then return T(_("Updated %1"), date) end
        end
        return _("Update available")
    end
    return labels[entry.status] or entry.status
end
local function describe(entry)
    local work = entry.work
    local changes = entry.changes or {}
    -- Cached checks may still contain the old count-only chapter line.
    if changes[1] and changes[1]:match(" · %d+ → %d+$") then
        local old, new = Updates.changeCounts(entry)
        if old and new and new > old then changes[1] = Updates.chapterGain(entry, new - old) end
    end
    return (work.title or tostring(work.id))
        .. "\n"
        .. (work.author or "")
        .. "\n\n"
        .. statusLabel(entry, true)
        .. "\n\n"
        .. table.concat(changes, "\n")
        .. (entry.error and ("\n\n" .. entry.error) or "")
        .. (entry.move_error and ("\n\n" .. T(_("Could not move updated work: %1"), entry.move_error)) or "")
        .. "\n\n"
        .. tostring(work.path)
end

local function openReview(fanfic, works, check_now, focused_work, on_close, native_only, requested_scope)
    local prior = previous
    if native_only then prior = previous_native end
    local service = not native_only and require("ao3lib.updates.service") or nil
    local session = service and service.add(works) or Updates.new(works, prior)
    session.native_only = native_only
    if native_only then
        previous_native = session
    else
        previous = session
    end
    local prior_entries = {}
    for __, entry in ipairs(prior and prior.entries or {}) do
        prior_entries[tostring(entry.work.id) .. "\n" .. tostring(entry.work.path)] = entry
    end
    local view = Filters.new({ scope = requested_scope })
    local review_title = native_only and _("Replace converted EPUBs") or _("Downloaded work updates")
    if view.scope.kind == "selection" then review_title = T(_("Updates: %1"), view.scope.label) end
    local scope_revision = 0
    local scope, known = {}, {}
    local supplied = {}
    for __, work in pairs(works or {}) do
        if work.id and work.path then supplied[tostring(work.id) .. "\n" .. work.path] = true end
    end
    for __, entry in ipairs(session.entries) do
        if supplied[tostring(entry.work.id) .. "\n" .. entry.work.path] then known[entry] = true end
    end
    local ordered
    local function libraryWork(work)
        if view.reading ~= "all" or view.sort == "recent" then return Filters.withProgress(work) end
        return work
    end
    local function rebuildScope()
        local started = logger.isPerformance() and logger.nowMs()
        local report = started and require("ao3lib.library.history").profileLookups()
        scope, ordered = {}, {}
        local records = {}
        for _, entry in ipairs(session.entries) do
            if known[entry] then
                local work = libraryWork(entry.work)
                if
                    (focused_work and tostring(work.id) == tostring(focused_work.id) and work.path == focused_work.path)
                    or (not focused_work and Scope.matches(work, view.scope) and Filters.matches(work, view))
                then
                    scope[entry] = true
                    ordered[#ordered + 1] = entry
                    records[entry] = work
                end
            end
        end
        local filtered = started and logger.nowMs()
        Filters.sort(ordered, view.sort, records)
        if started then
            logger.perf(
                "review scope: works=%d selected=%d filter_ms=%.2f sort_ms=%.2f",
                #session.entries,
                #ordered,
                filtered - started,
                logger.nowMs() - filtered
            )
            report("review")
        end
    end
    rebuildScope()
    local menu, refresh, release_awake, header, unsubscribe
    local filter = "updates"
    local screen_closed = false
    local loading = false
    local function run(operation, targets, retry)
        if #targets == 0 or screen_closed then return end
        local revision = scope_revision
        local function begin()
            if session.closed or session.busy or revision ~= scope_revision then return end
            local scoped = {}
            for __, entry in ipairs(targets) do
                if scope[entry] then scoped[#scoped + 1] = entry end
            end
            if #scoped == 0 then return end
            local started, err
            if service and operation == "check" then
                -- A normal continuation drains the entire paused queue. Park it
                -- when the current view excludes any of its pending works.
                for _, entry in ipairs(service.pending()) do
                    if not scope[entry] then
                        retry = true
                        break
                    end
                end
                if retry then
                    started, err = service.retry(scoped)
                else
                    started, err = service.check(scoped)
                end
            else
                local completed = 0
                started, err = session:run(operation, scoped, function(current)
                    if service and current.done > completed then
                        completed = current.done
                        service.checkpoint()
                    end
                    refresh()
                end)
            end
            if not started and err then UI:show(InfoMessage:new({ text = err })) end
        end
        -- The service can queue checks during a cooldown without asking for Wi-Fi.
        if service and operation == "check" and Limit.active() then return begin() end
        Network.run(begin)
    end
    local function toggle(entry)
        if not session.busy and eligible(entry) then
            entry.selected = not entry.selected
            refresh()
        end
    end
    local function retryable(entry)
        return entry.status == "error" or entry.status == "unavailable"
    end
    local function details(entry)
        local viewer
        local buttons = {}
        if eligible(entry) then
            buttons[#buttons + 1] = {
                text = entry.selected and _("Deselect work") or _("Select work"),
                enabled = not session.busy,
                callback = function()
                    UI:close(viewer)
                    toggle(entry)
                end,
            }
        end
        if retryable(entry) then
            buttons[#buttons + 1] = {
                text = _("Retry check"),
                enabled = not session.busy,
                callback = function()
                    UI:close(viewer)
                    run("check", { entry }, true)
                end,
            }
        end
        viewer = TextViewer:new({
            title = _("Work update details"),
            text = describe(entry),
            buttons_table = #buttons > 0 and { buttons } or nil,
        })
        UI:show(require("ao3lib.ui.navigation").bind(fanfic, viewer))
    end
    local function moreActions(model)
        local dialog
        local buttons = {}
        for __, action in ipairs(model.more) do
            local choice = action
            buttons[#buttons + 1] = {
                {
                    text = choice.text,
                    enabled = choice.enabled,
                    callback = function()
                        UI:close(dialog)
                        if not screen_closed then choice.callback() end
                    end,
                },
            }
        end
        dialog = require("ui/widget/buttondialog"):new({ title = _("Update actions"), buttons = buttons })
        UI:show(dialog)
    end
    local function chooseOptions()
        Filters.show(view, {
            title = review_title,
            plugin = fanfic,
            enabled = function()
                return not screen_closed and not session.busy
            end,
            works = function()
                local all = {}
                for _, entry in ipairs(session.entries) do
                    if known[entry] then all[#all + 1] = libraryWork(entry.work) end
                end
                return all
            end,
            apply = function(next_view, key)
                view = next_view
                if key ~= "sort" then
                    scope_revision = scope_revision + 1
                    for _, entry in ipairs(session.entries) do
                        entry.selected = false
                    end
                end
                rebuildScope()
                menu.page = 1
                refresh()
            end,
        })
    end
    local function summary(checked, total, available, failed)
        return T(_("%1 of %2 checked · %3 updates found · %4 failed"), checked, total, available, failed)
    end
    local function progressNotice()
        return T(
            _("%1 %2 of %3"),
            session.operation == "check" and _("Checking") or _("Downloading"),
            math.min((session.done or 0) + 1, session.total),
            session.total
        )
    end
    local function shown(entry)
        if filter == "all" then return true end
        if filter == "updates" then return entry.status == "update" end
        return entry.status == "review" or retryable(entry) or entry.status == "state_error" or entry.move_error
    end
    local function onCheck(_, event, entry, prior_status)
        if screen_closed then return end
        local model = menu.review_model
        -- A check outside the selected tab should not insert and remove a
        -- temporary row. Keep the controls and page intact between results.
        if
            entry
            and model
            and model.checking
            and session.busy
            and session.operation == "check"
            and filter ~= "all"
            and not shown(entry)
        then
            if event == "start" and model.notice == progressNotice() then return end
            if
                event == "result"
                and entry.status == "current"
                and header.updateProgress
                and (prior_status == "unchecked" or prior_status == "current")
            then
                if scope[entry] and prior_status == "unchecked" then model.checked = model.checked + 1 end
                model.summary = summary(model.checked, model.total, model.available, model.failed)
                model.notice = progressNotice()
                local updated, region = header:updateProgress(model)
                if updated then
                    UI:setDirty(menu, "ui", region)
                    return
                end
            end
        end
        refresh()
    end
    local cached_rows = {}
    refresh = function()
        if screen_closed then return end
        local checked, available, failed, selected, unsaved, review_count = 0, 0, 0, 0, 0, 0
        local pending, retries, selections, all_checks = {}, {}, {}, {}
        local total = 0
        local entries = ordered
        for __, entry in ipairs(entries) do
            total = total + 1
            if entry.status ~= "state_error" then all_checks[#all_checks + 1] = entry end
            if entry.status ~= "unchecked" then
                checked = checked + 1
            else
                pending[#pending + 1] = entry
            end
            if entry.status == "update" then available = available + 1 end
            if retryable(entry) then
                failed = failed + 1
                retries[#retries + 1] = entry
            end
            if entry.status == "state_error" then
                failed = failed + 1
                unsaved = unsaved + 1
            end
            if entry.status == "review" or retryable(entry) or entry.status == "state_error" or entry.move_error then
                review_count = review_count + 1
            end
            if entry.selected and eligible(entry) then
                selected = selected + 1
                selections[#selections + 1] = entry
            end
        end
        local model = {
            summary = summary(checked, total, available, failed),
            checking = session.busy and session.operation == "check",
            notice = "",
            buttons = {},
            filters = {},
            more = {},
            selected = selected,
            checked = checked,
            total = total,
            available = available,
            failed = failed,
            filter = filter,
        }
        model.scope_label = focused_work and (focused_work.title or _("This work")) or Filters.label(view)
        if not focused_work and view.scope.kind ~= "selection" then
            local label = _("View options…")
            if model.scope_label ~= _("Entire library") then label = label .. " · " .. model.scope_label end
            model.scope = { text = label, enabled = not session.busy, callback = chooseOptions }
        end
        local check_targets = #pending > 0 and pending or all_checks
        local continuing = false
        if service and not session.busy and #service.pending() > 0 then
            local queued = {}
            for _, entry in ipairs(service.pending()) do
                if scope[entry] then queued[#queued + 1] = entry end
            end
            if #queued > 0 then
                check_targets = queued
                continuing = true
            end
        end
        if session.busy then
            model.notice = progressNotice()
        elseif loading then
            model.notice = _("Loading downloaded works…")
        elseif session.auto_resume then
            local limit = Limit.active()
            model.notice = T(
                _("Paused: AO3 rate limit. Resuming automatically in %1 at %2."),
                Limit.remaining({ retry_at = session.retry_at, estimated = limit and limit.estimated }),
                os.date("%X", session.retry_at)
            )
        elseif session.pause_reason then
            model.notice = T(_("Paused: %1"), session.pause_reason)
        end
        local primary = {
            text = session.auto_resume and _("Cancel auto-resume")
                or session.busy and (session.operation == "check" and _("Stop checking") or _("Stop downloads"))
                or (
                    (continuing or #pending > 0 and checked > 0) and _("Continue checking")
                    or (native_only and _("Check native availability") or _("Check for updates"))
                ),
            enabled = session.auto_resume or session.busy or #check_targets > 0,
            callback = function()
                if session.busy or session.auto_resume then
                    if service and session.operation == "check" then
                        service.stop()
                    else
                        session:stop()
                        refresh()
                    end
                else
                    run("check", check_targets)
                end
            end,
        }
        local apply = {
            text = T(native_only and _("Replace selected (%1)") or _("Update selected (%1)"), selected),
            enabled = selected > 0 and not session.busy and not session.auto_resume,
            callback = function()
                run("update", selections)
            end,
        }
        model.buttons = {
            {
                primary,
                apply,
                {
                    text = _("More…"),
                    enabled = not session.busy and not session.auto_resume,
                    callback = function()
                        moreActions(model)
                    end,
                },
            },
        }
        local function addMore(text, enabled, callback)
            model.more[#model.more + 1] = { text = text, enabled = enabled, callback = callback }
        end
        if #all_checks > 0 then
            addMore(_("Recheck all"), true, function()
                run("check", all_checks)
            end)
        end
        if #retries > 0 then
            addMore(T(_("Retry failed checks (%1)"), #retries), true, function()
                run("check", retries, true)
            end)
        end
        if selected > 0 then
            addMore(_("Clear selection"), true, function()
                for __, entry in ipairs(ordered) do
                    entry.selected = false
                end
                refresh()
            end)
        end
        if unsaved > 0 then
            addMore(_("Retry saving reading state"), true, function()
                local saved, err = Updates.retrySave(session)
                if saved and service then service.checkpoint() end
                if not saved then UI:show(InfoMessage:new({ text = tostring(err) })) end
                refresh()
            end)
        end
        if checked > 0 then
            addMore(_("Clear results"), true, function()
                local prompt = _("Delete the update results for this view? Downloaded works will be kept.")
                require("ao3lib.ui.widgets").confirmDelete(prompt, function()
                    if screen_closed or session.busy then return end
                    for __, entry in ipairs(ordered) do
                        if entry.status ~= "state_error" then
                            local work = entry.work
                            for key in pairs(entry) do
                                entry[key] = nil
                            end
                            entry.work, entry.status, entry.selected = work, "unchecked", false
                        end
                    end
                    session.done, session.total = 0, 0
                    if service then service.checkpoint() end
                    refresh()
                end)
            end)
        end
        if #model.more == 0 then table.remove(model.buttons[1], 3) end
        for __, tab in ipairs({
            { "updates", _("Updates"), available },
            { "review", _("Needs review"), review_count },
            { "all", _("All"), total },
        }) do
            local key = tab[1]
            model.filters[#model.filters + 1] = {
                text = string.format("%s (%d)", tab[2], tab[3]),
                checked_func = function()
                    return filter == key
                end,
                callback = function()
                    filter = key
                    menu.page = 1
                    refresh()
                end,
            }
        end
        if available > 0 and filter ~= "review" then
            local all_selected = true
            for __, entry in ipairs(entries) do
                if entry.status == "update" and not entry.selected then all_selected = false end
            end
            model.select_all = {
                text = _("Select all updates"),
                checked_func = function()
                    return all_selected
                end,
                enabled = not session.busy,
                callback = function()
                    if session.busy then return end
                    for __, entry in ipairs(ordered) do
                        if entry.status == "update" then entry.selected = not all_selected end
                    end
                    refresh()
                end,
            }
        end
        local rows = {}
        for __, entry in ipairs(entries) do
            if shown(entry) or (session.operation ~= "check" and session.active_entry == entry) then
                local status = statusLabel(entry)
                if session.active_entry == entry then
                    status = session.operation == "check" and _("Checking…") or _("Downloading…")
                end
                local prefix = eligible(entry) and (entry.selected and "☑ " or "☐ ") or ""
                local text = prefix
                    .. (entry.work.title or tostring(entry.work.id))
                    .. "  —  "
                    .. _("by ")
                    .. (entry.work.author or _("Anonymous"))
                    .. " · "
                    .. status
                local retry = retryable(entry) and _("Retry") or nil
                local row = cached_rows[entry]
                if not row or row.text ~= text or row.mandatory ~= retry then
                    row = {
                        text = text,
                        mandatory = retry,
                        entry = entry,
                        callback = function()
                            details(entry)
                        end,
                        toggle_callback = function()
                            toggle(entry)
                        end,
                        retry_callback = retry and function()
                            run("check", { entry }, true)
                        end or nil,
                    }
                    row.hold_callback = row.callback
                    cached_rows[entry] = row
                end
                rows[#rows + 1] = row
            end
        end
        if #rows == 0 and model.notice == "" then
            model.notice = total == 0
                    and (native_only and _("No converted AO3 EPUBs found.") or _("No downloaded AO3 works found."))
                or (
                    filter == "updates" and _("No updates listed. Check for updates or choose All.")
                    or _("No works in this filter.")
                )
        end
        menu.review_model = model
        menu.item_table = rows
        header:update(model)
        menu:updateItems(nil, false)
        UI:setDirty(menu, "ui")
    end

    local function close()
        if screen_closed then return end
        screen_closed = true
        if unsubscribe then
            unsubscribe()
            unsubscribe = nil
        end
        if release_awake then
            release_awake()
            release_awake = nil
        end
        if (session.busy or session.auto_resume) and session.operation == "update" then session:stop() end
        if native_only then
            session.closed = true
            session:stop()
        end
        if on_close then on_close() end
        if fanfic.ui and fanfic.ui.file_chooser then
            pcall(function()
                fanfic.ui.file_chooser:refreshPath()
            end)
        end
    end
    header = require("ao3lib.ui.update_review_header").new(review_title, function()
        if menu then menu:onClose() end
    end, function()
        if menu then menu:onLeftButtonTap() end
    end)
    menu = Menu:new(require("ao3lib.ui.widgets").menu({
        title = review_title,
        item_table = {},
        close_callback = close,
        custom_title_bar = header,
        items_per_page = 5,
        items_max_lines = 3,
        items_font_size = 18,
        is_enable_shortcut = false,
        setupItemHeights = require("ao3lib.ui.widgets").cachedHeights(),
        onMenuSelect = function(_, item, pos)
            local mirrored = require("ui/bidi").mirroredUILayout()
            local x = pos and (mirrored and (1 - pos.x) or pos.x)
            if x and x <= 0.13 and item.entry and eligible(item.entry) then
                item.toggle_callback()
            elseif x and x >= 0.85 and item.retry_callback and not session.busy then
                item.retry_callback()
            elseif item.callback then
                item.callback()
            end
            return true
        end,
    }))
    local original_close = menu.onCloseWidget
    menu.onCloseWidget = function(self, ...)
        close()
        if original_close then return original_close(self, ...) end
    end
    require("ao3lib.ui.navigation").bind(fanfic, menu)
    if service then unsubscribe = service.subscribe(onCheck) end
    refresh()
    UI:show(menu)
    release_awake = require("ao3lib.ui.awake").acquire()
    if check_now then run("check", ordered) end
    local controls = {}
    function controls.loading(value)
        loading = value
        refresh()
    end
    function controls.merge(works, authoritative)
        if screen_closed then return end
        local byid = {}
        for __, entry in ipairs(session.entries) do
            byid[tostring(entry.work.id) .. "\n" .. tostring(entry.work.path)] = entry
        end
        local seen = {}
        for __, work in pairs(works or {}) do
            if work.id and work.path then
                local key = tostring(work.id) .. "\n" .. tostring(work.path)
                local entry = byid[key]
                if not entry then
                    local old = prior_entries[key]
                    entry = old and Updates.new({ work }, { entries = { old } }).entries[1]
                        or { work = work, status = "unchecked", selected = false }
                    session.entries[#session.entries + 1] = entry
                    byid[key] = entry
                elseif entry.status == "unchecked" then
                    entry.work = work
                end
                known[entry] = true
                seen[entry] = true
            end
        end
        if authoritative then
            for entry in pairs(known) do
                if not seen[entry] then
                    known[entry] = nil
                    scope[entry] = nil
                end
            end
        end
        rebuildScope()
        refresh()
    end
    return session, menu, controls
end

-- A library view can review exactly the visible local works without expanding
-- a read-state filter into a full-library network check.
function M.showWorks(fanfic, works, label)
    local all, keys, seen = {}, {}, {}
    for __, work in pairs(works) do
        local key = tostring(work.id) .. "\n" .. tostring(work.path)
        keys[key] = true
        seen[key] = true
        all[#all + 1] = work
    end
    local existing = require("ao3lib.updates.service").get()
    for __, entry in ipairs(existing and existing.entries or {}) do
        local key = tostring(entry.work.id) .. "\n" .. tostring(entry.work.path)
        if not seen[key] then all[#all + 1] = entry.work end
    end
    return openReview(
        fanfic,
        all,
        false,
        nil,
        nil,
        nil,
        { kind = "selection", keys = keys, label = label or _("Selected works") }
    )
end

function M.showWork(fanfic, work)
    local works = {}
    local existing = require("ao3lib.updates.service").get()
    for __, entry in ipairs(existing and existing.entries or {}) do
        works[#works + 1] = entry.work
    end
    local found = false
    for __, item in ipairs(works) do
        if tostring(item.id) == tostring(work.id) and item.path == work.path then found = true end
    end
    if not found then works[#works + 1] = work end
    return openReview(fanfic, works, true, work)
end

function M.show(fanfic, requested_scope)
    local cancelled = false
    local cache_job
    local function close()
        cancelled = true
        if cache_job and cache_job.cancel then cache_job:cancel() end
    end
    local roots = require("ao3lib.library.roots").configured()
    local LocalCache = require("ao3lib.library.local_cache")
    local cached = LocalCache.get(roots)
    local session, menu, controls = openReview(fanfic, cached or {}, false, nil, close, nil, requested_scope)
    controls.loading(not cached)
    cache_job = LocalCache.load(roots, function(works)
        if not cancelled then
            controls.loading(false)
            if works then controls.merge(works, true) end
        end
    end, function()
        return not cancelled
    end)
    if not cache_job then controls.loading(false) end
    return session, menu
end

-- Explicit maintenance action: scan locally first, then let the user review
-- availability and select replacements, including otherwise unchanged works.
function M.showNative(fanfic)
    local roots = require("ao3lib.library.roots").configured()
    local cancelled, scan = false, nil
    local dialog = InfoMessage:new({
        text = _("Finding converted AO3 EPUBs…\n\nTap or press Back to cancel."),
        dismiss_callback = function()
            cancelled = true
            if scan then scan.cancel() end
        end,
    })
    UI:show(dialog)
    scan = require("ao3lib.library.discovery").scan(roots, function(works, err)
        if cancelled then return end
        dialog.dismiss_callback = nil
        UI:close(dialog)
        if err then
            UI:show(InfoMessage:new({ text = tostring(err) }))
            return
        end
        local converted = {}
        for __, work in pairs(works) do
            if work._ao3_html_conversion then converted[#converted + 1] = work end
        end
        openReview(fanfic, converted, false, nil, nil, true)
    end, function()
        return cancelled
    end, { read_only = true })
    return dialog
end

return M
