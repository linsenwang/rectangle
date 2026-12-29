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

-- Chrome App / PWA（如 DeepSeek）的窗口标题为空，但它们是正常的标准窗口，不能被当成辅助窗口排除
local function isChromeAppWindow(app)
    if not app then return false end
    local ok, bundleID = pcall(function() return app:bundleID() end)
    return ok and type(bundleID) == "string"
        and bundleID:find("com.google.Chrome.app.", 1, true) == 1
end

-- 第二个返回值标记暂时不可平铺的窗口，以便保留它的撤销记录。
local function eligibleFrame(win, app)
    if not win or not win:isStandard() or dockSlotOf(win) then return nil end
    if not win:isVisible() or win:isFullScreen() then return nil, true end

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
    if frame and frame.w >= 50 and frame.h >= 50 then return frame, false, app end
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
function WindowTiling.getTilingAreas(allScreens)
    allScreens = allScreens or hs.screen.allScreens()
    local areas = {}

    for _, screen in ipairs(allScreens) do
        local frame = screen:frame()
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
function WindowTiling.groupWindowsByScreen(windows, areas)
    local groups = {}

    -- 初始化每个屏幕的组
    for _, area in ipairs(areas) do
        local screenId = area.screen:id()
        groups[screenId] = {
            windows = {},
            area = area,
            screen = area.screen
        }
    end

    local fallback
    for _, win in ipairs(windows) do
        local screen = win:screen()
        local group = screen and groups[screen:id()]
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
    local minWidth = WindowTiling.config.minWindowWidth or 0
    local usedSpacing = spacing

    for i = 1, count do
        local row = math.floor((i - 1) / cols)
        local col = (i - 1) % cols
        local rowCount = math.min(cols, count - row * cols)

        local w, step
        if minWidth > 0 and cellW - spacing * 2 < minWidth then
            -- 宽度不够：单边最多比单元格宽 1/4，同一行等分重叠
            w = math.min(minWidth, area.w, cellW * 1.5)
            step = cellW
            if rowCount > 1 then
                step = math.min(cellW, (area.w - w) / (rowCount - 1))
                local eff = (step - w) / 2
                if eff < usedSpacing then usedSpacing = eff end
            end
        else
            w = cellW - spacing * 2
            step = cellW
        end

        local rowWidth = (rowCount - 1) * step + w
        local rowStartX = area.x + (area.w - rowWidth) / 2

        local h = cellH - spacing * 2
        -- 对左右边界分别取整，避免无法整除的宽度产生 1px 缝隙或重叠。
        local left = rowStartX + col * step
        local top = area.y + row * cellH + spacing
        local x = round(math.max(left, area.x))
        local y = round(math.max(top, area.y))
        w = round(math.min(left + w, area.x + area.w)) - x
        h = round(math.min(top + h, area.y + area.h)) - y

        rects[i] = { x = x, y = y, w = math.max(w, 100), h = math.max(h, 100) }
    end

    return rects, usedSpacing
end

-- 先分组再统一计算，保证三种显示器模式使用相同的排序、间距和写入处理。
local function groupsFor(windows, screens, mode, key)
    if mode == "single" then
        local screen
        if key == DEV then
            screen = hs.mouse.getCurrentScreen()
            if not screen then return nil, "无法获取鼠标所在显示器" end
        else
            screen = hs.screen.mainScreen() or screens[1]
        end
        return {{windows = windows, area = screen:frame()}}
    end
    local areas = WindowTiling.getTilingAreas(screens)
    if mode == "perScreen" then
        return WindowTiling.groupWindowsByScreen(windows, areas)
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

