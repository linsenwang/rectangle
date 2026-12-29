-- 用实际埋点和模拟的 Hammerspoon 对象验证统计，不读取桌面或启动进程。
package.path = "./lib/?.lua;" .. package.path
local now, tasks, behavior = 0, {}, "ok"
local function timer(_, fn)
    return {fire=fn, stop=function(self) self.stopped=true end}
end
local function task(_, done)
    if behavior == "create" then error("private-create") end
    local t = {done=done, terminate=function(self) self.terminated=true end}
    function t:start()
        if behavior == "start" then error("private-start") end
        if behavior == "fail" then return false end
        tasks[#tasks+1] = self
        return true
    end
    return t
end
local focus, fault = {}, {message="private-window"}
hs = {
    timer={absoluteTime=function() return now*1000000 end, secondsSinceEpoch=function() return now/1000 end,
        doAfter=timer, doEvery=timer},
    task={new=task},
    screen={allScreens=function() return {{name=function() return "External" end}} end},
    window={
        focusedWindow=function() return focus end,
        allWindows=function() now=now+30 return {focus} end,
        orderedWindows=function() error(fault) end,
        get=function(...) return ... end,
    },
    keycodes={map=setmetatable({}, {__index=function(_, key) return key end})},
    hotkey={bind=function(_, _, press, release) return {press=press, release=release} end},
    fs={volume={
        allVolumes=function() return {mock={NSURLVolumeUUIDStringKey="ABC", NSURLVolumeIsInternalKey=false}} end,
        new=function() return {start=function(self) return self end} end,
    }},
    alert={show=function() end},
}
PerformanceConfig = {enabled=true, slowWindowMs=30}
local perf = require("performance")
local function row(kind, name)
    for _, item in ipairs(perf.snapshot()) do
        if item.kind == kind and item.name == name then return item end
    end
    error("缺少统计 " .. kind .. " " .. name)
end

-- 四个闭包各自绑定原函数，保留 nil、多返回值和错误对象。重复 require 不重复计数。
local originalAllWindows = hs.window.allWindows
require("performance_hooks")
require("performance_hooks")
local values = table.pack(hs.window.get("private-title", nil, false, nil))
assert(values.n == 4 and values[1] == "private-title" and values[3] == false)
assert(row("window", "get").count == 1 and hs.window.focusedWindow() == focus)
assert(row("window", "focusedWindow").failures == 0)

mash, mashShift = {"ctrl","alt"}, {"ctrl","alt","shift"}
EdgeDockConfig = {maxSlots=7}
KeyboardLockConfig = {toggleMods={"ctrl"}, toggleKey="l"}
local keys = require("shortcuts")
local binding = keys.bind("left", function()
    assert(keys.inCallback and hs.window.allWindows()[1] == focus)
end, function()
    assert(keys.inCallback)
    hs.window.orderedWindows()
end)
binding.press()
local ok, err = pcall(binding.release)
assert(not ok and err == fault and not keys.inCallback)
assert(row("window", "allWindows").slow == 1 and row("window", "orderedWindows").failures == 1)
local shortcut = row("shortcut", "left")
assert(shortcut.count == 2 and shortcut.failures == 1 and shortcut.totalMs == 30)

-- 模块内发起的调用按模块和工具归类，完成后计时，超时后的迟到退出不重复计数。
require("auto_policy")
local snapshot
AutoPolicy.snapshotAsync(function(s) snapshot=s end)
assert(row("task", "auto_policy · ioreg").running == 1)
now = now + 4
tasks[1].done(0, '"AppleClamshellState" = Yes')
assert(snapshot.lidClosed and row("task", "auto_policy · ioreg").lastMs == 4)

local watchdog, calls = nil, 0
hs.timer.doAfter = function(...) watchdog=timer(...) return watchdog end
local function failed(code) assert(code == -1) calls=calls+1 end
for _, mode in ipairs({"create", "start", "fail", "ok"}) do
    behavior = mode
    AutoPolicy.async.run("/private/bin/tool", {"private-argument"}, failed, 1)
end
assert(row("task", "async · tool").running == 1)
now = now + 1000
watchdog.fire()
assert(tasks[2].terminated)
tasks[2].done(0, "private-output")
local worker = row("task", "async · tool")
assert(worker.count == 4 and worker.failures == 4 and worker.running == 0 and calls == 4)

-- 归档和普通同步独立统计，重复触发不会重复启动，失败不残留运行状态。
CONFIG_PATH = "/private/"
CapsWriterConfig = {clientPython="/private/python", clientWorkDir="/private/client"}
ExternalSyncConfig = {enabled=true, intervalSeconds=3600, jobs={
    {name="private-sync", mode="rsync", source="/private/source", targets={{uuid="ABC",folder="private-a"}}},
    {name="private-archive", kind="capswriter", mode="rsync", targets={{uuid="ABC",folder="private-b"}}},
}}
local sync = require("external_sync")
for _, mode in ipairs({"create", "start", "ok"}) do
    behavior = mode
    sync.run()
end
sync.run()
assert(#tasks == 4 and row("task", "external_sync · archive").running == 1)
tasks[3].done(0, "private-output")
tasks[4].done(1, "", "private-error")
local ordinary = row("task", "external_sync · rsync")
local archive = row("task", "external_sync · archive")
assert(ordinary.count == 3 and ordinary.failures == 2 and ordinary.running == 0)
assert(archive.count == 3 and archive.failures == 3 and archive.running == 0 and not next(sync.running))
for _, item in ipairs(perf.snapshot()) do
    assert(not item.name:find("private"))
end

-- 暂停采集时既有包装仍能执行，恢复后重用原绑定。
perf.setEnabled(false)
assert(hs.window.allWindows == originalAllWindows)
perf.reset()
binding.press()
sync.run()
tasks[3].done(0, "late")
assert(sync.running["ABC/private-a"], "旧任务不能清除新一轮状态")
for i=5,6 do tasks[i].done(0, "") end
assert(#perf.snapshot() == 0 and not next(sync.running))
perf.setEnabled(true)
assert(hs.window.allWindows ~= originalAllWindows)
binding.press()
assert(row("window", "allWindows").count == 1 and row("shortcut", "left").count == 1)
print("performance integration OK")
