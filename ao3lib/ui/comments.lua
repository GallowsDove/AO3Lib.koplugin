local T = require("ffi/util").template
local UI = require("ui/uimanager")
local Network = require("ao3lib.ao3.network")
local Info = require("ui/widget/infomessage")
local _ = require("gettext")
local M = {}
-- In-memory drafts survive closing/reopening a composer in this session.
local drafts = {}
local function errorMessage(result)
    UI:show(Info:new({ text = result.error or _("Could not load comments.") }))
end
-- Listings may only carry a chapter count. Share one lazy metadata lookup
-- between reading and composing without overwriting local progress records.
local function chaptersFor(work)
    if work.chapterData and #work.chapterData > 0 then return work.chapterData end
    return work.chapter_data or {}
end

local function validChapters(chapters)
    for _, chapter in ipairs(chapters) do
        if not tostring(chapter.id):match("^%d+$") then return false end
    end
    return #chapters > 0
end

local function withChapters(work, active, show)
    if not active() then return end
    local chapters = chaptersFor(work)
    local count = tonumber(tostring(work.chapters):match("^(%d+)"))
    if validChapters(chapters) and (chapters == work.chapterData or not count or #chapters >= count) then
        return show(chapters)
    end
    Network.run(function()
        if not active() then return end
        local result = require("ao3lib.ao3.client"):getWorkMetadata(work.id)
        if not active() then return end
        if not result.success then return errorMessage(result) end
        local fetched = chaptersFor(result.work_metadata)
        if not validChapters(fetched) then
            return errorMessage({ error = _("No chapter list is available for this work.") })
        end
        work.chapterData = fetched
        show(fetched)
    end)
end

function M.compose(owner, work, options)
    options = options or {}
    local key =
        table.concat({ tostring(work.id), tostring(options.chapter_id or ""), tostring(options.parent_id or "") }, ":")
    local dialog, busy, sent, dismissed, moved
    local function saveDraft()
        if not sent and not moved then drafts[key] = dialog:getInputText() end
    end
    local function chooseChapter()
        withChapters(work, function()
            return not dismissed and not busy
        end, function(chapters)
            local chooser
            local function selectChapter(id, name)
                local input = dialog:getInputText()
                local selected = require("ao3lib.core.table").shallowCopy(options)
                selected.chapter_id, selected.chapter_name, selected.initial_input = id, name, input
                moved = true
                drafts[key] = nil
                UI:close(chooser)
                UI:close(dialog)
                M.compose(owner, work, selected)
            end
            local buttons = {
                {
                    {
                        text = _("Latest posted chapter"),
                        callback = function()
                            selectChapter(nil, nil)
                        end,
                    },
                },
            }
            for i, chapter in ipairs(chapters) do
                local id, name = chapter.id, chapter.name or T(_("Chapter %1"), i)
                if id then
                    buttons[#buttons + 1] = {
                        {
                            text = name,
                            callback = function()
                                selectChapter(id, name)
                            end,
                        },
                    }
                end
            end
            buttons[#buttons + 1] = {
                {
                    text = _("Cancel"),
                    callback = function()
                        UI:close(chooser)
                    end,
                },
            }
            chooser = require("ui/widget/buttondialog"):new({ title = _("Post comment on"), buttons = buttons })
            UI:show(chooser)
        end)
    end
    local target = options.chapter_name or (options.chapter_id and _("Selected chapter")) or _("Latest posted chapter")
    dialog = require("ui/widget/inputdialog"):new({
        title = options.parent_id and T(_("Reply to %1"), options.author or _("comment")) or _("Write comment"),
        description = (work.title or "") .. (not options.parent_id and ("\n" .. T(_("Posting to: %1"), target)) or ""),
        input = options.initial_input or drafts[key] or "",
        input_type = "text",
        allow_newline = true,
        use_available_height = true,
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        dismissed = true
                        saveDraft()
                        UI:close(dialog)
                    end,
                },
                {
                    text = _("Post comment"),
                    callback = function()
                        if busy then return end
                        local content = dialog:getInputText()
                        if not content:find("%S") then
                            errorMessage({ error = _("Enter a comment first.") })
                            return
                        end
                        drafts[key] = content
                        busy = true
                        Network.run(function()
                            if dismissed then
                                busy = false
                                return
                            end
                            local ok, result = pcall(function()
                                return require("ao3lib.ao3.client"):commentOnWork(
                                    content,
                                    work.id,
                                    options.chapter_id,
                                    options.parent_id
                                )
                            end)
                            busy = false
                            if not ok then error(result, 0) end
                            if not result.success then
                                errorMessage(result)
                                return
                            end
                            sent = true
                            drafts[key] = nil
                            UI:close(dialog)
                            if options.on_post then options.on_post(result) end
                            UI:show(Info:new({ text = _("Comment posted. AO3 may hold it for moderation.") }))
                        end)
                    end,
                },
            },
            not options.parent_id and { { text = _("Chapter…"), callback = chooseChapter } } or nil,
        },
    })
    local closed = dialog.onCloseWidget
    dialog.onCloseWidget = function(self, ...)
        dismissed = true
        saveDraft()
        if closed then return closed(self, ...) end
    end
    UI:show(dialog)
    dialog:onShowKeyboard()
    return dialog
