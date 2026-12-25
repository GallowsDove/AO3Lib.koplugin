-- Real LuaJIT codec and atomic filesystem writes, with a stub for KOReader's
-- JSON parser so this test also runs without a KOReader checkout.
package.path = "./?.lua;" .. package.path
local buffer = require("string.buffer")
local root = os.tmpname()
assert(os.remove(root))
local json, bin = root .. ".json", root .. ".bin"
local function write(path, data)
    local f = assert(io.open(path, "wb"))
    assert(f:write(data))
    assert(f:close())
end
local function read(path)
    local f = io.open(path, "rb")
    if f then
        local data = f:read("*a")
        f:close()
        return data
    end
end
local jobs, notices, decodes = {}, 0, 0
package.loaded.gettext = function(s)
    return s
end
package.loaded.logger = { err = function() end, warn = function() end }
package.loaded["ao3lib.core.persistent"] = {
    path = function(name)
        assert(name == "fanfic_history.bin" or name == "fanfic_history.json")
        return name == "fanfic_history.bin" and bin or json
    end,
}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path)
        local f, err, code = io.open(path, "rb")
        if not f then return nil, err, code end
        local size = f:seek("end")
        f:close()
        return { size = size }
    end,
}
package.loaded["ui/uimanager"] = {
    scheduleIn = function(_, _, fn)
        jobs[#jobs + 1] = fn
    end,
    unschedule = function(_, fn)
        for i = #jobs, 1, -1 do
            if jobs[i] == fn then table.remove(jobs, i) end
        end
    end,
    show = function()
        notices = notices + 1
    end,
}
package.loaded["ui/widget/infomessage"] = {
    new = function(_, args)
        return args
    end,
}
package.loaded["ffi/util"] = {
    runInSubProcess = function(fn)
        fn()
        return 1
    end,
    isSubProcessDone = function()
        return true
    end,
}
package.loaded["ao3lib.core.tempfile"] = {
    reserve = function(prefix)
        return prefix .. "test"
    end,
}
package.loaded.dkjson = {
    decode = function(data)
        decodes = decodes + 1
        if data == "broken" then return nil, 1, "bad input" end
        if data == "duplicate" then return { { id = 42 }, { id = "42" } } end
        assert(data == "original")
        return {
            {
                id = 42,
                title = "Čtení",
                path = "/books/work.epub",
                tags = "One, two",
                chapter_data = { { id = "101", read = true }, { id = "102", read = false } },
            },
        },
            #data + 1
    end,
}
local function restart()
    assert(#jobs == 0)
    package.loaded["ao3lib.library.history"] = nil
    return require("ao3lib.library.history")
end
local function tick()
    assert(table.remove(jobs, 1))()
end
write(json, "original")
local H = restart()
assert(decodes == 0 and H.flushPending() and not read(bin))
assert(H.getProgress(42).chapters_read == 1 and #jobs == 1)
tick()
assert(not read(bin), "The child must never publish history")
H.markChapterAsRead(42, 2)
tick()
assert(not read(bin), "A stale migration snapshot must be discarded")
tick()
tick()
assert(read(json) == "original" and decodes == 1)
local migrated = assert(read(bin))
local state = buffer.decode(migrated)
assert(state.version == 1 and state.works["42"].chapter_data[2].read)
H = restart()
local work = H.get(42)
assert(work.id == "42" and work.title == "Čtení" and work.tags[1] == "One, two")
assert(work.chapter_data[2].read and decodes == 1 and not H.metrics().dirty)
-- A failed replacement leaves the current binary usable and changes pending.
H.markWorkAsRead(42)
local rename = os.rename
os.rename = function()
    return nil, "simulated rename failure"
end
assert(not H.flushPending() and read(bin) == migrated and not read(bin .. ".tmp"))
os.rename = rename
assert(H.flushPending() and restart().get(42).read)
-- Never replace a damaged or unsupported binary with the older JSON snapshot.
for _, bad in ipairs({
    migrated:sub(1, -2),
    buffer.encode({ version = 99, works = {} }),
    buffer.encode({ version = 1, works = { a = { id = "b" } } }),
}) do
    write(bin, bad)
    H = restart()
    assert(not H.get(42) and decodes == 1)
    H.add({ id = "other" })
    assert(not H.flushPending() and read(bin) == bad and read(json) == "original")
end
assert(notices == 3)
assert(os.remove(bin))
for _, bad in ipairs({ "broken", "duplicate" }) do
    write(json, bad)
    H = restart()
    assert(not H.get(42) and not H.save() and not read(bin) and read(json) == bad)
end
-- A decodable but incorrect temporary file must fail migration verification.
write(json, "original")
H = restart()
assert(H.get(42))
local encode = buffer.encode
buffer.encode = function()
    return encode({ version = 1, works = {} })
end
assert(not H.flushPending() and not read(bin) and not read(bin .. ".tmp"))
buffer.encode = encode
assert(H.flushPending() and read(json) == "original" and restart().get(42))
assert(os.remove(json))
assert(os.remove(bin))
print("PASS: lazy migration, verified atomic writes, stale workers, retained JSON and corrupt history protection")
