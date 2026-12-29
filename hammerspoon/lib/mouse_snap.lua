-- ============================================
-- 鼠标贴边吸附（Rectangle 风格拖拽）
--
-- 拖动窗口时：
--   左右边缘 -> 半屏
--   四角     -> 1/4 屏
--   顶部     -> 左 1/3 / 左 2/3 / 居中 2/3 / 右 2/3 / 右 1/3
--               （按鼠标水平位置决定，详见 topZones）
--
-- 顶部判定：
--   鼠标要进到可用区最顶部几像素（topBand，默认 4px），
--   同时窗口上沿已经贴近可用区上沿（topWindowMargin）时触发。
--
-- 性能要点：
--   1. 不监听 leftMouseDragged。拖动事件全部交给系统原生处理，
--      避免每个事件同步穿过 Lua 桥导致掉帧。
--   2. 左键按下才启动 60Hz 定时器，松开就停。轮询同时兜底漏掉的抬起事件。
--   3. 拖动过程中只画 hs.canvas 预览，松开鼠标时才真正设置窗口 frame。
--   4. 窗口 frame 只在需要确认「真的在拖窗口」和「是否到顶」时读取，
--      首次进入热区及时刷新，持续停留时做 80ms 节流。
-- ============================================

local log = require("feedback").logger("MouseSnap")

local M = {}

local cfg = MouseSnapConfig or {}
local EDGE = cfg.edgeSize or 24
local HYSTERESIS = math.max(0, cfg.hysteresis or 6)
local TOP_BAND = cfg.topBand or 4
local TOP_WINDOW_MARGIN = cfg.topWindowMargin or 20
local CORNER_RATIO = cfg.cornerRatio or 0.08
local MIN_DRAG = cfg.minDrag or 20
local MIN_FRAME_CHANGE = cfg.minFrameChange or 8
local TITLE_BAR_MAX = cfg.titleBarMax or 100
local FRAME_CHECK_INTERVAL = 0.08
local APPLY_DELAY = 0.08
local POLL_INTERVAL = 1 / 60

local preview = nil
local previewShowing = false
local pollTimer = nil
local buttonTap = nil
local state = nil
local async = AutoPolicy.async
local pending = {}

local function cancelPending()
    for _, timer in ipairs(pending) do async.cancel(timer) end
    pending = {}
end

-- ============================================
-- 基础工具
-- ============================================

local function pointInFrame(point, frame)
    return point.x >= frame.x and point.x <= frame.x + frame.w
       and point.y >= frame.y and point.y <= frame.y + frame.h
end

local function isEligible(win)
    if not win then return false end
    local ok, standard, fullscreen = pcall(function()
        return win:isStandard(), win:isFullScreen()
    end)
    return ok and standard and not fullscreen
end

-- 确认窗口真的被移动（而不是选文字/拖文件）：位置变化且尺寸基本不变
local function frameChanged(base, frame)
    local moved = math.abs(frame.x - base.x) > MIN_FRAME_CHANGE
               or math.abs(frame.y - base.y) > MIN_FRAME_CHANGE
    local resized = math.abs(frame.w - base.w) > MIN_FRAME_CHANGE
                 or math.abs(frame.h - base.h) > MIN_FRAME_CHANGE
    return moved, resized
end

-- 快速甩到边缘时，第一次采样可能已是终点。只有抓取位置和尺寸都吻合，
-- 才把上次记录的窗口当作起点，避免旧快照把选文字、拖文件误判为拖窗口。
local function dragOrigin(win, frame, down, point)
    local snap = WindowProfile and WindowProfile.snapshots[win:id()]
    local before = snap and snap.frame
    if not before or not pointInFrame(down, before) then return end
    local moved, resized = frameChanged(before, frame)
    if not moved or resized then return end
    local grabX, grabY = down.x - before.x, down.y - before.y
    if math.abs(point.x - frame.x - grabX) > MIN_FRAME_CHANGE then return end
    if math.abs(point.y - frame.y - grabY) <= MIN_FRAME_CHANGE then return before end

    -- 鼠标能进入菜单栏，但窗口上沿会被系统挡住，纵向抓取偏移不再相等。
    if grabY <= TITLE_BAR_MAX and point.y <= frame.y + TOP_BAND
        and point.y >= frame.y - TITLE_BAR_MAX and frame.y < before.y then
        return before
    end
