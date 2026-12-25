-- Picker thumbnails use only sample data. The chart renderer annotates
-- entries during layout, so supply fresh tables for each thumbnail.
local _ = require("gettext")
local M = {}

function M.random(ctx)
    local screen = require("device").screen
    local size = math.min(ctx.width, ctx.height or ctx.width, screen:scaleBySize(44))
    local grid = require("ao3lib.bookshelf.badges").grid({
        ao3_ratings = { "Teen And Up Audiences" },
        ao3_categories = { "Gen" },
        ao3_warnings = { "No Archive Warnings Apply" },
        ao3_completion = { "complete" },
    }, size, size)
    local Kit = require("lib/bookshelf_module_kit")
    local title = require("lib/bookshelf_colour_text"):new({
        text = _("The Long Way Home"),
        face = Kit.face(14, ctx.scale),
        max_width = ctx.width,
        fgcolor = Kit.COLOR_PRIMARY,
    })
    if not grid then return title end
    local gap = screen:scaleBySize(5)
    if ctx.height and grid:getSize().h + gap + title:getSize().h > ctx.height then
        title:free()
        return grid
    end
    return require("ui/widget/verticalgroup"):new({
        align = "center",
        title,
        require("ui/widget/verticalspan"):new({ width = gap }),
        grid,
    })
end

function M.distribution(ctx)
    local screen = require("device").screen
    local style = screen.isColorEnabled and screen:isColorEnabled() and "ring" or "rows"
    return require("ao3lib.bookshelf.charts").draw(ctx, {
        { icon = "rating-general-audience", count = 24 },
        { icon = "rating-teen", count = 38 },
        { icon = "rating-mature", count = 28 },
        { icon = "rating-explicit", count = 10 },
    }, 100, style, "percent")
end

function M.rankings(ctx)
    return require("ao3lib.bookshelf.charts").rankings(ctx, {
        { name = _("Neverland"), value = 72 },
        { name = _("Wonderland"), value = 56 },
        { name = _("Atlantis"), value = 26 },
    }, "bars", 3)
end

function M.overview(ctx)
    return require("ao3lib.bookshelf.charts").overview(ctx, {
        { label = _("Works"), value = "328" },
        { label = _("Words"), value = "4.2M" },
        { label = _("Authors"), value = "105" },
        { label = _("Fandoms"), value = "24" },
    }, 2, true)
end

return M
