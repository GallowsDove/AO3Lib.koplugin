-- Real staging, renames, history and review checkpoints. The client harness
-- supplies the transport and a small, deterministic archive reader.
local H = dofile("tests/support/client.lua")
H.installArchive()
local copy = require("ao3lib.core.table").deepCopy
require("util").tableDeepCopy = copy
local root = os.tmpname()
assert(os.remove(root))
local function path(name)
    return root .. "-" .. name
end
package.loaded["ao3lib.core.persistent"] = { path = path }
local open, rename = io.open, os.rename
local function read(file)
    local f = open(file, "rb")
    if not f then return end
    local contents = f:read("*a")
    f:close()
    return contents
end
local function write(file, contents)
    local f = assert(open(file, "wb"))
    assert(f:write(contents))
    assert(f:close())
end
require("libs/libkoreader-lfs").attributes = function(file)
    local f, err, code = open(file, "rb")
    if not f then return nil, err, code end
    local size = f:seek("end")
    f:close()
    return { mode = "file", size = size, modification = 1, change = 1 }
end

local original, replacement = "original EPUB", "PK\003\004VALID EPUB"
local book, history_file = path("book.epub"), path("fanfic_history.bin")
local work =
    { id = "42", title = "Story", path = book, chapters = "1/2", chapter_data = { { id = "10", read = true } } }
local remote = {
    id = "42",
    title = "Updated",
    chapters = "2/2",
    chapterData = { { id = "20" }, { id = "10" } },
    epub_link = "https://archiveofourown.org/downloads/42.epub",
}
H.client.getWorkMetadata = function()
    return { success = true, work_metadata = copy(remote) }
end
package.loaded["ao3lib.library.epub"] = {
    read = function(file)
        local contents = read(file)
        if contents == "different work" then return { id = "99" } end
        return contents == replacement and copy(remote) or copy(work)
    end,
}
package.loaded["ao3lib.library.local_cache"] = { index = function() end }
package.loaded["ao3lib.library.metadata_refresh"] = { notify = function() end }
H.settings.fanfic_folder_path = root
package.loaded["ao3lib.library.layout"] = {
    destination = function()
        return path("moved.epub")
    end,
}
local moves = 0
package.loaded["ao3lib.library.organizer"] = {
    plan = function()
        return { moves = { { status = "failed" } } }
    end,
    execute = function()
        moves = moves + 1
        return { failed = 1, skipped = 0, errors = { "move failed" } }
    end,
}
local Store = require("ao3lib.updates.store")
local History, Updates
local function restart()
    package.loaded["ao3lib.library.history"] = nil
    package.loaded["ao3lib.updates.checks"] = nil
    History = require("ao3lib.library.history")
    Updates = require("ao3lib.updates.checks")
end
local function setup()
    write(book, original)
    History.update(copy(work), true)
    assert(History.save())
    local entry = Updates.check(copy(work))
    assert(entry.status == "update")
    return Updates.new({ work }, { entries = { entry } })
