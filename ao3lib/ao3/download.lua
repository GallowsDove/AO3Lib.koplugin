local _ = require("gettext")
local T = require("ffi/util").template
local Config = require("ao3lib.core.config")
local Http = require("ao3lib.ao3.http")
local Session = require("ao3lib.ao3.session")
local DownloadFile = require("ao3lib.library.download_file")
local M = {}

local function native(url, partial, progress)
    if progress then progress(_("Downloading the EPUB from AO3…")) end
    return DownloadFile.stream(partial, function(sink, reset)
        return Http.request({
            url = url,
            stream = true,
            download_timeout = true,
            headers = { ["Accept"] = "application/epub+zip" },
            sink = sink,
            reset_sink = reset,
        }, Session)
    end)
end

local function fromHTML(source, partial, progress)
    if progress then progress(_("Downloading the HTML from AO3…")) end
    local fetch_failure
    local function fetch(url, is_image)
        assert(type(url) == "string" and url:match("^https?://"), _("Invalid HTML or image URL"))
        local chunks, size = {}, 0
        local result = Http.request({
            url = url,
            download_timeout = not is_image,
            sink = function(chunk)
                if chunk then
                    size = size + #chunk
                    assert(size <= 16 * 1024 * 1024, _("HTML or image exceeds 16 MiB"))
                    chunks[#chunks + 1] = chunk
                end
                return 1
            end,
        }, Session)
        if not result.success and not is_image then fetch_failure = result end
        assert(result.success, result.error or _("HTML download failed"))
        return table.concat(chunks)
    end
    local ok, missing = pcall(function()
        return require("ao3lib.library.html_epub").convert(
            fetch(source.html_link),
            partial,
            source.id,
            fetch,
            source.html_link,
            progress
        )
    end)
    if ok then return { success = true, missing_images = tonumber(missing) or 0 } end
    if type(missing) ~= "string" and require("ao3lib.ao3.background").isCancelled(missing) then error(missing, 0) end
    local failure = fetch_failure or {}
    failure.success = false
    failure.error = T(_("HTML fallback failed: %1"), tostring(missing))
    return failure
end

-- Only metadata callers can opt into HTML fallback.
function M.epub(source, filepath, allow_replace, before_commit, staging, progress)
    local metadata = type(source) == "table" and source
    local url = metadata and metadata.epub_link or source
    local result
    if type(url) == "string" and url:match("^https?://") then
        result = DownloadFile.write(filepath, allow_replace, before_commit, staging, function(partial)
            return native(url, partial, progress)
        end)
    else
        result = { success = false, error = _("Invalid or missing EPUB download URL.") }
    end
    if
        result.success
        or not metadata
        or not metadata.html_link
        or not Config:readSetting("html_download_fallback", false)
    then
        return result
    end
    return DownloadFile.write(filepath, allow_replace, before_commit, staging, function(partial)
        return fromHTML(metadata, partial, progress)
    end)
end

return M
