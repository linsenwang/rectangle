local M = {}
local cfg = BatteryConfig
if not cfg.enabled or not hs.battery.percentage() then return M end

local rule = require("battery_policy")
local makeIcon = require("battery_icon")
local feedback = require("feedback")
local log = feedback.logger("Battery")
local async = AutoPolicy.async
local root = hs.configdir .. "/bin/"
local helper = "/Library/PrivilegedHelperTools/local.hammerspoon.charge-limit"
local access = root .. "charge-access"
local sudoRule = "/private/etc/sudoers.d/hs-charge-limit-" .. hs.fs.attributes(os.getenv("HOME")).uid
local key = "chargeLimit.v1"
local prefs = hs.settings.get(key)
local menu = assert(hs.menubar.new(), "无法创建电池菜单")
local policy, busy, pending, failure, retryAt, last, target
local generation = 0
local probe
local fmt = string.format

local function installed()
    return hs.fs.attributes(helper) and hs.fs.attributes(sudoRule) ~= nil
end

local function conflict()
    return #hs.application.applicationsForBundleID("com.apphousekitchen.aldente-pro") > 0
end

local function range(p)
    return fmt("%d–%d%%", p.low, p.high)
end

local function powerStatus()
    local source = hs.battery.powerSource()
    if source == "Battery Power" then return "电池供电" end
    if source ~= "AC Power" then return "供电状态未知" end
    local charging = hs.battery.isCharging()
    if probe and probe.at and os.time() - probe.at <= 3 then
        if charging and probe.idle >= 3 then return "已停充（按电流判断）" end
        if not charging and probe.inflow >= 3 then return "充电中（按电流判断）" end
    end
    return charging and "充电中" or "已停止充电"
end

local function suspended()
    return policy and (policy.started == false or policy.sleeping or policy.wakeTimer ~= nil)
end

-- 仍由原任务的回调释放 busy，防止刚唤醒又并发读写固件。若唤醒检查已到期，补查一次。
local function discard(version, automatic)
    if version == generation and not suspended()
        and not (automatic and (policy.pendingReason or pending)) then return false end
    local retry = pending
    busy, pending = false, nil
    if retry and not suspended() and not policy.pendingReason then policy:debounced("状态变化") end
    return true
end

local function describe(paused)
    if paused then return "AlDente 正在运行，暂停接管" end
    if failure then return failure end
    if not last then return "正在读取固件…" end
    if not last.auto then return "手动模式 · 修改时授权" end
    if prefs.off then return "系统管理 · 自动调节已停用" end
    return target.name .. " · 自动调节"
end

local shownLabel, shownTip
local function render()
    if suspended() or not menu then return end
    local paused = conflict()
    local label = "…"
    if paused then label = "Ⅱ"
    elseif failure then label = "!"
    elseif last then label = last.active and tostring(last.high) or "–" end

    -- 轮询时只更新提示，避免反复绘制同一个图标。
    if label ~= shownLabel then
        local ok, image = pcall(makeIcon, label)
        if ok and image then
            menu:setTitle(""):setIcon(image, true)
        else
            log("电池图标绘制失败 %s", tostring(image))
            menu:setIcon(nil):setTitle("限" .. label)
        end
        shownLabel = label
    end
    local limits = last and last.active and fmt("充电上限 %d%% · 恢复阈值 %d%%", last.high, last.low)
    local tip = (limits and (limits .. "\n") or "") .. powerStatus() .. " · " .. describe(paused)
    if tip ~= shownTip then
        menu:setTooltip(tip)
        shownTip = tip
    end
end

local function stopProbe()
    if probe then async.cancel(probe.timer) end
    probe = nil
end

local function suspend()
    generation = generation + 1
    pending = nil
    stopProbe()
end

-- macOS 的 IsCharging 可能滞后约一分钟。切换后只读电流，不能每秒重写策略。
local function observe(reader, notifyStop)
    stopProbe()
    if suspended() or hs.battery.powerSource() ~= "AC Power" then return end
    local run = {idle = 0, inflow = 0, deadline = os.time() + 75}
    probe = run
    run.timer = async.every(1, function()
        if run ~= probe then return end
        if suspended() or os.time() >= run.deadline or hs.battery.powerSource() ~= "AC Power" or conflict() then
            stopProbe()
            return render()
        end
        if busy or run.reading then return end
        run.reading = true
        local state = last
        async.run(reader, {"status"}, function(code, out)
            run.reading = false
            if probe ~= run or suspended() or busy or last ~= state then return end
            local sample = code == 0 and rule.parse(out)
            if not sample or not rule.matches(sample, state) or not sample.current then
                stopProbe()
                return render()
            end
            local now = os.time()
            if run.at and now - run.at > 2 then run.idle, run.inflow = 0, 0 end
            run.at = now
            state.current, state.temp = sample.current, sample.temp
            run.idle = sample.current <= 0 and run.idle + 1 or 0
            run.inflow = sample.current >= 100 and run.inflow + 1 or 0
            render()
            if notifyStop and run.idle >= 3 then
                notifyStop = false
                feedback.show(nil, powerStatus(), {channel = "battery", timeout = 2})
            end
        end, 3)
    end)
