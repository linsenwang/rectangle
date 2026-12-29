-- 从 hammerspoon 目录运行 lua tests/edge_dock.lua。假窗口、假时钟，仅操作临时文件。
package.path = "./lib/?.lua;" .. package.path

local function noop() end
local function watcher(fn)
    return {
        callback = fn, running = function(self) return self.active == true end,
        isEnabled = function(self) return self.active == true end,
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
local app = { name = function() return "WeChat" end, allWindows = function() return {} end,
    bundleID = function() return "com.tencent.xinWeChat" end }
local frame = {x = 150, y = 100, w = 700, h = 650}
local focuses, raises, moves = 0, 0, 0
local win = {
    id = function() return 12 end, title = app.name,
    application = function() return app end, screen = function() return screen end,
    frame = function() return frame end, isStandard = function() checks = checks + 1 return true end,
    focus = function() focuses = focuses + 1 end, raise = function() raises = raises + 1 end,
}
local saved = {{slotIndex = 7, appName = "WeChat", winTitle = "WeChat", originalFrame = frame}}
local wake = {
    new = watcher, systemDidWake = 1, screensDidWake = 2,
    screensDidLock = 3, screensDidUnlock = 4, systemWillSleep = 5,
    sessionDidResignActive = 6, sessionDidBecomeActive = 7,
}
local bindings, mainReady, enumerations = {}, false, 0
hs = {
    timer = {new = function(_, fn) return watcher(fn) end, doAfter = after,
        secondsSinceEpoch = function() clocks = clocks + 1 return os.time() end},
    mouse = {getCurrentScreen = win.screen, absolutePosition = function() return {x = 0, y = 0} end},
    screen = {watcher = {new = watcher}, allScreens = function() return {screen} end},
    window = {
        filter = {new = function() return {
            subscribe = function(self, _, fn) self.callback = fn end, unsubscribeAll = noop,
        } end},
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
function setWinFrame(_, value, _, current)
    if current then assert(current == frame) end
    frame = value
    moves = moves + 1
    return true
end
function screenForWindowFrame(w, f) assert(f) return w:screen() end
function isWeChatAppName(name) return name == "WeChat" or name == "Weixin" or name == "微信" end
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
local screensRead, screenFrames = 0, 0
local allScreens, frameForScreen = hs.screen.allScreens, screen.frame
hs.screen.allScreens = function() screensRead = screensRead + 1 return {screen} end
screen.frame = function() screenFrames=screenFrames+1 return frameForScreen() end
for _=1,2 do
    local cache={}
    for _=1,7 do assert(EdgeDock.getSlotScreenFrame({screenId=1},cache).w==1440) end
end
assert(screensRead==2 and screenFrames==2, "同一次重排共享屏幕列表和尺寸，下一轮重新读取")
hs.screen.allScreens, screen.frame = allScreens, frameForScreen
local timer = EdgeDock.validationTimer
assert(not timer:running() and not bindings.dock8)
assert(not EdgeDock.mouseWatcher:isEnabled(), "单屏空槽不注册鼠标移动监听")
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
assert(EdgeDock.mouseWatcher:isEnabled(), "首次恢复槽位启用鼠标监听")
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
assert(checks == 1 and clocks == 0, "正常校验只需一次标准窗口检查，不读时钟")
checks = 0
EdgeDock.saveState()
assert(checks == 1, "保存状态复用标准窗口检查结果")
assert(enumerations == 0 and saved[1].slotIndex == 7, "已缓存的窗口不应触发全量查找")
mouse.x, moves = 1439, 0
screensRead, screenFrames = 0, 0
hs.screen.allScreens = function() screensRead = screensRead + 1 return {screen} end
screen.frame = function() screenFrames=screenFrames+1 return frameForScreen() end
move(20)
assert(EdgeDock.slots[7].isShowing and frame.x == 740)
assert(#queue == 0 and moves == 1 and focuses == 1 and raises == 1, "进入时只定位和聚焦一次")
mouse.x = 100
move(1)
assert(not EdgeDock.slots[7].isShowing and frame.x == 1439)
assert(#queue == 0 and moves == 2, "立即收起不经过定时器")
assert(screensRead==0 and screenFrames==0, "同屏预览与收起不应重新枚举屏幕")
hs.screen.allScreens, screen.frame = allScreens, frameForScreen

-- 预览过程中放大窗口后移入新增区域，不应按旧边界误收起。
EdgeDockConfig.saveWindowSize = false
mouse.x = 1439
move(2)
frame = {x = 540, y = 250, w = 900, h = 650}
mouse.x = 600
move(1)
assert(EdgeDock.slots[7].isShowing)
mouse.x = 100
move(1)
mouse.x = 1439
move(1)
assert(frame.x == 540 and frame.w == 900, "再次显示时保留新尺寸")
mouse.x = 100
move(1)
EdgeDockConfig.saveWindowSize = true

-- 居中暂停不受移出影响，窗口重新靠右后恢复自动收起。
function getUsableArea(sf) return sf end
mouse.x = 1439
move(2)
frame = {x = 370, y = 125, w = 700, h = 650}
mouse.x = 100
move(1)
assert(EdgeDock.slots[7].centeredPaused and EdgeDock.slots[7].isShowing)
frame = {x = 740, y = 250, w = 700, h = 650}
EdgeDock.slots[7].lastPreviewCheck = nil
move(1)
assert(not EdgeDock.slots[7].isShowing)

-- 相邻槽位触发区交叠。指针停在交界时只选最近的窗口，越过分界只切换一次。
local adjacent = setmetatable({id = function() return 13 end}, {__index = win})
EdgeDock.setSlot(6, {win = adjacent, winId = 13, appName = "Music",
    originalFrame = {x = 150, y = 100, w = 700, h = 650}})
local _, boundary = EdgeDock.getSlotPosition(7, screen:frame())
mouse.x, mouse.y, moves, focuses = 1439, boundary - 1, 0, 0
move(10)
assert(EdgeDock.slots[6].isShowing and not EdgeDock.slots[7].isShowing and moves == 1)
mouse.y = boundary
move(10)
assert(not EdgeDock.slots[6].isShowing and EdgeDock.slots[7].isShowing)
assert(moves == 3 and focuses == 2 and #queue == 0)
mouse.x, mouse.y = 100, 850
move(1)
EdgeDock.setSlot(6, nil)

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
mouse.x = 100
move(50)
assert(#queue == 1 and slot.hideTimer)
mouse.x = 1000
move(1)
advance(0.3)
assert(slot.isShowing and not slot.hideTimer, "返回窗口后应取消隐藏")
mouse.x = 100
move(1)
mouse.x = 1000
advance(0.3)
assert(slot.isShowing and not slot.hideTimer, "未收到移动事件也应在收起前复核鼠标位置")
mouse.x = 100
move(1)
advance(0.3)
assert(not slot.isShowing)
config.appRules.WeChat = {autoReopen = false}
mouse.x = 1439
move(1)
advance(0.5)
assert(slot.isShowing, "未指定的字段应继承全局延迟")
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
timer.callback()
assert(enumerations == 0, "等待主窗口重开期间悬停和后台校验不应重复查找")
for _ = 1, 120 do poll.callback() end
assert(not poll:running())
mainReady = true
poll.callback() -- 已取消的旧回调即使进了队列，也不得再发起停靠。
assert(#queue == 0)
hs.window.get = getWindow
move(1)
assert(EdgeDock.slots[7].isShowing, "重开超时后允许再次悬停")
-- 主窗口刚出现又消失，等待稳定期间应保留槽位，不能遗失原位置或触发旧回调。
local held = EdgeDock.slots[7]
held.win, mainReady = nil, false
assert(EdgeDock.recoverSlotWindow(7) and held.reopening)
mainReady = true
poll.callback()
advance(0.5)
assert(EdgeDock.slots[7]==held and held.reopening)
local standard = win.isStandard
win.isStandard = function() return false end
advance(0.2)
win.isStandard = standard
assert(EdgeDock.slots[7]==held and not held.reopening and held.originalFrame.x==150)
mainReady = false
assert(EdgeDock.recoverSlotWindow(7))
mainReady = true
poll.callback()
advance(0.5)
advance(0.2)
assert(EdgeDock.slots[7]==held and held.win==win and held.isShowing and held.originalFrame.x==150)
config.appRules.WeChat.autoReopen = false
EdgeDock.slots[7].hideTimer = EdgeDock.after(1, function() error("微信恢复后仍触发旧隐藏动作") end)
assert(EdgeDock.recoverSlotWindow(7), "关闭重开不影响恢复现有窗口")
assert(EdgeDock.slots[7].hideTimer == nil and EdgeDock.slots[7].originalFrame.x == 150)
advance(1)
local fire = EdgeDock.caffeinateWatcher.callback
fire(wake.screensDidLock)
assert(not timer:running() and not EdgeDock.mouseWatcher:isEnabled())
fire(wake.sessionDidResignActive)
fire(wake.screensDidUnlock)
assert(not timer:running() and not EdgeDock.mouseWatcher:isEnabled(), "未切回当前用户时不恢复监听")
fire(wake.sessionDidBecomeActive)
assert(timer:running() and EdgeDock.mouseWatcher:isEnabled())
checks = 0
fire(wake.systemWillSleep)
assert(not timer:running() and checks==0, "休眠时只保存缓存的绑定，不再查询 AX")
fire(wake.systemDidWake)
fire(wake.screensDidWake)
assert(not timer:running(), "补检前不应恢复验证定时器")
advance(5)
assert(timer:running())
-- 合盖后唤醒仍在锁屏界面，延迟验证应留到解锁后。
fire(wake.screensDidLock)
fire(wake.systemWillSleep)
fire(wake.systemDidWake)
checks, writes = 0, 0
advance(5)
assert(not timer:running() and checks==0 and writes==0)
fire(wake.screensDidUnlock)
advance(1)
assert(timer:running() and checks>0)
bindings.undock7()
assert(not timer:running() and frame.x == 150 and #saved == 0)
assert(not EdgeDock.mouseWatcher:isEnabled(), "最后一个槽位清空时停掉单屏鼠标监听")
onApp("WeChat", hs.application.watcher.launched)
advance(1.5)
advance(0.2)
assert(EdgeDock.slots[7] and opened == 3, "用户自行启动后仍自动停靠")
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
local previousAuto = EdgeDock.autoDockWatcher
EdgeDock.stop()
assert(not previousAuto:running() and not queue[2]:running())
bindings.dock7()
assert(not next(EdgeDock.slots) and not next(EdgeDock.bars), "停止后快捷键不能再把窗口隐藏")
saved = {}
EdgeDock.start()
advance(1)
advance(0.18)
assert(not EdgeDock.validationTimer:running())
assert(EdgeDock.autoDockWatcher and EdgeDock.autoDockWatcher:running(), "重启应该重新注册自动停靠")
onApp("WeChat", hs.application.watcher.launched)
assert(#queue==0, "旧会话监听器不得向新会话写入回调")
bindings.dock7()
checks = 0
timer.callback()
assert(checks==0, "已停止的校验计时器不应访问新会话的窗口")
bindings.undock7()

-- 恢复计时到期时已锁屏，不移动窗口也不反复轮询，解锁后仅继续一次。
saved = {{slotIndex=7,appName="WeChat",winId=12,winTitle="WeChat",originalFrame=frame,screenId=1}}
moves = 0
EdgeDock.restoreState()
fire(wake.screensDidLock)
advance(1)
assert(moves==0 and #queue==0 and not EdgeDock.slots[7])
fire(wake.screensDidUnlock)
fire(wake.screensDidUnlock)
advance(0.3)
assert(moves==1 and #queue==0 and EdgeDock.slots[7].win==win)

-- 先唤醒、后找回显示器。等待期间不查询窗口也不丢失记录，重连后补检和恢复各一次。
local pending = saved
bindings.undock7()
saved = pending
EdgeDock.restoreState()
fire(wake.systemWillSleep)
hs.screen.allScreens = function() return {} end
EdgeDock.refreshDisplay()
moves, enumerations = 0, 0
fire(wake.systemDidWake)
advance(1)
advance(5)
assert(moves==0 and enumerations==0 and #queue==0 and not EdgeDock.canOperate())
hs.screen.allScreens = allScreens
EdgeDock.refreshDisplay()
EdgeDock.refreshDisplay()
advance(1)
advance(0.3)
assert(#queue==0 and moves==1 and EdgeDock.slots[7].win==win and EdgeDock.validationTimer:running())

-- AX 晚于系统唤醒。悬停或按解除键时即使窗口 ID 暂时读不到，也不能删除唯一的入口。
fire(wake.systemWillSleep)
fire(wake.systemDidWake)
local id = win.id
win.id, hs.window.get, mainReady = noop, noop, false
EdgeDock.peekWindow(7)
bindings.undock7()
assert(EdgeDock.slots[7] and #saved==1 and moves==1)
win.id, hs.window.get, mainReady = id, getWindow, true
advance(5)
assert(EdgeDock.slots[7].win==win and moves==1)

-- 关闭模块时窗口定位失败，重启不能把仍有槽位的窗口当作孤立的隐藏窗口居中。
local moveFrame = setWinFrame
mouse.x, mouse.y = 1439, 850
move(1)
assert(EdgeDock.slots[7].hoverTimer)
setWinFrame = function() return false end
EdgeDock.stop()
assert(not EdgeDock.slots[7].hoverTimer)
advance(0.18)
hs.window.allWindows = function() return {win} end
setWinFrame = moveFrame
EdgeDock.start()
advance(1)
assert(frame.x==1439 and moves==1 and EdgeDock.slots[7].win==win)

-- 新窗口事件到达后，等待稳定期间旧绑定不能提前消失。首次位置写入失败后允许再次预览。
local remembered = EdgeDock.slots[7]
local created = EdgeDock.autoDockWindowFilter.callback
remembered.win, remembered.winId = nil, 99
hs.window.get = noop
created(win)
advance(0.8)
assert(EdgeDock.slots[7]==remembered)
win.isStandard = function() return false end
advance(0.2)
win.isStandard = standard
assert(EdgeDock.slots[7]==remembered)
setWinFrame = function() return false end
EdgeDock.peekWindow(7)
assert(EdgeDock.slots[7]==remembered and remembered.win==win)
setWinFrame = moveFrame
EdgeDock.peekWindow(7)
assert(remembered.isShowing)
EdgeDock.hideWindow(7)
remembered.win, remembered.winId = nil, 99
config.appRules.WeChat.hoverDelay = 0
move(1)
assert(remembered.isShowing and remembered.winId==12, "悬停时找回主窗口，无需再移动一次鼠标")
bindings.undock7()
hs.window.get = getWindow

-- 等自动停靠确认几何期间，手动占用槽位的文章窗口优先。
created(win)
advance(0.8)
local article = setmetatable({id=function() return 21 end,
    title=function() return "WeChat (Window)" end}, {__index=win})
assert(EdgeDock.dockWindow(article,7))
checks = 0
advance(0.2)
assert(checks==0 and #queue==0, "手动占用目标后不再查询正在稳定中的主窗口")
assert(EdgeDock.slots[7].win==article and saved[1].winTitle=="WeChat (Window)")
bindings.undock7()

-- 启动事件可能使用系统本地化名称。等待窗口稳定期间失效的对象不再访问。
local launch = EdgeDock.autoDockWatcher.callback
for _, name in ipairs({"微信","Weixin"}) do
    launch(name, hs.application.watcher.launched, app)
    advance(1.5)
    advance(0.2)
    assert(EdgeDock.slots[7].win==win)
    bindings.undock7()
end
launch("微信", hs.application.watcher.launched, {bundleID=function() return "other.instance" end})
assert(#queue==0)
created(win)
advance(0.8)
win.id = function() error("窗口已关闭") end
advance(0.2)
win.id = id
assert(not next(EdgeDock.slots))

-- 延迟自动停靠只处理启动事件对应的进程，用户已经手动选定的槽位优先。
AutoDockConfig.Reader = 5
local reader = {name=function() return "Reader" end}
local book = setmetatable({id=function() return 32 end,application=function() return reader end}, {__index=win})
reader.allWindows = function() return {{isStandard=function() error("失联") end},book} end
launch("Reader", hs.application.watcher.launched, reader)
assert(EdgeDock.dockWindow(book,3))
advance(1.5)
assert(not EdgeDock.slots[5] and EdgeDock.slots[3].win==book)
bindings.undock3()
launch("Reader", hs.application.watcher.launched, reader)
advance(1.5)
assert(EdgeDock.slots[5].win==book)
bindings.undock5()
launch("Reader", hs.application.watcher.launched, reader)
reader.allWindows = function() error("已退出") end
advance(1.5)
assert(not next(EdgeDock.slots))

-- 后台验证不能把标题片段当成原窗口。原文档真正重现后，只移动它并保存新 ID。
do
    local running, get = hs.application.runningApplications, hs.window.get
    local target = setmetatable({id=function() return 35 end, title=function() return "年报 2028" end}, {__index=book})
    reader.allWindows = function() return {target} end
    hs.application.runningApplications = function() return {reader} end
    hs.window.get = noop
    local lost = {winId=34, winTitle="年报", appName="Reader", screenId=1, originalFrame=frame}
    EdgeDock.setSlot(5,lost)
    local oldMoves, oldWrites = moves, writes
    EdgeDock.validationTimer.callback()
    assert(not lost.win and lost.winId==34 and lost.winTitle=="年报" and moves==oldMoves and writes==oldWrites)
    target.title = function() return "年报" end
    EdgeDock.validationTimer.callback()
    assert(lost.win==target and lost.winId==35 and saved[1].winId==35 and moves==oldMoves+1)
    bindings.undock5()
    hs.application.runningApplications, hs.window.get = running, get
end

-- 显示器恰好在查询中被拔下。不使用失效坐标，不永久保留失败的查询结果。
do
    local function unplugged() error("display removed") end
    local display = {id=unplugged, frame=unplugged}
    hs.screen.allScreens = unplugged
    EdgeDock.refreshDisplay()
    assert(not EdgeDock.canOperate() and not EdgeDock.getSlotScreenFrame({screenId=1}))
    hs.screen.allScreens = function() return {display,screen} end
    EdgeDock.refreshDisplay()
    assert(EdgeDock.canOperate() and #EdgeDock.screenCache==1)
    assert(not EdgeDock.getSlotScreenFrame({screenId=2}))
    display.id = function() return 2 end
    assert(not EdgeDock.getSlotScreenFrame({screenId=2}))
    local old = screen.frame
    screen.frame = unplugged
    assert(not EdgeDock.dockWindow(win,1) and not next(EdgeDock.slots))
    screen.frame,hs.screen.allScreens = old,allScreens
    EdgeDock.refreshDisplay()
    assert(EdgeDock.getSlotScreenFrame({screenId=1}).w==1440)
end

-- 空槽位时多屏仍跟随指针。跨屏只移动已有小条，不需要重新创建矩形。
local second = {
    id = function() return 2 end,
    frame = function() return {x = 1440, y = 0, w = 1200, h = 800} end,
}
hs.screen.allScreens = function() return {screen, second} end
EdgeDock.refreshDisplay()
assert(EdgeDock.mouseWatcher:isEnabled(), "多屏空槽仍需移动小条")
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
hs.mouse.getCurrentScreen, hs.screen.allScreens = win.screen, allScreens
EdgeDock.screenWatcher.callback()
advance(0.3)
assert(not EdgeDock.mouseWatcher:isEnabled(), "回到单屏后停掉空槽监听")
EdgeDock.stop()
os.remove(EDGEDOCK_STATE_FILE)
print("Edge Dock OK")
