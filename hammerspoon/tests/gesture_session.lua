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
                    assert(action(s.touches(frame("ended",3),t))=="close")
                    expectNone(s.mouse("up",button,t+0.01,p))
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
