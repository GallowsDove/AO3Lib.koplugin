-- Formatted work browser. Uses KOReader widgets and local AO3 symbols only;
-- Bookshelf need not be installed, and remote markup is never executed.
local _ = require("gettext")
local escape = require("ao3lib.core.html").escape
local M = {}
local Bindings = require("ao3lib.ui.bindings")
local function tagBindings(plugin, name, menu)
    if not menu then return end
    return Bindings.pair("tag", function()
        require("ao3lib.ui.tag_actions").browse(plugin, name)
    end, menu)
end
-- HtmlBoxWidget exposes link hit-testing but has no held-link callback.
-- Bind only this widget instance, using its current page and coordinates.
function M.bindTitleHold(scroll, callback, link_prefix)
    local box = scroll.htmlbox_widget
    if not box then return end
    box.ges_events = require("ao3lib.core.table").shallowCopy(box.ges_events)
    box.ges_events.HoldAO3Title = {
        require("ui/gesturerange"):new({
            ges = "hold",
            range = function()
                return box.dimen
            end,
        }),
    }
    box.onHoldAO3Title = function(self, _, ges)
        local pos = self:getPosFromAbsPos(ges.pos)
        local link = pos and self:getLinkByPosition(pos)
        local id = link and tonumber((link.uri or ""):match("^" .. (link_prefix or "ao3%-action") .. ":(%d+)$"))
        if id then return callback(id) or false end
        return false
    end
end

function M.baseTextSize()
    local size = tonumber(require("ao3lib.core.config"):readSetting("work_view_font_size", 20)) or 20
    if size ~= size then size = 18 end
    return math.max(12, math.min(32, math.floor(size)))
end
local function text(value)
    if type(value) == "table" then return table.concat(value, ", ") end
    return tostring(value or "")
end
local function paragraphs(value)
    local html = escape(text(value)):gsub("\r\n", "\n"):gsub("\n\n+", "</p><p>"):gsub("\n", "<br/>")
    return "<p>" .. html .. "</p>"
end

local function actionLinks(wrapLabel)
    local actions, holds = {}, {}
    local function link(label, callback, hold)
        local text = escape(label)
        if not callback then return text end
        local id = #actions + 1
        actions[id], holds[id] = callback, hold
        if wrapLabel then text = '<span style="color:#000000">' .. text .. "</span>" end
        return '<a href="ao3-action:' .. id .. '" style="color:#000000;text-decoration:none">' .. text .. "</a>"
    end
    return link, actions, holds
end

