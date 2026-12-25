local T = require("ffi/util").template
local _ = require("gettext")
local Network = require("ao3lib.ao3.network")
local UI = require("ui/uimanager")
local M = {}
function M.show(owner, user)
    if Network.defer(function()
        M.show(owner, user)
    end) then return end
    local SeriesRenderer = require("ao3lib.ui.series_renderer")
    local Markup = require("ao3lib.ui.work_markup")
    local function open(series)
        require("ao3lib.ui.subscriptions").openSeries(
            owner,
            series.id,
            series.title,
            series.work_count,
            series,
            { skip_overview = true }
        )
    end
    local function html(series)
        if not series then return "<p>" .. _("No series found.") .. "</p>", {} end
        local rendered, actions, holds = SeriesRenderer.seriesHTML(series, function()
            require("ao3lib.ui.work_bookmarks").show(owner, series, "series")
        end, {
            open = function()
                open(series)
            end,
            hold = function()
                require("ao3lib.ui.series_actions").show(owner, series)
            end,
            owner = owner,
            tag = function(kind, name)
                require("ao3lib.ui.tag_actions").show(owner, kind, name)
            end,
        })
        local links = {}
        for i, action in ipairs(actions) do
            links[i] = { tap = action, hold = holds[i] }
        end
        return rendered:gsub("ao3%-action:", "ao3-comment:"), links
    end
    return require("ao3lib.ui.comment_view").show(owner, {
        title = T(_("Series: %1"), user.pseud or user.username),
        network = Network.run,
        fetch = function(page)
            return require("ao3lib.ao3.client"):getUserSeries(user.username, user.pseud, page)
        end,
        error = function(result)
            UI:show(require("ui/widget/infomessage"):new({ text = result.error or _("Could not load series.") }))
        end,
        prepare = function(result)
            return result.series or {}
        end,
        enrich = function(series)
            local result = require("ao3lib.ao3.client"):getWorksFromSeries(series.id, 1)
            local details = result.success and result.works and result.works.series_info
            if details then
                for key, value in pairs(details) do
                    if value ~= nil then series[key] = value end
                end
            end
            series.words = series.words or series.word_count
            return result
        end,
        html = html,
        css = Markup.css,
        hide_actions = true,
        item_pages = true,
    })
end
return M
