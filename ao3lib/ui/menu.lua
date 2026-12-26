local Limit = require("ao3lib.ao3.rate_limit")
local Network = require("ao3lib.ao3.network")
local Widgets = require("ao3lib.ui.widgets")
local Menu = require("ui/widget/menu")
local _ = require("gettext")
local Config = require("ao3lib.core.config")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local FFIUtil = require("ffi/util")
local T = FFIUtil.template

local FanficMenuWidget = Menu:extend(Widgets.menu({
    fanfic = nil,
    is_popout = false,
    is_borderless = true,
    paths = nil,
    title = "AO3Lib",
    subtitle = "",
    lock_return = false,
}))

-- Refresh on navigation and once at expiry, without a ticking e-ink timer.
local function cancelExpiry(window)
    if window.limit_timer and UIManager.unschedule then UIManager:unschedule(window.limit_timer) end
    window.limit_timer = nil
end

function FanficMenuWidget:refreshLimit()
    if not self.root_items then return end
    local state = Limit.active()
    if not state and not self.limit_row then return end
    cancelExpiry(self)
    if self.limit_row then
        for i, item in ipairs(self.root_items) do
            if item == self.limit_row then
                table.remove(self.root_items, i)
                break
            end
        end
        self.limit_row = nil
    end
    if state then
        self.limit_row = {
            text = T(
                state.estimated and _("AO3 paused until about %1") or _("AO3 paused until %1"),
                os.date("%X", state.retry_at)
            ),
            callback = function()
                local current = Limit.active()
                if current then UIManager:show(InfoMessage:new({ text = Limit.message(current) })) end
                self:refreshLimit()
            end,
        }
        table.insert(self.root_items, self.limit_row)
        local function expire()
            if self.limit_timer == expire then self:refreshLimit() end
        end
        self.limit_timer = expire
        UIManager:scheduleIn(math.max(1, state.retry_at - os.time()), expire)
    end
    if self.item_table == self.root_items then
        self:updateItems()
        UIManager:setDirty(self, "ui")
    end
end

function FanficMenuWidget:onCloseWidget()
    cancelExpiry(self)
    self.root_items = nil
    if Menu.onCloseWidget then return Menu.onCloseWidget(self) end
end

