-- 仅模拟鼠标、定时器和两块屏幕，单独检查吸附写入、撤销和失效回调。
package.path = "./lib/?.lua;" .. package.path
local function rect(x,y,w,h) return {x=x,y=y,w=w,h=h} end
local function noop() end
local function screen(id,x)
    local s = {id=function() return id end, bounds=rect(x,0,1000,800), reads=0}
    function s:frame()
        if self.lost then error("显示器已断开") end
        self.reads=self.reads+1
        return self.bounds
    end
    function s:fullFrame() return self.bounds end
    return s
end
local left, right = screen(1,0), screen(2,1000)
local screens = {left,right}
local function window(id)
    local w = {wid=id, reads=0, checks=0, writes=0, application=noop}
    function w:id() if self.expired then error("失效窗口") end return self.wid end
    function w:frame() self.reads=self.reads+1 return self.bounds end
    function w:screen() return hs.screen.find(self:frame()) end
    function w:isStandard() self.checks=self.checks+1 return true end
    function w:isFullScreen() return false end
    function w:isMinimized() return self.minimized or false end
    function w:setFrame(target)
        self.writes=self.writes+1
        if self.fail then error("模拟 AX 拒绝写入") end
        self.bounds=target
    end
    function w:setTopLeft(x,y)
        self.moves=(self.moves or 0)+1
        self.bounds=rect(x,y,self.bounds.w,self.bounds.h)
    end
    return w
end
local win, outside = window(10), window(11)
outside.bounds = rect(1400,50,300,200)
local focus, ordered = win, {outside,win}
local point, held, tap, poll, queue, reads = {}, false, nil, nil, {}, 0
local function timer(delay, fn)
    return {delay=delay, fn=fn,
        start=function(self) self.active=true return self end,
        stop=function(self) self.active=false end}
end
local function run(delay)
    local t=assert(table.remove(queue,1), "没有待执行回调")
    assert(t.delay==delay)
    if t.active then t:stop() t.fn() end
