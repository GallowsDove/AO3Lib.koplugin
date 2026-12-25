local _ = require("gettext")
local escape = require("ao3lib.core.html").escape
local M = {}
local Bindings = require("ao3lib.ui.bindings")
local Markup = require("ao3lib.ui.work_markup")

-- Keep the original renderer API available to existing callers.
local SeriesRenderer = require("ao3lib.ui.series_renderer")
M.seriesHTML = SeriesRenderer.seriesHTML
M.seriesStatus = SeriesRenderer.seriesStatus
M.css = Markup.css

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
            lines[#lines + 1] = '<div class="bookmark-notes">' .. Markup.paragraphs(bookmark.notes) .. "</div>"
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
    local link, actions, holds = Markup.actionLinks(true)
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
        return star .. link(name, Markup.tagBindings(options and options.plugin, name, callback))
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
        local value = Markup.text(work[field])
        if field == "warnings" and work.warnings_hidden then
            advisory[#advisory + 1] = link(_("Show warnings"), model.showWarnings)
        elseif value ~= "" and value ~= "N/A" then
            local kind = field == "rating" and "Rating" or field == "category" and "Category" or "Warning"
            advisory[#advisory + 1] = tagList(work[field], kind, field == "category")
        end
    end
    if #advisory > 0 then out[#out + 1] = '<p class="advisory">' .. table.concat(advisory, " &#183; ") .. "</p>" end
    local summary = Markup.text(work.summary)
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
    local summary_body = Markup.paragraphs(summary)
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

return M
