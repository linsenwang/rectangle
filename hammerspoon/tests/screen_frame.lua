-- 在 hammerspoon/ 下执行 lua tests/screen_frame.lua。虚拟时间、任务和屏幕，不会改变系统设置。
package.path = "./lib/?.lua;" .. package.path
local time, queue, timerCreations = 0, {}, 0
local function after(delay, fn)
    local timer = { at = time + delay, fn = fn }
    function timer:stop() self.stopped = true end
    table.insert(queue, timer)
    return timer
end

local function advance(seconds)
    local untilTime = time + seconds
    while #queue > 0 do
        table.sort(queue, function(a, b) return a.at < b.at end)
        if queue[1].at > untilTime then break end
        local timer = table.remove(queue, 1)
        time = timer.at
        if not timer.stopped then timer.fn() end
    end
    time = untilTime
end

local function delayed(delay, fn)
    timerCreations = timerCreations + 1
    local timer
    return {
        start = function()
            if timer then timer:stop() end
            timer = after(delay, fn)
        end,
        stop = function() if timer then timer:stop() end end,
    }
end

local function watcher(fn)
    return {
        start = function() end,
        stop = function(self) self.stopped = true end,
        fire = fn,
    }
end

local external, hidden, fullscreen, offline = false, false, false, false
local prefReads, scriptReads, writes = 0, 0, {}
local screenReads, denyRead, fallbackReads = 0, false, 0
local prefDelay, prefCode, fallbackCode = 0.05, 0, 0
local screenID = 1
local screen = {
    id = function() return screenID end,
    name = function() return external and "External" or "Built-in" end,
    fullFrame = function() return {x = -1600, y = 10, w = 1600, h = 900} end,
}
local mt = {frame = function() return {y = -1} end}
local frames = {}
hs = {
    timer = {doAfter = function(delay, fn)
        timerCreations = timerCreations + 1
        return after(delay, fn)
    end, delayed = {new = delayed}, secondsSinceEpoch = function() return time end},
    screen = {allScreens = function()
        screenReads = screenReads + 1
        return offline and {} or {screen}
    end, watcher = {new = watcher}},
    application = {watcher = {new = watcher, activated = 1}},
    caffeinate = {watcher = {new = watcher, systemWillSleep = 1, systemDidWake = 2,
        screensDidWake = 3, sessionDidBecomeActive = 4}},
    getObjectMetatable = function() return mt end,
    geometry = {rect = function(x,y,w,h) return {x=x,y=y,w=w,h=h} end},
    json = {decode = function(out)
        local top = assert(tonumber(out))
        return {{id = 1, left = 0, top = top, fullW = 1600, fullH = 900, w = 1600, h = 900 - top}}
    end},
    osascript = {applescript = function(cmd)
        if cmd:find("to get") then
            scriptReads = scriptReads + 1
            if denyRead then return false end
            return true, hidden
        end
        hidden = cmd:match("true$") ~= nil
        assert(hidden == not external, "旧请求改写了新屏幕设置")
        table.insert(writes, hidden)
        return true
    end},
    execute = function(cmd)
        assert(cmd:find("AppleMenuBarVisibleInFullscreen %-bool false"))
        fullscreen = false
        return "", true
    end,
    task = {new = function(path, cb, args)
        return {start = function()
            if path == "/usr/bin/defaults" then
                assert(args[1] == "read")
                if args[3] == "_HIHideMenuBar" then
                    fallbackReads = fallbackReads + 1
                    local response, code = hidden and "1" or "0", fallbackCode
                    after(0.5, function() cb(code, response) end)
                    return true
                end
                prefReads = prefReads + 1
                local response, code = fullscreen and "1" or "0", prefCode
                after(prefDelay, function() cb(code, response) end)
            else
                assert(path == "/usr/bin/osascript")
                table.insert(frames, cb)
            end
            return true
        end, terminate = function() end}
    end},
}
dofile("lib/auto_policy.lua")
dofile("lib/menu_bar_auto_hide.lua")
local policy = MenuBarAutoHide.policy

