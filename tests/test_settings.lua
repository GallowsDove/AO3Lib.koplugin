dofile("tests/support/network.lua")
local UI = require("ui/uimanager")
local Config = require("ao3lib.core.config")
local Menu = require("ao3lib.ui.menu")
local values = {
    work_view_font_size = 22,
    update_check_delay_seconds = 9,
    download_layout_template = "%A/%T",
    formatted_work_view = true,
    AO3_domain = "https://archiveofourown.org",
    fanfic_folder_path = "/books",
}
Config.readSetting = function(_, key, default)
    if values[key] ~= nil then return values[key] end
    return default
end
local saves = 0
Config.saveSetting = function(_, key, value)
    saves = saves + 1
    values[key] = value
end
local owner = {
    goDownInMenu = function(self, title, rows)
        self.title, self.item_table = title, rows
    end,
    switchItemTable = function(self, _, rows)
        self.item_table = rows
    end,
    updateItems = function() end,
}
Menu.menuWidget = owner
local shown, show_count
show_count = 0
UI.show = function(_, widget)
    shown = widget
    show_count = show_count + 1
end
UI.close = function() end
package.loaded["ui/widget/spinwidget"] = {
    new = function(_, args)
        return args
    end,
}
local function find(text)
    for _, row in ipairs(owner.item_table) do
        if row.text == text then return row end
    end
    error("Missing setting: " .. text)