end

-- 正在拖动的窗口。优先用焦点窗口（拖动一个可见窗口时它通常已经获得焦点），
-- 只有焦点窗口不包含鼠标位置时才退回有序窗口列表。
local function windowAtPoint(point, down)
    local fallback, fallbackFrame
    local function check(win)
        if not isEligible(win) then return end
        local ok, frame = pcall(function() return win:frame() end)
        if not ok or not frame then return end
        local origin = dragOrigin(win, frame, down, point)
        if origin or pointInFrame(point, frame) then return frame, origin end
        -- 拖动缩放手柄时鼠标可能略微落在窗口外，保留按下点作为候选。
        if not fallback and pointInFrame(down, frame) then
            fallback, fallbackFrame = win, frame
        end
    end

    local focused = hs.window.focusedWindow()
    local frame, origin = check(focused)
    if frame then return focused, frame, origin end

    local ok, windows = pcall(hs.window.orderedWindows)
    if ok and windows then
        for _, win in ipairs(windows) do
            if win ~= focused then
                frame, origin = check(win)
                if frame then return win, frame, origin end
            end
        end
    end
    return fallback, fallbackFrame
end

-- 一次性缓存所有屏幕的 frame 与可用区域，拖动期间不再查询屏幕 API
-- frame 是可见区域（菜单栏下方），用于布局；hitFrame 是全屏区域，用于鼠标命中判断
local function collectScreens(win)
    local screens = {}
    for _, screen in ipairs(hs.screen.allScreens()) do
        local ok, frame = pcall(function() return screen:frame() end)
        local okFull, full = pcall(function() return screen:fullFrame() end)
        if ok and frame then
            screens[#screens + 1] = {
                screen = screen,
                frame = frame,
                hitFrame = okFull and full or frame,
                area = getUsableArea(frame, win, screen),
            }
        end
    end
    return screens
end

local function entryAtPoint(point, screens)
    for _, entry in ipairs(screens) do
        -- 左闭右开、上闭下开，拼接处只属于一块屏幕。
        local f = entry.hitFrame
        if point.x >= f.x and point.x < f.x + f.w
            and point.y >= f.y and point.y < f.y + f.h then return entry end
    end
    return nil
end

-- ============================================
-- 吸附区域判断（纯 Lua）
-- ============================================

-- 复用布局对象，直接比较引用即可判断预览是否需要更新。
local topZones = {
    { type = "third", pos = 1, isTop = true },
    { type = "left-half", ratio = 2 / 3, isTop = true },
    { type = "center-two-thirds", isTop = true },
    { type = "right-half", ratio = 2 / 3, isTop = true },
    { type = "third", pos = 3, isTop = true },
}
local topBounds = { 0, 1/6, 1/3, 2/3, 5/6, 1 }
local left = {
    top = { type = "corner", pos = "tl" },
    half = { type = "left-half", ratio = 0.5 },
    bottom = { type = "corner", pos = "bl" },
}
local right = {
    top = { type = "corner", pos = "tr" },
    half = { type = "right-half", ratio = 0.5 },
    bottom = { type = "corner", pos = "br" },
}

