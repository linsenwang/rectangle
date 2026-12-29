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
local pending, session

-- 松手、写入和两次校验依次执行，任一时刻最多有一个待执行的回调。
local function cancelPending()
    if pending then async.cancel(pending) pending = nil end
end

local function schedule(delay, fn)
    pending = async.after(delay, function()
        pending = nil
        fn()
    end)
end

-- ============================================
-- 基础工具
-- ============================================

local function pointInFrame(point, frame)
    return point.x >= frame.x and point.x <= frame.x + frame.w
       and point.y >= frame.y and point.y <= frame.y + frame.h
end

local function windowId(win)
    if not win then return end
    local ok, id = pcall(win.id, win)
    if ok and id and id > 0 then return id end
end

local function readFrame(win)
    local ok, frame = pcall(win.frame, win)
    if ok and frame and frame.w > 0 and frame.h > 0 then return frame end
end

local function eligible(win, id)
    -- 延迟期间窗口已关闭、最小化或被用户停靠时，不能继续写入。
    if id then
        if win:id() ~= id or (win.isMinimized and win:isMinimized()) then return false end
        local slot = EdgeDock and dockSlotOf(win, id)
        if slot and not slot.isShowing then return false end
    end
    return win:isStandard() and not win:isFullScreen()
end

local function isEligible(win, id)
    local ok, valid = pcall(eligible, win, id)
    return ok and valid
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
local function dragOrigin(id, frame, down, point)
    local snap = WindowProfile and WindowProfile.snapshots[id]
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
    local fallback, fallbackFrame, fallbackId
    local function check(win)
        local id = windowId(win)
        if not id then return end
        local frame = readFrame(win)
        if not frame then return end
        local origin = dragOrigin(id, frame, down, point)
        -- 只对可能命中的窗口发起额外 AX 标准窗口和全屏检查。
        if origin or pointInFrame(point, frame) then
            if isEligible(win) then return frame, origin, id end
        -- 拖动缩放手柄时鼠标可能略微落在窗口外，保留按下点作为候选。
        elseif not fallback and pointInFrame(down, frame) and isEligible(win) then
            fallback, fallbackFrame, fallbackId = win, frame, id
        end
    end

    local found, focused = pcall(hs.window.focusedWindow)
    if not found then focused = nil end
    local frame, origin, id = check(focused)
    if frame then return focused, frame, origin, id end

    local ok, windows = pcall(hs.window.orderedWindows)
    if ok and windows then
        for _, win in ipairs(windows) do
            if win ~= focused then
                frame, origin, id = check(win)
                if frame then return win, frame, origin, id end
            end
        end
    end
    return fallback, fallbackFrame, nil, fallbackId
end

