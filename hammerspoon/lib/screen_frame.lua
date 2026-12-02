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

ScreenFrame = ScreenFrame or {}

local M = ScreenFrame

local mt = hs.getObjectMetatable("hs.screen")
local originalFrame = mt and mt.frame
if not originalFrame then
    print("[ScreenFrame] 无法取得 hs.screen 元表，跳过可用区域修正")
    return
end

local cache = {}       -- screenId -> {x, y, w, h}（Hammerspoon 全局坐标）
local cacheAt = 0
local querying = false
local timers = {}

local function log(msg)
    print("[ScreenFrame] " .. msg)
end

local function after(seconds, fn)
    local timer
    timer = hs.timer.doAfter(seconds, function()
        timers[timer] = nil
        fn()
    end)
    timers[timer] = true
    return timer
end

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

-- 刷新可用区域缓存；返回「相对上次是否变化」
function M.refresh(force)
    if querying then return false end
    local now = hs.timer.secondsSinceEpoch()
    if not force and now - cacheAt < 0.5 then return false end

    querying = true
    local command = "/usr/bin/osascript -l JavaScript -e '"
        .. QUERY_JS:gsub("'", "'\\''") .. "'"
    local out, ok = hs.execute(command)
    querying = false

    if not ok or type(out) ~= "string" then
        cache = {}
        log("查询屏幕可用区域失败")
        return false
    end

    local decoded, list = pcall(hs.json.decode, out)
    if not decoded or type(list) ~= "table" then
        cache = {}
        log("解析屏幕可用区域失败")
        return false
    end

    local screens = {}
    for _, screen in ipairs(hs.screen.allScreens()) do
        screens[screen:id()] = screen
    end

    local nextCache, changed = {}, false
    for _, item in ipairs(list) do
        local screen = screens[item.id]
        if screen then
            local full = screen:fullFrame()
            local rect = {
                x = full.x + item.left,
                y = full.y + item.top,
                w = item.w,
                h = item.h,
            }
            if not sameRect(cache[item.id], rect) then changed = true end
            nextCache[item.id] = rect
        end
    end

    cache = nextCache
    cacheAt = now
    return changed
end

mt.frame = function(self)
    local rect = cache[self:id()]
    if rect then
        return hs.geometry.rect(rect.x, rect.y, rect.w, rect.h)
    end
    return originalFrame(self)
end

M.installed = true

-- 菜单栏状态刚切换的一段时间：应用可能还没刷新自己的 NSScreen，
-- 窗口会被钳在旧高度上；这段时间里每轮兜底检查都再重排一次，等应用放开。
local settlingUntil = 0

function M.settle(seconds)
    local untilTime = hs.timer.secondsSinceEpoch() + (seconds or 0)
    if untilTime > settlingUntil then
        settlingUntil = untilTime
    end
end

local function reflow(reason)
    if not (WindowProfile and WindowProfile.scheduleReapply) then return end
    log(reason .. "：按真实可用区域重排窗口")
    WindowProfile.scheduleReapply(0.2)
end

local function refreshAndReflow(force, reason)
    if M.refresh(force) then
        reflow(reason)
    end
end

-- 启动时先同步刷新一次，保证后续模块拿到的是当前可用区域
M.refresh(true)

-- WindowProfile 在 screen_frame 之后加载，启动后约 2 秒才开始记录窗口属性。
-- 要等它记录完再压制记录 + 重排，否则会把「还没有属性」的状态压住 3 分钟。
local function startupReflow(attempt)
    attempt = attempt or 0
    if not (WindowProfile and WindowProfile.reapplyTimer) then
        if attempt < 20 then after(1, function() startupReflow(attempt + 1) end) end
        return
    end
    -- 等到首轮 recordAll 真正落盘（record 是 0.4 秒后统一 flush）
    local recorded = WindowProfile.initialRecorded
    if (not recorded or hs.timer.secondsSinceEpoch() < recorded + 1) and attempt < 20 then
        after(1, function() startupReflow(attempt + 1) end)
        return
    end
    M.refresh(true)
    if WindowProfile.suppressRecording then
        WindowProfile.suppressRecording(180)
    end
    M.settle(180)
    reflow("启动校正")
end

after(2, function() startupReflow(0) end)

M.screenWatcher = hs.screen.watcher.new(function()
    after(0.4, function()
        refreshAndReflow(true, "显示器变化")
    end)
end)
M.screenWatcher:start()

M.wakeWatcher = hs.caffeinate.watcher.new(function(event)
    if event == hs.caffeinate.watcher.systemDidWake
        or event == hs.caffeinate.watcher.screensDidWake
        or event == hs.caffeinate.watcher.sessionDidBecomeActive then
        after(1.0, function()
            refreshAndReflow(true, "唤醒")
        end)
    end
end)
M.wakeWatcher:start()

-- 兜底：用户手动改菜单栏/Dock 设置时收不到事件，低频重查一次；
-- 菜单栏切换后的过渡期里即使可用区域没再变化，也继续重排，
-- 直到应用把窗口钳制放开。
M.pollTimer = hs.timer.doEvery(60, function()
    local changed = M.refresh(true)
    if changed or hs.timer.secondsSinceEpoch() < settlingUntil then
        reflow("兜底检查")
    end
end)