-- 连按只作用于同一批窗口。首次平铺前的位置同时用作排序依据，避免系统枚举顺序变化导致换位。
local function collect(candidates, previous, focusedId)
    local saved, original, windows, seen, inactive = {}, {}, {}, {}, {}
    for i, item in ipairs(previous or {}) do saved[item.id] = i end
    local same = previous and previous.activeCount ~= nil
    for _, win in ipairs(candidates) do
        local id = win:id()
        if id and id > 0 and not seen[id] then
            seen[id] = win
            local frame, hidden, app = eligibleFrame(win)
            local index = saved[id]
            local old = index and previous[index]
            app = app or (frame and win:application())
            if app then
                local pid = app:pid()
                if not old or old.pid ~= pid then
                    same = false
                    old = {id = id, frame = frame, pid = pid}
                elseif same and index > previous.activeCount then
                    same = false
                end
                original[#original + 1] = old
            elseif hidden and old then
                inactive[#inactive + 1] = old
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
    return windows, original, same and previous.activeCount == #windows
end

local function tileWindows(candidates, key, label, spacing)
    local config = WindowTiling.config
    spacing = spacing or config.spacing
    local focused = hs.window.focusedWindow()
    local focusedId = focused and focused:id()
    local previous = WindowTiling.originalLayouts[key]
    local windows, original, same = collect(candidates, previous, focusedId)
    if #windows == 0 then return show("没有可平铺的窗口") end
    if #windows == 1 then return show("只有一个可见窗口，无需平铺") end

    local screens = hs.screen.allScreens()
    if #screens == 0 then return show("未找到显示器") end
    local mode = #screens == 1 and "single" or config.mode
    local groups, problem = groupsFor(windows, screens, mode, key)
    if not groups then return show(problem) end

    local interval = config.repeatSeconds or 0
    local canCycle = config.layout == "auto" and key ~= DEV and interval > 0
    local alternate = canCycle and same and previous.sequence == sequence
        and previous.focusedId == focusedId and previous.mode == mode and previous.spacing == spacing
        and previous.time and hs.timer.secondsSinceEpoch() - previous.time <= interval
        and not previous.alternate
    local counts, failed, name = {}, 0, nil
    for _, group in pairs(groups) do
        local n = #group.windows
        if n > 0 then
            local rects, gap, layout = WindowTiling.layoutRects(n, group.area, spacing, alternate)
            counts[#counts + 1] = n
            name = layout or (gap < spacing and "自动重叠" or "平铺")
            for i, win in ipairs(group.windows) do
                local r = rects[i]
                if not setWinFrame(win, hs.geometry.rect(r.x, r.y, r.w, r.h)) then
                    failed = failed + 1
                end
            end
        end
    end
    if failed == #windows then return show("窗口调整失败") end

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
    return win and win:application()
end

function WindowTiling.tile(appName, spacing)
    local app
    if appName then app = hs.application.get(appName) else app = focusedApp() end
    if not app then return show("应用未找到") end
    appName = appName or app:name()
    if not appName then return show("无法获取应用名称") end
    tileWindows(app:allWindows(), appName .. "_original", appName, spacing)
end

function WindowTiling.tileAll(spacing)
    tileWindows(hs.window.allWindows(), ALL, "全部", spacing)
end

function WindowTiling.tileDevTools(spacing)
    if WindowTiling.originalLayouts[DEV] then return WindowTiling.restoreDevTools() end
    local windows, apps = {}, {}
    for _, name in ipairs(WindowTiling.devToolApps) do
        local app = hs.application.get(name)
        if app then
            apps[#apps + 1] = name
            for _, win in ipairs(app:allWindows()) do windows[#windows + 1] = win end
        end
    end
    tileWindows(windows, DEV, table.concat(apps, " + "), spacing)
end

local function restore(key, label)
    local original = WindowTiling.originalLayouts[key]
    if not original then return show("没有可恢复的平铺布局") end
    local byId = {}
    for _, win in ipairs(hs.window.allWindows()) do
        local id = win:id()
        if id then byId[id] = win end
    end

    -- 已关闭、换进程或已停靠的窗口直接跳过。写入失败的窗口可再次撤销。
    local restored, retry = 0, {sequence = original.sequence}
    for _, item in ipairs(original) do
        local win = byId[item.id]
        local app = win and win:application()
        if app and app:pid() == item.pid and eligibleFrame(win, app) then
            if setWinFrame(win, item.frame) then
                restored = restored + 1
            else
                retry[#retry + 1] = item
            end
        end
    end
    WindowTiling.originalLayouts[key] = #retry > 0 and retry or nil
    local status = #retry > 0 and "部分窗口写入失败，可重试" or "已恢复"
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
    local app = focusedApp()
    local name = app and app:name()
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
