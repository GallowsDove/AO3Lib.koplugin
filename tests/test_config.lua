-- Run from the plugin directory: luajit tests/test_config.lua
package.path = "./?.lua;" .. package.path
local function copy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do
        out[k] = copy(v)
    end
    return out
end
local function stub(n, v)
    package.loaded[n] = v
end
local disk, exists, generation =
    {
        version = 1,
        AO3_domain = "https://archiveofourown.org",
        cookies = { session = "secret" },
        bookmarkedFandoms = { "Old local favorite" },
        bookmarkedCharacters = { "Old character" },
    }, true, 1
local opens, flushes, closes = 0, 0, 0
stub("datastorage", {
    getSettingsDir = function()
        return "/settings"
    end,
})
stub("logger", {})
stub("ao3lib.core.paths", {
    getHomeDirectory = function()
        return "/fanfic"
    end,
})
stub("ao3lib.library.history", {
    updateDownloadFile_1 = function()
        error("Unexpected migration")
    end,
})
stub("frontend/util", {
    fileExists = function()
        return exists
    end,
    makePath = function() end,
    tableDeepCopy = copy,
})
stub("libs/libkoreader-lfs", {
    attributes = function()
        if exists then return { size = 100, modification = generation, change = generation } end
    end,
})
stub("luasettings", {
    open = function()
        opens = opens + 1
        local data = copy(disk)
        local store = {
            readSetting = function(_, key, default)
                if data[key] == nil then data[key] = default end
                return data[key]
            end,
            saveSetting = function(_, key, value)
                data[key] = value
            end,
            flush = function()
                disk = copy(data)
                exists = true
                generation = generation + 1
                flushes = flushes + 1
            end,
        }
        function store:close()
            closes = closes + 1
            self:flush()
        end
        return store
    end,
})
local Config = require("ao3lib.core.config")
assert(not disk.bookmarkedFandoms and not disk.bookmarkedCharacters and disk.cookies.session == "secret")
local initial_opens, initial_flushes = opens, flushes
for _ = 1, 1000 do
    assert(Config:readSetting("AO3_domain") == "https://archiveofourown.org")
end
assert(
    opens == initial_opens and flushes == initial_flushes and closes == 0,
    "Repeated settings reads must not reopen or rewrite the file"
)
assert(Config:readSetting("missing") == nil)
assert(Config:readSetting("show_adult_warning", false) == false, "Explicit false default must be respected")
assert(Config:readSetting("show_adult_warning") == true)
assert(Config:readSetting("update_check_delay_seconds") == 4)
assert(flushes == initial_flushes, "Reading missing defaults must not write settings")
-- Neither returned tables, defaults, nor saved inputs may mutate the cache.
local cookies = Config:readSetting("cookies")
cookies.session = "edited"
assert(Config:readSetting("cookies").session == "secret")
local default = { nested = { value = "default" } }
local value = Config:readSetting("missing", default)
value.nested.value = "changed"
assert(default.nested.value == "default")
Config:saveSetting("cookies", cookies)
assert(flushes == initial_flushes + 1 and closes == 0)
cookies.session = "later edit"
assert(Config:readSetting("cookies").session == "edited" and disk.cookies.session == "edited")
Config:saveSetting("show_adult_warning", false)
assert(Config:readSetting("show_adult_warning") == false)
-- Edits made from a PC are still picked up when filesystem stamps change.
disk.AO3_domain = "https://example.test"
generation = generation + 1
local before = opens
assert(Config:readSetting("AO3_domain") == "https://example.test" and opens == before + 1)
assert(flushes == initial_flushes + 2)
-- Fresh install writes defaults once, rather than flush + close (another flush).
package.loaded["ao3lib.core.config"] = nil
disk = {}
exists = false
before = flushes
Config = require("ao3lib.core.config")
assert(flushes == before + 1 and Config:readSetting("download_layout_template") == "%A/%T")
assert(disk.download_layout_template == "%A/%T" and disk.version == 1)
print(
    "PASS: 1000 setting reads use one cached load and zero writes; single explicit saves; external edits; false defaults; table isolation; fresh install"
)

-- Legacy settings are converted once without changing flat filenames.
package.loaded["ao3lib.core.config"] = nil
disk = { version = 1, author_folders = false, filename_template = "%T - %A [%I]" }
exists = true
generation = generation + 1
Config = require("ao3lib.core.config")
assert(disk.download_layout_template == "%t - %a [%I]" and disk.author_folders == nil and disk.filename_template == nil)
package.loaded["ao3lib.core.config"] = nil
disk = { version = 1, author_folders = true, filename_template = "%T" }
generation = generation + 1
Config = require("ao3lib.core.config")
assert(disk.download_layout_template == "%A/%T" and disk.author_folders == nil)
print("PASS: flat and author-folder layout migration")

local logger = require("ao3lib.core.logger")
local messages = {}
for _, method in ipairs({ "dbg", "info", "warn", "err" }) do
    require("logger")[method] = function()
        messages[#messages + 1] = method
    end
end
local function checkLogs(expected)
    messages = {}
    logger.perf("test")
    logger.dbg()
    logger.info()
    logger.warn()
    logger.err()
    assert(table.concat(messages, ",") == expected)
end
checkLogs("info,warn,err")
Config:saveSetting("log_level", "debug")
checkLogs("dbg,info,warn,err")
assert(logger.isDebug() and not logger.isPerformance())
Config:saveSetting("log_level", "performance")
checkLogs("dbg,dbg,info,warn,err")
assert(logger.isDebug() and logger.isPerformance())
Config:saveSetting("log_level", "warn")
checkLogs("warn,err")
logger.setLevel(nil)
package.loaded["ao3lib.core.config"] = nil
Config = require("ao3lib.core.config")
checkLogs("warn,err")
Config:saveSetting("log_level", "off")
checkLogs("")
require("logger").info()
assert(messages[1] == "info")
print("PASS: AO3Lib log level applies immediately, survives reload and leaves KOReader logging unchanged")
