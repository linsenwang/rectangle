-- 在 hammerspoon/ 下执行 lua tests/screen_frame.lua。虚拟时间、任务和屏幕，不会改变系统设置。
package.path = "./lib/?.lua;" .. package.path
local time, queue = 0, {}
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
local prefDelay = 0.05
local screenID = 1
local screen = {
    id = function() return screenID end,
    name = function() return external and "External" or "Built-in" end,
    fullFrame = function() return {x = -1600, y = 10, w = 1600, h = 900} end,
}
local mt = {frame = function() return {y = -1} end}
local frames = {}
hs = {
    timer = {doAfter = after, delayed = {new = delayed}, secondsSinceEpoch = function() return time end},
    screen = {allScreens = function()
        screenReads = screenReads + 1
        return offline and {} or {screen}
    end, watcher = {new = watcher}},
    application = {watcher = {new = watcher, activated = 1}},
    caffeinate = {watcher = {new = watcher, systemDidWake = 2}},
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
                    local response = hidden and "1" or "0"
                    after(0.5, function() cb(0, response) end)
                    return true
                end
                prefReads = prefReads + 1
                local response = fullscreen and "1" or "0"
                after(prefDelay, function() cb(0, response) end)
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
for _ = 1, 4 do ScreenFrame.screenWatcher.fire() end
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
print("screen_frame OK")
