-- ============================================
-- 高级功能：窗口平铺
-- ============================================

local Feedback = require("feedback")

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
local function isChromeAppWindow(win)
    local app = win:application()
    if not app then return false end
    local ok, bundleID = pcall(function() return app:bundleID() end)
    return ok and type(bundleID) == "string"
        and bundleID:find("com.google.Chrome.app.", 1, true) == 1
end

-- 严格的窗口过滤：排除辅助窗口、对话框、无标题窗口等
local function eligibleFrame(win)
    if not win or not win:isStandard() or dockSlotOf(win) then return nil end

    -- 排除无标题窗口（很多辅助窗口没有标题）；Chrome App / PWA 是例外
    local title = win:title()
    if (not title or title == "") and not isChromeAppWindow(win) then return nil end

    -- 只保留真正的标准窗口，排除对话框等
    local subrole = win:subrole()
    if subrole ~= "AXStandardWindow" then return nil end

    -- 排除极小窗口
    local frame = win:frame()
    if frame and frame.w >= 50 and frame.h >= 50 then return frame end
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

    Feedback.show("✅", modeNames[WindowTiling.config.mode], { timeout = 1.5 })
end

-- 获取平铺用的屏幕区域
-- 返回：区域列表（每个区域包含 x, y, w, h, screen 对象）
function WindowTiling.getTilingAreas()
    local allScreens = hs.screen.allScreens()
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
--   layout = "row"（默认）：所有窗口左右排成一排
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
-- 单元格宽度小于 TilingConfig.minWindowWidth 时，间距自动变负（相邻窗口重叠），
-- 让窗口尽量保持 minWindowWidth 的宽度；最后一行不满时整行居中。
-- @return rects（与窗口一一对应）, 本区域实际用到的最小间距（负数表示重叠）
function WindowTiling.layoutRects(count, area, spacing)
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

-- 间距说明文字：自动重叠 / 手动间距 / 无间距
local function spacingText(baseSpacing, usedSpacing)
    if usedSpacing and usedSpacing < baseSpacing - 0.5 then
        return " (宽度不足，自动重叠 " .. round(-usedSpacing) .. "px)"
    end
    if baseSpacing ~= 0 then
        return " (间距: " .. baseSpacing .. "px)"
    end
    return ""
end

