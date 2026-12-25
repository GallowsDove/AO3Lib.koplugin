local Parser = require("ao3lib.ao3.parser")
local Config = require("ao3lib.core.config")
local M = {}

function M.parseWorkSearchResults(root)
    Parser.validate(root, "#main")
    local works = { total = Parser.parseWorkCount(root) }
    local elements = root:select("li.work")
    local count = 1

    for _, element in ipairs(elements) do
        local work = M.parseWorkElement(element)
        -- Keep unavailable entries in their AO3 result slots so numbered
        -- jumps and neighbouring result batches cannot shift their indices.
        table.insert(works, count, work or { is_unavailable = true })
        count = count + 1
    end

    return works
end

-- AO3 lists each membership separately: a work can belong to several series.
function M.parseWorkSeries(root)
    local rows = root:select("ul.series > li")
    local positions = root:select("dd.series .position")
    if #positions == 0 then positions = root:select("dd.series") end
    local out, seen = {}, {}
    local function collect(items)
        for _, row in ipairs(items) do
            local plain = Parser.parseFromHTML(row:getcontent())
            local position = plain:match("^%s*Part%s+([%d%.]+)%s+of%s")
            for _, link in ipairs(row:select("a")) do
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
        for _, link in ipairs(group:select(selector)) do
            names[#names + 1] = Parser.unescapeText(link:getcontent())
        end
    end
    return names
end

local function statistic(root, selector, fallback)
    local element = root:select(selector)[1]
    return element and Parser.unescapeText(element:getcontent():gsub("<[^>]+>", "")) or fallback or "0"
end

function M.parseWorkElement(element)
    local titleElement = element:select("h4.heading > a")[1] or element:select("h4.heading")[1]
    local restrictedElement = element:select("img[title='Restricted']")[1]
    local authorElements = element:select(".heading > a[rel='author']")
    local giftElements = element:select(".heading > a[href$='/gifts']")
    local summaryElement = element:select(".summary")[1]
    local tagsElement = element:select(".tags > .freeforms")
    local relationshipsElement = element:select(".tags > .relationships")
    local charactersElement = element:select(".tags > .characters")
    local fandomsElement = element:select(".fandoms")[1]
    local dateElement = element:select(".datetime")[1]
    local languageElement = element:select("dd.language")[1]
    local wordsElement = element:select("dd.words")[1]

    local ratingElement = element:select(".rating")[1]
    local categoryElement = element:select(".category")[1]
    local iswipElement = element:select(".iswip")[1]

    if titleElement then
        -- Extract the work ID from the href attribute
        local href = titleElement.attributes.href or ""
        local id = tonumber(href:match("/works/(%d+)")) -- Extract the numeric ID and convert to number
        local isRestricted = restrictedElement and true or false -- Set to true if restrictedElement exists, otherwise false

        local tag_links = {}
        for _, tagset in ipairs(tagsElement or {}) do
            for _, tag in ipairs(tagset:select("a")) do
                tag_links[#tag_links + 1] = tag
            end
        end
        local tags, tags_hidden = Parser.parseTagLinks(tag_links)

        local relationships = linkNames(relationshipsElement, "a")
        local characters = linkNames(charactersElement, "a")
        local warnings, warnings_hidden =
            Parser.parseArchiveWarnings(element, element:select(".tags > .warnings strong > a"))

        local fandoms = linkNames({ fandomsElement }, "a")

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

        local summary = workSummary(summaryElement)
        local title = workTitle(titleElement)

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
            series = M.parseWorkSeries(element),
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

    -- Extract logged in metadata values
    local markedForLater = markedForLaterElement ~= nil
        and Parser.unescapeText(markedForLaterElement:getcontent()) == "Mark as Read"
    local subscriptionID = subscriptionFormElement
            and subscriptionFormElement.attributes
            and subscriptionFormElement.attributes.id:match("edit_subscription_(%d+)")
        or false
    local bookmarkID = bookmarkFormElement
            and bookmarkFormElement.attributes
            and bookmarkFormElement.attributes.action:match("/bookmarks/(%d+)")
        or false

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
        bookmarkContent = bookmarkContent,
    }

    return work
end

function M.parseAccountHistory(root)
    local works = M.parseWorkSearchResults(root)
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
