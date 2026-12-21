-- lua tests/notification_watch.lua。模拟通知中心，无实际剪贴板、文件写入和脚本执行。
package.path = "./lib/?.lua;" .. package.path
local output, timers, callback, log = {}, {}, nil, print
print = function(s) table.insert(output, s) end
local function nop() end
local function observer()
    return { start = nop, stop = nop, addWatcher = nop,
        callback = function(_, handler) callback = handler end }
end
local function element(attrs)
    return {attributeValue = function(_, k) return attrs[k] end, pid = function() return 11 end}
end
local window, field = 1, element({AXRole="AXTextField"})
local app = {
    focusedWindow = function() return {id = function() return window end} end,
    pid = function() return 11 end, bundleID = function() return "test" end,
}
local function after(delay, fn)
    local timer = { delay = delay, fn = fn, stop = function(self) self.stopped = true end }
    timers[#timers+1] = timer
    return timer
end
local function fire()
    for _, timer in ipairs(timers) do
        if not timer.stopped and timer.delay < 1 then
            timer:stop()
            timer.fn()
        end
    end
end
local shown
local clipboard, revision, sent, runs = "", 0, 0, 0
hs = {
    timer = {doAfter=after, secondsSinceEpoch=function() return 100 end},
    application = {frontmostApplication=function() return app end, watcher={new=observer},
        applicationsForBundleID=function() return {{pid=function() return 44 end, isRunning=function() return true end}} end},
    axuielement = {observer={new=observer}, applicationElement=function() return element({}) end,
        systemWideElement=function() return element({AXFocusedUIElement=field}) end},
    pasteboard = {changeCount=function() return revision end, getContents=function() return clipboard end,
        setContents=function(s) clipboard=s revision=revision+1 return true end},
    eventtap = {keyStroke=function(_, key, _, target)
        assert(key=="v" and target==app)
        sent=sent+1
    end},
    alert={show=function(text) shown = text end},
}
dofile("lib/auto_policy.lua")
AutoPolicy.async.run=function(_, _, cb) runs=runs+1 cb(0) end
NotificationWatchConfig={appNames={"QQ"},keywords={"签到"},command="mock",healthCheckInterval=0}
VerificationCodeConfig={appNames={"信息"},pasteDelay=0}
local saves = 0
package.loaded.state_file = {
    read = nop,
    write = function(_, data)
        assert(#data.seen > 0)
        saves = saves + 1
        if saves == 1 then return nil, "mock" end
        return true
    end,
}
dofile("lib/notification_watch.lua")
local id = 0
local function banner(text)
    id=id+1
    callback(nil, element({ AXDescription=text, AXSubrole="AXNotificationCenterBanner",
        AXIdentifier="id"..id }))
end
banner("信息，验证码 123456")
assert(clipboard=="123456" and shown=="✅ 123456")
window=2
fire()
assert(sent==0)
banner("信息, 验证码 345678")
field=element({AXRole="AXTextField"})
fire()
assert(sent==0)
banner("信息, 验证码 456789")
revision=revision+1
fire()
assert(sent==0)
banner("信息, 验证码 567890")
banner("信息, 验证码 678901")
fire()
assert(sent==1 and clipboard=="678901")
field=element({AXRole="AXTextField",AXSubrole="AXSecureTextField"})
banner("信息, 验证码 789012")
fire()
assert(sent==1)
banner("QQ音乐, 签到")
banner("其他, QQ, 签到")
assert(runs==0)
banner("QQ，签到")
assert(runs==1)
field=element({AXRole="AXTextField"})
banner("信息, 验证码 890123")
for _, timer in ipairs(timers) do
    if timer.delay == 2 and not timer.stopped then timer.fn() end
end
assert(saves == 1)
NotificationWatch.stop()
assert(saves == 2, "写入失败后停止监听时重试")
fire()
assert(sent==1)
assert(not table.concat(output):match("%d%d%d%d") and not table.concat(output):find("QQ音乐"))
log("notification_watch OK")
