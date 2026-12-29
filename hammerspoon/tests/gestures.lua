package.path = "./lib/?.lua;" .. package.path
hs = {window={}}
dofile("lib/config.lua")
local r = require("gesture_recognizer")
local tap = require("trackpad_gestures").new(GestureConfig)
local function check(expected, ...)
    local coords, points = {...}, {}
    for i=1,#coords,2 do
        points[#points+1] = {x=coords[i]+240, y=coords[i+1]-74}
    end
    local actual = r.recognize(points, GestureConfig.minSize)
    assert(actual == expected, table.concat(coords,",").." got "..tostring(actual))
end

check("close", 100,0, 77,1, 0,3, 10,2, 90,0)
check("close", 100,0, 0,1, 35,2)
check("cmdClick", 0,0, 12,100, 30,2)
check("cmdClick", 80,0, 40,100, 0,0)
check("switch", 0,100, 8,0, 19,100)
check("d", 0,0, 0,100, 28,96, 48,55, 40,14, 0,0)
check("d", 0,0, 0,100, 70,90, 100,50, 70,10, 0,0)
check("z", 0,0, 90,4, 0,50, 100,50)
check(nil, 0,0, 0,0)
check(nil, 10,0, 0,0, 10,1)
check(nil, 100,0, 0,0)
check(nil, 0,0, 100,100)
check(nil, 0,0, 100,0, 100,100)
check(nil, 0,0, 0,100, 0,200)

local function finger(id, phase, dx, device)
    return {identity=id, type="indirect", device=device or "a", phase=phase,
        touching=phase~="ended" and phase~="cancelled",
        normalizedPosition={x=0.2*id+(dx or 0),y=0.5}}
end
local function frame(phase,n)
    local touches={}
    for i=1,n or 3 do touches[i]=finger(i,phase) end
    return touches
end
local function start()
    tap.reset()
    assert(not tap.update(frame("began"),0))
end
local function finish(at)
    return tap.update(frame("ended"),at or 0.15)
end

start()
assert(not finish(), "默认关闭三指轻触")
GestureConfig.threeFingerTap=true
start()
assert(finish())
assert(not finish())
tap.reset()
assert(not tap.update(frame("began",1),0))
assert(not tap.update({finger(1,"stationary"),finger(2,"began"),finger(3,"began")},0.04))
assert(not tap.update({},0.06))
assert(not tap.update({finger(1,"ended"),finger(2,"moved",0.01),finger(3,"ended")},0.10))
assert(tap.update({finger(2,"ended")},0.12))
start()
assert(not finish(0.4))
start()
tap.cancel()
assert(not finish())
start()
tap.update({finger(2,"moved",0.07)},0.09)
assert(not finish(), "拖移中途返回原位")
start()
assert(not tap.update(frame("ended"),0.1,true))
start()
tap.update({finger(4,"began")},0.02)
assert(not finish())
start()
tap.update({finger(1,"cancelled")},0.1)
assert(not finish())
start()
tap.update({finger(1,"stationary",0,"b")},0.1)
assert(not finish())
tap.reset()
tap.update(frame("began",2),0)
tap.update({finger(3,"began")},0.13)
assert(not finish())
-- 非空帧给出此时全部触点。三次落指从未同时接触，不能拼成三指轻触。
tap.reset()
tap.update(frame("began",2),0)
tap.update({finger(3,"began")},0.04)
assert(not finish())
-- 第四指的 began 丢失，移动帧仍足以取消本次轻触。
start()
tap.update(frame("stationary",4),0.04)
assert(not finish())

GestureConfig.threeFingerTap=false

-- 通过替身验证事件分发，测试不会真的发送快捷键。
local callback, sync, btt
local listener = {}
function listener:start() self.active=true return self end
function listener:stop() self.active=false end
function listener:isEnabled() return self.active end
local T = setmetatable({}, {__index=function(_,k) return k end})
local E = {types=T,properties=T}
local base = 1e9
local function mouse(kind, button, x, tag)
    return {
        getType=function() return kind end,
        getProperty=function(_,k) if k==T.mouseEventButtonNumber then return button end return tag end,
        setProperty=function(self,_,v) tag=v return self end,
        copy=function(self) local c=mouse(kind,button,x,tag) c.timestamp=self.timestamp return c end,
        getFlags=function() return {} end,
        location=function() return {x=x,y=0} end,
        timestamp=function() return base end,
    }
end
E.newKeyEvent=function(mods,key,on) return {mods=mods,key=key,on=on} end
hs.eventtap={event=E,new=function(_,fn) callback=fn return listener end}
hs.timer={
    doAfter=function() return {stop=function() end} end,
    doEvery=function(_,fn) sync=fn end,
}
hs.application={applicationsForBundleID=function() return btt and {1} or {} end}
GestureConfig.showTrail=false
hs.settings={get=function() end, set=function() end, clear=function() end}
hs.timer.absoluteTime=function() return base end
btt=true
local gestures=require("input_gestures")
assert(gestures.training and not listener.active)
btt=false
sync()
assert(listener.active)
btt=true
assert(not callback(mouse(T.rightMouseDown,1,0)))
assert(not callback(mouse(T.rightMouseDragged,1,120)), "等待下次轮询时也要让 BTT 接管拖动")
sync()
assert(not listener.active)
btt=false
sync()
assert(listener.active)
-- BTT 在原位右键单击途中启动。既有按下需要配对，新的左键操作直接给 BTT。
for _,detected in ipairs({"down","timer"}) do
    assert(callback(mouse(T.rightMouseDown,1,100)))
    btt=true
    if detected=="timer" then sync() end
    assert(not callback(mouse(T.leftMouseDown,0,90)))
    assert(not callback(mouse(T.leftMouseUp,0,90)))
    local paired,sequence=callback(mouse(T.rightMouseUp,1,100))
    assert(paired and #sequence==2 and sequence[1]:getType()==T.rightMouseDown
        and sequence[2]:getType()==T.rightMouseUp and not listener.active)
    btt=false
    sync()
end
-- 若先收到拖动，则把按下和第一帧拖动交还，后续松开自然放行。
assert(callback(mouse(T.rightMouseDown,1,100)))
btt=true
sync()
local restored,sequence=callback(mouse(T.rightMouseDragged,1,70))
assert(restored and sequence[1]:getType()==T.rightMouseDown
    and sequence[2]:getType()==T.rightMouseDragged)
assert(not listener.active and not callback(mouse(T.rightMouseUp,1,70)))
btt=false
sync()
-- 未收到匹配松开时，最多等到下一轮检查。已经开始绘图时不补发旧点击。
for _,moved in ipairs({false,true}) do
    assert(callback(mouse(T.rightMouseDown,1,100)))
    if moved then assert(callback(mouse(T.rightMouseDragged,1,0))) end
    btt=true
    sync()
    if not moved then sync() end
    assert(not listener.active and not callback(mouse(T.rightMouseUp,1,100)))
    btt=false
    sync()
end
-- 无活动按压的普通移动不需要访问修饰键或左右键，但必须记住触点。
local idle=mouse(T.gesture,0,0)
idle.getFlags=nil
idle.getTouches=function() return frame("began",2) end
assert(not callback(idle))
assert(callback(mouse(T.leftMouseDown,0,0)))
assert(callback(mouse(T.leftMouseUp,0,0)))
idle.getTouches=function() return frame("ended",2) end
assert(not callback(idle))
assert(not callback({getType=function() return T.scrollWheel end}))
local ignored={getType=function() return T.otherMouseDown end,
    getProperty=function(_,key) assert(key==T.mouseEventButtonNumber) return 4 end}
assert(not callback(ignored), "无关侧键无需读取事件时间或回放标识")
assert(not callback(mouse(T.otherMouseDown,4,0)))
assert(not callback(mouse(T.otherMouseDown,3,0)))
GestureConfig.button3Right=true
local consumed, events=callback(mouse(T.otherMouseDown,3,0))
assert(consumed and events[1].key=="right" and callback(mouse(T.otherMouseUp,3,0)))
assert(callback(mouse(T.rightMouseDown,1,0)))
consumed, events=callback(mouse(T.rightMouseUp,1,2))
assert(consumed and #events==2 and not callback(events[1]) and not callback(events[2]))
assert(callback(mouse(T.rightMouseDown,1,120)))
assert(callback(mouse(T.rightMouseDragged,1,0)))
consumed,events=callback(mouse(T.rightMouseUp,1,110))
assert(consumed and events[1].key=="w" and events[1].mods[1]=="cmd" and not events[2].on)

-- 实机三指点按会穿插左键事件，或先按出双指右键再落下第三指。
-- 从零开始的独立用例各占一个时间段，同一连按用例保留原始时间间隔。
local function touches(ms,ts,button)
    if ms == 0 then base = base + 1e9 end
    local e=mouse(T.gesture,0,0)
    e.timestamp=function() return base+ms*1e6 end
    e.getTouches=function() return ts end
    e.getButtonState=function(_,b) return b==button end
    local _,out=callback(e)
    return out
end
local function click(ms, kind, x)
    local e=mouse(kind,kind==T.rightMouseUp and 1 or 0,x or 0)
    e.timestamp=function() return base+ms*1e6 end
    return callback(e)
end
local function isClose(seq)
    return seq and #seq==2 and seq[1].key=="w" and seq[1].mods[1]=="cmd"
end
-- 只有新按下与已交还系统的按键冲突时才补查旧键。仍同时按住则取消本次操作。
for _,held in ipairs({true,false}) do
    local option=mouse(T.rightMouseDown,1,0)
    option.getFlags=function() return {alt=true} end
    assert(not callback(option))
    assert(not callback(mouse(T.rightMouseDragged,1,10)))
    touches(0,frame("began"),held and 1 or nil)
    local down=mouse(T.leftMouseDown,0,0)
    local checks=0
    down.getButtonState=function(_,key)
        assert(key==1)
        checks=checks+1
        return held
    end
    assert(callback(down)==(not held) and checks==1)
    consumed,events=click(120,T.leftMouseUp)
    if held then
        assert(not consumed and not events)
        assert(not callback(mouse(T.rightMouseDragged,1,80)))
        assert(not callback(mouse(T.rightMouseUp,1,0)))
    else
        assert(consumed and isClose(events))
    end
    touches(160,frame("ended"))
end
-- 绘图键设为中键时也不能在仍按住中键的过程中匹配三指轻触。
GestureConfig.drawButton,GestureConfig.threeFingerTap=2,true
local middle=mouse(T.otherMouseDown,2,0)
middle.getFlags=function() return {alt=true} end
assert(not callback(middle))
touches(0,frame("began"),2)
assert(not touches(120,frame("ended"),2))
touches(250,frame("began"))
assert(isClose(touches(350,frame("ended"))))
GestureConfig.drawButton,GestureConfig.threeFingerTap=1,false
touches(0,frame("began"))
assert(click(15,T.leftMouseDown))
touches(16,frame("stationary"),0)
consumed,events=click(108,T.leftMouseUp)
assert(consumed and isClose(events))
assert(not touches(154,{finger(1,"stationary"),finger(2,"ended"),finger(3,"ended")}))
assert(not touches(177,{finger(1,"ended")}))
base = base + 1e9
assert(not callback(mouse(T.leftMouseDown,0,0)))
touches(1,frame("began"),0)
consumed,events=click(119,T.leftMouseUp)
assert(not consumed and isClose(events))
assert(not touches(180,frame("ended")))
touches(0,frame("began",2))
assert(callback(mouse(T.rightMouseDown,1,0)))
touches(21,{finger(1,"stationary"),finger(2,"stationary"),finger(3,"began")},1)
consumed,events=click(136,T.rightMouseUp)
assert(consumed and isClose(events), "三指点按不能同时弹出右键菜单")
assert(not touches(164,frame("ended")))
touches(0,frame("began"))
assert(callback(mouse(T.leftMouseDown,0,0)))
consumed,events=callback(mouse(T.leftMouseDragged,0,10))
assert(consumed and events[1]:getType()==T.leftMouseDown and events[2]:getType()==T.leftMouseDragged)
assert(not callback(mouse(T.leftMouseUp,0,10)))
assert(not touches(165,frame("ended")))
touches(0,frame("began"))
callback(mouse(T.scrollWheel,0,0))
assert(not touches(155,frame("ended")))

-- 实体按压和轻点使用独立的时间限制。按压时允许极小的鼠标抖动。
touches(0,frame("began"))
assert(click(60,T.leftMouseDown))
assert(click(79,T.leftMouseDragged,2))
touches(310,frame("stationary"),0)
consumed, events=click(420,T.leftMouseUp)
assert(consumed and isClose(events))
assert(not touches(508,frame("ended")))
touches(0,frame("began"))
assert(not touches(320,frame("ended")))
touches(0,frame("began"))
assert(click(82,T.leftMouseDown))
consumed,events=click(610,T.leftMouseUp)
assert(consumed and isClose(events))
assert(not touches(620,frame("ended")))
touches(0,frame("began"))
assert(click(50,T.leftMouseDown))
assert(not touches(270,frame("ended")))
consumed,events=click(273,T.leftMouseUp)
assert(consumed and isClose(events))
touches(0,frame("began"))
assert(click(50,T.leftMouseDown))
touches(104,{finger(4,"began")},0)
consumed,events=click(180,T.leftMouseUp)
assert(consumed and not events)
assert(not touches(191,frame("ended",4)))

-- 分别覆盖短折返、斜线、抖动和没有折返的单向滑动。
check("close", 100,0, 0,18, 55,30)
check("close", 35,0, 0,1, 17,2)
check("switch", 0,100, 2,0, 5,54)
check("cmdClick", 0,0, 4,90, 7,45)
check(nil, 100,0, 0,1, 4,2)
check(nil, 100,0, 0,1, 0,25)
check(nil, 100,0, 0,1, 0,0)
check(nil, 0,100, 0,0)
assert(not callback(mouse(T.scrollWheel,0,0)))
assert(callback(mouse(T.rightMouseDown,1,100)))
assert(callback(mouse(T.scrollWheel,0,0)))
assert(callback(mouse(T.rightMouseDragged,0,0)))
consumed,events=callback(mouse(T.rightMouseUp,1,50))
assert(consumed and isClose(events))
-- 按键事件漏掉一帧的右键拖动仍能识别。
assert(callback(mouse(T.rightMouseDragged,1,100)))
assert(callback(mouse(T.rightMouseDragged,1,0)))
consumed,events=callback(mouse(T.rightMouseUp,1,50))
assert(not consumed and isClose(events))

touches(1000,frame("began",2))
assert(not callback(mouse(T.scrollWheel,0,0)))
assert(not touches(1020,frame("ended",2)))
touches(1100,frame("began",2))
assert(click(1120,T.leftMouseDown,100))
assert(click(1200,T.leftMouseDragged,0))
consumed,events=click(1240,T.leftMouseUp,50)
assert(consumed and isClose(events),"双指按出左键时也能绘图")
touches(1260,frame("ended",2))
assert(gestures.training.count("trackpad","close")>0 and gestures.training.count("mouse","close")>0)
assert(not click(1300,T.leftMouseDown,100))
touches(1310,frame("began",2),0)
assert(click(1350,T.leftMouseDragged,0))
consumed,events=click(1400,T.leftMouseUp,50)
assert(not consumed and isClose(events))
touches(1420,frame("ended",2))

-- 指针不动时从触点相对位移还原轨迹。
touches(1500,frame("began",2))
assert(click(1520,T.leftMouseDown))
touches(1540,frame("stationary",2),0)
touches(1590,{finger(1,"moved",-0.10),finger(2,"stationary")},0)
touches(1640,{finger(1,"moved",0),finger(2,"stationary")},0)
consumed,events=click(1650,T.leftMouseUp)
assert(consumed and isClose(events))
touches(1660,frame("ended",2))
assert(not click(1800,T.leftMouseDown))
assert(not click(1810,T.leftMouseDragged,80))
local ordinaryDrag={getType=function() return T.leftMouseDragged end}
for i=1,100 do
    assert(not callback(ordinaryDrag), "交还系统的普通拖动无需查询坐标或修饰键")
end
assert(not click(1850,T.leftMouseUp))

-- 双指按下后第三指赶到，三指手势接管，不能留下未结束的绘图。
touches(2000,frame("began",2))
assert(click(2010,T.leftMouseDown))
touches(2020,{finger(1,"stationary"),finger(2,"stationary"),finger(3,"began")},0)
consumed,events=click(2120,T.leftMouseUp)
assert(consumed and isClose(events))
assert(not touches(2180,frame("ended")))
assert(not callback(mouse(T.scrollWheel,0,0)))


-- 轻触抬指时 macOS 可能在同一毫秒补发鼠标按下和松开。
for _,kind in ipairs({T.leftMouseDown,T.rightMouseDown}) do
    touches(3000,frame("began"))
    assert(click(3100,kind))
    consumed,events=click(3100,kind==T.leftMouseDown and T.leftMouseUp or T.rightMouseUp)
    assert(consumed and not events)
    assert(not touches(3101,frame("ended")))
end
touches(4000,frame("began"))
assert(not touches(4100,frame("ended")))

-- 同一组三指保持接触，按实际松键间隔连续按五次。第一下按住超过两秒。
touches(5000,frame("began"))
for _,times in ipairs({{487,2754},{3574,3787},{4338,4593},{5119,5358},{5973,6241}}) do
    local down,up=5000+times[1],5000+times[2]
    assert(click(down,T.leftMouseDown))
    assert(not touches(down+1,frame("stationary"),0))
    assert(not touches(up-5,frame("stationary"),0))
    consumed,events=click(up,T.leftMouseUp)
    assert(consumed and isClose(events),"每次独立松键都应触发一次关闭")
    assert(not touches(up+1,frame("stationary")))
end
assert(not touches(11316,frame("ended")),"最后抬指不能重复关闭")

-- 先放一指，过一会儿再放好其他两指。轻点时间限制不应影响实体按压。
touches(12000,frame("began",1))
touches(13700,{finger(1,"stationary"),finger(2,"began"),finger(3,"began")})
assert(click(14200,T.leftMouseDown))
consumed,events=click(16500,T.leftMouseUp)
assert(consumed and isClose(events))
assert(not touches(16600,frame("ended")))

-- 单指移动指针后不离开触控板，再补两指按压。触点数组顺序不固定。
local function slideThenJoin(ms)
    touches(ms,frame("began",1))
    touches(ms+150,{finger(1,"moved",0.16)})
    touches(ms+250,{finger(1,"moved",0.32)})
    touches(ms+300,{finger(3,"began"),finger(2,"began"),finger(1,"stationary",0.32)})
end
slideThenJoin(17000)
assert(click(17360,T.leftMouseDown),"单指滑动不能取消后续三指按压")
consumed,events=click(17510,T.leftMouseUp)
assert(consumed and isClose(events))
assert(not touches(17540,{finger(1,"ended",0.32),finger(2,"ended"),finger(3,"ended")}))

-- 第三指落下后再移动，应取消关闭。
slideThenJoin(18000)
assert(click(18360,T.leftMouseDown))
touches(18400,{finger(1,"moved",0.39),finger(2,"stationary"),finger(3,"stationary")},0)
consumed,events=click(18470,T.leftMouseUp)
assert(consumed and not events)
assert(not touches(18540,frame("ended")))
slideThenJoin(19000)
assert(not touches(19380,{finger(1,"ended",0.32),finger(2,"ended"),finger(3,"ended")}))

-- 成功关闭后只抬两指，留一指定位后重复按压。
slideThenJoin(20000)
assert(click(20310,T.leftMouseDown))
consumed,events=click(20410,T.leftMouseUp)
assert(consumed and isClose(events))
touches(20430,{finger(1,"stationary",0.32),finger(2,"ended"),finger(3,"stationary")})
touches(20460,{finger(1,"stationary",0.32),finger(3,"ended")})
touches(20600,{finger(1,"moved",-0.09)})
touches(20700,{finger(1,"stationary",-0.09),finger(2,"began"),finger(3,"began")})
assert(click(20750,T.leftMouseDown))
consumed,events=click(20860,T.leftMouseUp)
assert(consumed and isClose(events))

-- 蓝线只转换新增坐标，切换轨迹或清除后不能复用旧坐标。
local writes,last,expire=0
hs.timer.doAfter=function(_,fn)
    expire=fn
    return {stop=function() expire=nil end}
end
local canvas=setmetatable({
    level=function(self) return self end, clickActivating=function() end,
    canvasMouseEvents=function() end, show=function() end, delete=function() end,
}, {__newindex=function(_,_,v) writes=writes+1 last=v.coordinates end})
hs.mouse={getCurrentScreen=function() return {fullFrame=function() return {x=10,y=-5} end} end}
hs.canvas={new=function() return canvas end,windowLevels={overlay=1}}
local trail=require("gesture_actions").trail()
local points={{x=13,y=20},{x=21,y=9}}
trail.update(points,1)
local first=last[1]
assert(writes==1 and first.x==3 and first.y==25)
trail.update(points,1.1)
assert(writes==1)
points[3]={x=22,y=12}
trail.update(points,1.2)
assert(writes==2 and last[1]==first and last[3].x==12)
local replacement={{x=20,y=40},{x=30,y=60},{x=31,y=61}}
trail.update(replacement,1.3)
assert(writes==3 and last[1].x==10)
local previousExpiry=expire
trail.clear()
trail.update(replacement,1.301)
assert(writes==4)
local latestExpiry=expire
previousExpiry()
assert(expire==latestExpiry,"已入队的旧超时不能清除新轨迹")
latestExpiry()
assert(not expire)
trail.clear()

-- 监听器意外停用后重新启用，不能把旧的半笔绘图与新的松键拼到一起。
touches(20900,frame("ended"))
assert(click(21000,T.rightMouseDown,120))
assert(click(21100,T.rightMouseDragged,0))
listener.active=false
sync()
consumed,events=click(21200,T.rightMouseUp,120)
assert(listener.active and not consumed and not events)
gestures.stop()
sync()
assert(not listener.active, "停止后排队中的 BTT 检查不能重开监听器")
