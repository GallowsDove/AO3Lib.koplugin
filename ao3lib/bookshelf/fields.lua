-- One field list shared by book details, shelf filters and library search.
local _ = require("gettext")
local M = {}
function M.list()
    return {
        { key = "ao3_authors", title = _("Author(s)"), label = _("AO3 author") },
        { key = "ao3_categories", title = _("Category"), label = _("AO3 category") },
        { key = "ao3_ratings", title = _("Rating"), label = _("AO3 rating") },
        { key = "ao3_warnings", title = _("Archive warnings"), label = _("AO3 warning") },
        { key = "ao3_fandoms", title = _("Fandoms"), label = _("AO3 fandom"), tags = true },
        { key = "ao3_relationships", title = _("Relationships"), label = _("AO3 relationship"), tags = true },
        { key = "ao3_characters", title = _("Characters"), label = _("AO3 character"), tags = true },
        { key = "ao3_completion", title = _("Work status"), label = _("AO3 completion") },
        { key = "ao3_tags", title = _("Additional tags"), label = _("AO3 additional tag"), tags = true },
        { key = "ao3_unread", title = _("Reading status"), label = _("AO3 unread chapters"), no_search = true },
    }
end

-- Most values are literal AO3 text. Only status codes need translation.
local labels = {}
function M.label(key, value)
    local choices = labels[key]
    if not choices then
        if key == "ao3_completion" then
            choices = { complete = _("Complete"), in_progress = _("Work in Progress"), unknown = _("Unknown") }
        elseif key == "ao3_unread" then
            choices =
                { unread = _("Has unread chapters"), read = _("All downloaded chapters read"), unknown = _("Unknown") }
        else
            return value
        end
        labels[key] = choices
    end
    return choices[value] or value
end
return M
