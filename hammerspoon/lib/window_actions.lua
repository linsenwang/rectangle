-- ============================================
-- 窗口操作与布局计算
-- 分屏、缩放、还原、跨屏移动和窗口交换
-- ============================================

local Feedback = require("feedback")
local log = Feedback.logger("WindowActions")

-- ============================================
-- 窗口布局模式检测与应用（跨显示器移动时保持比例）
-- ============================================

-- 仅全高（贴边等）：高度占满可用高度，记录水平相对位置与宽度
function fullHeightModeFor(frame, max)
    return { type = "full-height", relX = (frame.x - max.x) / max.w, relW = frame.w / max.w }
end

-- 全高窗口的宽度如果正好是某个分栏宽度（1/3、1/2、2/3、5/6），记下来作为 widthMode：
-- 跨屏时按「分栏宽度」在新屏幕上重算（新屏上仍然正好是三分之一宽），
-- 而不是按屏幕像素比例缩放（那会把宽度缩成一个和分栏无关的值）
local WIDTH_FRACTIONS = { 0.5, 2/3, 5/6 }

local function widthModeFor(frame, area, m)
    local usableW = area.w - m.inner
    local thirdW = (area.w - m.inner * 2) / 3
    if approx(frame.w, thirdW, 30) then return { type = "third" } end
    for _, ratio in ipairs(WIDTH_FRACTIONS) do
        if approx(frame.w, usableW * ratio, 50) then return { type = "left-half", ratio = ratio } end
    end
    return nil
end