end

local function finish(problem, detail)
    busy = false
    if problem then
        stopProbe()
        if problem ~= failure then
            log("%s %s", problem, detail or "")
            feedback.show("⚠️", problem, {timeout = 5})
        end
        retryAt = os.time() + 120
    else
        retryAt = nil
    end
    failure = problem
    render()
    if pending then
        pending = nil
        policy:debounced("状态变化")
    end
end

local function persist(nextPrefs)
    prefs = nextPrefs
    hs.settings.set(key, prefs)
end

local function snapshot(state, p, screens)
    local now = os.time()
    local t = os.date("*t", now)
    local b = hs.battery._appleSmartBattery() or {}
    state.now, state.minute = now, t.hour * 60 + t.min
    state.ac = b.ExternalConnected
    if type(state.ac) ~= "boolean" then
        local source = hs.battery.powerSource()
        if source == "AC Power" then state.ac = true
        elseif source == "Battery Power" then state.ac = false
        else state.ac = nil end
    end
    if b.AppleRawCurrentCapacity and (b.AppleRawMaxCapacity or 0) > 0 then
        state.raw = 100 * b.AppleRawCurrentCapacity / b.AppleRawMaxCapacity
    end
    -- 两个供电读数都缺失不代表已经拔电。保留高温锁定和临时充满，等下一次有效采样。
    if state.ac == nil and state.auto and not p.off then
        return {active = state.active, low = state.low, high = state.high,
            hold = p.heat and p.hold or nil, name = "等待供电状态"}
    end
    if p.untilTime and (state.ac == false or now >= p.untilTime) then
        p.untilTime = nil
    end
    local unknown = screens and (screens.screensAvailable == false or screens.lidKnown == false
        or policy.pendingReason)
    if screens and not unknown then state.docked = screens.external and screens.lidClosed end
    local desired = rule.target(p, state, cfg)
    if not unknown then return desired end

    -- 充满策略独立于合盖。结束时不能因屏幕未知而一直留在 99–100%，先恢复常规区间。
    local full = state.ac and (p.untilTime or rule.scheduled(p.schedule, state.minute))
    -- 合盖本身也允许设成 99–100%，仅凭已保存的时段不能判定刚结束了定时充满。
    local scheduled = prefs.schedule and not (p.dock.low == 99 and p.dock.high == 100)
    if not full and (prefs.untilTime or scheduled) and state.active
        and state.low == 99 and state.high == 100 then return desired end
    -- 高温仍可按现有固件区间收紧，不能因为误用更宽的常规区间反向放宽。
    if desired.hold and state.active and rule.range(state.low, state.high) then
        return rule.target({low = state.low, high = state.high, heat = true, hold = p.hold}, state, cfg)
    end
    if full or desired.hold then return desired end
    return {active = state.active, low = state.low, high = state.high, name = "等待显示器状态"}
end

local function applyState(version, state, p, reader, change, manual, screens)
    if discard(version, not change) then return end
    last = state
    local desired = snapshot(state, p, screens)
    target = desired
    if conflict() then stopProbe(); return finish() end
    if not state.ac then stopProbe() end
    if not change and (not state.auto or p.off) then return finish() end
    local changed = change or p.hold ~= desired.hold or p.untilTime ~= prefs.untilTime
    p.hold = desired.hold
    if rule.matches(state, desired) then
        if changed then persist(p) end
        if manual then observe(reader, false) end
        return finish()
    end
    stopProbe()
    local notifyStop = change and desired.active and (not state.active or desired.high < state.high)
        and (hs.battery.percentage() or 0) >= desired.high
    local args = desired.active and {"set", tostring(desired.low), tostring(desired.high)} or {"off"}
    local path = access
    if state.auto then
        path = "/usr/bin/sudo"
        table.insert(args, 1, helper)
        table.insert(args, 1, "-n")
    end
    log("切换为 %s %s", desired.name, desired.active and range(desired) or "")
    async.run(path, args, function(rc, stdout, stderr)
        local result = rc == 0 and rule.parse(stdout)
        local confirmed = result and rule.matches(result, desired)
        -- 即使在授权期间睡眠或停止，已由固件确认的用户修改仍须保留。
        if confirmed and changed then persist(p) end
        if discard(version) then return end
        if not confirmed then
            if stderr:find("%-128") then
                pending = true
                return finish()
            end
            return finish("限充写入未确认，请刷新或检查授权", stderr .. stdout)
        end
        last.active, last.low, last.high = result.active, result.low, result.high
        last.temp, last.current = result.temp, result.current
        observe(reader, notifyStop)
        finish()
    end, state.auto and 10 or nil)
