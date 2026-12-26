local H = dofile("tests/support/network.lua")
local Class = {}
function Class:extend(fields)
    return setmetatable(fields, { __index = self })
end
function Class:new(fields)
    fields = setmetatable(fields or {}, { __index = self })
    if fields.width then assert(fields.width > 0, "Widget width must be positive") end
    if fields.height then assert(fields.height > 0, "Widget height must be positive") end
    if fields.init then fields:init() end
    return fields
end
function Class:getSize()
    return { w = self.width or 240, h = self.height or 32 }
end
function Class:getHeight()
    return self:getSize().h
end
for _, name in ipairs({
    "ui/geometry",
    "ui/widget/container/framecontainer",
    "ui/widget/verticalgroup",
    "ui/widget/container/centercontainer",
    "ui/widget/titlebar",
    "ui/widget/focusmanager",
    "ui/widget/button",
    "ui/widget/horizontalgroup",
}) do
    package.loaded[name] = Class
end
package.loaded["ui/widget/horizontalspan"] = {
    new = function(_, fields)
        return fields
    end,
}
package.loaded["ui/gesturerange"] = Class
package.loaded["ui/bidi"] = {
    flipDirectionIfMirroredUILayout = function(direction)
        return direction
    end,
    mirroredUILayout = function()
        return false
    end,
}
local can_scroll_down, can_scroll_up = false, false
package.loaded["ui/widget/scrollhtmlwidget"] = {
    new = function(_, fields)
        assert(fields.width > 0 and fields.height > 0)
        fields.key_events = { ScrollDown = {}, ScrollUp = {} }
        fields.onScrollDown = function()
            return can_scroll_down
        end
        fields.onScrollUp = function()
            return can_scroll_up
        end
        return fields
    end,
}
package.loaded.device = {
    hasKeys = function()
        return true
    end,
    input = { group = { PgFwd = "PageForward", PgBack = "PageBack" } },
    screen = {
        getWidth = function()
            return 240
        end,
        getHeight = function()
            return 600
        end,
        scaleBySize = function(_, n)
            return n
        end,
    },
}
package.loaded["ffi/blitbuffer"] = { COLOR_WHITE = 0 }
local UI = require("ui/uimanager")
UI.setDirty = function() end
local keyboard
local Input = require("ui/widget/inputdialog")
function Input:onShowKeyboard()
    keyboard = self
end
function Input:onCloseKeyboard()
    assert(keyboard == self)
    keyboard = nil
end
local shown, closed
UI.show = function(_, w)
    if w.title == "Post comment on" then assert(not keyboard, "Keyboard must close before the picker opens") end
    shown = w
end
UI.close = function(_, w)
    if keyboard == w then keyboard = nil end
    closed = w
    if w.onCloseWidget then w:onCloseWidget() end
