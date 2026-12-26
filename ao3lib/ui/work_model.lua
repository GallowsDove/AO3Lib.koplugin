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

local WorkModel = {}

local function revealTags(browser, work, field, kind)
    return Network.wrap(function()
        local window = browser.browse_window
        local result = require("ao3lib.ao3.client"):getHiddenTags(work.id, kind)
        if not result.success then
            UIManager:show(InfoMessage:new({ text = result.error }))
            return
        end
        work[field] = result.tags
        work[field .. "_hidden"] = false
        if field == "tags" then work.tag_names = result.tags end
        if window and not window._ao3_closed and browser.browse_window == window then window:reload() end
    end)
end

local function titleAction(browser, work)
    local title = work.title
    if work.is_restricted then title = "🔒 " .. title end
    if DownloadedFanfics.checkIfStored(work.id) then title = "✓ " .. title end
    return {
        text = title,
        hold_callback = function()
            require("ao3lib.ui.work_account_actions").show(work, browser.Fanfic)
        end,
        callback = function()
            local downloadedFanfic = DownloadedFanfics.checkIfStored(work.id)
            if downloadedFanfic then
                require("ao3lib.ui.work_actions").show(browser.Fanfic, downloadedFanfic, {
                    hide_details = true, -- The browser already displays this work's details.
                    refresh = function()
                        if browser.browse_window and not browser.browse_window._ao3_closed then
                            browser.browse_window:reload()
                        end
                    end,
                })
            else
                if
                    Config:readSetting("show_adult_warning")
                    and (work.rating == "Explicit" or work.rating == "Mature" or work.rating == "Not Rated")
                then
                    browser:showAdultWarningDialog(work)
                else
                    browser:showDownloadDialog(work)
                end
            end
        end,
    }
end

local function authorAction(browser, work)
    local function authorActions()
        local authors = {}
        for name in tostring(work.author or ""):gmatch("[^,]+") do
            name = util.trim(name)
            if name ~= "" and name:lower() ~= "anonymous" then
                local account = name:match("%(([%w_%-]+)%)$")
                local pseud = account and util.trim(name:match("^(.-)%s*%(")) or name
                local index = #authors + 1
                authors[index] = { username = (work.author_accounts or {})[index] or account or pseud, pseud = pseud }
            end
        end
        local function show(user)
            require("ao3lib.ui.user_actions").show(user, browser.Fanfic)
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

    return {
        text = work.gifted_to and T(_("%1 (Gifted to: %2)"), work.author or _("Anonymous"), work.gifted_to)
            or work.author
            or _("Anonymous"),
        hold_callback = authorActions,
        callback = function()
            local authors = {}
            for author in tostring(work.author or ""):gmatch("([^,]+)") do
                author = util.trim(author)
                if author ~= "" then authors[#authors + 1] = author end
            end
            if #authors == 1 then
                browser.showAuthorInfoCallback(authors[1])
                return
            end

            local buttons = {}

            local dialog

            if work.author then
                for author in string.gmatch(work.author, "([^,]+)") do
                    table.insert(buttons, {
                        {
                            text = util.trim(author),
                            callback = function()
                                UIManager:close(dialog)
                                browser.showAuthorInfoCallback(util.trim(author))
                            end,
                        },
                    })
                end
            end

            if work.gifted_to then
                for giftee in string.gmatch(work.gifted_to, "([^,]+)") do
                    table.insert(buttons, {
                        {
                            text = T(_("%1 (Giftee)"), util.trim(giftee)),
                            callback = function()
                                UIManager:close(dialog)
                                browser.showAuthorInfoCallback(util.trim(giftee))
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
                    work.author or _("Anonymous")
                ),
                buttons = buttons,
            })
            UIManager:show(dialog)
        end,
    }
end

local function seriesAction(browser, work)
    local memberships, labels = {}, {}
    for __, series in ipairs(type(work.series) == "table" and work.series or {}) do
        if type(series) == "table" and type(series.title) == "string" and series.title ~= "" then
            memberships[#memberships + 1] = series
            labels[#labels + 1] = series.position and T("#%1 %2", series.position, series.title) or series.title
        end
    end
    if #memberships == 0 then return end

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

    local action = { text = table.concat(labels, "; ") }
    if #memberships > 1 or memberships[1].id then
        action.callback = function()
            chooseSeries(function(series)
                require("ao3lib.ui.subscriptions").openSeries(browser.Fanfic, series.id, series.title, nil, series)
            end)
        end
        action.hold_callback = function()
            chooseSeries(function(series)
                require("ao3lib.ui.series_actions").show(browser.Fanfic, series)
            end)
        end
    end

    return action
end

function WorkModel.normalize(work)
    return Fields.normalize(work, { "relationships", "characters", "tags", "fandoms", "warnings" }, true)
end

function WorkModel.new(browser, work)
    if work.is_deleted or work.is_unavailable then return {} end
    WorkModel.normalize(work)

    local model = {
        title = titleAction(browser, work),
        author = authorAction(browser, work),
        series = seriesAction(browser, work),
    }
    if work.warnings_hidden then model.showWarnings = revealTags(browser, work, "warnings", "warnings") end
    if work.tags_hidden then model.showTags = revealTags(browser, work, "tags", "freeforms") end
    return model
end

return WorkModel
