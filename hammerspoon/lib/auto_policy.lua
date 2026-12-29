-- ============================================
-- AutoPolicy：检测 → 调整 类模块的公共骨架
-- 把这类工具里重复的三件事收在一起：
--   1. 环境快照：屏幕构成（内置/外接）、是否合盖
--   2. 触发调度：屏幕变化、系统唤醒去抖后调用 apply(reason)
--   3. 异步工具：保留引用的 hs.task / 定时器，避免被 Lua GC 回收
-- 各工具只需要声明「检测什么、检测到后怎么调整」。
-- ============================================

AutoPolicy = AutoPolicy or {}

local M = AutoPolicy

-- ============================================
-- 异步执行（引用必须保住，否则回调可能被 GC 回收）
-- ============================================

local tasks = {}
local timers = {}

local async = {}
M.async = async

-- 创建、启动、超时和退出共用一次性回调，避免调用者永久停留在 busy 状态。
function async.run(path, args, cb, timeout)
    local task, watchdog, finished
    -- 仅使用静态模块标识和工具名，绝不记录参数、脚本正文或完整路径。
    local token
    if Performance and Performance.isEnabled() then
        local source = debug.getinfo(2, "S")
        local module = source and source.source:match("/lib/([%w_]+)%.lua$") or "async"
        token = Performance.taskStarted(module .. " · " .. (path:match("([^/]+)$") or "task"))
    end
    local function finish(code, out, err, timedOut)
        if finished then return end
        finished = true
        -- terminate 可能立即触发退出回调。先固定超时结果，避免把它记成正常退出。
        if timedOut then pcall(task.terminate, task) end
        if token then Performance.taskFinished(token, code == 0) end
        if task then tasks[task] = nil end
        async.cancel(watchdog)
        -- 主动释放回调闭包中的原生对象，避免积压到下次重载。
        local done = cb
        task, watchdog, cb, token = nil, nil, nil, nil
        done(code or -1, out or "", err or "")
    end

    local created, result = pcall(hs.task.new, path, finish, args)
    if not created or not result then
        finish(-1, "", created and ("无法创建任务 " .. path) or tostring(result))
        return nil
    end
    task = result
    tasks[task] = true
    local ok, started = pcall(task.start, task)
    if not ok or not started then
        finish(-1, "", ok and ("无法启动任务 " .. path) or tostring(started))
        return nil
    end
    if timeout and timeout > 0 and not finished then
        watchdog = async.after(timeout, function()
            watchdog = nil
            finish(-1, "", "任务超时 " .. path, true)
        end)
    end
    return task
end

-- stop 时回调可能已经排入主队列。取消和单次执行都先释放引用，使迟到的回调无效。
local function trackTimer(create, seconds, fn, repeating)
    local timer
    local function release()
        timers[timer] = nil
        timer, fn = nil, nil
    end
    timer = create(seconds, function(...)
        local callback = fn
        if not callback then return end
        if not repeating then release() end
        return callback(...)
    end)
    timers[timer] = release
    return timer
end

function async.after(seconds, fn)
    return trackTimer(hs.timer.doAfter, seconds, fn, false)
end

function async.every(seconds, fn)
    return trackTimer(hs.timer.doEvery, seconds, fn, true)
end

function async.cancel(timer)
    if not timer then return end
    local release = timers[timer]
    if release then release() end
    timer:stop()
end

-- ============================================
-- 环境快照：屏幕构成 + 合盖状态
-- ============================================

-- 内置屏名称随机型/系统语言不同
local builtinPatterns = { "built%-in", "color lcd", "retina display", "内建", "内置" }

function M.isBuiltinScreen(screen)
    if not screen then return false end
    local ok, name = pcall(screen.name, screen)
    if not ok or type(name) ~= "string" or not name:find("%S") then return nil end
    name = string.lower(name)
    for _, pattern in ipairs(builtinPatterns) do
        if name:find(pattern) then return true end
    end
    return false
end

-- 热插拔时原生接口也可能抛错，合盖查询结束时仍需通知本批所有等待者。
local function readScreens()
    local ok, screens = pcall(hs.screen.allScreens)
    if ok and type(screens) == "table" and #screens > 0 then return screens end
end

-- 唤醒时屏幕列表可能暂时为空，不能当作仅有内屏来写入偏好。
function M.screenMode()
    local screens = readScreens()
    if not screens then return nil end
    if #screens > 1 then return true end
    local builtin = M.isBuiltinScreen(screens[1])
    if builtin ~= nil then return not builtin end
end

