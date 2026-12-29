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
local clocks, locations, checks, paints, writes = 0, 0, 0, 0, 0
local function paint() paints = paints + 1 end
local app = { name = function() return "WeChat" end, allWindows = function() return {} end }
local frame = {x = 150, y = 100, w = 700, h = 650}
local win = {
    id = function() return 12 end, title = app.name,
    application = function() return app end, screen = function() return screen end,
    frame = function() return frame end, isStandard = function() checks = checks + 1 return true end,
    focus = noop, raise = noop,
}
local saved = {{slotIndex = 7, appName = "WeChat", winTitle = "WeChat", originalFrame = frame}}
local wake = {
    new = watcher, systemDidWake = 1, screensDidWake = 2,
    screensDidLock = 3, screensDidUnlock = 4, systemWillSleep = 5,
}
local bindings, mainReady, enumerations = {}, false, 0
hs = {
    timer = {new = function(_, fn) return watcher(fn) end, doAfter = after,
        secondsSinceEpoch = function() clocks = clocks + 1 return os.time() end},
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
        return {level = noop, show = noop, frame = paint, appendElements = paint,
            removeElement = paint, elementAttribute = paint, delete = noop}
    end},
    geometry = {rect = function(x,y,w,h) return {x=x,y=y,w=w,h=h} end},
    json = {decode = function() return saved end, encode = function(data)
        writes = writes + 1
        saved = data
        return "[]"
    end},
}
EdgeDockConfig = {
    maxSlots = 7, topMargin = 0, bottomMargin = 0, barGap = 1, barWidth = 5,
    colors = {dark = {emptyBar = {alpha = 0.3}}, light = {emptyBar = {alpha = 0.2}}},
    knownAppColors = {}, showMask = false, saveWindowSize = true, hideDelay = 0,
    triggerRange = {leftExtend = 7, rightExtend = 5, topExtend = 5, bottomExtend = 5},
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
local mouse = {x = 100, y = 850}
hs.mouse.absolutePosition = function() return mouse end
local event = {location = function() locations = locations + 1 return mouse end}
local function move(n)
    for _ = 1, n do assert(EdgeDock.mouseWatcher.callback(event) == false) end
end
move(100)
assert(locations == 0 and clocks == 0, "单屏空槽位不需要读取事件位置和时钟")
advance(1)
assert(not timer:running(), "微信尚未就绪时不轮询空槽位")
mainReady = true
paints = 0
advance(1)
assert(timer:running() and EdgeDock.slots[7].win == win and frame.x == 1439)
assert(paints == 1, "恢复只需更改一个槽位的填充色")
paints = 0
EdgeDock.refreshBars()
assert(paints == 0, "无变化不应重绘")
Alert.appearance = function() return "light" end
EdgeDock.refreshBars()
assert(paints == 7, "外观切换需要重新配色")
move(100)
assert(clocks == 0, "窗口隐藏且远离边缘时不应读取时钟")
enumerations = 0
checks = 0
timer.callback()
assert(checks == 1, "每轮验证仅需一次标准窗口检查")
checks = 0
EdgeDock.saveState()
assert(checks == 1, "保存状态复用标准窗口检查结果")
assert(enumerations == 0 and saved[1].slotIndex == 7, "已缓存的窗口不应触发全量查找")
mouse.x = 1439
move(1)
assert(EdgeDock.slots[7].isShowing and frame.x == 740)
advance(0.05)
mouse.x = 100
move(1)
advance(0)
assert(not EdgeDock.slots[7].isShowing and frame.x == 1439)

-- 按应用调整悬停和离开延迟。指针在区域内反复移动不重置计时。
local config, slot = EdgeDockConfig, EdgeDock.slots[7]
config.appRules = {WeChat = {hoverDelay = 0.18, hideDelay = 0.3, autoReopen = false}}
config.hoverDelay, config.hideDelay, config.autoReopen = 0.5, 0.7, true
assert(not EdgeDock.autoReopenEnabled("WeChat") and EdgeDock.autoReopenEnabled("Music"))
mouse.x = 1439
move(100)
assert(#queue == 1 and slot.hoverTimer and not slot.isShowing)
mouse.x = 100
move(1)
assert(not queue[1]:running() and not slot.hoverTimer)
advance(0.18)
mouse.x = 1439
move(1)
mouse.y = 500 -- 拖动未产生 mouseMoved，回调也应核对实际位置
advance(0.18)
assert(not slot.isShowing)
mouse.y = 850
move(1)
slot.winId = 99
advance(0.18)
assert(not slot.isShowing, "槽位重连后旧回调不应显示新窗口")
slot.winId = 12
move(1)
EdgeDock.setSlot(7, {appName = "Music"})
assert(not queue[1]:running() and not slot.hoverTimer)
advance(0.18)
EdgeDock.setSlot(7, slot)
move(1)
EdgeDock.screenWatcher.callback()
assert(not queue[1]:running() and not slot.hoverTimer)
advance(0.18)
advance(0.3)
move(2)
advance(0.18)
assert(slot.isShowing)
advance(0.05)
mouse.x = 100
move(50)
assert(#queue == 1 and slot.hideTimer)
mouse.x = 1000
move(1)
advance(0.3)
assert(slot.isShowing and not slot.hideTimer, "返回窗口后应取消隐藏")
mouse.x = 100
move(1)
advance(0.3)
assert(not slot.isShowing)
config.appRules.WeChat = {autoReopen = false}
mouse.x = 1439
move(1)
advance(0.5)
assert(slot.isShowing, "未指定的字段应继承全局延迟")
advance(0.05)
mouse.x = 100
move(1)
advance(0.7)
assert(not slot.isShowing)
config.hoverDelay, config.hideDelay = 0, 0

-- 窗口失联时每轮定时校验只查一次窗口和应用。微信重开期间避免鼠标回调反复查询。
local getWindow = hs.window.get
hs.window.get = function() enumerations = enumerations + 1 end
local poll
hs.timer.doEvery = function(_, fn) poll = watcher(fn):start() return poll end
local opened = 0
AutoPolicy.async.run = function() opened = opened + 1 end
mainReady = false
EdgeDock.slots[7].win = nil
AutoDockConfig = {WeChat = 7}
hs.application.watcher.launched, hs.application.watcher.activated = 1, 2
local onApp = EdgeDock.autoDockWatcher.callback
onApp("WeChat", hs.application.watcher.activated)
onApp("WeChat", hs.application.watcher.launched)
advance(1.5)
assert(not EdgeDock.recoverSlotWindow(7) and opened == 0 and not poll,
    "关闭自动重开后，激活、启动和槽位恢复都不能主动打开主窗口")
config.autoReopen = false
config.appRules.WeChat = {autoReopen = true}
assert(not EdgeDock.autoReopenEnabled("Music") and EdgeDock.autoReopenEnabled("WeChat"))
enumerations = 0
timer.callback()
assert(enumerations == 2 and EdgeDock.slots[7], "窗口失联时不应重复枚举")
mouse.x = 1439
move(1)
assert(poll:running() and opened == 1)
enumerations = 0
move(100)
assert(enumerations == 0, "等待主窗口重开期间悬停不应触发额外查找")
for _ = 1, 120 do poll.callback() end
assert(not poll:running())
mainReady = true
hs.window.get = getWindow
move(1)
assert(EdgeDock.slots[7].isShowing, "重开超时后允许再次悬停")
advance(0.05)
config.appRules.WeChat.autoReopen = false
EdgeDock.slots[7].hideTimer = EdgeDock.after(1, function() error("微信恢复后仍触发旧隐藏动作") end)
assert(EdgeDock.recoverSlotWindow(7), "关闭重开不影响恢复现有窗口")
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
onApp("WeChat", hs.application.watcher.launched)
advance(1.5)
advance(0.2)
assert(EdgeDock.slots[7] and opened == 1, "用户自行启动后仍自动停靠")
bindings.undock7()
saved = {{slotIndex = 1, appName = "Music", originalFrame = frame}}
hs.application.get = noop
hs.application.launchOrFocus = function() error("关闭自动重开时不应在状态恢复时启动未运行的应用") end
EdgeDock.restoreState()
advance(1)
assert(not EdgeDock.slots[1] and #queue == 0)
bindings.dock3()
writes = 0
bindings.dock2()
assert(writes == 1 and not EdgeDock.slots[3], "移动槽位只保存一次最终状态")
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
config.appRules.WeChat.hoverDelay = 0.18
bindings.dock7()
mouse.x = 1439
move(1)
assert(EdgeDock.slots[7].hoverTimer)
EdgeDock.stop()
assert(not queue[2]:running())
saved = {}
EdgeDock.start()
advance(1)
advance(0.18)
assert(not EdgeDock.validationTimer:running())

-- 空槽位时多屏仍跟随指针。跨屏只移动已有小条，不需要重新创建矩形。
local second = {
    id = function() return 2 end,
    frame = function() return {x = 1440, y = 0, w = 1200, h = 800} end,
}
hs.screen.allScreens = function() return {screen, second} end
EdgeDock.refreshScreenCache()
hs.mouse.getCurrentScreen = function() return second end
mouse.x, mouse.y, paints = 1600, 300, 0
move(2)
assert(EdgeDock.currentBarScreenId == 2 and paints == 7)

-- 第二屏左端的窗口也靠近第一屏右端，必须复核所属屏幕。
local screenQueries = 0
local function candidate(x, owner)
    return {
        frame = function() return {x = x, y = 300, w = 500, h = 400} end,
        screen = function() screenQueries = screenQueries + 1 return owner end,
        application = win.application, isStandard = win.isStandard,
    }
end
local hidden = candidate(2639, second)
hs.window.allWindows = function() return {candidate(100, screen), candidate(1440, second), hidden} end
local recovered
function setWinFrame(w) assert(not recovered) recovered = w end
EdgeDock.recoverHiddenWindows()
assert(screenQueries == 2 and recovered == hidden)
EdgeDock.stop()
os.remove(EDGEDOCK_STATE_FILE)
print("Edge Dock OK")
