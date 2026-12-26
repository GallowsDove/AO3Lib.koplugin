-- Offline downloaded-library screen, sharing the review's fixed controls.
local T = require("ffi/util").template
local UI = require("ui/uimanager")
local Menu = require("ui/widget/menu")
local Filters = require("ao3lib.ui.library_filters")
local Config = require("ao3lib.core.config")
local Cache = require("ao3lib.library.local_cache")
local History = require("ao3lib.library.history")
local equal = require("ao3lib.core.table").deepEqual
local Scope = require("ao3lib.ui.update_scope")
local Format = require("ao3lib.core.format")
local _ = require("gettext")
local logger = require("ao3lib.core.logger")
local M = {}
function M.show(plugin)
    local title = _("Downloaded works")
    local window, header, refresh, job, rendered, showRendered
    local closed, loading = false, true
    local mountList, model
    local works, deleted = {}, {}
    local saved = Config:readSetting("downloaded_view") or {}
    local view = Filters.new(saved)
    local display = saved.display or "list"
    local roots = require("ao3lib.library.roots").configured()
    local cache_revision, progress_revision = Cache.revision(), History.revision()
    local list_pending, rendered_font
    local function displayMode()
        return Config:readSetting("downloaded_rendered_view", display == "rendered") and "rendered" or "list"
    end
    local function textSize()
        return require("ao3lib.ui.work_window").baseTextSize()
    end
    local function valid()
        local active = window or (rendered and not rendered.closed and rendered.window)
        return not closed and active and (not UI.isWidgetShown or UI:isWidgetShown(active))
    end
    local function stop()
        if closed then return end
        closed = true
        if job and job.cancel then job:cancel() end
    end
    local ordered, order_key
    local rows_by_id = {}
    local function merge(found, reason)
        local started = logger.isPerformance() and logger.nowMs()
        local report = started and require("ao3lib.library.history").profileLookups()
        local count = 0
        for id in pairs(works) do
            works[id] = nil
        end
        for id, source in pairs(found or {}) do
            if not deleted[tostring(id)] then
                works[tostring(id)] = Filters.withProgress(source)
                count = count + 1
            end
        end
        for id in pairs(rows_by_id) do
            if not works[id] then rows_by_id[id] = nil end
        end
        -- Cache validation usually returns the same ordering with fresh data.
        if ordered and #ordered == count then
            for i, old in ipairs(ordered) do
                local new = works[tostring(old.id)]
                if
                    not new
                    or old.title ~= new.title
                    or (order_key == "author" and old.author ~= new.author)
                    or (order_key == "recent" and old.last_accessed ~= new.last_accessed)
                then
                    ordered = nil
                    break
                end
                ordered[i] = new
            end
        else
            ordered = nil
        end
        cache_revision, progress_revision = Cache.revision(), History.revision()
        if started then
            logger.perf("downloaded merge: source=%s works=%d total_ms=%.2f", reason, count, logger.nowMs() - started)
            report("downloaded")
        end
    end
    local function workOptions(work)
        return {
            deleted = function()
                deleted[tostring(work.id)] = true
                works[tostring(work.id)] = nil
                ordered = nil
                rows_by_id[tostring(work.id)] = nil
                Cache.remove(roots, work.id)
            end,
            refresh = refresh,
            details = function()
                local visible = {}
                for _, row in ipairs(window.item_table) do
                    visible[#visible + 1] = row.work
                end
                showRendered(visible, work.id)
            end,
        }
    end
    local function chooseOptions()
        Filters.show(view, {
            title = title,
            plugin = plugin,
            enabled = function()
                return not closed
            end,
            works = function()
                local all = {}
                for _, work in pairs(works) do
                    all[#all + 1] = work
                end
                return all
            end,
            apply = function(next_view)
                if equal(Filters.new(view), next_view) then return end
                view = next_view
                view.display = display
                Config:saveSetting("downloaded_view", view)
                if window then window.page = 1 end
                refresh(true)
            end,
            review = function()
                if not closed and model.visible > 0 then model.review() end
            end,
        })
    end
    local function sortedWorks()
        if ordered and order_key == view.sort then return ordered end
        ordered, order_key = {}, view.sort
        for _, work in pairs(works) do
            ordered[#ordered + 1] = work
        end
        Filters.sort(ordered, view.sort)
        return ordered
    end
    local function rowFor(work, finished, done, total, changed)
        local id = tostring(work.id)
        local row = rows_by_id[id]
        if
            row
            and row.finished == finished
            and row.done == done
            and row.total == total
            and row.work.title == work.title
            and row.work.author == work.author
            and row.work.path == work.path
            and (row.work.words or row.work.wordcount) == (work.words or work.wordcount)
        then
            row.work = work
            return row
        end
        local status
        if finished then
            status = _("Read")
        elseif done and done > 0 and total then
            status = T(_("%1/%2 chapters read"), done, total)
        else
            status = _("Unread")
        end
        local words = work.words or work.wordcount
        if words then status = status .. " · " .. Format.integer(words) .. " " .. _("words") end
        local text = (work.title or work.path)
            .. "  —  "
            .. _("by ")
            .. (work.author or _("Anonymous"))
            .. " · "
            .. status
        if not row then
            row = { id = work.id }
            row.hold_callback = function()
                require("ao3lib.ui.work_account_actions").show(row.work, plugin)
            end
            row.callback = function()
                require("ao3lib.ui.work_actions").show(plugin, row.work, workOptions(row.work))
            end
            rows_by_id[id] = require("ao3lib.ui.bindings").row("work", row)
        end
        if row.text ~= text then
            row.text = text
            row._ao3_layout = nil
            changed[row] = true
        end
        row.work, row.finished, row.done, row.total = work, finished, done, total
        return row
    end
    local function resume()
        if closed then return end
        local changed = cache_revision ~= Cache.revision() or progress_revision ~= History.progressRevision()
        if changed then
            local latest = Cache.get(roots)
            if latest then merge(latest, "resume") end
        end
        if
            changed
            or displayMode() ~= display
            or (list_pending and not rendered)
            or (rendered and rendered_font ~= textSize())
        then
            refresh()
        end
    end

    -- Keep the first visible work on screen across insertions and reordering.
    -- A changed row can wrap differently, so compare page boundaries after
    -- measuring just the invalidated rows through cachedHeights.
    local function updateList(rows, reset, changed)
        local old, pages, page = window.item_table, window.page_items, window.page or 1
        local indices = pages and pages[page]
        local anchor = indices and old[indices[1]]
        local same = #old == #rows
        if same then
            for i, row in ipairs(rows) do
                if row ~= old[i] then
                    same = false
                    break
                end
            end
        end
        if not same then window.item_table = rows end
        if reset then return true end
        if same and not next(changed) then return false end
        if not indices or not window.available_height then return true end
        window:setupItemHeights()
        local updated = window.page_items
        window.page = math.min(page, #updated)
        if anchor then
            for n, items in ipairs(updated) do
                for _, i in ipairs(items) do
                    if rows[i] == anchor then
                        window.page = n
                        break
                    end
                end
            end
        end
        if page ~= window.page or #pages ~= #updated then return true end
        local current = updated[page]
        if #indices ~= #current then return true end
        for n, i in ipairs(current) do
            if indices[n] ~= i or old[i] ~= rows[i] or changed[rows[i]] then return true end
        end
        return false
    end
    refresh = function(reset)
        if closed then return end
        local started = logger.isPerformance() and logger.nowMs()
        local previous_display = display
        display = displayMode()
        local details = rendered and window and previous_display == display
        local scoped, visible, rows, changed = 0, {}, {}, {}
        local ordered_works = sortedWorks()
        local sorted_at = started and logger.nowMs()
        for __, work in ipairs(ordered_works) do
            if Scope.matches(work, view.scope) then
                scoped = scoped + 1
                local matches, finished, done, total = Filters.matches(work, view, true)
                if matches then
                    visible[#visible + 1] = work
                    if display == "list" and not details then
                        rows[#rows + 1] = rowFor(work, finished, done, total, changed)
                    end
                end
            end
        end
        local built_at = started and logger.nowMs()
        local view_label = Filters.label(view)
        model = {
            summary = T(_("%1 of %2 works · %3"), #visible, scoped, view_label),
            notice = loading and _("Loading downloaded works…") or "",
            total = scoped,
            visible = #visible,
            filter = view.reading,
            sort = view.sort,
            completion = view.completion,
            length = view.length,
            scope_label = Scope.label(view.scope),
        }
        model.review = function()
            if not closed then require("ao3lib.ui.update_review").showWorks(plugin, visible, view_label) end
        end
        model.buttons = { { { text = _("View options…"), callback = chooseOptions } } }
        if #visible == 0 and not loading then
            model.notice = scoped == 0 and _("No downloaded works in this scope.") or _("No works in this filter.")
        end
        if (display == "rendered" or details) and #visible > 0 then
            list_pending = window ~= nil
            showRendered(visible)
        else
            local previous = rendered and rendered.window
            rendered = nil
            local opening = not window
            if opening then mountList(previous) end
            list_pending = false
            local old = window.library_model
            local controls = not old or old.summary ~= model.summary or old.notice ~= model.notice or reset
            window.library_model = model
            local redraw = updateList(rows, reset, changed)
            if controls then header:update(model) end
            if controls or redraw then window:updateItems(nil, false) end
            if opening then
                UI:show(window)
            elseif controls or redraw then
                UI:setDirty(window, "ui")
            end
            if previous then UI:close(previous) end
        end
        if started then
            local finished = logger.nowMs()
            logger.perf(
                "downloaded refresh: mode=%s loading=%s works=%d visible=%d sort_ms=%.2f filter_rows_ms=%.2f ui_ms=%.2f total_ms=%.2f",
                display,
                tostring(loading),
                #ordered_works,
                #visible,
                sorted_at - started,
                built_at - sorted_at,
                finished - built_at,
                finished - started
            )
        end
    end
    showRendered = function(visible, focused_id)
        local font = textSize()
        local font_changed = rendered_font ~= font
        rendered_font = font
        if rendered and not rendered.closed then
            local current, index, count = rendered.works[rendered.index], rendered.index, #rendered.works
            local id = focused_id or (current and current.id)
            rendered.works = visible
            rendered.total = nil
            rendered.index = math.min(index, #visible)
            for i, work in ipairs(visible) do
                if work.id == id then
                    rendered.index = i
                    break
                end
            end
            -- The rendered model normalizes legacy fields in place.
            local next_work = require("ao3lib.ui.work_model").normalize(visible[rendered.index])
            if not font_changed and count == #visible and index == rendered.index and equal(current, next_work) then
                rendered.works[index] = current
                return
            end
            rendered._preserve_scroll = current and current.id == next_work.id
            rendered:render()
            return
        end
        local index = 1
        for i, work in ipairs(visible) do
            if work.id == focused_id then
                index = i
                break
            end
        end
        -- A loading/empty screen occupies the same navigation slot. Only
        -- explicit details opened from list mode should have a list parent.
        local previous = display == "rendered" and window or nil
        local context = {
            replacing = previous,
            plugin = plugin,
            works = visible,
            index = index,
            title = title,
            summary_html = true,
            list = function()
                chooseOptions()
            end,
            on_back = function()
                if rendered then rendered.closed = true end
                rendered = nil
                if not window then stop() end
                return false
            end,
            model = function(work)
                -- Use the same author/series navigation as online browsing,
                -- with an isolated browser so children cannot replace callbacks.
                local browser = setmetatable({
                    Fanfic = plugin,
                    showAuthorInfoCallback = function(author)
                        plugin:onShowAuthor(author)
                    end,
                }, { __index = require("ao3lib.ui.work_browser") })
                local model = require("ao3lib.ui.work_model").new(browser, work)
                model.title.callback = function()
                    local options = workOptions(work)
                    options.hide_details = true -- This page already shows the details.
                    require("ao3lib.ui.work_actions").show(plugin, work, options)
                end
                return model
            end,
            resume = resume,
        }
        rendered = require("ao3lib.ui.work_view").show({}, context)
        if previous then
            window, header = nil, nil
            UI:close(previous)
        end
    end
    mountList = function(previous)
        header = require("ao3lib.ui.update_review_header").new(title, function()
            if window then window:onClose() end
        end, function()
            if window then window:onLeftButtonTap() end
        end)
        window = Menu:new(require("ao3lib.ui.widgets").menu({
            title = title,
            custom_title_bar = header,
            item_table = {},
            items_max_lines = 3,
            items_font_size = 18,
            close_callback = function()
                if window then stop() end
            end,
            setupItemHeights = require("ao3lib.ui.widgets").cachedHeights(6),
            onMenuSelect = function(_, item)
                if item.callback then item.callback() end
                return true
            end,
        }))
        local original = window.onCloseWidget
        window.onCloseWidget = function(self, ...)
            if window == self then stop() end
            if original then return original(self, ...) end
        end
        require("ao3lib.ui.navigation").bind(plugin, window, { replace = previous, resume = resume })
    end
    local snapshot = Cache.get(roots)
    if snapshot then merge(snapshot, "snapshot") end
    refresh()
    local submitted = logger.isPerformance() and logger.nowMs()
    job = Cache.load(roots, function(found, err)
        if not valid() then return end
        loading = false
        if submitted then
            logger.perf(
                "downloaded validation: success=%s elapsed_ms=%.2f",
                tostring(found ~= nil),
                logger.nowMs() - submitted
            )
        end
        if found then merge(found, "validated") end
        refresh()
        if err then UI:show(require("ui/widget/infomessage"):new({ text = tostring(err) })) end
    end, valid)
    if not job then
        loading = false
        refresh()
    end
    return window or rendered.window
end
return M
