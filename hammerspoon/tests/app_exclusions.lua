-- lua tests/app_exclusions.lua。前台事件和触控板按键均为离线模拟。
package.path = "./lib/?.lua;" .. package.path
local function app(name, bundle)
    return {name=function() return name end, bundleID=function() return bundle end}
end
local remote = app("Remote Desktop", "com.example.remote")
local browser = app("浏览器", "com.example.browser")
local front, watch, lookups, starts, stops = remote, nil, 0, 0, 0
local function activate(target)
    front = target
    watch(target:name(), 1, target)
end
hs = {application = {
    frontmostApplication = function() lookups = lookups + 1 return front end,
    watcher = {activated=1, new=function(fn)
        watch = fn
        return {start=function() starts=starts+1 end, stop=function() stops=stops+1 end}
    end},
}}
AppExclusionsConfig = {apps={}}
local exclusions = require("app_exclusions")
local win = {application=function() error("不应读取窗口") end}
assert(not exclusions.frontmost("snap") and not exclusions.window(win, "reflow"))
assert(lookups == 0 and starts == 0 and not watch)

AppExclusionsConfig.apps = {
    ["remote desktop"] = {gestures=true, snap=false},
    ["COM.EXAMPLE.REMOTE"] = {snap=true},
    ["浏览器"] = true,
}
exclusions.refresh()
assert(starts == 1 and lookups == 1)
for _ = 1, 1000 do
    assert(exclusions.frontmost("snap") and exclusions.frontmost("gestures"))
    assert(not exclusions.frontmost("reflow"))
end
assert(lookups == 1, "事件热路径不再查询前台")
win.application = function() return browser end
assert(exclusions.window(win, "reflow") and exclusions.window(win, "gestures"))
local editor = app("Editor", nil)
watch("Editor", 2, editor)
assert(exclusions.frontmost("snap"), "不相关通知不改变暂停状态")

-- 手势加载时已命中，离开时自动恢复。跨应用的半次手势不应触发快捷键。
local btt, sync, handle
local listener = {
    start=function(self) self.enabled=true end, stop=function(self) self.enabled=false end,
    isEnabled=function(self) return self.enabled end,
}
local T = setmetatable({}, {__index=function(_, k) return k end})
hs.eventtap = {event={types=T, properties=T}, new=function(_, fn) handle=fn return listener end}
hs.timer = {doEvery=function(_, fn) sync=fn return {stop=function() end} end}
hs.application.applicationsForBundleID=function() return btt and {true} or {} end
GestureConfig = {drawings=true, drawButton=1, deferToBTT=true, showTrail=false, minSize=30}
local gestures = require("input_gestures")
assert(not listener.enabled)
activate(editor)
assert(listener.enabled)
local function mouse(kind)
    return {
        getType=function() return kind end, getProperty=function() end,
        timestamp=function() return 1e9 end, location=function() return {x=0,y=0} end,
        getFlags=function() return {} end, copy=function(self) return self end,
    }
end
assert(handle(mouse(T.rightMouseDown)))
activate(browser)
assert(not listener.enabled and exclusions.frontmost("reflow"))
assert(not handle(mouse(T.rightMouseDown)), "已入队的事件也不拦截")
sync()
assert(not listener.enabled)
btt = true
activate(editor)
assert(not listener.enabled)
btt = false
sync()
assert(listener.enabled and not handle(mouse(T.rightMouseUp)))
activate(remote)
local oldWatcher = watch
AppExclusionsConfig.apps = {}
exclusions.refresh()
assert(listener.enabled and not exclusions.frontmost("snap") and stops == 1)
assert(lookups == 1, "清空规则时无需读取前台")
gestures.stop()
AppExclusionsConfig.apps = {Editor=true}
exclusions.refresh()
oldWatcher("Editor", 1, editor)
assert(not exclusions.frontmost("snap"), "已停用的监听器不能按新规则暂停前台应用")
watch("Editor", 1)
assert(not exclusions.frontmost("snap"), "回查到前台应用后不能混用旧事件的名称")
activate(editor)
oldWatcher("Remote Desktop", 1, remote)
assert(exclusions.frontmost("snap"), "迟到的旧事件不能解除当前应用的暂停")
activate(remote)
assert(not listener.enabled, "手动停止后不能被切换应用重新打开")
print("app_exclusions OK")