-- 布局判断与计算共用本次操作的可用区域，不必再查一次窗口 ID 和边距。
local function modeForArea(frame, max, area, m)
    if area.w < 1 or area.h < 1 then return nil end
    -- 1. 最大化（应用边距）
    if approx(frame.x, area.x, 10) and approx(frame.y, area.y, 10) and
       approx(frame.w, area.w, 10) and approx(frame.h, area.h, 10) then
        return { type = "maximized" }
    end

    -- 2. 全高判断：先算出来，全高窗口垂直方向必然居中，不能拿垂直居中当判据。
    --    另外识别「菜单栏刚收起、应用还没被允许长高」的过渡几何：底边仍贴着
    --    可用区底边，顶部缺口正好等于高度差（典型值就是菜单栏高度）。
    local topGap = frame.y - area.y
    local bottomFlush = approx(frame.y + frame.h, area.y + area.h, 4)
    local isFullHeight = (approx(frame.h, area.h, 10) and approx(frame.y, area.y, 10))
        or (topGap > 0 and topGap <= 60 and bottomFlush)

    -- 3. 全高窗口先看是不是固定分栏（半屏 / 三分之一）：宽度记成「可用区的几分之几」，
    --    跨屏按同一个分栏宽度重放，比记屏幕像素比例更能适应不同宽度的屏幕
    local usableW = max.w - m.left - m.right - m.inner
    local leftEdge = max.x + m.left
    local rightEdge = max.x + max.w - m.right

    if isFullHeight then
        -- 左半屏
        if approx(frame.x, leftEdge, 20) or approx(frame.x, max.x, 10) then
            if approx(frame.w, usableW * 0.5, 50) then return { type = "left-half", ratio = 0.5 } end
            if approx(frame.w, usableW * 2/3, 50) then return { type = "left-half", ratio = 2/3 } end
            if approx(frame.w, usableW * 5/6, 50) then return { type = "left-half", ratio = 5/6 } end
        end

        -- 右半屏
        local isRightEdge = approx(frame.x + frame.w, max.x + max.w, 10) or approx(frame.x + frame.w, rightEdge, 20)
        if isRightEdge then
            if approx(frame.w, usableW * 0.5, 50) then return { type = "right-half", ratio = 0.5 } end
            if approx(frame.w, usableW * 2/3, 50) then return { type = "right-half", ratio = 2/3 } end
            if approx(frame.w, usableW * 5/6, 50) then return { type = "right-half", ratio = 5/6 } end
        end

        -- 三分之一屏（中 1/3 本身就在中间，所以这里必须排在「居中」之前，
        -- 否则中间三分之一会被记成「居中」，跨屏宽度就按可用区比例走而不是正好三分之一）
        local thirdW = (area.w - m.inner * 2) / 3
        if approx(frame.w, thirdW, 30) then
            if approx(frame.x, area.x, 15) then return { type = "third", pos = 1 } end
            if approx(frame.x, area.x + thirdW + m.inner, 15) then return { type = "third", pos = 2 } end
            if approx(frame.x, area.x + (thirdW + m.inner) * 2, 15) then return { type = "third", pos = 3 } end
        end

        -- 居中 2/3（顶部中间区域）：全高，宽度为可用宽度的 2/3，水平居中
        if approx(frame.w, usableW * 2/3, 50)
           and approx(frame.x + frame.w / 2, area.x + area.w / 2, 20) then
            return { type = "center-two-thirds" }
        end

        -- 全高但没有识别出固定分栏：按屏幕比例记录水平位置和宽度。
        -- 必须在「居中」之前返回，否则过渡几何（高度差 = 顶部缺口）会被
        -- 误记成 relH < 1 的居中，之后永远长不回全高。
        local fullHeight = fullHeightModeFor(frame, max)
        local wm = widthModeFor(frame, area, m)
        if wm then fullHeight.widthMode = wm end
        return fullHeight
    end

    -- 4. 居中：水平、垂直都居中，记录可用区相对尺寸
    if approx(frame.x + frame.w / 2, area.x + area.w / 2, 20) and
       approx(frame.y + frame.h / 2, area.y + area.h / 2, 20) then
        return { type = "center", relW = frame.w / area.w, relH = frame.h / area.h }
    end

    -- 5. 四角（1/4）
    local halfW = (area.w - m.inner) / 2
    local halfH = area.h / 2
    if approx(frame.w, halfW, 30) and approx(frame.h, halfH, 30) then
        if approx(frame.x, area.x, 10) and approx(frame.y, area.y, 10) then return { type = "corner", pos = "tl" } end
        local rightX = area.x + (area.w + m.inner) / 2
        if approx(frame.x, rightX, 10) and approx(frame.y, area.y, 10) then return { type = "corner", pos = "tr" } end
        if approx(frame.x, area.x, 10) and approx(frame.y, area.y + halfH, 10) then return { type = "corner", pos = "bl" } end
        if approx(frame.x, rightX, 10) and approx(frame.y, area.y + halfH, 10) then return { type = "corner", pos = "br" } end
    end

    -- 6. 上半屏
    if approx(frame.x, area.x, 10) and approx(frame.w, area.w, 10) and
       approx(frame.y, area.y, 10) and approx(frame.h, area.h * 0.5, 10) then
        return { type = "top-half" }
    end

    -- 7. 下半屏
    if approx(frame.x, area.x, 10) and approx(frame.w, area.w, 10) and
       approx(frame.y, area.y + area.h * 0.5, 10) and approx(frame.h, area.h * 0.5, 10) then
        return { type = "bottom-half" }
    end

    return nil
end

-- 指定目标屏幕时按它的边距计算，窗口本身可以在屏幕外（如 Edge Dock 槽位）。
function detectLayoutModeForFrame(frame, max, win, targetScreen)
    if not frame or not max then return nil end
    return modeForArea(frame, max, getUsableArea(max, win, targetScreen))
end

-- 检测窗口当前的布局模式
function detectLayoutMode(win)
    local frame = win and win:frame()
    if not frame then return end
    local max, screen = getWinScreen(win, frame)
    return detectLayoutModeForFrame(frame, max, win, screen)
end

-- 例如 1001 / 2000 * 2000 略小于 1001。只修正浮点误差，保留真正的小数尺寸。
local function exactPixel(value)
    local nearest = math.floor(value + 0.5)
    return math.abs(value - nearest) < 1e-7 and nearest or value
end

-- hs.window 会把起点和尺寸分别向下取整。先取共享边界，再相减，避免余数变成额外间隙。
local function boundedRect(x, y, right, bottom)
    x, y = math.floor(exactPixel(x)), math.floor(exactPixel(y))
    local w, h = math.floor(exactPixel(right))-x, math.floor(exactPixel(bottom))-y
    if w > 0 and h > 0 then return hs.geometry.rect(x, y, w, h) end
end

