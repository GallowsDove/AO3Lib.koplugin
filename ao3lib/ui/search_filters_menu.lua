local T = require("ffi/util").template
local Network = require("ao3lib.ao3.network")
local InputDialog = require("ui/widget/inputdialog")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local Config = require("ao3lib.core.config")
local UIManager = require("ui/uimanager")
local Taxonomy = require("ao3lib.ao3.taxonomy")
local Widgets = require("ao3lib.ui.widgets")
local _ = require("gettext")

local function contains(values, value)
    for _, item in ipairs(values) do
        if item == value then return true end
    end
    return false
end

local function removeValue(tableValue, value)
    for i, v in ipairs(tableValue) do
        if v == value then
            table.remove(tableValue, i)
            break
        end
    end
end

local deepcopy = require("ao3lib.core.table").deepCopy

local CustomFilterMenu = {}

function CustomFilterMenu:goBack()
    self.menuWidget:onReturn()
    self.menuWidget:updateItems(1)
end

-- Fixed choices, search results and favorites all cycle through include, exclude and clear.
local function toggleRow(self, setting, value, label, refresh)
    local included = self.filter[setting]
    local excluded = self.filter["exclude_" .. setting]
    return {
        text_func = function()
            if contains(included, value) then return "✓ " .. label end
            if contains(excluded, value) then return "× " .. label end
            return label
        end,
        callback = function()
            if contains(included, value) then
                removeValue(included, value)
                table.insert(excluded, value)
            elseif contains(excluded, value) then
                removeValue(excluded, value)
            else
                table.insert(included, value)
            end
            local paths = self.menuWidget.paths
            if refresh and paths and paths[#paths] then paths[#paths].items = refresh() end
            self.menuWidget:updateItems()
        end,
    }
end

local function prepareTags(self, setting)
    self.menuWidget.lock_return = true
    local excluded = "exclude_" .. setting
    self.filter[setting] = self.filter[setting] or {}
    self.filter[excluded] = self.filter[excluded] or {}
    return excluded
end

function CustomFilterMenu:checkboxWidget(title, kind, setting)
    local excluded = prepareTags(self, setting)
    -- Older saved filters may contain numeric IDs.
    for _, values in ipairs({ self.filter[setting], self.filter[excluded] }) do
        for i, id in ipairs(values) do
            values[i] = tostring(id)
        end
    end
    local rows = {}
    for __, option in ipairs(Taxonomy.options[kind]) do
        rows[#rows + 1] = toggleRow(self, setting, option.id, _(option.name))
    end
    self.menuWidget:goDownInMenu(title, rows, _("Tap to include, tap again to exclude"))
end

function CustomFilterMenu:textboxWidget(title, setting)
    Widgets.textInput({
        title = title,
        input = self.filter[setting],
        submit = function(value)
            self.filter[setting] = value ~= "" and value or nil
            self.menuWidget:updateItems()
        end,
    })
end

function CustomFilterMenu:selectionWidget(title, options, setting)
    self.menuWidget.lock_return = true
    local menu_items = {}
    for __, option in ipairs(options) do
        table.insert(menu_items, {
            text = option.text,
            callback = function()
                self.filter[setting] = option.value
                self.menuWidget.lock_return = false
                self:goBack()
            end,
        })
    end
    self.menuWidget:goDownInMenu(title, menu_items, _("Select option to filter by"))
end

function CustomFilterMenu:tagSelectionWidget(title, kind, settingValue)
    local excludeSettingValue = prepareTags(self, settingValue)

    local function refresh()
        local menu_items = {}
        if settingValue == "additional_tags" or settingValue == "fandom_names" then
            table.insert(menu_items, {
                text = _("Enter tag by name"),
                callback = function()
                    local dialog
                    local function add(destination, opposite)
                        local value = (dialog:getInputText() or ""):match("^%s*(.-)%s*$")
                        if value ~= "" then
                            removeValue(self.filter[opposite], value)
                            local tags = self.filter[destination]
                            if not contains(tags, value) then table.insert(tags, value) end
                        end
                        self.menuWidget.item_table = refresh()
                        self.menuWidget:updateItems()
                        UIManager:close(dialog)
                    end
                    dialog = InputDialog:new({
                        title = title,
                        input = "",
                        input_type = "text",
                        buttons = {
                            {
                                {
                                    text = _("Cancel"),
                                    callback = function()
                                        UIManager:close(dialog)
                                    end,
                                },
                                {
                                    text = _("Exclude"),
                                    callback = function()
                                        add(excludeSettingValue, settingValue)
                                    end,
                                },
                                {
                                    text = _("Add"),
                                    callback = function()
                                        add(settingValue, excludeSettingValue)
                                    end,
                                },
                            },
                        },
                    })
                    UIManager:show(dialog)
                    dialog:onShowKeyboard()
                end,
            })
        end

        table.insert(menu_items, {
            text = "\u{f002} " .. _("Search for tags to add to filter"),
            callback = function()
                Widgets.textInput({
                    title = title,
                    confirm_text = _("Search"),
                    validate = function(value)
                        return value ~= ""
                    end,
                    wrap = Network.wrap,
                    submit = function(value)
                        local success, results = self.fanfic:searchForTags(value, kind)
                        if not success then return false end
                        self:tagSearchSelectionWidget(title, results, settingValue, refresh, kind)
                    end,
                })
            end,
        })

        table.insert(menu_items, {
            text = _("AO3 favorite tags"),
            callback = Network.wrap(function()
                local result = require("ao3lib.ao3.client"):getFavoriteTags()
                if not result.success then
                    UIManager:show(InfoMessage:new({ text = result.error }))
                    return
                end
                require("ao3lib.ao3.favorite_cache").remember(result)
                local rows = {}
                for _, tag in ipairs(result.tags) do
                    rows[#rows + 1] = toggleRow(self, settingValue, tag.name, tag.name, refresh)
                end
                if #rows == 0 then rows[1] = { text = _("No favorite tags on AO3."), enabled = false } end
                self.menuWidget:goDownInMenu(_("AO3 favorite tags"), rows, _("All favorite tag types"))
            end),
        })

        local function addSelectedTags(source, destination, prefix, move_label)
            for __, tag in ipairs(self.filter[source]) do
                table.insert(menu_items, {
                    text = prefix .. tag,
                    value = tag,
                    callback = function()
                        local optionsDialog
                        optionsDialog = ButtonDialog:new({
                            buttons = {
                                {
                                    {
                                        text = move_label,
                                        callback = function()
                                            removeValue(self.filter[source], tag)
                                            if not contains(self.filter[destination], tag) then
                                                table.insert(self.filter[destination], tag)
                                            end
                                            self.menuWidget.item_table = refresh()
                                            self.menuWidget:updateItems(1)
                                            UIManager:close(optionsDialog)
                                        end,
                                    },
                                },
                                {
                                    {
                                        text = _("Remove tag"),
                                        callback = function()
                                            removeValue(self.filter[source], tag)
                                            self.menuWidget.item_table = refresh()
                                            self.menuWidget:updateItems(1)
                                            UIManager:close(optionsDialog)
                                        end,
                                    },
                                },
                                {
                                    {
                                        text = _("Cancel"),
                                        callback = function()
                                            UIManager:close(optionsDialog)
                                        end,
                                    },
                                },
                            },
                        })
                        UIManager:show(optionsDialog)
                    end,
                })
            end
        end
        addSelectedTags(settingValue, excludeSettingValue, "✓ ", _("Move to exclude filter"))
        addSelectedTags(excludeSettingValue, settingValue, "× ", _("Move to include filter"))

        return menu_items
    end

    self.menuWidget:goDownInMenu(title, refresh())
end

function CustomFilterMenu:tagSearchSelectionWidget(title, results, setting, refresh, kind)
    local rows = {}
    for _, tag in ipairs(results) do
        local row = toggleRow(self, setting, tag.name, tag.name, refresh)
        row.hold_callback = function()
            require("ao3lib.ui.tag_actions").show(self.fanfic, kind, tag.name)
        end
        rows[#rows + 1] = row
    end
    self.menuWidget:goDownInMenu(title, rows, _("Tap to include, tap again to exclude"))
end

function CustomFilterMenu:filterMenuRows()
    return {
        {
            text = _("Work Info filters") .. " \u{23F5}",
            callback = function()
                self:workInfoSubmenu()
            end,
        },
        {
            text = _("Work Tags filters") .. " \u{23F5}",
            callback = function()
                self:workTagsSubmenu()
            end,
        },
        {
            text = _("Work Stats filters") .. " \u{23F5}",
            callback = function()
                self:workStatSubmenu()
            end,
        },
        {
            text = _("Search Order filters") .. " \u{23F5}",
            callback = function()
                self:workOrderSubmenu()
            end,
        },
        {
            text = "\u{2193} " .. _("Save current filter"),
            callback = function()
                self:saveFilter()
            end,
        },
        {
            text = "\u{f002} " .. _("Execute Search"),
            callback = function()
                self:executeSearch()
            end,
        },
    }
end
function CustomFilterMenu:createFilter()
    self.filter = {}
    self.current_filter = nil
    self.menuWidget:goDownInMenu(_("Create filter"), self:filterMenuRows())
end

function CustomFilterMenu:editFilter(filter, key)
    local normalized = require("ao3lib.ui.saved_searches").normalize(filter.parameters)
    self.filter = deepcopy(normalized)
    self.current_filter = filter
    local filterMenuOptions = self:filterMenuRows()
    if filter.title and filter.title ~= "" then
        table.remove(filterMenuOptions, 5)
        table.insert(filterMenuOptions, 5, {
            text = "\u{2193} " .. _("Save as current filter"),
            callback = function()
                local dialog
                dialog = ButtonDialog:new({
                    title = T(_("Do you want to overwrite the filter '%1'?"), filter.title),
                    buttons = {
                        {
                            {
                                text = _("Cancel"),
                                callback = function()
                                    UIManager:close(dialog)
                                end,
                            },
                            {
                                text = _("Overwrite"),
                                callback = function()
                                    UIManager:close(dialog)
                                    self:overwriteFilter(filter, key)
                                end,
                            },
                        },
                    },
                })
                UIManager:show(dialog)
            end,
        })
        table.insert(filterMenuOptions, 6, {
            text = "\u{2193} " .. _("Save as new filter"),
            callback = function()
                self:saveFilter()
            end,
        })
        local Icons = require("ao3lib.ui.filter_icons")
        local iconRow = Icons.decorate({}, filter, _("Choose icon…"))
        iconRow.callback = function()
            Icons.chooseIcon(Config, key or filter.title, function(icon)
                filter.icon = icon
                Icons.decorate(iconRow, filter, _("Choose icon…"))
                self.menuWidget:updateMenuBack(1, nil, self.refreshSearchRows(), nil)
                self.menuWidget:updateItems()
            end)
        end
        table.insert(filterMenuOptions, 5, iconRow)
        self.menuWidget:goDownInMenu(T(_("Edit filter: %1"), filter.title), filterMenuOptions)
    else
        self.menuWidget:goDownInMenu(_("Create filter"), filterMenuOptions)
    end
end

function CustomFilterMenu:overwriteFilter(filter, key)
    local filters = require("ao3lib.ui.saved_searches").saved(Config)
    local saved = filters[key or filter.title] or { title = filter.title, icon = filter.icon }
    saved.parameters = deepcopy(self.filter)
    filters[key or filter.title] = saved
    Config:saveSetting("saved_filters", filters)
    UIManager:show(InfoMessage:new({ text = T(_('Filter "%1" has been overwritten'), filter.title) }))
    self.menuWidget:updateMenuBack(1, nil, self.refreshSearchRows(), nil)
end

function CustomFilterMenu:saveFilter(source, on_saved)
    Widgets.textInput({
        title = source and _("Name the duplicate filter") or _("Enter title to save filter under"),
        input = source and source.title,
        confirm_text = _("Save"),
        trim = true,
        submit = function(title)
            if title == "" then return false end
            local filters = require("ao3lib.ui.saved_searches").saved(Config)
            local used = filters[title]
            for _, item in pairs(filters) do
                if type(item) == "table" and item.title == title then
                    used = true
                    break
                end
            end
            if used then
                UIManager:show(
                    InfoMessage:new({ text = T(_('Title "%1" is already being used, enter different title'), title) })
                )
                return false
            end
            local saved = { title = title, parameters = deepcopy(source and source.parameters or self.filter) }
            local original = source or self.current_filter
            if original then saved.icon = original.icon end
            filters[title] = saved
            Config:saveSetting("saved_filters", filters)
            UIManager:show(InfoMessage:new({ text = T(_('Filter "%1" has been saved'), title) }))
            if on_saved then
                on_saved()
            else
                self.menuWidget:updateMenuBack(1, nil, self.refreshSearchRows(), nil)
            end
        end,
    })
end

local function filterRow(label, summary, callback)
    return {
        text_func = function()
            return T(_("%1: %2"), label, summary() or _("Any"))
        end,
        callback = callback,
    }
end

local function tagRow(self, label, setting, callback, kind)
    return filterRow(label, function()
        local names = {}
        local function append(values, prefix)
            for __, value in ipairs(values or {}) do
                local name = kind and _(Taxonomy.name(kind, value) or value) or value
                names[#names + 1] = prefix .. name
            end
        end
        append(self.filter[setting], "")
        append(self.filter["exclude_" .. setting], "-")
        if #names > 0 then return table.concat(names, ", ") end
    end, callback)
end

local function choiceRow(self, label, setting, title, options, default)
    return filterRow(label, function()
        local value = self.filter[setting] or default
        if value ~= nil then value = tostring(value) end
        for _, option in ipairs(options) do
            if option.value == value or (option.alias and option.alias == value) then return option.text end
        end
    end, function()
        self:selectionWidget(title, options, setting)
    end)
end

local function inputRow(self, label, setting, title, default)
    return filterRow(label, function()
        return self.filter[setting] or default
    end, function()
        self:textboxWidget(title, setting)
    end)
end

function CustomFilterMenu:workTagsSubmenu()
    local function optionRow(label, setting, title, kind)
        return tagRow(self, label, setting, function()
            self:checkboxWidget(title, kind, setting)
        end, kind)
    end
    local ratings = { { text = _("Any") } }
    for __, option in ipairs(Taxonomy.options.Rating) do
        ratings[#ratings + 1] = { text = _(option.name), value = option.id }
    end
    self.menuWidget:goDownInMenu(_("Create filter: Work Tags"), {
        tagRow(self, _("Fandoms"), "fandom_names", function()
            self:selectFandoms()
        end),
        choiceRow(self, _("Rating"), "rating", _("Select Rating"), ratings),
        optionRow(_("Warnings"), "warnings", _("Select warnings"), "Warning"),
        optionRow(_("Categories"), "categories", _("Select categories"), "Category"),
        tagRow(self, _("Characters"), "characters", function()
            self:tagSelectionWidget(_("Select character tags"), "Character", "characters")
        end),
        tagRow(self, _("Relationships"), "relationships", function()
            self:tagSelectionWidget(_("Select relationship tags"), "Relationship", "relationships")
        end),
        tagRow(self, _("Additional Tags"), "additional_tags", function()
            self:selectAdditionalTags()
        end),
    })
end

function CustomFilterMenu:workInfoSubmenu()
    local function dateRow(label, setting)
        return filterRow(label, function()
            return self.filter[setting]
        end, function()
            self:showDatePicker(setting)
        end)
    end
    self.menuWidget:goDownInMenu(_("Create filter: Work Info"), {
        inputRow(self, _("Title"), "work_title", _("Work title")),
        choiceRow(self, _("Completion status"), "completion_status", _("Select completion status"), {
            { text = _("All works") },
            { text = _("Complete works only"), value = "T" },
            { text = _("Works in progress only"), value = "F" },
        }),
        choiceRow(self, _("Crossovers"), "crossovers", _("Select crossover filter"), {
            { text = _("Include crossovers") },
            { text = _("Exclude crossovers"), value = "F" },
            { text = _("Only crossovers"), value = "T" },
        }),
        choiceRow(self, _("Single Chapter"), "single_chapter", _("Select chapter count filter"), {
            { text = _("All works") },
            { text = _("Single chapter works only"), value = "1" },
        }),
        filterRow(_("Word Count"), function()
            return self.filter.word_count
        end, function()
            self:selectWordCount()
        end),
        inputRow(self, _("Language"), "language_id", _("Enter language ID (e.g. en for English, es for Spanish)")),
        dateRow(_("Date Updated from"), "date_from"),
        dateRow(_("Date Updated to"), "date_to"),
    })
end

function CustomFilterMenu:workStatSubmenu()
    local function rangeRow(label, setting)
        return inputRow(
            self,
            label,
            setting,
            T(_("%1 (amount or <amount or >amount or min-max)"), label),
            _("any amount")
        )
    end
    self.menuWidget:goDownInMenu(_("Create filter: Work Stats"), {
        rangeRow(_("Hits"), "hits"),
        rangeRow(_("Kudos"), "kudos"),
        rangeRow(_("Comments"), "comments"),
        rangeRow(_("Bookmarks"), "bookmarks"),
    })
end

function CustomFilterMenu:workOrderSubmenu()
    self.menuWidget:goDownInMenu(_("Create filter: Search Order"), {
        choiceRow(self, _("Sort By"), "sort_by", _("Select value to sort by"), {
            { text = _("Author"), value = "authors_to_sort_on" },
            { text = _("Title"), value = "title_to_sort_on" },
            { text = _("Date Posted"), value = "created_at" },
            { text = _("Date Updated"), value = "revised_at" },
            { text = _("Word Count"), value = "word_count" },
            { text = _("Hits"), value = "hits" },
            { text = _("Kudos"), value = "kudos_count" },
            { text = _("Comments"), value = "comment_count", alias = "comments_count" },
            { text = _("Bookmarks"), value = "bookmarks_count" },
        }, "revised_at"),
        choiceRow(self, _("Sort direction"), "sort_direction", _("Select sort direction"), {
            { text = _("Ascending"), value = "asc" },
            { text = _("Descending"), value = "desc" },
        }, "desc"),
    })
end

function CustomFilterMenu:selectWordCount()
    local value = tostring(self.filter.word_count or "")
    local minimum, maximum
    local range = value:match("^(%d+)%-(%d+)$")
    if range then
        minimum, maximum = value:match("^(%d+)%-(%d+)$")
    elseif value:match("^>%d+$") then
        minimum = tostring((tonumber(value:sub(2)) or 1) + 1)
    elseif value:match("^<%d+$") then
        maximum = tostring((tonumber(value:sub(2)) or 1) - 1)
    elseif value:match("^%d+$") then
        minimum, maximum = value, value
    end
    local dialog
    dialog = MultiInputDialog:new({
        title = _("Word count"),
        fields = {
            { text = minimum or "", hint = _("Minimum"), input_type = "number" },
            { text = maximum or "", hint = _("Maximum"), input_type = "number" },
        },
        buttons = {
            {
                {
                    text = _("Cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Clear"),
                    callback = function()
                        self.filter.word_count = nil
                        self.menuWidget:updateItems()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Apply"),
                    is_enter_default = true,
                    callback = function()
                        local fields = dialog:getFields()
                        local low_text, high_text = fields[1] or "", fields[2] or ""
                        local low, high = tonumber(low_text), tonumber(high_text)
                        if low_text ~= "" and (not low or low < 0 or low % 1 ~= 0) then
                            UIManager:show(
                                InfoMessage:new({ text = _("Enter a whole number for the minimum word count.") })
                            )
                            return
                        end
                        if high_text ~= "" and (not high or high < 0 or high % 1 ~= 0) then
                            UIManager:show(
                                InfoMessage:new({ text = _("Enter a whole number for the maximum word count.") })
                            )
                            return
                        end
                        if low and high and low > high then
                            UIManager:show(InfoMessage:new({ text = _("Minimum word count must not exceed maximum.") }))
                            return
                        end
                        if low and high then
                            self.filter.word_count = low .. "-" .. high
                        elseif low then
                            self.filter.word_count = low == 0 and nil or ">" .. (low - 1)
                        elseif high then
                            self.filter.word_count = "<" .. (high + 1)
                        else
                            self.filter.word_count = nil
                        end
                        self.menuWidget:updateItems()
                        UIManager:close(dialog)
                    end,
                },
            },
        },
    })
    UIManager:show(dialog)
end

function CustomFilterMenu:showDatePicker(setting)
    local DateTimeWidget = require("ui/widget/datetimewidget")
    local today = os.date("*t")
    local date = self.filter[setting] or string.format("%04d-%02d-%02d", today.year, today.month, today.day)
    local year, month, day = date:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    local picker
    picker = DateTimeWidget:new({
        year = tonumber(year) or today.year,
        month = tonumber(month) or today.month,
        day = tonumber(day) or today.day,
        year_min = 2000,
        year_max = today.year,
        title_text = setting == "date_from" and _("Date Updated from") or _("Date Updated to"),
        ok_text = _("Set date"),
        extra_text = _("Clear date"),
        keep_shown_on_apply = true,
        extra_callback = function()
            self.filter[setting] = nil
            self.menuWidget:updateItems()
            picker:onClose()
        end,
        callback = function(selected)
            self.filter[setting] = string.format("%04d-%02d-%02d", selected.year, selected.month, selected.day)
            self.menuWidget:updateItems()
            picker:onClose()
        end,
    })
    UIManager:show(picker)
end

function CustomFilterMenu:selectFandoms()
    self:tagSelectionWidget(_("Select fandoms"), "Fandom", "fandom_names")
end

function CustomFilterMenu:selectAdditionalTags()
    self:tagSelectionWidget(_("Select additional tags"), "Freeform", "additional_tags")
end

-- Execute the search with the crafted filter
function CustomFilterMenu:executeSearch(submitted, conflict_confirmed, disable_blacklist)
    local f = deepcopy(submitted or self.filter or {})
    if not conflict_confirmed then
        local conflicts = require("ao3lib.library.blacklist").conflicts(f)
        if #conflicts > 0 then
            local dialog
            local function choose(disable)
                UIManager:close(dialog)
                self:executeSearch(f, true, disable)
            end
            dialog = require("ui/widget/buttondialog"):new({
                title = _("These included tags are also on your blacklist:") .. "\n\n" .. table.concat(conflicts, "\n"),
                buttons = {
                    {
                        {
                            text = _("Disable blacklist for this search"),
                            callback = function()
                                choose(true)
                            end,
                        },
                    },
                    {
                        {
                            text = _("Search with blacklist"),
                            callback = function()
                                choose(false)
                            end,
                        },
                    },
                    {
                        {
                            text = _("Cancel"),
                            callback = function()
                                UIManager:close(dialog)
                            end,
                        },
                    },
                },
            })
            UIManager:show(dialog)
            return
        end
    end
    if Network.defer(function()
        self:executeSearch(f, conflict_confirmed, disable_blacklist)
    end) then
        return
    end
    Network.schedule(0, function()
        local function join(values)
            return values and #values > 0 and table.concat(values, ",") or nil
        end
        local excluded = {}
        for _, field in ipairs({
            "exclude_fandom_names",
            "exclude_characters",
            "exclude_relationships",
            "exclude_additional_tags",
        }) do
            for _, value in ipairs(f[field] or {}) do
                excluded[#excluded + 1] = value
            end
        end
        local function excludeOptions(kind, values)
            for _, id in ipairs(values or {}) do
                local name = Taxonomy.name(kind, id)
                if name then excluded[#excluded + 1] = name end
            end
        end
        excludeOptions("Warning", f.exclude_warnings)
        excludeOptions("Category", f.exclude_categories)
        if not disable_blacklist then excluded = require("ao3lib.library.blacklist").exclusions(excluded) end
        local parameters = {
            ["work_search[title]"] = f.work_title,
            ["work_search[complete]"] = f.completion_status,
            ["work_search[crossover]"] = f.crossovers,
            ["work_search[single_chapter]"] = f.single_chapter,
            ["work_search[word_count]"] = f.word_count,
            ["work_search[language_id]"] = f.language_id,
            ["work_search[date_from]"] = f.date_from,
            ["work_search[date_to]"] = f.date_to,
            ["work_search[fandom_names]"] = join(f.fandom_names),
            ["work_search[rating_ids]"] = f.rating,
            ["work_search[archive_warning_ids][]"] = f.warnings,
            ["work_search[category_ids][]"] = f.categories,
            ["work_search[character_names]"] = join(f.characters),
            ["work_search[relationship_names]"] = join(f.relationships),
            ["work_search[freeform_names]"] = join(f.additional_tags),
            ["work_search[hits]"] = f.hits,
            ["work_search[kudos_count]"] = f.kudos,
            ["work_search[comments_count]"] = f.comments,
            ["work_search[bookmarks_count]"] = f.bookmarks,
            ["work_search[sort_column]"] = f.sort_by or "revised_at",
            ["work_search[sort_direction]"] = f.sort_direction or "desc",
        }
        if #excluded > 0 then parameters["work_search[excluded_tag_names]"] = table.concat(excluded, ",") end
        local success, results, nextPage = self.fanfic:executeSearch(parameters)
        -- The result-page adapter already displayed the specific server error.
        if not success then return end
        self.fanfic:onShowFanficBrowser(results, nextPage, nil, { blacklist = not disable_blacklist })
    end)
end

return CustomFilterMenu
