-- 窗口边距、无动画调整与还原记录。配置项见 config.lua。

local log = require("feedback").logger("WindowGeometry")

-- 获取屏幕标识（名称或ID）
function getScreenIdentifier(screen)
    if not screen then return nil end
    return screen:name() or ("screen_" .. screen:id())
end

local function lookup(configs, key, fallback)
    if not configs or not next(configs) then return nil end
    if configs[key] then return configs[key] end
    if fallback and configs[fallback] then return configs[fallback] end
    if not key then return nil end
    local lower = key:lower()
    for name, value in pairs(configs) do
        if name:lower() == lower then return value end
    end
end

local MARGIN_FIELDS = {"left", "right", "top", "bottom", "inner"}
local marginCache = {}
local MARGIN_CACHE_TTL = 1

-- 目标屏幕可能与窗口当前所在屏幕不同（跨屏快捷键、拖动预览、恢复布局）。
function getAppMargin(win, targetScreen)
    if not win then return margin end

    -- 没有按屏幕定制边距时，完全跳过屏幕查询。
    local screen, screenId
    if next(displayMargins) or next(appDisplayMargins) then
        screen = targetScreen or win:screen()
        screenId = screen and screen:id()
    end

    local wid = win:id()
    local now = hs.timer.secondsSinceEpoch()
    local cached = wid and marginCache[wid]
    if cached and cached.screenId == screenId and now - cached.time < MARGIN_CACHE_TTL then
        return cached.margin
    end

    local app = win:application()
    local name = app and app:name()
    local appCfg = lookup(appMargins, name) or {}
    local screenName = screen and screen:name()
    local idKey = screenId and ("screen_" .. screenId)
    local displayCfg = lookup(displayMargins, screenName, idKey) or {}
    local combined = lookup(lookup(appDisplayMargins, name), screenName, idKey) or {}

    local result = {}
    for _, field in ipairs(MARGIN_FIELDS) do
        result[field] = (margin[field] or 0) + (displayCfg[field] or 0)
            + (appCfg[field] or 0) + (combined[field] or 0)
    end
    if wid then
        marginCache[wid] = { time = now, screenId = screenId, margin = result }
    end
    return result
end

-- 同时返回边距，分栏宽度与可用区域共用同一份配置。
function getUsableArea(max, win, targetScreen)
    local m = getAppMargin(win, targetScreen)
    local top, bottom = m.top or 0, m.bottom or 0
    return {
        x = max.x + m.left,
        y = max.y + top,
        w = max.w - m.left - m.right,
        h = max.h - top - bottom,
    }, m
end

-- 快速设置窗口 frame（无动画，解决 AXEnhancedUserInterface 问题）
-- 按应用缓存 AX 状态：多数应用没有启用 AXEnhancedUserInterface，
-- 缓存后可跳过 applicationElement 创建及属性读写的额外 AX 调用
local axUiStateCache = {}   -- key: "pid|appName" -> AX 对象或 false

-- 窗口 isStandard 短 TTL 缓存：批量移动（平铺/布局恢复）时避免对同一窗口重复 AX 查询
local standardCache = {}    -- key: winId -> { time = number, standard = bool }

local function windowIsStandard(win)
    local wid = win:id()
    if not wid then
        local ok, std = pcall(function() return win:isStandard() end)
        return ok and std or false
    end
    local cached = standardCache[wid]
    local now = hs.timer.secondsSinceEpoch()
    if cached and now - cached.time < 2.0 then
        return cached.standard
    end
    local ok, std = pcall(function() return win:isStandard() end)
    std = ok and std or false
    standardCache[wid] = { time = now, standard = std }
    return std
end

local function enhancedElement(app)
    if not app then return nil end
    local ok, key = pcall(function() return app:pid() .. "|" .. app:name() end)
    if ok and axUiStateCache[key] ~= nil then return axUiStateCache[key] end

    local read, element = pcall(function()
        local ax = hs.axuielement.applicationElement(app)
        return ax and ax.AXEnhancedUserInterface == true and ax or false
    end)
    if not read then return nil end
    if ok then axUiStateCache[key] = element end
    return element
