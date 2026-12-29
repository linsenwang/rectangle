-- ============================================
-- 应用窗口自动关闭：切到后台满 N 秒后关闭窗口（不退出应用）
-- ============================================
-- 配置见 config.lua 的 AutoCloseConfig：
--   apps = { [应用名或 bundle ID] = 闲置秒数 }
--
-- 完全事件驱动，不做轮询：
--   · hs.application.watcher 的 activated / deactivated / launched / terminated
--   · hs.window.filter 的 windowFocused / windowCreated / windowDestroyed
-- 应用在前台时不存在待关闭定时器；切到后台才挂一个一次性定时器，
-- 重新激活或窗口获得焦点时立刻取消。因此不需要额外的鼠标/键盘 hook：
-- 任何对窗口的交互都会先让应用/窗口获得焦点。
--
-- 关闭用 win:close()，不会结束应用进程；全屏窗口默认跳过，
-- 避免误关正在视频通话 / 屏幕共享 / 全屏播放的窗口。

local log = require("feedback").logger("WindowAutoClose")

local DEFAULT_IDLE_SECONDS = 60

-- 重载配置时先停掉上一次的监听与定时器，避免重复触发
local previous = _G.WindowAutoClose or _G.AutoClose
if previous and previous.stop then
    pcall(previous.stop)
end
-- 兼容旧版 QQ 专用模块
if _G.QQAutoClose and _G.QQAutoClose.stop then
    pcall(_G.QQAutoClose.stop)
    _G.QQAutoClose = nil
end

local M = {}
_G.WindowAutoClose = M
_G.AutoClose = M  -- 兼容原控制台接口

local rules = {}       -- { key, idleSeconds, closeFullScreen }
local stopped = false
local appWatcher = nil
local windowFilter = nil

local function cfg()
    return AutoCloseConfig or {}
end

local function lower(s)
    return string.lower(tostring(s or ""))
end

local function buildRules()
    rules = {}

    local apps = cfg().apps or {}
    for key, value in pairs(apps) do
        local rule = {
            key = key,
            normalized = lower(key),
            idleSeconds = DEFAULT_IDLE_SECONDS,
            closeFullScreen = cfg().closeFullScreen == true,
        }

        if type(value) == "number" then
            rule.idleSeconds = value
        elseif type(value) == "table" then
            rule.idleSeconds = value.idleSeconds or DEFAULT_IDLE_SECONDS
            if value.closeFullScreen ~= nil then
                rule.closeFullScreen = value.closeFullScreen == true
            end
        else
            rule = nil
        end

        if rule and type(key) == "string" and key ~= "" and type(rule.idleSeconds) == "number"
            and rule.idleSeconds >= 0 and rule.idleSeconds < math.huge then
            table.insert(rules, rule)
        else
            log("忽略无效配置 " .. tostring(key))
        end
    end

    table.sort(rules, function(a, b) return a.key < b.key end)
end

-- AX 对象随时可能失效。保留 false 与「查不到」的区别，不能把查询失败当作后台或非全屏。
local function read(obj, method)
    if not obj or not obj[method] then return nil end
    local ok, value = pcall(obj[method], obj)
    if ok then return value end
end

