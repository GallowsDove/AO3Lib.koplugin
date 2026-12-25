-- AO3 distribution graphics. Draw in device pixels inside the host's card.
local Badges = require("ao3lib.bookshelf.badges")
local BB = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local Image = require("ui/widget/imagewidget")
local Kit = require("lib/bookshelf_module_kit")
local Text = require("lib/bookshelf_colour_text")
local Screen = require("device").screen
local Chart = require("ui/widget/widget"):extend({})
local floor, min, max = math.floor, math.min, math.max
local M = {}

local function px(n)
    return max(1, Screen:scaleBySize(n))
end
local function round(n)
    return floor(n + 0.5)
end

function M.message(ctx, message)
    return Text:new({ text = message, face = Kit.face(14, ctx.scale), max_width = ctx.width, fgcolor = Kit.COLOR_MUTED })
end

function Chart:getSize()
    return self.dimen
end

function Chart:free()
    for __, child in ipairs(self.children) do
        child.widget:free()
    end
    self.children = {}
end

function Chart:add(widget, x, y, w, h)
    local size = widget:getSize()
    self.children[#self.children + 1] = {
        widget = widget,
        x = x + floor((w - size.w) / 2),
        y = y + floor((h - size.h) / 2),
    }
end

function Chart:label(text, x, y, w, h, bold, ink, align)
    if w < 4 or h < 4 then return end
    local points = min(bold and not align and 38 or 24, floor(h * 68 / px(100)))
    while points >= 4 do
        local face, heavy = Kit.face(points, 100, { bold = bold })
        local label = Text:new({
            text = text,
            face = face,
            bold = heavy,
            fgcolor = ink or Kit.COLOR_PRIMARY,
            max_width = align == "left" and w or nil,
        })
        local size = label:getSize()
        if size.w <= w and size.h <= h then
            self:add(label, align == "right" and x + w - size.w or x, y, align and size.w or w, h)
            return
        end
        label:free()
        points = min(points - 1, floor(points * min(w / size.w, h / size.h)))
    end
end

-- The three empty white AO3 tiles disappear against light e-ink cards.
local emptyTiles = { ["rating-notrated"] = "NR", ["category-none"] = "–", ["warning-no"] = "–" }
function Chart:icon(item, x, y, size)
    local mark = item.icon == "unknown" and "?" or self.mono and emptyTiles[item.icon]
    if mark then
        self:label(mark, x, y, size, size, true)
    elseif size > 0 then
        self:add(
            Image:new({ file = Badges.assetPath(item.icon, self.mono), width = size, height = size }),
            x,
            y,
            size,
            size
        )
    end
end

