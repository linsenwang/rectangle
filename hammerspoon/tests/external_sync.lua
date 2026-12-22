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
