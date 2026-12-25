local T = require("ffi/util").template
local _ = require("gettext")
local Network = require("ao3lib.ao3.network")
local UI = require("ui/uimanager")
local escape = require("ao3lib.core.html").escape
local M = {}
function M.html(collection, handlers)
    if not collection then return "<p>" .. escape(_("No collections found.")) .. "</p>", {} end
    handlers = handlers or {}
    local format = require("ao3lib.core.format").integer
    local extra = {}
    if collection.subcollection_count ~= nil then
        extra[#extra + 1] = format(collection.subcollection_count) .. " " .. _("subcollections")
    end
    if collection.prompt_count ~= nil then
        extra[#extra + 1] = format(collection.prompt_count) .. " " .. _("prompts")
    end
    local info = {
        id = collection.id,
        title = collection.title,
        author = collection.author,
        authors = collection.authors,
        summary = collection.summary,
        tags = collection.tags,
        work_count = collection.work_count,
        bookmark_count = collection.bookmark_count,
        updated = collection.date_posted,
    }
    local author = collection.authors and #collection.authors > 0 and handlers.author or nil
    local html, actions, holds = require("ao3lib.ui.series_renderer").seriesHTML(info, handlers.bookmarks, {
        owner = handlers.owner,
        open = handlers.works,
        works = handlers.works,
        author = author,
        author_hold = handlers.author_hold,
        tag = handlers.tag and function(_, name)
            handlers.tag(name)
        end or nil,
        generic_tags = true,
        tag_label = _("Tags"),
        status = collection.type,
        extra_stats = extra,
    })
    local links = {}
    for i, action in ipairs(actions) do
        links[i] = { tap = action, hold = holds[i] }
    end
    return html:gsub("ao3%-action:", "ao3-comment:"), links
end
function M.openBookmarks(owner, collection)
    Network.run(function()
        local success, works, next_page = owner:getBookmarksFromCollection(collection.id)
        if success then owner:onShowFanficBrowser(works, next_page, collection.title) end
    end)
end
function M.open(owner, id, title)
    local Nav = require("ao3lib.ui.navigation")
    local identity = Nav.key("collection", id)
    if Nav.isCurrent(owner, identity) then return end
    if Network.defer(function()
        M.open(owner, id, title)
    end) then return end
    local result = require("ao3lib.ao3.client"):getCollectionInfo(id)
    if not result.success then
        UI:show(require("ui/widget/infomessage"):new({ text = result.error or _("Could not load collection.") }))
        return
    end
    local success, works, next_page = owner:getWorksFromCollection(id)
    if not success or Nav.isCurrent(owner, identity) then return end
    local collection = result.collection
    collection.title = collection.title or title
    if collection.work_count ~= nil then works.total = collection.work_count end
    owner:onShowFanficBrowser(works, next_page, collection.title, { identity = identity, collection_info = collection })
end
function M.show(owner, user)
    if Network.defer(function()
        M.show(owner, user)
    end) then return end
    local Markup = require("ao3lib.ui.work_markup")
    local function open(collection, bookmarks)
        Network.run(function()
            local ok, works, next_page
            if bookmarks then
                ok, works, next_page = owner:getBookmarksFromCollection(collection.id)
            else
                ok, works, next_page = owner:getWorksFromCollection(collection.id)
            end
            if ok then owner:onShowFanficBrowser(works, next_page, collection.title) end
        end)
    end
    return require("ao3lib.ui.comment_view").show(owner, {
        title = T(_("Collections: %1"), user.username),
        network = Network.run,
        fetch = function(page)
            return require("ao3lib.ao3.client"):getUserCollections(user.username, page)
        end,
        error = function(result)
            UI:show(require("ui/widget/infomessage"):new({ text = result.error or _("Could not load collections.") }))
        end,
        prepare = function(result)
            return result.collections or {}
        end,
        html = function(collection)
            return M.html(collection, collection and {
                owner = owner,
                works = function()
                    open(collection, false)
                end,
                bookmarks = function()
                    open(collection, true)
                end,
                tag = function(name)
                    require("ao3lib.ui.tag_actions").show(owner, nil, name)
                end,
            } or nil)
        end,
        css = Markup.css,
        hide_actions = true,
        item_pages = true,
    })
end
return M
