local _ = require("gettext")
local Markup = require("ao3lib.ui.work_markup")
local M = {}

-- HtmlBoxWidget exposes link hit-testing but has no held-link callback.
-- Bind only this widget instance, using its current page and coordinates.
function M.bindTitleHold(scroll, callback, link_prefix)
    local box = scroll.htmlbox_widget
    if not box then return end
    box.ges_events = require("ao3lib.core.table").shallowCopy(box.ges_events)
    box.ges_events.HoldAO3Title = {
        require("ui/gesturerange"):new({
            ges = "hold",
            range = function()
                return box.dimen
            end,
        }),
    }
    box.onHoldAO3Title = function(self, _, ges)
        local pos = self:getPosFromAbsPos(ges.pos)
        local link = pos and self:getLinkByPosition(pos)
        local id = link and tonumber((link.uri or ""):match("^" .. (link_prefix or "ao3%-action") .. ":(%d+)$"))
        if id then return callback(id) or false end
        return false
    end
end

function M.baseTextSize()
    local size = tonumber(require("ao3lib.core.config"):readSetting("work_view_font_size", 20)) or 20
    if size ~= size then size = 18 end
    return math.max(12, math.min(32, math.floor(size)))
end

function M.show(browser, context, newState)
    local UI = require("ui/uimanager")
    local Device = require("device")
    local Screen = Device.screen
    local Geom = require("ui/geometry")
    local Frame = require("ui/widget/container/framecontainer")
    local Vertical = require("ui/widget/verticalgroup")
    local Center = require("ui/widget/container/centercontainer")
    local TitleBar = require("ui/widget/titlebar")
    local Button = require("ui/widget/button")
    local Horizontal = require("ui/widget/horizontalgroup")
    local T = require("ffi/util").template
    local Scroll = require("ui/widget/scrollhtmlwidget")
    local View = require("ui/widget/focusmanager"):extend({ covers_fullscreen = true, is_always_active = true })
    local width, height = Screen:getWidth(), Screen:getHeight()
    local padding = Screen:scaleBySize(12)
    local state
    if not context.tag_action and context.plugin then
        context.tag_action = function(kind, name)
            require("ao3lib.ui.tag_actions").show(context.plugin, kind, name)
        end
    end
    if not context.stat_action and context.plugin then
        context.stat_action = function(kind, work)
            if kind == "comments" then
                require("ao3lib.ui.comments").show(context.plugin, work)
            elseif kind == "bookmarks" then
                require("ao3lib.ui.work_bookmarks").show(context.plugin, work)
            end
        end
    end
    function View:onClose()
        UI:close(self)
        return true
    end
    function View:onCloseWidget()
        self._ao3_closed = true
        context.plugin.menu_stack[self] = nil
        if not self._replacing then
            state.closed = true
            require("ao3lib.ao3.favorite_cache").unwatch(state)
            require("ao3lib.ao3.mute_cache").unwatch(state)
        end
        UI:setDirty(nil, "ui")
    end
    function View:onShow()
        UI:setDirty(self, "ui")
        return true
    end
    function View:reload()
        state:render()
    end
    function View:onNextWork()
        if not self._ao3_closed then state:next() end
        return true
    end
    function View:onPreviousWork()
        if not self._ao3_closed then state:previous() end
        return true
    end
    function View:onSwipeWork(_, gesture)
        local direction = require("ui/bidi").flipDirectionIfMirroredUILayout(gesture.direction)
        if direction == "west" then return self:onNextWork() end
        if direction == "east" then return self:onPreviousWork() end
        return false
    end
    function View:init()
        self.key_events = self.key_events or {}
        self.key_events.Close = { { "Back" } }
        if Device:isTouchDevice() then
            self.ges_events = self.ges_events or {}
            self.ges_events.SwipeWork = {
                require("ui/gesturerange"):new({
                    ges = "swipe",
                    range = Geom:new({ x = 0, y = 0, w = width, h = height }),
                }),
            }
        end
        if Device:hasKeys() then
            self.key_events.NextWork = { { Device.input.group.PgFwd } }
            self.key_events.PreviousWork = { { Device.input.group.PgBack } }
        end
        local title = TitleBar:new({
            width = width,
            title = context.title or _("AO3 works"),
            left_icon = "ao3",
            left_icon_tap_callback = function()
                require("ao3lib.ui.navigation").menu(self)
            end,
            close_callback = function()
                self:onClose()
            end,
        })
        self.titlebar = title
        local view_options = context.list
            and Button:new({
                text = _("View options…"),
                width = width - 2 * padding,
                bordersize = 0,
                show_parent = self,
                callback = function()
                    context.list(self, state)
                end,
            })
        self.view_options_button = view_options
        local options_height = view_options and view_options:getSize().h or 0
        -- Match KeyValuePage's borderless first/previous/page/next/last bar.
        -- The full result count includes works not downloaded into the UI
        -- cache yet; a jump fetches only its AO3 result batch.
        local controls
        local total = not state.no_visible_works and state:pageCount() or 0
        controls, self.page_buttons = require("ao3lib.ui.rendered_pager").new(self, {
            width = width,
            total = total,
            label = total > 0 and T(_("Page %1 of %2"), state.index, total) or _("No items"),
            has_previous = total > 0 and state.index > 1,
            has_next = not state.no_visible_works
                and (
                    state.index < total
                    or (context.fetch ~= nil and not (state.pager and state.pager.total or state.total))
                ),
            has_last = state.index < total,
            first = function()
                state:goTo(1, false, 1)
            end,
            previous = function()
                state:previous()
            end,
            next = function()
                state:next()
            end,
            last = function()
                state:goTo(state:pageCount(), false, -1)
            end,
            go_to = function(index)
                state:goTo(index)
            end,
        })
        local scroll = Scroll:new({
            width = width - 2 * padding,
            height = math.max(1, height - title:getHeight() - options_height - controls:getSize().h - 2 * padding),
            html_body = self.html,
            css = Markup.css,
            html_resource_directory = require("ao3lib.ui.icons").file:match("^(.*[/\\])"),
            default_font_size = Screen:scaleBySize(M.baseTextSize()),
            dialog = self,
            html_link_tapped_callback = function(link)
                local id = tonumber((link.uri or ""):match("^ao3%-action:(%d+)$"))
                if id and self.actions[id] then self.actions[id]() end
            end,
        })
        self.work_scroll = scroll
        M.bindTitleHold(scroll, function(id)
            local hold = self.holds and self.holds[id]
            if hold then return hold() ~= false end
            return false
        end)
        -- Page keys belong to work navigation. Remove only the scroller's
        -- physical-key bindings; its touch/swipe scrolling remains intact.
        if scroll.key_events then
            scroll.key_events.ScrollDown = nil
            scroll.key_events.ScrollUp = nil
        end
        local content = Vertical:new({ title })
        if view_options then
            content[#content + 1] = Center:new({ dimen = Geom:new({ w = width, h = options_height }), view_options })
        end
        content[#content + 1] = Frame:new({ padding = padding, margin = 0, bordersize = 0, scroll })
        content[#content + 1] = Center:new({ dimen = Geom:new({ w = width, h = controls:getSize().h }), controls })
        self[1] = Frame:new({
            padding = 0,
            margin = 0,
            bordersize = 0,
            background = require("ffi/blitbuffer").COLOR_WHITE,
            dimen = Geom:new({ w = width, h = height }),
            content,
        })
        self.layout = view_options and { { view_options }, self.page_buttons } or { self.page_buttons }
    end

    context.model = context.model
        or function(work)
            return require("ao3lib.ui.work_model").new(browser, work)
        end
    local favorites = require("ao3lib.ao3.favorite_cache")
    context.is_favorite = context.is_favorite or favorites.contains
    context.network = require("ao3lib.ao3.network").run
    context.schedule = function(callback)
        UI:nextTick(callback)
    end
    context.present = function(_, html, actions, rows, holds)
        local previous = state.window
        local ratio = (state._favorite_refresh or state._preserve_scroll)
            and previous
            and previous.work_scroll
            and previous.work_scroll.getCurrentRatio
            and previous.work_scroll:getCurrentRatio()
        state._favorite_refresh = nil
        state._preserve_scroll = nil
        local window = View:new({ html = html, actions = actions, rows = rows, holds = holds })
        state.window = window
        browser.browse_window = window
        require("ao3lib.ui.navigation").bind(context.plugin, window, {
            replace = previous or context.replacing,
            identity = context.identity,
            resume = function(resumed)
                if context.resume then context.resume(resumed) end
                state:resumeBackgroundRefresh()
            end,
            back = context.on_back,
        })
        context.replacing = nil
        UI:show(window)
        if previous then
            previous._replacing = true
            UI:close(previous)
        end
        if ratio and window.work_scroll and window.work_scroll.scrollToRatio then
            window.work_scroll:scrollToRatio(ratio)
        end
    end
    state = newState(context)
    state:render()
    favorites.watch(state, function(current)
        local window = current.window
        if current.closed or not window or window._ao3_closed then return end
        current:refreshWhenActive(true)
    end)
    favorites.ensure()
    require("ao3lib.ui.work_view_help").showIfNeeded()
    return state
end
return M
