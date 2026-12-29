-- ============================================
-- 高级功能：窗口平铺
-- ============================================

local Feedback = require("feedback")
local Layout = require("tile_layout")

local function show(message, detail)
    Feedback.show(nil, message, {channel = "tiling", timeout = 1.5, detail = detail})
end

WindowTiling = {
    originalLayouts = {},
    config = TilingConfig,
    devToolApps = {"Code", "Ghostty"},
}
_G.TileManager = WindowTiling  -- 兼容原控制台接口

local ALL, DEV = "_all_windows_", "_dev_tools_original_"
local sequence = 0

function WindowTiling.isWindowInEdgeDock(win)
    return dockSlotOf(win) ~= nil
end

-- 窗口销毁后同一进程也可能复用 ID。同步清理所有平铺和待重试的撤销点。
function WindowTiling.forgetWindow(id)
    if not id then return end
    for key, snapshot in pairs(WindowTiling.originalLayouts) do
        for i, item in ipairs(snapshot) do
            if item.id == id then
                table.remove(snapshot, i)
                if snapshot.activeCount and i <= snapshot.activeCount then
                    snapshot.activeCount = snapshot.activeCount - 1
                    snapshot.time = nil -- 活动窗口减少，下一次按键从默认排法开始。
                end
                if snapshot.focusedId == id then snapshot.focusedId = nil end
                if #snapshot == 0 then WindowTiling.originalLayouts[key] = nil end
                break
            end
        end
    end
end

-- Chrome App / PWA（如 DeepSeek）的窗口标题为空，但它们是正常的标准窗口，不能被当成辅助窗口排除
local function isChromeAppWindow(app)
    local bundleID = app and app:bundleID()
    return type(bundleID) == "string"
        and bundleID:find("com.google.Chrome.app.", 1, true) == 1
end

-- 每扇窗口独立读取。暂时隐藏和 AX 读取失败的窗口保留旧的撤销点，不占本次格子。
local function eligibleFrame(win, id, expectedPid)
    local app
    if expectedPid then
        app = win:application()
        local pid = app and app:pid()
        if not pid then return nil, "unavailable" end
        if pid ~= expectedPid then return end
    end
    if dockSlotOf(win, id) or not win:isStandard() then return nil end
    if not win:isVisible() or win:isFullScreen() then return nil, "hidden" end

    -- 排除无标题窗口（很多辅助窗口没有标题）；Chrome App / PWA 是例外
    local title = win:title()
    if not title or title == "" then
        app = app or win:application()
        if not isChromeAppWindow(app) then return nil end
    end

    -- 只保留真正的标准窗口，排除对话框等
    local subrole = win:subrole()
    if subrole ~= "AXStandardWindow" then return nil end

    -- 排除极小窗口
    local frame = win:frame()
    if not frame then return nil, "unavailable" end
    if frame.w < 50 or frame.h < 50 then return end
    app = app or win:application()
    local pid = expectedPid or (app and app:pid())
    if not pid or pid <= 0 then return nil, "unavailable" end
    return frame, nil, pid
end

local function writeFrame(win, current, target, cache)
    if current.x == target.x and current.y == target.y
        and current.w == target.w and current.h == target.h then
        -- 用户选定了当前位置，仍需取消之前的换屏校验，防止它稍后覆盖本次平铺。
        if WindowProfile and WindowProfile.userChanged then WindowProfile.userChanged(win, current, cache) end
        return true
    end
    return setWinFrame(win, target, nil, current, cache)
end

local function windowsOf(app)
    local ok, list
    if app then
        ok, list = pcall(app.allWindows, app)
    else
        ok, list = pcall(hs.window.allWindows)
    end
    if ok and type(list) == "table" then return list end
end

-- 循环切换平铺模式
function WindowTiling.cycleMode()
    local modes = {"single", "multi", "perScreen"}
    local modeNames = {
        single = "单屏平铺",
        multi = "多屏均分",
        perScreen = "各屏独立平铺"
    }

    -- 找到当前模式的索引
    local currentIdx = 1
    for i, mode in ipairs(modes) do
        if mode == WindowTiling.config.mode then
            currentIdx = i
            break
        end
    end

    -- 切换到下一个模式
    local nextIdx = currentIdx % #modes + 1
    WindowTiling.config.mode = modes[nextIdx]

    show(modeNames[WindowTiling.config.mode])