local function frameForArea(mode, max, area, m)
    if mode.type ~= "free" and (area.w < 1 or area.h < 1) then return nil end
    local right, bottom = area.x + area.w, area.y + area.h
    if mode.type == "maximized" then
        return hs.geometry.rect(area.x, area.y, area.w, area.h)
    elseif mode.type == "left-half" or mode.type == "right-half" then
        local w = (area.w - m.inner) * mode.ratio
        if mode.type == "left-half" then return boundedRect(area.x, area.y, area.x+w, bottom) end
        return boundedRect(right-w, area.y, right, bottom)
    elseif mode.type == "third" then
        -- pos 缺省只取宽度（全高窗口的 widthMode 只需要三分之一的宽度，位置另外记 relX）
        local step, col = (area.w + m.inner) / 3, (mode.pos or 1) - 1
        return boundedRect(area.x + step*col, area.y, area.x + step*(col+1) - m.inner, bottom)
    elseif mode.type == "corner" or mode.type == "top-half" or mode.type == "bottom-half" then
        local x, y = area.x, area.y
        if mode.type == "corner" then
            if mode.pos == "tr" or mode.pos == "br" then x = area.x + (area.w + m.inner)/2
            elseif mode.pos == "tl" or mode.pos == "bl" then right = area.x + (area.w - m.inner)/2
            else return nil end
        end
        local middle = area.y + area.h/2
        if mode.type == "bottom-half" or mode.pos == "bl" or mode.pos == "br" then y = middle
        else bottom = middle end
        return boundedRect(x, y, right, bottom)
    elseif mode.type == "full-height" then
        -- 宽度优先按记下来的分栏宽度（1/3、1/2、2/3、5/6）在新屏幕上重算，
        -- 没有分栏信息时才退回屏幕像素比例
        local newW
        if mode.widthMode then
            local wm = frameForArea(mode.widthMode, max, area, m)
            if wm and wm.w and wm.w > 0 then newW = wm.w end
        end
        newW = newW or max.w * mode.relW
        newW = math.min(newW, max.w)
        local newX = max.x + max.w * (mode.relX or 0)
        newX = math.max(max.x, math.min(newX, max.x + max.w - newW))
        return hs.geometry.rect(exactPixel(newX), area.y, exactPixel(newW), area.h)
    elseif mode.type == "center-two-thirds" then
        -- 居中 2/3：宽度取可用宽度的 2/3，全高，水平居中
        local usableW = max.w - m.left - m.right - m.inner
        local w = usableW * 2/3
        return hs.geometry.rect(area.x + (area.w - w) / 2, area.y, w, area.h)
    elseif mode.type == "center" then
        -- 在可用区域内居中，尺寸按记录的比例缩放
        local w = math.min(mode.relW * area.w, area.w)
        local h = math.min(mode.relH * area.h, area.h)
        return hs.geometry.rect(exactPixel(area.x + (area.w - w) / 2), exactPixel(area.y + (area.h - h) / 2),
            exactPixel(w), exactPixel(h))
    elseif mode.type == "free" then
        -- 自由：按相对整块屏幕的比例平移缩放
        local w = math.min(exactPixel(mode.relW * max.w), max.w)
        local h = math.min(exactPixel(mode.relH * max.h), max.h)
        local x = math.max(max.x, math.min(max.x + mode.relX * max.w, max.x + max.w - w))
        local y = math.max(max.y, math.min(max.y + mode.relY * max.h, max.y + max.h - h))
        return hs.geometry.rect(exactPixel(x), exactPixel(y), w, h)
    end

    return nil
end

-- 只计算目标矩形，跨屏移动和 Edge Dock 槽位重排也用它。
function layoutFrameFor(mode, max, win, targetScreen)
    if not mode or not max then return nil end
    return frameForArea(mode, max, getUsableArea(max, win, targetScreen))
end

-- 保留控制台和其他模块直接按布局移动的入口。
function applyLayoutMode(win, mode, screen)
    local frame = layoutFrameFor(mode, screen:frame(), win, screen)
    if frame then setWinFrame(win, frame) end
end

-- ============================================
-- 单窗口操作
-- ============================================

-- 窗口藏入槽位后，辅助功能有时仍把它报告为焦点窗口。显示中的预览可照常调整。
local function hiddenInDock(win, id)
    local slot = dockSlotOf(win, id)
    return slot and not slot.isShowing
