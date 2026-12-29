-- 只模拟目录和模块加载表，验证启动补查与手动全量预检相互独立。
package.path = "./lib/?.lua;" .. package.path
hs = {configdir = "/test", fs = {dir = function()
    local files, index = {"running.lua", "unused.lua", "broken.lua", "other.py"}, 0
    return function() index = index + 1 return files[index] end
end}}
local preflight = require("preflight")
package.loaded.running = true
local original, reads = loadfile, {}
loadfile = function(path, mode)
    assert(mode == "t")
    reads[#reads + 1] = path
    if path:match("broken") then return nil, path .. ":1: invalid" end
    return function() error("不能执行脚本") end
end
local issues = preflight.checkUnloaded()
assert(#issues == 1 and issues[1] == "lib/broken.lua:1: invalid")
assert(table.concat(reads, ",") == "/test/lib/broken.lua,/test/lib/unused.lua")
reads = {}
issues = preflight.check()
assert(#issues == 1 and #reads == 4 and reads[1] == "/test/init.lua" and reads[3] == "/test/lib/running.lua")
loadfile = original

-- 默认浅色不会触发 shell，切换深色后立即更新。
local style, changed
hs.host = {interfaceStyle = function() return style end}
hs.alert = {defaultStyle = {}}
hs.distributednotifications = {new = function(fn)
    changed = fn
    return {start = function() end}
end}
local alerts = require("alert")
assert(alerts.appearance() == "light")
style = "Dark"
changed()
assert(alerts.appearance() == "dark")

-- 电池与 Night Shift 同时请求时，共享 ioreg，回调中使用最新屏幕状态。
local now, name, launches, done = 10, "内建显示器", 0, nil
hs.timer = {secondsSinceEpoch = function() return now end}
hs.screen = {allScreens = function() return {{name = function() return name end}} end}
require("auto_policy")
AutoPolicy.async.run = function(path, args, cb, timeout)
    assert(path == "/usr/sbin/ioreg" and timeout > 0)
    launches, done = launches + 1, cb
end
local results = {}
local function save(s) results[#results + 1] = s end
AutoPolicy.snapshotAsync(save)
assert(not results[1].external and launches == 0)
name = "External Monitor"
AutoPolicy.snapshotAsync(save)
AutoPolicy.snapshotAsync(save)
assert(launches == 1 and #results == 1)
done(0, '"AppleClamshellState" = Yes')
assert(#results == 3 and results[2].lidClosed and results[3].external)
AutoPolicy.snapshotAsync(save)
assert(launches == 1 and results[4].lidClosed and AutoPolicy.snapshot().lidClosed)
now = now + 2
AutoPolicy.snapshotAsync(save)
name = "内建显示器"
done(0, '"AppleClamshellState" = No')
assert(launches == 2 and not results[5].external and not results[5].lidClosed)
name = "External Monitor"
AutoPolicy.snapshotAsync(save)
assert(launches == 2 and not results[6].lidClosed)
now = now + 2
AutoPolicy.snapshotAsync(save)
done(-1, "")
assert(#results == 7 and not results[7].lidClosed)
print("startup OK")
