-- Random local AO3 work for Bookshelf's micro-module picker.
local _ = require("gettext")
local Store = require("lib/bookshelf_settings_store")
local M = {}

local prefix = "micromodule_ao3_random_"
local Pool = require("ao3lib.bookshelf.pool")
local cached, exclude, pending

local function filters()
    return Store.read(prefix .. "filter", { statuses = { unread = true } })
end

function M.keep_open()
    return Store.read(prefix .. "tap") ~= "open"
end

local function scope()
    if Store.read(prefix .. "scope") == "chip" then return Store.read("active_chip", "recent") end
end

local function pick(chip, filter)
    local matches = Pool.books(chip, filter)
    if #matches == 0 then return end
    local i = math.random(#matches)
    if #matches > 1 and matches[i].filepath == exclude then i = (i - 1 + math.random(#matches - 1)) % #matches + 1 end
    return matches[i]
end

local function invalidate(path)
    cached, exclude, pending = nil, path, nil
end

-- Keep the displayed pick stable during layout probes and focus changes.
local function current(ctx)
    local chip = scope()
    if
        cached
        and cached.chip == chip
        and cached.revision == Pool.revision()
        and cached.progress == Pool.progressRevision(filters())
        and os.time() - cached.at < 25
    then
        return cached
    end
    cached = nil
    if not pending then
        local job = {}
        pending = job
        require("ui/uimanager"):scheduleIn(0.05, function()
            if pending ~= job then return end
            local selected, filter = scope(), filters()
            local ok, book = pcall(pick, selected, filter)
            if not ok then
                require("ao3lib.core.logger").warn("AO3 random book:", book)
                book = nil
            end
            cached = {
                chip = selected,
                revision = Pool.revision(),
                progress = Pool.progressRevision(filter),
                at = os.time(),
                book = book,
            }
            pending, exclude = nil, nil
            for refresh in pairs(job) do
                refresh()
            end
        end)
    end
    if ctx.refresh then pending[ctx.refresh] = true end
end

local function layout()
    return Store.read(prefix .. "layout", "auto")
end

function M.render(ctx)
    local Fonts = require("lib/bookshelf_fonts")
    local Text = require("lib/bookshelf_colour_text")
    local SM = require("lib/bookshelf_start_menu_modules")
    local safe = require("lib/bookshelf_text_safe").safe
    local screen = require("device").screen
    local Kit = require("lib/bookshelf_module_kit")
    local sc = Kit.sc(ctx.scale)
    local text_width = ctx.width
    local result = current(ctx)
    local book = result and result.book
    local function line(text, size, muted)
        return Text:new({
            text = text,
            max_width = text_width,
            face = Fonts:getFace("cfont", sc(size), { italic = muted }),
            fgcolor = muted and SM.COLOR_MUTED or SM.COLOR_PRIMARY,
        })
    end
    if result and not book then return line(_("No matching AO3 works"), 15, true) end
    local face, bold = Fonts:getFace("cfont", sc(15), { bold = true })
    local Span = require("ui/widget/verticalspan")
    local mode = layout()
    local wide = mode == "horizontal" or (mode == "auto" and (ctx.shape or Kit.shape(ctx.width, ctx.height)) == "wide")
    local gap = screen:scaleBySize(sc(8))
    local size = math.min(ctx.width, screen:scaleBySize(sc(40)))
    if wide then
        size = math.min(size, math.floor(ctx.width / 3))
        if ctx.height and ctx.height > 0 then size = math.min(size, ctx.height) end
        text_width = math.max(1, ctx.width - size - gap)
    end
    local square = book and require("ao3lib.bookshelf.badges").provider(book, size, size)
    local text = require("ui/widget/verticalgroup"):new({
        align = "left",
        require("ui/widget/textboxwidget"):new({
            text = book and safe(book.title or book.filename or "?") or _("Picking a work…"),
            face = face,
            bold = bold,
            width = text_width,
            fgcolor = SM.COLOR_PRIMARY,
            bgcolor = SM.CARD_BG,
        }),
        line(book and safe(book.author or "") or " ", 14),
    })
    if wide then
        local HorizontalSpan = require("ui/widget/horizontalspan")
        return require("ui/widget/horizontalgroup"):new({
            align = "center",
            square or HorizontalSpan:new({ width = size }),
            HorizontalSpan:new({ width = gap }),
            text,
        })
    end
    text[#text + 1] = Span:new({ width = gap })
    text[#text + 1] = square or Span:new({ width = size })
    return text
end

function M.show_settings(ctx)
    local UI = require("ui/uimanager")
    local Kit = require("lib/bookshelf_module_kit")
    local Filter = require("lib/bookshelf_filter")
    local dialog
    local function save(key, value)
        Store.save(prefix .. key, value)
        if key ~= "layout" then invalidate() end
        Kit.settingsReopen(ctx, dialog, M.show_settings)
        if ctx.refresh then ctx.refresh() end
    end
    local function option(label, active, key, value)
        return Kit.radioRow({
            label = label,
            active = active,
            on_pick = function()
                save(key, value)
            end,
        })
    end
    local function edit()
        Pool.edit(ctx, dialog, filters, function(filter)
            Store.save(prefix .. "filter", filter)
            invalidate()
        end, M.show_settings)
    end
    local mode = layout()
    dialog = require("ui/widget/buttondialog"):new(Kit.withClose({
        title = require("ao3lib.bookshelf.modules").random.title,
        title_align = "center",
        width_factor = 0.8,
        buttons = {
            {
                option(_("Current shelf"), scope() ~= nil, "scope", "chip"),
                option(_("All AO3 works"), scope() == nil, "scope", "all"),
            },
            { { text = _("Filters") .. " · " .. Filter.summary(filters()), callback = edit } },
            { { text = _("Layout"), enabled = false } },
            { option(_("Automatic"), mode == "auto", "layout", "auto") },
            {
                option(_("Side by side"), mode == "horizontal", "layout", "horizontal"),
                option(_("Stacked"), mode == "vertical", "layout", "vertical"),
            },
            { { text = _("On tap"), enabled = false } },
            { option(_("Show book in top panel"), M.keep_open(), "tap", "preview") },
            { option(_("Open book directly"), not M.keep_open(), "tap", "open") },
        },
    }))
    UI:show(dialog)
end

function M.on_tap(ctx)
    local book = cached and cached.book
    if not book then
        if cached then invalidate() end
        return
    end
    invalidate(book.filepath)
    if require("libs/libkoreader-lfs").attributes(book.filepath, "mode") ~= "file" then return end
    local bw = ctx.bw
    if M.keep_open() then
        -- A second preview of the same book would open it.
        if bw and bw._previewBook and not (bw._preview_book and bw._preview_book.filepath == book.filepath) then
            bw:_previewBook(book)
        end
    else
        local Reader = require("apps/reader/readerui")
        if Reader.instance and Reader.instance.document and Reader.instance.document.file == book.filepath then
            return
        end
        if bw and bw._openBook then
            bw:_openBook(book)
        else
            Reader:showReader(book.filepath)
        end
    end
end

return M
