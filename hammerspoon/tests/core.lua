-- lua tests/core.lua。覆盖异步异常、音频设备事件和快捷键注册，无外部依赖。
package.path = "./lib/?.lua;" .. package.path
local timers, task, behavior = {}, nil, "ok"
local function timer(delay, fn)
    local t = {delay=delay, fn=fn}
    function t:stop() self.active=false end
    function t:start() self.active=true return self end
    function t:fire() if self.active then self:stop() self.fn() end end
    timers[#timers+1]=t
    return t
end
hs = {
    timer = {doAfter=function(...) return timer(...):start() end, delayed={new=timer}},
    task = {new=function(path, callback, args)
        if behavior=="nil" then return nil end
        if behavior=="throw" then error("mock") end
        task = {callback=callback, args=args, start=function() return behavior~="fail" end,
            terminate=function(self) self.terminated=true end}
        return task
    end},
    keycodes = {map=setmetatable({}, {__index=function(_, k) return k end})},
    hotkey = {bind=function(_, _, fn) return {enabled=true, press=fn} end},
}
dofile("lib/auto_policy.lua")
local calls = 0
local function failed(code) assert(code~=0) calls=calls+1 end
for _, response in ipairs({"nil","throw","fail","ok"}) do
    behavior=response
    AutoPolicy.async.run("mock",{},failed,1)
end
timers[#timers]:fire()
assert(task.terminated)
task.callback(0)
assert(calls==4)
AutoPolicy.async.run("mock",{},function(code) assert(code==0) calls=calls+1 end,1)
task.callback(0)
timers[#timers]:fire()
assert(calls==5 and not task.terminated)

mash={"ctrl","alt"}
mashShift={"ctrl","alt","shift"}
EdgeDockConfig={maxSlots=7}
KeyboardLockConfig={toggleMods={"ctrl"},toggleKey="l"}
local keys=dofile("lib/shortcuts.lua")
assert(#keys.problems==0)
for i=1,7 do keys.bind("dock"..i, function() end) end
assert(keys.help()[1].items[1][1]=="⌃⌥ 1~7")
assert(keys.get("bottomRight").label=="⌃⌥⇧ 2" and keys.get("dictate").label=="⇧ →")
local handle=keys.bind("left",function() assert(keys.inCallback) error("mock") end)
assert(not pcall(handle.press) and not keys.inCallback)
assert(not keys.bind("left", function() end) and #keys.problems==1)
KeyboardLockConfig={toggleMods={"alt","ctrl"},toggleKey="2"}
assert(#dofile("lib/shortcuts.lua").problems==1)

local devices, watch, active, scans = {}, nil, false, 0
os.time = function() return 1000 end
local power = {systemWillSleep=1, systemDidWake=2, new=function(fn)
    return {fire=fn, start=function(self) return self end, stop=function(self) self.stopped=true end}
end}
hs.caffeinate = {watcher=power}
hs.audiodevice = {
    watcher={isRunning=function() return active end,
        setCallback=function(fn) watch=fn if not fn then active=false end end,
        start=function() active=true end},
    allOutputDevices=function() scans=scans+1 return devices end,
}
dofile("lib/iloud_reconnect.lua")
assert(active and not IloudReconnect.pollTimer and scans==1)
local check=timers[#timers]
devices={{name=function() return "iLoud Micro-Monitor" end}}
watch("dev#")
watch("dOut")
check:fire()
assert(scans==2 and IloudReconnect.pendingAction)
local action=IloudReconnect.pendingAction
devices={}
watch("dev#")
check:fire()
assert(not action.active and not IloudReconnect.pendingAction)
devices={{name=function() return "iLoud Micro-Monitor" end}}
watch("dev#")
check:fire()
-- 确认新接入后，1.5 秒到期时列表暂不可读，只安排一次补查。
local connected = devices
devices=nil
IloudReconnect.pendingAction:fire()
local retry = assert(IloudReconnect.pendingAction)
devices=connected
watch("dOut")
check:fire()
assert(IloudReconnect.pendingAction==retry and retry.delay==1.5)
retry:fire()
assert(task.args[1]=="--disconnect")
task.callback(0)
timers[#timers]:fire()
assert(task.args[1]=="--connect")
task.callback(0)
-- 已连接的音箱，列表或设备名暂不可读，恢复读取不能被当作再次接入。
local function audioChange(value)
    devices = value
    watch("dev#")
    check:fire()
end
audioChange(nil)
audioChange(connected)
assert(not IloudReconnect.pendingAction)
audioChange({{name=function() error("temporary") end}})
audioChange(connected)
assert(not IloudReconnect.pendingAction)
local function waitForAudio()
    audioChange({})
    audioChange(connected)
    audioChange({{name=function() return nil end}})
    IloudReconnect.pendingAction:fire()
    return assert(IloudReconnect.pendingAction)
end
waitForAudio():fire()
assert(not IloudReconnect.pendingAction, "音频列表长期不可读时不能反复轮询")
action=waitForAudio()
audioChange({})
assert(not action.active and not IloudReconnect.pendingAction)
action=waitForAudio()
IloudReconnect.powerWatcher.fire(power.systemWillSleep)
assert(not action.active and not IloudReconnect.pendingAction)
IloudReconnect.powerWatcher.fire(power.systemDidWake)
audioChange(connected)
assert(not IloudReconnect.pendingAction)
action=waitForAudio()
local previousWatch = watch
IloudReconnect.stopWatching()
assert(not action.active and not IloudReconnect.pendingAction)
previousWatch("dev#")
local before = scans
check.fn() -- 旧监听器和停止前已排队的回调
assert(not active and not check.active and scans==before)
print("core OK")

-- 网线插拔的多次系统事件只安排一次检查；异步读取期间离线不得打开蓝牙。
local wired, ssid, networkEvent, networkScans = false, nil, nil, 0
local store = {
    monitorKeys = function(self, keys, pattern)
        assert(pattern and #keys==2)
        return self
    end,
    setCallback = function(self, fn) networkEvent=fn return self end,
    start = function(self) return self end,
    stop = function() end,
}
hs.timer.doEvery=function(d,fn) return timer(d,fn):start() end
hs.wifi = {
    interfaceDetails=function() return {interface="en0"} end,
    currentNetwork=function() return ssid end,
    watcher={new=function(fn) return timer(0,fn) end},
}
hs.network = {
    configuration={open=function() return store end},
    interfaces=function() networkScans=networkScans+1 return {"en0","en1"} end,
    interfaceDetails=function()
        return {Link={Active=wired},IPv4={Addresses={"192.168.8.12"}}}
    end,
}
dofile("lib/bluetooth_auto_on.lua")
assert(BluetoothAutoOn.wiredStore==store and BluetoothAutoOn.wiredTimer.delay==300)
wired=true
networkEvent()
networkEvent()
BluetoothAutoOn.wiredDebounce:fire()
timers[#timers]:fire()
assert(task.args[1]=="--power")
wired=false
task.callback(0,"0")
assert(task.args[1]=="--power")
assert(networkScans==2, "启动与接入各枚举一次，延迟复核只查目标网卡")
ssid="TP-Link_1145"
BluetoothAutoOn.watcher:fire()
timers[#timers]:fire()
task.callback(0,"0")
assert(task.args[1]=="-p" and task.args[2]=="1")

-- 启动时网线在线，延迟到期前或 blueutil 返回前拔线，不能因两个 nil 相等误开蓝牙。
local function reloadNetwork()
    dofile("lib/bluetooth_auto_on.lua")
    local delay = timers[#timers]
    assert(delay.delay==3)
    return delay
end
local function disconnect()
    wired=false
    networkEvent()
    BluetoothAutoOn.wiredDebounce:fire()
end
local previous = task
ssid, wired = nil, true
local pending = reloadNetwork()
disconnect()
pending:fire()
assert(task==previous)
wired=true
reloadNetwork():fire()
previous=task
assert(previous.args[1]=="--power")
disconnect()
wired=true -- 再次插上，但新的网络通知尚未到达。
previous.callback(0,"0")
assert(task==previous)

-- 上次读取结果晚于 Wi-Fi 再次接入、模块重启或睡眠，只有当前请求可以继续。
ssid,wired="ResNet",false
reloadNetwork():fire()
previous=task
ssid=nil
BluetoothAutoOn.watcher.fn()
ssid="ResNet"
BluetoothAutoOn.watcher.fn()
pending=timers[#timers]
previous.callback(0,"0")
assert(task==previous)
pending:fire()
previous=task
local oldWatcher = BluetoothAutoOn.watcher
pending=reloadNetwork()
oldWatcher.fn()
previous.callback(0,"0")
assert(task==previous)
pending:fire()
previous=task
BluetoothAutoOn.powerWatcher.fire(power.systemWillSleep)
previous.callback(0,"0")
assert(task==previous)
BluetoothAutoOn.powerWatcher.fire(power.systemDidWake)
timers[#timers]:fire()
assert(task~=previous and task.args[1]=="--power")
task.callback(0,"0")
assert(task.args[1]=="-p")
previous=task
ssid=nil
BluetoothAutoOn.watcher.fn()
task.callback(1,"","Bluetooth API access denied")
assert(task==previous, "离开网络后迟到的错误不能再打开系统设置")
BluetoothAutoOn.stopWatching()
print("network OK")