local function zoneAt(st, point)
    local entry = entryAtPoint(point, st.screens)
    if not entry then return end
    local area, frame = entry.area, entry.frame
    -- 只有已命中且仍在同一屏的区域才有回退余量，不扩大首次触发范围。
    local prev = st.entry == entry and st.zone or nil
    local side = point.x < frame.x + frame.w / 2 and left or right
    local pad = (prev == side.top or prev == side.half or prev == side.bottom) and HYSTERESIS or 0
    local distance = math.min(point.x - frame.x, frame.x + frame.w - point.x)
    if distance <= EDGE + pad then
        local h = math.min(math.max(area.h * CORNER_RATIO, 50), 120)
        if prev == side.half then h = h - HYSTERESIS end
        if point.y <= area.y + h + (prev == side.top and HYSTERESIS or 0) then
            return side.top, entry
        elseif point.y >= area.y + area.h - h - (prev == side.bottom and HYSTERESIS or 0) then
            return side.bottom, entry
        end
        return side.half, entry
    end

    local keepTop = prev and prev.isTop
    if point.y > area.y + TOP_BAND + (keepTop and HYSTERESIS or 0) then return end
    local x = point.x - area.x
    if keepTop and HYSTERESIS > 0 then
        for i, zone in ipairs(topZones) do
            if zone == prev and x >= area.w * topBounds[i] - HYSTERESIS
                and x <= area.w * topBounds[i+1] + HYSTERESIS then return prev, entry end
        end
    end
    for i = 1, 4 do
        local boundary = area.w * topBounds[i+1]
        if x < boundary or (i >= 3 and x == boundary) then return topZones[i], entry end
    end
    return topZones[5], entry
end

-- ============================================
-- 预览画布
-- ============================================

local function ensurePreview()
    if preview then return preview end

    preview = hs.canvas.new({ x = 0, y = 0, w = 1, h = 1 })
    preview:level(hs.canvas.windowLevels.overlay)
    preview:behavior(hs.canvas.windowBehaviors.canJoinAllSpaces
        + hs.canvas.windowBehaviors.stationary
        + hs.canvas.windowBehaviors.ignoresCycle)
    preview:clickActivating(false)
    preview:appendElements({
        type = "rectangle",
        action = "fill",
        fillColor = cfg.previewColor or { red = 0.04, green = 0.52, blue = 1.0, alpha = 0.22 },
        roundedRectRadii = { xRadius = 10, yRadius = 10 },
    }, {
        type = "rectangle",
        action = "stroke",
        strokeColor = cfg.previewBorderColor or { red = 0.04, green = 0.52, blue = 1.0, alpha = 0.85 },
        strokeWidth = 2,
        roundedRectRadii = { xRadius = 10, yRadius = 10 },
    })
    return preview
end

local function showPreview(rect)
    local canvas = ensurePreview()
    canvas:frame({ x = rect.x, y = rect.y, w = rect.w, h = rect.h })
    if not previewShowing then
        canvas:show()
        previewShowing = true
    end
end

local function hidePreview()
    if preview and previewShowing then
        preview:hide()
        previewShowing = false
    end
end

-- ============================================
-- 拖动状态
-- ============================================

local function resetState()
    state = nil
    hidePreview()
end

local function initDrag(point, now, down)
    local win, frame, origin = windowAtPoint(point, down)
    if not win or (AppExclusions and AppExclusions.window(win, "snap")) then return nil end

    local base = origin or frame
    local titleBarDrag = pointInFrame(down, base) and down.y - base.y <= TITLE_BAR_MAX
    -- 上沿缩放也可能在首帧前完成，不能套用「贴顶拖不动」的例外。
    local snap = WindowProfile and WindowProfile.snapshots[win:id()]
    if titleBarDrag and snap and pointInFrame(down, snap.frame) then
        local _, resized = frameChanged(snap.frame, frame)
        if resized then titleBarDrag = false end
    end
    return {
        win = win,
        down = down,
        initialized = true,
        baseFrame = base,
        moved = origin ~= nil,
        currentFrame = frame,
        frameTime = now,
        titleBarDrag = titleBarDrag,
    }
end