end
function M.show(owner, work, options)
    options = options or {}
    if Network.defer(function()
        M.show(owner, work, options)
    end) then return end
    -- Library rows carry progress summaries. Fetch chapter names and IDs
    -- only for the local work whose comments are being opened.
    if work.path and #(work.chapter_data or {}) == 0 then
        local saved = require("ao3lib.library.history").get(work.id)
        if saved and saved.path == work.path then work.chapter_data = saved.chapter_data end
    end
    owner = owner or { menu_stack = {} }
    local function chapterName(state)
        if not state.chapter then return end
        for i, c in ipairs(chaptersFor(work)) do
            if tostring(c.id) == tostring(state.chapter) then return c.name or T(_("Chapter %1"), i) end
        end
    end
    local function compose(state, comment)
        M.compose(owner, work, {
            chapter_id = state.chapter,
            chapter_name = chapterName(state),
            parent_id = comment and comment.id,
            author = comment and (comment.author or comment.heading),
            on_post = function()
                if not state.closed then state:refresh() end
            end,
        })
    end
    local function filterByChapter(state)
        withChapters(work, function()
            return not state.closed and not state.loading
        end, function(chapters)
            local rows = {}
            local function add(id, name)
                local selected = tostring(state.chapter) == tostring(id)
                rows[#rows + 1] = {
                    text = name,
                    mandatory = selected and "✓" or nil,
                    callback = function()
                        if not selected then state:load(1, id) end
                    end,
                }
            end
            add(nil, _("All chapters"))
            for i, chapter in ipairs(chapters) do
                add(chapter.id, chapter.name or T(_("Chapter %1"), i))
            end
            local menu = require("ui/widget/menu"):new(require("ao3lib.ui.widgets").menu({
                title = _("Select Chapter"),
                item_table = rows,
                onMenuSelect = function(self, item)
                    self:onClose()
                    item.callback()
                    return true
                end,
            }))
            UI:show(require("ao3lib.ui.navigation").bind(owner, menu))
        end)
    end
    local function more(state)
        local dialog
        local buttons = {}
        local comment = state:current()
        if comment and (comment.id or comment.thread_id) then
            buttons[#buttons + 1] = {
                {
                    text = _("View thread"),
                    callback = Network.wrap(function()
                        UI:close(dialog)
                        M.show(owner, work, { chapter_id = state.chapter, thread_id = comment.thread_id or comment.id })
                    end),
                },
            }
        end
        buttons[#buttons + 1] = {
            {
                text = _("Refresh"),
                callback = function()
                    UI:close(dialog)
                    state:refresh()
                end,
            },
        }
        local count = tonumber(tostring(work.chapters):match("^(%d+)"))
        if not options.thread_id and (count ~= 1 or #chaptersFor(work) > 1) then
            buttons[#buttons + 1] = {
                {
                    text = _("Select Chapter…"),
                    callback = function()
                        UI:close(dialog)
                        filterByChapter(state)
                    end,
                },
            }
        end
        buttons[#buttons + 1] = {
            {
                text = _("Cancel"),
                callback = function()
                    UI:close(dialog)
                end,
            },
        }
        dialog = require("ui/widget/buttondialog"):new({ title = _("Comments"), buttons = buttons })
        UI:show(dialog)
    end
    return require("ao3lib.ui.comment_view").show(owner, {
        title = options.thread_id and _("Comment thread") or T(_("Comments: %1"), work.title or tostring(work.id)),
        chapter_title = not options.thread_id and function(state)
            local name = chapterName(state)
            if name then return T(_("Comments: %1"), name) end
        end,
        chapter_id = options.chapter_id,
        network = Network.run,
        error = errorMessage,
        fetch = function(page, chapter)
            return require("ao3lib.ao3.client"):getComments(work.id, chapter, page, options.thread_id)
        end,
        compose = compose,
        more = more,
        author = function(comment)
            require("ao3lib.ui.bindings").userLink(owner, comment, "tap")
        end,
        link_hold = function(action)
            return action.kind == "author" and require("ao3lib.ui.bindings").userLink(owner, action.comment, "hold")
        end,
        thread = function(comment, state)
            M.show(owner, work, { chapter_id = state.chapter, thread_id = comment.thread_id })
        end,
    })
end
return M
