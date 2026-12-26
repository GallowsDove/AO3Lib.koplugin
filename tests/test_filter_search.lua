dofile("tests/support/network.lua")
local UI = require("ui/uimanager")
local shown, requests = {}, {}
UI.show = function(_, widget)
    shown[#shown + 1] = widget
end
UI.close = function() end
local deferred, jobs = nil, {}
package.loaded["ao3lib.ao3.network"] = {
    wrap = function(fn)
        return fn
    end,
    defer = function(fn)
        if deferred == false then
            deferred = fn
            return true
        end
        return false
    end,
    schedule = function(_, fn)
        jobs[#jobs + 1] = fn
    end,
}
local settings = {
    saved_filters = {
        legacy = {
            title = "Legacy",
            parameters = {
                main_tag = "Fluff",
                additional_tags = { "Old" },
            },
        },
    },
}
local config = require("ao3lib.core.config")
local writes = 0
config.readSetting = function(_, key, default)
    return settings[key] or default
end
config.saveSetting = function(_, key, value)
    settings[key] = value
    writes = writes + 1
end
package.loaded["ao3lib.ui.search_filters_menu"] = nil
local translations = {}
package.loaded.gettext = function(text)
    return translations[text] or text
end
local Filter = require("ao3lib.ui.search_filters_menu")
local Menu = require("ao3lib.ui.menu")
local widget = { paths = {}, updateItems = function() end }
function widget:goDownInMenu(title, items, subtitle)
    self.paths[#self.paths + 1] = { title = self.title, items = self.item_table, subtitle = self.subtitle }
    self.title, self.item_table, self.subtitle = title, items, subtitle
end
function widget:onReturn()
    local previous = table.remove(self.paths)
    self.title, self.item_table, self.subtitle = previous.title, previous.items, previous.subtitle
end
local opened = 0
local browser_options
local fanfic = {
    executeSearch = function(_, params)
        requests[#requests + 1] = params
        return true, { total = 0 }
    end,
    onShowFanficBrowser = function(_, _, _, _, options)
        opened = opened + 1
        browser_options = options
    end,
}
Menu.menuWidget, Menu.fanfic = widget, fanfic
Menu:onSearchFanficMenu()
assert(widget.item_table[1].text == "Search works ▸")
for _, item in ipairs(widget.item_table) do
    assert(not item.text:find("Browse works by", 1, true) and item.text ~= "Search using Filter search")
end
widget.item_table[1].callback()
assert(widget.subtitle == "Tap: Run search · Long press: Search actions")
local new_search, filter_icon = "\u{f002} New search ▸", "\u{f0b0} "
assert(widget.title == "Search works" and widget.item_table[1].text == new_search and widget.item_table[1].bold)
assert(
    Filter.menuWidget == widget and Filter.fanfic == fanfic,
    "Opening saved filters must bind the editor even before starting a new search"
)
assert(
    #widget.item_table == 2 and widget.item_table[2].text == filter_icon .. "Legacy",
    "Saved searches should follow New search directly"
)
widget.item_table[1].callback()
local overview = widget.item_table
assert(not overview[1].mandatory_func() and not overview[2].mandatory_func() and not overview[3].mandatory_func())
assert(overview[4].mandatory_func() == "Date Updated ↓")
assert(widget.title == "New search" and widget.item_table[1].text == "Work Info ▸")
assert(widget.item_table[5].text == "\u{2193} Save search…" and widget.item_table[6].text == "\u{f002} Search")
for _, item in ipairs(widget.item_table) do
    assert(not item.text_func or not item.text_func():find("Within tag", 1, true))
end
assert(writes == 1 and settings.saved_filters.legacy.parameters.main_tag == nil)
assert(settings.saved_filters.legacy.parameters.additional_tags[2] == "Fluff")
Filter:workInfoSubmenu()
local title_row = widget.item_table[1]
assert(title_row.text_func() == "Title: Any…")
title_row.callback()
local title_dialog = shown[#shown]
assert(title_dialog.input == "")
title_dialog.input = "A & B"
title_dialog.buttons[1][2].callback()
assert(Filter.filter.work_title == "A & B" and title_row.text_func() == "Title: A & B…")
assert(overview[1].mandatory_func() == "Title: A & B")
title_row.callback()
assert(shown[#shown].input == "A & B")
shown[#shown].input = ""
shown[#shown].buttons[1][2].callback()
assert(Filter.filter.work_title == nil and not overview[1].mandatory_func())
Filter.filter.work_title = "A & B"
Filter:selectAdditionalTags()
assert(widget.item_table[1].text == "Enter tag by name…")
widget.item_table[1].callback()
local dialog = shown[#shown]
dialog.input = "  My unwrangled tag  "
dialog.buttons[1][3].callback()
assert(Filter.filter.additional_tags[1] == "My unwrangled tag")
widget.item_table[1].callback()
dialog = shown[#shown]
dialog.input = "My unwrangled tag"
dialog.buttons[1][3].callback()
assert(#Filter.filter.additional_tags == 1, "Direct entry must not duplicate tags")
widget.item_table[1].callback()
dialog = shown[#shown]
dialog.input = "Excluded tag"
dialog.buttons[1][2].callback()
Filter.filter.exclude_warnings = { "17" }
Filter.filter.exclude_categories = { "22" }
Filter.filter.warnings = { "16" }
Filter.filter.categories = { "21" }
Filter.filter.word_count = ">50000"
Filter.filter.date_from = "2026-01-01"
Filter:executeSearch()
Filter.filter.additional_tags[1] = "Changed after submission"
table.remove(jobs, 1)()
local params = requests[#requests]
assert(params.tag_id == nil and opened == 1)
assert(params["work_search[freeform_names]"] == "My unwrangled tag")
assert(params["work_search[title]"] == "A & B")
assert(params["work_search[excluded_tag_names]"] == "Excluded tag,Graphic Depictions Of Violence,F/M")
assert(params["work_search[excluded_tag_ids][]"] == nil)
assert(params["exclude_work_search[category_ids][]"] == nil)
assert(params["work_search[category_ids][]"][1] == "21")
assert(params["work_search[word_count]"] == ">50000" and params["work_search[date_from]"] == "2026-01-01")
assert(params["work_search[sort_column]"] == "revised_at" and params["work_search[sort_direction]"] == "desc")
settings.tag_blacklist = { { type = "Freeform", name = "Global tag" } }
Filter:executeSearch()
table.remove(jobs, 1)()
assert(requests[#requests]["work_search[excluded_tag_names]"]:find("Global tag", 1, true))
assert(not Filter.filter.exclude_additional_tags[2], "Global tags must not be added to the saved filter")
settings.tag_blacklist = nil
settings.tag_blacklist = {
    { type = "Rating", name = "Explicit" },
    { type = "Category", name = "M/M" },
    { type = "Warning", name = "Major Character Death" },
}
Filter:executeSearch()
table.remove(jobs, 1)()
local specials = requests[#requests]["work_search[excluded_tag_names]"]
assert(
    specials:find("Explicit", 1, true)
        and specials:find("M/M", 1, true)
        and specials:find("Major Character Death", 1, true)
)
settings.tag_blacklist = nil
settings.tag_blacklist = { { type = "Freeform", name = "Changed after submission" } }
Filter:executeSearch()
local warning = shown[#shown]
assert(warning.title:find("Changed after submission", 1, true) and #jobs == 0)
warning.buttons[2][1].callback()
assert(#jobs == 1)
table.remove(jobs, 1)()
assert(requests[#requests]["work_search[excluded_tag_names]"]:find("Changed after submission", 1, true))
assert(browser_options.blacklist == true)
Filter:executeSearch()
warning = shown[#shown]
warning.buttons[1][1].callback()
assert(#jobs == 1)
table.remove(jobs, 1)()
assert(not requests[#requests]["work_search[excluded_tag_names]"]:find("Changed after submission", 1, true))
assert(requests[#requests]["work_search[excluded_tag_names]"]:find("Excluded tag", 1, true))
assert(browser_options.blacklist == false and settings.tag_blacklist[1].name == "Changed after submission")
settings.tag_blacklist = nil
-- Old scopes become editable included tags; editing remains isolated from storage.
Filter:editFilter(settings.saved_filters.legacy)
Filter.filter.additional_tags[1] = "Edited"
assert(settings.saved_filters.legacy.parameters.additional_tags[1] == "Old")
Filter.filter.exclude_categories = { "22" }
Filter:executeSearch()
table.remove(jobs, 1)()
params = requests[#requests]
assert(params.tag_id == nil and params["work_search[freeform_names]"] == "Edited,Fluff")
assert(params["work_search[excluded_tag_names]"] == "F/M")
assert(params["work_search[excluded_tag_ids][]"] == nil)
Filter:workTagsSubmenu()
for _, item in ipairs(widget.item_table) do
    assert(not item.text_func or not item.text_func():find("any type", 1, true))
end
Filter:selectFandoms()
assert(widget.item_table[3].text == "AO3 favorite tags ▸")
widget.item_table[1].callback()
local fandom_input = shown[#shown]
fandom_input.input = "Zootopia"
fandom_input.buttons[1][3].callback()
assert(widget.item_table[4].text == "✓ Zootopia", "Included fandom should appear directly in the editor")
widget.item_table[1].callback()
fandom_input = shown[#shown]
fandom_input.input = "Another fandom"
fandom_input.buttons[1][2].callback()
assert(widget.item_table[5].text == "× Another fandom", "Excluded fandom should appear directly in the editor")
widget.item_table[4].callback()
shown[#shown].buttons[1][1].callback()
assert(widget.item_table[4].text == "× Another fandom" and widget.item_table[5].text == "× Zootopia")
local client = require("ao3lib.ao3.client")
client.getFavoriteTags = function()
    return { success = true, tags = { { name = "A fandom" } } }
end
widget.item_table[3].callback()
local favorite = widget.item_table[1]
assert(favorite.text_func() == "A fandom")
favorite.callback()
assert(Filter.filter.fandom_names[1] == "A fandom")
assert(favorite.text_func() == "✓ A fandom", "Selected favorite must be visible immediately")
favorite.callback()
assert(favorite.text_func() == "× A fandom" and Filter.filter.exclude_fandom_names[3] == "A fandom")
favorite.callback()
assert(favorite.text_func() == "A fandom" and #Filter.filter.fandom_names == 0)
favorite.callback()
widget:onReturn()
assert(widget.item_table[4].text == "✓ A fandom", "Returning from favorites must refresh the fandom editor")
-- The migrated tag is editable in Additional Tags like every other freeform tag.
Filter:selectAdditionalTags()
for _, item in ipairs(widget.item_table) do
    if item.value == "Fluff" then
        item.callback()
        break
    end
end
shown[#shown].buttons[2][1].callback() -- Remove tag.
assert(Filter.filter.additional_tags[1] == "Edited" and #Filter.filter.additional_tags == 1)
Menu:searchWorksRows()
assert(writes == 1, "Opening searches again must not repeat migration writes")
-- Wi-Fi continuation uses the submitted criteria, even after another filter opens.
Filter.filter = { additional_tags = { "Offline tag" } }
deferred = false
Filter:executeSearch()
assert(type(deferred) == "function" and #jobs == 0)
Filter.filter = { main_tag = "Another search" }
local resume = deferred
deferred = nil
resume()
table.remove(jobs, 1)()
assert(requests[#requests].tag_id == nil and requests[#requests]["work_search[freeform_names]"] == "Offline tag")
settings.saved_filters = {
    z = { title = "Zebra", parameters = {} },
    b = { title = "beta", parameters = {} },
    a = { title = "Alpha", parameters = {} },
    a2 = { title = "alpha", parameters = {} },
}
Menu:onSearchFanficMenu()
widget.item_table[1].callback()
for i, title in ipairs({ "Alpha", "alpha", "beta", "Zebra" }) do
    assert(widget.item_table[i + 1].text == filter_icon .. title)
end
-- A single saved-filter tap must leave the server error visible.
local execute = fanfic.executeSearch
local attempts, dialogs = 0, #shown
fanfic.executeSearch = function()
    attempts = attempts + 1
    UI:show({ text = "HTTP 429" })
    return false
end
widget.item_table[2].callback()
assert(#jobs == 1)
table.remove(jobs, 1)()
assert(attempts == 1 and #jobs == 0 and #shown == dialogs + 1 and shown[#shown].text == "HTTP 429")
fanfic.executeSearch = execute
-- Both statistic controls edit their own fields.
Filter.filter = {}
Filter:workStatSubmenu()
widget.item_table[3].callback()
local stats_dialog = shown[#shown]
stats_dialog.input = ">10"
stats_dialog.buttons[1][2].callback()
widget.item_table[4].callback()
stats_dialog = shown[#shown]
stats_dialog.input = "5-20"
stats_dialog.buttons[1][2].callback()
assert(Filter.filter.comments == ">10" and Filter.filter.bookmarks == "5-20" and not Filter.filter.word_count)

-- Included and excluded tags use the same vertical action layout.
Filter.filter = { fandom_names = { "Included" }, exclude_fandom_names = { "Excluded" } }
Filter:selectFandoms()
widget.item_table[4].callback()
local included_dialog = shown[#shown]
widget.item_table[5].callback()
local excluded_dialog = shown[#shown]
assert(#included_dialog.buttons == 3 and #excluded_dialog.buttons == 3)
assert(included_dialog.buttons[2][1].text == excluded_dialog.buttons[2][1].text)
excluded_dialog.buttons[1][1].callback()
assert(Filter.filter.fandom_names[2] == "Excluded" and #Filter.filter.exclude_fandom_names == 0)

-- Saving and overwriting rebuild the same search menu without adding a level.
function widget:updateMenuBack(n, title, items, subtitle)
    local path = self.paths[#self.paths - n + 1]
    path.subtitle = subtitle or path.subtitle
    path.title = title or path.title
    path.items = items or path.items
end
widget.paths = {}
Menu:onSearchFanficMenu()
widget.item_table[1].callback()
widget.item_table[1].callback()
Filter.filter.fandom_names = { "Included", "Excluded" }
Filter:saveFilter()
local save_dialog = shown[#shown]
save_dialog.input = "New saved"
save_dialog.buttons[1][2].callback()
widget:onReturn()
assert(widget.title == "Search works" and widget.item_table[1].text == new_search)
local saved_row
for _, row in ipairs(widget.item_table) do
    if row.text == filter_icon .. "New saved" then saved_row = row end
end
assert(saved_row, "Saved search must appear when returning")
local previous_dialog = shown[#shown]
Filter.filter = { fandom_names = { "Different" } }
saved_row.callback()
assert(shown[#shown] == previous_dialog and #jobs == 1, "A tap should run the saved search directly")
table.remove(jobs, 1)()
assert(requests[#requests]["work_search[fandom_names]"] == "Included,Excluded")
local menu = require("ao3lib.ui.widgets").menu({})
menu:onMenuHold(saved_row)
local actions = shown[#shown]
for i, label in ipairs({ "Edit", "Rename…", "Duplicate…", "Choose icon…", "Delete…", "Cancel" }) do
    assert(actions.buttons[i][1].text == label)
end
local pick
package.loaded["lib/bookshelf_icons_library"] = {
    show = function(_, callback, options)
        assert(options.dynamic == false and options.svg)
        pick = callback
    end,
}
actions.buttons[4][1].callback()
pick("★")
assert(settings.saved_filters["New saved"].icon == "★")
assert(not settings.saved_filters["New saved"].parameters.icon)
saved_row = widget.item_table[5]
assert(saved_row.text == "★ New saved")
menu:onMenuHold(saved_row)
shown[#shown].buttons[3][1].callback()
local duplicate = shown[#shown]
duplicate.input = "New saved"
duplicate.buttons[1][2].callback()
assert(shown[#shown].text:find("already exists", 1, true))
duplicate.input = "Copy"
duplicate.buttons[1][2].callback()
assert(settings.saved_filters.Copy.parameters.fandom_names[2] == "Excluded")
assert(
    settings.saved_filters.Copy.parameters.fandom_names ~= settings.saved_filters["New saved"].parameters.fandom_names
)
local copy_row
for _, row in ipairs(widget.item_table) do
    if row.text == "★ Copy" then copy_row = row end
end
menu:onMenuHold(copy_row)
shown[#shown].buttons[5][1].callback()
shown[#shown].buttons[1][1].callback()
assert(settings.saved_filters.Copy)
menu:onMenuHold(copy_row)
shown[#shown].buttons[5][1].callback()
shown[#shown].buttons[1][2].callback()
assert(not settings.saved_filters.Copy and settings.saved_filters["New saved"])
local dialogs = #shown
for _, gesture in ipairs({ "tap", "hold" }) do
    settings.bindings = { ["filter_" .. gesture] = "edit" }
    if gesture == "tap" then
        saved_row.callback()
    else
        menu:onMenuHold(saved_row)
    end
    assert(widget.title == "Edit search: New saved" and Filter.filter.fandom_names[1] == "Included")
    assert(widget.item_table[2].mandatory_func() == "2 included · 0 excluded")
    assert(#shown == dialogs and #jobs == 0, "Direct edit must skip the menu and search")
    widget:onReturn()
end
settings.bindings = nil
menu:onMenuHold(saved_row)
shown[#shown].buttons[1][1].callback()
Filter:overwriteFilter(Filter.current_filter)
widget:onReturn()
assert(widget.item_table[1].text == new_search, "Overwriting must preserve the unified search menu")
assert(settings.saved_filters["New saved"].icon == "★")
menu:onMenuHold(saved_row)
shown[#shown].buttons[1][1].callback()
widget.item_table[5].callback()
shown[#shown].buttons[2][1].callback()
widget:onReturn()
assert(not settings.saved_filters["New saved"].icon and widget.item_table[5].text == filter_icon .. "New saved")

-- Standalone fallback and image rendering.
package.loaded["lib/bookshelf_icons_library"] = nil
local Icons = require("ao3lib.ui.filter_icons")
local selected
Icons.chooseIcon(config, "New saved", function(icon)
    selected = icon
end)
local preset = shown[#shown].buttons[1][2]
preset.callback()
assert(selected == preset.text and settings.saved_filters["New saved"].icon == selected)
package.loaded.device = { screen = {
    scaleBySize = function(_, n)
        return n
    end,
} }
local stub = {
    new = function(_, opts)
        return opts
    end,
}
for _, name in ipairs({ "iconwidget", "horizontalgroup", "horizontalspan" }) do
    package.loaded["ui/widget/" .. name] = stub
end
local row = Icons.decorate({}, { icon = "[icon=my star]" }, "Test")
assert(row.text == "Test" and row.state[2].icon == "my star" and row.indent > 0)
Icons.decorate(row, {}, "Test")
assert(row.text == filter_icon .. "Test" and not row.state and not row.indent)
-- Rename a legacy entry whose storage key differs from the display name.
settings.saved_filters = {
    legacy = { title = "Old name", icon = "★", parameters = { kudos = ">50" } },
    other = { title = "Taken", parameters = {} },
}
settings.bindings = { filter_tap = "menu", filter_hold = "open" }
Menu:onSearchFanficMenu()
widget.item_table[1].callback()
assert(widget.subtitle == "Tap: Search actions · Long press: Run search")
widget.item_table[2].callback()
shown[#shown].buttons[2][1].callback()
local rename = shown[#shown]
assert(rename.input == "Old name" and rename.buttons[1][2].text == "Rename")
local before = writes
for _, invalid in ipairs({ "  ", "Taken", "other" }) do
    rename.input = invalid
    rename.buttons[1][2].callback()
    assert(writes == before and settings.saved_filters.legacy.title == "Old name")
end
rename.input = "  Zebra  "
rename.buttons[1][2].callback()
assert(writes == before + 1 and not settings.saved_filters.legacy)
assert(settings.saved_filters.Zebra.icon == "★" and settings.saved_filters.Zebra.parameters.kudos == ">50")
assert(widget.item_table[3].text == "★ Zebra" and settings.saved_filters.other.title == "Taken")

-- The management route stays available without overriding disabled gestures.
settings.bindings = { filter_tap = "edit", filter_hold = "none" }
widget.item_table, widget.subtitle = Menu:searchWorksRows()
assert(widget.subtitle == "Tap: Edit search · Long press: Do nothing")
assert(widget.item_table[2].text == "Manage saved searches ▸")
assert(widget.item_table[3].hold_callback() == false)
widget.item_table[2].callback()
widget.item_table[2].callback()
assert(widget.title == "Search works" and shown[#shown].title == "Zebra")
assert(shown[#shown].buttons[1][1].text == "Run search")
settings.bindings = nil
settings.saved_filters = {}
local empty, hint = Menu:searchWorksRows()
assert(hint == "")
assert(#empty == 1 and empty[1].text == new_search)
local sorted = require("ao3lib.ui.saved_searches").sorted({ z = { title = "Same" }, a = { title = "Same" } })
assert(sorted[1].key == "a" and sorted[2].key == "z", "Equal titles need a deterministic tie-breaker")
print(
    "PASS: one work-search interface; direct include/exclude tags; global filters; persisted legacy migration; editable migrated tags; bookmarks; submitted criteria survive Wi-Fi and edits"
)

-- Picker rows, summaries, blacklist conflicts and exclusions share the same AO3 IDs.
local canonical = "Creator Chose Not To Use Archive Warnings"
local warning = "Autor se rozhodl nepoužít varování"
translations[canonical] = warning
translations["%1: %2"] = "%2 (%1)"
Filter.filter = { rating = 13, warnings = { 14 }, exclude_categories = { "22" } }
Filter:workTagsSubmenu()
local tags = widget.item_table
assert(tags[2].text_func() == "Explicit (Rating) ▸")
translations["%1: %2"] = nil
assert(
    tags[3].text_func() == "Archive Warnings: " .. warning .. " ▸" and tags[4].text_func() == "Categories: -F/M ▸"
)
settings.tag_blacklist = { { type = "Warning", name = "Creator Choose Not To Use Archive Warnings" } }
assert(#require("ao3lib.library.blacklist").conflicts(Filter.filter) == 1)
settings.tag_blacklist = {}
tags[3].callback()
local choice = widget.item_table[1]
assert(choice.text_func() == "✓ " .. warning)
choice.callback()
assert(choice.text_func() == "× " .. warning and tags[3].text_func() == "Archive Warnings: -" .. warning .. " ▸")
Filter:executeSearch()
table.remove(jobs, 1)()
assert(requests[#requests]["work_search[excluded_tag_names]"] == canonical .. ",F/M")
choice.callback()
assert(tags[3].text_func() == "Archive Warnings: Any ▸")
widget:onReturn()
tags[2].callback()
widget.item_table[1].callback()
assert(not Filter.filter.rating and tags[2].text_func() == "Rating: Any ▸")

-- Failed searches retain the query. A successful retry uses the selected tag type.
local dismissed = {}
UI.close = function(_, dialog)
    dismissed[dialog] = true
end
tags[6].callback()
widget.item_table[1].callback()
local search = shown[#shown]
local attempts = 0
fanfic.searchForTags = function(_, query, kind)
    assert(kind == "Relationship" and query == "A/B")
    attempts = attempts + 1
    return attempts > 1, { { name = query } }
end
search.buttons[1][2].callback()
assert(attempts == 0 and not dismissed[search])
search.input = "A/B"
search.buttons[1][2].callback()
assert(attempts == 1 and not dismissed[search] and search.input == "A/B")
search.buttons[1][2].callback()
assert(dismissed[search] and widget.title == "Select relationship tags")
widget.item_table[1].callback()
assert(tags[6].text_func() == "Relationships: A/B ▸")
widget.item_table[1].callback()
assert(tags[6].text_func() == "Relationships: -A/B ▸")

Filter.filter = { sort_by = "comments_count" }
Filter:workOrderSubmenu()
local sort = widget.item_table[1]
assert(sort.text_func() == "Sort By: Comments ▸" and Filter.filter.sort_by == "comments_count")
sort.callback()
assert(widget.item_table[8].text == "✓ Comments")
widget.item_table[8].callback()
assert(sort.text_func() == "Sort By: Comments ▸" and Filter.filter.sort_by == "comment_count")
Filter:workInfoSubmenu()
local completion = widget.item_table[2]
assert(completion.text_func() == "Completion status: All works ▸")
completion.callback()
assert(widget.item_table[1].text == "✓ All works")
widget.item_table[3].callback()
assert(
    Filter.filter.completion_status == "F" and completion.text_func() == "Completion status: Works in progress only ▸"
)
print("PASS: shared AO3 definitions, filter summaries, search retry and selector values")

-- Summaries read the live criteria without modifying the saved query.
package.loaded["ui/language"] = {
    getLanguageName = function(_, id)
        return id == "en" and "English" or id
    end,
}
Filter.filter = {
    language_id = "en",
    completion_status = "T",
    rating = 13,
    warnings = { 14 },
    categories = {},
    additional_tags = { "One", "Two" },
    exclude_fandom_names = { "Three" },
    exclude_categories = { "22" },
    exclude_relationships = { "A/B" },
    kudos = ">50",
    sort_by = "comments_count",
    sort_direction = "asc",
}
local rows = Filter:filterMenuRows()
assert(rows[1].mandatory_func() == "English · Complete")
assert(rows[2].mandatory_func() == "4 included · 3 excluded")
assert(rows[3].mandatory_func() == "Kudos: >50")
assert(rows[4].mandatory_func() == "Comments ↑" and Filter.filter.sort_by == "comments_count")
translations["Comments"] = "Komentáře"
assert(rows[4].mandatory_func() == "Komentáře ↑")
translations["Comments"] = nil
Filter.filter = { warnings = {}, exclude_categories = {}, hits = "", word_count = "100-200" }
assert(rows[1].mandatory_func() == "Words: 100-200")
assert(not rows[2].mandatory_func() and not rows[3].mandatory_func())

-- Use the current menu width when choosing between details and counts.
package.loaded["ui/widget/textwidget"] = {
    new = function(_, options)
        return {
            getWidth = function()
                return #options.text * 10
            end,
            free = function() end,
        }
    end,
}
Filter.filter = {
    work_title = string.rep("a", 50),
    date_to = "2026-01-01",
    hits = ">1000",
    comments = "5-10",
    exclude_characters = { "A" },
}
widget.item_dimen, widget.font_size = { w = 300 }, 22
assert(rows[1].mandatory_func() == "Active: 2")
assert(rows[2].mandatory_func() == "✓ 0 · × 1")
assert(rows[3].mandatory_func() == "Active: 2")
widget.item_dimen.w = 900
assert(rows[2].mandatory_func() == "0 included · 1 excluded")
assert(rows[3].mandatory_func() == "Hits: >1000 · Comments: 5-10")
print("PASS: live search summaries, saved searches, sorting and narrow menus")