end

-- 每次操作先读当前值。自动写入永远使用 sudo -n，后台不能弹出密码框。
local function refresh(change, manual)
    if suspended() then return end
    if busy then pending = true; return end
    if not manual and retryAt and os.time() < retryAt then return end
    busy = true
    local version = generation
    local reader = installed() and helper or root .. "charge-limit"
    async.run(reader, {"status"}, function(code, out, err)
        if discard(version, not change) then return end
        local state = code == 0 and rule.parse(out)
        if not state then return finish("无法读取电池限充，请检查工具或固件", err) end
        if not prefs then
            local valid = rule.range(state.low, state.high)
            persist({low = valid and state.low or cfg.low, high = valid and state.high or cfg.high,
                off = not state.active or not valid})
        end
        local p = {}
        for k, v in pairs(prefs) do p[k] = v end
        if change then change(p) end
        state.auto = installed() or false
        if state.auto and p.dock and not p.off then
            AutoPolicy.snapshotAsync(function(screens)
                applyState(version, state, p, reader, change, manual, screens)
            end)
        else
            applyState(version, state, p, reader, change, manual)
        end
    end, 6)
end

local function permission(action)
    if busy or suspended() then return end
    busy = true
    local version = generation
    async.run(access, {action}, function(code, _, err)
        if discard(version) then return end
        if code ~= 0 then return finish("未更改限充授权，请检查系统提示", err) end
        finish()
        refresh(nil, true)
    end)
end

local function prompt(label, initial, parse, callback)
    local version = generation
    async.after(0.1, function()
        if version ~= generation or suspended() then return end
        local button, text = hs.dialog.textPrompt("电池限充", label, initial, "保存", "取消")
        if button ~= "保存" or version ~= generation or suspended() then return end
        local low, high = parse(text)
        if not low then return feedback.show("⚠️", "格式或范围无效，未更改设置") end
        callback(low, high, text)
    end)
end

local function selectRange(low, high)
    refresh(function(p)
        p.low, p.high, p.off, p.untilTime = low, high, false, nil
    end, true)
end