end

-- 同一按键的定位、交换和属性记录使用同一份屏幕几何。
local function readGeometry(win, screens)
    local id = win:id()
    if not id or id <= 0 or hiddenInDock(win, id) then return end
    local frame = win:frame()
    if not frame or frame.w <= 0 or frame.h <= 0 then return end
    local screen = screenForWindowFrame(win, frame, screens)
    local screenId = screen and screen:id()
    if not screenId then return end
    local max = screens[screenId] or screen:frame()
    if not max or max.w <= 0 or max.h <= 0 then return end
    screens[screenId] = max
    local area, m = getUsableArea(max, win, screen)
    if area.w < 1 or area.h < 1 then return end
    return {win = win, id = id, frame = frame, screenId = screenId,
        max = max, area = area, margin = m, screens = screens}
end

local function geometryOf(win, screens)
    if not win then return end
    -- 焦点缓存和过滤器中的窗口可能刚被关闭，不能用残缺的几何覆盖撤销点。
    local ok, g = pcall(readGeometry, win, screens or {})
    if ok then return g end
end

local function place(g, target, remember)
    if not target or target.w < 1 or target.h < 1 then return false end
    -- setFrame 同样会向下取整。重复居中、最大化或贴边时保留真正的上一个位置。
    local frame = g.frame
    if math.floor(frame.x) == math.floor(target.x) and math.floor(frame.y) == math.floor(target.y)
        and math.floor(frame.w) == math.floor(target.w) and math.floor(frame.h) == math.floor(target.h) then
        -- 用户明确选择当前位置时，取消换屏期间排队的旧校验。
        if WindowProfile and WindowProfile.userChanged then WindowProfile.userChanged(g.win, frame, g.screens) end
        return true
    end
    if not setWinFrame(g.win, target, nil, frame, g.screens) then return false end
    if remember then saveWindowState(g.win, frame, g.id) end
    return true
end

-- 左右两侧使用同一套宽度与边距计算。只有实际位置与上次写入相符才推进档位。
local function halfScreen(side)
    local g = geometryOf(hs.window.focusedWindow())
    if not g then return end
    local mode = modeForArea(g.frame, g.max, g.area, g.margin)
    local previous = cycleState[g.id]
    local nextIndex = 1
    if previous and mode and mode.type == side and mode.ratio == WIDTH_FRACTIONS[previous] then
        nextIndex = previous % #WIDTH_FRACTIONS + 1
    end
    local target = {type = side, ratio = WIDTH_FRACTIONS[nextIndex]}
    local remember = not mode or not windowHistory[g.id]
    if place(g, frameForArea(target, g.max, g.area, g.margin), remember) then
        cycleState[g.id] = nextIndex
    end
end

Shortcuts.bind("left", function() halfScreen("left-half") end)
Shortcuts.bind("right", function() halfScreen("right-half") end)

-- 连按同一方向时依次经过三个位置。换方向、手动挪开后从对应边缘开始。
local function thirdScreen(step)
    local g = geometryOf(hs.window.focusedWindow())
    if not g then return end
    local state = thirdCycleState[g.id]
    local pos = step == 1 and 1 or 3
    local width = (g.area.w - g.margin.inner * 2) / 3
    if state and state.step == step and approx(g.frame.w, width, 30)
        and approx(g.frame.x, g.area.x + (width + g.margin.inner) * (state.pos - 1), 10) then
        pos = (state.pos - 1 + step) % 3 + 1
    end
    local target = frameForArea({type = "third", pos = pos}, g.max, g.area, g.margin)
    if place(g, target, true) then thirdCycleState[g.id] = {pos = pos, step = step} end
end

Shortcuts.bind("thirdLeft", function() thirdScreen(1) end)
Shortcuts.bind("thirdRight", function() thirdScreen(-1) end)

-- 固定布局与换屏重排共用计算方式。保留原尺寸的操作由回调计算位置。
local function bindLayout(key, layout)
    Shortcuts.bind(key, function()
        local g = geometryOf(hs.window.focusedWindow())
        if not g then return end
        local target
        if type(layout) == "function" then
            target = layout(g.frame, g.area, g.max)
        else
            target = frameForArea(layout, g.max, g.area, g.margin)
        end
        place(g, target, true)
    end)
