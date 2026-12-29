-- 同一个源目录可独立发往多块盘，重复挂载不重入，移动不允许多目标。
package.path = "lib/?.lua;" .. package.path
local volumes, calls, event, tick, delayed = {}, {}
local function mount(uuid)
    return {NSURLVolumeUUIDStringKey = uuid, NSURLVolumeIsInternalKey = false}
end
hs = {
    alert = {show = function() end},
    fs = {volume = {
        didMount = 0, didRename = 3, didUnmount = 2,
        allVolumes = function() return volumes end,
        new = function(fn)
            event = fn
            return { start = function(self) return self end }
        end,
    }},
    timer = {
        -- 最坏情况下 stop 时旧回调已经排队，再次调用 delayed 也不应重复执行。
        doAfter = function(_, fn) delayed = fn; return {stop = fn} end,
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
local feedback, logs = require("feedback"), {}
local logger = feedback.logger
feedback.logger = function()
    return function(fmt, ...) logs[#logs+1] = string.format(fmt, ...) end
end
local sync = require("external_sync")
feedback.logger = logger
volumes["/Volumes/同名盘"] = mount("CCC")
delayed()
assert(#calls == 0)
volumes["/Volumes/改名后"] = mount("aaa")
event(0)
delayed()
assert(#calls == 2 and calls[1].args[3] == "/课程 资料" and calls[2].args[5] == "24")
assert(calls[1].args[8] == "--mount" and calls[1].args[9] == "/Volumes/改名后")
assert(#calls[2].args == 9 and calls[2].args[8] == "--folder", "听写归档不接收复制脚本的新参数")
volumes["/Volumes/另一块"] = mount("BBB")
tick()
assert(#calls == 3 and calls[3].args[7] == "课程 2")
assert(calls[3].args[9] == "/Volumes/另一块")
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

-- 以下每个批次单独计数，迟到的回调不得发起新任务。
local function finishBatch(count, code)
    assert(#calls == count, string.format("预期 %d 个任务，实际 %d", count, #calls))
    for _, call in ipairs(calls) do call.done(code or 0, "完成") end
    assert(not next(sync.running))
    calls = {}
end
for i = 11, 13 do calls[i].done(0, "完成") end
calls = {}
local a, b = "/Volumes/改名后", "/Volumes/另一块"
event(0, {path=a})
local stale = delayed
event(0, {path=b})
local latest = sync.delay
stale()
assert(#calls == 0 and sync.delay == latest)
delayed()
finishBatch(3)
delayed()
finishBatch(0)

-- 脚本按 UUID 定位卷。克隆盘与原盘同时在线时，不能凭挂载点的枚举顺序决定写到哪一块。
do
    local original, clone = volumes, "/Volumes/副本"
    for _, order in ipairs({{a, clone, b}, {clone, a, b}}) do
        volumes = setmetatable({[a]=mount("AAA"), [clone]=mount("aaa"), [b]=mount("BBB")}, {
            __pairs = function(t)
                local i = 0
                return function()
                    i = i + 1
                    local path = order[i]
                    if path then return path, t[path] end
                end
            end,
        })
        logs = {}
        event(0, {path=clone})
        local staleMount = delayed
        event(0, {path=clone})
        staleMount()
        assert(#logs == 0 and #calls == 0, "过时挂载回调不应触发复查")
        delayed()
        finishBatch(0)
        assert(table.concat(logs, "\n"):match("任务 3 的目标 1[^\n]*UUID[^\n]*多个挂载点"), "移动归档须记录跳过原因")
        event(0, {path=a})
        event(0, {path=b})
        delayed()
        assert(calls[1].args[5] == "BBB", "没有冲突的卷应照常同步")
        finishBatch(1)
        tick()
        assert(calls[1].args[5] == "BBB")
        finishBatch(1)
    end
    volumes = original
    -- 即使副本只读，交给后台的 UUID 依然不能唯一定位原盘。
    volumes[clone] = mount("AAA")
    volumes[clone].NSURLVolumeIsReadOnlyKey = true
    event(0, {path=a})
    delayed()
    finishBatch(0)
    volumes[clone] = nil
    event(2, {path=clone})
    event(0, {path=a})
    event(0, {path=a})
    delayed()
    assert(calls[2].args[3] == "move", "UUID 恢复唯一后重新检查归档")
    finishBatch(2)

    -- 缺失旧路径的改名事件不应把原盘已成功的记录转移到同 UUID 的副本。
    event(0, {path=a})
    sync.run()
    finishBatch(3)
    volumes[clone] = mount("AAA")
    event(3, {path=clone})
    volumes[clone] = nil
    event(2, {path=clone})
    event(0, {path=a})
    delayed()
    finishBatch(0)
end

-- 挂载后很快改名或弹出，过时路径不应引发其他卷重复校验。
local old, renamed = "/Volumes/旧名", "/Volumes/新名"
volumes[old] = mount("ZZZ")
event(0, {path=old})
volumes[old], volumes[renamed] = nil, mount("ZZZ")
event(3, {path=renamed})
delayed()
finishBatch(0)
event(0, {path=renamed})
volumes[renamed] = nil
event(2, {path=renamed})
delayed()
finishBatch(0)
for _, info in ipairs({{path=renamed}, {path=renamed, oldPath=old}}) do
    event(0, {path=old})
    event(3, info)
    event(2, {path=renamed})
    delayed()
    finishBatch(0)
end

-- 部分挂载点丢失改名通知。刚出现的 A 仍要运行，之前就连接的 C 不应被连带触发。
targets[3] = {uuid="CCC", folder="原有盘"}
volumes[a] = nil
sync.run()
finishBatch(2)
volumes[a] = mount("AAA")
event(0, {path=a})
event(0, {path=b})
volumes[renamed], volumes[a] = volumes[a], nil
delayed()
assert(calls[1].args[5] == "AAA" and calls[2].args[5] == "BBB" and calls[3].args[3] == "move")
finishBatch(3)
volumes[a], volumes[renamed] = volumes[renamed], nil
targets[3] = nil

-- 定期或手动全检与挂载后延迟冲突时，跳过本批次内已成功的任务。
event(0, {path=a})
tick()
finishBatch(3)
delayed()
finishBatch(0)
volumes[b] = nil
event(0, {path=b})
sync.run()
finishBatch(2)
volumes[b] = mount("BBB")
delayed()
assert(calls[1].args[7] == "课程 2", "手动查询时尚未可见的卷仍需补查")
finishBatch(1)

-- 后续卷的事件只延长等待时间，不清掉同批次已有或在途的成功记录。
for _, during in ipairs({false, true}) do
    volumes[b] = nil
    event(0, {path=a})
    if during then tick() else sync.run() end
    if not during then finishBatch(2) end
    volumes[b] = mount("BBB")
    event(0, {path=b})
    if during then finishBatch(2) end
    delayed()
    assert(#calls == 1 and calls[1].args[5] == "BBB", "另一块盘接入不能重复启动归档")
    finishBatch(1)
end

-- 重复挂载通知及改名仍属于同一次接入；只有真正弹出重挂才需要重新检查。
event(0, {path=a})
sync.run()
finishBatch(3)
event(0, {path=a})
volumes[renamed], volumes[a] = volumes[a], nil
event(3, {path=renamed, oldPath=a})
delayed()
finishBatch(0)
volumes[a], volumes[renamed] = volumes[renamed], nil
for _, late in ipairs({false, true}) do
    event(0, {path=a})
    event(0, {path=b})
    sync.run()
    if not late then finishBatch(3) end
    volumes[a] = nil
    event(2, {path=a})
    volumes[a] = mount("AAA")
    event(0, {path=a})
    if late then finishBatch(3) end
    delayed()
    assert(#calls == 2 and calls[1].args[5] == "AAA" and calls[2].args[3] == "move")
    finishBatch(2)
end

-- 改名没有带原路径时按 UUID 衔接。随后拔出重挂仍只重做 A，未弹出的 B 不受影响。
event(0, {path=a})
event(0, {path=b})
sync.run()
volumes[renamed], volumes[a] = volumes[a], nil
event(3, {path=renamed})
volumes[renamed] = nil
event(2, {path=renamed})
volumes[renamed] = mount("AAA")
event(0, {path=renamed})
finishBatch(3)
delayed()
assert(calls[1].args[5] == "AAA" and calls[2].args[3] == "move")
finishBatch(2)
volumes[a], volumes[renamed] = volumes[renamed], nil

-- 逐项跳过无效配置。同一卷大小写与等价目录只做去重，不改实际传参。
local active = {uuid="aaa", folder="课程/./资料/"}
local function copy(list)
    return {name="资料", source="/示例", mode="rsync", targets=list}
end
local function move(hours, list)
    return {name="归档", kind="capswriter", mode="move", keepHours=hours, targets=list or {active}}
end
ExternalSyncConfig.jobs = {
    false, {}, copy({false, {uuid=1}, {uuid="AAA"}, {folder="缺卷"}}),
    move(-1), move(math.huge), move(0/0), move("坏数据"), move(8, {[1]=active, [3]=active}),
    copy({active, {uuid="AAA", folder="课程/资料"}}),
}
sync.run()
assert(calls[1].args[3] == "/示例")
assert(calls[1].args[5] == "aaa" and calls[1].args[7] == "课程/./资料/")
finishBatch(1)
ExternalSyncConfig.jobs = {move(0)}
sync.run()
assert(calls[1].args[5] == "0")
finishBatch(1)

-- 失败的手动任务仍允许本批次补查。只读或内部盘不会被选中。
event(0, {path=a})
sync.run()
finishBatch(1, 1)
delayed()
finishBatch(1)
volumes[a].NSURLVolumeIsReadOnlyKey = true
sync.run()
volumes[a].NSURLVolumeIsReadOnlyKey = false
volumes[a].NSURLVolumeIsInternalKey = true
sync.run()
finishBatch(0)
volumes[a].NSURLVolumeIsInternalKey = false

-- 只撤销被弹出的挂载点，保留同批次其它盘。路径全部无法对应时沿用 UUID 全检。
volumes[renamed] = mount("ZZZ")
event(0, {path=renamed})
event(0, {path=a})
volumes[renamed] = nil
event(2, {path=renamed})
delayed()
finishBatch(1)
event(0, {path="/Volumes/无法对应"})
delayed()
finishBatch(1)

-- 系统切换期间卷查询暂时失败时跳过本轮，不影响下次定时检查。
local enumerate = hs.fs.volume.allVolumes
hs.fs.volume.allVolumes = function() error("mock volume unavailable") end
tick()
finishBatch(0)
hs.fs.volume.allVolumes = enumerate
tick()
finishBatch(1)
print("external_sync OK")
