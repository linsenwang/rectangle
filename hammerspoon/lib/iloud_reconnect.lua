-- ============================================
-- iLoud Micro-Monitor：首次连接音量过小时的自动修复
-- 现象：音箱上电后主动连 Mac 时，AVRCP 绝对音量握手会偶发失败，
--       CoreAudio 退回软件音量（约 -35 dB），听感特别小；
--       手动断开再连接一次就恢复正常。
-- 原因：绝对音量的能力查询只在建立连接时做一次，失败后 macOS 不会重试，
--       也没有开关能让它改回"音量交给音箱"；老款 iLoud 没有 USB，升级不了固件。
--       所以要真正修好，只能重新建立一次 AVRCP 连接。
-- 做法：iLoud 输出设备出现后，由 Mac 侧 blueutil 断开再连一次
--       （Mac 发起的连接握手正常）。每次连接最多一次，带冷却，不会反复断。
-- 不做"先判断再修"：判断只能翻 bluetoothd 日志，而 log show 对新日志有几十秒
--       延迟，等拿到结论时声音已经小半天了。
-- 依赖：blueutil（brew install blueutil）
-- 快捷键：Ctrl+Option+Cmd+B 手动重连
-- ============================================

local log = require("feedback").logger("IloudReconnect")

IloudReconnect = IloudReconnect or IloudFix or {}
_G.IloudFix = IloudReconnect  -- 兼容原控制台接口

local config = {
    namePattern = "iLoud Micro%-Monitor",   -- 输出设备名（Lua 模式匹配）
    address = "eb-06-ef-26-47-19",          -- 蓝牙地址（blueutil 格式）
    blueutil = "/opt/homebrew/bin/blueutil",

    fallbackInterval = 30, -- 仅在音频监听器被占用或启动失败时轮询
    actionDelay = 1.5,     -- 设备出现后等多久动手，让 A2DP 先起流，避免抢断失败
    reconnectGap = 4,      -- 断开后等多久再连，太短音箱来不及接受新连接
    connectRetries = 3,    -- 连接失败的重试次数
    retryGap = 3,          -- 重试间隔
    cooldown = 90,         -- 两次重连的最小间隔，也用来忽略自己重连引起的变化
    notifyOnFix = false,   -- 重连成功是否发通知（默认只在日志里记一笔）
}

-- ============================================
-- 异步执行与定时器：统一走 AutoPolicy.async（内部保留引用，避免被 GC 回收）
-- ============================================

local async = AutoPolicy.async
local run, after = async.run, async.after

-- CoreAudio 切换设备时可能暂时读不到列表或名称。未知不代表设备已断开。
local function devicePresent()
    local ok, devices = pcall(function() return hs.audiodevice.allOutputDevices() end)
    if not ok or type(devices) ~= "table" then return nil end
    local complete = true
    for _, device in ipairs(devices) do
        local okName, name = pcall(function() return device:name() end)
        if not okName or type(name) ~= "string" or name == "" then
            complete = false
        elseif name:find(config.namePattern) then
            return true
        end
    end
    if complete then return false end
end

-- ============================================
-- 断开重连
-- ============================================

-- 重建监听器时允许已发出的断开继续完成重连，共用忙碌和冷却状态。
local state = IloudReconnect._state or {busy = false, lastFixAt = 0}
IloudReconnect._state = state

local function connect(attemptsLeft)
    run(config.blueutil, {"--connect", config.address}, function(code, out, err)
        if code == 0 then
            state.busy = false
            log("已由 Mac 侧重连")
            if config.notifyOnFix then
                notify("iLoud 已自动重连", "首次连接音量异常，已修复")
            end
            return
        end

        local detail = (err ~= "" and err or out):gsub("%s+$", "")
        if attemptsLeft > 0 then
            log("连接失败（" .. detail .. "），" .. config.retryGap .. " 秒后重试")
            after(config.retryGap, function() connect(attemptsLeft - 1) end)
            return
        end

        state.busy = false
        log("重连失败 " .. detail)
        notify("iLoud 自动重连失败", "音箱没连上，请手动连接一次")
    end, 15)