function M.hasExternalScreen()
    return M.screenMode() == true
end

local LID_CACHE_SECONDS = 1
local lidClosedCache, lidCheckedAt, waiting

local function invalidateLid(sleeping)
    lidCheckedAt = nil
    if waiting then
        waiting.stale = true
        waiting.sleeping = sleeping
    end
end

local function cachedLid()
    if lidCheckedAt then
        local age = hs.timer.secondsSinceEpoch() - lidCheckedAt
        if age >= 0 and age < LID_CACHE_SECONDS then return lidClosedCache end
    end
end

local function rememberLid(out)
    -- ioreg 退出成功也可能缺少此项，不能把空读数、截断或非布尔值缓存为开盖。
    if type(out) ~= "string" then return nil end
    local value = out:match('"AppleClamshellState"[ \t]*=[ \t]*([^\r\n]*)')
    value = value and value:match("^(%S+)%s*$")
    if value ~= "Yes" and value ~= "No" then return nil end
    lidClosedCache = value == "Yes"
    lidCheckedAt = hs.timer.secondsSinceEpoch()
    return lidClosedCache
end

-- 保留控制台同步接口。-k 已定位包含该属性的节点，无需读取子树。
function M.lidClosed()
    local cached = cachedLid()
    if cached ~= nil then return cached end
    local out, ok, _, code = hs.execute("/usr/sbin/ioreg -r -k AppleClamshellState -d 1 2>/dev/null")
    if ok == false or (code and code ~= 0) then return nil end
    return rememberLid(out)
end

function M.snapshot()
    return {external = M.hasExternalScreen(), lidClosed = M.lidClosed()}
end

local function asyncSnapshot(external, closed)
    local snapshot = {external = external == true, lidClosed = external and closed or false,
        screensAvailable = external ~= nil}
    if external then snapshot.lidKnown = closed ~= nil end
    return snapshot
end

local function queryLid(retried)
    waiting.stale = nil
    async.run("/usr/sbin/ioreg", {"-r", "-k", "AppleClamshellState", "-d", "1"}, function(code, out)
        local external
        if not waiting.sleeping then external = M.screenMode() end
        -- 切屏前发出的查询不写入缓存。至多补查一次，持续切屏时交给下一轮去抖刷新。
        if waiting.stale and external and not retried then return queryLid(true) end
        local callbacks = waiting
        waiting = nil
        local closed
        if not callbacks.stale and code == 0 then closed = rememberLid(out) end
        for _, fn in ipairs(callbacks) do
            local ok, err = xpcall(fn, debug.traceback, asyncSnapshot(external, closed))
            if not ok then print("[AutoPolicy] " .. tostring(err)) end
        end
    end, 5)
end