-- 读取窗口 frame，80ms 内复用缓存
local function getFrame(st, now, force)
    if force or not st.frameTime or now - st.frameTime >= FRAME_CHECK_INTERVAL then
        local ok, frame = pcall(function() return st.win:frame() end)
        if not ok or not frame then
            st.invalid = true
            return nil
        end
        st.currentFrame = frame
        st.frameTime = now
    end
    return st.currentFrame
end

-- 预览与松手共用同一判定。贴顶拖不动时的标题栏例外只对顶部有效。
local function resolveZone(st, point, now, finalFrame)
    -- 小幅缩放和两帧间完成的普通拖选仅记录几何，不需要查询全部显示器。
    st.screens = st.screens or collectScreens(st.win)
    local zone, entry = zoneAt(st, point)
    if not zone then return end
    if not st.moved or zone.isTop then
        -- 首次进入热区时，初始化读到的窗口位置可能已经过时。
        local refresh = not st.edgeChecked and now > st.frameTime
        st.edgeChecked = true
        local frame = finalFrame or getFrame(st, now, refresh)
        if not frame then return end
        local moved, resized = frameChanged(st.baseFrame, frame)
        if resized then
            st.invalid = true
            return
        end
        st.moved = st.moved or moved
        if zone.isTop and frame.y > entry.area.y + TOP_WINDOW_MARGIN then return end
        if not st.moved and not (zone.isTop and st.titleBarDrag) then return end
    end
    return zone, entry
end

-- 吸附写入和两次校验都属于本次拖动；新的操作优先。
local function afterDrag(delay, win, fn)
    local mode = WindowProfile and WindowProfile.getMode(win)
    pending[#pending + 1] = async.after(delay, function()
        if AppExclusions and (AppExclusions.frontmost("snap") or AppExclusions.window(win, "snap")) then return end
        if not isEligible(win) then return end
        if WindowProfile and WindowProfile.getMode(win) ~= mode then return end
        fn()
    end)
end

local function applySnap(win, zone, entry)
    local target = layoutFrameFor(zone, entry.frame, win, entry.screen)
    if not target then return end

    local max, screen = getWinScreen(win)
    local frame = win:frame()
    if not frame then return end
    if not detectLayoutModeForFrame(frame, max, win, screen) then
        saveWindowState(win, frame)
    end

    setWinFrame(win, target, true)

    -- 原生拖动刚结束时，macOS/应用偶尔只接受位置、不接受尺寸。
    -- 稍后回读校验，尺寸不对就补一次（拖动会话可能结束得比较晚，校验两次）。
    local function verify(delay, retry)
        afterDrag(delay, win, function()
            local okNow, nowFrame = pcall(function() return win:frame() end)
            if not okNow or not nowFrame then return end

            local atTarget = math.abs(nowFrame.x - target.x) <= 8
                         and math.abs(nowFrame.y - target.y) <= 8
            local sizeOK = math.abs(nowFrame.w - target.w) <= 4
                       and math.abs(nowFrame.h - target.h) <= 4
            if atTarget and not sizeOK then
                setWinFrame(win, target, true)
            end
            if retry then verify(0.20, false) end
        end)
    end
    verify(0.15, true)
end

-- ============================================
-- 轮询状态机
-- ============================================

local function finishDrag(st, point)
    if not st.initialized or not isEligible(st.win) then return end

    -- 鼠标移动很快时可能还没通过节流检查，这里强制读一次最新 frame
    local now = hs.timer.secondsSinceEpoch()
    local frame = getFrame(st, now, true)
    if not frame then return end

    -- 抵达拖动阈值时窗口可能已移动大半段。额外对照上一次快照，
    -- 让快速拖动和无法吸附的手动缩放也能覆盖换屏前的属性。
    local moved, resized = frameChanged(st.baseFrame, frame)
    if WindowProfile then
        local snap = WindowProfile.snapshots[st.win:id()]
        local changed = snap and (snap.frame.x ~= frame.x or snap.frame.y ~= frame.y
            or snap.frame.w ~= frame.w or snap.frame.h ~= frame.h)
        local nearEdge = math.abs(point.x - frame.x) <= 10 or math.abs(point.x - frame.x - frame.w) <= 10
            or math.abs(point.y - frame.y) <= 10 or math.abs(point.y - frame.y - frame.h) <= 10
        if moved or resized or (changed and (st.titleBarDrag or nearEdge)) then
            WindowProfile.userChanged(st.win, frame)
        end
    end
    if st.invalid or resized or st.recordOnly then return end

    -- 用松手时的实际位置重算区域，避免最后 80ms 内刚好跨过顶部的判定被漏掉
    local zone, entry = resolveZone(st, point, now, frame)
    if not zone then return end

    local win = st.win
    afterDrag(APPLY_DELAY, win, function()
        applySnap(win, zone, entry)
    end)
