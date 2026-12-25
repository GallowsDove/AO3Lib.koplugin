local Network = require("ao3lib.ao3.network")
local ButtonDialog = require("ui/widget/buttondialog")
local UIManager = require("ui/uimanager")
local _ = require("gettext")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template

local FanficBrowser = {
    ui = nil,
    browse_window = nil,
    downloadFanficCallback = nil,
    showAuthorInfoCallback = nil,
}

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
    downloadFanficCallback,
    showAuthorInfoCallback,
    Fanfic,
    title,
    view_options
)
    self.ui = ui
    self.downloadFanficCallback = downloadFanficCallback
    self.showAuthorInfoCallback = showAuthorInfoCallback
    self.Fanfic = Fanfic
    view_options = view_options or {}
    -- Restore the browser callbacks when a nested author/series/work closes.
    local function resume(window)
        self.ui, self.Fanfic = ui, Fanfic
        self.downloadFanficCallback = downloadFanficCallback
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
