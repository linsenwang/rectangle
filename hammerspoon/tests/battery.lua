-- 不调用真实工具。模拟固件、菜单和授权，覆盖启动、写回和自动策略。
package.path = "./lib/?.lua;" .. package.path
local rule = require("battery_policy")
local cfg = { enabled=true, low=79, high=80, pauseAt=38, resumeAt=35, poll=30, topUpHours=6 }
local function checkRange(text, a, b)
    local low, high = rule.parseRange(text)
    assert(low == a and high == b, text)
end
checkRange(" 75 - 80 ", 75, 80)
checkRange("39-40", 39, 40)
checkRange("99-100", 99, 100)
for _, text in ipairs({"78", "-20", "38-40", "80-80", "81-80", "80-101", "1.5-80", "1-80;exit"}) do
    checkRange(text)
end
assert(not rule.window("11:12-11:12") and not rule.window("24:00-09:00"))
assert(rule.scheduled("7:00-09:00", 420) and not rule.scheduled("07:00-09:00", 540))
assert(rule.scheduled("22:30-07:00", 1350) and rule.scheduled("22:30-07:00", 419))
assert(not rule.scheduled("22:30-07:00", 420))
assert(not rule.parse("Error") and not rule.parse("79 80 1 25.0 18"))
assert(rule.parse("79 80 2 - -").temp == nil and rule.parse("79 80 2 25.0 -18").current == -18)

local p = {low=70, high=80, dock={low=65, high=75}, schedule="07:00-08:30", heat=true}
local s = {auto=true, ac=true, docked=true, minute=200, now=100, temp=30, raw=72.9}
local function expect(name, high)
    local target = rule.target(p,s,cfg)
    assert(target.name == name and target.high == high, target.name)
    p.hold = target.hold
end
expect("合盖外接", 75)
s.minute = 490
expect("定时充满", 100)
p.untilTime = 500
expect("临时充满", 100)
s.temp = 38
expect("高温限充", 72)
s.raw, s.temp = 70, 36
expect("高温限充", 72)
s.temp = nil
expect("高温限充", 72)
s.temp = 35
expect("临时充满", 100)
s.now = 500
expect("定时充满", 100)
s.ac = false
expect("合盖外接", 75)
s.auto = false
expect("常规限充", 80)
p.off = true
expect("系统管理", nil)

local ac, installed, conflict, writeError, failRead = true, true, false
local charging, timer, notices = false, nil, 0
local promptValue, docked, delaySnapshot, pendingSnapshot
local persisted, menu, count, firmware = nil, {}, 0, "79 80 2 25.0 -10"
local tooltipWrites, conflictChecks, uidReads = 0, 0, 0
local function chain(self) return self end
menu.setMenu = chain
function menu:setTooltip(text)
    tooltipWrites = tooltipWrites + 1
    self.tip = text
    return self
end
function menu:setIcon(icon, template)
    assert(template and self.title == "")
    self.icon = icon
    return self
end
local draws = 0
package.loaded.battery_icon = function(label) draws = draws + 1; return label end
function menu:setTitle(title) self.title = title; return self end
hs = {
    configdir = "/example",
    dialog = {textPrompt=function() return "保存", promptValue end},
    menubar = {new=function() return menu end},
    fs = {attributes=function(path)
        if path == os.getenv("HOME") then uidReads = uidReads + 1; return {uid=501} end
        if path:find("sudoers.d") and not installed then return nil end
        return {}
    end},
    settings = {get=function() return persisted end, set=function(_, v) persisted = v end},
    application = {applicationsForBundleID=function()
        conflictChecks = conflictChecks + 1
        return conflict and {1} or {}
    end},
    battery = {
        percentage=function() return 80 end,
        _appleSmartBattery=function()
            return {ExternalConnected=ac, AppleRawCurrentCapacity=3940, AppleRawMaxCapacity=5000}
        end,
        isCharging=function() return charging end, powerSource=function() return ac and "AC Power" or "Battery Power" end,
        cycles=function() return 171 end, designCapacity=function() return 5760 end,
        maxCapacity=function() return 5419 end,
    },
}
BatteryConfig = cfg
package.loaded.feedback = {logger=function() return function() end end, show=function(_, _, opts)
    if opts and opts.channel == "battery" then notices = notices + 1 end
end}
AutoPolicy = {
    snapshotAsync=function(done)
        if delaySnapshot then
            assert(not pendingSnapshot)
            pendingSnapshot = done
        else
            done({external=true, lidClosed=docked})
        end
    end,
    new=function(spec) spec.start=chain; spec.debounced=function(self) self:apply() end; return spec end,
    async={after=function(_, fn) fn() end,
    every=function(interval, fn)
        assert(interval == 1 and not timer)
        timer = fn
        return fn
    end,
    cancel=function(t) assert(t == timer); timer = nil end,
    run=function(path, args, cb)
        if args[1] == "status" then
            if failRead then return cb(1, "", "failed") end
            return cb(0, firmware, "")
        end
        count = count + 1
        if installed then
            assert(path == "/usr/bin/sudo" and args[1] == "-n")
            table.remove(args,1); table.remove(args,1)
        else
            assert(path == "/example/bin/charge-access")
        end
        if writeError == "cancel" then return cb(1, "", "(-128)") end
        if writeError == "mismatch" then return cb(0, firmware, "") end
        if args[1] == "off" then firmware = firmware:gsub(" 2 ", " 0 ")
        else firmware = args[2] .. " " .. args[3] .. " 2 25.0 0" end
        cb(0, firmware, "")
    end},
}
local m = require("battery_control")
local function action(prefix)
    for _, item in ipairs(m.items()) do
        if item.title:find(prefix,1,true) == 1 then
            assert(not item.disabled)
            return item.menu or item.fn()
        end
    end
    error(prefix)