end

-- 获取平铺用的屏幕区域
-- 返回：区域列表（每个区域包含 x, y, w, h, screen 对象）
function WindowTiling.getTilingAreas(allScreens, cache)
    allScreens = allScreens or hs.screen.allScreens()
    local areas = {}

    for _, screen in ipairs(allScreens) do
        local frame = screen:frame()
        if not frame or frame.w <= 0 or frame.h <= 0 then return {} end
        if cache then cache[screen:id()] = frame end
        table.insert(areas, {
            x = frame.x,
            y = frame.y,
            w = frame.w,
            h = frame.h,
            screen = screen,  -- 保留屏幕对象
            screenFrame = frame
        })
    end

    return areas
end

-- 按屏幕分组窗口
-- 返回：{ screenId = { windows = {...}, area = {...} }, ... }
function WindowTiling.groupWindowsByScreen(windows, areas, live, cache)
    local groups = {}
    if #areas == 0 then return groups end

    -- 初始化每个屏幕的组
    for _, area in ipairs(areas) do
        local screenId = area.screen:id()
        groups[screenId] = {
            windows = {},
            area = area,
            screen = area.screen
        }
    end

    -- 屏幕顺序与 allScreens 一致。跨屏窗口按最大相交面积归组，只在本批次复用边界。
    cache = cache or {}
    local fallback
    for _, win in ipairs(windows) do
        local ok, screen = pcall(screenForWindowFrame, win, live and live[win].frame, cache)
        local group = ok and screen and groups[screen:id()]
        if not group then
            fallback = fallback or hs.screen.mainScreen() or areas[1].screen
            group = groups[fallback:id()] or groups[areas[1].screen:id()]
        end
        table.insert(group.windows, win)
    end

    return groups
end

local function round(v)
    return math.floor(v + 0.5)
end

-- 计算行列数：
--   layout = "row"：所有窗口左右排成一排
--   layout = "grid"：按单元格宽高比（TilingConfig.targetAspect）铺成网格
function WindowTiling.calcGrid(count, area)
    if count <= 0 then return 0, 0 end
    if count == 1 then return 1, 1 end

    if (WindowTiling.config.layout or "row") ~= "grid" then
        return count, 1
    end

    local areaW, areaH
    if area and area.w and area.h then
        areaW, areaH = area.w, area.h
    else
        local f = hs.screen.mainScreen():frame()
        areaW, areaH = f.w, f.h
    end

    local target = WindowTiling.config.targetAspect or 1.6
    local bestCols, bestScore

    for cols = 1, count do
        local rows = math.ceil(count / cols)
        local aspect = (areaW / cols) / (areaH / rows)
        local score = math.abs(math.log(aspect / target))
        if not bestScore or score < bestScore - 1e-9 then
            bestScore, bestCols = score, cols
        end
    end

    return bestCols, math.ceil(count / bestCols)
end

