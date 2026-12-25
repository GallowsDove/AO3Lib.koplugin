local Fields = require("ao3lib.library.fields")
local Network = require("ao3lib.ao3.network")
local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local DownloadedFanfics = require("ao3lib.library.history")
local InfoMessage = require("ui/widget/infomessage")
local Config = require("ao3lib.core.config")
local _ = require("gettext")
local util = require("util")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template

local FanficBrowser = {
    ui = nil,
    browse_window = nil,
    updateFanficCallback = nil,
    downloadFanficCallback = nil,
    showAuthorInfoCallback = nil,
}

function FanficBrowser:generateTable(kv_pairs, ficResults, updateFanficCallback, downloadFanficCallback)
    local function bookmarkText(b)
        if not b then return "" end
        local lines = {}
        if b.bookmarker and b.bookmarker ~= "" then lines[#lines + 1] = T(_("Bookmarked by: %1"), b.bookmarker) end
        if b.date and b.date ~= "" then lines[#lines + 1] = T(_("Bookmarked: %1"), b.date) end
        local status = { private = _("Private"), rec = _("Recommendation"), hidden = _("Hidden by AO3") }
        if status[b.status] then lines[#lines + 1] = status[b.status] end
        if b.tags and #b.tags > 0 then lines[#lines + 1] = T(_("Bookmark tags: %1"), table.concat(b.tags, " · ")) end
        if b.collections and #b.collections > 0 then
            lines[#lines + 1] = T(_("Bookmark collections: %1"), table.concat(b.collections, " · "))
        end
        if b.notes and b.notes ~= "" then lines[#lines + 1] = T(_("Bookmark notes: %1"), b.notes) end
        return table.concat(lines, "\n")
    end
    -- Helper function to check if a fanfic is already downloaded
    local function isDownloaded(fanficId)
        return DownloadedFanfics.checkIfStored(fanficId)
    end

    -- Populate the initial list of fanfics
    for __, v in pairs(ficResults) do
        if __ == "total" then goto continue end

        if v.is_deleted or v.is_unavailable then
            table.insert(
                kv_pairs,
                { v.is_unavailable and _("Unavailable work") or _("DELETED WORK"), "", separator = true }
            )
            local details = bookmarkText(v.bookmark)
            if details ~= "" then
                table.insert(kv_pairs, {
                    _("Bookmark:"),
                    details,
                    callback = function()
                        UIManager:show(require("ui/widget/textviewer"):new({ title = _("Bookmark"), text = details }))
                    end,
                })
            end
            for i = 1, details ~= "" and 12 or 13 do
                table.insert(kv_pairs, { "", "" })
            end
            table.insert(kv_pairs, { "", "", separator = true })
            goto continue
        end
        Fields.normalize(v, { "relationships", "characters", "tags", "fandoms", "warnings" }, true)

        -- Check if the fanfic is already downloaded
        local downloadedFanfic = isDownloaded(v.id)
        local title = v.title

        -- Add a lock symbol if the work is restricted
        if v.is_restricted then title = "🔒 " .. title end

        if downloadedFanfic then
            title = "✓ " .. title -- Append the download symbol to the title
        end

        -- Add the fanfic to the list with appropriate callback

        local title_item
        title_item = {
            title,
            "",
            hold_callback = function()
                require("ao3lib.ui.work_account_actions").show(v, self.Fanfic)
            end,
            callback = function()
                local downloadedFanfic = isDownloaded(v.id)
                if downloadedFanfic then
                    require("ao3lib.ui.work_actions").show(self.Fanfic, downloadedFanfic, {
                        hide_details = true, -- The browser already displays this work's details.
                        refresh = function()
                            if self.browse_window and not self.browse_window._ao3_closed then
                                self.browse_window:reload()
                            end
                        end,
                    })
                else
                    if
                        Config:readSetting("show_adult_warning")
                        and (v.rating == "Explicit" or v.rating == "Mature" or v.rating == "Not Rated")
                    then
                        self:showAdultWarningDialog(v)
                    else
                        self:showDownloadDialog(v)
                    end
                end
            end,
        }

        table.insert(kv_pairs, title_item)
        local function authorActions()
            local authors = {}
            for name in tostring(v.author or ""):gmatch("[^,]+") do
                name = util.trim(name)
                if name ~= "" and name:lower() ~= "anonymous" then
                    local account = name:match("%(([%w_%-]+)%)$")
                    local pseud = account and util.trim(name:match("^(.-)%s*%(")) or name
                    local index = #authors + 1
                    authors[index] = { username = (v.author_accounts or {})[index] or account or pseud, pseud = pseud }
                end
            end
            local function show(user)
                require("ao3lib.ui.user_actions").show(user, self.Fanfic)
            end
            if #authors == 1 then
                show(authors[1])
                return
            end
            if #authors == 0 then return end
            local dialog, buttons
            buttons = {}
            for __, user in ipairs(authors) do
                buttons[#buttons + 1] = {
                    {
                        text = user.pseud,
                        callback = function()
                            UIManager:close(dialog)
                            show(user)
                        end,
                    },
                }
            end
            buttons[#buttons + 1] = {
                {
                    text = _("Cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
            }
            dialog = ButtonDialog:new({ title = _("Choose author"), buttons = buttons })
            UIManager:show(dialog)
        end
        -- Add additional details about the fanfic
        table.insert(kv_pairs, {
            "     " .. _("Author:"),
            v.gifted_to and T(_("%1 (Gifted to: %2)"), v.author or _("Anonymous"), v.gifted_to) or v.author or _(
                "Anonymous"
            ),
            field = "author",
            hold_callback = authorActions,
            callback = function()
                local authors = {}
                for author in tostring(v.author or ""):gmatch("([^,]+)") do
                    author = util.trim(author)
                    if author ~= "" then authors[#authors + 1] = author end
                end
                if #authors == 1 then
                    self.showAuthorInfoCallback(authors[1])
                    return
                end

                local buttons = {}

                local dialog

                if v.author then
                    for author in string.gmatch(v.author, "([^,]+)") do
                        table.insert(buttons, {
                            {
                                text = util.trim(author),
                                callback = function()
                                    UIManager:close(dialog)
                                    self.showAuthorInfoCallback(util.trim(author))
                                end,
                            },
                        })
                    end
                end

                if v.gifted_to then
                    for giftee in string.gmatch(v.gifted_to, "([^,]+)") do
                        table.insert(buttons, {
                            {
                                text = T(_("%1 (Giftee)"), util.trim(giftee)),
                                callback = function()
                                    UIManager:close(dialog)
                                    self.showAuthorInfoCallback(util.trim(giftee))
                                end,
                            },
                        })
                    end
                end

                -- If no buttons were created, just return
                if #buttons == 0 then return end

                table.insert(buttons, {
                    {
                        text = _("Close"),
                        callback = function()
                            UIManager:close(dialog)
                        end,
                    },
                })

                dialog = ButtonDialog:new({

                    title = T(
                        #authors > 1 and _("Work authors: %1") or _("Work author: %1"),
                        v.author or _("Anonymous")
                    ),
                    buttons = buttons,
                })
                UIManager:show(dialog)
            end,
        })
        -- Each work occupies exactly 15 rows. Extra membership rows would
        -- split this work and shift every following work across page boundaries.
        local memberships, labels = {}, {}
        for __, series in ipairs(type(v.series) == "table" and v.series or {}) do
            if type(series) == "table" and type(series.title) == "string" and series.title ~= "" then
                memberships[#memberships + 1] = series
                labels[#labels + 1] = series.position and T("#%1 %2", series.position, series.title) or series.title
            end
        end
        if #memberships > 0 then
            local function chooseSeries(action)
                if #memberships == 1 then
                    local series = memberships[1]
                    if series.id then action(series) end
                    return
                end
                local dialog, buttons
                buttons = {}
                for i, series in ipairs(memberships) do
                    buttons[#buttons + 1] = {
                        {
                            text = labels[i],
                            enabled = series.id ~= nil,
                            callback = function()
                                UIManager:close(dialog)
                                action(series)
                            end,
                        },
                    }
                end
                buttons[#buttons + 1] = {
                    {
                        text = _("Close"),
                        callback = function()
                            UIManager:close(dialog)
                        end,
                    },
                }
                dialog = ButtonDialog:new({ title = _("Series"), buttons = buttons })
                UIManager:show(dialog)
            end
            local row = { field = "series", "     " .. _("Series:"), table.concat(labels, "; ") }
            if #memberships > 1 or memberships[1].id then
                row.callback = function()
                    chooseSeries(function(series)
                        require("ao3lib.ui.subscriptions").openSeries(self.Fanfic, series.id, series.title)
                    end)
                end
                row.hold_callback = function()
                    chooseSeries(function(series)
                        require("ao3lib.ui.series_actions").show(self.Fanfic, series)
                    end)
                end
            end
            table.insert(kv_pairs, row)
        else
            table.insert(kv_pairs, { "     " .. _("Series:"), _("None") })
        end
        local function tagCallback(items)
            if #items == 0 then return nil end
            local function open(item)
                require("ao3lib.ui.tag_actions").show(self.Fanfic, item.kind, item.name)
            end
            return function()
                if #items == 1 then
                    open(items[1])
                    return
                end
                local dialog, buttons = nil, {}
                for __, item in ipairs(items) do
                    buttons[#buttons + 1] = {
                        {
                            text = item.name,
                            callback = function()
                                UIManager:close(dialog)
                                open(item)
                            end,
                        },
                    }
                end
                dialog = ButtonDialog:new({ title = _("Select a tag"), buttons = buttons })
                UIManager:show(dialog)
            end
        end
        local function tagItems(kind, values)
            local items = {}
            if type(values) == "string" then values = { values } end
            for __, value in ipairs(type(values) == "table" and values or {}) do
                if type(value) == "string" and value ~= "" and value ~= "N/A" then
                    items[#items + 1] = { kind = kind, name = value }
                end
            end
            return items
        end
        table.insert(
            kv_pairs,
            { "     " .. _("Rating:"), v.rating, callback = tagCallback(tagItems("Rating", v.rating)) }
        )
        table.insert(kv_pairs, {
            "     " .. _("Fandom:"),
            #v.fandoms > 0 and table.concat(v.fandoms, ", ") or _("No fandoms available"),
            callback = tagCallback(tagItems("Fandom", v.fandoms)),
        })
        table.insert(kv_pairs, { "     " .. _("Date:"), v.date or v.updated or v.published })
        local function tagRow(label, field, kind, empty)
            local hidden = v[field .. "_hidden"]
            local row = {
                "     " .. label,
                field = field,
                hidden and (kind == "warnings" and _("Show warnings") or _("Show additional tags"))
                    or (#v[field] > 0 and table.concat(v[field], ", ") or empty),
            }
            if hidden then
                row.callback = Network.wrap(function()
                    local window = self.browse_window
                    local result = require("ao3lib.ao3.client"):getHiddenTags(v.id, kind)
                    if not result.success then
                        UIManager:show(InfoMessage:new({ text = result.error }))
                        return
                    end
                    v[field] = result.tags
                    v[field .. "_hidden"] = false
                    if field == "tags" then v.tag_names = result.tags end
                    if window and not window._ao3_closed and self.browse_window == window then window:reload() end
                end)
            else
                row.callback = tagCallback(
                    tagItems(
                        field == "warnings" and "Warning" or "Freeform",
                        field == "tags" and (v.tag_names or v[field]) or v[field]
                    )
                )
            end
            return row
        end
        table.insert(kv_pairs, tagRow(_("Archive Warnings:"), "warnings", "warnings", _("No warnings available")))

        local relationship_items = tagItems("Relationship", v.relationships)
        if type(v.category) == "string" then
            for category in v.category:gmatch("[^,]+") do
                category = util.trim(category)
                if category ~= "" and category ~= "N/A" then
                    relationship_items[#relationship_items + 1] = { kind = "Category", name = category }
                end
            end
        end
        table.insert(kv_pairs, {
            "     " .. _("Relationships:"),
            "(" .. (v.category or _("Unknown")) .. ") " .. (#v.relationships > 0 and table.concat(
                v.relationships,
                ", "
            ) or _("No relationships available")),
            callback = tagCallback(relationship_items),
        })
        table.insert(kv_pairs, {
            "     " .. _("Characters:"),
            #v.characters > 0 and table.concat(v.characters, ", ") or _("No characters available"),
            callback = tagCallback(tagItems("Character", v.characters)),
        })
        table.insert(kv_pairs, tagRow(_("Additional Tags:"), "tags", "freeforms", _("No tags available")))

        local bookmark = bookmarkText(v.bookmark)
        table.insert(kv_pairs, {
            "     " .. _("Summary:"),
            (v.summary or "") .. (bookmark ~= "" and "\n\n" .. bookmark or ""),
            callback = bookmark ~= "" and function()
                UIManager:show(require("ui/widget/textviewer"):new({ title = _("Bookmark"), text = bookmark }))
            end or nil,
        })
        table.insert(kv_pairs, { "     " .. _("Language:"), v.language })
        table.insert(
            kv_pairs,
            { "     " .. _("Words:"), require("ao3lib.core.format").integer(v.words or v.wordcount) }
        )
        table.insert(kv_pairs, { "     " .. T(_("%1, Chapters:"), v.iswip or _("Unknown")), v.chapters })

        -- Combine comments, kudos, bookmarks, and hits into one line
        local stats = T(
            _("Hits: %1 | Kudos: %2 | Bookmarks: %3 | Comments: %4"),
            v.hits or "0",
            v.kudos or "0",
            v.bookmarks or "0",
            v.comments or "0"
        )
        local isZero = require("ao3lib.core.format").isZero
        local has_comments = not isZero(v.comments or "0")
        local has_bookmarks = not isZero(v.bookmarks or "0")
        table.insert(kv_pairs, {
            "     " .. _("Stats:"),
            stats,
            separator = true,
            callback = v.id and (has_comments or has_bookmarks) and function()
                local dialog
                dialog = ButtonDialog:new({
                    title = _("Stats"),
                    buttons = {
                        {
                            {
                                text = _("Comments"),
                                enabled = has_comments,
                                callback = function()
                                    UIManager:close(dialog)
                                    require("ao3lib.ui.comments").show(self.Fanfic, v)
                                end,
                            },
                            {
                                text = _("Bookmarks"),
                                enabled = has_bookmarks,
                                callback = function()
                                    UIManager:close(dialog)
                                    require("ao3lib.ui.work_bookmarks").show(self.Fanfic, v)
                                end,
                            },
                        },
                        {
                            {
                                text = _("Cancel"),
                                callback = function()
                                    UIManager:close(dialog)
                                end,
                            },
                        },
                    },
                })
                UIManager:show(dialog)
            end or nil,
        })
        ::continue::
    end

    return kv_pairs
end

function FanficBrowser:showDeleteDialog(fanfic)
    return require("ao3lib.ui.work_actions").delete(fanfic, {
        refresh = function()
            if self.browse_window and not self.browse_window._ao3_closed then self.browse_window:reload() end
        end,
    })
end

function FanficBrowser:showDownloadDialog(fanfic)
    if not fanfic.id then return end

    local confirmDialog
    confirmDialog = ButtonDialog:new({
        title = T(_("Would you like to download the work: %1 by %2?"), fanfic.title, fanfic.author or _("Anonymous")),
        buttons = {
            {
                {
                    text = _("No"),
                    callback = function()
                        UIManager:close(confirmDialog)
                    end,
                },
                {
                    text = _("Yes"),
                    callback = function()
                        Network.schedule(0, function()
                            local window = self.browse_window
                            self.downloadFanficCallback(fanfic.id, function()
                                if window and not window._ao3_closed and self.browse_window == window then
                                    window:reload()
                                end
                            end)
                        end)
                        UIManager:close(confirmDialog)
                    end,
                },
            },
        },
    })
    UIManager:show(confirmDialog)
end

function FanficBrowser:showAdultWarningDialog(fanfic)
    local warningDialog
    warningDialog = ButtonDialog:new({
        title = _(
            "This work could have adult content. If you continue, you have agreed that you are willing to see such content"
        ),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    callback = function()
                        UIManager:close(warningDialog)
                    end,
                },
                {
                    text = _("Continue"),
                    callback = function()
                        UIManager:close(warningDialog)
                        self:showDownloadDialog(fanfic)
                    end,
                },
            },
        },
    })
    UIManager:show(warningDialog)
end

function FanficBrowser:show(
    ui,
    ficResults,
    fetchNextPage,
    updateFanficCallback,
    downloadFanficCallback,
    showAuthorInfoCallback,
    Fanfic,
    title,
    view_options
)
    self.ui = ui
    self.updateFanficCallback = updateFanficCallback
    self.downloadFanficCallback = downloadFanficCallback
    self.showAuthorInfoCallback = showAuthorInfoCallback
    self.Fanfic = Fanfic
    view_options = view_options or {}
    -- Restore the browser callbacks when a nested author/series/work closes.
    local function resume(window)
        self.ui, self.Fanfic = ui, Fanfic
        self.updateFanficCallback, self.downloadFanficCallback = updateFanficCallback, downloadFanficCallback
        self.showAuthorInfoCallback, self.browse_window = showAuthorInfoCallback, window
    end
    local total_fic_count = ficResults.total
    local pager = require("ao3lib.ao3.work_paging").get(fetchNextPage)
    if pager then pager:setTotal(total_fic_count) end
    return require("ao3lib.ui.work_view").show(self, {
        ui = ui,
        works = ficResults,
        fetch = fetchNextPage,
        blacklist = view_options.blacklist ~= false,
        mutes = true,
        update = updateFanficCallback,
        download = downloadFanficCallback,
        author = showAuthorInfoCallback,
        plugin = Fanfic,
        title = title,
        index = view_options.index,
        identity = view_options.identity,
        summary_html = view_options.summary_html,
        series_info = view_options.series_info,
        collection_info = view_options.collection_info,
        replacing = view_options.replacing,
        resume = resume,
    })
end

return FanficBrowser
