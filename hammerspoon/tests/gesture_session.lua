-- 直接回放输入，不需要 Hammerspoon、桌面或真实鼠标。一次按压最多产生一个动作。
package.path = "./lib/?.lua;" .. package.path
local Sessions = require("gesture_session")
local cfg = {
    threeFingerPress=true, threeFingerTap=false, tapMovement=0.035,
    drawings=true, drawButton=1, minSize=30, joinSeconds=0.10, tapSeconds=0.25,
}
local function frame(phase, n, offset)
    local f = {}
    for id=1,n do
        f[id] = {type="indirect", identity=id, device="pad", phase=phase,
            normalizedPosition={x=id/5+(offset or 0), y=0.5}}
    end
    return f
end
local p = {x=100,y=100}
local function action(_,name) return name end
local function expectNone(...)
    local name=action(...)
    assert(not name, "意外动作 "..tostring(name))
end

-- 左右键、先落指或先按键、先抬指或先松键、长按或短按的所有组合。
for button=0,1 do
    for _,early in ipairs({true,false}) do
        for _,lift in ipairs({true,false}) do
            for _,duration in ipairs({0.15,2.3,12}) do
                local s=Sessions.new(cfg)
                if not early then s.touches(frame("began",3),0) end
                expectNone(s.mouse("down",button,0.1,p))
                if early then s.touches(frame("began",3),0.115,button) end
                expectNone(s.touches(frame("stationary",3),0.12,button))
                local t=0.1+duration
                if lift then
                    expectNone(s.touches(frame("ended",3),t))
                    assert(action(s.mouse("up",button,t+0.01,p))=="close")
                else
                    assert(action(s.mouse("up",button,t,p))=="close")
                    expectNone(s.touches(frame("ended",3),t+0.01))
                end
                expectNone(s.mouse("up",button,t+0.02,p))
            end
        end
    end
end

-- 连按期间手指慢慢改变停放位置，位移以本次按下为基准。
local s=Sessions.new(cfg)
s.touches(frame("began",3),0)
for i=1,8 do
    s.touches(frame("stationary",3,i*0.02),i)
    assert(s.mouse("down",0,i+0.01,p))
    s.touches(frame("stationary",3,i*0.02+0.005),i+0.1,0)
    assert(action(s.mouse("up",0,i+0.2,p))=="close")
end

-- 取消仅影响本次按压。触点没抬起也可以再按。
assert(s.mouse("down",0,8.3,p))
s.scroll()
expectNone(s.mouse("up",0,8.5,p))
assert(s.mouse("down",0,8.6,p))
assert(action(s.mouse("up",0,8.8,p))=="close")
s.reset()

-- 双指绘图开始后再补一指，不能把它改判成三指关闭。
s.touches(frame("began",2),0)
s.mouse("down",1,0.01,p)
s.mouse("drag",1,0.02,{x=100,y=35})
assert(s.path())
s.touches({frame("began",3)[3]},0.04,1)
assert(action(s.mouse("up",1,0.15,p))=="switch")
assert(not s.path())
s.reset()

-- 修饰键、触点取消、按住时切换到 BTT 均不得遗留待执行动作。
s.touches(frame("began",3),0)
assert(not s.mouse("down",0,0.01,p,true))
expectNone(s.mouse("up",0,0.15,p))
s.mouse("down",0,0.2,p)
s.touches(frame("cancelled",3),0.3)
expectNone(s.mouse("up",0,0.35,p))
s.mouse("down",1,1,p)
s.mouse("drag",1,1.1,{x=10,y=100})
s.reset()
assert(not s.path())
expectNone(s.mouse("up",1,1.2,p))

-- 没有拖动中间帧时也检查最终位移；丢失抬指后可以从全新一组触点恢复。
s.reset()
s.touches(frame("began",3),0)
assert(s.mouse("down",0,0.12,p))
expectNone(s.mouse("up",0,0.25,{x=150,y=100}))
s.touches(frame("began",3),2)
assert(s.mouse("down",0,2.1,p))
assert(action(s.mouse("up",0,2.2,p))=="close")
s.reset()
s.touches(frame("began",3),0)
assert(s.mouse("down",0,0.1,p))
expectNone(s.touches(frame("ended",3,0.1),0.2))
expectNone(s.mouse("up",0,0.21,p))

