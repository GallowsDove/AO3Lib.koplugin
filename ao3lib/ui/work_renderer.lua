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

function M.html(work, model, options)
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

    local title, author, series = model.title, model.author, model.series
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
            title and title.text or work.title,
            Bindings.pair("work", title and title.callback, title and title.hold_callback)
        ) .. "</h1>",
        '<p class="author">' .. escape(_("by")) .. " " .. link(
            author and author.text or work.author or _("Anonymous"),
            Bindings.pair("author", author and author.callback, author and author.hold_callback)
        ) .. "</p>",
    }
    local fandoms = tagList(work.fandoms, "Fandom", true)
    if fandoms ~= "" then out[#out + 1] = '<p class="fandom">' .. fandoms .. "</p>" end
    out[#out + 1] = "</td></tr></table>"
    if type(work.series) == "table" and #work.series > 0 and series then
        out[#out + 1] = '<p class="series">'
            .. link(series.text, Bindings.pair("series", series.callback, series.hold_callback))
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
            advisory[#advisory + 1] = link(_("Show warnings"), model.showWarnings)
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
                .. link(_("Show additional tags"), model.showTags)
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
    tags("tags", _("Additional Tags"), "additional")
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

function M.seriesStatus(value)
    if value == nil or value == "" then return nil end
    local normalized = tostring(value):lower():match("^%s*(.-)%s*$")
    if normalized == "yes" then return _("Complete") end
    if normalized == "no" then return _("In Progress") end
    return tostring(value)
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
        { "warnings", "Warning", _("Archive Warnings") },
        { "relationships", "Relationship", _("Relationships") },
        { "characters", "Character", _("Characters") },
        { "tags", options.tag_kind or "Freeform", options.tag_label or _("Additional Tags") },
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
    local status = options.status or M.seriesStatus(info.complete)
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

return M