end

bindLayout("top", {type = "top-half"})
bindLayout("maximize", {type = "maximized"})
bindLayout("topLeft", {type = "corner", pos = "tl"})
bindLayout("topRight", {type = "corner", pos = "tr"})
bindLayout("bottomLeft", {type = "corner", pos = "bl"})
bindLayout("bottomRight", {type = "corner", pos = "br"})

bindLayout("center", function(frame, area)
    return hs.geometry.rect(area.x + (area.w - frame.w) / 2, area.y + (area.h - frame.h) / 2,
        frame.w, frame.h)
end)

bindLayout("large", function(_, area)
    local gap = 10
    return boundedRect(area.x + gap, area.y + gap, area.x + area.w - gap, area.y + area.h - gap)
end)

bindLayout("height", function(frame, area)
    return hs.geometry.rect(frame.x, area.y, frame.w, area.h)
end)

-- 贴边不留应用边距。
bindLayout("edgeLeft", function(frame, _, max)
    return hs.geometry.rect(max.x, frame.y, frame.w, frame.h)
end)

bindLayout("edgeRight", function(frame, _, max)
    return hs.geometry.rect(max.x + max.w - frame.w, frame.y, frame.w, frame.h)
end)

Shortcuts.bind("undo", function()
    restoreWindow(hs.window.focusedWindow())
end)

-- 居中窗口对称伸缩，靠右窗口保持右边缘，其他窗口保持左边缘。
local function resizeWidth(delta)
    local g = geometryOf(hs.window.focusedWindow())
    if not g then return end
    local frame, area, max = g.frame, g.area, g.max
    local newW = math.min(frame.w + delta, area.w)
    if delta < 0 then newW = math.min(area.w, math.max(newW, ResizeConfig.minWidth)) end
    local actualDelta = newW - frame.w
    local newX = frame.x
    if approx(frame.x, area.x + (area.w - frame.w) / 2, 20) then
        newX = frame.x - actualDelta / 2
    elseif approx(frame.x + frame.w, area.x + area.w, 20) or approx(frame.x + frame.w, max.x + max.w, 20) then
        newX = frame.x - actualDelta
    end
    newX = math.max(area.x, math.min(newX, area.x + area.w - newW))
    place(g, hs.geometry.rect(newX, frame.y, newW, frame.h))
end

Shortcuts.bind("wider", function() resizeWidth(ResizeConfig.step) end)
Shortcuts.bind("narrower", function() resizeWidth(-ResizeConfig.step) end)

-- ============================================
-- 显示器切换
-- ============================================

-- 连续左右移动只重放最后一次。窗口关闭、改了布局或没有相邻屏时不补写。
local pendingMoves = {}
local function moveToAdjacentScreen(direction)
    local win = hs.window.focusedWindow()
    if not win then return end
    local valid, id = pcall(win.id, win)
    if not valid or not id or id <= 0 or hiddenInDock(win, id) then return end
    local mode = WindowProfile and WindowProfile.getMode(win)
    local ok, moved = pcall(win[direction], win)
    if not ok or not moved or not WindowProfile then return end
    local async = AutoPolicy.async
    if pendingMoves[id] then async.cancel(pendingMoves[id]) end
    local timer
    timer = async.after(0.15, function()
        if pendingMoves[id] ~= timer then return end
        pendingMoves[id] = nil
        pcall(function()
            if win:id() ~= id or hiddenInDock(win, id) or WindowProfile.getMode(win) ~= mode then return end
            WindowProfile.apply(win, mode)
        end)
    end)
    pendingMoves[id] = timer
end

Shortcuts.bind("east", function() moveToAdjacentScreen("moveOneScreenEast") end)
Shortcuts.bind("west", function() moveToAdjacentScreen("moveOneScreenWest") end)

-- 从左到右循环，同一列按从上到下。每块屏幕只读一次边界，不改变系统枚举顺序。
local function before(a, b)
    if a.max.x ~= b.max.x then return a.max.x < b.max.x end
    if a.max.y ~= b.max.y then return a.max.y < b.max.y end
    return a.screenId < b.screenId