end
assert(count == 0 and menu.icon == "80" and persisted.low == 79)
assert(menu.tip:find("充电上限 80%% · 恢复阈值 79%%"))
local tips, checks = tooltipWrites, conflictChecks
for _ = 1, 10 do m.policy:apply() end
assert(tooltipWrites == tips and uidReads == 1, "状态未变时不应反复设置提示或读取账户 UID")
assert(conflictChecks == checks + 20, "每轮只在策略和渲染前各检查一次冲突")
local before = draws
action("常规限充  ")[2].fn()
assert(draws == before and menu.tip:find("恢复阈值 75%%"))
assert(count == 1 and persisted.low == 75)
m.refresh()
assert(count == 1)
action("临时充到")
assert(persisted.untilTime and menu.icon == "100" and count == 2)
ac = false
m.policy:apply()
assert(not persisted.untilTime and menu.icon == "80" and count == 3)
conflict, firmware = true, "65 70 2 25.0 0"
m.refresh()
assert(count == 3 and menu.icon == "Ⅱ")
conflict = false
m.refresh()
assert(count == 4 and firmware:match("^75 80"))
writeError = "mismatch"
action("常规限充  ")[1].fn()
assert(count == 5 and menu.icon == "!" and persisted.low == 75)
m.policy:apply()
assert(count == 5)
writeError = nil
m.refresh()
action("关闭限充")
assert(persisted.off and count == 6 and menu.icon == "–")
m.refresh()
assert(count == 6)
action("启用限充")
assert(not persisted.off and count == 7)
installed, firmware = false, "65 70 2 25.0 0"
m.refresh()
assert(count == 7 and menu.icon == "70")
writeError = "cancel"
action("常规限充  ")[1].fn()
assert(count == 8 and persisted.low == 75 and menu.icon == "70")
failRead = true
m.refresh()
assert(count == 8 and menu.icon == "!")

-- 外接屏切换、定时充电和高温限充共用同一组常规偏好。
failRead, writeError, installed, ac, docked = false, nil, true, true, true
m.refresh()
promptValue = "70-75"
delaySnapshot = true
action("合盖外接")
local prior = count
m.policy:apply()
assert(pendingSnapshot and count == prior and not persisted.dock)
delaySnapshot = false
pendingSnapshot({external=true, lidClosed=true})
assert(count == prior + 1)
assert(persisted.dock.high == 75 and menu.icon == "75")
docked = false
m.refresh()
assert(menu.icon == "80")
action("取消合盖")
assert(not persisted.dock)
local now = os.time()
promptValue = os.date("%H:%M", now - 600) .. "-" .. os.date("%H:%M", now + 600)
action("每日充满")
assert(persisted.schedule == promptValue and menu.icon == "100")
firmware = "99 100 2 39.0 250"
action("高温限充")
assert(persisted.heat and persisted.hold == 78 and menu.icon == "78")
firmware = "77 78 2 36.5 0"
m.refresh()
assert(menu.icon == "78")
firmware = "77 78 2 35.0 0"
m.refresh()
assert(not persisted.hold and menu.icon == "100")
action("取消每日")
assert(not persisted.schedule and menu.icon == "80" and persisted.low == 75)

