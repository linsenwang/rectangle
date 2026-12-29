-- ============================================
-- 修正 hs.screen:frame() 在菜单栏自动隐藏状态切换后的滞后
--
-- macOS 不会在菜单栏显示/隐藏状态变化后立刻刷新 Hammerspoon 进程里的
-- NSScreen.visibleFrame，hs.screen:frame() 可能长时间沿用旧值
-- （菜单栏已经收起，却仍然按 y=25、h-25 返回；反过来也一样）。
-- 所有按 screen:frame() 摆放的窗口就会继续用「上一次」的可用高度：
-- 菜单栏收起时顶部留一条空带，或者窗口钻到菜单栏下面。
--
-- 这里用一次独立的 AppKit 查询（新起的 osascript 进程读到的 visibleFrame
-- 一定是当前值）建立可用区域缓存，并替换 hs.screen:frame()。
-- 布局代码仍然照常调用 screen:frame()，不需要改。
--
-- 需要刷新的时机只有：菜单栏自动隐藏状态切换、插拔显示器/改分辨率、
-- 系统唤醒、手动改菜单栏或 Dock 设置。前两者由 MenuBarAutoHide 和
-- 屏幕监听主动刷新，最后一种由低频兜底检查覆盖。
-- ============================================

local log = require("feedback").logger("ScreenFrame")

ScreenFrame = ScreenFrame or {}

local M = ScreenFrame

local mt = hs.getObjectMetatable("hs.screen")
local originalFrame = mt and mt.frame
if not originalFrame then
    log("无法取得 hs.screen 元表，跳过可用区域修正")
    return
end

local cache, screenCount = {}, 0  -- screenId -> 可用区域和当时的完整屏幕边界
local async = AutoPolicy.async
local cacheAt = -math.huge
local querying = false
local pending, retryTimer, scheduled, sleeping
local menuTimers = {}

-- 必须起一个独立的 osascript 进程：hs.osascript.javascript 是在
-- Hammerspoon 进程内用 NSAppleScript 跑的，读到的 NSScreen 值和
-- hs.screen:frame() 一样是旧的；新进程拿到的才是当前真实值。
-- left/top 是 visibleFrame 相对该屏幕 fullFrame 左上角的内缩量
-- （AppKit 坐标原点在左下，所以 top 用屏幕顶边减可见区域顶边）。
local QUERY_JS = [[
ObjC.import("AppKit");
var screens = $.NSScreen.screens;
var result = [];
for (var i = 0; i < screens.count; i++) {
    var s = screens.objectAtIndex(i);
    var f = s.frame;
    var v = s.visibleFrame;
    result.push({
        id: s.deviceDescription.objectForKey("NSScreenNumber").intValue,
        fullW: f.size.width, fullH: f.size.height,
        left: v.origin.x - f.origin.x,
        top: (f.origin.y + f.size.height) - (v.origin.y + v.size.height),
        w: v.size.width,
        h: v.size.height
    });
}
JSON.stringify(result);
]]

local function sameRect(a, b)
    return a and b and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
end

mt.frame = function(self)
    local rect = cache[self:id()]
    if rect then
        return hs.geometry.rect(rect.x, rect.y, rect.w, rect.h)
    end
    return originalFrame(self)
end

M.installed = true

-- 只有屏幕 ID、分辨率和当前屏幕列表全部匹配才整体替换缓存。
-- 查询失败保留已有的可用区域，屏幕构成发生变化时另行清空。
local function updateCache(out)
    local list = hs.json.decode(out)
    local screens = hs.screen.allScreens()
    if type(list) ~= "table" or #list == 0 or #list ~= #screens then return nil end
    local byId = {}
    for _, screen in ipairs(screens) do byId[screen:id()] = screen end

    local nextCache, changed = {}, false
    for _, item in ipairs(list) do
        local screen = byId[item.id]
        if not screen then return nil end
        byId[item.id] = nil
        local full = screen:fullFrame()
        if full.w ~= item.fullW or full.h ~= item.fullH
            or not (item.left >= 0 and item.w > 0 and item.left + item.w <= full.w)
            or not (item.top >= 0 and item.h > 0 and item.top + item.h <= full.h) then return nil end
        local rect = {
            x = full.x + item.left, y = full.y + item.top,
            w = item.w, h = item.h, full = full,
        }
        if not sameRect(cache[item.id], rect) then changed = true end
        nextCache[item.id] = rect
    end
    for id in pairs(cache) do
        if not nextCache[id] then changed = true end
    end
    cache, screenCount, cacheAt = nextCache, #screens, hs.timer.secondsSinceEpoch()
    return changed
end

-- pending 同时保存这次查询完成后要做的事。同一轮请求共用一个进程。
-- 查询中若收到切屏事件，原请求失效，只在旧进程退出后运行最新请求。
local function query()
    local request = pending
    querying = true
    async.run("/usr/bin/osascript", {"-l", "JavaScript", "-e", QUERY_JS}, function(code, out)
        querying = false
        if request ~= pending then
            if pending then query() end
            return
        end
        pending = nil

        local ok, changed
        if code == 0 then ok, changed = pcall(updateCache, out) end
        if not ok or changed == nil then
            if request.attempt < 2 then
                retryTimer = async.after(request.attempt + 1, function()
                    retryTimer = nil
                    M.refresh(true, request.reason, request.reapply, request.attempt + 1)
                end)
            else
                log("可用区域查询失败，保留上次有效结果")
            end
            return
        end
        if changed and EdgeDock and EdgeDock.refreshDisplay then
            EdgeDock.refreshDisplay()
        end
        -- 显示器变化时 WindowProfile 自带 1.2 秒去抖，不要把重排提前到菜单栏变化之前。
        if (changed or request.reapply) and WindowProfile and WindowProfile.initialRecorded
            and not WindowProfile.pending then
            log(request.reason .. " 按真实可用区域重排窗口")
            WindowProfile.scheduleReapply(0.2)
        end
    end, 5)