end

local function reconnect(reason, force)
    if state.busy then
        log("正在重连，忽略本次触发")
        return
    end
    local now = os.time()
    if not force and now - state.lastFixAt < config.cooldown then
        log("距上次重连不足 " .. config.cooldown .. " 秒，本次跳过")
        return
    end

    state.busy = true
    state.lastFixAt = now
    log("开始重连 " .. reason)

    run(config.blueutil, {"--disconnect", config.address}, function()
        after(config.reconnectGap, function()
            connect(config.connectRetries)
        end)
    end, 10)
end

function IloudReconnect.reconnect()
    reconnect("手动触发", true)
end

-- ============================================
-- CoreAudio 的设备列表监听器是进程共享的，避免替换其他模块的回调。
-- ============================================

local watcher = hs.audiodevice.watcher
if IloudReconnect.stopWatching then IloudReconnect.stopWatching() end
local stopped, sleeping = false, false

local function checkDevice()
    if stopped or sleeping then return end
    local present = devicePresent()
    if present == nil or present == state.present then return end
    local previous = state.present
    state.present = present
    if previous == nil then return end  -- 启动时查询失败，首次有效结果只作为基准。
    async.cancel(IloudReconnect.pendingAction)
    IloudReconnect.pendingAction = nil
    if not present then
        log("iLoud 输出设备已移除")
        return
    end
    if state.busy then return end
    log("iLoud 输出设备已出现，准备由 Mac 侧重连")
    -- 只给已确认的新连接补查一次。启动时已连接的音箱不走这里。
    local retried = false
    local function confirm()
        IloudReconnect.pendingAction = nil
        if stopped or sleeping or state.busy then return end
        local ready = devicePresent()
        if ready == nil then
            if not retried then
                retried = true
                IloudReconnect.pendingAction = after(config.actionDelay, confirm)
            end
            return
        end
        state.present = ready
        if ready then reconnect("新连接", false) end
    end
    IloudReconnect.pendingAction = after(config.actionDelay, confirm)
end

local checkTimer = hs.timer.delayed.new(0.2, checkDevice)
local function deviceChanged(event)
    if stopped or sleeping then return end
    if event == "dev#" or event == "dOut" or event == "sOut" then checkTimer:start() end
end

function IloudReconnect.stopWatching()
    if stopped then return end
    stopped = true
    if IloudReconnect.watching then watcher.setCallback(nil) end
    if IloudReconnect.powerWatcher then
        IloudReconnect.powerWatcher:stop()
        IloudReconnect.powerWatcher = nil
    end
    checkTimer:stop()
    async.cancel(IloudReconnect.pollTimer)
    async.cancel(IloudReconnect.pendingAction)
    IloudReconnect.watching, IloudReconnect.pollTimer, IloudReconnect.pendingAction = false, nil, nil
end

-- 休眠时放弃尚未执行的断开。已经断开的音箱继续完成重连。
local power = hs.caffeinate and hs.caffeinate.watcher
if power then
    IloudReconnect.powerWatcher = power.new(function(event)
        if stopped then return end
        if event == power.systemWillSleep then
            sleeping = true
            checkTimer:stop()
            async.cancel(IloudReconnect.pendingAction)
            IloudReconnect.pendingAction = nil
        elseif event == power.systemDidWake then
            sleeping = false
            checkTimer:start()
        end
    end):start()
end

-- 启动时已经在连的不动它，避免每次重载配置都断一次。
state.present = devicePresent()
if watcher and not watcher.isRunning() then
    watcher.setCallback(deviceChanged)
    watcher.start()
    IloudReconnect.watching = watcher.isRunning()
    if not IloudReconnect.watching then watcher.setCallback(nil) end
end
if not IloudReconnect.watching then
    log("音频监听不可用，改用低频检查")
    IloudReconnect.pollTimer = async.every(config.fallbackInterval, checkDevice)
end

Shortcuts.bind("speaker", function()
    IloudReconnect.reconnect()
end)

log("已启动 连接后自动重连一次 手动重连 %s", Shortcuts.get("speaker").label)