-- 电池和 Night Shift 经常由同一屏幕事件触发，共享正在进行的查询。
function M.snapshotAsync(callback)
    if waiting then
        waiting[#waiting + 1] = callback
        return
    end
    -- 两项策略只关心合盖外接模式。无外接屏时不用查合盖，也不污染真实状态缓存。
    local external = M.screenMode()
    local cached = external and cachedLid()
    if not external or cached ~= nil then
        callback(asyncSnapshot(external, cached))
        return
    end
    waiting = {callback}
    queryLid()
end

-- ============================================
-- 策略对象：事件去抖后调用 apply
-- spec:
--   name        日志前缀
--   apply       function(policy, reason)，检测到变化后要做的调整
--   debounce    屏幕变化去抖秒数，默认 1.5
--   wakeDelay   系统唤醒后等待秒数，默认 3
--   poll        可选，额外兜底轮询间隔（秒）
--   watch       可选，function(policy)，注册其它事件源
--   onStop      可选，释放 watch 注册的监听器和策略私有资源
--   onManual    可选，进入手动模式时取消尚未完成的自动调整
--   onSleep     可选，睡眠前取消尚未完成的自动调整
--   watchScreens / watchWake  设为 false 可关闭对应事件源
--   onLoad      设为 false 可跳过启动时执行
-- ============================================

local Policy = {}
Policy.__index = Policy
local SCREEN_CHANGE = "屏幕变化"

function M.new(spec)
    local self = setmetatable({}, Policy)
    for key, value in pairs(spec or {}) do
        self[key] = value
    end
    self.name = self.name or "AutoPolicy"
    self.debounceSeconds = self.debounce or 1.5
    self.wakeSeconds = self.wakeDelay or 3
    return self
end

-- 菜单栏显隐、分辨率和屏幕排列均可能触发 screen.watcher。
-- 手动模式只比较显示器集合。唤醒期间暂时读不到屏幕时保留原状态。
local function displaySet()
    local screens = readScreens()
    if not screens then return end
    local ids = {}
    for _, screen in ipairs(screens) do
        -- 唤醒期间 UUID 可能短暂不可读。只有没有此接口的旧版本才使用数字 ID。
        local ok, id = pcall(screen.getUUID or screen.id or screen.name, screen)
        if not ok or not id or (type(id) == "string" and not id:find("%S")) then return nil end
        ids[#ids + 1] = tostring(id)
    end
    table.sort(ids)
    return table.concat(ids, ",")
end

function Policy:isManual()
    return self.manual == true
end

local function settled(self)
    return self.started and not self.sleeping and not self.pendingReason and not self.wakeTimer
end

function Policy:isReady()
    return settled(self) and not self:isManual()
end

function Policy:setManual(enabled)
    enabled = enabled == true
    if enabled == self:isManual() then return enabled end
    self.manual = enabled
    self.manualScreens = enabled and displaySet() or nil
    if enabled then
        if self.onManual then self:onManual() end
    else
        self:refresh("恢复自动")
    end
    return enabled
end

function Policy:refresh(reason)
    -- 唤醒等待与屏幕去抖可能重叠。由最后到期的计时器统一刷新，轮询也不抢跑。
    if not settled(self) or not self.apply then return end
    if self.manual then
        local screens = displaySet()
        if not screens then return end
        self.manualScreens = self.manualScreens or screens
        if screens == self.manualScreens then return end
        self.manual, self.manualScreens = false, nil
    end
    self:apply(reason or "手动刷新")
end

function Policy:debounced(reason)
    if not self.started or self.sleeping or not self.changeTimer then return end
    -- 已安排的切屏检查会读取最新供电状态。保留切屏原因，避免轮询提前接管或不断延期。
    if self.pendingReason == SCREEN_CHANGE and reason and reason ~= SCREEN_CHANGE then return end
    self.pendingReason = reason or SCREEN_CHANGE
    self.changeTimer:start()
end

function Policy:start()
    if self.started then return self end
    self.started = true
    local session = {}
    self.session = session

    self.changeTimer = hs.timer.delayed.new(self.debounceSeconds, function()
        if self.session ~= session or not self.pendingReason then return end
        local reason = self.pendingReason
        self.pendingReason = nil
        self:refresh(reason)
    end)

    if self.watchScreens ~= false then
        self.screenWatcher = hs.screen.watcher.new(function()
            if self.session ~= session or self.sleeping then return end
            invalidateLid()
            self:debounced()
        end)
        self.screenWatcher:start()
    end

    if self.watchWake ~= false then
        self.wakeWatcher = hs.caffeinate.watcher.new(function(eventType)
            if self.session ~= session then return end
            if eventType == hs.caffeinate.watcher.systemWillSleep then
                self.sleeping = true
                invalidateLid(true)
                self.changeTimer:stop()
                async.cancel(self.wakeTimer)
                self.pendingReason, self.wakeTimer = nil, nil
                if self.onSleep then self:onSleep() end
            elseif eventType == hs.caffeinate.watcher.systemDidWake then
                self.sleeping = false
                invalidateLid()
                async.cancel(self.wakeTimer)
                self.wakeTimer = async.after(self.wakeSeconds, function()
                    self.wakeTimer = nil
                    self:refresh("系统唤醒")
                end)
            end
        end)
        self.wakeWatcher:start()
    end

    if self.poll then
        self.pollTimer = async.every(self.poll, function()
            -- 供电等自定义事件可能不断重置去抖，轮询到期时接管这一次检查。
            if self.pendingReason and self.pendingReason ~= SCREEN_CHANGE and not self.wakeTimer
                and not self.manual then
                self.changeTimer:stop()
                self.pendingReason = nil
            end
            self:refresh("轮询")
        end)
    end

    if self.watch then
        self:watch()
    end

    if self.onLoad ~= false then
        self:refresh("启动")
    end

    return self
end

function Policy:stop()
    if self.started == false then return end
    self.started = false
    self.session, self.sleeping, self.pendingReason = nil, nil, nil
    if self.onStop then self:onStop() end
    if self.changeTimer then self.changeTimer:stop() end
    if self.screenWatcher then self.screenWatcher:stop() end
    if self.wakeWatcher then self.wakeWatcher:stop() end
    async.cancel(self.wakeTimer)
    async.cancel(self.pollTimer)
    self.wakeTimer = nil
    self.pollTimer = nil
end
