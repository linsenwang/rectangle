-- 在 hammerspoon 目录中运行 lua tests/profile.lua。仅模拟事件，不操作实际窗口。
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
margin = {left=0,right=0,top=0,bottom=0,inner=0}
MouseSnapConfig.preview = false
dofile("lib/shortcuts.lua")
dofile("lib/auto_policy.lua")
dofile("lib/rectangle.lua")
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
    getSlotScreenFrame = screen.frame,
    hideWindow = function() hidden = hidden + 1 end,
}
p.reapplyAll()
assert(hidden == 1 and EdgeDock.slots[2].mode.type == 'left-half')
subs.destroyed(c)
assert(not p.tags[3] and not p.snapshots[3])
print("profile / mouse snap OK")
