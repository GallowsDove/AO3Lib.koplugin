local _ = require("gettext")
local escape = require("ao3lib.core.html").escape
local M = {}
local Bindings = require("ao3lib.ui.bindings")
local Markup = require("ao3lib.ui.work_markup")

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
    local link, actions, holds = Markup.actionLinks(false)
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
                result[#result + 1] = link(name, Markup.tagBindings(options.owner, name, callback))
            end
        end
        return table.concat(result, " &#183; ")
    end
    local fandoms = tagLinks(info.fandoms, "Fandom")
    if fandoms ~= "" then out[#out + 1] = '<p class="fandom">' .. fandoms .. "</p>" end
    if info.summary and info.summary ~= "" then
        out[#out + 1] = '<div class="summary">' .. Markup.paragraphs(info.summary) .. "</div>"
    end
    if info.notes and info.notes ~= "" then
        out[#out + 1] = '<div class="summary"><p><b>'
            .. escape(_("Notes"))
            .. "</b></p>"
            .. Markup.paragraphs(info.notes)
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

return M