-- 三指连续按压后的短促回弹、重复松开和另一种按键事件都不能多关一次。
local function burst(button, liftFirst)
    local test=Sessions.new(cfg)
    test.touches(frame("began",3),0)
    local function press(startAt, endAt, key, lift)
        assert(test.mouse("down",key,startAt,p))
        if lift then
            expectNone(test.touches(frame("ended",3),endAt))
            local result=action(test.mouse("up",key,endAt+0.003,p))
            test.touches(frame("began",3),endAt+0.006)
            return result
        end
        return action(test.mouse("up",key,endAt,p))
    end
    assert(press(0.02,0.13,0)=="close")
    assert(press(0.19,0.31,0,liftFirst)=="close")
    assert(not press(0.325,0.352,button),"短促回弹多关一次")
    assert(not press(0.36,0.43,button),"连按结束后重复关闭")
    assert(press(0.46,0.55,0)=="close","被过滤的事件不能延长间隔")
    expectNone(test.mouse("up",0,0.56,p))
    expectNone(test.touches(frame("ended",3),0.59))
end
for button=0,1 do
    burst(button,false)
    burst(button,true)
end

-- 复现诊断中两次松键后再次进入按压，直到全部抬指仍未收到匹配松键。
-- 只回放已记录的时间关系，不假设第二次按下来自哪个设备。
for _,timing in ipairs({{0.530080,0.448586,2.140510},{0.179963,0.088159,4.142016}}) do
    local t = Sessions.new(cfg)
    t.touches(frame("began",3),0)
    assert(t.mouse("down",0,0.01,p))
    local up = 0.01 + timing[1]
    assert(action(t.mouse("up",0,up,p))=="close")
    local down = up+timing[2]
    t.touches(frame("stationary",3),down-0.01)
    assert(t.mouse("down",0,down,p))
    local lift = down+timing[3]
    expectNone(t.touches(frame("ended",3),lift,0))
    expectNone(t.mouse("up",0,lift+0.3,p))
    t.touches(frame("began",3),lift+0.5)
    assert(t.mouse("down",0,lift+0.6,p))
    assert(action(t.mouse("up",0,lift+0.8,p))=="close")
end

-- 即使抬指帧已报告按键松开，也不能用它替代真实 mouseUp。
for button=0,1 do
    for _,late in ipairs({0.080,0.500}) do
        local test=Sessions.new(cfg)
        test.touches(frame("began",3),0)
        assert(test.mouse("down",button,0.1,p))
        expectNone(test.touches(frame("ended",3),4.24))
        expectNone(test.mouse("up",button,4.24+late,p))
    end
    local test=Sessions.new(cfg)
    test.touches(frame("began",3),0)
    assert(test.mouse("down",button,0.1,p))
    expectNone(test.touches(frame("ended",3),2.24,button))
    expectNone(test.mouse("up",button,2.245,p))
end

-- 非空帧完整描述当前触点。移动或抬指时即使 ID 改变，也不允许残留触点。
local function renumber(phase,n,base)
    local touches=frame(phase,n)
    for i,t in ipairs(touches) do t.identity=base+i end
    return touches
end
local contacts=require("touch_contacts").new()
contacts.update(frame("began",2),0)
local moved=contacts.update(renumber("moved",2,20),0.01)
assert(moved.valid and moved.count==2 and moved.points[1] and moved.points[2])
assert(not contacts.update({},0.02) and contacts.current(0.02)==moved)
assert(contacts.update(renumber("ended",2,30),0.03).count==0)
assert(not contacts.current(0.04))

-- 新 ID 恰好靠近原来的另一指，但另一指仍在同一帧且 ID 不变。
contacts.update(frame("began",2),0.05)
local mixed=frame("moved",2)
mixed[1].identity=42
mixed[1].normalizedPosition.x=0.39
local paired=contacts.update(mixed,0.06)
assert(paired.valid and paired.points[1]==mixed[1].normalizedPosition
    and paired.points[2]==mixed[2].normalizedPosition)

-- 同一帧重复报告一个 ID，不能把它当成换号的另一根手指来补齐三指。
for _,base in ipairs({0,20}) do
    contacts.update(frame("began",3),0.07)
    local duplicate=renumber("moved",3,base)
    duplicate[2].identity=duplicate[1].identity
    assert(not contacts.update(duplicate,0.08).valid)
end

