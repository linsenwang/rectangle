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

local function enableBluetooth(label, stillConnected)
    async.run(config.blueutil, {"--power"}, function(code, out, err)
        if not stillConnected() then return end
        local power = out:match("^%s*([01])%s*$")
        if code ~= 0 or not power then
            reportError("读取", out .. err)
            return
        end
        if power == "1" then return end
        async.run(config.blueutil, {"-p", "1"}, function(status, result, errorText)
            if status == 0 then
                notify("已连接 " .. label, "蓝牙已自动打开")
            else
                reportError("打开", result .. errorText)
            end
        end, 8)
    end, 5)
end

local function currentSSID()
    return hs.wifi.currentNetwork()
end

local function ipMatches(ip)
    for _, pattern in ipairs(config.wiredPatterns) do
        if ip:find(pattern) then return true end
    end
    return false
end

-- 有线网络没有 SSID，改用 IPv4 网段判断；返回匹配的活动接口名
local function currentWired()
    local wifiDevice = "en0"
    local wifi = hs.wifi.interfaceDetails()
    if wifi and wifi.interface then wifiDevice = wifi.interface end

    for _, ifName in ipairs(hs.network.interfaces() or {}) do
        if ifName ~= wifiDevice then
            local details = hs.network.interfaceDetails(ifName)
            local addresses = details and details.IPv4 and details.IPv4.Addresses
            if details and details.Link and details.Link.Active and addresses then
                for _, ip in ipairs(addresses) do
                    if ipMatches(ip) then return ifName end
                end
            end
        end
    end
end

local function wifiPowered()
    local details = hs.wifi.interfaceDetails()
    return details and details.power == true
end

local ssidPermissionWarned = false

-- macOS 14+ 读取 SSID 需要定位权限；缺权限时 currentNetwork() 恒为 nil
local function checkSSIDAccess()
    if ssidPermissionWarned or not wifiPowered() then return end
    if currentSSID() ~= nil then return end
    ssidPermissionWarned = true
    log("无法读取当前 Wi-Fi 名称，Hammerspoon 缺少定位权限；请在 系统设置 > 隐私与安全性 > 定位服务 中允许 Hammerspoon")
end

-- 延迟执行前再次确认仍连着目标网络，避免刚连上又切走时误开
-- 必须保留 timer 引用，否则配置重载时的 GC 会把它回收，回调不会执行
local pendingTimer

local function checkAndEnable(label, stillConnected)
    AutoPolicy.async.cancel(pendingTimer)
    pendingTimer = AutoPolicy.async.after(config.delay, function()
        pendingTimer = nil
        if stillConnected() then
            enableBluetooth(label, stillConnected)
        else
            log("等待期间已离开 " .. label .. "，跳过")
        end
    end)
end

local lastSSID = currentSSID()
log("启动时读取到 Wi-Fi " .. tostring(lastSSID))

local lastWired = currentWired()
log("启动时读取到有线网络 " .. tostring(lastWired))

local function handleWifiChange()
    local ssid = currentSSID()
    if ssid == lastSSID then return end

    local previous = lastSSID
    lastSSID = ssid

    if not ssidMatches(ssid) then
        log("Wi-Fi 切换 " .. tostring(previous) .. " → " .. tostring(ssid))
        return
    end

    log("Wi-Fi 切换 " .. tostring(previous) .. " → " .. ssid)
    checkAndEnable(ssid, function()
        return ssidMatches(currentSSID())
    end)
end

local function handleWiredChange()
    local ifName = currentWired()
    if ifName == lastWired then return end

    local previous = lastWired
    lastWired = ifName

    if not ifName then
        log("有线网络断开 " .. tostring(previous) .. " → nil")
        return
    end

    log("有线网络接入 " .. tostring(previous) .. " → " .. ifName)
    local label = "有线网络 (" .. ifName .. ")"
    checkAndEnable(label, function()
        return currentWired() == ifName
    end)
end

if BluetoothAutoOn.watcher then
    BluetoothAutoOn.watcher:stop()
end

BluetoothAutoOn.watcher = hs.wifi.watcher.new(handleWifiChange)
BluetoothAutoOn.watcher:start()

if BluetoothAutoOn.wiredTimer then
    BluetoothAutoOn.wiredTimer:stop()
end

-- 一次插拔通常同时改变 Link 和 IPv4，合并连续通知。
if BluetoothAutoOn.wiredStore then BluetoothAutoOn.wiredStore:stop() end
if BluetoothAutoOn.wiredDebounce then BluetoothAutoOn.wiredDebounce:stop() end
BluetoothAutoOn.wiredDebounce = hs.timer.delayed.new(0.5, handleWiredChange)
local watching, store = pcall(function()
    return hs.network.configuration.open()
        :monitorKeys({"State:/Network/Interface/[^/]+/Link", "State:/Network/Interface/[^/]+/IPv4"}, true)
        :setCallback(function() BluetoothAutoOn.wiredDebounce:start() end)
        :start()
end)
BluetoothAutoOn.wiredStore = watching and store or nil
if not BluetoothAutoOn.wiredStore then log("网络事件监听不可用，切换到轮询") end
BluetoothAutoOn.wiredTimer = hs.timer.doEvery(BluetoothAutoOn.wiredStore and config.wiredPollInterval or 5,
    handleWiredChange)

if config.checkOnLoad then
    if ssidMatches(lastSSID) then
        checkAndEnable(lastSSID, function()
            return ssidMatches(currentSSID())
        end)
    end
    if lastWired then
        checkAndEnable("有线网络 (" .. lastWired .. ")", function()
            return currentWired() == lastWired
        end)
    end
end

checkSSIDAccess()

log("已启动 连接 " .. table.concat(config.ssidPatterns, " / ") ..
    " Wi-Fi 或 " .. table.concat(config.wiredPatterns, " / ") .. " 有线网段时自动打开蓝牙")