-- Menu action on return-arrow tap (go to one-level upper catalog)
function FanficMenuWidget:onReturn()
    self.lock_return = false
    local path = self.paths[#self.paths]
    if path then
        if path.items == self.root_items then self:refreshLimit() end
        if path.onReturn then pcall(path.onReturn) end
        self:switchItemTable(path.title, path.items, -1, -1, path.subtitle or "")
        self.title = path.title
        self.subtitle = path.subtitle
        table.remove(self.paths, #self.paths)
        if path.page then
            self.page = path.page
            self:updateItems()
        end
        require("ao3lib.ui.navigation").update(self)
        return true
    end
    return false
end

function FanficMenuWidget:goDownInMenu(newTitle, newItems, newSubtitle)
    table.insert(self.paths, {
        title = self.title,
        items = self.item_table,
        subtitle = self.subtitle,
        page = self.page,
    })
    self:switchItemTable(newTitle, newItems, -1, -1, newSubtitle or "")
    self.title = newTitle
    self.subtitle = newSubtitle
    require("ao3lib.ui.navigation").update(self)
end

function FanficMenuWidget:updateMenuBack(backAmount, newTitle, newItems, newSubtitle)
    local currentBackMenu = self.paths[#self.paths]
    local index = #self.paths - (backAmount - 1)
    self.paths[index].title = newTitle or currentBackMenu.title
    self.paths[index].items = newItems or currentBackMenu.items
    self.paths[index].subtitle = newSubtitle or currentBackMenu.subtitle
end

function FanficMenuWidget:onClose()
    self.Fanfic.menu_stack[self] = nil
    return Menu.onClose(self)
end

local FanficMenu = {}

function FanficMenu:show(fanfic)
    self.fanfic = fanfic
    self.menuWidget = FanficMenuWidget:new({
        title = _("AO3Lib"),
        title_bar_left_icon = require("ao3lib.ui.icons").name,
        item_table = {
            {
                text = Widgets.submenu("\u{f002} " .. _("Search")),
                callback = function()
                    self:onSearchFanficMenu()
                end,
            },
            {
                text = "\u{2193} " .. _("Downloaded works"),
                callback = function()
                    self:onViewDownloadedFanfics()
                end,
            },
            {
                text = "\u{21bb} " .. _("Check for updates"),
                callback = function()
                    require("ao3lib.ui.update_review").show(self.fanfic)
                end,
            },
            {
                text = Widgets.submenu("\u{f007} " .. _("Account")),
                callback = function()
                    self:onAccountManagementMenu()
                end,
            },
            {
                text = Widgets.submenu("\u{2699} " .. _("Settings")),
                callback = function()
                    self:onOpenSettings()
                end,
            },
        },
        Fanfic = self.fanfic,
    })

    local window = self.menuWidget
    window.root_items = window.item_table
    window:refreshLimit()
    require("ao3lib.ui.navigation").bind(fanfic, window, {
        root = function()
            return #(window.paths or {}) == 0
        end,
        back = function()
            return window:onReturn()
        end,
        resume = function()
            window:refreshLimit()
            if not self.refreshBookmarkedUsers then return end
            local title = _("Bookmarked users")
            if window.title == title then
                window.item_table = self.refreshBookmarkedUsers()
                window:updateItems()
            end
            for __, path in ipairs(window.paths or {}) do
                if path.title == title then path.items = self.refreshBookmarkedUsers() end
            end
        end,
    })

    return self.menuWidget
end

function FanficMenu:refreshAccountManagementMenu()
    local menu_items = {
        {
            text = self.logged_in and T(_("Logged in as: %1"), self.username) or _("Not logged in"),
        },
    }

    if not self.logged_in then
        table.insert(menu_items, {
            text = Widgets.dialog(_("Log In")),
            callback = function()
                self:enterUserDetails()
            end,
        })
    else
        table.insert(menu_items, {
            text = _("View your AO3 profile"),
            callback = function()
                self.fanfic:showUserInfo(self.username, self.username, self.menuWidget)
            end,
        })
        table.insert(menu_items, {
            text = _("Log Out"),
            callback = Network.wrap(function()
                self.logged_in = not self.fanfic:logoutOfAO3()
                self.menuWidget.item_table = self:refreshAccountManagementMenu()
                self.menuWidget:updateItems()
            end),
        })
    end

    return menu_items
end

function FanficMenu:onAccountManagementMenu()
    if Network.defer(function()
        self:onAccountManagementMenu()
    end) then return end
    local success, logged_in, username = self.fanfic:checkLoggedIn()

    if success then
        self.logged_in, self.username = logged_in, username
        self.menuWidget:goDownInMenu(_("Account"), self:refreshAccountManagementMenu())
    end
end

function FanficMenu:enterUserDetails()
    Widgets.login({
        title = _("Enter login details:"),
        submit = function(username, password, remember)
            return self.fanfic:loginToAO3(username, password, remember)
        end,
        on_success = function(username)
            self.logged_in, self.username = true, username
            self.menuWidget.item_table = self:refreshAccountManagementMenu()
            self.menuWidget:updateItems()
        end,
    })
end

function FanficMenu:searchWorksRows()
    local CustomFilterMenu = require("ao3lib.ui.search_filters_menu")
    local widget = self.menuWidget
    local Saved = require("ao3lib.ui.saved_searches")
    local Icons = require("ao3lib.ui.filter_icons")
    local Bindings = require("ao3lib.ui.bindings")
    local function refresh()
        widget.item_table, widget.subtitle = self:searchWorksRows()
        if widget.title_bar then widget.title_bar:setSubTitle(widget.subtitle, true) end
        widget:updateItems()
    end
    local function bind()
        CustomFilterMenu.menuWidget = widget
        CustomFilterMenu.fanfic = self.fanfic
        CustomFilterMenu.refreshSearchRows = function()
            return self:searchWorksRows()
        end
    end
    bind()
    local rows = {
        {
            text = Widgets.submenu("\u{f002} " .. _("New search")),
            bold = true,
            callback = function()
                bind()
                CustomFilterMenu:createFilter()
            end,
        },
    }
    local entries = Saved.sorted(Saved.saved(Config))
    if #entries == 0 then return rows, "" end
    local hint, has_menu, has_open = Bindings.hint("filter")
    local management
    if not has_menu then
        management = {}
        rows[#rows + 1] = {
            text = Widgets.submenu(_("Manage saved searches")),
            callback = function()
                widget:goDownInMenu(_("Manage saved searches"), management)
            end,
        }
    end
    for __, entry in ipairs(entries) do
        local key, saved_filter, title = entry.key, entry.filter, entry.title
        local function run()
            bind()
            CustomFilterMenu:executeSearch(saved_filter.parameters or {})
        end
        local function edit()
            bind()
            CustomFilterMenu:editFilter(saved_filter, key)
        end
        local function rename()
            Saved.promptName(Config, {
                title = _("Rename search"),
                input = title,
                key = key,
                confirm_text = _("Rename"),
                submit = function(name, filters)
                    local search = filters[key]
                    if not search then return end
                    filters[key] = nil
                    search.title = name
                    filters[name] = search
                    Config:saveSetting("saved_filters", filters)
                    refresh()
                end,
            })
        end
        local function duplicate()
            CustomFilterMenu:saveFilter(saved_filter, refresh)
        end
        local function chooseIcon()
            Icons.chooseIcon(Config, key, refresh)
        end
        local function confirmDelete()
            Widgets.confirmDelete(T(_("Delete saved search '%1'?"), title), function()
                local filters = Saved.saved(Config)
                filters[key] = nil
                Config:saveSetting("saved_filters", filters)
                refresh()
            end)
        end
        local function manage()
            local options
            local function action(text, callback)
                return {
                    {
                        text = text,
                        callback = function()
                            UIManager:close(options)
                            if callback then callback() end
                        end,
                    },
                }
            end
            local buttons = {
                action(_("Edit"), edit),
                action(_("Rename…"), rename),
                action(_("Duplicate…"), duplicate),
                action(_("Choose icon…"), chooseIcon),
                action(_("Delete…"), confirmDelete),
                action(_("Cancel")),
            }
            if not has_open then table.insert(buttons, 1, action(_("Run search"), run)) end
            options = require("ui/widget/buttondialog"):new({ title = title, buttons = buttons })
            UIManager:show(options)
        end
        if management then
            management[#management + 1] = Icons.decorate({
                callback = function()
                    widget:onReturn()
                    manage()
                end,
            }, saved_filter, title)
        end
        local row =
            Icons.decorate({ callback = run, hold_callback = manage, edit_callback = edit }, saved_filter, title)
        rows[#rows + 1] = Bindings.row("filter", row)
    end
    return rows, hint
end

function FanficMenu:onSearchFanficMenu()
    local widget = self.menuWidget
    widget:goDownInMenu(_("Search"), {
        {
            text = Widgets.submenu(_("Search works")),
            callback = function()
                widget:goDownInMenu(_("Search works"), self:searchWorksRows())
            end,
        },
        {
            text = Widgets.dialog(_("Find work by ID")),
            callback = function()
                self:onShowFanficSearch()
            end,
        },
        {
            text = Widgets.submenu(_("Search users")),
            callback = function()
                self:onSelectUserSearch()
            end,
        },
        {
            text = _("Reading history"),
            callback = function()
                self:onSelectAccountHistory(false)
            end,
        },
        {
            text = _("Marked for later"),
            callback = function()
                self:onSelectAccountHistory(true)
            end,
        },
        {
            text = _("Subscriptions"),
            callback = Network.wrap(function()
                require("ao3lib.ui.subscriptions").show(self.fanfic)
            end),
        },
    })
end

function FanficMenu:onShowFanficSearch()
    require("ao3lib.ui.search"):show(function(fanficId)
        local result = require("ao3lib.ao3.client"):getWorkMetadata(fanficId)
        if not result.success then
            UIManager:show(InfoMessage:new({
                text = T(_("Error: failed to fetch work metadata: %1"), result.error or _("Unknown error")),
            }))
            return false
        end
        local work = result.work_metadata
        work.id = fanficId
        self.fanfic:onShowFanficBrowser({ work, total = 1 }, nil, _("AO3 work details"))
        return true
    end)
end

-- Reuse the last discovered library within this KOReader session. The EPUB
-- cache supplies the initial snapshot in a worker on a cold start.
function FanficMenu:onViewDownloadedFanfics()
    return require("ao3lib.ui.downloaded_works").show(self.fanfic)
end

function FanficMenu:onSelectUserSearch()
    local function refreshMenu()
        local rows = {
            {
                text = "\u{f002} " .. _("Search users…"),
                callback = function()
                    self:onSearchUser()
                end,
            },
        }
        for __, user in ipairs(require("ao3lib.users.bookmarks").list()) do
            rows[#rows + 1] = require("ao3lib.ui.user_actions").row(user, self, "★ " .. user.display, function()
                self.menuWidget.item_table = refreshMenu()
                self.menuWidget:updateItems()
            end)
        end
        return rows
    end
    self.refreshBookmarkedUsers = refreshMenu
    self.menuWidget:goDownInMenu(_("Bookmarked users"), refreshMenu())
end

function FanficMenu:onSearchUser()
    local search_dialog
    search_dialog = require("ui/widget/inputdialog"):new({
        title = _("Search users"),
        input = "",
        input_type = "text",
        buttons = {
            {
                {
                    text = _("Close"),
                    id = "close",
                    callback = function()
                        UIManager:close(search_dialog)
                    end,
                },
                {
                    text = _("Search"),
                    is_enter_default = true,
                    callback = Network.wrap(function()
                        local user_query = search_dialog:getInputText()
                        local success, users, next_page = self.fanfic:searchForUsers(user_query)
                        if not success then return end
                        UIManager:close(search_dialog)
                        local function generateMenuItems()
                            local menu_items = {}
                            for __, user in ipairs(users) do
                                local label = T(
                                    _("%1 (%2) | (%3 works) (%4 bookmarks)"),
                                    user.pseud,
                                    user.username,
                                    tostring(user.works_count),
                                    tostring(user.bookmarks_count)
                                )
                                menu_items[#menu_items + 1] = require("ao3lib.ui.user_actions").row(
                                    user,
                                    self,
                                    label,
                                    function()
                                        -- The bookmarked-users screen sits directly behind search results.
                                        local paths = self.menuWidget.paths
                                        if self.refreshBookmarkedUsers and paths then
                                            for __, path in ipairs(paths) do
                                                if path.title == _("Bookmarked users") then
                                                    path.items = self.refreshBookmarkedUsers()
                                                end
                                            end
                                        end
                                        self.menuWidget:updateItems()
                                    end
                                )
                            end
                            return menu_items
                        end
                        self.menuWidget:goDownInMenu(T(_('"%1" user search results'), user_query), generateMenuItems())
                    end),
                },
            },
        },
    })

    UIManager:show(search_dialog)
    search_dialog:onShowKeyboard()
end

function FanficMenu:onSelectAccountHistory(marked_for_later)
    if Network.defer(function()
        self:onSelectAccountHistory(marked_for_later)
    end) then return end
    Network.schedule(0, function()
        local success, ficResults, fetchNextPage = self.fanfic:getWorksFromAccountHistory(marked_for_later)
        if not success then return end

        self.fanfic:onShowFanficBrowser(
            ficResults,
            fetchNextPage,
            marked_for_later and _("Marked for later") or _("Reading history")
        )
    end)
end

function FanficMenu:onOpenSettings()
    return require("ao3lib.ui.settings").show(self, require("ao3lib.library.layout").validate)
end

return FanficMenu