-- 启动时实际改变偏好，并在第一次复查前切到外接屏。
advance(0.4)
assert(hidden)
external = true
policy.screenWatcher.fire()
advance(16)
assert(#writes == 2 and not hidden and prefReads == 3)
local reads = prefReads
local scans = screenReads
for _ = 1, 5 do
    policy.appWatcher.fire(nil, hs.application.watcher.activated)
    advance(0.1)
end
advance(4)
assert(prefReads == reads + 1 and scriptReads == prefReads, "连续应用切换没有合并")
assert(screenReads == scans + 1, "偏好未变时不必重复枚举屏幕")

-- 只修正全屏偏好，然后确认一次；普通菜单栏无须改写。
fullscreen = true
policy:refresh()
advance(0.1)
policy.appWatcher.fire(nil, hs.application.watcher.activated)
advance(0.8)
assert(prefReads == reads + 2, "应用切换不应抢在写后复查前重复查询")
advance(1.1)
assert(not fullscreen and #writes == 2 and prefReads == reads + 3)

-- 自动化权限不可用时，异步回退查询也必须丢弃过期结果。
hidden, denyRead = true, true
policy:refresh()
advance(0.1)
assert(fallbackReads == 1)
hidden, denyRead = false, false
policy:refresh()
advance(1)
assert(#writes == 2)

-- 新查询已完成后才返回的旧结果不能覆盖新请求。
prefDelay = 1.5
policy:refresh()
external = false
policy.screenWatcher.fire()
prefDelay = 0.05
advance(3)
assert(hidden and #writes == 3)
hidden = false
policy:refresh()
policy:stop()
advance(1)
assert(policy.appWatcher.stopped and #writes == 3)

-- 启动时未枚举出屏幕不应写偏好，显示器就绪后启动补检会自动恢复。
offline = true
policy:start()
advance(1)
assert(#writes == 3)
offline = false
advance(2)
assert(hidden and #writes == 4)

-- 进入手动模式时取消写后复查、前台切换和补检。显隐产生的屏幕事件不能恢复。
assert(policy.verifyTimer and not MenuBarAutoHide.isManual())
policy.appWatcher.fire(nil, hs.application.watcher.activated)
assert(MenuBarAutoHide.setManual(true))
assert(not policy.verifyTimer)
hidden = false
reads = prefReads
policy.screenWatcher.fire()
policy.appWatcher.fire(nil, hs.application.watcher.activated)
policy.wakeWatcher.fire(hs.caffeinate.watcher.systemDidWake)
advance(15)
assert(MenuBarAutoHide.isManual() and prefReads == reads and not hidden)
policy:stop()
policy:start()
advance(1)
assert(MenuBarAutoHide.isManual() and prefReads == reads)

-- 恢复时开始的异步读取不能覆盖再次暂停后的手动设置。
MenuBarAutoHide.setManual(false)
assert(prefReads == reads + 1)
MenuBarAutoHide.setManual(true)
advance(1)
assert(not hidden and #writes == 4)
screenID = 2
policy.screenWatcher.fire()
advance(2)
assert(not MenuBarAutoHide.isManual() and hidden and #writes == 5)

-- defaults 读取较慢时，连续切换应用不可反复废弃正在进行的查询。
reads = prefReads
local scripts = scriptReads
prefDelay = 1.5
policy:refresh()
for _ = 1, 2 do
    policy.appWatcher.fire(nil, hs.application.watcher.activated)
    advance(0.7)
end
assert(prefReads == reads + 1, "慢查询尚未结束就启动了重复的 defaults")
advance(4)
assert(prefReads == reads + 2 and scriptReads == scripts + 2, "应用切换只应补查最终状态一次")

-- 授权失败后的异步回退也属于同一次读取，不能被应用切换打断。
reads = prefReads
prefDelay, denyRead = 0.8, true
policy:refresh()
advance(0.5)
policy.appWatcher.fire(nil, hs.application.watcher.activated)
advance(0.7)
assert(prefReads == reads + 1)
denyRead = false
advance(3)
assert(prefReads == reads + 2)

-- 两种 defaults 读取失败均需释放请求，下一次应用切换才能继续检查。
prefDelay = 0.05
for _, fallback in ipairs({false, true}) do
    reads = prefReads
    denyRead, prefCode, fallbackCode = fallback, fallback and 0 or 2, 2
    policy:refresh()
    advance(1)
    assert(not policy.request and not policy.verifyTimer)
    denyRead, prefCode, fallbackCode = false, 0, 0
    policy.appWatcher.fire(nil, hs.application.watcher.activated)
    advance(1)
    assert(prefReads == reads + 2)
end

-- 睡眠期间清理尚未返回的读取。切屏和唤醒连续到达，只在稳定后检查一次。
policy:refresh()
reads, scripts = prefReads, scriptReads
policy.wakeWatcher.fire(hs.caffeinate.watcher.systemWillSleep)
policy.appWatcher.fire(nil, hs.application.watcher.activated)
advance(1)
assert(prefReads == reads and scriptReads == scripts)
policy.wakeWatcher.fire(hs.caffeinate.watcher.systemDidWake)
policy.screenWatcher.fire()
advance(2)
assert(prefReads == reads)
advance(2)
assert(prefReads == reads + 1 and scriptReads == scripts + 1)

-- 唤醒检查时还没有显示器。列表恢复后即使系统没再发切屏事件也应补查一次。
reads, offline = prefReads, true
policy.wakeWatcher.fire(hs.caffeinate.watcher.systemDidWake)
advance(3.1)
assert(prefReads == reads and policy.pendingReason)
offline = false
advance(1)
assert(prefReads == reads + 1 and not policy.pendingReason)

-- 设置返回成功但读回未生效，且每次写入都触发同屏变化，依然必须在五次尝试后停止。
local runScript, attempts = hs.osascript.applescript, 0
hidden = false
hs.osascript.applescript = function(cmd)
    if cmd:find("to get") then return true, hidden end
    attempts = attempts + 1
    after(0.02, policy.screenWatcher.fire)
    return true
end
policy:refresh()
advance(120)
assert(attempts==5 and not policy.verifyTimer and not policy.pendingReason)
policy.appWatcher.fire(nil, hs.application.watcher.activated)
advance(3)
assert(attempts==5, "同一偏好不生效时切换应用不能重开一轮写入")
hs.osascript.applescript = runScript
hidden = true
policy:refresh()
advance(1)
assert(not policy.verifyAttempts, "偏好已生效时重置重试次数")

local oldApp = policy.appWatcher
policy:stop()
policy:start()
reads = prefReads
oldApp.fire(nil, hs.application.watcher.activated)
advance(1)
assert(prefReads == reads, "上一轮监听器不应触发新的查询")
policy:stop()
screenID = 1

-- 查询过程中多次切换显示器，只重查一次。旧结果即使屏幕 ID 一样也不能生效。
local displayUpdates, reflows, protections = 0, 0, 0
EdgeDock = {refreshDisplay = function() displayUpdates = displayUpdates + 1 end}
WindowProfile = {
    scheduleReapply = function() reflows = reflows + 1 end,
    suppressRecording = function() protections = protections + 1 end,
}
local function top() return mt.frame(screen).y end
dofile("lib/screen_frame.lua")
ScreenFrame.refresh(true)
assert(#frames == 1 and top() == -1)
local created = timerCreations
for _ = 1, 100 do ScreenFrame.screenWatcher.fire() end
assert(timerCreations == created, "连续切屏应复用去抖计时器")
advance(0.5)
assert(#frames == 1)
frames[1](0, "10")
assert(#frames == 2 and top() == -1)
frames[2](0, "25")
assert(top() == 35 and displayUpdates == 1 and reflows == 0 and protections == 0)
WindowProfile.initialRecorded = time
advance(2)
assert(#frames == 3 and protections == 1)
frames[3](0, "25")
assert(reflows == 1 and displayUpdates == 1)

-- JSON 损坏或进程超时保持上次缓存，自动恢复。超时进程的迟到回调应被忽略。
ScreenFrame.refresh(true)
frames[4](0, "invalid")
assert(top() == 35)
advance(7.2)
assert(top() == 35 and #frames == 5)
advance(1.0)
assert(#frames == 6)
frames[6](0, "0")
frames[5](0, "25")
assert(top() == 10 and displayUpdates == 2 and reflows == 2)

-- 正在等待的菜单栏重排不能早于缓存更新，重复切换应取消上一次重排。
ScreenFrame.menuBarChanged()
advance(0.1)
ScreenFrame.menuBarChanged()
advance(0.15)
assert(#frames == 6)
advance(0.15)
assert(#frames == 7 and reflows == 2)
frames[7](0, "20")
assert(reflows == 3 and top() == 30)
for _, delay in ipairs({3, 7, 50, 60, 60}) do
    advance(delay)
    frames[#frames](0, "20")
end
local settled = #frames
advance(299)
assert(#frames == settled, "稳定后仍在高频查询")
advance(1)
assert(#frames == settled + 1)
frames[#frames](0, "20")

-- 系统时间回拨后仍可主动刷新。屏幕内缩量越界时保留原缓存并自动重试。
local now = time
time = time - 5
ScreenFrame.refresh()
assert(#frames == settled + 2)
frames[#frames](0, "-1")
assert(top() == 30)
advance(1.1)
assert(#frames == settled + 3)
frames[#frames](0, "20")
time = now

-- 菜单栏显隐引起后续屏幕事件。去抖期间碰巧到期的刷新须合并，3 秒和 10 秒补检仍保留。
local before, applied = #frames, reflows
ScreenFrame.menuBarChanged()
advance(0.1)
for _ = 1, 5 do ScreenFrame.screenWatcher.fire() end
ScreenFrame.refresh(true, "轮询", true)
assert(#frames == before)
for i, delay in ipairs({0.5, 2.5, 7}) do
    advance(delay)
    assert(#frames == before + i)
    frames[#frames](0, "0")
    assert(reflows == applied + i)
end

-- 睡眠取消补检、轮询和已有请求。旧 osascript 迟到也不能写回睡眠前的坐标。
ScreenFrame.menuBarChanged()
advance(0.25)
before = #frames
local events = hs.caffeinate.watcher
ScreenFrame.wakeWatcher.fire(events.systemWillSleep)
ScreenFrame.screenWatcher.fire()
ScreenFrame.refresh(true)
frames[before](0, "25")
advance(305)
assert(top() == -1 and #frames == before)
ScreenFrame.wakeWatcher.fire(events.systemDidWake)
ScreenFrame.wakeWatcher.fire(events.screensDidWake)
ScreenFrame.wakeWatcher.fire(events.sessionDidBecomeActive)
advance(0.6)
assert(#frames == before + 1)
frames[#frames](0, "15")
assert(top() == 25)
advance(299)
assert(#frames == before + 1)
advance(1)
assert(#frames == before + 2)
frames[#frames](0, "15")

-- 系统尚未发出屏幕事件，快捷键已读到新的完整边界。只用已有读数，当场回退原生区域。
local count, scans = #frames, screenReads
local all = {screen}
ScreenFrame.observeGeometry(all, {screen:fullFrame()})
assert(top()==25 and screenReads==scans)
local altered = {x=-1440,y=10,w=1440,h=900}
for _=1,100 do ScreenFrame.observeGeometry(all, {altered}) end
assert(top()==-1 and screenReads==scans and #frames==count)
advance(0.5)
assert(#frames==count+1)
frames[#frames](0, "15")
assert(top()==25)
ScreenFrame.observeGeometry(all, {{x=0,y=10,w=1600,h=900}})
assert(top()==-1, "相同分辨率也要处理原点变化")
ScreenFrame.screenWatcher.fire()
advance(0.5)
assert(#frames==count+2, "观察结果与稍后到达的真实通知应合并")
print("screen_frame OK")