-- macOS 标志仍为充电中时，不能凭单次低读数判定停充；采样不触发写入。
action("常规限充  ")[4].fn()
charging = true
local stale = timer
action("常规限充  ")[2].fn()
local writes = count
stale()
timer(); timer()
assert(m.items()[1].title:find("充电中") and notices == 0)
firmware = "75 80 2 25.5 360"
timer()
firmware = "75 80 2 25.6 -10"
timer(); timer()
assert(notices == 0)
timer()
assert(menu.tip:find("已停充") and m.items()[1].title:find("按电流判断") and notices == 1)
assert(m.status().current == -10 and m.status().temp == 25.6)
charging = false
timer()
assert(notices == 1 and menu.tip:find("已停止充电"))
firmware = "75 80 2 25.6 330"
timer(); timer(); timer()
assert(menu.tip:find("充电中（按电流判断）"))
ac = false
timer()
assert(not timer and menu.tip:find("电池供电") and count == writes)

-- 用真实 AutoPolicy 联动夜览与电池，主动控制异步回调顺序。命令和设置均只在内存中模拟。
local clock = now
local realTime = os.time
os.time = function() return clock end
local requests, probes, commands = {}, {}, {}
local menusAfterDelete, lidReads, promptTimer = 0, 0
local source, percent = "AC Power", 80
local smart = {ExternalConnected=true, AppleRawCurrentCapacity=3940, AppleRawMaxCapacity=5000}
local external = {name=function() return "External" end}
local displays = {external}
local function mockTimer(interval, fn)
    local t = {fire=fn, start=chain, stop=function(self) self.stopped=true end}
    if interval == 1 then probes[#probes+1] = t end
    if interval == 0.1 then promptTimer = t end
    return t
end
local function watcher(fn) return mockTimer(0, fn) end
hs.timer = {doAfter=mockTimer, doEvery=mockTimer, delayed={new=mockTimer},
    secondsSinceEpoch=function() return clock end}
hs.caffeinate = {watcher={new=watcher, systemWillSleep=1, systemDidWake=2}}
hs.screen = {allScreens=function() return displays end, watcher={new=watcher}}
hs.battery.watcher = {new=watcher}
hs.battery._appleSmartBattery = function() return smart end
hs.battery.powerSource = function() return source end
hs.battery.percentage = function() return percent end
hs.fs.attributes = function() return {uid=501, modification=1} end
hs.menubar.new = function()
    local function set(self)
        if self.deleted then menusAfterDelete = menusAfterDelete + 1 end
        return self
    end
    return {setMenu=set, setTooltip=set, setTitle=set, setIcon=set,
        delete=function(self) self.deleted=true end}
end
persisted = {low=79, high=80, dock={low=70,high=75}}
AutoPolicy = nil
dofile("lib/auto_policy.lua")
AutoPolicy.async.run = function(path, args, cb)
    local key
    if path == "/usr/sbin/ioreg" then
        key, lidReads = "lid", lidReads + 1
    elseif path == "/example/bin/nightshift" then
        key = args[1] == "status" and "night" or "unexpectedNightWrite"
    elseif path == "/usr/bin/sudo" then
        assert(args[1] == "-n")
        key = "write"
        commands[#commands+1] = table.concat(args, " ", 3)
    else
        assert(path:match("local%.hammerspoon%.charge%-limit$") and args[1] == "status")
        key = "status"
    end
    assert(not requests[key], "重复任务 " .. key)
    requests[key] = cb
end
local function done(key, result, code)
    local cb = assert(requests[key], key)
    requests[key] = nil
    cb(code or 0, result or "", "")
end
local function confirm(command, result)
    assert(commands[#commands] == command and requests.write, command)
    done("write", result)
end
local yes, no = '"AppleClamshellState" = Yes', '"AppleClamshellState" = No'
local dock, normal, full = "70 75 2 25.0 -10", "79 80 2 25.0 -10", "99 100 2 25.0 -10"
m = dofile("lib/battery_control.lua")
dofile("lib/night_shift.lua")
local bp, np = m.policy, NightShift.policy
local function readCurrent(status, lid)
    clock = clock + 2
    bp:refresh()
    done("status", status)
    if requests.lid then done("lid", lid, lid and 0 or -1) end
end
local function sleep() bp.wakeWatcher.fire(hs.caffeinate.watcher.systemWillSleep) end
local function wake() bp.wakeWatcher.fire(hs.caffeinate.watcher.systemDidWake) end

-- 两项策略共用一个合盖查询。连续两次切屏令补查也失效，不能把未知当开盖。
done("status", dock)
done("night", "on")
assert(lidReads == 1)
for _ = 1, 2 do
    bp.screenWatcher.fire()
    np.screenWatcher.fire()
    done("lid", yes)
end
assert(lidReads == 2 and #commands == 0)
bp.changeTimer.fire()
np.changeTimer.fire()
done("status", dock)
done("night", "on")
done("lid", '"AppleClamshellState" = Unknown')
assert(m.status().high == 75 and #commands == 0 and not next(requests))
np:stop()
displays = {}
readCurrent(dock)
displays = {external}
readCurrent(dock)
assert(#commands == 0 and m.status().docked == nil)

-- 睡眠期间结束的合盖查询、唤醒等待中或等待结束后才返回的固件读数都必须作废。
bp:refresh()
done("status", dock)
sleep()
done("lid", yes)
wake()
bp.wakeTimer.fire()
sleep()
wake()
done("status", normal)
assert(not next(requests))
bp.wakeTimer.fire()
sleep()
wake()
bp.wakeTimer.fire()
done("status", normal)
assert(not next(requests) and bp.pendingReason)
bp.changeTimer.fire()
done("status", dock)
done("lid", yes)
assert(#commands == 0 and m.status().docked)

-- 高温遇到未知合盖状态，先保留较低的 75% 上限。新一轮触发仍可收紧到 65%。
clock = clock + 2
action("高温限充")
done("status", "70 75 2 39.0 -10")
done("lid", "", -1)
assert(persisted.hold == 75 and #commands == 0)
readCurrent("70 75 2 35.0 -10")
assert(not persisted.hold)
smart.AppleRawCurrentCapacity = 3250
readCurrent("70 75 2 39.0 -10")
local hot = "64 65 2 39.0 -10"
confirm("set 64 65", hot)
assert(persisted.hold == 65)
smart, source, percent = nil, nil, nil
readCurrent(hot)
assert(persisted.hold == 65 and #commands == 1 and m.items()[1].title:find("供电状态未知"))
source, percent = "AC Power", 80
readCurrent("64 65 2 35.0 -10", yes)
confirm("set 70 75", dock)
assert(not persisted.hold)

-- 临时充满独立于合盖；供电未知时不当作拔电，定时到期或明确拔电时仍结束。
for _, ending in ipairs({"到期", "拔电"}) do
    clock = clock + 2
    action("临时充到")
    done("status", normal)
    done("lid", "", -1)
    confirm("set 99 100", full)
    local untilTime = assert(persisted.untilTime)
    source = nil
    readCurrent(full)
    assert(not requests.write and persisted.untilTime == untilTime)
    if ending == "到期" then
        clock, source = untilTime + 1, "AC Power"
    else
        source = "Battery Power"
    end
    readCurrent(full)
    confirm("set 79 80", normal)
    assert(not persisted.untilTime)
    source = "AC Power"
end

-- 每日充满不依赖合盖。屏幕未知时修改常规区间只记录选择，恢复后再按实际模式应用。
promptValue = os.date("%H:%M", clock - 600) .. "-" .. os.date("%H:%M", clock + 600)
action("每日充满")
promptTimer.fire()
done("status", normal)
done("lid", "", -1)
confirm("set 99 100", full)
clock = clock + 1200
readCurrent(full)
confirm("set 79 80", normal)
local dockPreference = persisted.dock
persisted.dock = {low=99, high=100}
readCurrent(full)
assert(not requests.write, "已设合盖 99–100%，不能只因另有定时计划就回写常规限充")
persisted.dock = dockPreference
action("取消每日")
done("status", normal)
done("lid", "", -1)
assert(not requests.write and not persisted.schedule)
action("常规限充  ")[2].fn()
done("status", normal)
done("lid", "", -1)
assert(not requests.write and persisted.low == 75)
readCurrent(normal, no)
local chosen = "75 80 2 25.0 -10"
confirm("set 75 80", chosen)
action("常规限充  ")[1].fn()
done("status", chosen)
confirm("set 79 80", normal)

-- 采样停止后迟到回调不再启动采样。已发出的手动写入确认成功时保留设置。
action("取消合盖")
done("status", normal)
local active = probes[#probes]
active.fire()
sleep()
assert(active.stopped)
done("status", normal)
active.fire()
assert(not next(requests))
wake()
bp.wakeTimer.fire()
done("status", normal)
local observed = #probes
action("常规限充  ")[2].fn()
done("status", normal)
sleep()
confirm("set 75 80", chosen)
assert(persisted.low == 75 and #probes == observed)
wake()
bp.wakeTimer.fire()
done("status", chosen)
action("常规限充  ")[4].fn()
done("status", chosen)
bp:stop()
confirm("set 80 90", "80 90 2 25.0 -10")
assert(persisted.high == 90 and #probes == observed)

-- 停止后读写失败均不更新已删除的菜单。旧会话的读取不能触发新会话的写入。
bp:start()
bp:refresh()
bp:stop()
done("status", "", 1)
bp:start()
bp:refresh()
done("status", chosen)
bp:stop()
done("write", "", 1)
bp:start()
bp:refresh()
bp:stop()
bp:start()
done("status", chosen)
assert(not next(requests) and menusAfterDelete == 0 and #probes == observed)
readCurrent("80 90 2 25.0 -10")
assert(m.status().high == 90)
os.time = realTime