end
local Client = require("ao3lib.ao3.client")
local Comments = require("ao3lib.ui.comments")
local work = {
    id = "12",
    title = "A story",
    chapter_data = {
        { id = "34", name = "First chapter" },
        { id = "35", name = "Second chapter" },
    },
}
local requests, posts = {}, {}
local fail, post_fail = false, false
local comment_body = string.rep("Very long comment á 👀 ", 1000) .. "\n\n<script>literal markup</script>"
Client.getComments = function(_, work_id, chapter, page, thread)
    requests[#requests + 1] = { work = work_id, chapter = chapter, page = page, thread = thread }
    if fail then return { success = false, error = "Maintenance" } end
    local comments = page == 1
            and {
                {
                    id = "56",
                    heading = "Reader · Today",
                    author = "Reader",
                    username = "Reader",
                    pseud = "Reading",
                    date = "Sat 21 Nov 2026 09:22PM UTC",
                    text = comment_body,
                    can_reply = true,
                    depth = 0,
                },
                {
                    id = "60",
                    heading = "Reply author",
                    text = "Reply in the same conversation",
                    can_reply = true,
                    depth = 1,
                },
                { thread_id = "99", heading = "Continue this thread", depth = 2 },
                { id = "57", heading = "Deleted comment", text = "(Deleted)", can_reply = false, depth = 0 },
            }
        or { { id = "80", heading = "Another reader", text = "Second AO3 batch", can_reply = true } }
    return { success = true, comments = comments, next_page = page == 1 and 2 or nil, total_pages = 2 }
end
Client.commentOnWork = function(_, content, id, chapter, parent)
    posts[#posts + 1] = { text = content, id = id, chapter = chapter, parent = parent }
    return post_fail and { success = false, error = "Try later" } or { success = true, comment_id = "99" }
end
local profile
local owner = {
    menu_stack = {},
    showUserInfo = function(_, user, pseud)
        profile = { user, pseud }
    end,
}
local local_work = { id = work.id, title = work.title, path = "/book.epub", chapter_data = {} }
require("ao3lib.library.history").get = function(id)
    assert(id == work.id)
    return { path = local_work.path, chapter_data = work.chapter_data }
end
local state = Comments.show(owner, local_work)
assert(state.window:onConsumeReaderTouch())
local blocked = state.window.ges_events.ConsumeReaderTouch
assert(blocked[1].ges == "tap" and blocked[2].ges == "hold" and blocked[3].ges == "hold_release")
assert(state.window.ges_events.SwipeReader[1].ges == "swipe")
assert(state.window:onSwipeReader(nil, { direction = "west" }) and state.index == 2)
assert(state.window:onSwipeReader(nil, { direction = "east" }) and state.index == 1)
assert(not state.window:onSwipeReader(nil, { direction = "north" }))
assert(state.window.page_buttons[1].icon == "chevron.first" and state.window.page_buttons[5].icon == "chevron.last")
assert(#requests == 1 and state:current().id == "56")
assert(state.window.scroll.html_body:find("Very long comment", 1, true))
assert(not state.window.scroll.html_body:find("(Deleted)", 1, true), "Only one thread may render at a time")
assert(
    state.window.scroll.html_body:find("&lt;script&gt;", 1, true)
        and not state.window.scroll.html_body:find("<script>", 1, true)
)
assert(state.window.page_buttons[3].text == "Thread 1/2 · Page 1")
assert(state.window.scroll.html_body:find("Reply in the same conversation", 1, true))
assert(state.window.scroll.html_body:find("21 Nov 2026 · 21:22 UTC", 1, true))
state.window.scroll.html_link_tapped_callback({ uri = "ao3-comment:1" })
assert(profile[1] == "Reader" and profile[2] == "Reading")
-- Replies within a thread retain their own reply targets.
state.window.scroll.html_link_tapped_callback({ uri = "ao3-comment:3" })
shown.input = "Nested reply"
shown.buttons[1][2].callback()
assert(posts[#posts].parent == "60")
local fetched = #requests
assert(not state.window.scroll.key_events.ScrollDown and state.window.key_events.NextComment)
can_scroll_down = true
state.window:onNextComment()
assert(state.index == 1)
can_scroll_down = false
state.window:onNextComment()
assert(state.index == 2 and #requests == fetched)
assert(
    state.window.scroll.html_body:find("(Deleted)", 1, true)
        and not state.window.scroll.html_body:find(">Reply<", 1, true)
)
state.window.page_buttons[4].callback()
assert(state.page == 2 and state.index == 1 and #requests == fetched + 1)
assert(state.window.scroll.html_body:find("Second AO3 batch", 1, true))
state.window.page_buttons[2].callback()
assert(state.page == 1 and state.index == 2 and #requests == fetched + 1)
state:next()
assert(state.page == 2 and #requests == fetched + 1, "Revisiting a fetched batch must use its cache")
state:previous()
state:previous()
assert(state:current().id == "56")
-- Reply directly from the reading page, retaining text on failure.
state.window.scroll.html_link_tapped_callback({ uri = "ao3-comment:2" })
local composer = shown
assert(not composer.buttons[2], "Replies stay attached to the original comment")
composer.input = "A reply"
post_fail = true
composer.buttons[1][2].callback()
assert(
    posts[#posts].parent == "56" and composer.input == "A reply" and shown.text == "Try later" and closed ~= composer
)
post_fail = false
composer.buttons[1][2].callback()
assert(state:current().id == "56" and not state.closed)
-- Only inline continuations open a nested thread.
local parent = state.window
parent.scroll.html_link_tapped_callback({ uri = "ao3-comment:4" })
assert(requests[#requests].thread == "99")
assert(#shown.action_buttons == 2 and shown.action_buttons[2].text == "Refresh")
shown:onCloseWithKey()
assert(not state.closed and state.window == parent and #owner._ao3_navigation == 1)
-- Failed refreshes keep the displayed comment. Chapter selection resets
-- pagination only after a successful fetch.
local previous = state.window
fail = true
state.window.action_buttons[3].callback()
assert(state.window == previous and shown.text == "Maintenance")
local function picker(reader)
    local buttons = reader.window.action_buttons
    assert(#buttons == 3 and buttons[1].text == "Write comment")
    assert(buttons[2].text == "Select Chapter" and buttons[3].text == "Refresh")
    buttons[2].callback()
    assert(shown.title == "Select Chapter")
    return shown
end
local before_filter = #requests
local menu = picker(state)
assert(#requests == before_filter and menu.item_table[1].mandatory == "✓")
menu:onMenuSelect(menu.item_table[2])
assert(state.window == previous and not state.chapter and shown.text == "Maintenance")
fail = false
menu = picker(state)
menu:onMenuSelect(menu.item_table[2])
assert(#requests == before_filter + 2 and requests[#requests].chapter == "34")
assert(state.window.titlebar.title == "Comments: First chapter")
menu = picker(state)
assert(menu.item_table[2].mandatory == "✓")
menu:onMenuSelect(menu.item_table[2])
assert(#requests == before_filter + 2, "Reselecting the current chapter must not fetch")
assert(state.chapter == "34" and state.page == 1 and state.index == 1)
state.window.action_buttons[1].callback()
composer = shown
assert(composer.description:find("Posting to: First chapter", 1, true))
composer.input = "Chapter comment"
composer.buttons[2][1].callback()
assert(shown.title == "Post comment on" and not keyboard and shown.item_table[2].mandatory == "✓")
shown:onCloseWithKey()
table.remove(H.tasks, 1)()
assert(keyboard == composer and composer.input == "Chapter comment")
composer.buttons[2][1].callback()
shown:onMenuSelect(shown.item_table[3])
assert(keyboard == shown and #H.tasks == 0)
composer = shown
assert(composer.input == "Chapter comment" and composer.description:find("Posting to: Second chapter", 1, true))
composer.buttons[1][2].callback()
assert(posts[#posts].chapter == "35" and not posts[#posts].parent)
-- Closing preserves drafts, whitespace never submits, and cancelling while
-- Wi-Fi is pending cannot later submit a hidden composer.
composer = Comments.compose(owner, work)
composer.input = "Unsaved draft"
composer.buttons[1][1].callback()
composer = Comments.compose(owner, work)
assert(composer.input == "Unsaved draft")
local count = #posts
composer.input = "  "
composer.buttons[1][2].callback()
assert(#posts == count)
local Network = require("ao3lib.ao3.network")
local run = Network.run
local pending
Network.run = function(fn)
    assert(not pending)
    pending = fn
end
composer.input = "Deferred"
composer.buttons[1][2].callback()
composer.buttons[1][2].callback()
composer.buttons[1][1].callback()
pending()
pending = nil
assert(#posts == count)
Network.run = run
-- Browsing results may lack chapter metadata. Fetch it only when the
-- composer asks for chapter selection, while retaining the typed draft.
local metadata_fetches = 0
Client.getWorkMetadata = function(_, id)
    assert(id == "12")
    metadata_fetches = metadata_fetches + 1
    return {
        success = true,
        work_metadata = {
            chapterData = { work.chapter_data[1], work.chapter_data[2], { id = "36", name = "Third chapter" } },
        },
    }
end
composer = Comments.compose(nil, { id = "12", title = "A story" })
assert(composer.description:find("Posting to: Latest posted chapter", 1, true))
composer.input = "Pick a chapter"
composer.buttons[2][1].callback()
assert(metadata_fetches == 1 and #shown.item_table == 4, "Metadata chapterData must populate all three chapter choices")
shown:onMenuSelect(shown.item_table[2])
composer = shown
assert(composer.input == "Pick a chapter" and composer.description:find("First chapter", 1, true))
composer.buttons[1][1].callback()
local online = Comments.show(owner, { id = "12", title = "A story", chapters = "3/?" })
assert(metadata_fetches == 1)
menu = picker(online)
assert(metadata_fetches == 2 and #menu.item_table == 4)
menu:onMenuSelect(menu.item_table[4])
assert(online.chapter == "36" and requests[#requests].page == 1)
menu = picker(online)
menu:onMenuSelect(menu.item_table[1])
assert(not online.chapter and metadata_fetches == 2 and not requests[#requests].chapter)
online.window:onCloseWithKey()
local single = Comments.show(owner, { id = "12", title = "One shot", chapters = "1/1" })
assert(#single.window.action_buttons == 2 and single.window.action_buttons[2].text == "Refresh")
single.window:onCloseWithKey()
-- Once Back closes the reader, late navigation cannot fetch or display data.
state.window.page_buttons[3].hold_input.callback("2")
assert(state.page == 2)
state.window.page_buttons[1].callback()
assert(state.page == 1)
state.window:onCloseWithKey()
local before = #requests
state:next()
state:refresh()
assert(#requests == before and state.closed)
print(
    "PASS: rendered comment threads; long text; narrow widths; lazy batches/cache; hardware scrolling; threads/Back; chapter scope; failures; composer drafts and cancellation"
)
