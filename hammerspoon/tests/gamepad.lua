-- 不运行真实蓝牙查询或 pm2，只回放 HID 事件及进程完成回调。
package.path = "./lib/?.lua;" .. package.path
local stream, exit, settle, delay, now = nil, nil, nil, nil, 0
local query, pm2, polls = nil, nil, 0
local wake, waiting, pmQueries, commands = nil, nil, 0, {}
os.getenv = function(name) assert(name=="HOME") return "/test" end
local function timer(_, fn)
    return {start = function(self) self.active = true return self end,
        stop = function(self) self.active = false end, fn=fn, terminate=function() end,
        setNextTrigger = function(self, seconds) self.active = true delay = seconds end}
end
hs = {
    alert = {show=function() end},
    fs = {attributes = function() return {} end},
    task = {new = function(_, done, cb) exit, stream = done, cb return timer() end},
    timer = {doEvery = timer, absoluteTime = function() return now end},
    caffeinate = {watcher = {new = function(fn) wake=fn return timer() end,
        systemWillSleep=1, systemDidWake=2}},
    json = {decode = function(data) return data end},
}
AutoPolicy = {async = {
    cancel = function() end,
    after = function(seconds, fn) assert(seconds == 0.5) settle = fn return timer() end,
    run = function(path, args, cb)
        if path == "/bin/sh" then
            if args[#args]=="jlist" then pmQueries=pmQueries+1
            else commands[#commands+1]=args[7] end
            pm2 = cb
            return
        end
        assert(path:match("/blueutil$"))
        polls, query = polls + 1, cb
    end,
}}
io.open = function()
    if waiting then return {read=function() return waiting end,close=function() end} end
end
require("gamepad_launcher")
assert(polls == 1)
stream(nil, "R")
query(0, {}, "")
assert(polls == 1 and delay == 20 and settle)
settle()
assert(polls == 2)
query(0, {}, "")
stream(nil, "R+")
assert(polls == 3)
local pads = {{connected=true, name="Xbox"}, {connected=true, name="DualSense"}}
query(0, pads, "")
assert(GamepadLauncher.status().pad == "DualSense" and pm2)
now = 3e9
GamepadLauncher.refresh()
query(0, pads, "")
assert(delay == 0.75, "pm2 仍忙时避免密集复查")
pm2(0, "online\t42", "")
GamepadLauncher.refresh()
query(0, pads, "")
assert(delay == 20)
exit(1)
query(0, {}, "")
assert(not GamepadLauncher.status().watchingHID and delay == 0.75)
local before=polls
assert(stream(nil,"R+")==false and polls==before, "已退出的 HID 监听器不能用迟到输出重新接管轮询")
dofile("lib/gamepad_launcher.lua")
stream(nil,"R")
query(0,{},"")

-- 同一型号的两只手柄按地址稳定选择。畸形响应既不能宣布断开，也不能卡住后面的查询。
local a = {connected=true, name="Xbox", address="a"}
local b = {connected=true, name="Xbox", address="b"}
local function reply(devices)
    local before = polls
    GamepadLauncher.refresh()
    assert(polls==before+1)
    query(0,devices,"")
end
reply({b,a})
pm2(0,"online\t42","")
before=pmQueries
for _, devices in ipairs({{a,b}, {false}, {error="offline"}, {{}}, {{connected=true}},
    {{connected="false",name="DualSense"}}, {{connected=0,name="DualSense"},a},
    {{connected=1,name="Xbox",address="a"}}, {b,a}}) do
    reply(devices)
    assert(GamepadLauncher.status().padAddress=="a" and pmQueries==before)
end

-- 插拔事件发生时已有查询在途，拔出前的结果不能触发启动。
GamepadLauncher.refresh()
stream(nil, "-")
query(0,{b},"")
assert(pmQueries==before and delay==0.05)
reply({})
reply({a})
assert(pmQueries==before+1)
local power=hs.caffeinate.watcher
local oldPm2=pm2
wake(power.systemWillSleep)
assert(#commands==0 and not GamepadLauncher.status().pm2Busy)
before=polls
GamepadLauncher.refresh()
assert(polls==before and not GamepadLauncher.pollTimer.active)
wake(power.systemDidWake)
assert(polls==before+1 and GamepadLauncher.pollTimer.active)
query(0,{a},"")
assert(oldPm2~=pm2, "唤醒后的状态检查不等待睡前任务超时")
oldPm2(0,"","")
assert(GamepadLauncher.status().pm2Busy and #commands==0)
pm2(0,"","")
assert(#commands==1 and commands[1]=="start")
pm2(0,"","")

-- 唤醒后发起的新查询必须保留，即使睡前的完成回调这时才抵达。
GamepadLauncher.refresh()
local oldQuery=query
wake(power.systemWillSleep)
wake(power.systemDidWake)
oldQuery(0,{},"")
query(0,{a},"")
assert(GamepadLauncher.status().padAddress=="a" and #commands==1)

-- 没有 HID helper 时仍监听电源事件。唤醒后同一手柄且 SDL 还在等待，才重启原进程一次。
local oldPoll, oldWake = GamepadLauncher.pollTimer.fn, wake
hs.fs.attributes=function() return nil end
dofile("lib/gamepad_launcher.lua")
before=polls
oldPoll()
oldWake(power.systemDidWake)
assert(polls==before)
query(0,{a},"")
pm2(0,"online\t42","")
now=now+3e9
reply({a})
waiting=42
wake(power.systemWillSleep)
wake(power.systemDidWake)
query(0,{a},"")
now=now+3e9
reply({a})
pm2(0,"online\t42","")
assert(#commands==2 and commands[2]=="restart")
pm2(0,"","")
reply({a})
assert(#commands==2)

-- 已发出的常规启动在休眠中失败或超时，保留原有两次重试。停表期间不能设置下次唤醒时间。
waiting=nil
local function pendingStart()
    reply({})
    reply({a})
    pm2(0,"","")
    assert(commands[#commands]=="start" and GamepadLauncher.status().pm2Busy)
end
local function sleepResult(code, retry)
    local oldChecks=pmQueries
    wake(power.systemWillSleep)
    pm2(code,"","")
    local status=GamepadLauncher.status()
    assert(not status.pm2Busy and status.startPending==retry)
    assert(not GamepadLauncher.pollTimer.active, "睡眠时 setNextTrigger 会重启已停止的轮询")
    wake(power.systemDidWake)
    assert(pmQueries==oldChecks, "唤醒后要等蓝牙再次确认手柄仍在线")
end
pendingStart()
for _,code in ipairs({1,-1}) do
    sleepResult(code,true)
    query(0,{a},"")
    assert(GamepadLauncher.status().pm2Busy)
    pm2(0,"","")
end
sleepResult(1,false)
query(0,{a},"")
assert(#commands==5 and not GamepadLauncher.status().pm2Busy, "休眠不能重置重试上限")
pendingStart()
sleepResult(1,true)
query(0,{},"")
assert(not GamepadLauncher.status().startPending and not GamepadLauncher.status().pm2Busy)
pendingStart()
sleepResult(0,false)
query(0,{a},"")
assert(not GamepadLauncher.status().pm2Busy)
-- 只复查一次的 SDL 修复不能在睡眠后变成常规启动请求。
waiting=42
now=now+3e9
reply({a})
pm2(0,"online\t42","")
assert(commands[#commands]=="restart")
waiting=nil
sleepResult(1,false)
query(0,{a},"")
assert(not GamepadLauncher.status().pm2Busy)

-- 已发出的命令跨休眠保持互斥。唤醒后切换手柄，要等旧命令完成才可核对新手柄。
pendingStart()
local previousCommand, checksBefore, commandsBefore = pm2, pmQueries, #commands
wake(power.systemWillSleep)
assert(GamepadLauncher.status().pm2Busy == true)
wake(power.systemDidWake)
query(0,{b},"")
assert(pmQueries==checksBefore and GamepadLauncher.status().startPending)
previousCommand(0,"","")
assert(GamepadLauncher.status().pm2Busy == false)
reply({b})
assert(pmQueries==checksBefore+1 and GamepadLauncher.status().pm2Busy)
pm2(0,"online\t91","")
assert(not GamepadLauncher.status().pm2Busy and #commands==commandsBefore, "已手动启动时不能重复启停")

-- 正在核对 SDL 等待标记时拔掉次要手柄。不论哪次读取先返回，均须重新确认主柄和原 PID。
hs.fs.attributes=function() return {} end
local function detachDuringCheck(pm2First, scenario)
    waiting=42
    dofile("lib/gamepad_launcher.lua")
    stream(nil,"R")
    query(0,{a,b},"")
    pm2(0,"online\t42","")
    now=now+3e9
    reply({a,b})
    local stale, checks, issued = pm2, pmQueries, #commands
    local remain = scenario=="unplug" and {} or {a}
    stream(nil,"-")
    if pm2First then stale(0,"online\t42","") end
    if scenario=="replaced" then waiting=43 end
    query(0,remain,"")
    if not pm2First then stale(0,"online\t42","") end
    assert(#commands==issued, "不能依据插拔前的回调直接重启")
    reply(remain)
    if scenario=="unplug" or scenario=="replaced" then
        assert(pmQueries==checks and #commands==issued)
        return
    end
    assert(pmQueries==checks+1 and pm2~=stale)
    if scenario=="again" then
        stream(nil,"-")
        query(0,remain,"")
    end
    pm2(0,scenario=="paused" and "stopped\t42" or "online\t42","")
    if scenario=="stable" then
        assert(#commands==issued+1 and commands[#commands]=="restart")
        pm2(0,"","")
    else
        assert(#commands==issued)
    end
    reply(remain)
    assert(pmQueries==checks+1, "补查最多一次")
end
detachDuringCheck(false,"stable")
detachDuringCheck(true,"stable")
detachDuringCheck(false,"unplug")
detachDuringCheck(true,"replaced")
detachDuringCheck(false,"paused")
detachDuringCheck(false,"again")
print("gamepad OK")
