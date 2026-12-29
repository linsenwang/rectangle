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
-- macOS 会复用刚关闭窗口的数字 ID。只为同一窗口对象复用结果，弱键不延长 AX 对象寿命。
local function windowCache() return setmetatable({}, {__mode="k"}) end
local marginCache = windowCache()
local MARGIN_CACHE_TTL = 1

-- 目标屏幕可能与窗口当前所在屏幕不同（跨屏快捷键、拖动预览、恢复布局）。
function getAppMargin(win, targetScreen)
    if not win then return margin end

    -- 未设置某一层规则时，不需要为它查询 AX 应用或所属显示器。
    local combinedRules = next(appDisplayMargins)
    local needsScreen = combinedRules or next(displayMargins)
    local needsApp = combinedRules or next(appMargins)
    local complete = margin.left and margin.right and margin.top and margin.bottom and margin.inner
    if complete and not needsScreen and not needsApp then return margin end
    local screen = needsScreen and (targetScreen or win:screen())
    local screenId = screen and screen:id()

    local now = hs.timer.secondsSinceEpoch()
    local cached = marginCache[win]
    if cached and cached.screenId == screenId and now >= cached.time and now - cached.time < MARGIN_CACHE_TTL then
        return cached.margin
    end

    local app = needsApp and win:application()
    local name = app and app:name()
    local appCfg = name and lookup(appMargins, name)
    local screenName = screen and screen:name()
    local idKey = screenId and ("screen_" .. screenId)
    local displayCfg = screen and lookup(displayMargins, screenName, idKey)
    local combined = combinedRules and lookup(lookup(appDisplayMargins, name), screenName, idKey)

    -- 与没有窗口时相同，未命中增量规则可直接使用只读的默认边距。
    local result = margin
    if appCfg or displayCfg or combined or not complete then
        result = {}
        for _, field in ipairs(MARGIN_FIELDS) do
            result[field] = (margin[field] or 0) + (displayCfg and displayCfg[field] or 0)
                + (appCfg and appCfg[field] or 0) + (combined and combined[field] or 0)
        end
    end
    marginCache[win] = { time = now, screenId = screenId, margin = result }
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

-- 只缓存应用的 AX 对象或明确不支持的结果。启用状态会被其他应用改变，不能复用。
local ENHANCED_UI = "AXEnhancedUserInterface"
local axUiStateCache = {}   -- "pid|appName" -> AX 对象或 false，定期清理

-- 窗口 isStandard 短 TTL 缓存：批量移动（平铺/布局恢复）时避免对同一窗口重复 AX 查询
local standardCache = windowCache()

local function windowIsStandard(win)
    local valid, wid = pcall(win.id, win)
    if not valid then return false end
    if not wid then
        local ok, std = pcall(win.isStandard, win)
        return ok and std or false
    end
    local cached = standardCache[win]
    local now = hs.timer.secondsSinceEpoch()
    if cached and cached.id == wid and now >= cached.time and now - cached.time < 2.0 then
        return cached.standard
    end
    local ok, std = pcall(win.isStandard, win)
    -- AX 瞬时失败不是非标准窗口，下一次操作应允许重试。
    if not ok or std == nil then return false end
    standardCache[win] = { id = wid, time = now, standard = std }
    return std
end

-- AX 的属性简写会枚举 attributeNames 并吞掉写入错误。直接调用方法，
-- 保留布尔值 false，同时统一处理 Lua 异常和 Hammerspoon 返回的 nil, err。
local function tryAX(fn, ...)
    local ok, value, problem = pcall(fn, ...)
    if ok then return value, problem end
    return nil, value
end

local function applicationKey(app)
    local pid, name = app:pid(), app:name()
    if type(pid) == "number" and pid > 0 and type(name) == "string" and name ~= "" then
        return pid .. "|" .. name
    end
end

-- 取方法也可能触发失效对象的元方法，放到 tryAX 内部执行。
local function applicationElement(app) return hs.axuielement.applicationElement(app) end
local function readEnhancedUI(ax) return ax:attributeValue(ENHANCED_UI) end
local function writeEnhancedUI(ax, value) return ax:setAttributeValue(ENHANCED_UI, value) end

local function unsupportedAttribute(problem)
    if problem == -25205 then return true end -- kAXErrorAttributeUnsupported
    return type(problem) == "string" and (problem:find("Attribute is not supported by target", 1, true)
        or problem:find("AXErrorAttributeUnsupported", 1, true)
        or problem:find("AXError -25205", 1, true))
end

