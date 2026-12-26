local Parser = require("ao3lib.ao3.parser")
local Config = require("ao3lib.core.config")
local logger = require("ao3lib.core.logger")
local M = {}

-- KOReader indexes descendants as unordered sets. Avoid building and
-- intersecting whole subtrees for simple lookups, retaining document order.
local function before(a, b)
    return a.index < b.index
end

local function firstClass(root, class, tag)
    if not root.deeperclasses then return root:select((tag or "") .. "." .. class)[1] end
    local first
    for node in pairs(root.deeperclasses[class] or {}) do
        if (not tag or node.name == tag) and (not first or node.index < first.index) then first = node end
    end
    return first
end

local function links(root)
    if not root.deeperelements then return root:select("a") end
    local result = {}
    for link in pairs(root.deeperelements.a or {}) do
        result[#result + 1] = link
    end
    if #result > 1 then table.sort(result, before) end
    return result
end

local function tagGroups(root, class)
    if not root.deeperclasses then return root:select(".tags > ." .. class) end
    local result = {}
    for group in pairs(root.deeperclasses[class] or {}) do
        for _, parent_class in ipairs(group.parent.classes) do
            if parent_class == "tags" then
                result[#result + 1] = group
                break
            end
        end
    end
    if #result > 1 then table.sort(result, before) end
    return result
end

function M.parseWorkSearchResults(root)
    local started = logger.isPerformance() and logger.nowMs()
    Parser.validate(root, "#main")
    local works = { total = Parser.parseWorkCount(root) }
    local elements = root:select("li.work")
    local listed = started and logger.nowMs()
    local timing = started and { selectors = 0, tags = 0, details = 0, text = 0, series = 0, stats = 0 }
    local count = 1

    for _, element in ipairs(elements) do
        local work = M.parseWorkElement(element, timing, root.compact_tags)
        -- Keep unavailable entries in their AO3 result slots so numbered
        -- jumps and neighbouring result batches cannot shift their indices.
        table.insert(works, count, work or { is_unavailable = true })
        count = count + 1
    end

    if timing then
        local finished = logger.nowMs()
        logger.perf(
            "work list: works=%d total_ms=%.2f list_ms=%.2f metadata_ms=%.2f selectors_ms=%.2f tags_ms=%.2f details_ms=%.2f text_ms=%.2f series_ms=%.2f stats_ms=%.2f",
            #works,
            finished - started,
            listed - started,
            finished - listed,
            timing.selectors,
            timing.tags,
            timing.details,
            timing.text,
            timing.series,
            timing.stats
        )
    end
    return works
end

-- AO3 lists each membership separately: a work can belong to several series.
function M.parseWorkSeries(root)
    if root.deeperclasses and not root.deeperclasses.series then return {} end
    local rows = root:select("ul.series > li")
    local positions = root:select("dd.series .position")
    if #positions == 0 then positions = root:select("dd.series") end
    local out, seen = {}, {}
    local function collect(items)
        for _, row in ipairs(items) do
            local plain = Parser.parseFromHTML(row:getcontent())
            local position = plain:match("^%s*Part%s+([%d%.]+)%s+of%s")
            for _, link in ipairs(links(row)) do
                local id = (link.attributes.href or ""):match("/series/(%d+)")
                if id and not seen[id] then
                    local title = Parser.parseFromHTML(link:getcontent())
                    if title ~= "" then
                        seen[id] = true
                        out[#out + 1] = { id = tonumber(id), title = title, position = position }
                    end
                end
            end
        end
    end
    collect(rows)
    collect(positions)
    return out
end

local function workTitle(element)
    if not element then return "Unknown title" end
    return Parser.unescapeText(element:getcontent():gsub("<[^>]+>", ""):gsub("^%s*(.-)%s*$", "%1"))
end

local function workSummary(element)
    return element and Parser.parseFromHTML(element:getcontent()) or "No summary available"
end

local function credits(authors, gifts, empty)
    local names, accounts, recipients = {}, {}, {}
    for _, author in ipairs(authors) do
        local account = (author.attributes.href or ""):match("/users/([%w_%-]+)/")
        if account then accounts[#accounts + 1] = account end
        names[#names + 1] = Parser.unescapeText(author:getcontent())
    end
    for _, gift in ipairs(gifts) do
        recipients[#recipients + 1] = Parser.unescapeText(gift:getcontent())
    end
    local author = #names > 0 and table.concat(names, ", ") or empty
    local gifted_to = #recipients > 0 and table.concat(recipients, ", ") or empty
    return author, accounts, gifted_to
end

local function linkNames(groups, selector)
    local names = {}
    for _, group in ipairs(groups) do
        for _, link in ipairs(selector == "a" and links(group) or group:select(selector)) do
            names[#names + 1] = Parser.unescapeText(link:getcontent())
        end
    end
    return names
end

local function listingTags(groups, compact, freeforms)
    local names = {}
    for _, group in ipairs(groups) do
        if compact and group.attributes["data-ao3lib-tags"] == "1" then
            for label in group:getcontent():gmatch("[^\n]+") do
                local value = freeforms and Parser.parseFromHTML(label) or Parser.unescapeText(label)
                if value ~= "" or not freeforms then names[#names + 1] = value end
            end
        elseif freeforms then
            local values, hidden = Parser.parseTagLinks(links(group))
            if hidden then return {}, true end
            for _, value in ipairs(values) do
                names[#names + 1] = value
            end
        else
            for _, link in ipairs(links(group)) do
                names[#names + 1] = Parser.unescapeText(link:getcontent())
            end
        end
    end
    return names, false
end

local function statistic(root, selector, fallback)
    local class = selector:match("^dd%.(%w+)$")
    local element
    if class then
        element = firstClass(root, class, "dd")
    else
        element = root:select(selector)[1]
    end
    return element and Parser.unescapeText(element:getcontent():gsub("<[^>]+>", "")) or fallback or "0"
end

local function record(timing, stage, started)
    local now = logger.nowMs()
    timing[stage] = timing[stage] + now - started
    return now
end

function M.parseWorkElement(element, timing, compact)
    local mark = timing and logger.nowMs()
    local titleElement = element:select("h4.heading > a")[1] or element:select("h4.heading")[1]
    local restrictedElement = element:select("img[title='Restricted']")[1]
    local authorElements = element:select(".heading > a[rel='author']")
    local giftElements = element:select(".heading > a[href$='/gifts']")
    local summaryElement = firstClass(element, "summary")
    local tagsElement = tagGroups(element, "freeforms")
    local relationshipsElement = tagGroups(element, "relationships")
    local charactersElement = tagGroups(element, "characters")
    local fandomsElement = firstClass(element, "fandoms")
    local dateElement = firstClass(element, "datetime")
    local languageElement = firstClass(element, "language", "dd")
    local wordsElement = firstClass(element, "words", "dd")

    local ratingElement = firstClass(element, "rating")
    local categoryElement = firstClass(element, "category")
    local iswipElement = firstClass(element, "iswip")

    if timing then mark = record(timing, "selectors", mark) end
    if titleElement then
        -- Extract the work ID from the href attribute
        local href = titleElement.attributes.href or ""
        local id = tonumber(href:match("/works/(%d+)")) -- Extract the numeric ID and convert to number
        local isRestricted = restrictedElement and true or false -- Set to true if restrictedElement exists, otherwise false

        local tags, tags_hidden = listingTags(tagsElement, compact, true)
        local relationships = listingTags(relationshipsElement, compact)
        local characters = listingTags(charactersElement, compact)
        local warnings, warnings_hidden =
            Parser.parseArchiveWarnings(element, element:select(".tags > .warnings strong > a"))

        local fandoms = linkNames({ fandomsElement }, "a")

        if timing then mark = record(timing, "tags", mark) end
        local date = dateElement and Parser.unescapeText(dateElement:getcontent()) or "N/A"
        local language = languageElement and Parser.unescapeText(languageElement:getcontent()) or "N/A"
        local words = wordsElement and Parser.unescapeText(wordsElement:getcontent()) or "N/A"
        local chapters = statistic(element, "dd.chapters", "N/A")
        local rating = ratingElement and ratingElement.attributes["title"] or "N/A"
        local category = categoryElement and categoryElement.attributes["title"] or "N/A"
        local iswip = iswipElement and iswipElement.attributes["title"] or "N/A"
        local author, author_accounts, gifted_to = credits(authorElements, giftElements)
        local tag_names = tags
        local tags = #tags > 0 and table.concat(tags, ", ") or "N/A"

        if timing then mark = record(timing, "details", mark) end
        local summary = workSummary(summaryElement)
        local title = workTitle(titleElement)

        if timing then mark = record(timing, "text", mark) end
        local series = M.parseWorkSeries(element)
        if timing then mark = record(timing, "series", mark) end

        -- Create the work object
        local work = {
            id = id,
            title = title,
            rating = rating,
            category = category,
            iswip = iswip,
            link = Config:readSetting("AO3_domain") .. href,
            author = author,
            author_accounts = author_accounts,
            gifted_to = gifted_to,
            series = series,
            summary = summary,
            tags = tags,
            tag_names = tag_names,
            tags_hidden = tags_hidden,
            warnings_hidden = warnings_hidden,
            relationships = relationships or {},
            characters = characters or {},
            warnings = warnings or {},
            fandoms = fandoms or {},
            date = date,
            language = language,
            words = words,
            chapters = chapters,
            hits = statistic(element, "dd.hits"),
            comments = statistic(element, "dd.comments"),
            kudos = statistic(element, "dd.kudos"),
            bookmarks = statistic(element, "dd.bookmarks"),
            is_restricted = isRestricted, -- Add the restricted status
        }

        if timing then record(timing, "stats", mark) end
        return work
    end
    return nil
end

function M.parseWorkPage(root)
    Parser.validate(root, "#workskin .title")
    -- Extract metadata
    local titleElement = root:select(".title")[1]
    local authorElements = root:select("a[rel='author']")
    local giftElements = root:select(".associations > li > a[href$='/gifts']")
    local summaryElement = root:select(".summary > blockquote")[1]
    local tagsElement = root:select(".freeform > ul")[1]
    local relationshipsElement = root:select(".relationship > ul")[1]
    local charactersElement = root:select(".character > ul")[1]
    local epubElement = root:select(".download > .expandable > li > a")
    local ratingElement = root:select(".rating > ul > li > a")[1]
    local categoryElement = root:select(".category > ul > li > a")[1]
    local iswipElement = root:select("dt.status")[1]

    -- Extract logged in metadata
    local markedForLaterElement = root:select(".mark > form > button")[1]
    local subscriptionFormElement = root:select(".subscribe > form")[1]
    local bookmarkFormElement = root:select("#bookmark-form > form")[1]

    -- Extract additional metadata
    local fandomElement = root:select(".fandom > ul")[1]
    local publishedElement = root:select("dd.published")[1]
    local updatedElement = root:select("dd.status")[1]

    local languageElement = root:select("dd.language")[1]

    local wordCountElement = root:select("dd.words")[1]
    local chapterIDElements = root:select("#chapter_index > li > form > p > select > option")

    -- Detail pages use empty strings for missing credits, listings use nil.
    local author, author_accounts, gifted_to = credits(authorElements, giftElements, "")
    local title = workTitle(titleElement)
    local summary = workSummary(summaryElement)

    local chapterData = {}
    if chapterIDElements then
        for __, option in pairs(chapterIDElements) do
            if option.attributes.value then
                table.insert(
                    chapterData,
                    { id = option.attributes.value, #chapterData + 1, name = option:getcontent() }
                )
            end
        end
    end

    if #chapterData == 0 then
        local chapter_title_elements = root:select(".chapter.preface.group > h3.title")
        for _, chapter_title_element in pairs(chapter_title_elements) do
            local content = chapter_title_element:getcontent()
            local chapter_title = string.match(content, "</a>:%s*(.+)") or ("Chapter " .. (#chapterData + 1))
            local chapter_id = string.match(content, "/chapters/(%d+)")
            table.insert(
                chapterData,
                { id = chapter_id, #chapterData + 1, name = tostring(#chapterData + 1) .. ". " .. chapter_title }
            )
        end
    end

    local tags, tags_hidden = Parser.parseTagLinks(tagsElement and tagsElement:select("a") or {})

    local relationships = linkNames({ relationshipsElement }, "li > a")
    local characters = linkNames({ charactersElement }, "li > a")
    local warnings, warnings_hidden = Parser.parseArchiveWarnings(root, root:select(".warning > ul a"))

    local fandoms = linkNames({ fandomElement }, "li > a")
    local publishedDate = publishedElement and Parser.unescapeText(publishedElement:getcontent()) or "Unknown date"
    local updatedDate = updatedElement and Parser.unescapeText(updatedElement:getcontent()) or "Unknown date"
    local chapters = statistic(root, "dd.chapters", "Unknown chapters")
    local language = languageElement and Parser.unescapeText(languageElement:getcontent()) or "Unknown language"

    -- Missing controls are common on public pages. Only a recognized
    -- create action confirms that the current account has no entry.
    local markedForLater, subscriptionID, bookmarkID
    if markedForLaterElement then
        local label = Parser.parseFromHTML(markedForLaterElement:getcontent())
        if label == "Mark as Read" then
            markedForLater = true
        elseif label == "Mark for Later" then
            markedForLater = false
        end
    end
    if subscriptionFormElement then
        local attrs = subscriptionFormElement.attributes or {}
        subscriptionID = (attrs.id or ""):match("^edit_subscription_(%d+)$")
            or (attrs.action or ""):match("^/users/[^/]+/subscriptions/(%d+)/?$")
        if
            not subscriptionID
            and (attrs.id == "new_subscription" or (attrs.action or ""):match("^/users/[^/]+/subscriptions/?$"))
        then
            subscriptionID = false
        end
    end
    if bookmarkFormElement then
        local action = (bookmarkFormElement.attributes or {}).action or ""
        bookmarkID = action:match("^/bookmarks/(%d+)/?$")
        if action:match("^/works/%d+/bookmarks/?$") then bookmarkID = false end
    end

    local bookmarkContent = {}

    local bookmarkNotesElement = root:select("#bookmark_notes")[1]
    bookmarkContent.notes = bookmarkNotesElement and Parser.parseFromHTML(bookmarkNotesElement:getcontent()) or ""

    local bookmarkTagElement = root:select("#bookmark_tag_string")[1]
    bookmarkContent.tags = bookmarkTagElement and bookmarkTagElement.attributes and bookmarkTagElement.attributes.value
        or ""

    local bookmarkCollectionElement = root:select("#bookmark_collection_names")[1]
    bookmarkContent.collections = bookmarkCollectionElement
            and bookmarkCollectionElement.attributes
            and bookmarkCollectionElement.attributes.value
        or ""

    local bookmarkPrivElement = root:select("#bookmark_private")[1]
    bookmarkContent.private = bookmarkPrivElement
            and bookmarkPrivElement.attributes
            and bookmarkPrivElement.attributes.checked == "checked"
        or false

    local bookmarkRecElement = root:select("#bookmark_rec")[1]
    bookmarkContent.rec = bookmarkRecElement
            and bookmarkRecElement.attributes
            and bookmarkRecElement.attributes.checked == "checked"
        or false

    -- Extract available download links
    local epub_link, html_link
    for _, e in ipairs(epubElement) do
        if Parser.unescapeText(e:getcontent()):lower() == "epub" then
            epub_link = e.attributes.href:match("^https?://") and e.attributes.href
                or Config:readSetting("AO3_domain") .. e.attributes.href
        elseif Parser.unescapeText(e:getcontent()):lower() == "html" then
            html_link = e.attributes.href:match("^https?://") and e.attributes.href
                or Config:readSetting("AO3_domain") .. e.attributes.href
        end
    end

    local wordcount = wordCountElement and wordCountElement:getcontent():gsub(",", "") or "unknown"

    local iswip = iswipElement and iswipElement:getcontent():gsub(":", "") -- Remove colon
    if iswip == "Completed" then
        iswip = "Complete"
    elseif iswip == "Updated" then
        iswip = "Work in Progress"
    end

    -- Return metadata as a table
    local work = {
        title = title,
        author = author,
        author_accounts = author_accounts,
        gifted_to = gifted_to,
        chapterData = chapterData,
        series = M.parseWorkSeries(root),
        summary = summary,
        tags = #tags > 0 and table.concat(tags, ", ") or "No tags available",
        tag_names = tags,
        relationships = relationships or {},
        characters = characters or {},
        warnings = warnings or {},
        warnings_hidden = warnings_hidden,
        tags_hidden = tags_hidden,
        fandoms = fandoms or {},
        published = publishedDate,
        updated = updatedDate,
        wordcount = wordcount,
        chapters = chapters,
        language = language,
        epub_link = epub_link or nil,
        html_link = html_link,
        hits = statistic(root, "dd.hits"),
        kudos = statistic(root, "dd.kudos"),
        comments = statistic(root, "dd.comments"),
        bookmarks = statistic(root, "dd.bookmarks > a"),
        rating = ratingElement and ratingElement:getcontent(),
        category = categoryElement and categoryElement:getcontent(),
        iswip = iswip,
        markedForLater = markedForLater,
        subscriptionID = subscriptionID,
        bookmarkID = bookmarkID,
        bookmarkContent = bookmarkFormElement and bookmarkContent or nil,
    }

    return work
end

function M.parseAccountHistory(root, marked_for_later)
    local works = M.parseWorkSearchResults(root)
    if marked_for_later then
        for _, work in ipairs(works) do
            if work.id then work.markedForLater = true end
        end
    end
    works.total = works.total or -1
    return works
end

function M.parseTagWorks(root, page)
    local works = M.parseWorkSearchResults(root)
    -- Some tag listings have no parseable result count. Use AO3's own
    -- pagination controls to detect the end, even when the last batch is full.
    local current = root:select("ol.pagination .current")[1]
    local shown_page = current and tonumber(current:getcontent())
    if
        (shown_page and shown_page ~= page)
        or (page > 1 and not shown_page and #root:select("ol.pagination") == 0 and #works > 0)
    then
        return nil
    end
    works.last_page = #root:select("ol.pagination li.next a") == 0
    return works
end

function M.parseHiddenTags(fragment, kind)
    local root = Parser.parseHTML(fragment)
    local links = root:select("li." .. kind .. " a.tag")
    local tags = {}
    for _, link in ipairs(links) do
        tags[#tags + 1] = Parser.parseFromHTML(link:getcontent())
    end
    return tags
end

return M
