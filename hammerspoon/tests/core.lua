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
IloudReconnect.pendingAction:fire()
assert(task.args[1]=="--disconnect")
task.callback(0)
timers[#timers]:fire()
assert(task.args[1]=="--connect")
task.callback(0)
IloudReconnect.stopWatching()
assert(not active)
print("core OK")

-- 网线插拔的多次系统事件只安排一次检查；异步读取期间离线不得打开蓝牙。
local wired, ssid, networkEvent = false, nil, nil
local store = {
    monitorKeys = function(self, keys, pattern)
        assert(pattern and #keys==2)
        return self
    end,
    setCallback = function(self, fn) networkEvent=fn return self end,
    start = function(self) return self end,
}
hs.timer.doEvery=function(d,fn) return timer(d,fn):start() end
hs.wifi = {
    interfaceDetails=function() return {interface="en0"} end,
    currentNetwork=function() return ssid end,
    watcher={new=function(fn) return timer(0,fn) end},
}
hs.network = {
    configuration={open=function() return store end},
    interfaces=function() return {"en0","en1"} end,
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
ssid="TP-Link_1145"
BluetoothAutoOn.watcher:fire()
timers[#timers]:fire()
task.callback(0,"0")
assert(task.args[1]=="-p" and task.args[2]=="1")
print("network OK")
