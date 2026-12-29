-- 在 hammerspoon 目录中运行 lua tests/window_profile.lua。仅模拟事件，不操作实际窗口。
package.path = "./lib/?.lua;" .. package.path
local t, timers, point, down, tap, poll = 100, {}, {}, false
local function timer(delay, fn, repeating)
    local obj = { delay = delay, fn = fn, repeating = repeating }
    function obj:start(wait) self.at = t + (wait or self.delay) return self end
    function obj:stop() self.at = nil end
    timers[#timers + 1] = obj
    return obj
end

local function advance(seconds)
    local limit = t + seconds
    while true do
        local first
        for _, obj in ipairs(timers) do
            if obj.at and obj.at <= limit and (not first or obj.at < first.at) then first = obj end
        end
        if not first then break end
        t = first.at
        first.at = first.repeating and (t + first.delay) or nil
        first.fn()
    end
    t = limit
end

local function rect(x,y,w,h) return {x=x,y=y,w=w,h=h} end
local function yes() return true end
local function no() return false end
local function noop() end
local screen = { id = function() return 1 end, name = function() return 'Test' end,
    frame = function() return rect(0,0,2000,1200) end }
screen.fullFrame = screen.frame
local function window(id)
    return {
        id = function() return id end, isStandard = yes, isMinimized = no,
        isFullScreen = no, screen = function() return screen end, application = noop,
        bounds = rect(0,0,1000,1200),
        frame = function(self) return self.bounds end,
        setFrame = function(self, frame) self.bounds = frame end,
    }
end

local a, b = window(1), window(2)
local wins = {a, b}
local trackedBeforeStartup = window(80)
local watcher = {
    systemWillSleep=1, screensDidLock=2, systemDidWake=3, screensDidWake=4,
    screensDidUnlock=5, sessionDidBecomeActive=6, sessionDidResignActive=7,
    new = function(fn) return {start=noop, stop=noop, callback=fn} end,
}
local subs = {}
hs = {
    geometry = {rect=rect}, application = {frontmostApplication=noop},
    timer = {
        secondsSinceEpoch = function() return t end,
        delayed = {new = timer},
        doEvery = function(d, f) return timer(d, f, true):start() end,
        doAfter = function(d, f) return timer(d, f):start() end,
        new = function(d, f) poll = timer(d,f,true) return poll end,
    },
    window = {
        allWindows = function() return wins end, focusedWindow = function() return a end,
        orderedWindows = function() return wins end,
        filter = {new = function() return {subscribe = function(_, event, fn) subs[event] = fn end,
            getWindows = function() return {trackedBeforeStartup} end} end,
            windowCreated='created', windowMoved='moved', windowFocused='focused', windowDestroyed='destroyed'},
    },
    screen = {allScreens = function() return {screen} end, watcher = watcher},
    caffeinate = {watcher = watcher},
    mouse = {absolutePosition = function() return point end},
    eventtap = {
        event = {types = {leftMouseDown = 1, leftMouseUp = 2}},
        checkMouseButtons = function() return {left=down} end,
        new = function(_, fn)
            tap = fn
            return {start=noop,stop=noop,isEnabled=yes}
        end,
    },
    keycodes = {map = setmetatable({}, {__index=function(_,key) return key end})},
    hotkey = {bind = function(_, _, fn) return {enabled=true, press=fn} end},
}

local function button(pressed,x,y)
    down, point = pressed, {x=x,y=y}
    assert(tap({getType=function() return pressed and 1 or 2 end, location=hs.mouse.absolutePosition}) == false)
end

dofile("lib/config.lua")
dofile("lib/window_geometry.lua")
dofile("lib/window_focus.lua")
margin = {left=0,right=0,top=0,bottom=0,inner=0}
local preview, draws = nil, 0
hs.canvas = {
    windowLevels = {overlay=1},
    windowBehaviors = {canJoinAllSpaces=1, stationary=2, ignoresCycle=4},
    new = function()
        return {
            level=noop, behavior=noop, clickActivating=noop, appendElements=noop, show=noop,
            frame=function(_, target) preview, draws = target, draws+1 end,
            hide=function() preview=nil end,
        }
    end,
}
dofile("lib/shortcuts.lua")
dofile("lib/auto_policy.lua")
dofile("lib/window_actions.lua")
local remote = {name=function() return "Remote" end}
local editor = {name=function() return "Editor" end}
local front, switched = editor
hs.application.frontmostApplication = function() return front end
hs.application.watcher = {activated=1, new=function(fn)
    switched = function(app) front = app fn(app:name(), 1, app) end
    return {start=noop, stop=noop}
end}
AppExclusionsConfig = {apps={}}
require("app_exclusions")
dofile("lib/mouse_snap.lua")
dofile("lib/window_profile.lua")
local p = WindowProfile
-- 启动延迟期间锁屏，首次记录必须顺延到解锁后。
p.caffeinateWatcher.callback(watcher.screensDidLock)
advance(2.1)
assert(not p.initialRecorded and not next(p.tags))
p.caffeinateWatcher.callback(watcher.screensDidUnlock)
advance(2)
assert(p.initialRecorded and p.recordTimer.delay == 60 and p.tags[1].type == 'left-half')
p.suppressRecording(180)
p.scheduleReapply(0.2)
b.bounds = rect(60,70,424,444)
p.touch(b)
Shortcuts.get('bottomRight').handle.press()
assert(p.tags[1].type == 'corner' and p.tags[1].pos == 'br')
advance(0.21)
assert(a.bounds.x == 1000 and a.bounds.y == 600 and b.bounds.x == 0)
assert(p.tags[2].type == 'left-half')
-- 自动重排后的 200ms 回读任务不能覆盖同一窗口的新操作。
setWinFrame(b, rect(1000,0,1000,1200), true)
advance(0.5)
assert(b.bounds.x == 1000 and p.tags[2].type == 'right-half')
local c = window(3)
wins[#wins+1] = c
p.touch(c)
advance(0.5)
assert(p.tags[3].type == 'left-half', '新窗口应正常建档')
-- 即使在启动或换屏保护期内，拖动也应该保留。
assert(MouseSnap.isRunning() and not poll.at)
button(true, 1200,620)
assert(poll.at)
point = {x=1100,y=520}
a.bounds = rect(900,500,1000,600)
advance(0.03)
assert(MouseSnap.isDragging(a) and not p.apply(a))
a.bounds = rect(423,210,1000,600)
button(false,623,230)
advance(0.1)
assert(not poll.at and p.tags[1].type == 'free')
p.reapplyAll()
assert(a.bounds.x == 423 and a.bounds.y == 210)
-- 左键抬起事件丢失，由按住期间的定时器完成吸附并停表。
button(true,623,230)
point = {x=500,y=220}
advance(0.03)
a.bounds = rect(0,190,1000,600)
point, down = {x=2,y=210}, false
advance(0.2)
assert(not poll.at and p.tags[1].type == 'left-half' and a.bounds.h == 1200)
-- 小幅手动缩放（小于吸附阈值）也更新记录，后续重排不回退。
button(true,998,1199)
a.bounds = rect(0,0,986,1200)
button(false,984,1199)
advance(0.01)
assert(p.snapshots[1].frame.w == 986 and p.tags[1].type == 'left-half')
p.recordAll()
p.reapplyAll()
assert(a.bounds.w == 986)
-- 甩到边缘后才首次采样，甚至在两帧之间松手，也能用快照确认位移。
local function beginDrag()
    a.bounds = rect(400,300,800,500)
    p.userChanged(a)
    button(true,600,320)
end
local function moveTo(x,y)
    point = {x=x,y=y}
    a.bounds = rect(x-200,math.max(0,y-20),800,500)
    advance(0.02)
end
local function releaseAt(x,y)
    button(false,x,y)
    advance(0.1)
    assert(not preview and not poll.at)
end
beginDrag()
a.bounds = rect(1798,300,800,500)
releaseAt(1998,320)
assert(a.bounds.x == 1000 and a.bounds.w == 1000, '两次采样间快速拖动')
beginDrag()
moveTo(25,320)
assert(not preview, '首次命中不扩大热区')
moveTo(24,320)
assert(preview and preview.x == 0 and preview.h == 1200, '到边即时预览')
local before = draws
moveTo(29,320)
moveTo(22,320)
assert(draws == before and preview, '阈值附近不重复重画')
releaseAt(29,320)
assert(a.bounds.x == 0 and a.bounds.w == 1000, '松手与预览一致')
beginDrag()
moveTo(1,95)
assert(preview.h == 600)
moveTo(1,100)
assert(preview.h == 600)
moveTo(1,103)
assert(preview.h == 1200)
moveTo(1,93)
assert(preview.h == 1200)
moveTo(31,93)
assert(not preview)
releaseAt(31,93)
assert(a.bounds.w == 800, '退出边缘取消吸附')
-- 贴顶窗口仍允许抓标题栏。顶部 4px 进入，跨分区和松手都使用防抖余量。
a.bounds = rect(0,0,2000,1200)
p.userChanged(a)
button(true,900,20)
point = {x=665,y=5}
advance(0.02)
assert(not preview)
point = {x=665,y=4}
advance(0.02)
assert(preview and preview.x == 0 and preview.w > 1300)
point = {x=670,y=6}
advance(0.02)
assert(preview.x == 0)
point = {x=674,y=4}
advance(0.02)
assert(preview.x > 300)
releaseAt(665,7)
assert(a.bounds.x > 300 and a.bounds.w > 1300)
-- 内容区选文字、标题栏例外滑至侧边、手动缩放均不应吸附。
a.bounds = rect(0,0,2000,1200)
p.userChanged(a)
button(true,900,400)
point = {x=900,y=2}
advance(0.02)
assert(not preview)
releaseAt(900,2)
assert(a.bounds.w == 2000)
button(true,950,20)
point = {x=900,y=2}
advance(0.02)
assert(preview)
releaseAt(1,320)
assert(a.bounds.w == 2000)
beginDrag()
point = {x=500,y=320}
advance(0.02)
a.bounds = rect(1,300,1199,500)
releaseAt(1,320)
assert(a.bounds.w == 1199)
a.bounds = rect(400,60,800,500)
p.userChanged(a)
button(true,600,60)
point = {x=600,y=0}
a.bounds = rect(400,0,800,560)
advance(0.02)
assert(not preview, '上沿缩放不触发标题栏例外')
releaseAt(600,0)
assert(a.bounds.h == 560 and p.snapshots[1].frame.h == 560)
-- 菜单栏内松手时，鼠标在窗口外，窗口则被系统挡在可用区上沿。
screen.frame = function() return rect(0,25,2000,1175) end
beginDrag()
a.bounds = rect(1600,25,800,500)
releaseAt(1800,0)
assert(a.bounds.y == 25 and a.bounds.h == 1175 and p.tags[1].type == 'third')
screen.frame = screen.fullFrame
-- 旧快照的位置与本次鼠标位移不符时，不据此吸附。
beginDrag()
a.bounds = rect(0,300,800,500)
releaseAt(2,320)
assert(a.bounds.w == 800)
-- 首次采样时窗口还没动，下一帧进入热区应立即出现预览。
beginDrag()
point = {x=560,y=320}
advance(0.02)
moveTo(2,320)
assert(preview and preview.w == 1000)
releaseAt(60,320)
assert(a.bounds.w == 800)
-- 同一坐标命中两屏拼接线时，属于右屏，不沿用左屏预览。
local other = {id=function() return 2 end, name=function() return 'External' end,
    frame=function() return rect(2000,0,1600,1000) end}
other.fullFrame = other.frame
hs.screen.allScreens = function() return {screen,other} end
beginDrag()
moveTo(1999,320)
assert(preview.x == 1000)
moveTo(2000,320)
assert(preview.x == 2000 and preview.w == 800)
releaseAt(2000,320)
assert(a.bounds.x == 2000 and a.bounds.h == 1000)
-- 窗口仍报告在左屏时，右屏预览、松手和快捷键布局均使用右屏边距。
displayMargins.External = {left=40, right=20, bottom=60, inner=20}
beginDrag()
moveTo(1999,320)
assert(preview.x == 1000)
moveTo(2000,320)
assert(preview.x == 2040 and preview.w == 760 and preview.h == 940)
releaseAt(2000,320)
assert(a.bounds.x == 2040 and a.bounds.w == 760 and a.bounds.h == 940)
applyLayoutMode(a, {type='maximized'}, other)
assert(a.bounds.x == 2040 and a.bounds.w == 1540 and a.bounds.h == 940)
displayMargins.External = nil
hs.screen.allScreens = function() return {screen} end

-- 吸附预览、松手后排队的写入都要随前台排除状态取消。
AppExclusionsConfig.apps = {Remote=true}
AppExclusions.refresh()
beginDrag()
moveTo(2,320)
assert(preview and poll.at)
switched(remote)
assert(not preview and not poll.at)
button(false,2,320)
button(true,100,10)
assert(not poll.at)
button(false,100,10)
switched(editor)
beginDrag()
moveTo(2,320)
button(false,2,320)
advance(0.01)
switched(remote)
switched(editor)
advance(0.2)
assert(a.bounds.w == 800, "快速切回也不能补写旧吸附")
AppExclusionsConfig.apps = {}
AppExclusions.refresh()

a.bounds = rect(0,0,986,1200)
p.userChanged(a)
button(true,200,10)
point = {x=300,y=100}
advance(0.03)
a.bounds = rect(700,70,1000,600)
button(false,1999,80)
advance(0.01)
MouseSnap.stop()
advance(0.5)
assert(not poll.at and not MouseSnap.isRunning() and a.bounds.x == 700)
-- 微信等应用恢复时的临时小尺寸不能覆盖历史模式。
c.bounds = rect(60,70,424,444)
p.touch(c)
advance(0.5)
assert(p.tags[3].type == 'left-half')
local hidden = 0
EdgeDock = {
    slots = { [2] = {win=c, winId=3, originalFrame=c.bounds,
        mode={type='free', relX=0,relY=0,relW=0.21,relH=0.37}} },
    getSlotScreenFrame = function() return screen:frame(), screen end,
    hideWindow = function() hidden = hidden + 1 end,
}
p.reapplyAll()
assert(hidden == 1 and EdgeDock.slots[2].mode.type == 'left-half')
subs.destroyed(c)
assert(not p.tags[3] and not p.snapshots[3])
-- 有历史记录时，60 秒兜底扫描与过期历史清理共用同一份窗口列表。
EdgeDock = nil
local scans = 0
hs.window.allWindows = function() scans = scans + 1 return {a,b} end
windowHistory[1], windowHistory[3] = a.bounds, c.bounds
advance(60)
assert(scans == 1 and windowHistory[1] and not windowHistory[3])

-- 自动重排避开后台排除窗口，进入排除应用时取消旧校验及重排，快捷键仍可用。
AppExclusionsConfig.apps = {Remote={reflow=true}}
AppExclusions.refresh()
a.application = function() return remote end
b.application = function() return editor end
a.bounds, b.bounds = rect(30,30,600,400), rect(40,40,600,400)
p.tags[1], p.tags[2] = {type="maximized"}, {type="maximized"}
p.snapshots[1], p.snapshots[2] = nil, nil
assert(p.reapplyAll() == 1 and a.bounds.w == 600 and b.bounds.w == 2000)
EdgeDock = {slots = {[1]={win=a, winId=1, originalFrame=a.bounds}}}
assert(not p.applyDocked(EdgeDock.slots[1], 1))
EdgeDock.slots = {}
b.bounds = rect(40,40,600,400)
p.scheduleReapply(0.1)
switched(remote)
assert(not p.pending and not p.reapplyTimer.at)
local beforeScans = scans
p.scheduleReapply(0.1)
assert(not p.pending and p.reapplyAll() == 0 and scans == beforeScans)
assert(p.apply(a, {type="maximized"}) and a.bounds.w == 2000)
switched(editor)
advance(0.5)
assert(b.bounds.w == 600 and scans == beforeScans)

-- 同批窗口复用屏幕区域，模拟 win:screen() 内部再次调用 win:frame()。
AppExclusionsConfig.apps = {}
AppExclusions.refresh()
local frames, bounds, targets, screenScans, fullBounds = 0, 0, 0, 0, 0
local layout = layoutFrameFor
layoutFrameFor = function(...)
    targets = targets + 1
    return layout(...)
end
local rawBounds = screen.fullFrame
screen.fullFrame = function()
    fullBounds = fullBounds + 1
    return rawBounds()
end
screen.frame = function()
    bounds = bounds + 1
    return rawBounds()
end
hs.screen.find = function() return screen end
hs.screen.allScreens = function()
    screenScans = screenScans + 1
    return {screen}
end
local batch = {}
for i = 1, 10 do
    local w = window(10 + i)
    w.frame = function(self) frames = frames + 1 return self.bounds end
    w.screen = function(self) return hs.screen.find(self:frame()) end
    batch[i] = w
end
hs.window.allWindows = function() return batch end
assert(p.recordAll() == 10)
assert(frames == 10 and bounds == 1 and screenScans == 1 and fullBounds == 1)
for _, w in ipairs(batch) do w.bounds = rect(20,40,650,600) end
frames, bounds, screenScans, fullBounds = 0, 0, 0, 0
assert(p.reapplyAll() == 10)
assert(frames == 10 and bounds == 1 and targets == 10 and screenScans == 1 and fullBounds == 1)
advance(0.5)
layoutFrameFor = layout

-- 新一轮插拔已经开始时，上一轮的补写不能在系统搬动期间再次挪动窗口。
local first = batch[1]
first.bounds = rect(20,40,650,600)
assert(p.apply(first, nil, true))
first.bounds = rect(25,60,700,700)
p.scheduleReapply(0.5)
advance(0.25)
assert(first.bounds.x == 25)
advance(0.3)
assert(first.bounds.x == 0 and first.bounds.w == 1000)
advance(0.5)

-- 多个停靠窗口共享同一轮屏幕列表，重排和收回预览也复用目标区域。
EdgeDock = {slots = {}, config = {saveWindowSize=false}, cancelPointerTimers = noop}
require("edge_dock_ui")(EdgeDock)
require("edge_dock_windows")(EdgeDock)
for _, i in ipairs({2, 5, 9}) do
    EdgeDock.slots[i] = {win = window(30+i), winId = 30+i, screenId=1,
        originalFrame = rect(0,0,1000,1200), currentSize = {w=1000, h=1200}}
end
screenScans, bounds = 0, 0
p.recordAll({})
assert(screenScans == 1 and bounds == 1)
for _, slot in pairs(EdgeDock.slots) do
    assert(slot.mode.type == "left-half")
    p.snapshots[slot.winId] = nil
end
hs.window.allWindows = function() return {} end
screenScans, bounds = 0, 0
assert(p.reapplyAll() == 0 and screenScans == 1 and bounds == 1)
for _, slot in pairs(EdgeDock.slots) do
    assert(slot.win.bounds.x == 1999 and slot.win.bounds.y == 1199)
    subs.destroyed(slot.win)
end

-- 接入真实的槽位隐藏逻辑。换屏时不能先按旧尺寸隐藏，再按新尺寸隐藏。
local previewWin, writes, saves = window(45), 0, 0
previewWin.bounds = rect(1300,25,700,650)
previewWin.setFrame = function(self, target) writes = writes + 1 self.bounds = target end
local slot = {win = previewWin, winId = 45, screenId = 1, isShowing = true, originalFrame = previewWin.bounds,
    mode = {type="left-half", ratio=0.5}}
EdgeDock.slots = {[1]=slot}
EdgeDock.saveState = function() saves = saves + 1 return saves > 1 end
assert(p.applyDocked(slot, 1) and writes == 1 and not slot.isShowing)
assert(slot.currentSize.w == 1000 and slot.currentSize.h == 1200)
assert(previewWin.bounds.x == 1999 and previewWin.bounds.w == 1000)
assert(not p.applyDocked(slot, 1) and writes == 1, "重复换屏事件不重写同一个隐藏点")
p.saveDockState()
assert(p.dockStateDirty and saves == 1)
p.saveDockState()
p.saveDockState()
assert(not p.dockStateDirty and saves == 2)
slot.isShowing, slot.centeredPaused = true, true
assert(not p.applyDocked(slot, 1) and writes == 1 and slot.isShowing)
hs.screen.allScreens = function() return {} end
hs.mouse.getCurrentScreen, hs.screen.mainScreen = noop, noop
slot.centeredPaused = false
assert(not p.applyDocked(slot, 1) and writes == 1 and slot.isShowing)
hs.screen.allScreens = function() return {screen, other} end
-- 停靠窗口关闭之后，不能把旧槽位属性直接应用到另一个 ID 的窗口。
slot.win = window(46)
assert(not p.applyDocked(slot, 1) and not p.tags[46])
-- 关闭后仍能读到 ID 的旧对象不能参与重排；标题相似的新文档也不应被改绑。
require("edge_dock_match")(EdgeDock)
EdgeDock.bundleMap = {}
slot.appName, slot.winTitle = "Reader", "文档"
local stale = {id=previewWin.id, isStandard=function() return false end, frame=function() return rect(0,0,0,0) end}
slot.win = stale
local get = hs.window.get
hs.window.get = function()
    return {id=previewWin.id, application=function() return {name=function() return "Reader" end} end,
        title=function() return "文档 2" end}
end
assert(not p.applyDocked(slot, 1) and slot.win==stale and writes==1)
hs.window.get = get
subs.destroyed(previewWin)
EdgeDock = nil

-- 中心点恰好位于拼接线，右屏优先。显式固定的小窗口不能被当成启动占位尺寸。
local pinned = window(55)
p.tags[55] = {type="free", pinned=true}
local mode = p.captureDock(pinned, rect(1900,0,200,300))
assert(p.snapshots[55].screen.x == 2000 and mode.pinned and not p.isImplausibleMode(mode))

-- 固定自由要保留 986 / 2000 的实际宽度比例，取消固定后才重新识别成左半屏。
Alert = {show=noop}
local toggle = Shortcuts.get("free").handle.press
local manual = window(60)
hs.window.focusedWindow = function() return manual end
hs.screen.find = function(f) return f.x >= 2000 and other or screen end
manual.bounds = rect(0,0,986,1200)
p.userChanged(manual)
assert(p.tags[60].type == "left-half")
toggle()
assert(p.tags[60].pinned and p.tags[60].relW == 986/2000)
manual.bounds = rect(2000,0,986,1200)
assert(p.apply(manual, nil, true))
assert(math.abs(manual.bounds.w - 788.8) < 0.01 and manual.bounds.h == 1000)
advance(0.5)
manual.bounds = rect(2000,0,788,1000)
p.userChanged(manual)
assert(p.tags[60].relW == 986/2000, "不能把跨屏取整误当作手动缩放")
manual.bounds = rect(2001,0,788,1000)
p.userChanged(manual)
assert(p.tags[60].relX == 1/1600 and p.tags[60].relW == 986/2000)
manual.bounds = rect(2001,0,789,1000)
p.userChanged(manual)
assert(p.tags[60].relW == 789/1600)
manual.bounds = rect(2040,50,600,460)
p.userChanged(manual)
assert(p.tags[60].pinned and p.tags[60].relX == 40/1600 and p.tags[60].relW == 600/1600)
manual.bounds = rect(0,0,986,1200)
p.userChanged(manual)
local known = p.tags[60]
manual.bounds = nil
toggle()
assert(p.tags[60] == known, "读不到窗口时不能丢掉固定属性")
manual.bounds = rect(0,0,986,1200)
toggle()
assert(p.tags[60].type == "left-half" and not p.tags[60].pinned)
manual.bounds = rect(2000,0,986,1200)
assert(p.apply(manual, nil, true) and manual.bounds.w == 800 and manual.bounds.h == 1000)
advance(0.5)

-- Lua 浮点误差可能让整数投影略偏小。模拟原生向下取整，往返和负原点都不丢像素。
manual.setFrame = function(self, f)
    self.bounds = rect(math.floor(f.x), math.floor(f.y), math.floor(f.w), math.floor(f.h))
end
manual.bounds = rect(33,73,1001,600)
toggle()
Shortcuts.get("otherScreen").handle.press()
assert(manual.bounds.w == 800)
Shortcuts.get("otherScreen").handle.press()
assert(manual.bounds.w == 1001 and manual.bounds.x == 33 and manual.bounds.y == 73)
manual.bounds.w = 1000
p.userChanged(manual)
assert(p.tags[60].relW == 0.5)
local leftScreen = rect(-2000,0,2000,1200)
local projection = {type="free", relX=1001/2000, relY=0, relW=0.2, relH=0.5}
assert(layoutFrameFor(projection, leftScreen).x == -999)
projection.relX = 0
for width=400,1800 do
    projection.relW = width/2000
    assert(layoutFrameFor(projection, leftScreen).w == width)
end

-- 停靠中切换属性以恢复目标为准，不能把预览或屏幕外的几何固化到状态文件。
local docked, saved = window(61), 0
docked.bounds = rect(1999,1199,500,400)
local original = {win=docked, winId=61, originalFrame=rect(0,0,986,1200)}
EdgeDock = {slots={[7]=original}, saveState=function() saved=saved+1 return true end}
hs.window.focusedWindow = function() return docked end
toggle()
assert(saved == 1 and original.mode == p.tags[61] and original.mode.pinned and original.mode.relW == 986/2000)
toggle()
assert(saved == 2 and original.mode.type == "left-half" and not original.mode.pinned)
original.originalFrame = rect(-3000,0,986,1200)
toggle()
assert(saved == 2 and original.mode.type == "left-half")
EdgeDock = nil

-- 单个 AX 对象在全量记录、待记录队列和异步校验时失效，都不能拖垮其它窗口。
local vanished, fresh = window(70), window(71)
local function stale() error("窗口已经关闭") end
vanished.frame = stale
assert(p.recordAll({vanished, fresh}) == 1 and p.tags[71])
fresh.bounds = rect(1000,0,1000,1200)
p.touch(vanished)
p.touch(fresh)
advance(0.5)
assert(p.tags[71].type == "right-half")
fresh.bounds = rect(100,100,400,400)
assert(p.apply(fresh, nil, true))
fresh.frame = stale
advance(0.5)
vanished.id = stale
p.touch(vanished)
subs.destroyed(vanished)
assert(not p.getMode(vanished))
-- 销毁通知到达时 ID 也可能已不可读。清掉旧记录，不能把属性带给复用 ID 的新窗。
local retired = window(73)
p.userChanged(retired)
retired.bounds = rect(100,100,400,400)
assert(p.apply(retired, nil, true) and p.dirty[73])
retired.id = stale
subs.destroyed(retired)
assert(not p.getMode(window(73)) and not p.snapshots[73] and not p.dirty[73] and not p.suppressUntil[73])
assert(not p.flushTimer.at)
-- 写入完成后应用进程退出，同步记录失败时应保留之前的可信属性。
local exiting = window(74)
exiting.application = stale
p.tags[74] = {type="maximized"}
p.userChanged(exiting)
assert(p.tags[74].type == "maximized" and not p.snapshots[74])
-- 窗口枚举失败后必须退出过渡状态，不让后续记录永久停摆。
hs.window.allWindows = stale
p.scheduleReapply(1.5)
local afterWake = window(72)
p.touch(afterWake)
assert(not p.flushTimer.at, "切屏期间不轮询待处理队列")
advance(1.6)
assert(not p.pending and p.recordAll() == 0)
advance(0.5)
assert(p.tags[72].type == "left-half")

-- 同一应用复用已销毁窗口的 ID 时，普通还原和撤销平铺都不能挪动新窗口。
do
    dofile("lib/window_tiling.lua")
    local members = {}
    local owner = {name=function() return "Code" end, pid=function() return 123 end,
        allWindows=function() return members end}
    local function owned(id, frame)
        local win = window(id)
        win.application, win.isVisible = function() return owner end, yes
        win.title = function() return "文档" end
        win.subrole = function() return "AXStandardWindow" end
        win.bounds = frame
        return win
    end
    hs.application.applicationForPID = function(pid) if pid == 123 then return owner end end
    hs.window.allWindows = owner.allWindows
    hs.window.focusedWindow = function() return members[1] end
    hs.screen.mainScreen = function() return screen end
    hs.screen.allScreens = function() return {screen} end
    members[1] = owned(80, rect(202,141,632,531))
    members[2] = owned(81, rect(732,50,652,408))
    Shortcuts.get("left").handle.press()
    Shortcuts.get("thirdLeft").handle.press()
    assert(windowHistory[80] and cycleState[80] and thirdCycleState[80])
    Shortcuts.get("tileApp").handle.press()
    assert(members[2].bounds.x ~= 732)
    -- filter 持有的不是聚焦查询所返回的对象，销毁时已读不到 ID。
    trackedBeforeStartup.id = stale
    subs.destroyed(trackedBeforeStartup)
    assert(not windowHistory[80] and not cycleState[80] and not thirdCycleState[80])
    local expected = rect(550,210,900,780)
    members[1] = owned(80, expected)
    Shortcuts.get("undo").handle.press()
    Shortcuts.get("untile").handle.press()
    assert(members[1].bounds == expected and members[2].bounds.x == 732)

    -- 完整按键路径包括写入后的属性采集。各轮只扫描一遍屏幕，仍回读应用实际接受的尺寸。
    members = {}
    for i=1,12 do members[i] = owned(100+i, rect(100+i,90,710,450)) end
    local nativeSet = members[1].setFrame
    members[1].setFrame = function(self, target)
        nativeSet(self,rect(target.x,target.y,target.w-1,target.h))
    end
    hs.screen.allScreens = function() screenScans=screenScans+1 return {screen} end
    local function checkBatch(name)
        bounds, screenScans, fullBounds = 0, 0, 0
        Shortcuts.get(name).handle.press()
        assert(screenScans==1 and bounds==1 and fullBounds==1)
        for i, w in ipairs(members) do
            local f = p.snapshots[100+i].frame
            assert(f.w==w.bounds.w and f.x==w.bounds.x)
        end
    end
    checkBatch("tileApp")
    members[1].setFrame = nativeSet
    advance(3)
    checkBatch("tileApp")
    checkBatch("untile")
    for i,w in ipairs(members) do assert(w.bounds.x==100+i and w.bounds.w==710) end
end

-- 先唤醒后解锁时，原重排、回读、定时记录都必须等到解锁，不能采集锁屏临时几何。
do
    local win, created, count = window(90), window(91), 0
    local event = p.caffeinateWatcher.callback
    hs.window.allWindows = function() count = count + 1 return {win} end
    p.userChanged(win)
    win.bounds = rect(510,50,750,650)
    assert(p.apply(win, nil, true))
    p.touch(created)
    event(watcher.screensDidLock)
    win.bounds = rect(510,50,750,650)
    advance(0.3)
    assert(win.bounds.x == 510, "锁屏时不能执行旧的 200ms 回读")
    event(watcher.sessionDidResignActive)
    event(watcher.systemWillSleep)
    event(watcher.systemDidWake)
    event(watcher.screensDidWake)
    event(watcher.sessionDidBecomeActive)
    p.screenWatcher.callback()
    p.touch(win)
    p.userChanged(win)
    assert(p.recordAll({win}) == 0 and p.reapplyAll() == 0)
    advance(60)
    assert(count == 0 and win.bounds.x == 510 and p.tags[90].type == "left-half")
    assert(p.dirty[91] and not p.tags[91] and not p.flushTimer.at)
    event(watcher.screensDidUnlock)
    advance(1.6)
    assert(count == 1 and win.bounds.x == 0 and p.tags[91].type == "left-half")

    -- 只有系统休眠也要停掉重排。未启用 Edge Dock 时普通窗口仍然需要在唤醒后重排。
    win.bounds = rect(510,50,750,650)
    p.scheduleReapply(0.5)
    event(watcher.systemWillSleep)
    advance(2)
    assert(count == 1 and win.bounds.x == 510 and not p.pending and not p.reapplyTimer.at)
    event(watcher.systemDidWake)
    advance(1.6)
    assert(count == 2 and win.bounds.x == 0)

    -- 切回用户会话时若前台应用暂停重排，待记录的新窗也不能卡在队列里。
    AppExclusionsConfig.apps = {Remote={reflow=true}}
    AppExclusions.refresh()
    local pending = window(92)
    p.touch(pending)
    event(watcher.sessionDidResignActive)
    p.screenWatcher.callback()
    switched(remote)
    advance(1.5)
    assert(count == 2 and p.dirty[92] and not p.tags[92])
    event(watcher.sessionDidBecomeActive)
    advance(0.5)
    assert(not p.pending and p.tags[92].type == "left-half" and count == 2)
end
print("window_profile OK")