local function menuItems()
    local items = {}
    local function item(title, fn, checked, disabled)
        items[#items+1] = { title = title, fn = fn, checked = checked, disabled = disabled or not fn }
    end
    local function separator() items[#items+1] = {title = "-"} end
    local b = hs.battery
    local status = powerStatus()
    local percent = b.percentage()
    local raw = percent and last and last.raw and fmt("  ·  原始 %.1f%%", last.raw) or ""
    item(fmt("系统 %s%s  ·  %s", percent and fmt("%.0f%%", percent) or "未知", raw, status))
    if last and percent then
        local temp = last.temp and fmt("%.1f °C", last.temp) or "温度未知"
        local amps = last.current == 0 and "0 mA" or last.current and fmt("%+d mA", last.current) or "电流未知"
        item(fmt("%s  ·  %s  ·  %d 次循环", temp, amps, b.cycles() or 0))
        local design, capacity = b.designCapacity(), b.maxCapacity()
        if design and design > 0 and capacity then
            item(fmt("满充容量  %d mAh  ·  设计容量的 %.0f%%", capacity, capacity * 100 / design))
        end
    end
    if last then
        item(last.active and fmt("恢复阈值 %d%%  ·  充电上限 %d%%", last.low, last.high) or "固件限充已关闭")
    end
    local paused = conflict()
    item(busy and "正在处理…" or describe(paused))
    separator()
    local blocked = busy or suspended() or paused or not last
    if last and prefs then
        local presets = {}
        for _, pair in ipairs({{79,80}, {75,80}, {70,80}, {80,90}, {90,95}}) do
            local low, high = pair[1], pair[2]
            presets[#presets+1] = {title = fmt("%d–%d%%", low, high),
                checked = not prefs.off and low == prefs.low and high == prefs.high,
                fn = function() selectRange(low, high) end}
        end
        presets[#presets+1] = {title = "自定义区间…", fn = function()
            prompt("输入恢复和停充电量，如 75-80（39 ≤ 下限 < 上限 ≤ 100）",
                prefs.low .. "-" .. prefs.high, rule.parseRange, selectRange)
        end}
        items[#items+1] = {title = "常规限充  " .. range(prefs), menu = presets, disabled = blocked}
        if prefs.off then
            item("启用限充", function() selectRange(prefs.low, prefs.high) end, nil, blocked)
        else
            item("关闭限充，交还系统", function()
                refresh(function(p) p.off, p.untilTime, p.hold = true, nil, nil end, true)
            end, nil, blocked)
        end
        local noAuto = blocked or not last.auto or prefs.off
        item(prefs.untilTime and ("结束临时充满  " .. os.date("%H:%M", prefs.untilTime) .. " 到期")
            or fmt("临时充到 100%% · 拔电或 %d 小时后恢复", cfg.topUpHours), function()
            refresh(function(p)
                if p.untilTime then p.untilTime = nil else p.untilTime = os.time() + cfg.topUpHours * 3600 end
            end, true)
        end, nil, noAuto or (not last.ac and not prefs.untilTime))
        separator()
        item(fmt("高温限充  %d °C / %d °C", cfg.pauseAt, cfg.resumeAt), function()
            refresh(function(p) p.heat = not p.heat end, true)
        end, prefs.heat == true, noAuto or (not last.temp and not prefs.heat))
        item(prefs.schedule and ("取消每日充满  " .. prefs.schedule) or "每日充满时段…", function()
            if prefs.schedule then return refresh(function(p) p.schedule = nil end, true) end
            prompt("每天允许充到 100% 的时段，可跨午夜", "07:00-09:00", rule.window,
                function(_, _, text) refresh(function(p) p.schedule = text end, true) end)
        end, nil, noAuto)
        item(prefs.dock and ("取消合盖外接限充  " .. range(prefs.dock)) or "合盖外接限充…", function()
            if prefs.dock then return refresh(function(p) p.dock = nil end, true) end
            prompt("合盖且连接外接显示器时使用的区间", "75-80", rule.parseRange,
                function(low, high) refresh(function(p) p.dock = {low = low, high = high} end, true) end)
        end, nil, noAuto)
        separator()
    end
    item("刷新状态", function() refresh(nil, true) end, nil, busy or suspended())
    if installed() then
        local temporary = prefs and not prefs.off and (prefs.hold or prefs.untilTime or prefs.dock or prefs.schedule)
        item(temporary and "先关闭限充再移除授权" or "移除自动授权…",
            function() permission("remove") end, nil, busy or suspended() or not not temporary)
    else
        item("启用自动调节（一次授权）…", function() permission("install") end, nil, blocked)
    end
    return items
end

menu:setMenu(menuItems)
M.menu, M.items = menu, menuItems
function M.refresh() refresh(nil, true) end
function M.status() return last, describe(conflict()) end
policy = AutoPolicy.new({
    name = "Battery", poll = cfg.poll, onLoad = false,
    apply = function() refresh() end,
    watch = function(self)
        if not menu then
            menu = assert(hs.menubar.new(), "无法创建电池菜单")
            menu:setMenu(menuItems)
            M.menu = menu
        end
        local session = self.session
        self.batteryWatcher = hs.battery.watcher.new(function()
            if session == self.session then self:debounced("供电变化") end
        end):start()
    end,
    onSleep = suspend,
    onStop = function(self)
        suspend()
        self.batteryWatcher:stop()
        menu:delete()
        menu, M.menu, shownLabel, shownTip = nil, nil, nil, nil
    end,
})
M.policy = policy
policy:start()
render()
if not installed() and not hs.fs.attributes(root .. "charge-limit") then
    busy = true
    local version = generation
    async.run("/usr/bin/make", {"-C", hs.configdir, "bin/charge-limit"}, function(code, _, err)
        if discard(version) then return end
        if code ~= 0 then return finish("限充工具编译失败，请检查命令行开发工具", err) end
        busy = false
        refresh()
    end, 45)
else
    refresh()
end
return M