-- 在指定区域内平铺一组窗口（内部辅助函数）
-- @param windows 窗口列表
-- @param area 区域 {x, y, w, h}
-- @param spacing 间距
-- @return 本区域实际用到的最小间距（负数表示自动重叠）
function WindowTiling._tileInArea(windows, area, spacing)
    local rects, usedSpacing = WindowTiling.layoutRects(#windows, area, spacing)

    for i, win in ipairs(windows) do
        local r = rects[i]
        if r then
            setWinFrame(win, hs.geometry.rect(r.x, r.y, r.w, r.h))
        end
    end

    return usedSpacing
end

-- 多显示器均分平铺（内部辅助函数）
-- @param windows 窗口列表
-- @param areas 区域列表
-- @param spacing 间距
-- @return 实际用到的最小间距（负数表示自动重叠）
function WindowTiling._tileMulti(windows, areas, spacing)
    if #areas == 0 then return spacing end
    -- 余数分给前几块屏幕，例如 4 个窗口和 3 块屏幕分成 2 + 1 + 1。
    local base, extra = #windows // #areas, #windows % #areas
    local first, usedSpacing = 1, spacing
    for index, area in ipairs(areas) do
        local size = base + (index <= extra and 1 or 0)
        if size == 0 then break end
        local group = {}
        for i = first, first + size - 1 do group[#group + 1] = windows[i] end
        first = first + size
        usedSpacing = math.min(usedSpacing, WindowTiling._tileInArea(group, area, spacing))
    end
    return usedSpacing
end

-- 三种入口共用过滤、快照和分屏逻辑。筛选时读取的 frame 直接用于还原。
local function tileWindows(candidates, key, title, label, spacing)
    spacing = spacing or WindowTiling.config.spacing
    local windows, original = {}, {}
    for _, win in ipairs(candidates) do
        local frame = eligibleFrame(win)
        local id = frame and win:id()
        local app = id and id > 0 and win:application()
        if app then
            windows[#windows + 1] = win
            original[#original + 1] = {id = id, frame = frame, pid = app:pid()}
        end
    end
    if #windows == 0 then return notify("平铺失败", "没有找到可平铺的窗口") end
    if #windows == 1 then return notify("平铺提示", "只有1个窗口，无需平铺") end

    local areas = WindowTiling.getTilingAreas()
    if #areas == 0 then return notify("平铺失败", "未找到显示器") end
    local mode = #areas == 1 and "single" or WindowTiling.config.mode
    local usedSpacing, distribution = spacing, ""
    if mode == "single" then
        local area = areas[1]
        if key == DEV then
            local screen = hs.mouse.getCurrentScreen()
            if not screen then return notify("平铺失败", "无法获取鼠标所在显示器") end
            area = screen:frame()
        end
        usedSpacing = WindowTiling._tileInArea(windows, area, spacing)
    elseif mode == "multi" then
        title = title .. " [多显示器均分]"
        usedSpacing = WindowTiling._tileMulti(windows, areas, spacing)
    elseif mode == "perScreen" then
        title = title .. " [各屏独立]"
        local counts = {}
        for _, group in pairs(WindowTiling.groupWindowsByScreen(windows, areas)) do
            if #group.windows > 0 then
                counts[#counts + 1] = #group.windows
                local gap = WindowTiling._tileInArea(group.windows, group.area, spacing)
                usedSpacing = math.min(usedSpacing, gap)
            end
        end
        if key == ALL then
            table.sort(counts)
            distribution = " [" .. table.concat(counts, "+") .. "]"
        end
    else
        return notify("平铺失败", "未知的平铺模式")
    end

    -- 重复平铺仍恢复到第一次操作前的位置，新窗口单独补记。
    local previous = WindowTiling.originalLayouts[key]
    if previous then
        local byId = {}
        for _, item in ipairs(previous) do byId[item.id] = item end
        for i, item in ipairs(original) do
            local old = byId[item.id]
            if old and old.pid == item.pid then original[i] = old end
        end
    end
    sequence = sequence + 1
    original.sequence = sequence
    WindowTiling.originalLayouts[key] = original
    notify(title, label .. #windows .. " 个窗口" .. distribution .. spacingText(spacing, usedSpacing))
end

local function focusedApp()
    local win = hs.window.focusedWindow()
    return win and win:application()
end

function WindowTiling.tile(appName, spacing)
    local app
    if appName then app = hs.application.get(appName) else app = focusedApp() end
    if not app then return notify("平铺失败", "应用未找到") end
    appName = appName or app:name()
    if not appName then return notify("平铺失败", "无法获取应用名称") end
    tileWindows(app:allWindows(), appName .. "_original", "平铺完成", appName .. " ", spacing)
end

function WindowTiling.tileAll(spacing)
    tileWindows(hs.window.allWindows(), ALL, "全局平铺完成", "共 ", spacing)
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
    tileWindows(windows, DEV, "开发工具平铺完成", table.concat(apps, ", ") .. " 共 ", spacing)
end

local function restore(key, label)
    local original = WindowTiling.originalLayouts[key]
    if not original then return notify("恢复失败", "没有找到保存的布局") end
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
        if app and app:pid() == item.pid and eligibleFrame(win) then
            if setWinFrame(win, item.frame) then
                restored = restored + 1
            else
                retry[#retry + 1] = item
            end
        end
    end
    WindowTiling.originalLayouts[key] = #retry > 0 and retry or nil
    local status = #retry > 0 and "部分窗口写入失败，可重试" or "已恢复"
    notify(status, string.format("%s (%d/%d 个窗口)", label, restored, #original))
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
    notify("平铺间距已设置", "当前间距: " .. WindowTiling.config.spacing .. "px")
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
            notify("设置失败", "请输入有效的数字")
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
