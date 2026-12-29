-- 外接屏只在全屏时隐藏菜单栏，内置屏始终自动隐藏。
-- System Events 在 Hammerspoon 已有的自动化权限下即时应用设置。
local log = require("feedback").logger("MenuBarAutoHide")

MenuBarAutoHide = MenuBarAutoHide or {}
local async = AutoPolicy.async
local permissionWarned = false

local function currentAutoHide(done)
    local ok, res = hs.osascript.applescript(
        'tell application "System Events" to get autohide menu bar of dock preferences')
    if ok and type(res) == "boolean" then return done(res) end
    async.run("/usr/bin/defaults", {"read", ".GlobalPreferences", "_HIHideMenuBar"},
        function(code, out)
            if code ~= 0 and code ~= 1 then
                log("读取菜单栏偏好失败")
                return done(nil)
            end
            done(out:match("^%s*1%s*$") ~= nil)
        end, 3)
end

local function setAutoHide(hide)
    local ok, _, err = hs.osascript.applescript(string.format(
        'tell application "System Events" to set autohide menu bar of dock preferences to %s',
        tostring(hide)))
    if ok then return true end

    log("AppleScript 设置失败 " .. hs.inspect(err))
    local _, saved = hs.execute(
        "defaults write .GlobalPreferences _HIHideMenuBar -bool " .. tostring(hide))
    if not permissionWarned then
        permissionWarned = true
        notify("菜单栏自动隐藏未立即生效",
            "请在 系统设置 > 隐私与安全性 > 自动化 中允许 Hammerspoon 控制 System Events")
    end
    return saved
end

local VERIFY_DELAYS = {1, 1.5, 3, 4.5, 6}

local function cancelRequest(self)
    self.request = nil
    async.cancel(self.verifyTimer)
    self.verifyTimer = nil
    if self.appTimer then self.appTimer:stop() end
end

local function reset(self)
    cancelRequest(self)
    self.verifyAttempts = nil
end

local function apply(self, reason)
    local external = AutoPolicy.screenMode()
    -- 写显隐偏好本身也可能产生同屏变化。沿用已排好的复查，避免每次都从首次写入开始。
    if self.verifyTimer and external == self.lastExternal then return end
    cancelRequest(self)
    if external ~= self.lastExternal then self.verifyAttempts = nil end
    -- 唤醒后枚举可能晚于系统事件。上次有屏幕、这次读空时只补查一次。
    if external == nil and self.lastExternal ~= nil then self:debounced() end
    self.lastExternal = external
    if external == nil then return end

    local request = {}
    self.request = request
    local function finishRead()
        if self.request ~= request then return false end
        self.request = nil
        if not self:isReady() then return false end
        if request.appPending then self.appTimer:start() end
        return true
    end

    local function reconcile(hidden, changeFullscreen)
        if not finishRead() or hidden == nil then return end
        local hide = not external
        local changeHide = hidden ~= hide
        if not changeHide and not changeFullscreen then
            self.verifyAttempts = nil
            return
        end
        -- System Events 可能还在等待授权，写入前再确认屏幕模式。
        if AutoPolicy.screenMode() ~= external then
            self:debounced("屏幕变化")
            return
        end

        local attempt = (self.verifyAttempts or 0) + 1
        local delay = VERIFY_DELAYS[attempt]
        if not delay then
            log(reason .. " 菜单栏设置仍未生效，停止重试")
            return
        end
        local changed = false
        if changeFullscreen then
            local _, saved = hs.execute(
                "defaults write .GlobalPreferences AppleMenuBarVisibleInFullscreen -bool false")
            changed = saved
            if not saved then log("写入全屏菜单栏偏好失败") end
        end
        if changeHide and setAutoHide(hide) then
            changed = true
            log(reason .. " 菜单栏改为 " .. (hide and "Always" or "In Full Screen Only"))
            if ScreenFrame and ScreenFrame.menuBarChanged then
                ScreenFrame.menuBarChanged()
            elseif WindowProfile and WindowProfile.initialRecorded then
                WindowProfile.scheduleReapply(0.8)
            end
        end
        if not changed then return end

        -- 重试必须重新取屏幕构成，不能捕获之前的 hide 值反复写回。
        self.verifyAttempts = attempt
        self.verifyTimer = async.after(delay, function()
            self.verifyTimer = nil
            if self:isReady() then apply(self, reason) end
        end)
    end

    -- 一轮只读一次全屏偏好。切屏或更新请求后，正在执行的查询结果直接丢弃。
    async.run("/usr/bin/defaults", {"read", ".GlobalPreferences", "AppleMenuBarVisibleInFullscreen"},
        function(code, out)
            if self.request ~= request or not self:isReady() then return end
            if code ~= 0 and code ~= 1 then
                finishRead()
                log("读取全屏菜单栏偏好失败")
                return
            end
            -- 缺少此键时也显式设为 false，避免外接屏落到 Never。
            local changeFullscreen = not out:match("^%s*0%s*$")
            currentAutoHide(function(hidden) reconcile(hidden, changeFullscreen) end)
        end, 3)
end

local policy = AutoPolicy.new({
    name = "MenuBarAutoHide",
    debounce = 0.8, -- 早于 WindowProfile 的 1.2 秒重排
    wakeDelay = 3,
    watch = function(self)
        local session = self.session
        self.appTimer = hs.timer.delayed.new(0.6, function()
            -- 已安排的写后复查也会读取当前偏好。不要因应用切换重复检查或重置重试次数。
            if self.session ~= session or not self:isReady() or self.verifyTimer then return end
            -- 慢查询可能覆盖多次应用切换，等它完成再补查一次，避免旧请求反复作废。
            if self.request then self.request.appPending = true; return end
            self:refresh("前台应用切换")
        end)
        self.appWatcher = hs.application.watcher.new(function(_, event)
            if self.session == session and event == hs.application.watcher.activated
                and self:isReady() and not self.verifyTimer then
                self.appTimer:start()
            end
        end)
        self.appWatcher:start()

        -- 启动时只补看屏幕列表；构成没变就不再启动 defaults 和 System Events。
        self.startupTimers = {}
        for i, delay in ipairs({2, 6, 12}) do
            self.startupTimers[i] = async.after(delay, function()
                self.startupTimers[i] = nil
                if self:isReady() and AutoPolicy.screenMode() ~= self.lastExternal then
                    self:refresh("启动补检")
                end
            end)
        end
    end,
    onManual = reset,
    onSleep = reset,
    onStop = function(self)
        reset(self)
        if self.appWatcher then self.appWatcher:stop() end
        for _, timer in pairs(self.startupTimers or {}) do async.cancel(timer) end
    end,
    apply = apply,
})

MenuBarAutoHide.policy = policy

function MenuBarAutoHide.setManual(enabled) return policy:setManual(enabled) end
function MenuBarAutoHide.isManual() return policy:isManual() end

function MenuBarAutoHide.init()
    policy:start()
end

MenuBarAutoHide.init()
