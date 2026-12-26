-- Simulate an overdue UI timer separately from a child that hasn't exited.
local H = dofile("tests/support/async.lua")
local clock, exited, line
local log = require("ao3lib.core.logger")
log.setLevel("performance")
log.nowMs = function()
    return clock
end
package.loaded.logger.dbg = function(message)
    line = message
end
H.ffi.runInSubProcess = function(run)
    clock = 50
    run()
    clock = 0 -- the parent scheduled its first poll at launch
    return 42
end
H.ffi.isSubProcessDone = function()
    return exited
end
local Background = require("ao3lib.ao3.background")
local function run(times)
    clock, exited, line = 0, false, nil
    local delivered
    Background.run(function()
        return "done"
    end, function(value)
        delivered = value
    end)
    for i, t in ipairs(times) do
        assert(not delivered)
        clock, exited = t, i == #times
        table.remove(H.jobs, 1)()
    end
    assert(delivered == "done")
    return line
end
local late = run({ 1900 })
assert(late:find("post_task_ms=1850.00 polls=1 max_late_ms=1800.00 final_late_ms=1800.00", 1, true))
assert(late:find("pending_after_task_ms=0.00", 1, true))
local pending = run({ 100, 200, 300 })
assert(pending:find("post_task_ms=250.00 polls=3 max_late_ms=0.00 final_late_ms=0.00", 1, true))
assert(pending:find("pending_after_task_ms=150.00", 1, true))
