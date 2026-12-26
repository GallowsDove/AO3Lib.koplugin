local Taxonomy = require("ao3lib.ao3.taxonomy")
local M = { default_sort = "revised_at", default_direction = "desc" }

local function join(values)
    return values and #values > 0 and table.concat(values, ",") or nil
end

local function excludedNames(filter)
    local names = {}
    for _, field in ipairs({
        "exclude_fandom_names",
        "exclude_characters",
        "exclude_relationships",
        "exclude_additional_tags",
    }) do
        for _, value in ipairs(filter[field] or {}) do
            names[#names + 1] = value
        end
    end
    local function appendOptions(kind, values)
        for _, id in ipairs(values or {}) do
            local name = Taxonomy.name(kind, id)
            if name then names[#names + 1] = name end
        end
    end
    appendOptions("Warning", filter.exclude_warnings)
    appendOptions("Category", filter.exclude_categories)
    return names
end

function M.build(filter, exclusions)
    local excluded = excludedNames(filter)
    if exclusions then excluded = Taxonomy.mergeNames(excluded, exclusions) end
    return {
        ["work_search[excluded_tag_names]"] = join(excluded),
        ["work_search[title]"] = filter.work_title,
        ["work_search[complete]"] = filter.completion_status,
        ["work_search[crossover]"] = filter.crossovers,
        ["work_search[single_chapter]"] = filter.single_chapter,
        ["work_search[word_count]"] = filter.word_count,
        ["work_search[language_id]"] = filter.language_id,
        ["work_search[date_from]"] = filter.date_from,
        ["work_search[date_to]"] = filter.date_to,
        ["work_search[fandom_names]"] = join(filter.fandom_names),
        ["work_search[rating_ids]"] = filter.rating,
        ["work_search[archive_warning_ids][]"] = filter.warnings,
        ["work_search[category_ids][]"] = filter.categories,
        ["work_search[character_names]"] = join(filter.characters),
        ["work_search[relationship_names]"] = join(filter.relationships),
        ["work_search[freeform_names]"] = join(filter.additional_tags),
        ["work_search[hits]"] = filter.hits,
        ["work_search[kudos_count]"] = filter.kudos,
        ["work_search[comments_count]"] = filter.comments,
        ["work_search[bookmarks_count]"] = filter.bookmarks,
        ["work_search[sort_column]"] = filter.sort_by or M.default_sort,
        ["work_search[sort_direction]"] = filter.sort_direction or M.default_direction,
    }
end

return M