function M.html(work, rows, options)
    local function bookmarkHTML(bookmark)
        if not bookmark then return "" end
        local lines = {}
        local header = {}
        if bookmark.bookmarker and bookmark.bookmarker ~= "" then header[#header + 1] = escape(bookmark.bookmarker) end
        if bookmark.date and bookmark.date ~= "" then header[#header + 1] = escape(bookmark.date) end
        local status = { private = _("Private"), rec = _("Recommendation"), hidden = _("Hidden by AO3") }
        if status[bookmark.status] then header[#header + 1] = escape(status[bookmark.status]) end
        if #header > 0 then
            lines[#lines + 1] = '<p class="bookmark-meta">' .. table.concat(header, " &#183; ") .. "</p>"
        end
        for _, field in ipairs({ { "tags", _("Tags") }, { "collections", _("Collections") } }) do
            if type(bookmark[field[1]]) == "table" and #bookmark[field[1]] > 0 then
                local values = {}
                for _, value in ipairs(bookmark[field[1]]) do
                    values[#values + 1] = escape(value)
                end
                lines[#lines + 1] = '<p class="bookmark-tags"><span class="tag-heading">'
                    .. escape(field[2])
                    .. "</span> "
                    .. table.concat(values, " &#183; ")
                    .. "</p>"
            end
        end
        if bookmark.notes and bookmark.notes ~= "" then
            lines[#lines + 1] = '<div class="bookmark-notes">' .. paragraphs(bookmark.notes) .. "</div>"
        end
        if #lines == 0 then return "" end
        return '<div class="bookmark-info"><p class="bookmark-heading">'
            .. escape(_("Bookmark"))
            .. "</p>"
            .. table.concat(lines)
            .. "</div>"
    end
    if work.is_deleted or work.is_unavailable then
        return "<h2>"
            .. escape(work.is_unavailable and _("Unavailable work") or _("Deleted work"))
            .. "</h2>"
            .. bookmarkHTML(work.bookmark),
            {}
    end
    local link, actions, holds = actionLinks(true)
    local function tagLink(kind, name)
        local callback = options
            and options.tag_action
            and function()
                options.tag_action(kind, name)
            end
        local star = options
                and options.is_favorite
                and options.is_favorite(name)
                and '<span style="color:#000000">&#9733;</span> '
            or ""
        return star .. link(name, tagBindings(options and options.plugin, name, callback))
    end
    local function tagList(value, kind, split)
        if type(value) == "string" then
            local items = {}
            if split then
                for item in value:gmatch("[^,]+") do
                    items[#items + 1] = item:match("^%s*(.-)%s*$")
                end
            else
                items[1] = value
            end
            value = items
        end
        local result = {}
        for __, name in ipairs(type(value) == "table" and value or {}) do
            if type(name) == "string" and name ~= "" and name ~= "N/A" then
                result[#result + 1] = tagLink(kind, name)
            end
        end
        return table.concat(result, " &#183; ")
    end
    local author, series, warning_row, tag_row
    for __, row in ipairs(rows) do
        local label = row[1]:match("^%s*(.-):$")
        if label == "Author" then author = row end
        if label == "Warnings" then warning_row = row end
        if label == "Other Tags" then tag_row = row end
        if label == _("Series:"):sub(1, -2) then series = row end
    end
    local data = require("ao3lib.bookshelf.metadata").fromWork(work)
    local Badges = require("ao3lib.bookshelf.badges")
    local symbols = Badges.symbols(data)
    local cells = {}
    for i = 1, 4 do
        cells[i] = symbols[i] and '<img src="' .. Badges.relativePath(symbols[i]) .. '"/>' or "&#160;"
    end
    local badge = '<table class="badges"><tr><td>'
        .. cells[1]
        .. "</td><td>"
        .. cells[2]
        .. "</td></tr><tr><td>"
        .. cells[3]
        .. "</td><td>"
        .. cells[4]
        .. "</td></tr></table>"
    local out = {
        '<table class="heading"><tr><td class="square">' .. badge .. '</td><td class="heading-text"><h1>' .. link(
            rows[1][1],
            Bindings.pair("work", rows[1].callback, rows[1].hold_callback)
        ) .. "</h1>",
        '<p class="author">' .. escape(_("by")) .. " " .. link(
            author and author[2] or work.author or _("Anonymous"),
            Bindings.pair("author", author and author.callback, author and author.hold_callback)
        ) .. "</p>",
    }
    local fandoms = tagList(work.fandoms, "Fandom", true)
    if fandoms ~= "" then out[#out + 1] = '<p class="fandom">' .. fandoms .. "</p>" end
    out[#out + 1] = "</td></tr></table>"
    if type(work.series) == "table" and #work.series > 0 and series then
        out[#out + 1] = '<p class="series">'
            .. link(series[2], Bindings.pair("series", series.callback, series.hold_callback))
            .. "</p>"
    end
    local completion = data.ao3_completion[1]
    local reported_status = (work.iswip or ""):lower()
    if reported_status == "complete" or reported_status == "completed" then
        completion = "complete"
    elseif reported_status == "work in progress" or reported_status == "in progress" then
        completion = "in_progress"
    end
    local status = completion == "complete" and _("Complete")
        or completion == "in_progress" and _("Work in Progress")
        or _("Unknown work status")
    out[#out + 1] = '<p class="work-facts"><b>'
        .. escape(require("ao3lib.core.format").integer(work.words or work.wordcount or "?"))
        .. "</b> "
        .. escape(_("words"))
        .. " &#183; <b>"
        .. escape(work.chapters or "?/?")
        .. "</b> "
        .. escape(_("chapters"))
        .. " &#183; "
        .. escape(work.language or _("Unknown language"))
        .. "</p>"
    local advisory = { '<span class="status">' .. escape(status) .. "</span>" }
    for __, field in ipairs({ "rating", "category", "warnings" }) do
        local value = text(work[field])
        if field == "warnings" and work.warnings_hidden then
            advisory[#advisory + 1] = link(_("Show warnings"), warning_row and warning_row.callback)
        elseif value ~= "" and value ~= "N/A" then
            local kind = field == "rating" and "Rating" or field == "category" and "Category" or "Warning"
            advisory[#advisory + 1] = tagList(work[field], kind, field == "category")
        end
    end
    if #advisory > 0 then out[#out + 1] = '<p class="advisory">' .. table.concat(advisory, " &#183; ") .. "</p>" end
    local summary = text(work.summary)
    if options and options.summary_html then
        -- EPUB descriptions contain HTML; online summaries are already plain
        -- text. Match the online paragraph layout without executing markup.
        summary = summary
            :gsub("<!%-%-.-%-%->", "")
            :gsub("<[bB][rR]%s*/?>", "\n")
            :gsub("</[pP]%s*>", "\n\n")
            :gsub("<[^>]*>", "")
            :match("^%s*(.-)%s*$")
    end
    local summary_body = paragraphs(summary)
    if options and options.summary_html then
        -- Preserve encoded characters after stripping tags and escaping text.
        summary_body = summary_body:gsub("&amp;([#%w]+);", function(entity)
            if
                ({ amp = true, lt = true, gt = true, quot = true, apos = true, nbsp = true })[entity]
                or entity:match("^#%d+$")
                or entity:match("^#[xX]%x+$")
            then
                return "&" .. entity .. ";"
            end
            return "&amp;" .. entity .. ";"
        end)
    end
    out[#out + 1] = '<div class="summary">' .. summary_body .. "</div>"
    local function tags(field, label, class)
        if field == "tags" and work.tags_hidden then
            out[#out + 1] = '<div class="tag-group '
                .. class
                .. '"><p><span class="tag-heading">'
                .. escape(label)
                .. "</span> "
                .. link(_("Show additional tags"), tag_row and tag_row.callback)
                .. "</p></div>"
            return
        end
        local value = field == "tags" and work.tag_names or work[field]
        local values = {}
        if type(value) == "table" then
            values = value
        elseif type(value) == "string" then
            for item in value:gmatch("[^,]+") do
                values[#values + 1] = item:match("^%s*(.-)%s*$")
            end
        end
        local chips = {}
        for __, item in ipairs(values) do
            item = tostring(item):gsub("%s+", " "):match("^%s*(.-)%s*$")
            if item ~= "" and item ~= "N/A" then
                local kind = field == "relationships" and "Relationship"
                    or field == "characters" and "Character"
                    or "Freeform"
                chips[#chips + 1] = '<span class="chip">' .. tagLink(kind, item) .. "</span>"
            end
        end
        if #chips > 0 then
            out[#out + 1] = '<div class="tag-group '
                .. class
                .. '"><p><span class="tag-heading">'
                .. escape(label)
                .. "</span> "
                .. table.concat(chips, "&#160;&#183; ")
                .. "</p></div>"
        end
    end
    tags("relationships", _("Relationships"), "relationships")
    tags("characters", _("Characters"), "characters")
    tags("tags", _("Additional tags"), "additional")
    out[#out + 1] = bookmarkHTML(work.bookmark)
    local stats = {}
    for __, field in ipairs({
        { "hits", _("Hits") },
        { "kudos", _("Kudos") },
        { "bookmarks", _("Bookmarks") },
        { "comments", _("Comments") },
    }) do
        local value = work[field[1]]
        if value ~= nil and tostring(value) ~= "" then
            local label = require("ao3lib.core.format").integer(value) .. " " .. field[2]
            local callback = options
                and options.stat_action
                and (field[1] == "comments" or field[1] == "bookmarks")
                and not require("ao3lib.core.format").isZero(value)
                and work.id
                and function()
                    options.stat_action(field[1], work)
                end
            stats[#stats + 1] = callback and "<b>" .. link(label, callback) .. "</b>"
                or "<b>" .. escape(require("ao3lib.core.format").integer(value)) .. "</b> " .. escape(field[2])
        end
    end
    local date = work.date or work.updated or work.published
    if #stats > 0 or date then
        out[#out + 1] = '<div class="footnote">'
            .. (#stats > 0 and "<p>" .. table.concat(stats, " &#183; ") .. "</p>" or "")
            .. (date and '<p class="date">' .. escape(date) .. "</p>" or "")
            .. "</div>"
    end
    return table.concat(out, "\n"), actions, holds
end

local function seriesStatus(value)
    if value == nil or value == "" then return nil end
    local normalized = tostring(value):lower():match("^%s*(.-)%s*$")
    if normalized == "yes" then return _("Complete") end
    if normalized == "no" then return _("In Progress") end
    return tostring(value)
end
function M.seriesRows(info, open_bookmarks)
    local rows = { { info.title or _("Series"), "" } }
    if type(info.fandoms) == "table" and #info.fandoms > 0 then
        rows[#rows + 1] = { _("Fandoms:"), table.concat(info.fandoms, ", ") }
    end
    for _, field in ipairs({
        { "author", _("Author:") },
        { "begun", _("Begun:") },
        { "updated", _("Updated:") },
        { "summary", _("Summary:") },
        { "notes", _("Notes:") },
        { "work_count", _("Works:") },
        { "words", _("Words:") },
    }) do
        local value = info[field[1]]
        if value and tostring(value) ~= "" then rows[#rows + 1] = { field[2], tostring(value) } end
    end
    local bookmark_count = info.bookmarks or info.bookmark_count
    if info.id and open_bookmarks then
        rows[#rows + 1] = {
            _("Bookmarks:"),
            tostring(bookmark_count or ""),
            callback = not require("ao3lib.core.format").isZero(bookmark_count) and open_bookmarks or nil,
        }
    end
    local status = seriesStatus(info.complete)
    if status then rows[#rows + 1] = { _("Status:"), status } end
    return rows
end
function M.seriesHTML(info, open_bookmarks, options)
    options = options or {}
    local link, actions, holds = actionLinks(false)
    local open, manage = options.open, options.hold
    if manage then
        open, manage = Bindings.pair("series", open, manage)
    end
    local out = { "<h1>" .. link(info.title or _("Series"), open, manage) .. "</h1>" }
    if info.author and info.author ~= "" then
        local tap, hold = options.author, options.author_hold
        local authors = info.authors
        if not authors and info.author_username then
            authors = {
                {
                    name = info.author,
                    username = info.author_username,
                    pseud = info.author_pseud or info.author_username,
                },
            }
        end
        if options.owner and authors and #authors > 0 then
            local function choose(manage)
                require("ao3lib.ui.user_actions").chooseAuthor(options.owner, authors, manage)
            end
            tap = function()
                choose(false)
            end
            hold = function()
                choose(true)
            end
        end
        out[#out + 1] = '<p class="author">'
            .. escape(_("by"))
            .. " "
            .. link(info.author, Bindings.pair("author", tap, hold))
            .. "</p>"
    end
    local function tagLinks(values, kind)
        local result = {}
        for _, name in ipairs(type(values) == "table" and values or {}) do
            if type(name) == "string" and name ~= "" then
                local callback = options.tag
                    and function()
                        options.tag(kind, name)
                    end
                result[#result + 1] = link(name, tagBindings(options.owner, name, callback))
            end
        end
        return table.concat(result, " &#183; ")
    end
    local fandoms = tagLinks(info.fandoms, "Fandom")
    if fandoms ~= "" then out[#out + 1] = '<p class="fandom">' .. fandoms .. "</p>" end
    if info.summary and info.summary ~= "" then
        out[#out + 1] = '<div class="summary">' .. paragraphs(info.summary) .. "</div>"
    end
    if info.notes and info.notes ~= "" then
        out[#out + 1] = '<div class="summary"><p><b>'
            .. escape(_("Notes"))
            .. "</b></p>"
            .. paragraphs(info.notes)
            .. "</div>"
    end
    for __, field in ipairs({
        { "warnings", "Warning", _("Warnings") },
        { "relationships", "Relationship", _("Relationships") },
        { "characters", "Character", _("Characters") },
        { "tags", options.tag_kind or "Freeform", options.tag_label or _("Additional tags") },
    }) do
        local kind = field[2]
        if field[1] == "tags" and options.generic_tags then kind = nil end
        local tags = tagLinks(info[field[1]], kind)
        if tags ~= "" then
            out[#out + 1] = '<div class="tag-group"><p><span class="tag-heading">'
                .. escape(field[3])
                .. "</span> "
                .. tags
                .. "</p></div>"
        end
    end
    local stats = {}
    local format = require("ao3lib.core.format").integer
    for _, field in ipairs({ { "work_count", _("works") }, { "words", _("words") } }) do
        if info[field[1]] and tostring(info[field[1]]) ~= "" then
            local value = escape(format(info[field[1]]))
            if field[1] == "work_count" and options.works then value = link(format(info[field[1]]), options.works) end
            stats[#stats + 1] = "<b>" .. value .. "</b> " .. escape(field[2])
        end
    end
    if info.id and open_bookmarks then
        local count = info.bookmarks or info.bookmark_count
        local label = count and (format(count) .. " " .. _("Bookmarks")) or _("Bookmarks")
        stats[#stats + 1] = "<b>"
            .. link(label, not require("ao3lib.core.format").isZero(count) and open_bookmarks or nil)
            .. "</b>"
    end
    for _, extra in ipairs(options.extra_stats or {}) do
        stats[#stats + 1] = escape(extra)
    end
    local status = options.status or seriesStatus(info.complete)
    if status then stats[#stats + 1] = escape(status) end
    local dates = {}
    if info.begun and info.begun ~= "" then dates[#dates + 1] = escape(_("Begun:")) .. " " .. escape(info.begun) end
    if info.updated and info.updated ~= "" then
        dates[#dates + 1] = escape(_("Updated:")) .. " " .. escape(info.updated)
    end
    if #stats > 0 or #dates > 0 then
        out[#out + 1] = '<div class="footnote">'
            .. (#stats > 0 and "<p>" .. table.concat(stats, " &#183; ") .. "</p>" or "")
            .. (#dates > 0 and "<p>" .. table.concat(dates, " &#183; ") .. "</p>" or "")
            .. "</div>"
    end
    return table.concat(out, "\n"), actions, holds
end

-- Conservative HTML/CSS supported by KOReader's MuPDF renderer: tables for
-- alignment, relative sizes for device scaling, no browser-only layout rules.
M.css = [[
@page { margin: 0; }
body { margin: 0; line-height: 1.22; color: #000; background-color: #fff; }
a, a:link, a:visited, a:active { color: #000; text-decoration: none; }
p { margin: .25em 0; }
h1 { font-size: 1.25em; font-weight: bold; line-height: 1.1; margin: 0 0 .12em; }
h1, h1 a, h1 a:link, h1 a:visited, h1 a:active { color: #000; }
.tag-group .tag-heading { font-size: .72em; font-weight: bold; color: #000; }
table.heading { width: 100%; border-spacing: 0; margin: 0 0 .3em; }
table.heading td { vertical-align: top; padding: 0; }
table.heading td.square { width: 4em; padding-right: .5em; }
table.heading td.heading-text { text-align: left; }
table.badges { border-spacing: .1em; width: 3.6em; }
table.badges td { width: 1.7em; height: 1.7em; }
table.badges img { width: 1.7em; height: 1.7em; }
.author { font-size: .95em; font-style: normal; margin: 0; }
.fandom { font-size: .82em; color: #111; margin: .2em 0 0; }
.series { font-size: .9em; font-style: normal; margin: .25em 0; }
.work-facts { font-size: .85em; margin: .35em 0 .2em; }
.advisory { font-size: .74em; color: #111; margin: .2em 0; }
.status { font-weight: bold; color: #000; }
.summary { margin: .55em 0; }
.summary p { margin: .4em 0; }
.tag-group { margin: .3em 0; }
.tag-group p { font-size: .85em; line-height: 1.4; }
.chip { background-color: #fff; padding: .03em .15em; }
.relationships .chip { font-style: normal; }
.bookmark-info { border-top: 1px solid #777; margin-top: .8em; padding-top: .35em; color: #000; }
.bookmark-heading { font-size: .85em; font-weight: bold; margin: 0 0 .1em; }
.bookmark-meta { font-size: .78em; margin: .15em 0; }
.bookmark-tags { font-size: .85em; line-height: 1.4; margin: .2em 0; }
.bookmark-tags .tag-heading { font-size: .85em; font-weight: bold; }
.bookmark-notes { margin: .35em 0 0; font-size: .9em; }
.bookmark-notes p { margin: .25em 0; }
.footnote { border-top: 1px solid #777; margin-top: 1.1em; padding-top: .4em; font-size: .72em; color: #111; }
.footnote b { color: #000; }
.date { font-style: normal; }
.hidden-work h1 { margin-bottom: .4em; }
.hidden-work .hidden-label { font-size: .85em; font-weight: bold; margin: .5em 0 .2em; }
.hidden-work .hidden-tag { margin: .2em 0; }
.hidden-work .hidden-action { border-top: 1px solid #777; margin-top: .8em; padding-top: .5em; }
.hidden-work .hidden-action a { font-weight: bold; }
]]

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
            local rows = M.seriesRows(context.series_info, open_bookmarks)
            local html, actions, holds = M.seriesHTML(context.series_info, open_bookmarks, {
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
        local rows = work and not match and context.rows(work) or {}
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
            html, actions, holds = M.html(work, rows, context)
        else
            html, actions = "<p>" .. escape(_("No works found.")) .. "</p>", {}
        end
        context.present(self, html, actions, rows, holds)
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
    local UI = require("ui/uimanager")
    local Device = require("device")
    local Screen = Device.screen
    local Geom = require("ui/geometry")
    local Frame = require("ui/widget/container/framecontainer")
    local Vertical = require("ui/widget/verticalgroup")
    local Center = require("ui/widget/container/centercontainer")
    local TitleBar = require("ui/widget/titlebar")
    local Button = require("ui/widget/button")
    local Horizontal = require("ui/widget/horizontalgroup")
    local T = require("ffi/util").template
    local Scroll = require("ui/widget/scrollhtmlwidget")
    local View = require("ui/widget/focusmanager"):extend({ covers_fullscreen = true, is_always_active = true })
    local width, height = Screen:getWidth(), Screen:getHeight()
    local padding = Screen:scaleBySize(12)
    local state
    if not context.tag_action and context.plugin then
        context.tag_action = function(kind, name)
            require("ao3lib.ui.tag_actions").show(context.plugin, kind, name)
        end
    end
    if not context.stat_action and context.plugin then
        context.stat_action = function(kind, work)
            if kind == "comments" then
                require("ao3lib.ui.comments").show(context.plugin, work)
            elseif kind == "bookmarks" then
                require("ao3lib.ui.work_bookmarks").show(context.plugin, work)
            end
        end
    end
    function View:onClose()
        UI:close(self)
        return true
    end
    function View:onCloseWidget()
        self._ao3_closed = true
        context.plugin.menu_stack[self] = nil
        if not self._replacing then
            state.closed = true
            require("ao3lib.ao3.favorite_cache").unwatch(state)
            require("ao3lib.ao3.mute_cache").unwatch(state)
        end
        UI:setDirty(nil, "ui")
    end
    function View:onShow()
        UI:setDirty(self, "ui")
        return true
    end
    function View:reload()
        state:render()
    end
    function View:onNextWork()
        if not self._ao3_closed then state:next() end
        return true
    end
    function View:onPreviousWork()
        if not self._ao3_closed then state:previous() end
        return true
    end
    function View:onSwipeWork(_, gesture)
        local direction = require("ui/bidi").flipDirectionIfMirroredUILayout(gesture.direction)
        if direction == "west" then return self:onNextWork() end
        if direction == "east" then return self:onPreviousWork() end
        return false
    end
    function View:init()
        self.key_events = self.key_events or {}
        self.key_events.Close = { { "Back" } }
        if Device:isTouchDevice() then
            self.ges_events = self.ges_events or {}
            self.ges_events.SwipeWork = {
                require("ui/gesturerange"):new({
                    ges = "swipe",
                    range = Geom:new({ x = 0, y = 0, w = width, h = height }),
                }),
            }
        end
        if Device:hasKeys() then
            self.key_events.NextWork = { { Device.input.group.PgFwd } }
            self.key_events.PreviousWork = { { Device.input.group.PgBack } }
        end
        local title = TitleBar:new({
            width = width,
            title = context.title or _("AO3 works"),
            left_icon = "ao3",
            left_icon_tap_callback = function()
                require("ao3lib.ui.navigation").menu(self)
            end,
            close_callback = function()
                self:onClose()
            end,
        })
        self.titlebar = title
        local view_options = context.list
            and Button:new({
                text = _("View options…"),
                width = width - 2 * padding,
                bordersize = 0,
                show_parent = self,
                callback = function()
                    context.list(self, state)
                end,
            })
        self.view_options_button = view_options
        local options_height = view_options and view_options:getSize().h or 0
        -- Match KeyValuePage's borderless first/previous/page/next/last bar.
        -- The full result count includes works not downloaded into the UI
        -- cache yet; a jump fetches only its AO3 result batch.
        local controls
        local total = not state.no_visible_works and state:pageCount() or 0
        controls, self.page_buttons = require("ao3lib.ui.rendered_pager").new(self, {
            width = width,
            total = total,
            label = total > 0 and T(_("Page %1 of %2"), state.index, total) or _("No items"),
            has_previous = total > 0 and state.index > 1,
            has_next = not state.no_visible_works
                and (
                    state.index < total
                    or (context.fetch ~= nil and not (state.pager and state.pager.total or state.total))
                ),
            has_last = state.index < total,
            first = function()
                state:goTo(1, false, 1)
            end,
            previous = function()
                state:previous()
            end,
            next = function()
                state:next()
            end,
            last = function()
                state:goTo(state:pageCount(), false, -1)
            end,
            go_to = function(index)
                state:goTo(index)
            end,
        })
        local scroll = Scroll:new({
            width = width - 2 * padding,
            height = math.max(1, height - title:getHeight() - options_height - controls:getSize().h - 2 * padding),
            html_body = self.html,
            css = M.css,
            html_resource_directory = require("ao3lib.ui.icons").file:match("^(.*[/\\])"),
            default_font_size = Screen:scaleBySize(M.baseTextSize()),
            dialog = self,
            html_link_tapped_callback = function(link)
                local id = tonumber((link.uri or ""):match("^ao3%-action:(%d+)$"))
                if id and self.actions[id] then self.actions[id]() end
            end,
        })
        self.work_scroll = scroll
        M.bindTitleHold(scroll, function(id)
            local hold = self.holds and self.holds[id]
            if hold then return hold() ~= false end
            return false
        end)
        -- Page keys belong to work navigation. Remove only the scroller's
        -- physical-key bindings; its touch/swipe scrolling remains intact.
        if scroll.key_events then
            scroll.key_events.ScrollDown = nil
            scroll.key_events.ScrollUp = nil
        end
        local content = Vertical:new({ title })
        if view_options then
            content[#content + 1] = Center:new({ dimen = Geom:new({ w = width, h = options_height }), view_options })
        end
        content[#content + 1] = Frame:new({ padding = padding, margin = 0, bordersize = 0, scroll })
        content[#content + 1] = Center:new({ dimen = Geom:new({ w = width, h = controls:getSize().h }), controls })
        self[1] = Frame:new({
            padding = 0,
            margin = 0,
            bordersize = 0,
            background = require("ffi/blitbuffer").COLOR_WHITE,
            dimen = Geom:new({ w = width, h = height }),
            content,
        })
        self.layout = view_options and { { view_options }, self.page_buttons } or { self.page_buttons }
    end
    context.rows = context.rows
        or function(work)
            return browser:generateTable({}, { work }, context.update, context.download)
        end
    local favorites = require("ao3lib.ao3.favorite_cache")
    context.is_favorite = context.is_favorite or favorites.contains
    context.network = require("ao3lib.ao3.network").run
    context.schedule = function(callback)
        UI:nextTick(callback)
    end
    context.present = function(_, html, actions, rows, holds)
        local previous = state.window
        local ratio = state._favorite_refresh
            and previous
            and previous.work_scroll
            and previous.work_scroll.getCurrentRatio
            and previous.work_scroll:getCurrentRatio()
        state._favorite_refresh = nil
        local window = View:new({ html = html, actions = actions, rows = rows, holds = holds })
        state.window = window
        browser.browse_window = window
        require("ao3lib.ui.navigation").bind(context.plugin, window, {
            replace = previous or context.replacing,
            identity = context.identity,
            resume = function(resumed)
                if context.resume then context.resume(resumed) end
                state:resumeBackgroundRefresh()
            end,
            back = context.on_back,
        })
        context.replacing = nil
        UI:show(window)
        if previous then
            previous._replacing = true
            UI:close(previous)
        end
        if ratio and window.work_scroll and window.work_scroll.scrollToRatio then
            window.work_scroll:scrollToRatio(ratio)
        end
    end
    state = M.new(context)
    state:render()
    favorites.watch(state, function(current)
        local window = current.window
        if current.closed or not window or window._ao3_closed then return end
        current:refreshWhenActive(true)
    end)
    favorites.ensure()
    require("ao3lib.ui.work_view_help").showIfNeeded()
    return state
end
return M
