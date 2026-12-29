-- ============================================
-- 连接指定 Wi-Fi 或指定有线网络时自动打开蓝牙
-- 依赖 blueutil（brew install blueutil）
-- macOS 14+ 读取 SSID 需授予 Hammerspoon 定位权限
-- ============================================

local log = require("feedback").logger("BluetoothAutoOn")

BluetoothAutoOn = BluetoothAutoOn or WifiBluetooth or {}
_G.WifiBluetooth = BluetoothAutoOn  -- 兼容原控制台接口

local config = {
    -- 匹配的 SSID（Lua 模式，按小写比较），例如 ResNet / ResNet-5G / ResNet-2.4G
    ssidPatterns = { "^resnet", "^tp%-link_1145$" },
    -- 匹配的有线网络 IPv4 网段（Lua 模式），例如当前路由器分配的 192.168.8.x
    wiredPatterns = { "^192%.168%.8%." },
    delay = 3,                       -- 检测到连接后等待几秒，等网络稳定
    checkOnLoad = true,              -- 加载配置时若已连上目标网络也检查一次
    wiredPollInterval = 300,         -- 补查可能遗漏的网络事件（秒）
    blueutil = "/opt/homebrew/bin/blueutil",
}

local function ssidMatches(ssid)
    if not ssid then return false end
    local name = string.lower(ssid)
    for _, pattern in ipairs(config.ssidPatterns) do
        if name:find(pattern) then return true end
    end
    return false
end

local async = AutoPolicy.async
local M = BluetoothAutoOn
if M.stopWatching then M.stopWatching() end
local stopped, pending, paused
local settingsOpened = false

local function openBluetoothSettings()
    if settingsOpened then return end
    settingsOpened = true
    async.run("/usr/bin/open", {"x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"},
        function() end, 5)
end

local function isPermissionError(out)
    out = string.lower(out or "")
    return out:find("bluetooth api", 1, true) ~= nil or out:find("access", 1, true) ~= nil
end

local function reportError(action, detail)
    if isPermissionError(detail) then
        notify("自动蓝牙未执行", "请在 系统设置 > 隐私与安全性 > 蓝牙 中允许 Hammerspoon")
        openBluetoothSettings()
    else
        notify(action .. "蓝牙失败", "请检查 blueutil 和蓝牙状态")
    end
end

local function currentSSID()
    return hs.wifi.currentNetwork()
end

-- 后续确认已知接口时只查这块网卡，无需再次枚举 Wi-Fi 和其它网络接口。
local function wiredMatches(ifName)
    local ok, details = pcall(hs.network.interfaceDetails, ifName)
    if not ok or not (details and details.Link and details.Link.Active and details.IPv4) then return false end
    for _, ip in ipairs(details.IPv4.Addresses or {}) do
        for _, pattern in ipairs(config.wiredPatterns) do
            if ip:find(pattern) then return true end
        end
    end
    return false
end

-- 有线网络没有 SSID，改用 IPv4 网段判断；返回匹配的活动接口名
local function currentWired(wifi)
    wifi = wifi or hs.wifi.interfaceDetails()
    local wifiDevice = wifi and wifi.interface or "en0"

    for _, ifName in ipairs(hs.network.interfaces() or {}) do
        if ifName ~= wifiDevice and wiredMatches(ifName) then return ifName end
    end
end

local lastSSID = currentSSID()
log("启动时读取到 Wi-Fi " .. tostring(lastSSID))

-- 启动时共用一次 Wi-Fi 查询；延迟执行和事件回调仍读取实时信息。
local startupWifi = hs.wifi.interfaceDetails() or {}
if startupWifi.power and lastSSID == nil then
    log("无法读取当前 Wi-Fi 名称，Hammerspoon 缺少定位权限；请在 系统设置 > 隐私与安全性 > 定位服务 中允许 Hammerspoon")
end
local lastWired = currentWired(startupWifi)
log("启动时读取到有线网络 " .. tostring(lastWired))

-- 每轮只确认触发它的网络。断线后，不能把两个 nil 当成仍连着原接口。
local function connected(request)
    if pending ~= request then return end
    if request.wired and wiredMatches(request.wired) then return "有线网络 (" .. request.wired .. ")" end
    if request.ssid and currentSSID() == request.ssid then return request.ssid end
    pending = nil
end

