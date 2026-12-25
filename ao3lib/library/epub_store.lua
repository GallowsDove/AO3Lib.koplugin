-- Derived EPUB metadata. Keep the original LuaSettings file for recovery.
local buffer = require("string.buffer")
local Fields = require("ao3lib.library.fields")
local logger = require("ao3lib.core.logger")
local M = {}
local VERSION = 1

local function prepare(entries)
    local normalized = 0
    for path, entry in pairs(entries) do
        assert(
            type(path) == "string"
                and type(entry) == "table"
                and type(entry.size) == "number"
                and type(entry.mtime) == "number"
                and (entry.work == false or (type(entry.work) == "table" and entry.work.id)),
            "Invalid EPUB cache entry"
        )
        if entry.work and Fields.normalizeEpub(entry.work) then normalized = normalized + 1 end
    end
    return entries, normalized
end

local function decode(bytes)
    local state = buffer.decode(bytes)
    assert(
        type(state) == "table" and state.version == VERSION and type(state.entries) == "table",
        "Unsupported EPUB cache format"
    )
    return prepare(state.entries)
end

local function readBytes(file)
    local bytes, err = file:read("*a")
    file:close()
    return assert(bytes, err)
end

function M.read(path)
    local file = io.open(path, "rb")
    if file then
        local ok, entries, normalized = pcall(function()
            return decode(readBytes(file))
        end)
        if ok then return entries, "binary", normalized end
        logger.warn("AO3 EPUB cache rejected, trying legacy cache:", entries)
    end
    local legacy_path = path:gsub("%.bin$", ".lua")
    local legacy = require("luasettings"):open(legacy_path)
    local entries = legacy:readSetting("preface_v1", {})
    assert(type(entries) == "table", "Invalid legacy EPUB cache")
    local _, normalized = prepare(entries)
    return entries, next(entries) and "lua" or "empty", normalized
end

-- Write only to a private staging file. Publication belongs to the UI process.
function M.write(path, entries, migrating)
    local started = logger.isPerformance() and logger.nowMs()
    local bytes = buffer.encode({ version = VERSION, entries = entries })
    local serialized = started and logger.nowMs()
    local file = assert(io.open(path, "wb"))
    local wrote, err = file:write(bytes)
    if not wrote then
        file:close()
        error(err)
    end
    local ffiutil = require("ffi/util")
    if ffiutil.fsyncOpenedFile then ffiutil.fsyncOpenedFile(file) end
    assert(file:close())
    local written = started and logger.nowMs()
    if migrating then
        local saved = readBytes(assert(io.open(path, "rb")))
        assert(saved == bytes, "EPUB cache migration verification failed")
        decode(saved)
    end
    if started then
        logger.perf(
            "epub save: format=binary migration=%s bytes=%d serialize_ms=%.2f write_sync_ms=%.2f verify_ms=%.2f",
            tostring(migrating),
            #bytes,
            serialized - started,
            written - serialized,
            logger.nowMs() - written
        )
    end
    return true
end

return M
