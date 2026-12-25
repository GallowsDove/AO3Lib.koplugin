-- Only these descriptors are needed to register the cards with Bookshelf.
-- Keep the preview route separate even after a live card has been used.
local _ = require("gettext")
local M = {}

local function card(name, title, summary)
    local path = "ao3lib.bookshelf." .. name
    return {
        key = "ao3_" .. name,
        pack = "AO3Lib",
        title = title,
        summary = summary,
        self_sized = true,
        keep_open = true,
        render = function(ctx)
            if ctx.preview or ctx.surface == "picker" then return require("ao3lib.bookshelf.previews")[name](ctx) end
            return require(path).render(ctx)
        end,
        show_settings = function(ctx)
            return require(path).show_settings(ctx)
        end,
        on_tap = function(ctx)
            return require(path).on_tap(ctx)
        end,
    }
end

M.random = card("random", _("Random AO3 work"), _("From downloaded AO3 works. Works offline."))
M.random.self_sized = nil
M.random.keep_open = function(ctx)
    return require("ao3lib.bookshelf.random").keep_open(ctx)
end
M.distribution = card(
    "distribution",
    _("AO3 symbol distribution"),
    _("Compare ratings, categories, warnings or completion. Works offline.")
)
M.rankings = card(
    "rankings",
    _("AO3 rankings"),
    _("Rank fandoms, relationships, characters, authors, tags or languages. Works offline.")
)
M.overview = card(
    "overview",
    _("AO3 library overview"),
    _("Choose and arrange totals for your downloaded works. Works offline.")
)

return M
