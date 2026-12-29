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
local watcher = {new = function() return {start=noop} end}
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
        filter = {new = function() return {subscribe = function(_, event, fn) subs[event] = fn end} end,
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
advance(2)
assert(p.recordTimer.delay == 60 and p.tags[1].type == 'left-half')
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
print("window_profile OK")