-- 一个事件最多各读一次应用名和 bundle ID。过滤器只需要布尔值，首个匹配即可返回。
local function matchApp(app, matches)
    if not app then return false end
    local bundle = lower(read(app, "bundleID"))
    local name
    for _, rule in ipairs(rules) do
        if bundle ~= rule.normalized and not name then name = lower(read(app, "name")) end
        if bundle == rule.normalized or name == rule.normalized then
            if not matches then return true end
            matches[#matches + 1] = rule
        end
    end
    return false
end

local function matchingRules(app)
    local matched = {}
    matchApp(app, matched)
    return matched
end

-- hs.application.get 也会按名称子串和窗口标题查找。关闭操作始终精确匹配，所有规则共用一次枚举。
local function findApps()
    local result = {}
    local ok, apps = pcall(hs.application.runningApplications)
    if not ok or not apps then return result end
    for _, app in ipairs(apps) do
        for _, rule in ipairs(matchingRules(app)) do
            result[rule] = result[rule] or app
        end
    end
    return result
end

local function hasWindows(app)
    local windows = read(app, "allWindows")
    return windows and #windows > 0
end

local function cancelClose(rule)
    local timer = rule.timer
    if rule.pending then rule.pending.app = nil end
    rule.pending, rule.timer = nil, nil
    if timer then timer:stop() end
end

local function closeWindows(app, rule, automatic)
    local windows = read(app, "allWindows")
    if not windows then return 0 end
    local closed, failed, skipped = 0, 0, 0

    for _, win in ipairs(windows) do
        if read(win, "isStandard") then
            if not rule.closeFullScreen and read(win, "isFullScreen") ~= false then
                skipped = skipped + 1
            elseif automatic and read(app, "isFrontmost") ~= false then
                -- 关闭上一扇窗口或弹出保存对话框，可能会让应用回到前台。
                break
            elseif read(win, "close") then
                closed = closed + 1
            else
                failed = failed + 1
            end
        end
    end
    if closed > 0 or failed > 0 or skipped > 0 then
        log("%s 关闭窗口 成功 %d 失败 %d 跳过全屏或状态未知 %d", rule.key, closed, failed, skipped)
    end
    return closed
end

-- 计时绑定到这一次进入后台的应用实例。即使旧计时器回调已排队，也不能关闭新进程的窗口。
local function scheduleClose(rule, app)
    cancelClose(rule)
    local pending = {app=app, pid=read(app, "pid")}
    rule.pending = pending
    rule.timer = hs.timer.doAfter(rule.idleSeconds, function()
        if rule.pending ~= pending then return end
        local target = pending.app
        pending.app, rule.pending, rule.timer = nil, nil, nil
        if target.isRunning and read(target, "isRunning") ~= true then return end
        if read(target, "isFrontmost") ~= false then return end
        closeWindows(target, rule, true)
    end)
end

local function settleRule(rule, app, deactivated)
    -- deactivated 回调里 isFrontmost 可能还没翻转，到期时会再次确认。
    if app and (deactivated or read(app, "isFrontmost") == false) and hasWindows(app) then
        scheduleClose(rule, app)
    else
        cancelClose(rule)
    end
end

-- terminated 回调不保证能读到应用名或 bundle ID，只能依赖进程 ID。
-- 销毁窗口时只检查所属应用；如果窗口已完全失联，再核对所有正在等待的进程。
local function cancelApp(app, onlyIfEmpty)
    if not app and not onlyIfEmpty then return end
    local pid
    for _, rule in ipairs(rules) do
        local pending = rule.pending
        if pending then
            local matched = not app or rawequal(pending.app, app)
            if not matched and pid == nil then pid = read(app, "pid") or false end
            if matched or (pid and pid == pending.pid) then
                if not onlyIfEmpty or not hasWindows(pending.app) then cancelClose(rule) end
            end
        end
    end
end

local function handleAppEvent(eventType, app)
    if stopped or not app then return end
    local events = hs.application.watcher
    if eventType == events.activated or eventType == events.terminated then
        cancelApp(app)
    elseif eventType == events.deactivated or eventType == events.hidden
        or eventType == events.launched or eventType == events.unhidden then
        for _, rule in ipairs(matchingRules(app)) do
            settleRule(rule, app, eventType == events.deactivated or eventType == events.hidden)
        end
    end
end

local function handleWindowFocused(win)
    if not stopped then cancelApp(read(win, "application")) end
end

local function handleWindowCreated(win)
    if stopped then return end
    local app = read(win, "application")
    for _, rule in ipairs(matchingRules(app)) do
        if read(app, "isFrontmost") == false then scheduleClose(rule, app)
        else cancelClose(rule) end
    end
end

local function handleWindowDestroyed(win)
    if not stopped then cancelApp(read(win, "application"), true) end
end

local function standardWindows(app)
    local windows = {}
    for _, win in ipairs(read(app, "allWindows") or {}) do
        if read(win, "isStandard") then
            table.insert(windows, {id=read(win, "id"), title=read(win, "title")})
        end
    end
    return windows
end

-- 供调试 / 手动触发
function M.status()
    local result, apps = {}, findApps()
    for _, rule in ipairs(rules) do
        local app = apps[rule]
        table.insert(result, {
            app = rule.key,
            running = app ~= nil,
            frontmost = read(app, "isFrontmost") == true,
            idleLimit = rule.idleSeconds,
            closeInSeconds = rule.timer and rule.timer:nextTrigger() or nil,
            windows = app and standardWindows(app) or {},
        })
    end
    return result
end

function M.closeNow(key)
    local apps = findApps()
    for _, rule in ipairs(rules) do
        if not key or lower(rule.key) == lower(key) then
            local app = apps[rule]
            if app then
                cancelClose(rule)
                return closeWindows(app, rule)
            end
        end
    end
    return 0
end

function M.stop()
    stopped = true
    for _, rule in ipairs(rules) do
        cancelClose(rule)
    end
    if appWatcher then
        appWatcher:stop()
        appWatcher = nil
    end
    if windowFilter then
        pcall(function() windowFilter:unsubscribeAll() end)
        windowFilter = nil
    end
end

buildRules()

if cfg().enabled == false then
    log("已在配置中禁用")
    return M
end

if #rules == 0 then
    log("未配置任何应用（AutoCloseConfig.apps 为空）")
    return M
end

appWatcher = hs.application.watcher.new(function(_, eventType, appObj)
    handleAppEvent(eventType, appObj)
end)
appWatcher:start()

windowFilter = hs.window.filter.new(function(win)
    return not stopped and matchApp(read(win, "application"))
end)
windowFilter:subscribe(hs.window.filter.windowFocused, handleWindowFocused)
windowFilter:subscribe(hs.window.filter.windowCreated, handleWindowCreated)
windowFilter:subscribe(hs.window.filter.windowDestroyed, handleWindowDestroyed)

-- 配置加载时已经在后台运行的应用：补挂一次定时器（仅初始化时检查一次，不是轮询）
local apps = findApps()
for _, rule in ipairs(rules) do
    settleRule(rule, apps[rule])
end

local names = {}
for _, rule in ipairs(rules) do
    table.insert(names, string.format("%s=%gs", rule.key, rule.idleSeconds))
end
log("已启动 " .. table.concat(names, ", ") .. "（后台闲置后关闭窗口，不退出应用）")
