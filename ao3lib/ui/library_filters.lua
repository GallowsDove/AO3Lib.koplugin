-- Shared view options for local works and update review.
local T = require("ffi/util").template
local Scope = require("ao3lib.ui.update_scope")
local _ = require("gettext")
local M = {}
local reading_choices = {
    { "all", _("All reading states") },
    { "unread", _("Unread (including started)") },
    { "new", _("Not started") },
    { "reading", _("Currently reading") },
    { "read", _("Read") },
}
local completion_choices = {
    { "all", _("Any completion status") },
    { "complete", _("Complete") },
    { "ongoing", _("Work in Progress") },
    { "unknown", _("Unknown completion status") },
    { "incomplete", _("Incomplete only") },
}
local length_choices = {
    { "all", _("Any word count") },
    { "short", _("Under 10,000 words") },
    { "medium", _("10,000–49,999 words") },
    { "long", _("50,000–99,999 words") },
    { "epic", _("100,000+ words") },
}
local sort_choices = { { "title", _("Title") }, { "author", _("Author") }, { "recent", _("Recently read") } }
local function choiceLabel(choices, key)
    for _, choice in ipairs(choices) do
        if choice[1] == key then return choice[2] end
    end
    return choices[1][2]
end

function M.new(saved)
    saved = saved or {}
    local scope = type(saved.scope) == "table" and saved.scope or { kind = "library" }
    local completion = saved.completion or "all"
    if scope.incomplete_only then
        scope = { kind = scope.kind, value = scope.value }
        completion = "incomplete"
    end
    return {
        scope = scope,
        reading = saved.reading or "all",
        completion = completion,
        length = saved.length or "all",
        sort = saved.sort or "title",
    }
end

-- Keep derived counts out of work records passed to the update queue.
local summaries = setmetatable({}, { __mode = "k" })
function M.withProgress(source)
    local count = tonumber((source.chapters or ""):match("^(%d+)/"))
    local saved = require("ao3lib.library.history").getProgress(source.id, count)
    if not saved or (saved.path and saved.path ~= source.path) then return source end
    local work = require("ao3lib.core.table").shallowCopy(source)
    summaries[work] = saved
    work.read = saved.read
    work.last_accessed = saved.last_accessed
    return work
end

local function progress(work)
    local saved = summaries[work]
    if saved and saved.total then return saved.chapters_read == saved.total, saved.chapters_read, saved.total end
    local chapters = work.chapter_data or {}
    local count = tonumber((work.chapters or ""):match("^(%d+)/"))
    if #chapters > 0 then
        local read = 0
        for i = 1, count or #chapters do
            if chapters[i] and chapters[i].read then read = read + 1 end
        end
        local total = count or #chapters
        return read == total, read, total
    end
    return work.read == true, work.read and count or 0, count
end
function M.matches(work, view, need_progress)
    local filter, completion, length = view.reading, view.completion, view.length
    local finished, done, total
    if need_progress or filter ~= "all" then
        finished, done, total = progress(work)
    end
    local reading_match = filter == "all"
        or (filter == "read" and finished)
        or (filter == "unread" and not finished)
        or (filter == "new" and not finished and (done or 0) == 0)
        or (filter == "reading" and not finished and (done or 0) > 0)
    local completion_match = completion == "all"
    if not completion_match then
        local known = Scope.isComplete(work) and "complete"
            or ((work.chapters or ""):match("/%s*[%d%?]") or (work.iswip or ""):lower() == "in progress") and "ongoing"
            or "unknown"
        completion_match = completion == known or (completion == "incomplete" and known ~= "complete")
    end
    local words = length ~= "all" and tonumber((tostring(work.words or work.wordcount or ""):gsub(",", "")))
    local length_match = length == "all"
        or words
            and ((length == "short" and words < 10000) or (length == "medium" and words >= 10000 and words < 50000) or (length == "long" and words >= 50000 and words < 100000) or (length == "epic" and words >= 100000))
    return reading_match and completion_match and length_match, finished, done, total
end