end

function setWinFrame(win, rect, userAction)
    if not win or not win.isStandard or not windowIsStandard(win) then return false end

    local ax = enhancedElement(win:application())
    local ok, err = pcall(function()
        if ax then ax.AXEnhancedUserInterface = false end
        win:setFrame(rect, 0)
    end)
    -- setFrame 抛错时也要恢复应用的辅助功能状态。
    if ax then
        local restored, problem = pcall(function() ax.AXEnhancedUserInterface = true end)
        if not restored then
            log("恢复 AXEnhancedUserInterface 失败 " .. tostring(problem))
        end
    end
    if not ok then
        log("设置窗口 frame 失败 " .. tostring(err))
        return false
    end
    if WindowProfile and WindowProfile.touch then
        -- 快捷键同步调用；鼠标吸附异步执行，显式传入 userAction。
        if WindowProfile.userChanged and (userAction or (Shortcuts and Shortcuts.inCallback)) then
            WindowProfile.userChanged(win)
        else
            WindowProfile.touch(win)
        end
    end
    return true
end

-- 槽位可能不连续。平铺、手动布局和自动重排必须识别同一组停靠窗口。
function dockSlotOf(win)
    if not win or not EdgeDock or not EdgeDock.slots then return nil end
    local id = win:id()
    if not id or id <= 0 then return nil end
    for index, slot in pairs(EdgeDock.slots) do
        if slot.winId == id then return slot, index end
    end
end

-- 获取当前窗口和屏幕信息
function getWinScreen(win)
    if not win then return nil, nil end
    local screen = win:screen()
    if not screen then return nil, nil end
    return screen:frame(), screen
end

-- ============================================
-- 窗口状态管理
-- ============================================

-- 存储还原信息（每个窗口）
windowHistory = {}

-- 循环状态记录：每个窗口的左右半屏循环状态
cycleState = {}

-- 三分之一循环状态
thirdCycleState = {}

-- 保存窗口原始状态
function saveWindowState(win, frame)
    if not win then return end
    local id = win:id()
    frame = frame or win:frame()
    if id then windowHistory[id] = frame end
    return frame
end

-- 还原窗口
function restoreWindow(win)
    if not win then return end
    local id = win:id()
    if id and windowHistory[id] and setWinFrame(win, windowHistory[id]) then
        windowHistory[id] = nil
        cycleState[id] = nil       -- 清除循环状态
        thirdCycleState[id] = nil  -- 清除三分屏循环状态
    end
end

-- 清理已关闭窗口的状态，避免长会话内存无限累积
function cleanupWindowState(allWindows)
    marginCache = {}
    standardCache = {}
    axUiStateCache = {}
    if not (next(windowHistory) or next(cycleState) or next(thirdCycleState)) then return end

    local validIds = {}
    for _, win in ipairs(allWindows or hs.window.allWindows()) do
        local id = win:id()
        if id then
            validIds[id] = true
        end
    end

    local function prune(tbl, name)
        local before, after = 0, 0
        for id in pairs(tbl) do
            before = before + 1
            if validIds[id] then after = after + 1 else tbl[id] = nil end
        end
        if before ~= after then
            log("清理 %s %d → %d", name, before, after)
        end
    end

    prune(windowHistory, "windowHistory")
    prune(cycleState, "cycleState")
    prune(thirdCycleState, "thirdCycleState")
end

-- 独立使用时每 60 秒清理一次。WindowProfile 启动成功后会接管清理，共用一次窗口枚举。
-- 必须保留定时器引用：hs.timer 的重复定时器一旦被 GC 就不再触发（此前这个清理是死掉的）
windowStateCleanupTimer = hs.timer.doEvery(60, cleanupWindowState)

-- 辅助函数：检查值是否在范围内
function approx(a, b, tolerance)
    tolerance = tolerance or 10
    return math.abs(a - b) < tolerance
end