-- 计算一组窗口在区域内的目标矩形（纯计算，方便单独验证布局）
-- 仅旧版 row / grid 在单元格宽度小于 TilingConfig.minWindowWidth 时自动重叠，
-- 让窗口尽量保持 minWindowWidth 的宽度；最后一行不满时整行居中。
-- @return rects（与窗口一一对应）, 本区域实际用到的最小间距（负数表示重叠）
function WindowTiling.layoutRects(count, area, spacing, alternate)
    if WindowTiling.config.layout == "auto" then
        return Layout.rects(count, area, WindowTiling.config, spacing, alternate)
    end

    spacing = spacing or 0
    local rects = {}
    if count <= 0 then return rects, spacing end

    local cols, rows = WindowTiling.calcGrid(count, area)
    local cellW = area.w / cols
    local cellH = area.h / rows
    -- 单元格本身不足 100px 时按实际空间分配，不能在取整后再强制扩大而越界。
    local maxGap = math.max(0, math.floor((math.min(cellW, cellH) - 100) / 2))
    spacing = math.max(-math.max(area.w, area.h), math.min(spacing, maxGap))
    local minWidth = WindowTiling.config.minWindowWidth or 0
    local usedSpacing = spacing
    local overlapWidth
    if minWidth > 0 and cellW - spacing * 2 < minWidth then
        overlapWidth = math.min(minWidth, area.w, cellW * 1.5)
    end

    -- 共用分界线，避免奇数尺寸取整后留下缝隙。负间距只在区域内部重叠。
    local function span(first, last, origin, length)
        local finish = origin + length
        local start = math.max(origin, math.min(finish - 1, round(first)))
        return start, math.max(1, math.min(finish, round(last)) - start)
    end

    for row = 0, rows - 1 do
        local countInRow = math.min(cols, count - row * cols)
        local step = cellW
        if overlapWidth and countInRow > 1 then
            step = math.min(cellW, (area.w - overlapWidth) / (countInRow - 1))
            usedSpacing = math.min(usedSpacing, (step - overlapWidth) / 2)
        end
        local rowWidth = (countInRow - 1) * step + (overlapWidth or cellW)
        local start = area.x + (area.w - rowWidth) / 2
        local y, h = span(area.y + row * cellH + spacing, area.y + (row + 1) * cellH - spacing,
            area.y, area.h)
        for col = 0, countInRow - 1 do
            local left = start + col * step
            local right
            if overlapWidth then
                right = left + overlapWidth
            else
                left = left + spacing
                right = start + (col + 1) * step - spacing
            end
            local x, w = span(left, right, area.x, area.w)
            rects[#rects + 1] = {x=x, y=y, w=w, h=h}
        end
    end

    return rects, usedSpacing
end

-- 先分组再统一计算，保证三种显示器模式使用相同的排序、间距和写入处理。
local function groupsFor(windows, cache, mode, key, live)
    -- 先核对显示器是否刚刚改变。分组和位置回读继续用同一批完整边界。
    if ScreenFrame and ScreenFrame.observeGeometry then windowScreenFrames(cache) end
    if mode == "single" then
        local screen
        if key == DEV then
            screen = hs.mouse.getCurrentScreen()
            if not screen then return nil, "无法获取鼠标所在显示器" end
        else
            screen = hs.screen.mainScreen() or cache.screens[1]
        end
        local frame = screen:frame()
        if not frame or frame.w <= 0 or frame.h <= 0 then return nil, "无法获取屏幕区域" end
        cache[screen:id()] = frame
        return {{windows = windows, area = frame}}
    end
    local areas = WindowTiling.getTilingAreas(cache.screens, cache)
    if #areas == 0 then return nil, "无法获取屏幕区域" end
    if mode == "perScreen" then
        return WindowTiling.groupWindowsByScreen(windows, areas, live, cache)
    end
    if mode ~= "multi" then return nil, "未知的平铺模式" end

    local groups = {}
    local base, extra = #windows // #areas, #windows % #areas
    local first = 1
    for index, area in ipairs(areas) do
        local size = base + (index <= extra and 1 or 0)
        if size == 0 then break end
        local members = {}
        for i = first, first + size - 1 do members[#members + 1] = windows[i] end
        groups[index] = {windows = members, area = area}
        first = first + size
    end
    return groups
end

local function ownerPid(win)
    local app = win:application()
    return app and app:pid()
end

-- getWindows 可能同步派发销毁事件，从历史中删除多个条目。
-- 发现缺项时先读完过滤器，再从头遍历更新后的快照，避免跳过仍存活的下一扇窗口。
local function otherWindows(original, seen)
    for _, item in ipairs(original) do
        if not seen[item.id] then return trackedWindowsById() end
    end
end

local function trackedElsewhere(item, tracked)
    local win = tracked[item.id]
    if not win then return false end
    local ok, pid = pcall(ownerPid, win)
    return ok and pid == item.pid
end

local function windowId(win)
    local ok, id = pcall(win.id, win)
    if ok and type(id) == "number" and id > 0 then return id end
end

-- 连按只作用于同一批窗口。首次平铺前的位置同时用作排序依据，避免系统枚举顺序变化导致换位。
local function collect(candidates, previous, focusedId)
    local saved, original, windows, seen, inactive = {}, {}, {}, {}, {}
    local live = {} -- 本次几何仅在当前操作复用，不能写入首次位置快照。
    local missing
    for i, item in ipairs(previous or {}) do saved[item.id] = i end
    local same = previous and previous.activeCount ~= nil
    for _, win in ipairs(candidates) do
        local id = windowId(win)
        if previous and not id then
            -- ID 暂不可读时尽量按进程保留。0 表示连所属应用也无法确定。
            local ok, pid = pcall(ownerPid, win)
            local key = ok and type(pid) == "number" and pid > 0 and pid or 0
            missing = missing or {}
            missing[key] = (missing[key] or 0) + 1
        elseif id and not seen[id] then
            seen[id] = win
            local ok, frame, reason, pid = pcall(eligibleFrame, win, id)
            local index = saved[id]
            local old = index and previous[index]
            if ok and frame then
                local fresh = not old or old.pid ~= pid
                if fresh then
                    same = false
                    old = {id = id, frame = frame, pid = pid}
                elseif same and index > previous.activeCount then
                    same = false
                end
                live[win] = {frame = frame, added = fresh and old}
                original[#original + 1] = old
            elseif old and (not ok or reason) then
                inactive[#inactive + 1] = old
            end
        end
    end
    if previous then
        -- 切到另一桌面的窗口保留原位置。每个读不到的 ID 最多再保留一份未见的旧记录。
        local tracked = otherWindows(previous, seen)
        for _, item in ipairs(previous) do
            if not seen[item.id] and (not tracked or trackedElsewhere(item, tracked)) then
                inactive[#inactive + 1] = item
            elseif not seen[item.id] and missing then
                local key = missing[item.pid] and item.pid or 0
                local count = missing[key]
                if count then
                    inactive[#inactive + 1] = item
                    missing[key] = count > 1 and count - 1 or nil
                end
            end
        end
    end
    if WindowTiling.config.layout == "auto" then
        table.sort(original, function(a, b)
            if a.id == b.id then return false end
            if a.id == focusedId or b.id == focusedId then return a.id == focusedId end
            if a.frame.y ~= b.frame.y then return a.frame.y < b.frame.y end
            if a.frame.x ~= b.frame.x then return a.frame.x < b.frame.x end
            return a.id < b.id
        end)
    end
    for i, item in ipairs(original) do windows[i] = seen[item.id] end
    -- 快照末尾保留临时隐藏窗口的原位置。它们不占格子，重新显示后仍能撤销。
    original.activeCount = #windows
    for _, item in ipairs(inactive) do original[#original + 1] = item end
    return windows, original, same and previous.activeCount == #windows, live
end

local function tileWindows(candidates, key, label, spacing, focused)
    if not candidates then return show("无法读取窗口列表，请重试") end
    local config = WindowTiling.config
    spacing = spacing or config.spacing or 0
    focused = focused or hs.window.focusedWindow()
    local focusedId = focused and windowId(focused)
    local previous = WindowTiling.originalLayouts[key]
    local windows, original, same, live = collect(candidates, previous, focusedId)
    if #windows == 0 then return show("没有可平铺的窗口") end
    if #windows == 1 then return show("只有一个可见窗口，无需平铺") end

    local read, screens = pcall(hs.screen.allScreens)
    if not read or not screens or #screens == 0 then return show("未找到显示器") end
    local mode = #screens == 1 and "single" or config.mode
    -- 分组和记录最终布局共用快照。下一次按键（包括撤销）始终重新选屏。
    local cache = {screens=screens}
    local ok, groups, problem = pcall(groupsFor, windows, cache, mode, key, live)
    if not ok then return show("无法获取屏幕区域，请重试") end
    if not groups then return show(problem) end

    local interval = config.repeatSeconds or 0
    local canCycle = config.layout == "auto" and key ~= DEV and interval > 0
    local elapsed = previous and previous.time and hs.timer.secondsSinceEpoch() - previous.time
    local alternate = canCycle and same and previous.sequence == sequence
        and previous.focusedId == focusedId and previous.mode == mode and previous.spacing == spacing
        and elapsed and elapsed >= 0 and elapsed <= interval
        and not previous.alternate
    local counts, failed, name = {}, 0, nil
    for _, group in pairs(groups) do
        local n = #group.windows
        if n > 0 then
            local rects, gap, layout = WindowTiling.layoutRects(n, group.area, spacing, alternate)
            counts[#counts + 1] = n
            name = layout or (gap < 0 and gap < spacing and "自动重叠" or "平铺")
            for i, win in ipairs(group.windows) do
                local r = rects[i]
                local info = live[win]
                if not writeFrame(win, info.frame, hs.geometry.rect(r.x, r.y, r.w, r.h), cache) then
                    failed = failed + 1
                    if info.added then info.added.failed = true end
                end
            end
        end
    end
    if failed == #windows then return show("窗口调整失败") end
    if failed > 0 then
        -- 首次平铺失败的窗口不应在撤销时被移动。之前已成功过的仍保留原位置。
        local kept = {}
        for _, item in ipairs(original) do
            if not item.failed then kept[#kept + 1] = item end
        end
        original = kept  -- 不保留 activeCount，下次从默认排法开始。
    end

    sequence = sequence + 1
    original.sequence, original.focusedId, original.mode = sequence, focusedId, mode
    original.time, original.spacing, original.alternate = hs.timer.secondsSinceEpoch(), spacing, alternate
    WindowTiling.originalLayouts[key] = original
    table.sort(counts, function(a, b) return a > b end)
    if #counts > 1 then name = mode == "multi" and "多屏均分" or "各屏独立" end
    local detail
    if failed > 0 then
        detail = failed .. " 个窗口调整失败"
    elseif canCycle and counts[1] > 1 then
        detail = "再按一次切换布局"
    end
    show(label .. " · " .. table.concat(counts, "+") .. " 个窗口 · " .. name, detail)
end

local function focusedApp()
    local win = hs.window.focusedWindow()
    if not win then return end
    local ok, app = pcall(win.application, win)
    if ok then return app, win end
end

local function applicationName(app)
    if not app then return end
    local ok, name = pcall(app.name, app)
    if ok then return name end
end

function WindowTiling.tile(appName, spacing)
    local app, focused
    if appName then app = hs.application.get(appName) else app, focused = focusedApp() end
    if not app then return show("应用未找到") end
    appName = appName or applicationName(app)
    if not appName then return show("无法获取应用名称") end
    tileWindows(windowsOf(app), appName .. "_original", appName, spacing, focused)
end

function WindowTiling.tileAll(spacing)
    tileWindows(windowsOf(), ALL, "全部", spacing)
end

-- hs.application.get("Code") 还会匹配 Xcode 或标题含 Code 的窗口。
-- 一次读取运行中的应用，完整名称未匹配时再查 bundle ID，仍按配置顺序平铺。
local function devApplications()
    local ok, running = pcall(hs.application.runningApplications)
    if not ok or type(running) ~= "table" then
        -- 兼容没有 runningApplications 的环境，仍然复核匹配结果。
        running = {}
        for _, name in ipairs(WindowTiling.devToolApps) do
            local read, app = pcall(hs.application.get, name)
            if read and app then running[#running + 1] = app end
        end
    end

    local found, wanted = {}, {}
    for _, name in ipairs(WindowTiling.devToolApps) do wanted[name:lower()] = true end
    local function remember(value, app)
        if type(value) ~= "string" then return end
        local key = value:lower()
        if wanted[key] then found[key], wanted[key] = app, nil end
    end
    for _, app in ipairs(running) do
        remember(applicationName(app), app)
        if not next(wanted) then return found end
    end
    for _, app in ipairs(running) do
        local read, bundle = pcall(app.bundleID, app)
        if read then remember(bundle, app) end
        if not next(wanted) then break end
    end
    return found
end

function WindowTiling.tileDevTools(spacing)
    if WindowTiling.originalLayouts[DEV] then return WindowTiling.restoreDevTools() end
    local windows, apps, seen = {}, {}, {}
    local available = devApplications()
    for _, name in ipairs(WindowTiling.devToolApps) do
        local app = available[name:lower()]
        if app and not seen[app] then
            seen[app] = true
            local list = windowsOf(app)
            if not list then return show("无法读取 " .. name .. " 的窗口，请重试") end
            apps[#apps + 1] = name
            for _, win in ipairs(list) do windows[#windows + 1] = win end
        end
    end
    tileWindows(windows, DEV, table.concat(apps, " + "), spacing)
end

-- 只枚举参与平铺的进程，各一次。旧版没有按 PID 查询的接口时才全局枚举。
local function restoreTargets(original)
    local byId, unavailable = {}, {}
    local function index(windows)
        if not windows then return false end
        local complete = true
        for _, win in ipairs(windows) do
            local id = windowId(win)
            if id then byId[id] = win else complete = false end
        end
        return complete
    end

    local lookup = hs.application and hs.application.applicationForPID
    if not lookup then
        if not index(windowsOf()) then
            for _, item in ipairs(original) do unavailable[item.pid] = true end
        end
    else
        for _, item in ipairs(original) do
            local pid = item.pid
            if unavailable[pid] == nil then
                local ok, app = pcall(lookup, pid)
                -- nil 代表进程已退出。真正的读取错误保留该进程未恢复的窗口，允许重试。
                unavailable[pid] = not ok or (app ~= nil and not index(windowsOf(app)))
            end
        end
    end
    return byId, unavailable
end

local function restore(key, label)
    local original = WindowTiling.originalLayouts[key]
    if not original then return show("没有可恢复的平铺布局") end
    local byId, unavailable = restoreTargets(original)
    local tracked = otherWindows(original, byId)
    local restored, elsewhere, retry, cache = 0, 0, {sequence = original.sequence}, {}
    for _, item in ipairs(original) do
        local win = byId[item.id]
        local failed = unavailable[item.pid]
        if win then
            local ok, frame, reason = pcall(eligibleFrame, win, item.id, item.pid)
            failed = not ok or reason == "unavailable"
            if ok and frame then
                failed = not writeFrame(win, frame, item.frame, cache)
                if not failed then restored = restored + 1 end
            end
        elseif not tracked then
            failed = true
        elseif not failed and trackedElsewhere(item, tracked) then
            -- 不能把另一桌面的窗口拉过来，回到该桌面后仍可撤销。
            elsewhere, failed = elsewhere + 1, true
        end
        if failed then retry[#retry + 1] = item end
    end
    WindowTiling.originalLayouts[key] = #retry > 0 and retry or nil
    local status = #retry > 0 and "部分窗口恢复失败，可重试" or (restored > 0 and "已恢复" or "没有可恢复的窗口")
    if elsewhere > 0 and elsewhere == #retry then status = "切回其他桌面可继续恢复" end
    show(string.format("%s · %s (%d/%d 个窗口)", status, label, restored, #original))
end

function WindowTiling.restoreDevTools()
    restore(DEV, "开发工具窗口")
end

function WindowTiling.restore(appName)
    restore(appName and appName .. "_original" or ALL, appName or "所有窗口")
end

-- 同时存在应用和全局快照时，优先撤销最近一次平铺。
function WindowTiling.restoreCurrent()
    local name = applicationName(focusedApp())
    local current = name and WindowTiling.originalLayouts[name .. "_original"]
    local global = WindowTiling.originalLayouts[ALL]
    if current and (not global or current.sequence > global.sequence) then
        WindowTiling.restore(name)
    else
        WindowTiling.restore()
    end
end

-- 设置间距
function WindowTiling.setSpacing(spacing)
    WindowTiling.config.spacing = spacing or 0
    show("平铺间距 " .. WindowTiling.config.spacing .. " px")
end

-- 平铺当前应用的所有窗口
function WindowTiling.tileCurrent(spacing)
    WindowTiling.tile(nil, spacing)
end

-- 平铺快捷键：当前应用（Ctrl+Opt+Cmd+T）
Shortcuts.bind("tileApp", function()
    WindowTiling.tileCurrent()
end)

-- 平铺快捷键：所有应用（Ctrl+Opt+Cmd+A）
Shortcuts.bind("tileAll", function()
    WindowTiling.tileAll()
end)

-- 恢复平铺快捷键（Ctrl+Opt+Cmd+O）
Shortcuts.bind("untile", WindowTiling.restoreCurrent)

-- 设置间距快捷键（Ctrl+Opt+Cmd+;）
Shortcuts.bind("gap", function()
    local button, text = hs.dialog.textPrompt("设置平铺间距",
        "输入间距（像素，可以是负数）：",
        tostring(WindowTiling.config.spacing),
        "确定", "取消")
    if button == "确定" and text ~= "" then
        local spacing = tonumber(text)
        if spacing ~= nil then
            WindowTiling.setSpacing(spacing)
        else
            show("请输入有效的数字")
        end
    end
end)

-- 切换平铺模式（Ctrl+Opt+Cmd+M）
Shortcuts.bind("tileMode", function()
    WindowTiling.cycleMode()
end)

Shortcuts.bind("tileDev", function()
    WindowTiling.tileDevTools()
end)