end

local function getNextScreen(current)
    local first, following
    local cache = current.screens
    for _, screen in ipairs(cache.screens or hs.screen.allScreens()) do
        local id = screen:id()
        if id and id ~= current.screenId then
            local ok, max = pcall(screen.frame, screen)
            if ok and max and max.w > 0 and max.h > 0 then
                cache[id] = max
                local candidate = {screen = screen, screenId = id, max = max}
                if not first or before(candidate, first) then first = candidate end
                if before(current, candidate) and (not following or before(candidate, following)) then
                    following = candidate
                end
            end
        end
    end
    return following or first
end

local function moveToOtherScreen()
    local g = geometryOf(hs.window.focusedWindow())
    if not g then return end
    local nextScreen = getNextScreen(g)
    if not nextScreen then
        return Feedback.show("❌", "只有一个显示器，无法移动", {timeout = 1})
    end

    -- 手动固定为自由布局时，即便接近某个分栏宽度也不应重新吸附。
    local saved = WindowProfile and WindowProfile.getMode and WindowProfile.getMode(g.win)
    local mode = saved and saved.pinned and saved or modeForArea(g.frame, g.max, g.area, g.margin)
    local max, target = nextScreen.max
    if mode then
        target = layoutFrameFor(mode, max, g.win, nextScreen.screen)
    else
        -- 自由窗口保持原有尺寸，按目标屏幕居中。
        local frame = g.frame
        target = hs.geometry.rect(max.x + (max.w - frame.w) / 2, max.y + (max.h - frame.h) / 2,
            frame.w, frame.h)
    end
    if place(g, target) then log("已移动到 %s", nextScreen.screen:name() or "?") end
end

Shortcuts.bind("otherScreen", moveToOtherScreen)

-- ============================================
-- 与上一个焦点窗口交换位置与前后层次（大小不变）
-- ============================================

local previousFocusedWindow = nil
local currentFocusedWindow = nil

-- 同时接收启动时已有的焦点，第一次切换窗口后即可交换。
local swapFilter = hs.window.filter.new(true)
local function clearFocusCache()
    if invalidateFocusedWindowCache then invalidateFocusedWindowCache() end
end

swapFilter:subscribe(hs.window.filter.windowFocused, function(win)
    clearFocusCache()
    if win and win ~= currentFocusedWindow then
        previousFocusedWindow = currentFocusedWindow
        currentFocusedWindow = win
    end
end, true)

-- 关闭窗口或切到无窗口应用时，未必立即有下一次 windowFocused。
if hs.window.filter.windowUnfocused then
    swapFilter:subscribe(hs.window.filter.windowUnfocused, clearFocusCache)
end
if hs.window.filter.windowDestroyed then
    swapFilter:subscribe(hs.window.filter.windowDestroyed, function(win)
        if win == currentFocusedWindow then currentFocusedWindow = nil end
        if win == previousFocusedWindow then previousFocusedWindow = nil end
        clearFocusCache()
    end)
end

-- 取窗口的布局属性：优先按当前几何识别（识别不出时才用 lib/window_profile.lua 里
-- 切换屏幕时保存的属性），仍识别不出就按屏幕相对比例当作「自由」
-- 注意顺序：WindowProfile 的记录有 0.4s 防抖，刚交换完马上再按一次时记录还是旧的，
-- 若优先用记录，第二次计算出的位置和第一次一样，看起来就像「第二次没反应」
local function layoutModeOf(g)
    local frame, max = g.frame, g.max
    local mode = modeForArea(frame, max, g.area, g.margin)
    if mode then return mode end

    if WindowProfile and WindowProfile.getMode then
        mode = WindowProfile.getMode(g.win)
        if mode then return mode end
    end

    return {
        type = "free",
        relX = (frame.x - max.x) / max.w,
        relY = (frame.y - max.y) / max.h,
        relW = frame.w / max.w,
        relH = frame.h / max.h,
    }
end