local function suspendEnhancedUI(app)
    if not app or not hs.axuielement then return end
    local key = tryAX(applicationKey, app)
    local ax = key and axUiStateCache[key]
    if ax == false then return end
    ax = ax or tryAX(applicationElement, app)
    if not ax then return end
    local enabled, problem = tryAX(readEnhancedUI, ax)
    if type(enabled) == "boolean" then
        if key then axUiStateCache[key] = ax end
        if not enabled then return end
        local changed
        changed, problem = tryAX(writeEnhancedUI, ax, false)
        if changed then return ax, key end
        log("暂时关闭 AXEnhancedUserInterface 失败 " .. tostring(problem))
    end
    -- 读取或写入时明确报告不支持才跳过后续查询。失联、超时和无值下次重新尝试。
    if key then
        if unsupportedAttribute(problem) then axUiStateCache[key] = false else axUiStateCache[key] = nil end
    end
end

local function restoreEnhancedUI(app, ax, key)
    local restored, problem = tryAX(writeEnhancedUI, ax, true)
    if restored then return end
    if key then axUiStateCache[key] = nil end
    -- 旧对象可能已失效。仅对同一进程同步重试一次，不在后续操作中强行开启。
    if key and tryAX(applicationKey, app) == key then
        local fresh, err = tryAX(applicationElement, app)
        if fresh then
            restored, err = tryAX(writeEnhancedUI, fresh, true)
            if restored then
                axUiStateCache[key] = fresh
                return
            end
        end
        problem = tostring(problem) .. "，重试仍失败 " .. tostring(err)
    end
    log("恢复 AXEnhancedUserInterface 失败 " .. tostring(problem))
end

function setWinFrame(win, rect, userAction, currentFrame, screenCache)
    if not win or not rect or not windowIsStandard(win) then return false end

    local app, ax, key
    local ok, err = pcall(function()
        app = win:application()
        ax, key = suspendEnhancedUI(app)
        -- 同尺寸时只写位置，避开 setFrame 移动前后的两次尺寸写入。
        if currentFrame and currentFrame.w == rect.w and currentFrame.h == rect.h and win.setTopLeft then
            win:setTopLeft(math.floor(rect.x), math.floor(rect.y))
        else
            win:setFrame(rect, 0)
        end
    end)
    -- setFrame 抛错时也要恢复应用的辅助功能状态。
    if ax then restoreEnhancedUI(app, ax, key) end
    if not ok then
        log("设置窗口 frame 失败 " .. tostring(err))
        return false
    end
    if WindowProfile and WindowProfile.touch then
        -- 快捷键同步调用；鼠标吸附异步执行，显式传入 userAction。
        if WindowProfile.userChanged and (userAction or (Shortcuts and Shortcuts.inCallback)) then
            -- 系统或应用可能钳制尺寸，仍需回读窗口。屏幕列表和边界在本次操作内共享。
            WindowProfile.userChanged(win, nil, screenCache)
        else
            WindowProfile.touch(win)
        end
    end
    return true
end

local function differentOwner(win, slot)
    local app = win:application()
    if not app then return false end
    -- 同名应用可能有不同标识，同一应用也可能改用本地化名称。读取失败时保护隐藏窗口。
    local expected = slot.bundleID or (EdgeDock.bundleMap and EdgeDock.bundleMap[slot.appName])
    if expected then
        local actual = app:bundleID()
        return actual and actual ~= "" and actual ~= expected
    end
    local actual = app:name()
    return actual and actual ~= slot.appName
end

-- 槽位可能不连续。平铺、手动布局和自动重排必须识别同一组停靠窗口。
function dockSlotOf(win, knownId)
    if not win or not EdgeDock or not EdgeDock.slots then return nil end
    local id = knownId or win:id()
    if not id or id <= 0 then return nil end
    for index, slot in pairs(EdgeDock.slots) do
        if slot.winId == id then
            -- 同一个对象不再查询应用。别的应用已复用数字 ID 时，不沿用旧槽位的布局。
            if slot.appName and not rawequal(slot.win, win) then
                local ok, different = pcall(differentOwner, win, slot)
                if ok and different then return nil end
            end
            return slot, index
        end
    end
end

-- isVisible() 不能排除其它桌面。常驻的 currentSpace 过滤器会在每次创建窗口时扫描应用；
-- 只在按键时查候选进程，每个进程至多一次。
local function currentSpaceMember(candidate, byPid, accessoryOnly)
    local app = candidate.win:application()
    if not app or (accessoryOnly and app:kind() ~= 0) then return false end
    local pid = app:pid()
    if not pid then return false end
    local ids = byPid[pid]
    if not ids then
        ids = {}
        byPid[pid] = ids
        for _, win in ipairs(app:allWindows() or {}) do
            local ok, id = pcall(win.id, win)
            if ok and id then ids[id] = true end
        end
    end
    return ids[candidate.id]
