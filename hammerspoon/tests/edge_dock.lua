-- 从 hammerspoon 目录运行 lua tests/edge_dock.lua。假窗口、假时钟，仅操作临时文件。
package.path = "./lib/?.lua;" .. package.path

local function noop() end
local function watcher(fn)
    return {
        callback = fn, running = function(self) return self.active == true end,
        start = function(self) self.active = true return self end,
        stop = function(self) self.active = false end,
    }
end

local queue = {}
local function after(delay, fn)
    local t = watcher(fn):start()
    t.delay = delay
    queue[#queue + 1] = t
    return t
end
local function advance(delay)
    local t = assert(table.remove(queue, 1))
    assert(t.delay == delay)
    if t:running() then t:stop() t.callback() end
end

local screen = {
    id = function() return 1 end,
    frame = function() return {x = 0, y = 0, w = 1440, h = 900} end,
}
local app = { name = function() return "WeChat" end, allWindows = function() return {} end }
local frame = {x = 150, y = 100, w = 700, h = 650}
local win = {
    id = function() return 12 end, title = app.name,
    application = function() return app end, screen = function() return screen end,
    frame = function() return frame end, isStandard = function() return true end,
    focus = noop,
}
local saved = {{slotIndex = 7, appName = "WeChat", winTitle = "WeChat", originalFrame = frame}}
local wake = {
    new = watcher, systemDidWake = 1, screensDidWake = 2,
    screensDidLock = 3, screensDidUnlock = 4, systemWillSleep = 5,
}
local bindings, mainReady, enumerations = {}, false, 0
hs = {
    timer = {new = function(_, fn) return watcher(fn) end, doAfter = after, secondsSinceEpoch = os.time},
    mouse = {getCurrentScreen = win.screen, absolutePosition = function() return {x = 0, y = 0} end},
    screen = {watcher = {new = watcher}, allScreens = function() return {screen} end},
    window = {
        filter = {new = function() return {subscribe = noop, unsubscribeAll = noop} end},
        focusedWindow = function() return win end, allWindows = function() return {} end,
        get = function() enumerations = enumerations + 1 return win end,
    },
    application = {watcher = {new = watcher}, runningApplications = function()
        enumerations = enumerations + 1
        return {app}
    end},
    eventtap = {new = function(_, fn) return watcher(fn) end, event = {types = {mouseMoved = 1}}},
    distributednotifications = {new = watcher}, caffeinate = {watcher = wake},
    canvas = {windowLevels = {}, new = function()
        return {level = noop, show = noop, frame = noop, appendElements = noop, removeElement = noop, delete = noop}
    end},
    geometry = {rect = function(x,y,w,h) return {x=x,y=y,w=w,h=h} end},
    json = {decode = function() return saved end, encode = function(data) saved = data return "[]" end},
}
EdgeDockConfig = {
    maxSlots = 7, topMargin = 0, bottomMargin = 0, barGap = 1, barWidth = 5,
    colors = {dark = {}}, knownAppColors = {}, showMask = false, saveWindowSize = true,
}
Alert = {appearance = function() return "dark" end}
Shortcuts = {bind = function(key, fn) bindings[key] = fn end}
notify = noop
function setWinFrame(_, value) frame = value end
function isWeChatAppName(name) return name == "WeChat" end
function isWeChatMainWindowTitle(name) return name == "WeChat" end
function findWeChatMainWindow() if mainReady then return win end end

EDGEDOCK_STATE_FILE = os.tmpname()
require("auto_policy")
require("edge_dock")
require("edge_dock_automation")
local slotFrame, slotScreen = EdgeDock.getSlotScreenFrame({screenId=1})
assert(slotScreen == screen and slotFrame.w == 1440)
local _, fallbackScreen = EdgeDock.getSlotScreenFrame({screenId=99})
assert(fallbackScreen == screen)
local timer = EdgeDock.validationTimer
assert(not timer:running() and not bindings.dock8)
advance(1)
assert(not timer:running(), "微信尚未就绪时不轮询空槽位")
mainReady = true
advance(1)
assert(timer:running() and EdgeDock.slots[7].win == win and frame.x == 1439)
enumerations = 0
timer.callback()
EdgeDock.saveState()
assert(enumerations == 0 and saved[1].slotIndex == 7, "已缓存的窗口不应触发全量查找")
EdgeDock.slots[7].hideTimer = EdgeDock.after(1, function() error("微信恢复后仍触发旧隐藏动作") end)
assert(EdgeDock.recoverSlotWindow(7))
assert(EdgeDock.slots[7].hideTimer == nil and EdgeDock.slots[7].originalFrame.x == 150)
advance(1)
local fire = EdgeDock.caffeinateWatcher.callback
fire(wake.screensDidLock)
assert(not timer:running())
fire(wake.screensDidUnlock)
assert(timer:running())
fire(wake.systemWillSleep)
assert(not timer:running())
fire(wake.systemDidWake)
fire(wake.screensDidWake)
assert(not timer:running(), "补检前不应恢复验证定时器")
advance(5)
assert(timer:running())
bindings.undock7()
assert(not timer:running() and frame.x == 150 and #saved == 0)
bindings.dock2()
assert(timer:running() and saved[1].slotIndex == 2)
EdgeDock.slots[2].hideTimer = EdgeDock.after(1, function() error("旧隐藏回调没有取消") end)
bindings.undock2()
advance(1)
fire(wake.screensDidWake)
assert(not timer:running())
EdgeDock.screenWatcher.callback()
EdgeDock.screenWatcher.callback()
EdgeDock.refreshDisplay()
for _ = 1, 2 do
    assert(not queue[1]:running(), "新显示器刷新应取消先前排队的回调")
    advance(0.3)
end
EdgeDock.after(1, function() error("旧会话执行了过期回调") end)
EdgeDock.stop()
EdgeDock.start()
advance(1)
assert(not EdgeDock.validationTimer:running())
EdgeDock.stop()
os.remove(EDGEDOCK_STATE_FILE)
print("Edge Dock OK")