local function enableBluetooth(request)
    if not connected(request) then return end
    async.run(config.blueutil, {"--power"}, function(code, out, err)
        if not connected(request) then return end
        local power = out:match("^%s*([01])%s*$")
        if code ~= 0 or not power then
            pending = nil
            return reportError("读取", out .. err)
        end
        if power == "1" then pending = nil return end
        async.run(config.blueutil, {"-p", "1"}, function(status, result, errorText)
            local label = connected(request)
            if not label then return end
            pending = nil
            if status == 0 then
                notify("已连接 " .. label, "蓝牙已自动打开")
            else
                reportError("打开", result .. errorText)
            end
        end, 8)
    end, 5)
end

-- 两个接口同时接入只查一次。新连接替换进行中的请求，旧回调不能再打开蓝牙。
local function checkAndEnable(ssid, wired)
    if pending then
        async.cancel(pending.timer)
        ssid = ssid or pending.ssid
        wired = wired or pending.wired
    end
    local request = {ssid = ssid, wired = wired}
    pending = request
    request.timer = async.after(config.delay, function()
        request.timer = nil
        enableBluetooth(request)
    end)
end

-- 同名网络可能已重新连上，但新事件尚在去抖。断开的那一轮不能沿用新连接。
local function disconnected(source)
    if not pending then return end
    pending[source] = nil
    if not pending.ssid and not pending.wired then
        async.cancel(pending.timer)
        pending = nil
    end
end

local function handleWifiChange()
    if stopped or paused then return end
    local ssid = currentSSID()
    if ssid == lastSSID then return end

    local previous = lastSSID
    lastSSID = ssid

    if not ssidMatches(ssid) then
        disconnected("ssid")
        log("Wi-Fi 切换 " .. tostring(previous) .. " → " .. tostring(ssid))
        return
    end

    log("Wi-Fi 切换 " .. tostring(previous) .. " → " .. ssid)
    checkAndEnable(ssid)
end

local function handleWiredChange()
    if stopped or paused then return end
    local ifName = currentWired()
    if ifName == lastWired then return end

    local previous = lastWired
    lastWired = ifName

    if not ifName then
        disconnected("wired")
        log("有线网络断开 " .. tostring(previous) .. " → nil")
        return
    end

    log("有线网络接入 " .. tostring(previous) .. " → " .. ifName)
    checkAndEnable(nil, ifName)
end

function M.stopWatching()
    if stopped then return end
    stopped = true
    if pending then async.cancel(pending.timer) end
    pending, paused = nil, nil
    for _, key in ipairs({"watcher", "wiredTimer", "wiredStore", "wiredDebounce", "powerWatcher"}) do
        if M[key] then M[key]:stop() M[key] = nil end
    end
end

M.watcher = hs.wifi.watcher.new(handleWifiChange)
M.watcher:start()

-- 一次插拔通常同时改变 Link 和 IPv4，合并连续通知。
M.wiredDebounce = hs.timer.delayed.new(0.5, handleWiredChange)
local watching, store = pcall(function()
    return hs.network.configuration.open()
        :monitorKeys({"State:/Network/Interface/[^/]+/Link", "State:/Network/Interface/[^/]+/IPv4"}, true)
        :setCallback(function() if not stopped and not paused then M.wiredDebounce:start() end end)
        :start()
end)
M.wiredStore = watching and store or nil
if not M.wiredStore then log("网络事件监听不可用，切换到轮询") end
M.wiredTimer = hs.timer.doEvery(M.wiredStore and config.wiredPollInterval or 5,
    handleWiredChange)

-- 睡眠使进行中的查询失效。唤醒时仅重试被打断的操作及新增连接。
local power = hs.caffeinate and hs.caffeinate.watcher
if power then
    M.powerWatcher = power.new(function(event)
        if stopped then return end
        if event == power.systemWillSleep and not paused then
            paused = pending or {}
            pending = nil
            async.cancel(paused.timer)
            M.wiredDebounce:stop()
        elseif event == power.systemDidWake then
            local previous = paused
            paused = nil
            if previous and (previous.ssid or previous.wired) then checkAndEnable(previous.ssid, previous.wired) end
            handleWifiChange()
            handleWiredChange()
        end
    end):start()
end

if config.checkOnLoad then
    local ssid = ssidMatches(lastSSID) and lastSSID
    if ssid or lastWired then checkAndEnable(ssid, lastWired) end
end

log("已启动 连接 " .. table.concat(config.ssidPatterns, " / ") ..
    " Wi-Fi 或 " .. table.concat(config.wiredPatterns, " / ") .. " 有线网段时自动打开蓝牙")
