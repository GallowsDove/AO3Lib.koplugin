local T = require("ffi/util").template
local Network = require("ao3lib.ao3.network")
local Widgets = require("ao3lib.ui.widgets")
local UI = require("ui/uimanager")
local Info = require("ui/widget/infomessage")
local Buttons = require("ui/widget/buttondialog")
local _ = require("gettext")
local M = {}
-- Each retained list tracks the last successful load for its own filter.
local revisions = { All = 0, User = 0, Series = 0, Work = 0 }
function M.changed(kind)
    revisions.All = revisions.All + 1
    for filter in pairs(revisions) do
        if not kind or filter == kind then revisions[filter] = revisions.All end
    end
end

local function failure(result)
    if result.success then return false end
    UI:show(Info:new({ text = result.error or _("Could not update subscriptions.") }))
    return true
end
-- Keep the originating row in sync without adding UI references to saved metadata.
local sources = setmetatable({}, { __mode = "k" })
function M.link(subject, source)
    if subject == source then return end
    sources[subject] = source
    if subject.subscriptionID == nil then
        subject.subscriptionID = source.subscriptionID
    else
        source.subscriptionID = subject.subscriptionID
    end
end

function M.label(subject)
    if subject.subscriptionID == nil then return _("Manage subscription…") end
    return subject.subscriptionID and _("Unsubscribe") or _("Subscribe")
end

function M.manage(kind, subject, title, changed)
    if Network.defer(function()
        M.manage(kind, subject, title, changed)
    end) then return end
    local Client = require("ao3lib.ao3.client")
    local target = kind == "User" and subject.username or subject.id
    local state = Client:getSubscriptionTarget(kind, target)
    if failure(state) then return end
    local function remember(id)
        local value = id or false
        if subject.subscriptionID == value then return end
        subject.subscriptionID = value
        local source = sources[subject]
        if source then source.subscriptionID = value end
        if changed then changed() end
    end
    remember(state.subscription_id)
    return M.confirm(kind, state, title or tostring(target), remember)
end

function M.confirm(kind, state, title, remember)
    local Client = require("ao3lib.ao3.client")
    local unsubscribe = not not state.subscription_id
    return Widgets.confirmAction({
        title = T(unsubscribe and _("Unsubscribe from %1?") or _("Subscribe to %1?"), title),
        action = unsubscribe and _("Unsubscribe") or _("Subscribe"),
        wrap = Network.wrap,
        submit = function()
            local result =
                Client:setSubscription(kind, state.target_id, state.subscription_id, state.username, state.form_state)
            if not failure(result) then return result end
        end,
        done = function(result)
            M.changed(kind)
            if remember then remember(result.subscription_id) end
            UI:show(Info:new({ text = unsubscribe and _("Unsubscribed.") or _("Subscribed.") }))
        end,
    })
end
function M.openSeries(owner, id, title, count, known, options)
    local Nav = require("ao3lib.ui.navigation")
    local identity = Nav.key("series", id)
    if Nav.isCurrent(owner, identity) then return end
    if Network.defer(function()
        M.openSeries(owner, id, title, count, known, options)
    end) then return end
    local ok, works, next_page = owner:getWorksFromSeries(id)
    if ok and not Nav.isCurrent(owner, identity) then
        local info = works.series_info or { id = id, title = title }
        info.title = info.title or title
        if known then
            M.link(info, known)
            for _, field in ipairs({
                "author",
                "summary",
                "fandoms",
                "word_count",
                "work_count",
                "bookmark_count",
                "warnings",
                "relationships",
                "characters",
                "tags",
            }) do
                if info[field] == nil then info[field] = known[field] end
            end
            info.words = info.words or info.word_count
        end
        local total = tonumber((tostring(info.work_count or ""):gsub(",", "")))
        if total or count then works.total = total or count end
        owner:onShowFanficBrowser(
            works,
            next_page,
            title,
            { identity = identity, series_info = not (options and options.skip_overview) and info or nil }
        )
    end