-- 命中检测只需要完整边界。待鼠标真正进入一块屏幕，再缓存它的可用区域和应用边距。
local function collectScreens()
    local screens = {}
    local ok, list = pcall(hs.screen.allScreens)
    if not ok or not list then return screens end
    for _, screen in ipairs(list) do
        local valid, hit = pcall(screen.fullFrame, screen)
        if not valid or not hit then valid, hit = pcall(screen.frame, screen) end
        if valid and hit then screens[#screens + 1] = {screen=screen, hitFrame=hit} end
    end
    return screens
end

local function readArea(entry, win)
    local screen = entry.screen
    entry.frame, entry.id = screen:frame(), screen:id()
    if entry.frame and entry.id then entry.area = getUsableArea(entry.frame, win, screen) end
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
-- 吸附区域判断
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
    if not entry.area and (not pcall(readArea, entry, st.win) or not entry.area) then
        st.invalid = true
        return
    end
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
    local win, frame, origin, id = windowAtPoint(point, down)
    if not win or (AppExclusions and AppExclusions.window(win, "snap")) then return nil end

    local base = origin or frame
    local titleBarDrag = pointInFrame(down, base) and down.y - base.y <= TITLE_BAR_MAX
    -- 上沿缩放也可能在首帧前完成，不能套用「贴顶拖不动」的例外。
    local snap = WindowProfile and WindowProfile.snapshots[id]
    if titleBarDrag and snap and snap.frame and pointInFrame(down, snap.frame) then
        local _, resized = frameChanged(snap.frame, frame)
        if resized then titleBarDrag = false end
    end
    return {
        win = win,
        id = id,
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
local function getFrame(st, now)
    now = now or hs.timer.secondsSinceEpoch()
    -- 首次进入热区时，初始化读到的窗口位置可能已经过时。
    local refresh = not st.edgeChecked and now > st.frameTime
    st.edgeChecked = true
    if refresh or now - st.frameTime >= FRAME_CHECK_INTERVAL then
        local frame = readFrame(st.win)
        if not frame then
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
    st.screens = st.screens or collectScreens()
    local zone, entry = zoneAt(st, point)
    if not zone then return end
    if not st.moved or zone.isTop then
        local frame = finalFrame or getFrame(st, now)
        if not frame then return end
        local moved, resized = frameChanged(st.baseFrame, frame)
        if resized then
            st.invalid = true
            return
        end
        st.moved = st.moved or moved
        if zone.isTop and (frame.y > entry.area.y + TOP_WINDOW_MARGIN
            or frame.y < entry.hitFrame.y - TOP_WINDOW_MARGIN) then return end
        -- 贴顶拖不动的标题栏例外只对按下时的屏幕有效，避免跨屏拖选误吸附。
        if not st.moved and not (zone.isTop and st.titleBarDrag
            and entryAtPoint(st.down, st.screens) == entry) then return end
    end
    return zone, entry
end

-- 吸附写入和两次校验都属于本次拖动；新的操作优先。
local function afterDrag(delay, win, fn)
    local mode = WindowProfile and WindowProfile.getMode(win)
    schedule(delay, function()
        if AppExclusions and (AppExclusions.frontmost("snap") or AppExclusions.window(win, "snap")) then return end
        if WindowProfile and WindowProfile.getMode(win) ~= mode then return end
        fn()
    end)
end

-- 延迟写入时检查预览所在的屏幕是否还在原处。同屏优先复用本次已查到的屏幕和几何。
local function targetScreen(entry, screen, max)
    if not screen or screen:id() ~= entry.id then
        screen, max = nil, nil
        for _, display in ipairs(hs.screen.allScreens()) do
            if display:id() == entry.id then
                screen, max = display, display:frame()
                break
            end
        end
    end
    local old = entry.frame
    if max and max.x == old.x and max.y == old.y and max.w == old.w and max.h == old.h then
        return screen
    end
end

local function snapTarget(win, zone, entry)
    local frame = readFrame(win)
    if not frame then return end
    local max, screen = getWinScreen(win, frame)
    if not max or not screen then return end
    local display = targetScreen(entry, screen, max)
    if not display then return end
    local target = layoutFrameFor(zone, entry.frame, win, display)
    if not target or target.w < 1 or target.h < 1 then return end

    return target, frame, not detectLayoutModeForFrame(frame, max, win, screen)
end

local function applySnap(win, id, zone, entry)
    if not isEligible(win, id) then return end
    -- 拖动结束后显示器或窗口可能刚好断开，读取失败时沿用用户松手的位置。
    local ok, target, frame, remember = pcall(snapTarget, win, zone, entry)
    if not ok or not target then return end
    if not setWinFrame(win, target, true, frame) then return end
    if remember then saveWindowState(win, frame, id) end

    -- 原生拖动刚结束时，macOS/应用偶尔只接受位置、不接受尺寸。
    -- 稍后回读校验，尺寸不对就补一次（拖动会话可能结束得比较晚，校验两次）。
    local function verify(delay, retry)
        afterDrag(delay, win, function()
            local nowFrame = readFrame(win)
            if not nowFrame then return end

            local atTarget = math.abs(nowFrame.x - target.x) <= 8
                         and math.abs(nowFrame.y - target.y) <= 8
            local sizeOK = math.abs(nowFrame.w - target.w) <= 4
                       and math.abs(nowFrame.h - target.h) <= 4
            if atTarget and not sizeOK then
                local valid, display = pcall(targetScreen, entry)
                if not valid or not display or not isEligible(win, id) then return end
                if not setWinFrame(win, target, true, nowFrame) then return end
            end
            if retry then verify(0.20, false) end
        end)
    end
    verify(0.15, true)
end

-- ============================================
-- 轮询状态机
-- ============================================

local function finishDrag(st, point, frame)
    -- 快速拖动刚在此回调里获取过窗口和几何；正常松手绕过轮询节流，读取最新值。
    if not frame then
        if not isEligible(st.win, st.id) then return end
        frame = readFrame(st.win)
    end
    if not frame then return end

    -- 抵达拖动阈值时窗口可能已移动大半段。额外对照上一次快照，
    -- 让快速拖动和无法吸附的手动缩放也能覆盖换屏前的属性。
    local moved, resized = frameChanged(st.baseFrame, frame)
    if WindowProfile then
        local snap = WindowProfile.snapshots[st.id]
        local changed = snap and snap.frame and (snap.frame.x ~= frame.x or snap.frame.y ~= frame.y
            or snap.frame.w ~= frame.w or snap.frame.h ~= frame.h)
        local nearEdge = math.abs(point.x - frame.x) <= 10 or math.abs(point.x - frame.x - frame.w) <= 10
            or math.abs(point.y - frame.y) <= 10 or math.abs(point.y - frame.y - frame.h) <= 10
        if moved or resized or (changed and (st.titleBarDrag or nearEdge)) then
            WindowProfile.userChanged(st.win, frame)
        end
    end
    if st.invalid or resized or st.recordOnly then return end

    -- 用松手时的实际位置重算区域，避免最后 80ms 内刚好跨过顶部的判定被漏掉
    local zone, entry = resolveZone(st, point, nil, frame)
    if not zone then return end

    local win, id = st.win, st.id
    afterDrag(APPLY_DELAY, win, function()
        applySnap(win, id, zone, entry)
    end)
end

local function release(point)
    local st = state
    if not st then return end
    pollTimer:stop()
    resetState()

    -- 普通点击不做 AX 查询。快速拖动可能在首次采样前已结束。
    local dx, dy = point.x - st.down.x, point.y - st.down.y
    if not st.initialized and dx * dx + dy * dy < 16 then return end
    -- 不在鼠标事件回调里同步读取窗口，等系统完成拖动。
    schedule(0, function()
        if not st.initialized then
            st = initDrag(point, hs.timer.secondsSinceEpoch(), st.down)
            if not st then return end
            st.recordOnly = dx * dx + dy * dy < MIN_DRAG * MIN_DRAG or not st.moved
            return finishDrag(st, point, st.currentFrame)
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
    local now

    if not st.initialized then
        local dx = point.x - st.down.x
        local dy = point.y - st.down.y
        if dx * dx + dy * dy < MIN_DRAG * MIN_DRAG then return end

        now = hs.timer.secondsSinceEpoch()
        local dragState = initDrag(point, now, st.down)
        if not dragState then
            -- 拖文件或没有可操作的窗口，后续不再需要等待鼠标松开。
            pollTimer:stop()
            resetState()
            return
        end
        state = dragState
        st = dragState
    end

    local zone, entry = resolveZone(st, point, now)
    if zone == st.zone and entry == st.entry then return end
    st.zone, st.entry = zone, entry
    if zone and cfg.preview ~= false then
        local ok, target = pcall(layoutFrameFor, zone, entry.frame, st.win, entry.screen)
        if ok and target then return showPreview(target) end
    end
    hidePreview()
end

-- ============================================
-- 启停
-- ============================================

function M.start()
    if M.isRunning() then return end
    if buttonTap then M.stop() end
    local token = {}
    session = token
    pollTimer = hs.timer.new(POLL_INTERVAL, function()
        if token == session then poll() end
    end)
    local types = hs.eventtap.event.types
    buttonTap = hs.eventtap.new({types.leftMouseDown, types.leftMouseUp}, function(event)
        if token ~= session then return false end
        if AppExclusions and AppExclusions.frontmost("snap") then return false end
        local eventType = event:getType()
        if eventType == types.leftMouseDown then
            cancelPending()
            resetState()
            state = { down = event:location() }
            pollTimer:start()
        elseif eventType == types.leftMouseUp and state then
            release(event:location())
        end
        return false
    end)
    buttonTap:start()
    log("鼠标贴边吸附已启动")
end

function M.stop()
    session = nil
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
    return state and state.id and state.id == windowId(win)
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
