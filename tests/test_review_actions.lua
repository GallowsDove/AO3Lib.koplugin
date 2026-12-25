dofile("tests/support/updates.lua").setupReview()
local UI = require("ui/uimanager")
local shown
UI.show = function(_, widget)
    shown = widget
end
package.loaded["ao3lib.library.local_cache"] = {
    get = function()
        return {
            { id = "changes", title = "Changed work", author = "First author", path = "/books/changes.epub" },
            { id = "failure", title = "Failed work", author = "Second author", path = "/books/failure.epub" },
            { id = "same", title = "Unchanged work", author = "Third author", path = "/books/same.epub" },
        }
    end,
    load = function() end,
}
local session, menu = require("ao3lib.ui.update_review").show({ ui = {} })
local changed, failed, current
for _, e in ipairs(session.entries) do
    if e.work.id == "changes" then
        changed = e
    elseif e.work.id == "failure" then
        failed = e
    elseif e.work.id == "same" then
        current = e
    end
end
changed.status = "update"
changed.remote = { chapters = "1/1", wordcount = "200" }
changed.local_work = { chapters = "1/1", wordcount = 100 }
changed.changes = { "Words: 100 → 200" }
failed.status = "error"
failed.error = "Connection failed"
current.status = "current"
local function filter(index)
    menu.review_model.filters[index].callback()
end
filter(1)
assert(#menu.item_table == 1 and menu.item_table[1].entry == changed)
assert(
    menu.item_table[1].text:find("Changed work  —  by First author · Text revised · +100 words", 1, true),
    "Review entries should use the downloaded-works separators"
)
assert(not menu.item_table[1].text:find("1/1 → 1/1", 1, true))
for _, row in ipairs(menu.item_table) do
    assert(row.entry, "Book list must not contain commands or status rows")
end
menu:onMenuSelect(menu.item_table[1], { x = 0.5 })
assert(shown.title == "Work update details" and not changed.selected, "Title opens details without selecting")
assert(shown.buttons_table[1][1].text == "Select work")
shown.buttons_table[1][1].callback()
assert(changed.selected and menu.review_model.selected == 1)
menu:onMenuSelect(menu.item_table[1], { x = 0.05 })
assert(not changed.selected, "Checkbox toggles independently")
package.loaded["ui/bidi"].mirroredUILayout = function()
    return true
end
menu:onMenuSelect(menu.item_table[1], { x = 0.95 })
assert(changed.selected, "Checkbox position mirrors in RTL")
package.loaded["ui/bidi"].mirroredUILayout = function()
    return false
end
filter(2)
assert(#menu.item_table == 1 and menu.item_table[1].entry == failed and menu.item_table[1].mandatory == "Retry")
assert(not menu.review_model.select_all)
local retried = 0
require("ao3lib.updates.service").retry = function(targets)
    assert(#targets == 1 and targets[1] == failed)
    retried = retried + 1
    return true
end
menu:onMenuSelect(menu.item_table[1], { x = 0.95 })
assert(retried == 1)
menu.review_model.buttons[1][3].callback()
for _, row in ipairs(shown.buttons) do
    if row[1].text:find("Retry failed checks", 1, true) then
        row[1].callback()
        break
    end
end
assert(retried == 2, "Retry failed must use the isolated retry operation")
filter(3)
assert(#menu.item_table == 3)
local function summary(before, after, old_words, new_words, expected)
    changed.local_work = { chapters = before, wordcount = old_words }
    changed.remote = { chapters = after, wordcount = new_words }
    filter(1)
    assert(menu.item_table[1].text:find(expected, 1, true), menu.item_table[1].text)
end
summary("5/?", "7/?", "1,000", "9,432", "+2 chapters · +8,432 words")
summary("24/?", "24/24", nil, nil, "Completed · 24/24")
summary("23/?", "24/24", 100, 101, "Completed · 24/24 · +1 chapter · +1 word")
summary("5/?", "5/?", 1000, 688, "Text revised · −312 words")
summary("5/?", "5/10", nil, 100, "Chapters: 5/? → 5/10")
summary("7/10", "8/10", "43,199", "46,494", "+1 chapter · +3,295 words")
changed.changes = { "1 new chapter · 7 → 8", "Words: 43,199 → 46,494" }
menu.review_model.filters[1].callback()
menu:onMenuSelect(menu.item_table[1], { x = 0.5 })
local _, mentions = shown.text:gsub("1 new chapter", "")
assert(shown.text:find("1 new chapter · 7/10 → 8/10", 1, true))
assert(mentions == 1 and shown.text:find("Update available", 1, true))
assert(shown.text:find("Words: 43,199 → 46,494", 1, true))
assert(not shown.text:find("chapter(s)", 1, true))
filter(3)
local more = menu.review_model.buttons[1][3]
assert(more.text == "More…")
more.callback()
assert(shown.title == "Update actions")
local cleared = false
for _, row in ipairs(shown.buttons) do
    if row[1].text == "Clear results" then
        row[1].callback()
        cleared = true
        break
    end
end
assert(cleared and changed.status == "update" and failed.status == "error")
assert(shown.buttons[1][1].text == "Cancel" and shown.buttons[1][2].text == "Delete")
shown.buttons[1][2].callback()
assert(changed.status == "unchecked" and failed.status == "unchecked" and current.status == "unchecked")
assert(not changed.selected and #menu.item_table == 3)
menu:onCloseWidget()
print(
    "PASS: fixed controls, work-only rows, descriptive status, checkbox/title separation, RTL, filters, individual retry and secondary actions"
)