end

local function release(point)
    local st = state
    if not st then return end
    pollTimer:stop()
    resetState()

    -- 普通点击不做 AX 查询。快速拖动可能在首次采样前已结束。
    local dx, dy = point.x - st.down.x, point.y - st.down.y
    if not st.initialized and (st.invalid or dx * dx + dy * dy < 16) then return end
    -- 不在鼠标事件回调里同步读取窗口，等系统完成拖动。
    pending[#pending + 1] = async.after(0, function()
        if not st.initialized then
            st = initDrag(point, hs.timer.secondsSinceEpoch(), st.down)
            if not st then return end
            st.recordOnly = dx * dx + dy * dy < MIN_DRAG * MIN_DRAG or not st.moved
        end
        finishDrag(st, point)
    end)
end

local function poll()
    local st = state
    if not st then return end
    if not hs.eventtap.checkMouseButtons().left then
        release(hs.mouse.absolutePosition())
        return
    end
    if st.invalid then return end

    local point = hs.mouse.absolutePosition()
    local now = hs.timer.secondsSinceEpoch()

    if not st.initialized then
        local dx = point.x - st.down.x
        local dy = point.y - st.down.y
        if dx * dx + dy * dy < MIN_DRAG * MIN_DRAG then return end

        local dragState = initDrag(point, now, st.down)
        if not dragState then
            st.invalid = true
            return
        end
        state = dragState
        st = dragState
    end

    local zone, entry = resolveZone(st, point, now)
    if zone == st.zone and entry == st.entry then return end
    st.zone, st.entry = zone, entry
    local target = zone and cfg.preview ~= false and layoutFrameFor(zone, entry.frame, st.win, entry.screen)
    if target then showPreview(target) else hidePreview() end
end

-- ============================================
-- 启停
-- ============================================

function M.start()
    if M.isRunning() then return end
    if buttonTap then M.stop() end
    pollTimer = hs.timer.new(POLL_INTERVAL, poll)
    local types = hs.eventtap.event.types
    buttonTap = hs.eventtap.new({types.leftMouseDown, types.leftMouseUp}, function(event)
        if AppExclusions and AppExclusions.frontmost("snap") then return false end
        if event:getType() == types.leftMouseDown then
            cancelPending()
            resetState()
            state = { down = event:location() }
            pollTimer:start()
        elseif event:getType() == types.leftMouseUp then
            release(event:location())
        end
        return false
    end)
    buttonTap:start()
    log("鼠标贴边吸附已启动")
end

function M.stop()
    if buttonTap then buttonTap:stop() end
    if pollTimer then pollTimer:stop() end
    buttonTap, pollTimer = nil, nil
    cancelPending()
    resetState()
    log("鼠标贴边吸附已停止")
end

function M.isRunning()
    return buttonTap ~= nil and buttonTap:isEnabled()
end

function M.isDragging(win)
    return state and state.win and state.win:id() == win:id()
end

MouseSnap = M

if AppExclusions then
    AppExclusions.onChange("snap", function(paused)
        if not paused then return end
        if pollTimer then pollTimer:stop() end
        cancelPending()
        resetState()
    end)
end

if cfg.enabled ~= false then
    M.start()
end

return M
