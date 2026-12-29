-- lua tests/window_auto_close.lua。模拟应用事件、窗口过滤器和关闭倒计时。
package.path = "./lib/?.lua;" .. package.path
local timers, handler, filter, callbacks = {}, nil, nil, {}
local names, bundles, scans, closed = 0, 0, 0, 0
local function noop() end
local function window(full)
    return {
        isStandard=function() return true end, isFullScreen=function() return full end,
        close=function() closed = closed + 1 return true end,
    }
end
local windows = {window(false), window(true)}
local app = {
    name=function() names = names + 1 return "QQ" end,
    bundleID=function() bundles = bundles + 1 return "com.example.qq" end,
    isFrontmost=function(self) return self.front end, front=true,
    allWindows=function() scans = scans + 1 return windows end,
}
local watcher = {
    activated=1, deactivated=2, terminated=3, launched=4, unhidden=5, hidden=6,
    new=function(fn) handler = fn return {start=noop, stop=noop} end,
}
hs = {
    timer = {doAfter=function(delay, fn)
        local timer = {delay=delay, fire=fn, stop=function(self) self.stopped=true end,
            nextTrigger=function(self) return self.delay end}
        timers[#timers + 1] = timer
        return timer
    end},
    application = {
        watcher=watcher, get=function(key) if key == "qq" then return app end end,
        runningApplications=function() return {} end,
    },
    window = {filter = {
        windowFocused="focused", windowCreated="created", windowDestroyed="destroyed",
        new = function(predicate)
            filter = predicate
            return {subscribe=function(_, key, fn) callbacks[key]=fn end, unsubscribeAll=noop}
        end,
    }},
}
AutoCloseConfig = {apps={qq=60, Other=10, ["com.example.web"]=25}}
dofile("lib/window_auto_close.lua")
local win = {application=function() return app end}
assert(filter(win) and names == 1 and bundles == 1 and #timers == 0)
app.front = false
handler(nil, watcher.deactivated, app)
assert(#timers == 1 and timers[1].delay == 60 and names == 2 and bundles == 2)
app.front = true
callbacks.focused(win)
assert(timers[1].stopped)
scans = 0
callbacks.destroyed()
assert(scans == 0)
app.front = false
handler(nil, watcher.deactivated, app)
scans = 0
timers[2].fire()
assert(scans == 1 and closed == 1, "只查一次窗口，跳过全屏窗口")
handler(nil, watcher.hidden, app)
windows = {}
callbacks.destroyed()
assert(timers[3].stopped)
app.bundleID = function() return "COM.EXAMPLE.WEB" end
app.name = function() return "Browser" end
assert(filter(win))
WindowAutoClose.stop()

-- hs.application.get 会查找名称子串、窗口标题；自动关闭只允许精确匹配。
local listed = 0
local wrong = {
    name=function() return "QQ Music" end, bundleID=function() return "com.example.music" end,
    allWindows=function() return {window(false)} end, isFrontmost=function() return false end,
}
app.name, app.bundleID = function() return "QQ" end, function() return "com.example.qq" end
app.pid, app.isRunning = function() return 100 end, function(self) return not self.exited end
windows = {window(false)}
hs.application.get = function() return wrong end
hs.application.runningApplications = function() listed=listed+1 return {wrong,app} end
AutoCloseConfig = {apps={qq=30, Other=5, ["com.example.web"]=60}}
timers, closed = {}, 0
dofile("lib/window_auto_close.lua")
assert(listed==1 and #timers==1 and timers[1].delay==30, "启动只枚举应用一次，不能误匹配 QQ Music")

-- 已取消的计时器即使进入队列也不得影响新一轮倒计时。
handler(nil, watcher.activated, app) -- 此时 isFrontmost 仍滞后为 false
assert(timers[1].stopped and #timers==1)
handler(nil, watcher.deactivated, app)
timers[1].fire()
assert(closed==0 and listed==1)
callbacks.focused(win)
assert(timers[2].stopped and #timers==2)
handler(nil, watcher.deactivated, app)
app.front=true
timers[3].fire()
assert(closed==0, "到期前已切回前台")
app.front=false

-- terminated 事件的应用名称通常为空，应用对象只能提供 PID。
handler(nil, watcher.hidden, app)
handler(nil, watcher.terminated, {pid=function() return 101 end})
assert(not timers[4].stopped)
handler(nil, watcher.terminated, {pid=app.pid})
assert(timers[4].stopped)
timers[4].fire()
assert(closed==0)
handler(nil, watcher.deactivated, app)
app.exited = true
timers[5].fire()
assert(closed==0, "退出事件缺失时不能把旧计时器转给重启后的应用")
app.exited = false

-- AX 读取失败时不关闭状态不明的窗口。批量关闭期间前台变化要立刻停止。
local function fail() error("模拟 AX 失效") end
local front = app.isFrontmost
handler(nil, watcher.deactivated, app)
app.isFrontmost = fail
timers[6].fire()
app.isFrontmost = front
assert(closed==0)
windows = {window(nil), window(false)}
windows[2].isFullScreen = fail
handler(nil, watcher.deactivated, app)
timers[7].fire()
assert(closed==0, "未确认窗口退出全屏，不能关闭")
windows = {window(false),window(false)}
windows[1].close = function() closed=closed+1 app.front=true return true end
handler(nil, watcher.deactivated, app)
timers[8].fire()
assert(closed==1 and listed==1)
app.front=false

handler(nil, watcher.deactivated, app)
WindowAutoClose.stop()
timers[9].fire()
handler(nil, watcher.deactivated, app)
callbacks.created(win)
assert(#timers==9 and closed==1 and not filter(win), "停止后的排队事件不得重新挂定时器")

-- 小数秒配置可正常使用；显式允许全屏的规则和手动 closeNow 保持有效。
app.front = true
windows = {window(true)}
AutoCloseConfig = {apps={["COM.EXAMPLE.QQ"]={idleSeconds=1.5, closeFullScreen=true}}}
dofile("lib/window_auto_close.lua")
assert(WindowAutoClose.closeNow("com.example.qq")==1 and closed==2)
app.front = false
handler(nil, watcher.deactivated, app)
assert(timers[10].delay==1.5)
timers[10].fire()
assert(closed==3)
WindowAutoClose.stop()

-- 窗口新建事件已经确认有窗口，无需再做全量扫描。销毁事件只核对所属进程。
local otherScans = 0
wrong.allWindows = function() otherScans=otherScans+1 return {window(false)} end
wrong.pid = function() return 102 end
AutoCloseConfig = {apps={QQ=30, ["QQ Music"]=60}}
windows = {window(false)}
dofile("lib/window_auto_close.lua")
local status = WindowAutoClose.status()
assert(status[1].closeInSeconds==30 and status[2].closeInSeconds==60)
scans, otherScans = 0, 0
for _=1,1000 do callbacks.created(win) end
assert(scans==0 and otherScans==0)
local latest = timers[#timers]
latest.fire()
latest.fire()
assert(scans==1 and closed==4)
callbacks.created(win)
windows = {}
callbacks.destroyed(win)
assert(timers[#timers].stopped and otherScans==0)
local retained = setmetatable({}, {__mode="v"})
do
    local retired = {name=app.name, bundleID=app.bundleID, allWindows=function() return {win} end}
    retained[1] = retired
    handler(nil, watcher.deactivated, retired)
end
WindowAutoClose.stop()
collectgarbage("collect")
assert(not retained[1], "回调仍在队列时也应释放已停止的应用实例")
print("window_auto_close OK")