end

function M.refresh(force, reason, reapply, attempt)
    if sleeping then return end
    if not force then
        local age = hs.timer.secondsSinceEpoch() - cacheAt
        if age >= 0 and age < 0.5 then return end
    end
    -- 启动校正、轮询或菜单栏补检恰好遇到切屏时，一并等到屏幕稳定再查询。
    local request = scheduled or pending
    if request then
        request.reapply = request.reapply or reapply
        return
    end
    async.cancel(retryTimer)
    retryTimer = nil
    pending = {reason = reason or "刷新", reapply = reapply, attempt = attempt or 0}
    if not querying then query() end
end

-- 过渡时每分钟检查，等应用放开窗口高度限制；平稳后每五分钟补查手动设置。
local settlingUntil = 0
local function settling()
    return hs.timer.secondsSinceEpoch() < settlingUntil
end

local function schedulePoll()
    if sleeping then return end
    async.cancel(M.pollTimer)
    M.pollTimer = async.after(settling() and 60 or 300, function()
        M.pollTimer = nil
        M.refresh(true, "兜底检查", settling())
        schedulePoll()
    end)
end

function M.settle(seconds)
    settlingUntil = math.max(settlingUntil, hs.timer.secondsSinceEpoch() + seconds)
    schedulePoll()
end

local function beginSettling()
    if not (WindowProfile and WindowProfile.initialRecorded) then return end
    WindowProfile.suppressRecording(180)
    M.settle(180)
end

-- 切屏可能连续上报几十次，反复启动同一个去抖计时器，避免为每次事件创建原生对象。
local function changeTimer(delay)
    local timer
    timer = hs.timer.delayed.new(delay, function()
        local request = scheduled
        if not request or request.timer ~= timer then return end
        scheduled = nil
        M.refresh(true, request.reason, request.reapply)
    end)
    return timer
end

local displayChange = changeTimer(0.4)
local menuChange = changeTimer(0.2)

local function cancelChange()
    pending = nil
    async.cancel(retryTimer)
    if scheduled then scheduled.timer:stop() end
    retryTimer, scheduled = nil, nil
end

local function scheduleChange(reason, timer, reapply)
    if sleeping then return end
    if not scheduled or scheduled.timer ~= timer then
        local previous = scheduled or pending
        cancelChange()
        scheduled = {timer = timer, reapply = previous and previous.reapply}
    end
    scheduled.reason = reason
    scheduled.reapply = scheduled.reapply or reapply
    timer:start()
end

local function cancelMenuChecks()
    for _, timer in pairs(menuTimers) do async.cancel(timer) end
    menuTimers = {}
end

-- 部分应用更新 NSScreen 较晚，先刷新缓存再按属性重排，避免在旧高度上反复写窗口。
function M.menuBarChanged()
    if sleeping then return end
    beginSettling()
    scheduleChange("菜单栏变化", menuChange, true)
    -- 菜单栏显隐本身也会触发屏幕事件，不能让这些事件取消慢应用的两次补检。
    cancelMenuChecks()
    for i, delay in ipairs({3, 10}) do
        menuTimers[i] = async.after(delay, function()
            menuTimers[i] = nil
            M.refresh(true, "菜单栏变化", true)
        end)
    end
end

local function displayChanged()
    if cacheAt ~= -math.huge then cache, cacheAt = {}, -math.huge end
    scheduleChange("显示器变化", displayChange)
end

-- 快捷键可能比显示器通知更早到达。复用选屏已读到的完整边界，避免按旧分辨率摆放。
function M.observeGeometry(screens, full)
    if cacheAt == -math.huge then return end
    if #screens ~= screenCount then return displayChanged() end
    for i, screen in ipairs(screens) do
        local previous = cache[screen:id()]
        if not previous or not sameRect(previous.full, full[i]) then return displayChanged() end
    end
end

M.screenWatcher = hs.screen.watcher.new(displayChanged)
M.screenWatcher:start()

M.wakeWatcher = hs.caffeinate.watcher.new(function(event)
    if event == hs.caffeinate.watcher.systemWillSleep then
        sleeping = true
        cache, cacheAt = {}, -math.huge
        cancelChange()
        cancelMenuChecks()
        async.cancel(M.pollTimer)
        M.pollTimer = nil
    elseif event == hs.caffeinate.watcher.systemDidWake
        or event == hs.caffeinate.watcher.screensDidWake
        or event == hs.caffeinate.watcher.sessionDidBecomeActive then
        if sleeping then
            sleeping = false
            schedulePoll()
        end
        -- 争取在 WindowProfile 的 1 秒唤醒重排前取到最新可用区域。
        scheduleChange("唤醒", displayChange)
    end
end)
M.wakeWatcher:start()

-- 启动查询完成前使用原生 frame。首轮窗口属性真正记录后再开始过渡保护。
local function startupReflow(attempt)
    local recorded = WindowProfile and WindowProfile.initialRecorded
    if not recorded or hs.timer.secondsSinceEpoch() < recorded + 1 then
        if attempt < 20 then async.after(1, function() startupReflow(attempt + 1) end) end
        return
    end
    beginSettling()
    M.refresh(true, "启动校正", true)
end

M.refresh(true, "启动")
schedulePoll()
async.after(2, function() startupReflow(0) end)
