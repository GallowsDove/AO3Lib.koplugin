-- Formatted work browser. Uses KOReader widgets and local AO3 symbols only;
-- Bookshelf need not be installed, and remote markup is never executed.
local _ = require("gettext")
local escape = require("ao3lib.core.html").escape
local logger = require("ao3lib.core.logger")
local M = {}

local Renderer = require("ao3lib.ui.work_renderer")
local SeriesRenderer = require("ao3lib.ui.series_renderer")
local Window = require("ao3lib.ui.work_window")

-- Controller kept separate from rendering so paging/connection lifecycle can
-- be tested without a device or a MuPDF renderer.
function M.new(context)
    local pager = require("ao3lib.ao3.work_paging").get(context.fetch)
    local offset = (context.series_info or context.collection_info) and 1 or 0
    local self =
        { context = context, works = {}, index = context.index or 1, closed = false, pager = pager, revealed = {} }
    for i, work in ipairs(context.works) do
        self.works[i] = work
    end
    self.total = tonumber(context.works.total)
    if self.total and self.total < #self.works then self.total = nil end
    if pager then
        pager:setTotal(self.total)
        for i, work in ipairs(self.works) do
            pager.works[i] = work
        end
        while pager.works[pager.loaded + 1] do
            pager.loaded = pager.loaded + 1
        end
        self.works = pager.works
    end
    function self:refreshWhenActive(favorite)
        local window = self.window
        if self.closed or not window or window._ao3_closed then return end
        local frame = window._ao3_navigation
        local frames = context.plugin and context.plugin._ao3_navigation
        if frame and frames and frames[#frames] ~= frame then
            self._background_refresh_pending = true
            self._background_favorites_pending = self._background_favorites_pending or favorite
            return
        end
        if favorite then self._favorite_refresh = true end
        self:render()
    end
    function self:resumeBackgroundRefresh()
        if not self._background_refresh_pending or self.closed then return end
        self._background_refresh_pending = nil
        self._favorite_refresh = self._background_favorites_pending or self._favorite_refresh
        self._background_favorites_pending = nil
        self:render()
    end
    local mute_cache = context.mutes and require("ao3lib.ao3.mute_cache")
    local hide_muted = mute_cache and require("ao3lib.core.config"):readSetting("hide_muted_works", false)
    local function isMuted(work)
        return work and #mute_cache.match(work) > 0
    end
    if mute_cache then
        mute_cache.watch(self, function(owner)
            owner:refreshWhenActive()
        end)
        mute_cache.ensure()
    end
    function self:pageCount()
        return ((self.pager and (self.pager.total or self.pager.loaded)) or self.total or #self.works) + offset
    end
    self.index = math.max(1, math.min(self.index, math.max(1, self:pageCount())))
    local function presentStatus(message, retry, empty)
        self.mute_status = true
        self.no_visible_works = empty
        local action = retry and ('<p><a href="ao3-action:1">' .. escape(_("Retry")) .. "</a></p>") or ""
        context.present(self, "<p>" .. escape(message) .. "</p>" .. action, retry and { retry } or {}, {})
    end
    -- Keep AO3's absolute indices. Walk cached slots before asking the
    -- existing network continuation to fetch any missing batches.
    local function seekVisible(start, direction, try_other_way, replace_hidden)
        if self.closed or self.loading or (self.no_visible_works and not replace_hidden) or mute_cache.pending() then
            return
        end
        self.request = (self.request or 0) + 1
        local request = self.request
        local index, step = start, direction
        local function walk()
            local max = self.pager and self.pager.total or self.total or self.mute_scan_end
            while index >= 1 and (not max or index <= max + offset) do
                if offset == 1 and index == 1 then return index end
                local work = self.works[index - offset]
                if not work then
                    if context.fetch and (self.pager or step == 1) then return nil, true end
                    break
                end
                if not isMuted(work) then return index end
                index = index + step
            end
            if try_other_way then
                try_other_way = false
                index, step = start - direction, -direction
                return walk()
            end
        end
        local function finish(found, failed)
            if found then
                if self.index ~= found or replace_hidden or self.mute_status then
                    self.index = found
                    self:render()
                end
            elseif replace_hidden then
                if failed then
                    presentStatus(_("Could not finish looking for visible works."), function()
                        self:render()
                    end)
                else
                    presentStatus(_("No visible works."), nil, true)
                end
            elseif self._background_refresh_pending then
                self:resumeBackgroundRefresh()
            end
        end
        local found, needs_batch = walk()
        if not needs_batch then
            finish(found)
            return
        end
        if replace_hidden then
            presentStatus(_("Looking for visible works…"), function()
                self:render()
            end)
        end
        local function loadBatches()
            if self.closed or self.loading or self.request ~= request then return end
            self.loading = true
            local ok, visible, failed = pcall(function()
                while needs_batch do
                    if self.pager then
                        local work, status = self.pager:load(index - offset)
                        if not work then
                            if status ~= "end" or self.pager.total or step == -1 then return nil, true end
                            self.mute_scan_end = index - offset - 1
                        end
                    else
                        local more = context.fetch()
                        if type(more) ~= "table" then return nil, true end
                        if #more == 0 then self.mute_scan_end = #self.works end
                        for _, work in ipairs(more) do
                            self.works[#self.works + 1] = work
                        end
                    end
                    if self.closed or self.request ~= request then return end
                    found, needs_batch = walk()
                end
                return found
            end)
            self.loading = false
            if self.closed or self.request ~= request then return end
            if not ok then
                finish(nil, true)
                error(visible, 0)
            end
            finish(visible, failed)
        end
        local function startRequest()
            if not self.closed and self.request == request then context.network(loadBatches) end
        end
        if replace_hidden and context.schedule then
            -- A mute-cache notification can arrive in a silent, detached
            -- coroutine. Start result requests outside that coroutine.
            context.schedule(startRequest)
        else
            startRequest()
        end
    end
    function self:render()
        if self.closed then return end
        if hide_muted and self.loading then
            self._background_refresh_pending = true
            return
        end
        local frame = self.window and self.window._ao3_navigation
        local frames = context.plugin and context.plugin._ao3_navigation
        if frame and frames and frames[#frames] ~= frame then
            self._background_refresh_pending = true
            return
        end
        if
            self.window
            and require("ao3lib.ui.redraw").defer(self.window, self, function(owner)
                owner:resumeBackgroundRefresh()
            end)
        then
            self._background_refresh_pending = true
            return
        end
        if offset == 1 and self.index == 1 then
            self.mute_status, self.no_visible_works = nil, nil
            if context.collection_info then
                local collection = context.collection_info
                local List = require("ao3lib.ui.collection_list")
                local open_bookmarks = context.plugin
                    and function()
                        List.openBookmarks(context.plugin, collection)
                    end
                local html, links = List.html(collection, {
                    owner = context.plugin,
                    works = function()
                        self:next()
                    end,
                    bookmarks = open_bookmarks,
                    tag = context.plugin and function(name)
                        require("ao3lib.ui.tag_actions").show(context.plugin, nil, name)
                    end or nil,
                })
                local actions, holds = {}, {}
                for i, link in ipairs(links) do
                    actions[i] = link.tap
                    holds[i] = link.hold
                end
                local rows = { { collection.title or _("Collection"), "" } }
                if collection.summary and collection.summary ~= "" then
                    rows[#rows + 1] = { _("Summary:"), collection.summary }
                end
                rows[#rows + 1] = {
                    _("Works:"),
                    tostring(collection.work_count or ""),
                    callback = function()
                        self:next()
                    end,
                }
                local count = collection.bookmark_count
                rows[#rows + 1] = {
                    _("Bookmarks:"),
                    tostring(count or ""),
                    callback = not require("ao3lib.core.format").isZero(count) and open_bookmarks or nil,
                }
                if collection.type and collection.type ~= "" then
                    rows[#rows + 1] = { _("Status:"), collection.type }
                end
                context.present(self, html:gsub("ao3%-comment:", "ao3-action:"), actions, rows, holds)
                return
            end
            local open_bookmarks = context.plugin
                and function()
                    require("ao3lib.ui.work_bookmarks").show(context.plugin, context.series_info, "series")
                end
            local rows = SeriesRenderer.seriesRows(context.series_info, open_bookmarks)
            local html, actions, holds = SeriesRenderer.seriesHTML(context.series_info, open_bookmarks, {
                owner = context.plugin,
                tag = context.tag_action,
                open = context.plugin and function() end or nil,
                hold = context.plugin and function()
                    require("ao3lib.ui.series_actions").show(context.plugin, context.series_info)
                end or nil,
            })
            context.present(self, html, actions, rows, holds)
            return
        end
        local started = logger.isPerformance() and logger.nowMs()
        local work = self.works[self.index - offset]
        if hide_muted then
            if mute_cache.pending() then
                presentStatus(_("Loading muted accounts…"))
                return
            end
            if isMuted(work) then
                seekVisible(self.index, 1, true, true)
                return
            end
        end
        self.mute_status, self.no_visible_works = nil, nil
        local match = require("ao3lib.ui.hidden_work").reasons(work, {
            blacklist = context.blacklist,
            mutes = context.mutes,
            revealed = work and self.revealed[work.id or self.index],
        })

        local rows = {}
        local html, actions, holds
        if match then
            local function reveal()
                self.revealed[work.id or self.index] = true
                self:render()
            end
            local label = _("Hidden because of:")
            local names = table.concat(match, ", ")
            rows = {
                { _("Hidden work"), label .. " " .. names, callback = reveal },
                { _("Show work"), "", callback = reveal },
            }
            local entries = {}
            for _, name in ipairs(match) do
                entries[#entries + 1] = '<p class="hidden-tag">' .. escape(name) .. "</p>"
            end
            html = '<div class="hidden-work"><h1>'
                .. escape(_("Hidden work"))
                .. "</h1>"
                .. '<p class="hidden-label">'
                .. escape(label)
                .. "</p>"
                .. table.concat(entries)
                .. '<p class="hidden-action"><a href="ao3-action:1" style="color:#000000;text-decoration:none"><span style="color:#000000">'
                .. escape(_("Show work"))
                .. "</span></a></p></div>"
            actions = { reveal }
        elseif work then
            html, actions, holds = Renderer.html(work, context.model(work), context)
        else
            html, actions = "<p>" .. escape(_("No works found.")) .. "</p>", {}
        end
        local built = started and logger.nowMs()
        context.present(self, html, actions, rows, holds)
        if started then
            logger.perf("work view: prepare_ms=%.2f present_ms=%.2f", built - started, logger.nowMs() - built)
        end
    end
    function self:goTo(index, allow_unknown_next, direction)
        local maximum = (self.pager and self.pager.total or self.total or #self.works) + offset
        if
            self.closed
            or self.loading
            or type(index) ~= "number"
            or index % 1 ~= 0
            or index < 1
            or (maximum and index > maximum and not (allow_unknown_next and self.pager and not self.pager.total))
            or index == self.index
        then
            return
        end
        if hide_muted then
            seekVisible(index, direction or (index > self.index and 1 or -1), not direction, false)
            return
        end
        self.request = (self.request or 0) + 1
        local request = self.request
        if offset == 1 and index == 1 then
            self.index = index
            self:render()
            return
        end
        local work_index = index - offset
        if self.works[work_index] then
            self.index = index
            self:render()
            return
        end
        if not self.pager then return end
        context.network(function()
            if self.closed or self.loading or self.request ~= request then return end
            self.loading = true
            local ok, work = pcall(self.pager.load, self.pager, work_index)
            self.loading = false
            if not ok then error(work, 0) end
            if self.closed or self.request ~= request then return end
            if work then
                self.index = index
                self:render()
            end
        end)
    end
    function self:previous()
        self:goTo(self.index - 1, false, -1)
    end
    function self:next()
        if self.closed or self.loading then return end
        if hide_muted then
            seekVisible(self.index + 1, 1, false, false)
            return
        end
        if self.pager then
            self:goTo(self.index + 1, true)
            return
        end
        if self.index < #self.works + offset then
            self.index = self.index + 1
            self:render()
            return
        end
        if not context.fetch or (self.total and self.index >= self.total + offset) then return end
        local index = self.index
        context.network(function()
            if self.closed or self.loading or self.index ~= index then return end
            self.loading = true
            local ok, more = pcall(context.fetch)
            self.loading = false
            if not ok then error(more, 0) end
            if self.closed or self.index ~= index then return end
            if type(more) == "table" and #more > 0 then
                for __, work in ipairs(more) do
                    self.works[#self.works + 1] = work
                end
                self.index = self.index + 1
                self:render()
            end
        end)
    end
    return self
end

function M.show(browser, context)
    return Window.show(browser, context, M.new)
end

return M
