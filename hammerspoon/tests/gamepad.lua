-- 不运行真实蓝牙查询或 pm2，只回放 HID 事件及进程完成回调。
package.path = "./lib/?.lua;" .. package.path
local stream, exit, settle, delay, now = nil, nil, nil, nil, 0
local query, pm2, polls = nil, nil, 0
local function timer()
    return {start = function(self) return self end, stop = function() end,
        setNextTrigger = function(_, seconds) delay = seconds end}
end
hs = {
    fs = {attributes = function() return {} end},
    task = {new = function(_, done, cb) exit, stream = done, cb return timer() end},
    timer = {doEvery = timer, absoluteTime = function() return now end},
    caffeinate = {watcher = {new = timer}},
    json = {decode = function(data) return data end},
}
AutoPolicy = {async = {
    cancel = function() end,
    after = function(seconds, fn) assert(seconds == 0.5) settle = fn return timer() end,
    run = function(path, _, cb)
        if path == "/bin/sh" then pm2 = cb return end
        assert(path:match("/blueutil$"))
        polls, query = polls + 1, cb
    end,
}}
io.open = function() return nil end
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
