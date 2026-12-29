-- 不启动真实任务，用模拟单调时钟覆盖同步、并发及异常路径。
package.path = "./lib/?.lua;" .. package.path
local now, reads = 0, 0
hs = {timer = {absoluteTime = function()
    reads = reads + 1
    return now * 1000000
end}}
PerformanceConfig = {enabled=false, slowWindowMs=12.5}
local perf = require("performance")
assert(Performance == perf)
local function identity(...) return ... end
assert(not perf.isEnabled() and not perf.start() and not perf.taskStarted("off"))
assert(perf.measure("module", "off", identity, 42) == 42)
assert(reads == 0 and #perf.snapshot() == 0)

local function get(kind, name)
    for _, row in ipairs(perf.snapshot()) do
        if row.kind == kind and row.name == name then return row end
    end
    error("找不到 " .. name)
end

perf.setEnabled(true)
local started = perf.start()
now = 12.5
perf.finish("window", "scan", started, true)
local result = table.pack(perf.measure("window", "scan", function(...)
    now = now + 1
    return ...
end, false, nil, 0, nil))
assert(result.n == 4 and result[1] == false and result[2] == nil and result[3] == 0)
assert(select("#", perf.measure("event", "click", identity)) == 0)
local row = get("window", "scan")
assert(row.count == 2 and row.slow == 1 and row.failures == 0)
assert(row.lastMs == 1 and row.maxMs == 12.5 and row.totalMs == 13.5)
row.count = 99
assert(get("window", "scan").count == 2)

local problem = {private=true}
local ok, err = pcall(perf.measure, "shortcut", "scan", function()
    now = now + 25
    error(problem)
end)
assert(not ok and err == problem)
row = get("shortcut", "scan")
assert(row.count == 1 and row.slow == 0 and row.failures == 1 and row.lastMs == 25)
for _, v in pairs(row) do assert(type(v) == "string" or type(v) == "number") end

local a, b = perf.taskStarted("worker"), perf.taskStarted("worker")
assert(get("task", "worker").running == 2)
now = now + 5
perf.taskFinished(b, false)
perf.taskFinished(b, true)
row = get("task", "worker")
assert(row.running == 1 and row.count == 1 and row.failures == 1)
perf.reset()
row = get("task", "worker")
assert(#perf.snapshot() == 1 and row.count == 0 and row.running == 1 and row.maxMs == 0)
now = now + 5
perf.taskFinished(a, true)
row = get("task", "worker")
assert(row.count == 1 and row.running == 0 and row.lastMs == 10 and row.failures == 0)

local active = perf.taskStarted("worker")
perf.setEnabled(false)
perf.taskFinished(active, false)
perf.taskFinished(nil, false)
perf.setEnabled(true)
row = get("task", "worker")
assert(row.running == 0 and row.count == 1)
perf.finish("event", "off", nil, true)
perf.reset()
assert(#perf.snapshot() == 0)

-- 分类和名称有上限，错误传入的绝对路径不会进入面板。
perf.measure("module", "/private/mock/script", identity)
assert(get("module", "other").count == 1)
for i = 1, 1000 do
    perf.measure("module", "module" .. i, identity)
    perf.measure("unknown" .. i, "noop", identity)
end
local total = 0
local rows = perf.snapshot()
for _, item in ipairs(rows) do total = total + item.count end
assert(#rows <= 65 and total == 1001)
print("performance OK")