end
hs = {
    timer = {
        new=function(d,f) poll=timer(d,f) return poll end,
        doEvery=noop,
        doAfter=function(d,f) local t=timer(d,f):start() queue[#queue+1]=t return t end,
        secondsSinceEpoch=function() reads=reads+1 return 100+reads/60 end,
    },
    screen = {
        allScreens=function() return screens end,
        find=function(frame) return frame.x>=1000 and screens[2] or left end,
    },
    window = {focusedWindow=function() return focus end, orderedWindows=function() return ordered end},
    mouse = {absolutePosition=function() return point end},
    eventtap = {
        event={types={leftMouseDown=1,leftMouseUp=2}},
        checkMouseButtons=function() return {left=held} end,
        new=function(_, fn)
            tap=fn
            return {start=noop, stop=noop, isEnabled=function() return true end}
        end,
    },
}
MouseSnapConfig = {preview=false}
margin = {left=0,right=0,top=0,bottom=0,inner=0}
appMargins,displayMargins,appDisplayMargins = {},{},{}
WindowProfile = {snapshots={}, getMode=noop, userChanged=noop}
function layoutFrameFor(zone,frame)
    local x=zone.type=="right-half" and frame.x+frame.w/2 or frame.x
    return rect(x,frame.y,frame.w/2,frame.h)
end
function detectLayoutModeForFrame() return nil end
require("auto_policy")
require("window_geometry")
local snap = require("mouse_snap")

local function button(pressed,x,y)
    held, point = pressed,{x=x,y=y}
    assert(tap({getType=function() return pressed and 1 or 2 end, location=hs.mouse.absolutePosition})==false)
end
local function begin()
    win.bounds=rect(200,100,500,400)
    WindowProfile.snapshots[10]={frame=win.bounds}
    button(true,300,120)
end
local function drag(x)
    point={x=x,y=120}
    win.bounds=rect(x-100,100,500,400)
end
local function release(x)
    button(false,x,120)
    run(0)
end

local function queueSnap(x)
    begin()
    drag(x)
    release(x)
end

-- 写入失败时必须保留已有的撤销位置，也不能再排队覆盖窗口。
local previous = rect(100,100,400,400)
windowHistory[10],win.fail=previous,true
queueSnap(998)
run(0.08)
assert(win.writes==1 and windowHistory[10]==previous and #queue==0, "写入失败不记录撤销，不再补写")
win.fail=false

-- 松手和延迟写入之间拔掉目标屏，不能把窗口移到消失的屏幕上。
queueSnap(1002)
screens={left}
run(0.08)
assert(win.writes==1 and #queue==0)
screens={left,right}
queueSnap(998)
left.lost=true
run(0.08)
assert(win.writes==1 and #queue==0)
left.lost=false

-- 排队期间窗口最小化、失联或 ID 已变，旧回调不会作用于新窗口。
for _,field in ipairs({"minimized","expired","wid"}) do
    queueSnap(998)
    win[field]=field=="wid" and 42 or true
    run(0.08)
    assert(win.writes==1 and #queue==0)
    win[field]=field=="wid" and 10 or nil
end
queueSnap(998)
EdgeDock={slots={[7]={winId=10,isShowing=false}}}
run(0.08)
assert(win.writes==1 and #queue==0, "鼠标松开后停靠到槽位的窗口，旧回调不能将其拉出")
EdgeDock=nil

-- 第一屏贴顶窗口始终未动。鼠标划到第二屏顶部不能把它吸附到第二屏。
win.bounds=rect(0,0,1000,800)
WindowProfile.snapshots[10]={frame=win.bounds}
button(true,900,20)
point={x=1200,y=2}
poll.fn()
button(false,1200,2)
run(0)
assert(#queue==0 and win.writes==1)

-- 同屏中已贴顶的窗口仍可拖到标题栏宽度以外的顶部区域。
win.bounds=rect(0,0,800,800)
WindowProfile.snapshots[10]={frame=win.bounds}
button(true,600,20)
point={x=930,y=2}
poll.fn()
button(false,930,2)
run(0)
assert(#queue==1 and queue[1].delay==0.08)

-- 只进入一块屏幕时无需读取另一屏的可用区。长时间停留在非热区不再读取窗口。
begin()
run(0.08) -- 新按下取消前一次排队的操作。
assert(win.writes==1 and #queue==0)
drag(600)
local leftReads,rightReads,windowReads=left.reads,right.reads,win.reads
for _=1,100 do poll.fn() end
assert(left.reads-leftReads==1 and right.reads==rightReads and win.reads-windowReads==1)
release(600)
assert(#queue==0)

-- 左键按住不动时不读时间或窗口。快速甩到边缘使用首帧和写入时的两次几何。
begin()
local firstRead, firstTime=win.reads,reads
for _=1,100 do poll.fn() end
assert(win.reads==firstRead and reads==firstTime)
drag(998)
release(998)
run(0.08)
assert(win.reads-firstRead==2 and win.bounds.x==500 and windowHistory[10].x==898)
local checks=win.checks
run(0.15)
run(0.20)
assert(win.checks==checks, "尺寸符合目标时不重复发 AX 标准窗口检查")

-- 校验时尺寸未落下可以补写，但屏幕几何已变就不能再写旧目标。
queueSnap(998)
run(0.08)
win.bounds=rect(500,0,500,400)
local writes=win.writes
run(0.15)
assert(win.writes==writes+1 and win.bounds.h==800)
win.bounds=rect(500,0,500,400)
left.bounds=rect(0,0,800,600)
run(0.20)
assert(win.writes==writes+1 and win.bounds.h==400)
left.bounds=rect(0,0,1000,800)

-- 宽高相同时沿用定位快路径，不重复设置尺寸。
win.bounds=rect(200,0,500,800)
WindowProfile.snapshots[10]={frame=win.bounds}
button(true,300,120)
win.bounds=rect(898,0,500,800)
release(998)
run(0.08)
assert(win.moves==1 and win.bounds.x==500)
run(0.15)
run(0.20)

-- 无候选窗口时，拖文件等操作无需等到松手才停表。
focus, ordered = nil, {}
button(true,100,100)
point={x=200,y=100}
poll.fn()
assert(not poll.active, "已确认没有候选窗口的拖动应立即停表")
button(false,200,100)
assert(#queue==0)

-- 焦点窗口位于别处时，候选里的旧对象或窗外几何不妨碍后面的真实拖动窗口。
local stale = window(12)
stale.bounds=rect(300,100,500,400)
stale.expired=true
focus, ordered = outside, {outside,stale,win}
begin()
drag(998)
poll.fn()
assert(snap.isDragging(win) and outside.checks==0)
release(998)
run(0.08)
run(0.15)
run(0.20)
assert(win.bounds.x==500)
-- 停止时还有排队的写入，重启不得让旧按键监听或校验接管下一次拖动。
queueSnap(998)
local oldTap, oldPoll, delayed = tap, poll, table.remove(queue,1)
assert(delayed.active)
snap.stop()
snap.start()
oldTap({getType=function() return 1 end, location=hs.mouse.absolutePosition})
assert(not poll.active and not delayed.active)
delayed.fn()
assert(win.bounds.x==898 and #queue==0)
begin()
drag(998)
oldPoll.fn()
assert(not snap.isDragging(win))
snap.stop()
print("mouse_snap OK")