-- 按布局属性求该属性对应的「位置」（左上角坐标）
-- 保留自身大小，按自身的应用边距限制位置。
local function positionForMode(mode, g)
    local area, m, max = g.area, g.margin, g.max
    local w, h = g.frame.w, g.frame.h
    local t = mode.type
    local x, y = area.x, area.y

    if t == "right-half" then
        x = area.x + area.w - w
    elseif t == "third" then
        local thirdW = (area.w - m.inner * 2) / 3
        x = area.x + (thirdW + m.inner) * ((mode.pos or 1) - 1)
    elseif t == "corner" then
        if mode.pos == "tr" or mode.pos == "br" then
            x = area.x + (area.w + m.inner) / 2
        end
        if mode.pos == "bl" or mode.pos == "br" then
            y = area.y + area.h - h
        end
    elseif t == "full-height" or t == "free" then
        x = max.x + max.w * (mode.relX or 0)
        if t == "free" then
            y = max.y + max.h * (mode.relY or 0)
        end
    elseif t == "center-two-thirds" then
        x = area.x + (area.w - w) / 2
    elseif t == "center" then
        x = area.x + (area.w - w) / 2
        y = area.y + (area.h - h) / 2
    elseif t == "bottom-half" then
        y = area.y + area.h - h
    end

    x = math.max(area.x, math.min(x, area.x + area.w - w))
    y = math.max(area.y, math.min(y, area.y + area.h - h))
    return hs.geometry.rect(exactPixel(x), exactPixel(y), w, h)
end

-- isVisible() 也可能命中另一个桌面的窗口。只有两者都在当前桌面的层叠列表中才交换。
local function swapOrder(current, previous)
    local ok, list = pcall(hs.window.orderedWindows)
    if not ok or not list then return end
    local seen, seenPrev
    for _, win in ipairs(list) do
        local valid, id = pcall(win.id, win)
        if valid and id == current.id then
            if seenPrev then return true, current.win end
            seen = true
        elseif valid and id == previous.id then
            if seen then return true, previous.win end
            seenPrev = true
        end
    end
    -- orderedWindows 跳过没有 Dock 图标的辅助应用。仅在列表缺失时补查，
    -- 确认两个窗口都在当前桌面才交换，前后顺序不明时不改焦点。
    local byPid = {}
    return (seen or windowOnCurrentSpace(current, byPid, true))
        and (seenPrev or windowOnCurrentSpace(previous, byPid, true))
end

local function canSwapPrevious(win)
    if not win or not win:isStandard() then return false end
    if win.isVisible and not win:isVisible() then return false end
    return not (win.isFullScreen and win:isFullScreen())
end

local function swapWithPreviousWindow()
    local screens = {}
    local current = geometryOf(hs.window.focusedWindow(), screens)
    if not current then return Feedback.show("❌", "没有选中窗口", {timeout = 1}) end
    local ok, usable = pcall(canSwapPrevious, previousFocusedWindow)
    local previous = ok and usable and geometryOf(previousFocusedWindow, screens)
    if not previous then return Feedback.show("❌", "没有上一个窗口", {timeout = 1}) end
    if previous.id == current.id then
        return Feedback.show("❌", "没有可交换的窗口", {timeout = 1})
    end
    if previous.screenId ~= current.screenId then
        return Feedback.show("❌", "窗口不在同一屏幕，无法交换", {timeout = 1})
    end

    local available, toFront = swapOrder(current, previous)
    if not available then return Feedback.show("❌", "当前桌面没有可交换的窗口", {timeout = 1}) end
    local target = positionForMode(layoutModeOf(previous), current)
    local otherTarget = positionForMode(layoutModeOf(current), previous)
    if not setWinFrame(current.win, target, nil, current.frame, screens) then
        return Feedback.show("❌", "窗口交换失败", {timeout = 1})
    end
    if not setWinFrame(previous.win, otherTarget, nil, previous.frame, screens) then
        local restored = setWinFrame(current.win, current.frame, nil, target, screens)
        return Feedback.show("❌", restored and "窗口交换失败" or "窗口交换失败，当前窗口未能还原", {timeout = 1})
    end

    -- 两扇都写入成功后再更新撤销记录和焦点。
    saveWindowState(current.win, current.frame, current.id)
    saveWindowState(previous.win, previous.frame, previous.id)
    if toFront then
        pcall(toFront.raise, toFront)
        pcall(toFront.focus, toFront)
        clearFocusCache()
    end
end

Shortcuts.bind("swap", swapWithPreviousWindow)