s.reset()
s.touches(frame("began",2),0)
s.touches(renumber("moved",2,20),0.01)
s.touches(renumber("ended",2,20),0.02)
s.touches(renumber("began",1,40),0.03)
assert(not s.mouse("down",0,0.04,p),"单指不能被残留触点变成三指")
expectNone(s.mouse("up",0,0.15,p))
s.touches(frame("began",3),0.2)
assert(s.mouse("down",0,0.22,p))
local changed=renumber("stationary",3,50)
changed[1],changed[3]=changed[3],changed[1]
s.touches(changed,0.24,0)
assert(action(s.mouse("up",0,0.35,p))=="close","换 ID 不应取消静止的三指按压")

-- 实机先松键，约 55 微秒后又报告按下，第二次松键却在 692 毫秒后。
-- 仅比较两次松键时间会导致多关一个窗口。
s.reset()
s.touches(frame("began",3),0)
s.mouse("down",0,0.01,p)
local firstUp=0.01+0.187569041
assert(action(s.mouse("up",0,firstUp,p))=="close")
s.mouse("down",0,firstUp+0.0000545,p)
expectNone(s.mouse("up",0,firstUp+0.691978292,p))
s.touches(frame("stationary",3),0.93)
s.mouse("down",0,0.94,p)
assert(action(s.mouse("up",0,1.05,p))=="close")

-- Option 绕过绘图，或在拖动中途按下 Option 把事件交还系统。
-- 同一次按键中途松开 Option，后续拖动不能当成漏掉按下的全新绘图。
for _,when in ipairs({"down", "drag", "missing"}) do
    local test=Sessions.new(cfg)
    if when~="missing" then
        assert(test.mouse("down",1,1,p,when=="down") == (when=="drag"))
    end
    local consumed,name=test.mouse("drag",1,1.1,p,true)
    assert(consumed==(when=="drag") and name==(when=="drag" and "restore" or nil))
    assert(not test.mouse("drag",1,1.2,p))
    assert(not test.mouse("drag",1,1.3,{x=0,y=100}))
    assert(not test.path())
    expectNone(test.mouse("up",1,1.4,p))
    -- 下一次独立拖动仍允许从漏掉的按下恢复。
    assert(test.mouse("drag",1,1.5,p))
    assert(test.mouse("drag",1,1.6,{x=0,y=100}))
    assert(action(test.mouse("up",1,1.7,p))=="close")
end

-- Option 拖动交还系统后漏掉右键松开，不能卡住后续独立的三指按压。
local bypass=Sessions.new(cfg)
assert(not bypass.mouse("down",1,0,p,true))
assert(not bypass.mouse("drag",1,0.1,p,true))
for i=1,3 do
    bypass.touches(frame("began",3),i)
    assert(bypass.mouse("down",0,i+0.1,p))
    assert(action(bypass.mouse("up",0,i+0.2,p))=="close")
    bypass.touches(frame("ended",3),i+0.3)
end
-- 开启轻触时，同样先保留双键取消，之后独立的轻触可从漏松键恢复。
local tapAfterBypass=Sessions.new(setmetatable({threeFingerTap=true},{__index=cfg}))
tapAfterBypass.mouse("down",1,0,p,true)
tapAfterBypass.mouse("drag",1,0.1,p,true)
tapAfterBypass.touches(frame("began",3),0.2,1)
expectNone(tapAfterBypass.touches(frame("ended",3),0.3,1))
tapAfterBypass.touches(frame("began",3),0.4)
assert(action(tapAfterBypass.touches(frame("ended",3),0.5))=="close")

-- 按下时已经有第四指，即使随后变成三指，也不能触发关闭。
local four=Sessions.new(cfg)
four.touches(frame("began",4),0)
assert(not four.mouse("down",0,0.01,p))
four.touches(frame("stationary",3),0.02,0)
expectNone(four.mouse("up",0,0.12,p))

-- 选定一指绘图后另一指移动不能抢走轨迹。指针开始移动时仍优先使用指针。
local function pair(first,second)
    return {count=2, points={{x=first,y=0.5},{x=second,y=0.5}}}
end
local drawing=require("gesture_drawing").new(p,pair(0.5,0.3))
drawing.touch(pair(0.499,0.3))
assert(not drawing.path())
drawing.touch(pair(0.4,0.3))
local path=drawing.path()
assert(#path==2 and path[2].id==1)
drawing.touch(pair(0.4,0.1))
drawing.touch({count=1,points={[2]={x=0.6,y=0.5}}})
assert(#path==2)
drawing.touch(pair(0.5,0.1))
assert(drawing.recognize(30)=="close")
drawing.move({x=100,y=30})
drawing.touch(pair(0.2,0.2))
drawing.move(p)
assert(drawing.path()~=path and drawing.recognize(30)=="switch")
