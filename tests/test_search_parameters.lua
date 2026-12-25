-- Build requests without KOReader, settings or translated display labels.
local SearchParameters = require("ao3lib.ao3.search_parameters")
local Table = require("ao3lib.core.table")

local defaults = SearchParameters.build({ fandom_names = {}, exclude_warnings = { "unknown" } })
assert(Table.deepEqual(defaults, {
    ["work_search[sort_column]"] = "revised_at",
    ["work_search[sort_direction]"] = "desc",
}))

local filter = {
    work_title = "A & B",
    fandom_names = { "First", "Second" },
    warnings = { "16" },
    categories = { "21", "116" },
    exclude_fandom_names = { "Other fandom" },
    exclude_characters = { "Alice" },
    exclude_relationships = { "Alice/Bob" },
    exclude_additional_tags = { "Fluff" },
    exclude_warnings = { 14, "18" },
    exclude_categories = { "22" },
    sort_by = "kudos_count",
    sort_direction = "asc",
}
local exclusions = { " alice ", "Creator Choose Not To Use Archive Warnings", "Extra tag" }
local original = Table.deepCopy(filter)
local names = "Other fandom,Alice,Alice/Bob,Fluff,Creator Chose Not To Use Archive Warnings,Major Character Death,F/M"
local parameters = SearchParameters.build(filter, exclusions)
assert(parameters["work_search[excluded_tag_names]"] == names .. ",Extra tag")
assert(parameters["work_search[title]"] == "A & B")
assert(parameters["work_search[fandom_names]"] == "First,Second")
assert(Table.deepEqual(parameters["work_search[archive_warning_ids][]"], { "16" }))
assert(Table.deepEqual(parameters["work_search[category_ids][]"], { "21", "116" }))
assert(parameters["work_search[sort_column]"] == "kudos_count" and parameters["work_search[sort_direction]"] == "asc")
assert(SearchParameters.build(filter)["work_search[excluded_tag_names]"] == names)
assert(Table.deepEqual(filter, original) and #exclusions == 3 and exclusions[1] == " alice ")
print("PASS: standalone AO3 search parameters, canonical exclusions and unchanged filter inputs")