end
function M.show(owner)
    if Network.defer(function()
        M.show(owner)
    end) then return end
    local Client = require("ao3lib.ao3.client")
    local page, kind = 1, nil
    local window, loaded_revision
    local load
    local function open(item)
        if item.kind == "User" then
            owner:showUserInfo(item.target, item.target, { subscriptionID = item.subscription_id })
        elseif item.kind == "Series" then
            M.openSeries(owner, item.target, item.title, nil, { subscriptionID = item.subscription_id })
        elseif item.kind == "Work" then
            local result = Client:getWorkMetadata(item.target)
            if not failure(result) then
                if result.work_metadata.subscriptionID == nil then
                    result.work_metadata.subscriptionID = item.subscription_id
                end
                owner:onShowFanficBrowser({ result.work_metadata, total = 1 }, nil, _("Subscribed work"))
            end
        end
    end
    local function unsubscribe(item)
        Widgets.confirmAction({
            title = T(_("Unsubscribe from %1?"), item.title),
            action = _("Unsubscribe"),
            wrap = Network.wrap,
            submit = function()
                return not failure(Client:deleteSubscription(item.subscription_id))
            end,
            done = function()
                M.changed(item.kind ~= "Unavailable" and item.kind or nil)
                load(page, kind)
            end,
        })
    end
    local function filter()
        local dialog
        local buttons = {}
        for __, entry in ipairs({
            { _("All"), false },
            { _("Works"), "Work" },
            { _("Series"), "Series" },
            {
                _("Authors"),
                "User",
            },
        }) do
            local label, value = entry[1], entry[2]
            buttons[#buttons + 1] = {
                {
                    text = label,
                    checked_func = function()
                        return (kind or false) == value
                    end,
                    no_refresh_checkmark = true,
                    callback = Network.wrap(function()
                        UI:close(dialog)
                        load(1, value or nil)
                    end),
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
        dialog = Buttons:new({ title = _("Subscription type"), buttons = buttons })
        UI:show(dialog)
    end
    load = function(requested, requested_kind)
        local revision = revisions[requested_kind or "All"]
        local result = Client:getSubscriptions(requested, requested_kind)
        if window and not window._ao3_navigation then return end
        if failure(result) then return end
        -- Keep the filter and visible position when returning from an item.
        local visible_page = window and requested == page and requested_kind == kind and window.page or 1
        -- Keep the current page intact when a refresh or page request fails.
        page, kind, loaded_revision = requested, requested_kind, revision
        local labels = { Work = _("Works"), Series = _("Series"), User = _("Authors") }
        local items = {
            { text = Widgets.dialog(T(_("Type: %1"), labels[kind] or _("All"))), callback = filter },
            {
                text = _("Refresh"),
                callback = Network.wrap(function()
                    load(page, kind)
                end),
            },
        }
        for __, item in ipairs(result.subscriptions) do
            local label = ({
                Work = _("Work"),
                Series = _("Series"),
                User = _("Author"),
                Unavailable = _("Unavailable"),
            })[item.kind]
            local function manage()
                unsubscribe(item)
            end
            items[#items + 1] = require("ao3lib.ui.bindings").row("subscription", {
                text = "[" .. label .. "] " .. item.title,
                hold_callback = manage,
                callback = item.target and Network.wrap(function()
                    open(item)
                end) or manage,
            })
        end
        if #result.subscriptions == 0 then
            items[#items + 1] = { text = _("No subscriptions on this page."), enabled = false }
        end
        if page > 1 then
            items[#items + 1] = {
                text = _("Previous page"),
                callback = Network.wrap(function()
                    load(page - 1, kind)
                end),
            }
        end
        if result.next_page then
            items[#items + 1] = {
                text = _("Next page"),
                callback = Network.wrap(function()
                    load(result.next_page, kind)
                end),
            }
        end
        if window then
            window.item_table = items
            window.page = visible_page
            window:updateItems()
        else
            window = require("ui/widget/menu"):new(Widgets.menu({
                title = _("Subscriptions"),
                item_table = items,
                onMenuSelect = function(_, item)
                    if item.callback then item.callback() end
                    return true
                end,
            }))
            require("ao3lib.ui.navigation").bind(owner, window, {
                resume = function()
                    if loaded_revision == revisions[kind or "All"] then return end
                    -- Navigation resumes the parent before closing its child.
                    -- Start after that close so background requests anchor to
                    -- the subscription list rather than the departing page.
                    UI:nextTick(Network.wrap(function()
                        local frames = owner._ao3_navigation or {}
                        if
                            loaded_revision ~= revisions[kind or "All"]
                            and window._ao3_navigation
                            and frames[#frames] == window._ao3_navigation
                        then
                            load(page, kind)
                        end
                    end))
                end,
            })
            UI:show(window)
        end
    end
    load(page, kind)
    return window
end
return M