end

function windowOnCurrentSpace(candidate, byPid, accessoryOnly)
    local ok, present = pcall(currentSpaceMember, candidate, byPid, accessoryOnly)
    return ok and present or false
end

-- 只缓存同一批中的全屏区域，不能用扣除了菜单栏或 Dock 的可用区域代替。
function windowScreenFrames(cache)
    if cache.fullFrames ~= nil then return cache.fullFrames end
    cache.screens = cache.screens or hs.screen.allScreens()
    local full = {}
    for i, screen in ipairs(cache.screens) do
        local ok, f = pcall(screen.fullFrame, screen)
        if not ok or not f then cache.fullFrames = false return end
        full[i] = f
    end
    if ScreenFrame and ScreenFrame.observeGeometry then ScreenFrame.observeGeometry(cache.screens, full) end
    cache.fullFrames = full
    return full
end

-- 批量操作沿用 hs.screen.find 的最大交叠面积判定，平手取原列表中的第一屏。
local function overlappingScreen(frame, cache)
    local full = windowScreenFrames(cache)
    if not full then return end
    local right, bottom = frame.x + frame.w, frame.y + frame.h
    local best, area = nil, 0
    for i, f in ipairs(full) do
        local w = math.min(right, f.x + f.w) - math.max(frame.x, f.x)
        local h = math.min(bottom, f.y + f.h) - math.max(frame.y, f.y)
        if w > 0 and h > 0 and w*h > area then best, area = cache.screens[i], w*h end
    end
    return best
end

-- hs.window:screen() 内部也会调用 hs.screen.find(self:frame())。同一次操作复用已有几何；
-- 完全离屏或没有批量缓存时交由原接口处理，保留其最近屏幕判定。
function screenForWindowFrame(win, frame, cache)
    if not win then return nil end
    if frame and hs.screen and hs.screen.find then
        if cache and hs.screen.allScreens then
            local screen = overlappingScreen(frame, cache)
            if screen then return screen end
        end
        return hs.screen.find(frame)
    end
    return win:screen()
end

function getWinScreen(win, frame)
    local screen = screenForWindowFrame(win, frame)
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

local function windowId(win)
    local ok, id = pcall(win.id, win)
    if ok and id and id > 0 then return id end
end

-- 操作成功后才记录起点，优先使用同一次操作已读取的 ID 和原始矩形。
function saveWindowState(win, frame, knownId)
    if not win then return end
    local id = knownId or windowId(win)
    if not frame then
        local ok, current = pcall(win.frame, win)
        if not ok then return end
        frame = current
    end
    if id and id > 0 and frame then windowHistory[id] = frame end
    return frame
end

-- 还原窗口
function restoreWindow(win)
    if not win then return end
    local id = windowId(win)
    if not id then return end
    local slot = dockSlotOf(win, id)
    if slot and not slot.isShowing then return end
    if windowHistory[id] and setWinFrame(win, windowHistory[id]) then
        windowHistory[id] = nil
        cycleState[id] = nil       -- 清除循环状态
        thirdCycleState[id] = nil  -- 清除三分屏循环状态
    end
end

-- allWindows 只列出当前桌面的窗口。仅在 ID 缺失时补看已运行的过滤器，
-- 不启动新的跟踪器，也不跨操作持有 AX 对象。其它桌面的对象仅供确认，不能直接挪动。
function trackedWindowsById()
    local tracked = {}
    local filter = WindowProfile and WindowProfile.windowFilter
    if not filter or not filter.getWindows then return tracked end
    local ok, windows = pcall(filter.getWindows, filter)
    if not ok or not windows then return nil end  -- 暂不可读，保留未确认的历史
    for _, win in ipairs(windows) do
        local key = windowId(win)
        if key then tracked[key] = win end
    end
    return tracked
end

-- 清理已关闭窗口的状态，避免长会话内存无限累积
function cleanupWindowState(allWindows)
    marginCache = windowCache()
    standardCache = windowCache()
    axUiStateCache = {}
    if not (next(windowHistory) or next(cycleState) or next(thirdCycleState)) then return end

    if not allWindows then
        local ok, windows = pcall(hs.window.allWindows)
        if not ok or not windows then return end
        allWindows = windows
    end
    local validIds, tracked = {}, nil
    for _, win in ipairs(allWindows) do
        local id = windowId(win)
        if id then validIds[id] = true end
    end

    local function prune(tbl, name)
        local before, after = 0, 0
        for id in pairs(tbl) do
            before = before + 1
            if not validIds[id] and tracked == nil then
                tracked = trackedWindowsById() or false
            end
            if validIds[id] or tracked == false or tracked[id] then after = after + 1 else tbl[id] = nil end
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
