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
        local timer = {delay=delay, fire=fn, stop=function(self) self.stopped=true end}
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
print("window_auto_close OK")