end
Menu:onOpenSettings()
assert(#owner.item_table == 8)
for _, row in ipairs(owner.item_table) do
    assert(row.mandatory == nil)
end
find("Updates ▸").callback()
local delay = find("Delay between checks…")
assert(delay.mandatory == "9 s")
delay.callback()
assert(shown.value == 9 and shown.value_min == 1 and shown.value_max == 120 and shown.default_value == 4)
local spin = shown
spin.callback({ value = 15 })
assert(values.update_check_delay_seconds == 15 and find("Delay between checks…").mandatory == "15 s")
assert(find("Show check progress overlay…").mandatory == "On")
assert(find("Progress overlay position…").mandatory == "Top right")
assert(show_count == 1, "Saving an option must not show a success popup")
local before = saves
spin.callback({ value = 0 })
assert(saves == before)
spin.callback({ value = 121 })
assert(saves == before)
spin.callback({ value = 1.5 })
assert(saves == before)
Menu:onOpenSettings()
find("Appearance ▸").callback()
for _, row in ipairs(owner.item_table) do
    assert(row.text ~= "Enable tag blacklist" and row.text ~= "Manage tag blacklist ▸")
    assert(row.text ~= "Work view", "The removed view selector must not be shown")
end
find("Work view text size…").callback()
assert(
    shown.value == 22 and shown.value_min == 12 and shown.value_max == 32,
    "Numeric settings must use their own values and bounds"
)
shown.callback({ value = 24 })
assert(values.work_view_font_size == 24 and values.update_check_delay_seconds == 15)
Menu:onOpenSettings()
find("Content filtering ▸").callback()
assert(find("Show adult work warning…") and find("Manage muted AO3 users ▸"))
assert(find("Enable tag blacklist…").mandatory == "On" and find("Manage tag blacklist ▸"))
Menu:onOpenSettings()
find("Downloads ▸").callback()
assert(find("Download layout template…").mandatory == "%A/%T")
find("Download layout template…").callback()
assert(shown.title == "Download layout template")
shown.input = "%F/%A/%T"
shown.buttons[1][2].callback()
assert(values.download_layout_template == "%F/%A/%T")
package.loaded["ui/widget/textviewer"] = {
    new = function(_, args)
        return args
    end,
}
find("Download layout tokens…").callback()
assert(
    shown.title == "Download layout tokens"
        and shown.text:find("%F — Fandom; multiple fandoms use Crossover", 1, true)
)
assert(
    shown.text:find("\n%A —", 1, true)
        and shown.text:find("\n%B —", 1, true)
        and shown.text:find("\n%T —", 1, true)
)
find("HTML download fallback…").callback()
assert(shown.title == "HTML download fallback")
local before_show = show_count
shown.buttons[1][1].callback()
assert(values.html_download_fallback == true and find("HTML download fallback…").mandatory == "On")
assert(show_count == before_show, "Boolean settings must refresh inline without success popups")
Menu:onOpenSettings()
find("Advanced ▸").callback()
assert(not package.loaded["ao3lib.ui.performance"])
find("Performance…").callback()
assert(shown.title == "Performance" and shown.text:find("KOReader Lua memory", 1, true))
find("Library maintenance…").callback()
assert(shown.title == "Library maintenance" and #shown.buttons == 3)
assert(shown.buttons[1][1].text == "Rescan library")
assert(shown.buttons[2][1].text == "Organize downloaded works…")
local Pacing = require("ao3lib.updates.pacing")
assert(Pacing.delay("check") == 15)
assert(Pacing.seconds(nil) == 4 and Pacing.seconds("invalid") == 4 and Pacing.seconds(0 / 0) == 4)
assert(Pacing.seconds(-1) == 1 and Pacing.seconds(999) == 120 and Pacing.seconds(5.9) == 5)
local download_delay = Pacing.delay("update")
assert(download_delay >= 3 and download_delay <= 5, "Check delay must not alter download pacing")
print(
    "PASS: grouped options, maintenance buttons, inline values, no save popups, independent numeric settings, delay persistence/bounds and pacing"
)

Menu:onOpenSettings()
find("Appearance ▸").callback()
assert(find("Downloaded works view…").mandatory == "List")
find("Downloaded works view…").callback()
assert(
    shown.buttons[1][1].no_refresh_checkmark and shown.buttons[2][1].no_refresh_checkmark,
    "Closing a checked choice must not repaint its button over the settings menu"
)
shown.buttons[1][1].callback()
assert(values.downloaded_rendered_view == true and find("Downloaded works view…").mandatory == "Rendered")
find("Downloaded works view…").callback()
shown.buttons[2][1].callback()
assert(values.downloaded_rendered_view == false and find("Downloaded works view…").mandatory == "List")
print("PASS: downloaded-work rendering is selected explicitly in Settings")

Menu:onOpenSettings()
find("Navigation ▸").callback()
assert(#owner.item_table == 16 and find("Work view controls…"))
assert(find("Tag · Tap…").mandatory == "Tag actions" and find("Tag · Long press…").mandatory == "Do nothing")
local bindings = require("ao3lib.ui.bindings")
local calls = {}
local function pair(kind)
    return bindings.pair(kind, function()
        calls[#calls + 1] = "open"
    end, function()
        calls[#calls + 1] = "menu"
    end)
end
for _, kind in ipairs({ "work", "filter", "user", "author", "series", "subscription" }) do
    local tap, hold = pair(kind)
    tap()
    hold()
    assert(calls[#calls - 1] == "open" and calls[#calls] == "menu")
end
local tap, hold = pair("filter")
find("Saved search · Tap…").callback()
assert(shown.buttons[1][1].checked_func())
shown.buttons[2][1].callback()
find("Saved search · Long press…").callback()
shown.buttons[1][1].callback()
tap()
hold()
assert(calls[#calls - 1] == "menu" and calls[#calls] == "open")
assert(
    find("Saved search · Tap…").mandatory == "Search actions"
        and find("Saved search · Long press…").mandatory == "Run search"
)
for _, gesture in ipairs({ "Tap", "Long press" }) do
    local label = "Saved search · " .. gesture .. "…"
    find(label).callback()
    assert(shown.buttons[3][1].text == "Edit search")
    shown.buttons[3][1].callback()
    assert(find(label).mandatory == "Edit search")
end
find("Saved search · Long press…").callback()
shown.buttons[1][1].callback()
find("Saved search · Tap…").callback()
shown.buttons[4][1].callback()
local count = #calls
tap()
assert(#calls == count)
hold()
assert(#calls == count + 1)
find("Reset bindings to defaults…").callback()
shown.buttons[1][1].callback()
assert(values.bindings.filter_tap == "none")
find("Reset bindings to defaults…").callback()
shown.buttons[1][2].callback()
assert(not next(values.bindings) and find("Saved search · Tap…").mandatory == "Run search")
tap()
hold()
assert(calls[#calls - 1] == "open" and calls[#calls] == "menu")
print("PASS: independent tap and long press settings, disabled actions and confirmed reset")

-- Exercise the rendered link dispatch with settings changed after rendering.
local WorkRenderer = require("ao3lib.ui.work_renderer")
local events = {}
local function record(name)
    return function()
        events[#events + 1] = name
    end
end
local function action(label, id)
    return { text = label, callback = record(id .. " open"), hold_callback = record(id .. " menu") }
end
local book = { id = "42", title = "Title", author = "Writer", fandoms = { "Fandom" }, series = { { title = "Part" } } }
local plugin = {}
package.loaded["ao3lib.ui.tag_actions"] = {
    browse = function(owner, name)
        assert(owner == plugin and name == "Fandom")
        events[#events + 1] = "browse"
    end,
}
local _, taps, holds = WorkRenderer.html(
    book,
    { title = action("Title", "work"), author = action("Writer", "author"), series = action("Part", "series") },
    { plugin = plugin, tag_action = record("tag menu") }
)
taps[3]()
holds[3]()
assert(table.concat(events, ",") == "tag menu")
values.bindings = {
    work_tap = "menu",
    author_tap = "none",
    author_hold = "open",
    series_tap = "menu",
    series_hold = "open",
    tag_tap = "none",
    tag_hold = "open",
}
for i = 1, 4 do
    taps[i]()
    holds[i]()
end
assert(table.concat(events, ",") == "tag menu,work menu,work menu,author open,browse,series menu,series open")
print("PASS: existing rendered links honor independent and disabled bindings, including tag browsing")

Menu:onOpenSettings()
find("Bookshelf ▸").callback()
local tags = "Include AO3 tags in Bookshelf search…"
assert(find(tags).mandatory == "Follow Bookshelf")
find(tags).callback()
assert(shown.buttons[1][1].checked_func())
shown.buttons[2][1].callback()
assert(values.bookshelf_search_ao3_tags == "always" and find(tags).mandatory == "Always")
find(tags).callback()
shown.buttons[3][1].callback()
assert(values.bookshelf_search_ao3_tags == "never" and find(tags).mandatory == "Never")
find(tags).callback()
shown.buttons[1][1].callback()
assert(values.bookshelf_search_ao3_tags == "follow" and find(tags).mandatory == "Follow Bookshelf")
Menu:onOpenSettings()
find("Library ▸").callback()
assert(find("Chapter progress format…"))
local scan = "Periodic library scan…"
assert(find(scan).mandatory == "Off")
find(scan).callback()
shown.buttons[1][1].callback()
assert(values.periodic_library_scan == true and find(scan).mandatory == "On")
local interval = find("Library scan interval…")
assert(interval.mandatory == "10 min")
interval.callback()
assert(shown.default_value == 10 and shown.value_min == 1 and shown.value_max == 1440)
shown.callback({ value = 25 })
assert(values.library_scan_interval_minutes == 25 and find("Library scan interval…").mandatory == "25 min")
find(scan).callback()
shown.buttons[2][1].callback()
assert(values.periodic_library_scan == false and find(scan).mandatory == "Off")
Menu:onOpenSettings()
find("Advanced ▸").callback()
assert(find("Log level…").mandatory == "Info")
find("Log level…").callback()
assert(shown.buttons[3][1].checked_func())
shown.buttons[4][1].callback()
assert(values.log_level == "warn" and find("Log level…").mandatory == "Warning")
package.loaded["dbg"] = { is_on = false }
find("Log level…").callback()
shown.buttons[2][1].callback()
assert(values.log_level == "debug" and shown.text:find("KOReader debug logging is off", 1, true))
find("Log level…").callback()
shown.buttons[1][1].callback()
assert(values.log_level == "performance" and find("Log level…").mandatory == "Performance")
assert(shown.text:find("KOReader debug logging is off", 1, true))
package.loaded["dbg"].is_on = true
find("Log level…").callback()
local count = show_count
shown.buttons[1][1].callback()
assert(show_count == count)