end
local function run(session, response)
    local before = #H.calls
    H.enqueue(response)
    assert(session:run("update", session.entries, nil, function(_, step)
        step()
    end))
    assert(not session.busy and #H.calls == before + 1 and #H.queue == 0)
    return session.entries[1]
end
restart()

local temp = require("ao3lib.core.tempfile")
local reserve = temp.reserve
local staged
temp.reserve = function(prefix)
    staged = assert(reserve(prefix))
    return staged
end

for _, case in ipairs({
    "interrupted",
    "invalid",
    "disk full",
    "close failed",
    "rename failed",
    "history unavailable",
    "external edit",
}) do
    local session = setup()
    local before = read(history_file)
    local response = H.response(200, replacement)
    local get = History.get
    staged = nil
    if case == "interrupted" then
        response.error = "closed"
    elseif case == "invalid" then
        response.body = "PK\003\004truncated"
    elseif case == "history unavailable" then
        response.after = function()
            History.get = function()
                error(case)
            end
        end
    elseif case == "external edit" then
        response.after = function()
            write(book, "external replacement")
        end
    elseif case == "rename failed" then
        os.rename = function(from, to)
            if to == book then return nil, case end
            return rename(from, to)
        end
    else
        io.open = function(file, mode)
            if file ~= staged or mode ~= "wb" then return open(file, mode) end
            local f = assert(open(file, mode))
            return {
                write = function(_, chunk)
                    if case == "disk full" then return nil, case end
                    return f:write(chunk)
                end,
                close = function()
                    f:close()
                    if case == "close failed" then return nil, case end
                    return true
                end,
            }
        end
    end
    local entry = run(session, response)
    io.open, os.rename, History.get = open, rename, get
    assert(entry.status == "error" and not entry.failure.downloaded, case)
    if case ~= "interrupted" and case ~= "invalid" and case ~= "external edit" then
        assert(entry.error:find(case, 1, true), entry.error)
    end
    assert(staged and not read(staged), case)
    assert(read(book) == (case == "external edit" and "external replacement" or original), case)
    assert(read(history_file) == before and History.get("42").chapter_data[1].read and moves == 0, case)
end
temp.reserve = reserve

local function checkProgress(read_new)
    local saved = History.get("42")
    assert(saved.path == book and saved.title == remote.title and saved.chapters == "2/2")
    assert(saved.chapter_data[1].id == "20" and saved.chapter_data[1].read == (read_new or false))
    assert(saved.chapter_data[2].id == "10" and saved.chapter_data[2].read)
end

-- Exit without unwinding the Lua stack at each publication boundary.
-- A stale review must never replay a replacement against the new file.
local ffi = require("ffi")
ffi.cdef("int fork(void); int waitpid(int, int *, int); void _exit(int);")
for _, boundary in ipairs({ "staged", "replaced", "saved" }) do
    local session = setup()
    assert(Store.flush({ version = 1, entries = session.entries }))
    local pid = ffi.C.fork()
    assert(pid >= 0)
    if pid == 0 then
        os.rename = function(from, to)
            if to == book and boundary == "staged" then
                write(path("stage"), from)
                ffi.C._exit(0)
            end
            local ok, err = rename(from, to)
            if ok and ((to == book and boundary == "replaced") or (to == history_file and boundary == "saved")) then
                ffi.C._exit(0)
            end
            return ok, err
        end
        pcall(run, session, H.response(200, replacement))
        ffi.C._exit(1)
    end
    local status = ffi.new("int[1]")
    assert(ffi.C.waitpid(pid, status, 0) == pid and status[0] == 0, boundary)
    restart()
    local saved = History.get("42")
    local restored = Updates.new({ saved }, assert(Store.load()))
    if boundary == "staged" then
        local partial = assert(read(path("stage")))
        assert(read(partial) == replacement and read(book) == original)
        assert(restored.entries[1].status == "update")
        assert(os.remove(partial))
        assert(os.remove(path("stage")))
    else
        assert(read(book) == replacement and restored.entries[1].status == "unchecked")
    end
    if boundary == "saved" then
        checkProgress()
    else
        assert(saved.chapter_data[1].id == "10" and saved.chapter_data[1].read)
    end
end

-- The EPUB was committed, but history could not be published. Restart from
-- disk before retrying so a stale in-memory copy cannot mask lost progress.
local session = setup()
local before = read(history_file)
os.rename = function(from, to)
    if to == history_file then return nil, "disk full" end
    return rename(from, to)
end
local entry = run(session, H.response(200, replacement))
assert(entry.status == "state_error" and entry.error:find("disk full", 1, true))
assert(read(book) == replacement and read(history_file) == before and moves == 0)
assert(not read(history_file .. ".tmp"))
checkProgress()
assert(Store.flush({ version = 1, entries = session.entries }))
restart()
local stale = History.get("42")
assert(stale.chapters == "1/2")
session = Updates.new({ stale }, assert(Store.load()))
assert(session.entries[1].status == "state_error")
local requests = #H.calls
assert(not Updates.retrySave(session) and session.entries[1].status == "state_error")
os.rename = rename
-- A second replacement must never receive the pending reading state.
write(book, "different work")
assert(not Updates.retrySave(session) and session.entries[1].status == "state_error")
assert(read(history_file) == before)
write(book, replacement)
assert(Updates.retrySave(session) and session.entries[1].status == "updated")
assert(#H.calls == requests and read(book) == replacement and moves == 0)
restart()
checkProgress()

-- An old review checkpoint may outlive a successful save and newer progress.
local latest = History.get("42")
latest.chapter_data[1].read = true
latest.last_accessed = "2026-03-14"
latest.bookmarkID = "51"
History.update(latest, true)
assert(History.save())
restart()
session = Updates.new({ History.get("42") }, assert(Store.load()))
assert(Updates.retrySave(session))
restart()
checkProgress(true)
assert(History.get("42").last_accessed == "2026-03-14" and History.get("42").bookmarkID == "51")

-- A failed organizer move cannot roll back a successful replacement.
session = setup()
local response = H.response(200, replacement)
response.after = function()
    local current = History.get("42")
    current.last_accessed = "2026-03-15"
    History.update(current, true)
end
entry = run(session, response)
assert(entry.status == "updated" and entry.move_error == "move failed" and moves == 1)
assert(entry.work.path == book and read(book) == replacement and not read(path("moved.epub")))
restart()
checkProgress()
assert(History.get("42").last_accessed == "2026-03-15")

assert(os.remove(book))
assert(os.remove(history_file))
assert(os.remove(path("ao3_update_checks.bin")))
print("PASS: staged replacement failures, reading-state recovery after restart and failed organizer moves")
