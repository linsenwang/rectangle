-- lua tests/notification_watch.lua。模拟通知中心，无实际剪贴板、文件写入和脚本执行。
package.path = "./lib/?.lua;" .. package.path
local output, timers, callback, log = {}, {}, nil, print
print = function(s) table.insert(output, s) end
local function nop() end
local appCallback, failedRegistration, invalidObserver
local function observer()
    return { start = function(self) return self end, stop = nop,
        isRunning = function()
            if invalidObserver then error("observer invalid") end
            return true
        end,
        addWatcher = function(self)
            if failedRegistration then error("mock registration failed") end
            return self
        end,
        callback = function(_, handler) callback = handler end }
end
local function watchApps(handler)
    appCallback = handler
    return {start=nop, stop=nop}
end
local focusedPID = 11
local function element(attrs, reads)
    return {attributeValue = function(_, k)
        if reads then reads[k] = (reads[k] or 0) + 1 end
        return attrs[k]
    end, pid = function() return focusedPID end}
end
local window, field = 1, element({AXRole="AXTextField"})
local bundleID = "com.apple.Safari"
local app = {
    focusedWindow = function() return {id = function() return window end} end,
    pid = function() return focusedPID end, bundleID = function() return bundleID end,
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
local lookups, appElements, hashes = 0, 0, 0
local center = {pid=function() return 44 end, isRunning=function() return true end,
    bundleID=function() return "com.apple.notificationcenterui" end}
hs = {
    timer = {doAfter=after, doEvery=after, secondsSinceEpoch=function() return 100 end},
    application = {frontmostApplication=function() return app end,
        watcher={new=watchApps, launched=1, terminated=2},
        applicationsForBundleID=function() lookups=lookups+1 return {center} end},
    axuielement = {observer={new=observer}, applicationElement=function()
        appElements=appElements+1
        return element({AXWindows=windows}, scans)
    end,
        systemWideElement=function() return element({AXFocusedUIElement=field}) end},
    hash = {MD5 = function(s)
        hashes=hashes+1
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
local saves, restored, saved = 0
package.loaded.state_file = {
    read = function() return restored end,
    write = function(_, data)
        assert(#data.seen > 0)
        saves = saves + 1
        if saves == 1 then return nil, "mock" end
        saved = {table.unpack(data.seen)}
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
local noIDReads = {}
local noIDUnrelated = element({AXDescription="QQ音乐, 签到", AXSubrole="AXNotificationCenterBanner"}, noIDReads)
for _=1,1000 do callback(nil, noIDUnrelated, "AXValueChanged") end
assert(noIDReads.AXDescription==1000 and not noIDReads.AXTitle and not noIDReads.AXValue and hashes==0,
    "无标识的无关通知也不读取额外正文或计算哈希")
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
focusedPID=nil
verifyPaste(allowSafari, false)
focusedPID=11
local editable = {AXRole="AXTextField"}
field = element(editable)
verifyPaste(allowSafari, false, function() editable.AXEnabled=false end)
editable.AXEnabled=true
verifyPaste(allowSafari, false, function() editable.AXSubrole="AXSecureTextField" end)
editable.AXSubrole=nil
local count, contents = hs.pasteboard.changeCount, hs.pasteboard.getContents
hs.pasteboard.changeCount = nop
verifyPaste(allowSafari, false)
hs.pasteboard.changeCount = count
verifyPaste(allowSafari, false, function() hs.pasteboard.getContents=error end)
hs.pasteboard.getContents = contents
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
local queuedPaste = timers[#timers]
for _, timer in ipairs(timers) do
    if timer.delay == 2 and not timer.stopped then timer.fn() end
end
assert(saves == 1)
callback(nil, root, "AXCreated")
local queuedScan = timers[#timers]
NotificationWatch.stop()
assert(saves == 2, "写入失败后停止监听时重试")
assert(queuedPaste.stopped and queuedScan.stopped)
queuedPaste.fn()
queuedScan.fn()
fire()
assert(scans.AXWindows == before+1, "停止监听时取消待执行的补扫")
assert(sent==beforeStop)
local oldCallback, oldAppCallback = callback, appCallback
local oldRuns, timerCount = runs, #timers
local function staleEvents()
    oldCallback(nil, element({AXIdentifier="stale", AXDescription="QQ, 签到",
        AXSubrole="AXNotificationCenterBanner"}), "AXCreated")
    oldCallback(nil, root, "AXCreated")
    oldAppCallback("Notification Center", hs.application.watcher.launched, center)
    assert(runs==oldRuns and #timers==timerCount, "已停止的观察者不得处理排队事件")
end
staleEvents()

local subrole = "AXNotificationCenterBanner"
local attrs = {AXSubrole=subrole, AXIdentifier="pending"}
local pending = element(attrs)
windows[1] = nil
NotificationWatch.start()
staleEvents()
callback(nil, pending, "AXCreated")
attrs.AXDescription = "QQ, 签到"
callback(nil, pending, "AXTitleChanged")
callback(nil, pending, "AXValueChanged")
assert(runs==oldRuns+1, "横幅创建时缺少来源，等 AXDescription 就绪后应处理一次")
local body = {AXSubrole=subrole, AXIdentifier="late-body", AXDescription="信息"}
local staged = element(body)
local lastRevision = revision
callback(nil, staged, "AXCreated")
body.AXTitle="发件人"
callback(nil, staged, "AXTitleChanged")
windows[1] = staged
callback(nil, root, "AXWindowCreated")
fire()
assert(revision==lastRevision, "只有来源和标题时应等待正文")
body.AXValue="验证码 234567"
callback(nil, staged, "AXValueChanged")
callback(nil, staged, "AXLayoutChanged")
assert(revision==lastRevision+1 and clipboard=="234567", "正文就绪后处理一次")
local delayedKeyword = {AXSubrole=subrole, AXIdentifier="late-keyword", AXDescription="QQ，  "}
local keywordBanner = element(delayedKeyword)
callback(nil, keywordBanner, "AXCreated")
delayedKeyword.AXTitle = "签到"
callback(nil, keywordBanner, "AXTitleChanged")
callback(nil, keywordBanner, "AXValueChanged")
assert(runs==oldRuns+2, "来源后的分隔符和空格不算正文，标题独立命中时仍即时触发")
oldRuns = runs
local completedReads = {}
local completed = element({AXSubrole=subrole, AXIdentifier="complete", AXDescription="QQ",
    AXValue="普通消息"}, completedReads)
callback(nil, completed, "AXCreated")
callback(nil, completed, "AXLayoutChanged")
assert(completedReads.AXDescription==1, "正文已到且未命中时也应去重")
NotificationWatch.stop()

-- 超长历史记录从最早的一端淘汰，持久化仍是按处理顺序排列的数组。
restored = {seen={}}
for i = 1, 203 do restored.seen[i] = "history"..i end
windows[1] = element({AXSubrole=subrole, AXIdentifier="seed", AXDescription="QQ, 签到"})
lookups, appElements, timerCount = 0, 0, #timers
dofile("lib/notification_watch.lua")
assert(lookups==1 and appElements==1, "启动预存和注册监听应共享一次进程及 AX 元素查询")
assert(#timers==timerCount, "预存成功后不应再安排空的写盘定时器")
assert(#saved==200 and saved[1]=="history5" and saved[200]=="seed")
callback(nil, windows[1], "AXLayoutChanged")
assert(runs==oldRuns, "启动时出现的旧横幅不应触发")
for i=1,1000 do
    callback(nil, element({AXSubrole=subrole, AXIdentifier="burst"..i, AXDescription="其他, 消息"}))
end
assert(#timers==timerCount+1, "一批事件只安排一次写盘")
local flush = timers[#timers]
flush:stop()
flush.fn()
assert(#saved==200)
for i=1,200 do assert(saved[i]=="burst"..(800+i), "淘汰后按时间顺序存储") end
callback(nil, root, "AXCreated")
fire()
assert(runs==oldRuns and #timers==timerCount+2, "历史滚动后仍可见的旧通知不能再次触发")

oldCallback, oldRuns = callback, runs
appCallback("Notification Center", hs.application.watcher.terminated, center)
appCallback("Notification Center", hs.application.watcher.launched, center)
local restart = timers[#timers]
assert(restart.delay==2 and not restart.stopped)
restart:stop()
restart.fn()
assert(callback~=oldCallback)
timerCount = #timers
staleEvents()
NotificationWatch.stop()

for i=1,401 do
    windows[i] = element({AXSubrole=subrole, AXIdentifier="visible"..i, AXDescription="QQ，签到"})
end
local initial = {AXSubrole=subrole, AXIdentifier="initial", AXDescription="信息"}
windows[201] = element(initial)
lastRevision = revision
restored = nil
NotificationWatch.start()
initial.AXValue = "验证码 345678"
for i=1,200 do
    local added = element({AXSubrole=subrole, AXIdentifier="new"..i, AXDescription="其他, 消息"})
    table.insert(windows, 1, added)
    callback(nil, added, "AXCreated")
end
for _=1,2 do
    callback(nil, root, "AXCreated")
    fire()
end
assert(runs==oldRuns and revision==lastRevision and #saved==200,
    "启动前的旧横幅在正文更新、位置变化和历史淘汰后均不得重放")
NotificationWatch.stop()
windows = {}

failedRegistration, restored, windows[1] = true, nil, nil
timerCount = #timers
NotificationWatch.start()
assert(#timers==timerCount+1 and timers[#timers].delay==5, "注册全部失败时主动重试")
failedRegistration = false
local retry = timers[#timers]
retry:stop()
retry.fn()
banner("QQ，签到")
assert(runs==oldRuns+1)
NotificationWatch.stop()

NotificationWatchConfig.healthCheckInterval = 300
local originalCenter = center
center = nil
NotificationWatch.start()
local health, delayed = timers[#timers], timers[#timers-1]
assert(health.delay==300 and delayed.delay==5)
center = originalCenter
windows[1] = element({AXSubrole=subrole, AXIdentifier="delayed", AXDescription="QQ, 签到"})
delayed:stop()
delayed.fn()
before = scans.AXWindows
callback(nil, windows[1], "AXTitleChanged")
health.fn()
assert(scans.AXWindows==before and runs==oldRuns+1, "延迟启动也预存旧横幅，健康检查不扫描")
invalidObserver = true
windows[1] = element({AXSubrole=subrole, AXIdentifier="missed", AXDescription="QQ, 签到"})
health.fn()
invalidObserver = false
assert(scans.AXWindows==before+1 and runs==oldRuns+2, "失效观察者应重建并补扫一次")
NotificationWatch.stop()

-- 每次回调使用新包装对象，模拟 hs.axuielement 的相等比较。关闭验证码冷却以检测重复动作。
NotificationWatchConfig.healthCheckInterval = 0
VerificationCodeConfig.dedupeSeconds = 0
local axError = "Accessibility API error: cannot complete request"
local wrapper = {__eq=function(a,b) return a.raw==b.raw end}
local function proxy(raw)
    local el = element(raw)
    el.raw = raw
    el.attributeValue = function(_, name)
        if raw.throws==name then error(axError) end
        if raw.fails==name then return nil, raw.problem or axError end
        return raw[name]
    end
    return setmetatable(el, wrapper)
end
local function post(raw)
    callback(nil, proxy(raw), "AXValueChanged")
    fire()
end
local digests = {}
hs.hash.MD5 = function(text)
    hashes = hashes + 1
    digests[text] = digests[text] or ("marker"..hashes)
    return digests[text]
end
local oldCode = {AXSubrole=subrole, AXIdentifier="oldCode", AXDescription="信息，验证码 829163"}
local oldCommand = {AXSubrole=subrole, AXIdentifier="oldCommand", AXDescription="QQ，签到"}
local hiddenA = {AXSubrole=subrole, AXDescription="信息"}
local hiddenB = {AXSubrole=subrole, AXDescription="信息"}
local group = {AXChildren={proxy(oldCode), proxy(oldCommand), proxy(hiddenA), proxy(hiddenB), proxy(hiddenA)}}
local axRoot = {AXWindows={proxy(group)}, fails="AXWindows"}
hs.axuielement.applicationElement = function() return proxy(axRoot) end
local writes, pastes, commands = revision, sent, runs
restored = {seen={"restored-target"}}
NotificationWatch.start()
local seedRetry = timers[#timers]
assert(seedRetry.delay==5 and not seedRetry.stopped, "启动扫描失败需重试预存")
axRoot.fails = nil
seedRetry:stop()
seedRetry.fn()
local incoming = {AXSubrole=subrole, AXDescription="信息"}
post(incoming)
incoming.AXValue = "验证码 829162"
post(incoming)
assert(revision==writes+1 and sent==pastes+1, "新无标识横幅与旧横幅只有来源名时不应相互去重")
writes, pastes = revision, sent
local restoredTarget = {AXSubrole=subrole, AXIdentifier="restored-target", AXDescription="信息，验证码 829168"}
post(restoredTarget)
restoredTarget.AXIdentifier = nil
post(restoredTarget)
oldCode.fails = "AXIdentifier"
post(oldCode)
oldCode.fails, oldCode.AXIdentifier, oldCommand.AXIdentifier = nil, nil, ""
post(oldCode)
post(oldCommand)
hiddenA.AXValue, hiddenA.AXIdentifier = "验证码 829164", "now-visible"
hiddenB.AXValue = "验证码 829165"
post(hiddenA)
post(hiddenB)
group.fails = "AXChildren"
callback(nil, root, "AXCreated")
fire()
group.fails = nil
for _=1,230 do banner("其他，消息") end
post(hiddenA)
callback(nil, root, "AXCreated")
fire()
assert(revision==writes and sent==pastes and runs==commands,
    "旧横幅丢失标识、共用相同文本或迟到的标识被历史淘汰后都不应重放")
hiddenA.AXIdentifier, hiddenA.AXValue = "replacement-a", "验证码 829169"
post(hiddenA)
assert(revision==writes+1 and sent==pastes+1, "同一匿名元素的多个包装都应迁移至新标识")
writes, pastes = revision, sent

local fresh = {AXSubrole=subrole, AXDescription="信息，验证码 829166", throws="AXIdentifier"}
post(fresh)
fresh.throws, fresh.fails = nil, "AXValue"
post(fresh)
assert(revision==writes, "属性读取异常时不能按无标识通知处理")
fresh.fails, fresh.problem = "AXIdentifier", "Accessibility API error: attribute unsupported"
post(fresh)
local twins = {}
for i=1,199 do
    twins[i] = {AXSubrole=subrole, AXDescription=fresh.AXDescription}
    post(twins[i])
end
for i=#twins,1,-1 do
    twins[i].AXIdentifier = "arrived-twin-"..i
    post(twins[i])
end
fresh.fails, fresh.AXIdentifier = nil, "arrived"
post(fresh)
fresh.AXIdentifier = nil
post(fresh)
assert(revision==writes+1 and sent==pastes+1, "200 个同文匿名横幅逆序获得标识也不能重放")
fresh.AXIdentifier, fresh.AXDescription = "replacement", "信息，验证码 829167"
post(fresh)
assert(revision==writes+2 and sent==pastes+2, "不同有效标识可复用同一元素")
for _=1,230 do banner("其他，消息") end
group.AXChildren[#group.AXChildren+1] = proxy(fresh)
callback(nil, root, "AXCreated")
fire()
assert(revision==writes+2 and sent==pastes+2, "首次补扫之前的无关通知不能挤掉已处理的目标横幅")
local focusAttributes = {AXRole="AXTextField", AXEnabled=true}
field = proxy(focusAttributes)
verifyPaste(nil, false, function() focusAttributes.fails = "AXEnabled" end)
NotificationWatch.stop()
assert(not table.concat(output):match("%d%d%d%d") and not table.concat(output):find("QQ音乐"))
log("notification_watch OK")
