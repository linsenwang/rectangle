-- 同一个源目录可独立发往多块盘，重复挂载不重入，移动不允许多目标。
package.path = "lib/?.lua;" .. package.path
local volumes, calls, event, tick, delayed = {}, {}
local function mount(uuid)
    return {NSURLVolumeUUIDStringKey = uuid, NSURLVolumeIsInternalKey = false}
end
hs = {
    fs = {volume = {
        didMount = 0, didRename = 3,
        allVolumes = function() return volumes end,
        new = function(fn)
            event = fn
            return { start = function(self) return self end }
        end,
    }},
    timer = {
        doAfter = function(_, fn) delayed = fn; return {stop = function() end} end,
        doEvery = function(_, fn) tick = fn end,
    },
    task = {new = function(_, fn, args)
        return { start = function()
            table.insert(calls, {done = fn, args = args})
            return true
        end }
    end},
}
CONFIG_PATH = "/tmp/"
CapsWriterConfig = { clientPython = "/python", clientWorkDir = "/client" }
local targets = {{uuid = "AAA", folder = "课程 1"}, {uuid = "BBB", folder = "课程 2"}}
ExternalSyncConfig = {enabled = true, intervalSeconds = 3600, jobs = {
    {name = "课件", mode = "rsync", source = "/课程 资料", targets = targets},
    {name = "禁止一对多移动", kind = "capswriter", mode = "move", keepHours = 24, targets = targets},
    {name = "听写", kind = "capswriter", mode = "move", keepHours = 24, targets = {{uuid = "AAA", folder = "录音"}}},
}}
local sync = require("external_sync")
volumes["/Volumes/同名盘"] = mount("CCC")
delayed()
assert(#calls == 0)
volumes["/Volumes/改名后"] = mount("aaa")
event(0)
delayed()
assert(#calls == 2 and calls[1].args[3] == "/课程 资料" and calls[2].args[5] == "24")
volumes["/Volumes/另一块"] = mount("BBB")
tick()
assert(#calls == 3 and calls[3].args[7] == "课程 2")
calls[1].done(0, "完成")
volumes["/Volumes/改名后"] = nil
tick()
assert(#calls == 3 and not sync.running["AAA/课程 1"])

-- 上一次同步已经结束时，挂载无关盘仍不应重复校验其余盘。
calls[2].done(0, "完成")
calls[3].done(0, "完成")
volumes["/Volumes/改名后"] = mount("AAA")
event(0, {path = "/Volumes/同名盘"})
delayed()
assert(#calls == 3)

-- 单盘改名只检查该盘，三秒内挂载多个卷时每个目标各检查一次。
event(3, {path = "/Volumes/另一块"})
delayed()
assert(#calls == 4 and calls[4].args[7] == "课程 2")
calls[4].done(0, "完成")
event(0, {path = "/Volumes/改名后"})
event(0, {path = "/Volumes/另一块"})
delayed()
assert(#calls == 7)
for i = 5, 7 do calls[i].done(0, "完成") end

-- 缺失路径时回退到全检，后来的单盘事件不能覆盖它。
event(0)
event(0, {path = "/Volumes/同名盘"})
delayed()
assert(#calls == 10)
for i = 8, 10 do calls[i].done(0, "完成") end
sync.run()
assert(#calls == 13)
