local _ = require("gettext")
local T = require("ffi/util").template
local TempFile = require("ao3lib.core.tempfile")
local M = {}

local function createError(err)
    return { success = false, error = T(_("Could not create EPUB download: %1"), tostring(err)) }
end

local function occupied(filepath, allow_replace)
    if allow_replace ~= false then return false end
    local lfs = require("libs/libkoreader-lfs")
    return (lfs.symlinkattributes or lfs.attributes)(filepath, "mode") ~= nil
end

local function validEpub(partial)
    local check = io.open(partial, "rb")
    local signature = check and check:read(4)
    if check then check:close() end
    local reader
    local valid, is_epub = pcall(function()
        if signature ~= "PK\003\004" then return false end
        reader = require("ffi/archiver").Reader:new()
        if not reader:open(partial) then return false end
        local count = 0
        for _ in reader:iterate() do
            count = count + 1
            if count > 10000 then return false end
        end
        if reader.err then return false end
        return reader.entries["META-INF/container.xml"]
            and reader.entries.mimetype
            and reader:extractToMemory("mimetype") == "application/epub+zip"
    end)
    if reader then pcall(function()
        reader:close()
    end) end
    return valid and is_epub
end

-- The second return value permits fallback only for transfer or content failures.
function M.stream(partial, receive)
    local file, err = io.open(partial, "wb")
    if not file then return createError(err) end
    local write_err
    local function sink(chunk)
        local written, why = file:write(chunk)
        if not written then write_err = why end
        return written, why
    end
    -- Discard the redirect body before streaming the next response.
    local function reset()
        local closed, why = file:close()
        file = nil
        if not closed then
            write_err = why
            error(why)
        end
        file, write_err = io.open(partial, "wb")
        if not file then error(write_err) end
    end
    local ok, result = pcall(receive, sink, reset)
    if file then
        local closed, why = file:close()
        if not closed then write_err = write_err or why end
    end
    if write_err then return createError(write_err) end
    if not ok then
        return { success = false, error = _("EPUB download failed. Please try again later."), retry_later = true }
    end
    if not result.success then
        return {
            success = false,
            error = result.error,
            status = result.status,
            retry_later = result.retry_later,
            response_headers = result.response_headers,
        },
            true
    end
    if not validEpub(partial) then
        return {
            success = false,
            retry_later = true,
            error = _(
                "AO3 did not return an EPUB file. It may be unavailable or require login. Please try again later."
            ),
        },
            true
    end
    return { success = true }
end

-- Only the parent may recheck the current work and replace its file.
local function commit(partial, filepath, allow_replace, before_commit, result)
    if occupied(filepath, allow_replace) then
        os.remove(partial)
        return {
            success = false,
            error = _("The destination became occupied during the download. Please retry to choose a new filename."),
        }
    end
    if before_commit then
        local checked, allowed, reason = pcall(before_commit)
        if not checked or not allowed then
            os.remove(partial)
            return {
                success = false,
                error = checked and (reason or _("The work changed during download.")) or tostring(allowed),
            }
        end
    end
    local renamed, rename_err = os.rename(partial, filepath)
    if not renamed then
        os.remove(partial)
        return { success = false, error = T(_("Could not save EPUB: %1"), tostring(rename_err)) }
    end
    result.filepath = filepath
    result.staged = nil
    return result
end

-- Keep the reservation until the worker has exited, even if the UI cancels.
function M.reserveWorker(filepath, allow_replace, before_commit)
    local reservation, err = TempFile.reserve(filepath .. ".ao3-")
    if not reservation then return nil, createError(err) end
    local staged = reservation .. ".part"
    return {
        path = staged,
        commit = function(result)
            return commit(staged, filepath, allow_replace, before_commit, result)
        end,
        cleanup = function()
            os.remove(staged)
            os.remove(reservation)
        end,
    }
end

-- Stage beside the destination so the final rename stays on one filesystem.
function M.write(filepath, allow_replace, before_commit, staging, write)
    if occupied(filepath, allow_replace) then
        return {
            success = false,
            error = _("The destination is already occupied. Please retry the download to choose a new filename."),
        }
    end
    local partial, err = staging, nil
    if not partial then
        partial, err = TempFile.reserve(filepath .. ".ao3-")
    end
    if not partial then return createError(err) end

    local ok, result = pcall(write, partial)
    if not ok or not result.success then
        os.remove(partial)
        if not ok then error(result, 0) end
        return result
    end
    if staging then
        result.staged = partial
        return result
    end
    return commit(partial, filepath, allow_replace, before_commit, result)
end

return M
