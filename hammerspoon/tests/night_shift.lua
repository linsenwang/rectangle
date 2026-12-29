-- 模拟编译、异步查询和合盖状态，不执行二进制或更改显示器偏好。
package.path = "./lib/?.lua;" .. package.path
local sourceTime, binaryTime, notices = 2, 1, 0
local function timer(_, fn)
    return {start=function() end, stop=function() end, fire=fn}
end
local function watcher(fn) return timer(0, fn) end
local builtin = {getUUID=function() return "builtin" end}
local external = {getUUID=function() return "external" end}
local displays = {builtin, external}
hs = {
    configdir = "/path with 'space",
    timer = {doAfter=timer, doEvery=timer, delayed={new=timer}},
    caffeinate = {watcher={new=watcher, systemWillSleep=1, systemDidWake=2}},
    screen = {watcher={new=watcher}, allScreens=function() return displays end},
    fs = {attributes=function(path)
        return {modification=path:match("%.m$") and sourceTime or binaryTime}
    end},
}
function notify() notices = notices + 1 end
dofile("lib/auto_policy.lua")
local task, snapshot
AutoPolicy.async.run = function(path, args, done, timeout)
    assert(not task and timeout > 0)
    task = {path=path, args=args, done=done}
    function task:terminate() self.terminated = true end
    return task
end
AutoPolicy.snapshotAsync = function(done)
    assert(not snapshot)
    snapshot = done
end
local function complete(command, output, code)
    assert(task.args[1] == command)
    local done = task.done
    task = nil
    done(code or 0, output or "", "")
end
local function screens(closed)
    local done = snapshot
    snapshot = nil
    done({external=true, lidClosed=closed})
end

dofile("lib/night_shift.lua")
local policy = NightShift.policy
assert(not policy.started and task.path == "/usr/bin/clang")
assert(task.args[6] == hs.configdir .. "/bin/nightshift" and task.args[7] == task.args[6] .. ".m")
complete("-O2")
assert(policy.started)
for _ = 1, 20 do NightShift.apply() end
complete("status", "off\n")
screens(true)
complete("on", "on")
assert(not task and not policy.busy)

-- 查询中切屏，不能用上个屏幕的快照写入。
NightShift.apply()
complete("status", "on")
policy.screenWatcher.fire()
screens(false)
assert(not task)
policy.changeTimer.fire()
complete("status", "on")
screens(false)
NightShift.apply()
complete("off", "off")
complete("status", "off")
screens(false)
assert(not task and not policy.busy)

-- 唤醒时还没枚举到显示器，不应把短暂的空列表当作内屏并关闭夜览。
NightShift.apply()
complete("status", "on")
local offline = snapshot
snapshot = nil
offline({external=false, lidClosed=false, screensAvailable=false})
assert(not task and not policy.busy and policy.pendingReason)
policy.changeTimer.fire()
complete("status", "on")
offline = snapshot
snapshot = nil
offline({external=false, lidClosed=false, screensAvailable=false})
assert(not task and not policy.busy and not policy.pendingReason)
NightShift.apply()
complete("status", "on")
local failedLid = snapshot
snapshot = nil
failedLid({external=true, lidClosed=false, lidKnown=false})
assert(not task and not policy.busy, "查询失败不等于开盖")

-- 睡眠取消自动写入，迟到回调与周期轮询都要等唤醒和切屏两个延时结束。
NightShift.apply()
complete("status", "off")
screens(true)
policy.wakeWatcher.fire(1)
assert(task.terminated)
complete("on", "", -1)
policy.pollTimer.fire()
NightShift.apply()
assert(not task and not policy.busy)
policy.wakeWatcher.fire(2)
policy.screenWatcher.fire()
policy.wakeTimer.fire()
assert(not task)
policy.changeTimer.fire()
complete("status", "on")
screens(true)
assert(not task and not policy.busy)

-- 手动控制期间丢弃正在进行的合盖查询，唤醒、轮询、重排和短暂无屏均不恢复。
assert(not NightShift.isManual())
NightShift.apply()
complete("status", "off")
assert(NightShift.setManual(true))
screens(true)
policy.pollTimer.fire()
displays = {external, builtin}
policy.screenWatcher.fire()
policy.changeTimer.fire()
policy.wakeWatcher.fire(2)
policy.wakeTimer.fire()
displays = {}
NightShift.apply()
assert(NightShift.isManual() and not task)
displays = {external, builtin}
policy:stop()
policy:start()
assert(NightShift.isManual() and not task)

-- 去抖和唤醒等待重叠时，只在屏幕稳定后恢复。
displays = {external}
policy.screenWatcher.fire()
policy.wakeWatcher.fire(2)
policy.changeTimer.fire()
assert(NightShift.isManual() and not task)
policy.wakeTimer.fire()
assert(not NightShift.isManual())
complete("status", "off")
screens(true)
assert(task.args[1] == "on")
NightShift.setManual(true)
assert(task.terminated)
complete("on", "", -1)
assert(not task and not policy.busy)

-- 暂停后立即恢复，不复用前一次的异步读数。
assert(not NightShift.setManual(false))
NightShift.setManual(true)
NightShift.setManual(false)
complete("status", "off")
assert(not snapshot)
complete("status", "on")
screens(true)
assert(not task and not policy.busy)

-- 失败要解除 busy；停止后迟到的回调不能启动新任务。
NightShift.apply()
complete("status", "unknown", 1)
assert(not policy.busy)
NightShift.apply()
policy:stop()
complete("status", "off")
assert(not task and not snapshot)
dofile("lib/night_shift.lua")
complete("-O2", "failed", 1)
assert(not NightShift.policy.started and notices == 1 and not task)
dofile("lib/night_shift.lua")
NightShift.policy:stop()
complete("-O2")
assert(not NightShift.policy.started and not task)
binaryTime = sourceTime
dofile("lib/night_shift.lua")
assert(task.args[1] == "status")
