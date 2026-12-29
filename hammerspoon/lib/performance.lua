-- 仅在内存中按固定埋点名称聚合，调用方不要传窗口标题、任务参数或输出。
local M = {}
Performance = M

local cfg = PerformanceConfig or {}
local enabled = cfg.enabled == true
local slowMs = tonumber(cfg.slowWindowMs) or 30
if not (slowMs >= 0 and slowMs < math.huge) then slowMs = 30 end
M.slowWindowMs = slowMs
local revision = 0
local clock = hs.timer.absoluteTime  -- 单调时钟，纳秒
local groups = {module={}, shortcut={}, window={}, task={}, event={}}
local sizes = {}
local limit = 64

local function clear(row)
    row.count, row.failures, row.slow = 0, 0, 0
    row.lastMs, row.maxMs, row.totalMs = 0, 0, 0
end

local function series(kind, name)
    local group = groups[kind]
    if not group or type(name) ~= "string" then return end
    local row = group[name]
    if row then return row end

    -- 对异常名称和超出上限的标签只做合计。即使埋点误用也不会持续增加内存。
    local size = sizes[kind] or 0
    if size >= limit or #name > 80 or name == "" or name:find("[/%c]") then
        name = "other"
        if group[name] then return group[name] end
    end
    row = {kind=kind, name=name, running=0}
    clear(row)
    group[name] = row
    sizes[kind] = size + 1
    return row
end

local function record(row, ms, ok)
    revision = revision + 1
    row.lastMs = ms
    row.totalMs = row.totalMs + ms
    row.count = row.count + 1
    if ms > row.maxMs then row.maxMs = ms end
    if ok == false then row.failures = row.failures + 1 end
    if row.kind == "window" and ms >= slowMs then row.slow = row.slow + 1 end
end

function M.isEnabled()
    return enabled
end

-- 面板按版本请求更新，空闲时不复制、编码或传输整张统计表。
function M.version()
    return revision
end

function M.setEnabled(value)
    if enabled ~= (value == true) then revision = revision + 1 end
    enabled = value == true
    if M.updateWindowHooks then M.updateWindowHooks() end
end

function M.start()
    if enabled then return clock() end
end

function M.finish(kind, name, started, ok)
    if not enabled or not started then return end
    local elapsed = clock() - started
    local row = series(kind, name)
    if row then record(row, elapsed / 1e6, ok) end
end

-- 直接转发 pcall 的可变参数，保留中间及末尾的 nil，不创建逐次调用的结果表。
local function complete(kind, name, started, ok, ...)
    M.finish(kind, name, started, ok)
    if not ok then error((...), 0) end
    return ...
end

function M.measure(kind, name, fn, ...)
    if not enabled then return fn(...) end
    return complete(kind, name, clock(), pcall(fn, ...))
end

-- token 由任务的完成回调持有，不在这里保留任务或回调引用。
function M.taskStarted(name)
    if not enabled then return end
    local row = series("task", name)
    if not row then return end
    row.running = row.running + 1
    revision = revision + 1
    return {row=row, started=clock()}
end

function M.taskFinished(token, ok)
    local row = token and token.row
    if not row then return end
    token.row = nil  -- 超时和正常退出回调可能先后到达
    row.running = row.running - 1
    if enabled then record(row, (clock() - token.started) / 1e6, ok)
    else revision = revision + 1 end
end

function M.reset()
    revision = revision + 1
    for kind, group in pairs(groups) do
        sizes[kind] = 0
        for name, row in pairs(group) do
            if row.running > 0 then
                clear(row)  -- 保留运行数和活动 token 所引用的行
                sizes[kind] = sizes[kind] + 1
            else
                group[name] = nil
            end
        end
    end
end

-- 仅打开面板时复制聚合值，调用方排序、过滤不会改变内部统计。
function M.snapshot()
    local rows = {}
    for _, group in pairs(groups) do
        for _, row in pairs(group) do
            local copy = {}
            for field, value in pairs(row) do copy[field] = value end
            rows[#rows+1] = copy
        end
    end
    return rows
end

return M