function Chart:rect(x, y, w, h, color)
    if w > 0 and h > 0 then self.rects[#self.rects + 1] = { x, y, w, h, color } end
end

-- Use alternating solids and stripes for adjacent segments. Keep the
-- same stripe spacing in the legend and plot, independent of slice size.
function Chart:fill(item, x, y, w, h)
    if not item.striped then return self:rect(x, y, w, h, item.color) end
    local stripe = self.stripe
    local stroke = round(stripe * 0.6)
    local top = y
    while top < y + h do
        local phase = top % stripe
        if phase < stroke then self:rect(x, top, w, min(stroke - phase, y + h - top), item.color) end
        top = top + stripe - phase
    end
end

function Chart:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    for __, r in ipairs(self.rects) do
        bb:paintRect(x + r[1], y + r[2], r[3], r[4], r[5])
    end
    for __, child in ipairs(self.children) do
        child.widget:paintTo(bb, x + child.x, y + child.y)
    end
end

-- Split each horizontal annulus scanline at the radial boundaries. This
-- needs at most two arcs and one cut per symbol, even on a full-screen card.
local function ring(chart, items, total, x, y, d)
    local r, tau = d / 2, 2 * math.pi
    local inner = r * 0.61
    local function arc(row, dy, left, right)
        local cuts = { left, right }
        for __, item in ipairs(items) do
            local angle = item.stop * tau
            if dy * math.cos(angle) < 0 then
                local cut = -dy * math.tan(angle)
                if cut > left and cut < right then cuts[#cuts + 1] = cut end
            end
        end
        table.sort(cuts)
        for i = 2, #cuts do
            local a, b = cuts[i - 1], cuts[i]
            local fraction = (math.atan2((a + b) / 2, -dy) / tau) % 1
            for __, item in ipairs(items) do
                if fraction <= item.stop then
                    local start = round(r + a)
                    chart:fill(item, x + start, y + row, round(r + b) - start, 1)
                    break
                end
            end
        end
    end
    for row = 0, d - 1 do
        local dy = row + 0.5 - r
        local outer = math.sqrt(r * r - dy * dy)
        local hole = math.sqrt(max(0, inner * inner - dy * dy))
        arc(row, dy, -outer, -hole)
        arc(row, dy, hole, outer)
    end
    chart:label(tostring(total), x + floor(d / 4), y + floor(d / 3), floor(d / 2), floor(d / 3), true)
end

local function waffle(chart, items, x, y, d)
    local gap = max(d >= 20 and 1 or 0, floor(d / 70))
    local i = 1
    for cell = 0, 99 do
        while cell >= round(items[i].stop * 100) do
            i = i + 1
        end
        local col, row = cell % 10, floor(cell / 10)
        local l, t = floor(col * d / 10), floor(row * d / 10)
        chart:fill(items[i], x + l, y + t, floor((col + 1) * d / 10) - l - gap, floor((row + 1) * d / 10) - t - gap)
    end
end

local function legend(chart, items, x, y, w, h)
    -- Prefer the layout with the largest readable icon/value pairs.
    local cols, best = 1, 0
    for n = 1, #items do
        local score = min(w / (3.5 * n), h / math.ceil(#items / n))
        if score > best then
            cols, best = n, score
        end
    end
    local rows = math.ceil(#items / cols)
    local cw, ch = min(floor(w / cols), px(145)), min(floor(h / rows), px(60))
    x, y = x + floor((w - cw * cols) / 2), y + floor((h - ch * rows) / 2)
    local icon = min(floor(cw * 0.32), floor(ch * 0.76), px(42))
    local inset = max(0, floor((cw - 4 * icon) / 2))
    local swatch = max(1, floor(icon / (chart.mono and 3 or 5)))
    for i, item in ipairs(items) do
        local left = x + floor((i - 1) / rows) * cw + inset
        local top = y + ((i - 1) % rows) * ch
        local mid = top + floor((ch - icon) / 2)
        chart:fill(item, left, mid, swatch, icon)
        chart:icon(item, left + 2 * swatch, mid, icon)
        local offset = icon + 3 * swatch
        chart:label(item.value, left + offset, top, cw - offset - 2 * inset, ch)
    end
end

local function columns(chart, items, w, h)
    local cw = floor(w / #items)
    local icon = min(floor(cw * 0.65), floor(h * 0.25), px(46))
    local label = min(floor(h * 0.23), px(32))
    local baseline = h - icon - max(1, floor(icon / 5))
    local peak = 0
    for __, item in ipairs(items) do
        peak = max(peak, item.count)
    end
    for i, item in ipairs(items) do
        local x = floor((i - 0.5) * w / #items) - floor(cw / 2)
        local height = max(1, round((baseline - label) * item.count / peak))
        local width = min(floor(cw * 0.65), px(100))
        chart:rect(
            x + floor((cw - width) / 2),
            baseline - height,
            width,
            height,
            chart.mono and Kit.COLOR_PRIMARY or item.color
        )
        chart:label(item.value, x, baseline - height - label, cw, label)
        chart:icon(item, x + floor((cw - icon) / 2), h - icon, icon)
    end
end

-- Direct labels let the bars use a single ink. Scale both bar charts
-- to their largest value, keeping short bars visible on small screens.
local function rows(chart, items, w, h)
    local line = min(floor(h / #items), px(60))
    local icon = min(floor(line * 0.8), floor(w * 0.18), px(42))
    local gap = max(1, floor(icon / 3))
    local value = min(floor(w * 0.29), max(2 * icon, px(44)))
    local track = w - icon - value - 2 * gap
    local thickness = max(1, floor(icon * 0.5))
    local peak = 0
    for __, item in ipairs(items) do
        peak = max(peak, item.count)
    end
    for i, item in ipairs(items) do
        local top = floor((h - #items * line) / 2) + (i - 1) * line
        chart:icon(item, 0, top + floor((line - icon) / 2), icon)
        chart:rect(
            icon + gap,
            top + floor((line - thickness) / 2),
            max(1, round(track * item.count / peak)),
            thickness,
            Kit.COLOR_PRIMARY
        )
        chart:label(item.value, w - value, top, value, line)
    end
end

function M.draw(ctx, items, total, style, values)
    local w = ctx.width
    local h = ctx.height or min(ctx.max_height or px(180), px(180), max(px(90), floor(w * 0.65)))
    local chart = Chart:new({ dimen = Geom:new({ w = w, h = h }), children = {}, rects = {} })
    chart.mono = not (Screen.isColorEnabled and Screen:isColorEnabled())
    chart.stripe = max(4, px(4))
    local ink = Kit.COLOR_PRIMARY:getColor8().a
    local bg = Kit.CARD_BG:getColor8().a
    local sum = 0
    for i, item in ipairs(items) do
        sum = sum + item.count
        item.stop = sum / total
        local shade
        if chart.mono then
            local tones = math.ceil(#items / 2)
            local tone = floor((i - 1) / 2) / max(1, tones - 1)
            item.striped = i % 2 == 0
            shade = 0.58 * tone
        else
            local rank = floor((i - 1) / 2) + (i % 2 == 0 and math.ceil(#items / 2) or 0)
            shade = 0.72 * rank / max(1, #items - 1)
        end
        item.color = BB.Color8(round(ink + (bg - ink) * shade))
        local pct = item.count * 100 / total
        item.value = values == "count" and tostring(item.count)
            or (pct < 1 and "<1%" or (pct > 99 and pct < 100 and ">99%" or round(pct) .. "%"))
    end
    if style == "rows" then
        rows(chart, items, w, h)
    elseif style == "columns" then
        columns(chart, items, w, h)
    elseif style == "bar" then
        local height = min(floor(h * 0.4), px(65))
        local left = 0
        for __, item in ipairs(items) do
            local right = round(item.stop * w)
            local gap = chart.mono and left > 0 and min(px(2), floor((right - left) / 4)) or 0
            chart:fill(item, left + gap, 0, right - left - gap, height)
            left = right
        end
        legend(chart, items, 0, height, w, h - height)
    else
        local side = w >= h * 1.25
        local gap = max(1, floor(min(w, h) * 0.05))
        local d
        if side then
            d = min(h, floor(w * 0.48))
            legend(chart, items, d + gap, 0, w - d - gap, h)
        else
            d = min(w, floor(h * 0.6))
            legend(chart, items, 0, d + gap, w, h - d - gap)
        end
        local x, y = side and 0 or floor((w - d) / 2), side and floor((h - d) / 2) or 0
        if style == "grid" then
            waffle(chart, items, x, y, d)
        else
            ring(chart, items, total, x, y, d)
        end
    end
    return chart
end

local function podium(chart, n, w, h)
    local step = floor(w / n)
    local gap = min(px(3), floor(step / 10))
    local numberH = min(floor(h * 0.48), floor(step * 0.55), px(30))
    for i = 1, n do
        local slot = n > 1 and ({ 2, 1, 3 })[i] or 1
        local left = (slot - 1) * step
        local height = round(h * (1 - (i - 1) * 0.22))
        chart:rect(left, h - height, step - gap, height, Kit.COLOR_PRIMARY)
        chart:label(
            tostring(i),
            left,
            h - height + floor((height - numberH) / 2),
            step - gap,
            numberH,
            true,
            Kit.CARD_BG
        )
    end
end

function M.rankings(ctx, entries, style, limit)
    local safe = require("lib/bookshelf_text_safe").safe
    local Format = require("ao3lib.core.format")
    local w = ctx.width
    local bars = style == "bars"
    local winners = style == "podium"
    local n = min(#entries, winners and 3 or limit)
    local rowHeight = px(bars and 34 or 26)
    local natural = n * rowHeight + (winners and px(56) or 0)
    local h = ctx.height or min(ctx.max_height or natural, natural)
    local chart = Chart:new({ dimen = Geom:new({ w = w, h = h }), children = {}, rects = {} })
    local top = winners and floor(h * 0.36) or 0
    n = min(n, max(1, floor((h - top) / px(bars and 20 or 15))))
    if winners then podium(chart, n, w, top) end
    local line = min(floor((h - top) / n), px(bars and 64 or 48))
    top = top + floor((h - top - line * n) / 2)
    local gap = max(1, min(px(6), floor(w / 30)))
    -- A tall, narrow cell still needs room for a useful part of a name.
    local textH = min(floor(w / 6), floor(line * 0.72))
    if not bars then textH = min(textH, floor(w / 8), px(27)) end
    local rankWidth = min(floor(w / 8), floor(textH * 0.9), px(34))
    local valueWidth = min(floor(w * 0.36), px(105))
    local function valueText(value)
        if value % 1 ~= 0 then return string.format("%.1f", value) end
        return Format.integer(value)
    end
    local widest = #valueText(entries[1].value)
    for i = 2, n do
        widest = max(widest, #valueText(entries[i].value))
    end
    valueWidth = min(valueWidth, max(px(14), floor(widest * min(textH * 0.52, px(16)))))
    local start = rankWidth + gap
    local peak = entries[1].value
    for i = 1, n do
        local item = entries[i]
        local y = top + (i - 1) * line
        local labelY = y + floor(((bars and line * 0.72 or line) - textH) / 2)
        local bold = i == 1
        chart:label(tostring(i), 0, labelY, rankWidth, textH, bold, Kit.COLOR_MUTED, "right")
        chart:label(safe(item.name), start, labelY, w - start - valueWidth - gap, textH, bold, nil, "left")
        chart:label(valueText(item.value), w - valueWidth, labelY, valueWidth, textH, false, nil, "right")
        if bars and item.value > 0 then
            local length = max(1, round((w - start) * item.value / peak))
            chart:rect(start, labelY + textH, length, max(1, floor(line * 0.13)), Kit.COLOR_PRIMARY)
        elseif not bars and i < n then
            chart:rect(start, y + line - 1, w - start, 1, Kit.COLOR_MUTED)
        end
    end
    return chart
end

-- Size cells for a bold value above a smaller label. Prefer complete rows
-- when two layouts provide similar space for the text.
function M.overview(ctx, cells, columns, labels)
    local n, w = #cells, ctx.width
    local h = ctx.height
    local cols = min(columns, n)
    if cols == 0 then
        local target = labels and 1.65 or 2.5
        local best = 0
        local available = h or min(ctx.max_height or px(180), px(60) * math.ceil(n / 3))
        for c = 1, n do
            local rows = math.ceil(n / c)
            local score = min(w / (target * c), available / rows) * n / (rows * c)
            if score > best then
                best, cols = score, c
            end
        end
    end
    local rows = math.ceil(n / cols)
    h = h or min(ctx.max_height or px(180), rows * px(labels and 60 or 38))
    local grid = Chart:new({ dimen = Geom:new({ w = w, h = h }), children = {}, rects = {} })
    local cw, ch = floor(w / cols), floor(h / rows)
    local gap = max(1, floor(min(cw, ch) * 0.07))
    local box = min(ch - 2 * gap, px(labels and 82 or 58), floor(cw * 0.76))
    local caption = labels and floor(box * 0.36) or 0
    for i, cell in ipairs(cells) do
        local row, col = floor((i - 1) / cols), (i - 1) % cols
        local count = min(cols, n - row * cols)
        local x = floor((w - cw * count) / 2) + col * cw
        local y = floor((h - ch * rows) / 2) + row * ch
        local top = y + floor((ch - box) / 2)
        if col > 0 then grid:rect(x, top, 1, box, Kit.COLOR_MUTED) end
        if row > 0 and col == 0 then grid:rect(gap, y, w - 2 * gap, 1, Kit.COLOR_MUTED) end
        grid:label(cell.value, x + gap, top, cw - 2 * gap, box - caption, true)
        if labels then
            grid:label(cell.label, x + gap, top + box - caption, cw - 2 * gap, caption, false, Kit.COLOR_PRIMARY)
        end
    end
    return grid
end

return M