function M.sort(ordered, sort, records)
    local titles, authors = {}, {}
    for _, item in ipairs(ordered) do
        local work = records and records[item] or item
        titles[item] = (work.title or ""):lower()
        if sort == "author" then authors[item] = (work.author or ""):lower() end
    end
    table.sort(ordered, function(a, b)
        local left, right = records and records[a] or a, records and records[b] or b
        if sort == "recent" and (left.last_accessed or "") ~= (right.last_accessed or "") then
            return (left.last_accessed or "") > (right.last_accessed or "")
        end
        if sort == "author" and authors[a] ~= authors[b] then return authors[a] < authors[b] end
        if titles[a] ~= titles[b] then return titles[a] < titles[b] end
        return tostring(left.id) < tostring(right.id)
    end)
end

function M.label(view)
    local active = { Scope.label(view.scope) }
    if view.reading ~= "all" then active[#active + 1] = choiceLabel(reading_choices, view.reading) end
    if view.completion ~= "all" then active[#active + 1] = choiceLabel(completion_choices, view.completion) end
    if view.length ~= "all" then active[#active + 1] = choiceLabel(length_choices, view.length) end
    return table.concat(active, " · ")
end

function M.show(view, options)
    if not options.enabled() then return end
    local UI = require("ui/uimanager")
    local Menu = require("ui/widget/menu")
    local ButtonDialog = require("ui/widget/buttondialog")
    local function change(key, value)
        if not options.enabled() then return end
        local next_view = key and M.new(view) or M.new()
        if key then next_view[key] = value end
        options.apply(next_view, key)
        M.show(next_view, options)
    end
    local function chooseScope()
        local chooser
        local function group(kind)
            UI:close(chooser)
            local entries = {}
            for _, work in ipairs(options.works()) do
                if M.matches(work, view) then entries[#entries + 1] = { work = work } end
            end
            local rows, picker = {}
            for __, entry in ipairs(Scope.groups(entries, kind)) do
                local name = entry.name
                rows[#rows + 1] = {
                    text = string.format("%s (%d)", name, entry.count),
                    callback = function()
                        UI:close(picker)
                        change("scope", { kind = kind, value = name })
                    end,
                }
            end
            picker = Menu:new(require("ao3lib.ui.widgets").menu({
                title = kind == "author" and _("Choose author") or _("Choose fandom"),
                item_table = rows,
                onMenuSelect = function(_, item)
                    if item.callback then item.callback() end
                    return true
                end,
            }))
            UI:show(require("ao3lib.ui.navigation").bind(options.plugin, picker))
        end
        chooser = ButtonDialog:new({
            title = _("Show downloaded works"),
            buttons = {
                {
                    {
                        text = _("Entire library"),
                        callback = function()
                            UI:close(chooser)
                            change("scope", { kind = "library" })
                        end,
                    },
                },
                {
                    {
                        text = _("One author…"),
                        callback = function()
                            group("author")
                        end,
                    },
                },
                {
                    {
                        text = _("One fandom…"),
                        callback = function()
                            group("fandom")
                        end,
                    },
                },
            },
        })
        UI:show(chooser)
    end
    local buttons = {}
    local dialog
    local function option(text, callback)
        buttons[#buttons + 1] = {
            {
                text = text,
                callback = function()
                    UI:close(dialog)
                    callback()
                end,
            },
        }
    end
    local function choice(key, label, title, choices)
        option(label .. choiceLabel(choices, view[key]), function()
            local picker
            local rows = {}
            for _, pair in ipairs(choices) do
                local value = pair[1]
                rows[#rows + 1] = {
                    {
                        text = pair[2],
                        checked_func = function()
                            return view[key] == value
                        end,
                        no_refresh_checkmark = true,
                        callback = function()
                            UI:close(picker)
                            change(key, value)
                        end,
                    },
                }
            end
            picker = ButtonDialog:new({ title = title, buttons = rows })
            UI:show(picker)
        end)
    end
    option(T(_("Scope: %1"), Scope.label(view.scope)), chooseScope)
    choice("reading", _("Reading: "), _("Reading status"), reading_choices)
    choice("completion", _("Completion: "), _("Completion status"), completion_choices)
    choice("length", _("Length: "), _("Word count"), length_choices)
    choice("sort", _("Sort: "), _("Sort downloaded works"), sort_choices)
    if options.review then option(_("Review updates for shown works"), options.review) end
    option(_("Reset view"), function()
        change()
    end)
    option(_("Done"), function() end)
    dialog = ButtonDialog:new({ title = options.title .. " · " .. _("View options"), buttons = buttons })
    UI:show(dialog)
end
return M
