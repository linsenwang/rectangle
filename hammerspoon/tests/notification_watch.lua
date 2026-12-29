-- lua tests/notification_watch.lua。模拟通知中心，无实际剪贴板、文件写入和脚本执行。
package.path = "./lib/?.lua;" .. package.path
local output, timers, callback, log = {}, {}, nil, print
print = function(s) table.insert(output, s) end
local function nop() end
local function observer()
    return { start = nop, stop = nop, addWatcher = nop,
        callback = function(_, handler) callback = handler end }
end
local function element(attrs, reads)
    return {attributeValue = function(_, k)
        if reads then reads[k] = (reads[k] or 0) + 1 end
        return attrs[k]
    end, pid = function() return 11 end}
end
local window, field = 1, element({AXRole="AXTextField"})
local bundleID = "com.apple.Safari"
local app = {
    focusedWindow = function() return {id = function() return window end} end,
    pid = function() return 11 end, bundleID = function() return bundleID end,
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
local windows, scans = {}, {}
hs = {
    timer = {doAfter=after, secondsSinceEpoch=function() return 100 end},
    application = {frontmostApplication=function() return app end, watcher={new=observer},
        applicationsForBundleID=function() return {{pid=function() return 44 end, isRunning=function() return true end}} end},
    axuielement = {observer={new=observer}, applicationElement=function() return element({AXWindows=windows}, scans) end,
        systemWideElement=function() return element({AXFocusedUIElement=field}) end},
    hash = {md5 = function(s)
        assert(s == "QQ，提醒 签到 测试")
        return "mockDigest"
    end},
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
local unrelated = {}
callback(nil, element({AXDescription="QQ音乐, 签到", AXIdentifier="music",
    AXSubrole="AXNotificationCenterBanner"}, unrelated))
assert(unrelated.AXDescription==1 and not unrelated.AXTitle and not unrelated.AXValue)
banner("其他, QQ, 签到")
assert(runs==0)
banner("QQ，签到")
assert(runs==1)
NotificationWatchConfig.cooldown = 0
local fallback = {}
local noID = element({AXDescription="QQ，提醒", AXTitle="签到", AXValue="测试",
    AXSubrole="AXNotificationCenterBanner"}, fallback)
callback(nil, noID)
assert(fallback.AXDescription==1 and fallback.AXTitle==1 and fallback.AXValue==1)
assert(runs==2)
callback(nil, noID)
assert(runs==2, "无标识通知仍按文本去重")

local targeted, root = {}, element({})
windows[1] = element({AXDescription="QQ，消息", AXValue="签到", AXIdentifier="grouped",
    AXSubrole="AXNotificationCenterBanner"}, targeted)
local before = scans.AXWindows
callback(nil, root, "AXWindowCreated")
for _ = 1, 19 do callback(nil, root, "AXCreated") end
fire()
assert(scans.AXWindows == before+1 and runs==3, "同批创建事件只补扫一次")
assert(targeted.AXDescription==1 and targeted.AXTitle==1 and targeted.AXValue==1)
callback(nil, windows[1], "AXTitleChanged")
assert(targeted.AXDescription==1 and runs==3, "已处理标识跳过文本读取")

field=element({AXRole="AXTextField"})
local safari = "com.apple.Safari"
local allowSafari = {[safari]=true}
local sequence = 100000
local function verifyPaste(allowlist, expected, beforePaste)
    local previous = sent
    sequence = sequence + 1
    VerificationCodeConfig.pasteAllowlist = allowlist
    banner("信息, 验证码 "..sequence)
    assert(clipboard==tostring(sequence) and shown=="✅ "..sequence, "白名单只影响自动粘贴")
    if beforePaste then beforePaste() end
    fire()
    assert(sent==previous+(expected and 1 or 0), "粘贴白名单判断错误")
end
verifyPaste(allowSafari, true)
verifyPaste({}, false)
verifyPaste({["com.apple.safari"]=true}, false)
verifyPaste({["com.apple"]=true}, false)
verifyPaste(safari, false)
verifyPaste(false, false)
verifyPaste({safari}, false)
verifyPaste({[safari]="true"}, false)
verifyPaste({[safari]=true, "another"}, false)
bundleID = nil
verifyPaste(allowSafari, false)
bundleID = "org.hammerspoon.Hammerspoon"
verifyPaste(nil, false)
bundleID = "com.apple.loginwindow"
verifyPaste({[bundleID]=true}, false)
bundleID = safari
verifyPaste(allowSafari, false, function() VerificationCodeConfig.pasteAllowlist = {} end)
verifyPaste(allowSafari, false, function()
    VerificationCodeConfig = {appNames={"信息"}, pasteDelay=0, pasteAllowlist={}}
end)
verifyPaste(allowSafari, false, function() VerificationCodeConfig.autoPaste = false end)
VerificationCodeConfig.autoPaste = true
verifyPaste({[safari]=true, ["com.apple.Notes"]=true}, false, function() bundleID = "com.apple.Notes" end)
bundleID = safari
verifyPaste(nil, true)
local beforeStop = sent
banner("信息, 验证码 890123")
for _, timer in ipairs(timers) do
    if timer.delay == 2 and not timer.stopped then timer.fn() end
end
assert(saves == 1)
callback(nil, root, "AXCreated")
NotificationWatch.stop()
assert(saves == 2, "写入失败后停止监听时重试")
fire()
assert(scans.AXWindows == before+1, "停止监听时取消待执行的补扫")
assert(sent==beforeStop)
assert(not table.concat(output):match("%d%d%d%d") and not table.concat(output):find("QQ音乐"))
log("notification_watch OK")
