-- 模拟已经排队的回调、屏幕和唤醒事件。所有任务只在内存中完成。
package.path = "./lib/?.lua;" .. package.path
local timers, tasks, displays = {}, {}, {}
local function timer(_, fn)
    local t = {fire = fn}
    function t:start() self.stopped = false; return self end
    function t:stop() self.stopped = true end
    timers[#timers + 1] = t
    return t
end
local function watcher(fn) return timer(0, fn) end
hs = {
    timer = {doAfter = timer, doEvery = timer, delayed = {new = timer},
        secondsSinceEpoch = function() return 10 end},
    task = {new = function(path, done)
        local task = {path = path, done = done}
        function task:start()
            tasks[#tasks + 1] = self
            return true
        end
        function task:terminate()
            self.terminated = true
            done(0, "late")
        end
        return task
    end},
    screen = {watcher = {new = watcher}, allScreens = function() return displays end},
    caffeinate = {watcher = {new = watcher, systemWillSleep = 1, systemDidWake = 2}},
}
require("auto_policy")
local async = AutoPolicy.async

-- stop 后手动投递已排队的回调，模拟取消与回调进入主队列重叠。
local calls = 0
local function increment() calls = calls + 1 end
for _, create in ipairs({async.after, async.every}) do
    local t = create(1, increment)
    async.cancel(t)
    t.fire()
    assert(t.stopped and calls == 0, "取消后仍执行回调")
end
local once = async.after(0, increment)
once.fire()
once.fire()
assert(calls == 1, "单次计时器不得重复执行")
local many = async.every(1, increment)
many.fire()
many.fire()
async.cancel(many)
many.fire()
assert(calls == 3)

-- 任务正常结束后，即使超时回调已排队，也不再访问已释放的 task。
local function completed(code) assert(code == 0); increment() end
local task = async.run("mock", {}, completed, 1)
local timeout = timers[#timers]
task.done(0, "")
timeout.fire()
assert(calls == 4 and not task.terminated)

-- terminate 可能同步调用结束回调，先到的超时结果必须保留。
task = async.run("mock", {}, function(code, _, err)
    assert(code == -1 and err:find("超时"))
    increment()
end, 1)
timers[#timers].fire()
task.done(0)
assert(task.terminated and calls == 5)

-- 原生对象可能暂时留在外部列表，已执行/取消的闭包不应继续持有业务数据。
local retained = setmetatable({}, {__mode = "v"})
local function callbackFor(index)
    local payload = {id = index}
    retained[index] = payload
    return function() assert(payload.id == index) end
end
async.cancel(async.after(1, callbackFor(1)))
async.cancel(async.every(1, callbackFor(2)))
async.after(1, callbackFor(3)).fire()
async.run("mock", {}, callbackFor(4)).done(0)
collectgarbage("collect")
assert(not next(retained))

local reasons = {}
local policy = AutoPolicy.new({
    onLoad = false, poll = 30,
    apply = function(_, reason) reasons[#reasons + 1] = reason end,
}):start()
local events = hs.caffeinate.watcher

-- 唤醒、轮询与切屏重叠，等两个延时都过后才检查一次。反向顺序亦然。
policy.screenWatcher.fire()
policy.wakeWatcher.fire(events.systemDidWake)
policy.pollTimer.fire()
policy.changeTimer.fire()
assert(#reasons == 0)
policy.wakeTimer.fire()
assert(#reasons == 1 and reasons[1] == "系统唤醒")
policy.wakeWatcher.fire(events.systemDidWake)
policy.screenWatcher.fire()
policy.wakeTimer.fire()
policy.pollTimer.fire()
assert(#reasons == 1)
policy.changeTimer.fire()
assert(#reasons == 2 and reasons[2] == "屏幕变化")

-- 睡眠中取消上次唤醒的延时，屏幕回调和轮询也不能提前应用。
policy.wakeWatcher.fire(events.systemDidWake)
local previousWake = policy.wakeTimer
policy.wakeWatcher.fire(events.systemWillSleep)
previousWake.fire()
policy.screenWatcher.fire()
policy.changeTimer.fire()
policy.pollTimer.fire()
assert(#reasons == 2)
policy.wakeWatcher.fire(events.systemDidWake)
policy.wakeTimer.fire()
assert(#reasons == 3)

-- 停止并重新启动，旧监听器的回调既不能触发刷新，也不能吞掉新请求。
local oldScreen, oldWake, oldChange = policy.screenWatcher, policy.wakeWatcher, policy.changeTimer
policy:debounced("旧会话")
policy:stop()
policy:start()
oldScreen.fire()
oldWake.fire(events.systemDidWake)
assert(not policy.pendingReason and not policy.wakeTimer)
policy:debounced("新会话")
oldChange.fire()
assert(#reasons == 3 and policy.pendingReason == "新会话")
policy.changeTimer.fire()
assert(#reasons == 4 and reasons[4] == "新会话")

-- 高频供电事件可能不停重置去抖。兜底轮询要接管这次检查，不能无限延期或再补一次。
for _ = 1, 100 do policy:debounced("供电变化") end
policy.pollTimer.fire()
assert(#reasons == 5 and not policy.pendingReason)
policy.changeTimer.fire()
assert(#reasons == 5)

-- 屏幕事件发生时，已启动的 ioreg 返回旧结果。后来的请求必须共用一次新查询。
local external = {name = function() return "External" end}
displays = {external}
local snapshots = {}
local function save(snapshot) snapshots[#snapshots + 1] = snapshot end
local baseline = #tasks
AutoPolicy.snapshotAsync(save)
for _ = 1, 5 do policy.screenWatcher.fire() end
AutoPolicy.snapshotAsync(save)
assert(#tasks == baseline + 1)
tasks[#tasks].done(0, '"AppleClamshellState" = Yes')
assert(#snapshots == 0 and #tasks == baseline + 2)
tasks[#tasks].done(0, '"AppleClamshellState" = No')
assert(#snapshots == 2 and not snapshots[1].lidClosed and not snapshots[2].lidClosed)
AutoPolicy.snapshotAsync(save)
assert(#snapshots == 3 and #tasks == baseline + 2)

-- 唤醒清除尚在有效期内的缓存；若期间显示器离线，不应再探测合盖。
policy.wakeWatcher.fire(events.systemDidWake)
AutoPolicy.snapshotAsync(save)
assert(#tasks == baseline + 3)
displays = {}
policy.screenWatcher.fire()
tasks[#tasks].done(0, '"AppleClamshellState" = Yes')
assert(#tasks == baseline + 3 and #snapshots == 4 and not snapshots[4].external)
assert(snapshots[4].screensAvailable == false)
AutoPolicy.snapshotAsync(save)
assert(snapshots[5].screensAvailable == false)
displays = {external}
AutoPolicy.snapshotAsync(save)
assert(#tasks == baseline + 4)
tasks[#tasks].done(0, '"AppleClamshellState" = Yes')
assert(snapshots[6].lidClosed and snapshots[6].lidKnown)

-- 读取失败不应当作开盖缓存。持续切屏时最多补查一次，不能无限占住策略的 busy。
policy.screenWatcher.fire()
AutoPolicy.snapshotAsync(save)
tasks[#tasks].done(-1)
assert(snapshots[7].lidKnown == false)
AutoPolicy.snapshotAsync(save)
assert(#tasks == baseline + 6)
for _ = 1, 2 do
    policy.screenWatcher.fire()
    tasks[#tasks].done(0, '"AppleClamshellState" = No')
end
assert(#tasks == baseline + 7 and snapshots[8].lidKnown == false)
AutoPolicy.snapshotAsync(save)
assert(#tasks == baseline + 8)
tasks[#tasks].done(0, '"AppleClamshellState" = No')
assert(snapshots[9].lidKnown and not snapshots[9].lidClosed)

-- 切屏使进行中的查询失效，随后立即睡眠。旧任务退出时不能再启动一次 ioreg。
policy.screenWatcher.fire()
AutoPolicy.snapshotAsync(save)
policy.screenWatcher.fire()
policy.wakeWatcher.fire(events.systemWillSleep)
tasks[#tasks].done(0, '"AppleClamshellState" = Yes')
assert(#tasks == baseline + 9 and snapshots[10].screensAvailable == false)

-- 非布尔、残缺和缺少字段均不能解释为开盖，下一次查询必须重试。
policy.wakeWatcher.fire(events.systemDidWake)
policy.wakeTimer.fire()
for _, out in ipairs({"", "Unknown", '"AppleClamshellState" = Unknown',
    '"AppleClamshellState" = Yes0', '"AppleClamshellState" = No extra',
    '"AppleClamshellState" = \nYes'}) do
    local n = #tasks
    AutoPolicy.snapshotAsync(save)
    assert(#tasks == n + 1)
    tasks[#tasks].done(0, out)
    assert(snapshots[#snapshots].lidKnown == false)
end
local syncReads = 0
hs.execute = function()
    syncReads = syncReads + 1
    if syncReads == 1 then return "", true end
    if syncReads == 2 then return '"AppleClamshellState" = Yes', false, "exit", 1 end
    return '|   "AppleClamshellState"\t= No  \r\n', true, "exit", 0
end
assert(AutoPolicy.lidClosed() == nil and AutoPolicy.lidClosed() == nil)
assert(AutoPolicy.lidClosed() == false and syncReads == 3)
local reads = #tasks
AutoPolicy.snapshotAsync(save)
assert(#tasks == reads and snapshots[#snapshots].lidKnown and not snapshots[#snapshots].lidClosed)

-- 供电事件不能覆盖切屏去抖，让随后到来的轮询抢先应用旧显示器状态。
local applied = #reasons
policy.screenWatcher.fire()
policy:debounced("供电变化")
policy.pollTimer.fire()
assert(#reasons == applied)
policy.changeTimer.fire()
assert(#reasons == applied + 1 and reasons[#reasons] == "屏幕变化")

-- 单屏名称为空时应等待。支持 UUID 的系统不能因暂时取不到它而改用数字 ID。
local name, uuid
local display = {id = function() return 123 end, getUUID = function() return uuid end,
    name = function() return name end}
displays = {display}
for _, value in ipairs({false, "", "  "}) do
    name = value or nil
    assert(AutoPolicy.screenMode() == nil)
    AutoPolicy.snapshotAsync(save)
    assert(snapshots[#snapshots].screensAvailable == false and #tasks == reads)
end
name = "Built-in Retina Display"
assert(AutoPolicy.screenMode() == false)
policy:setManual(true)
uuid = "internal"
policy:refresh()
assert(policy:isManual())
for _, value in ipairs({false, "", "  ", "internal"}) do
    uuid = value or nil
    policy:refresh()
    assert(policy:isManual())
end
uuid = "different"
policy:refresh()
assert(not policy:isManual())
-- 合盖任务退出时发生热拔，仍须释放本批回调，下一次有效检查能够继续。
local function unavailable() error("屏幕已拔出") end
local allScreens = hs.screen.allScreens
for _, broken in ipairs({unavailable, function() return nil end, function() return {{name=unavailable}} end}) do
    name = "External"
    policy.screenWatcher.fire()
    local before = #snapshots
    AutoPolicy.snapshotAsync(save)
    AutoPolicy.snapshotAsync(save)
    hs.screen.allScreens = broken
    tasks[#tasks].done(0, '"AppleClamshellState" = No')
    assert(#snapshots==before+2 and not snapshots[#snapshots].screensAvailable)
    hs.screen.allScreens = allScreens
    policy.screenWatcher.fire()
    AutoPolicy.snapshotAsync(save)
    tasks[#tasks].done(0, '"AppleClamshellState" = Yes')
    assert(#snapshots==before+3 and snapshots[#snapshots].lidClosed)
end
print("auto_policy OK")
