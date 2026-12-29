-- ============================================
-- 窗口布局属性（Window Profile）
-- 给每个窗口绑定一个语义化的布局属性（最大化 / 居中 / 左半屏 / 左 1/3 / 四角 / 自由 ...），
-- 显示器变化（插拔外接屏、改分辨率、跨屏移动）后按属性在新屏幕上重新计算，
-- 而不是沿用上一个屏幕的像素尺寸。
--
-- 属性来源：
--   1. 每次通过快捷键摆放窗口（setWinFrame → userChanged）后自动识别
--   2. 手动拖动/缩放窗口（鼠标松开和窗口过滤器事件）后自动识别
--   3. 兜底：每 60 秒全量记录一次
-- 识别不出固定布局的窗口记为「自由」，按屏幕相对比例适配；
-- ⌃⌥⇧F 可以把窗口固定为「自由」，再按一次恢复自动识别。
--
-- 两条重要规则：
--   1. 记录下来的属性是权威：应用属性后回读校验，几何对不上属性就按属性摆回去
--      （换屏后 macOS 会把窗口原样搬到新屏、尺寸还是旧屏的像素值，这种残留几何不算「属性」）
--   2. 换屏/重排刚结束的一小段时间里只更新几何快照、不改属性：否则系统搬过来的残留几何
--      会被记成新属性（例如「自由 relH=0.85」），从此每次换屏都按这个错比例算，再也回不到全高
--
-- Edge Dock 槽位里的窗口被藏在屏幕外，属性在「停靠瞬间」用停靠前的真实 frame 记录一次，
-- 之后槽位以它为准（同时写进状态文件）；显示器变化后按属性重算恢复目标，
-- 从 Dock 恢复（⌃⌥⌘ 1~9）时落到新屏幕。
-- ============================================

local Feedback = require("feedback")
local log = Feedback.logger("WindowProfile")

WindowProfile = {
    tags = {},          -- winId -> 布局属性（detectLayoutMode 的返回值，或 {type = "free"}）
    snapshots = {},     -- winId -> { screen = 屏幕 rect, frame = 窗口 rect }：上次记录的几何
    dirty = {},         -- winId -> { win = 窗口, snapshotOnly = bool }：待记录的窗口
    pending = false,    -- 显示器变化进行中：这段时间内不覆盖记录
    suppressUntil = {}, -- winId -> 忽略系统搬动的截止时间，用户操作除外
    dockStateDirty = false,  -- Edge Dock 槽位恢复目标被修正过，需要落盘
    recordDelay = 0.4,  -- 窗口停止变化后多久记录（等 AX 生效、合并连续事件）
    reapplyDelay = 1.2, -- 显示器变化后多久按属性重新布局
    settleExtra = 3,    -- 换屏后额外压制记录属性的时间（秒）：挡住系统搬窗口产生的残留几何
    frameTolerance = 4, -- 回读校验的容差（像素）：应用尺寸时应用/系统可能取整
}

-- ============================================
-- 基础工具
-- ============================================

local function now()
    return hs.timer.secondsSinceEpoch()
end

local function sameRect(a, b)
    return a and b and a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h
end

-- 销毁事件可能已经读不到 ID。弱键只供清理使用，不保留 AX 对象，也不用旧 ID 操作窗口。
local knownIds = setmetatable({}, { __mode = "k" })
local function windowId(win)
    if not win then return end
    local ok, id = pcall(win.id, win)
    if ok and type(id) == "number" and id > 0 then
        knownIds[win] = id
        return id
    end
end

local function currentWindows()
    local ok, windows = pcall(hs.window.allWindows)
    if ok and type(windows) == "table" then return windows end
end

local async = AutoPolicy.async
local retries = {}  -- 窗口重排校验，手动布局或窗口销毁时撤销

-- 屏幕点亮、系统唤醒、用户会话激活都不代表已经解锁。
local locked, sleeping, inactive = false, false, false
local function suspended()
    return locked or sleeping or inactive
end

local function cancelRetry(id)
    local retry = retries[id]
    if not retry then return end
    async.cancel(retry.timer)
    retries[id] = nil
end

local function cancelRetries(includeManual)
    for id, retry in pairs(retries) do
        if includeManual or retry.automatic then cancelRetry(id) end
    end
end

local function reflowPaused(win)
    return AppExclusions and (AppExclusions.frontmost("reflow")
        or (win and AppExclusions.window(win, "reflow")))
end

local function protect(id, deadline)
    WindowProfile.suppressUntil[id] = math.max(WindowProfile.suppressUntil[id] or 0, deadline)
end

-- 系统搬动的窗口只更新快照，不能覆盖既有属性。
local function taggingSuppressed(id)
    return WindowProfile.pending or now() < (WindowProfile.suppressUntil[id] or 0)
end

local function dragging(win)
    return MouseSnap and MouseSnap.isDragging and MouseSnap.isDragging(win)
end

local function matchesFrame(frame, target)
    local t = WindowProfile.frameTolerance or 4
    return approx(frame.x, target.x, t) and approx(frame.y, target.y, t)
       and approx(frame.w, target.w, t) and approx(frame.h, target.h, t)
end

-- 参与布局属性管理的窗口：跳过非标准窗口和最小化窗口
-- （Edge Dock 槽位里的窗口单独走 applyDocked：它被藏在屏幕外，不能按自身 frame 推断属性）
local function isManaged(win)
    if not win then return false end
    local ok, standard = pcall(win.isStandard, win)
    if not ok or not standard then return false end
    local okMin, minimized = pcall(win.isMinimized, win)
    return okMin and not minimized
end

-- 取槽位对应的窗口对象
local function slotWindow(slot, cache)
    if not slot then return end
    -- 被关闭的对象可能仍能返回旧 ID，但其 frame 已经清零。
    if slot.winId and EdgeDock and EdgeDock.isSlotWindowAlive then
        if EdgeDock.isSlotWindowAlive(slot) then return slot.win, slot.winId end
    else
        local id = windowId(slot.win)
        if id and (not slot.winId or slot.winId == id) then return slot.win, id end
    end
    -- 窗口 ID 可能已被系统复用。与槽位恢复一样核实应用归属后再绑定。
    if EdgeDock and EdgeDock.windowById and slot.winId then
        local win = EdgeDock.windowById(slot.appName, slot.winId, slot.winTitle, cache, slot.bundleID)
        if win then
            slot.win = win
            return win, slot.winId
        end
    end
end

-- 只在一次同步批处理中共享屏幕区域。窗口及 200ms 后的校验都使用当时的实际几何。
local function screenBounds(screen, cache)
    if not screen then return end
    local id = cache and screen:id()
    if id and cache[id] then return cache[id] end
    local f = screen:frame()
    if not f or f.w <= 0 or f.h <= 0 then return end
    if id then cache[id] = f end
    return f
end

local function readGeometry(win, cache, frame)
    frame = frame or win:frame()
    if not frame or frame.w <= 0 or frame.h <= 0 then return end
    local screen = screenForWindowFrame(win, frame, cache)
    local max = screenBounds(screen, cache)
    if max then return frame, screen, max end
end

-- 找出 rect 所在的屏幕。中心点恰在拼接线时，与拖动吸附一样归到右屏或下屏。
local function screenForRect(rect, cache)
    if not rect then return nil end
    local cx, cy = rect.x + rect.w / 2, rect.y + rect.h / 2
    local screens = cache and cache.screens or hs.screen.allScreens()
    if cache then cache.screens = screens end
    for _, s in ipairs(screens) do
        local ok, f = pcall(screenBounds, s, cache)
        if ok and f and cx >= f.x and cx < f.x + f.w and cy >= f.y and cy < f.y + f.h
            and rect.w <= f.w * 2 and rect.h <= f.h * 2 then
            return s, f
        end
    end
    return nil
end

-- setFrame 会向下取整。换屏后若实际值只是投影取整，沿用精确比例，避免来回移动越变越小。
-- 单独比较每个分量，手动改变位置时不丢失宽高精度，手动改变 1 像素也能记录。
local function relative(value, origin, span, previous)
    if previous then
        local projected = origin + span * previous
        -- 与 window_actions 中自由布局的近整数修正一致，不吞掉用户手动缩小的 1 像素。
        if value == math.floor(projected + 1e-7) or math.abs(value - projected) < 1e-7 then return previous end
    end
    return (value - origin) / span
end

-- 「自由」属性按整块屏幕计算，不扣应用边距。只有已固定的窗口会传入上一份比例。
local function freeMode(frame, screen, previous)
    return {
        type = "free", pinned = previous and previous.pinned,
        relX = relative(frame.x, screen.x, screen.w, previous and previous.relX),
        relY = relative(frame.y, screen.y, screen.h, previous and previous.relY),
        relW = relative(frame.w, 0, screen.w, previous and previous.relW),
        relH = relative(frame.h, 0, screen.h, previous and previous.relH),
    }
end

-- ============================================
-- 布局属性的可信度
-- ============================================
-- 语义化的模式（半屏 / 1/3 / 全高 / 四角 ...）本身就和屏幕尺寸绑定，永远可信。
-- 只有「自由 / 居中」这类按相对比例记录的模式，才可能因为抓到一个临时几何
-- （应用启动动画、恢复中的小窗口）而变得不可信：宽高都不大、面积小得离谱时，
-- 它多半不是用户主动设置的，不能让它覆盖上一次的可信模式。
-- 阈值要能覆盖微信最小窗口 424x444（约 22% x 37%，面积 8%），
-- 同时不误伤正常的小窗口（如 1/3 宽 x 1/3 高、600x600 等）。
local IMPLAUSIBLE_MAX_REL_W = 0.55
local IMPLAUSIBLE_MAX_REL_H = 0.55
local IMPLAUSIBLE_MAX_REL_AREA = 0.10

local function isRelativeMode(mode)
    return mode and (mode.type == "free" or mode.type == "center")
end

function WindowProfile.isImplausibleMode(mode)
    if not isRelativeMode(mode) or mode.pinned then return false end
    local w = mode.relW or 0
    local h = mode.relH or 0
    return w < IMPLAUSIBLE_MAX_REL_W
        and h < IMPLAUSIBLE_MAX_REL_H
        and (w * h) < IMPLAUSIBLE_MAX_REL_AREA
end

function WindowProfile.isTrustedMode(mode)
    if not mode then return false end
    if not isRelativeMode(mode) then return true end
    return not WindowProfile.isImplausibleMode(mode)
end

local function saveSnapshot(id, max, frame, manual)
    local previous = WindowProfile.snapshots[id]
    if previous and sameRect(previous.screen, max) and sameRect(previous.frame, frame) then
        if manual then previous.manual = true end
        return
    end
    WindowProfile.snapshots[id] = {
        screen = { x = max.x, y = max.y, w = max.w, h = max.h },
        frame = { x = frame.x, y = frame.y, w = frame.w, h = frame.h },
        manual = manual,
    }
end

-- 解析窗口当前的布局属性，并返回停靠/记录时应使用的 frame
-- 规则：
--   1. 手动固定为「自由」的窗口：按当前 frame 重记
--   2. 当前 frame 识别出的模式可信：用它，frame 不变
--   3. 识别结果不可信、但窗口已有可信的历史模式：沿用历史模式，并按它在当前屏幕上
--      重算 frame —— 也就是「记住上一次设置的 mode，换屏/换分辨率按比例重放」
--   4. 没有可信的历史模式：返回识别结果（调用方可用应用默认模式兜底）
-- @return mode, frame
function WindowProfile.resolveDockLayout(win, frame, screen, max)
    local id = windowId(win)
    if not id or not frame or not screen or frame.w <= 0 or frame.h <= 0 then return nil, frame end
    max = max or screenBounds(screen)
    if not max or max.w <= 0 or max.h <= 0 then return nil, frame end

    local existing = WindowProfile.tags[id]
    if existing and existing.pinned then
        local mode = freeMode(frame, max, existing)
        WindowProfile.tags[id] = mode
        saveSnapshot(id, max, frame)
        return mode, frame
    end

    local detected = detectLayoutModeForFrame(frame, max, win, screen) or freeMode(frame, max)
    local chosen = detected
    local finalFrame = frame
    if WindowProfile.isImplausibleMode(detected)
        and WindowProfile.isTrustedMode(existing) then
        chosen = existing
        local target = layoutFrameFor(chosen, max, win, screen)
        if target then
            finalFrame = target
            log("忽略临时小尺寸 %.0fx%.0f，沿用模式「%s」",
                frame.w, frame.h, WindowProfile.describe(chosen))
        end
    end
    WindowProfile.tags[id] = chosen

    -- 快照记录的是「真正采用的几何」，不是被忽略的临时小几何；
    -- 之后拔掉这块屏幕、按比例换算时不会把临时尺寸当成参考
    saveSnapshot(id, max, finalFrame)

    return chosen, finalFrame
end

-- 槽位窗口的布局属性：优先用「停靠瞬间」记录在槽位上的属性；
-- 只有从状态文件恢复、槽位还没带属性的旧数据才用「停靠前 frame」反推（窗口自身已被藏到屏幕外）
local function recordDocked(slot, slotIndex, cache)
    local win, id = slotWindow(slot, cache)
    local frame = slot and slot.originalFrame
    if not id or not frame or taggingSuppressed(id) then return end
    local screen, max = screenForRect(frame, cache)
    if not screen then
        -- 坐标不在任何屏幕上（历史状态里存过屏幕外的隐藏位置）→ 先按当前屏幕修好再推断
        WindowProfile.applyDocked(slot, slotIndex, nil, cache)
        frame = slot.originalFrame
        screen, max = screenForRect(frame, cache)
        if not screen then return end
    end

    local existing = WindowProfile.tags[id]
    local mode = (existing and existing.pinned and freeMode(frame, max, existing))
        or slot.mode or detectLayoutModeForFrame(frame, max, win, screen) or freeMode(frame, max)

    -- 槽位里的恢复目标如果是临时小几何，但窗口已有可信的历史模式，
    -- 就按历史模式重算恢复目标，而不是把临时尺寸记成新的属性
    if WindowProfile.isImplausibleMode(mode) and WindowProfile.isTrustedMode(existing) then
        mode = existing
        local target = layoutFrameFor(mode, max, win, screen)
        if target then
            slot.originalFrame = target
            slot.currentSize = { w = target.w, h = target.h }
        end
        WindowProfile.dockStateDirty = true
    end

    -- 换屏时用停靠前的真实几何换算比例，不采用隐藏位置。
    saveSnapshot(id, max, slot.originalFrame)
    WindowProfile.tags[id] = mode
    slot.mode = mode
end

-- 先读完屏幕、窗口与边距，再更新记录，避免窗口中途失效只留下半份新状态。
local function recordGeometry(win, id, cache, kind, currentFrame)
    local frame, screen, max = readGeometry(win, cache, currentFrame)
    if not frame then return end
    local explicit = kind == "manual"
    local existing = WindowProfile.tags[id]
    if kind == "snapshot" or (not explicit and existing and taggingSuppressed(id)) then
        saveSnapshot(id, max, frame)
        return true
    end

    local detected = (existing and existing.pinned and freeMode(frame, max, existing))
        or detectLayoutModeForFrame(frame, max, win, screen) or freeMode(frame, max)
    saveSnapshot(id, max, frame, explicit or nil)
    if not explicit and WindowProfile.isImplausibleMode(detected) and WindowProfile.isTrustedMode(existing) then
        -- 应用启动/恢复过程中的临时小几何，不要覆盖上一次可信的 mode
        return true
    end
    WindowProfile.tags[id] = detected
    return true
end

-- 窗口在事件排队或全量枚举之后仍可能退出。逐个处理，避免丢掉同批其它窗口。
local function recordWindow(win, cache, queuedId, snapshotOnly)
    local id = windowId(win)
    if not id or (queuedId and id ~= queuedId) or not isManaged(win) or dragging(win) then return end
    local slot, index = dockSlotOf(win, id)
    if slot then
        -- 全量记录会单独遍历槽位表，不能把藏在屏幕外的位置当成布局。
        if queuedId and not snapshotOnly then recordDocked(slot, index, cache) end
        return true
    end
    return recordGeometry(win, id, cache, snapshotOnly and "snapshot")
end

-- 处理待记录队列：窗口停止变化 0.4s 后统一记录
local function flush()
    if suspended() or WindowProfile.pending then return end

    local queue, cache = WindowProfile.dirty, {}
    WindowProfile.dirty = {}
    for id, item in pairs(queue) do
        pcall(recordWindow, item.win, cache, id, item.snapshotOnly)
    end
end

WindowProfile.flushTimer = hs.timer.delayed.new(WindowProfile.recordDelay, flush)

local function clearDirty(id)
    if not WindowProfile.dirty[id] then return end
    WindowProfile.dirty[id] = nil
    if not next(WindowProfile.dirty) then WindowProfile.flushTimer:stop() end
end

-- 连续切屏时不反复检查过渡几何。批量重排结束或取消后，再记录期间新建的窗口。
local function finishReapply()
    if not WindowProfile.pending then return end
    WindowProfile.pending = false
    if not suspended() and next(WindowProfile.dirty) then WindowProfile.flushTimer:start() end
end

-- ============================================
-- 对外接口
-- ============================================

-- 窗口发生变化（快捷键摆放 / 拖动 / 缩放 / 新建）时标记待记录
-- @param snapshotOnly 只更新几何记录，不改布局属性（重排自身触发的变化用）
function WindowProfile.touch(win, snapshotOnly)
    if suspended() then return end
    local id = windowId(win)
    if not id or (WindowProfile.pending and WindowProfile.tags[id]) then return end

    -- 重排刚结束的一小段时间内，几何变化来自我们自己的重排，不代表新属性
    local suppressed = WindowProfile.tags[id] and taggingSuppressed(id)
    local item = WindowProfile.dirty[id]
    if item then
        item.win = win
        item.snapshotOnly = item.snapshotOnly and (snapshotOnly or suppressed)
    else
        WindowProfile.dirty[id] = { win = win, snapshotOnly = snapshotOnly or suppressed }
    end
    if not WindowProfile.pending then WindowProfile.flushTimer:start() end
end

-- 快捷键或拖动结束后立即采用用户选择。只撤销该窗口的校验，不解除其他窗口
-- 的过渡保护；稍后到达的系统 AX 通知依然不能把临时尺寸当成属性。
function WindowProfile.userChanged(win, currentFrame, screenCache)
    if suspended() or not isManaged(win) then return end
    local id = windowId(win)
    if not id then return end
    cancelRetry(id)
    clearDirty(id)
    if dockSlotOf(win, id) then return end
    pcall(recordGeometry, win, id, screenCache, "manual", currentFrame)
end

-- 获取窗口的布局属性
function WindowProfile.getMode(win)
    local id = windowId(win)
    if not id then return nil end
    return WindowProfile.tags[id]
end

local function verifyLayout(win, id, mode, automatic)
    if automatic and reflowPaused(win) then return end
    if not isManaged(win) or windowId(win) ~= id or dockSlotOf(win, id) or dragging(win) then return end
    local frame, screen, max = readGeometry(win)
    if not frame then return end
    local target = layoutFrameFor(mode, max, win, screen)
    if not target or matchesFrame(frame, target) then return end
    protect(id, now() + 0.8)
    setWinFrame(win, target, nil, frame)
end

-- 在窗口当前所在的屏幕上按属性重排
-- @param mode 指定属性（可选，缺省用记录的属性；都没有则按上次记录的屏幕比例重排）
-- @param automatic 自动批量重排时检查应用排除名单，槽位另外处理。跨屏快捷键不受影响。
-- @return 是否调整过该窗口
function WindowProfile.apply(win, mode, automatic, cache)
    if suspended() then return false end
    local id = windowId(win)
    if not id then return false end
    local slot, slotIndex = dockSlotOf(win, id)
    if automatic and slot then return false end
    local snap = WindowProfile.snapshots[id]
    local recorded = WindowProfile.tags[id]
    if not slot and not mode and not recorded and not snap then return false end
    if automatic and reflowPaused(win) then return false end
    if not isManaged(win) or dragging(win) then return false end

    -- 槽位窗口不能直接按属性摆放（会把它从屏幕外拉回来），改走槽位修正
    if slot then return WindowProfile.applyDocked(slot, slotIndex, true, cache) end

    local frame, screen, max = readGeometry(win, cache)
    if not frame then return false end

    local explicit = mode ~= nil
    if not mode then
        -- 识别属性有容差。比如手动调整为接近半屏，只在可用区域变化后才按半屏重算。
        if snap and snap.manual and sameRect(snap.screen, max) and sameRect(snap.frame, frame) then
            return false
        end
        if recorded then
            mode = recorded
        else
            -- 没属性：只能靠「上次记录的屏幕」判断是否换屏，变了就按相对比例适配
            if not snap or sameRect(snap.screen, max) then return false end
            mode = freeMode(snap.frame, snap.screen)
        end
    end

    -- 比较与写入复用同一份目标，避免再次查询屏幕、边距和窗口几何。
    local target = layoutFrameFor(mode, max, win, screen)
    if not target or (not explicit and matchesFrame(frame, target)) then return false end
    cancelRetry(id)
    protect(id, now() + 0.8)
    local applied = setWinFrame(win, target, nil, frame)

    -- 回读校验：应用/系统可能钳住尺寸（最小/最大尺寸限制），只写一次就当作完成会让
    -- 「按属性重排」静默失效。隔一小会儿确认一次，还是不对就补写一次（只重试一次，不循环）
    local retry = {automatic = automatic}
    retries[id] = retry
    retry.timer = async.after(0.2, function()
        if retries[id] ~= retry then return end
        retries[id] = nil
        pcall(verifyLayout, win, id, mode, automatic)
    end)
    return applied
end

-- Edge Dock 槽位窗口的显示器变化处理：
-- 1. 按布局属性重算「从 Dock 恢复时用的 frame」（槽位的 originalFrame）
-- 2. 把藏在屏幕外的位置重新落到当前屏幕的右下角（否则屏幕排布变化后可能露在屏幕里）
-- @return 是否更新过槽位
function WindowProfile.applyDocked(slot, slotIndex, manual, cache)
    if suspended() then return false end
    local win, id = slotWindow(slot, cache)
    if not win or not slot.originalFrame then return false end
    if not manual and reflowPaused(win) then return false end

    -- 目标屏幕与 Edge Dock 保持一致：槽位绑定的屏幕，屏幕没了则退回鼠标所在屏幕
    local targetMax, targetScreen = EdgeDock.getSlotScreenFrame(slot, cache)
    if not targetMax or targetMax.w <= 0 or targetMax.h <= 0 then return false end

    -- 属性优先级：手动固定为「自由」的窗口 > 槽位自带的（停靠时记录）> 窗口属性表
    -- > 按参考屏幕比例换算；参考屏幕也没有（历史状态里存过屏幕外的隐藏坐标）时按目标屏幕钳回屏幕内
    local recorded = WindowProfile.tags[id]
    local mode = (recorded and recorded.pinned and recorded) or slot.mode or recorded
    if not mode then
        local snap = WindowProfile.snapshots[id]
        local refMax = snap and snap.screen or select(2, screenForRect(slot.originalFrame, cache))
        mode = freeMode(slot.originalFrame, refMax or targetMax)
    end

    -- 历史上可能把应用启动时的临时小几何记成了「自由/居中」的小比例。
    -- 换屏/换分辨率时不能继续按这个小比例重放：
    --   1. 优先用窗口属性表里可信的模式；
    --   2. 微信主窗口没有可信模式时，退回默认停靠布局（半宽全高）；
    -- 然后按新屏幕重新计算，才是「记住 mode + 按比例换算」。
    if WindowProfile.isImplausibleMode(mode) then
        local fallback = WindowProfile.isTrustedMode(recorded) and recorded or nil
        if not fallback and EdgeDock.isMainWeChatSlot and EdgeDock.isMainWeChatSlot(slot) then
            fallback = defaultWeChatDockMode()
        end
        if fallback and fallback ~= mode then
            mode = fallback
            WindowProfile.dockStateDirty = true
            log("槽位「临时小尺寸」属性已替换为「" ..
                WindowProfile.describe(mode) .. "」")
        end
    end

    local target = layoutFrameFor(mode, targetMax, win, targetScreen)
    if not target then return false end
    local changed = not sameRect(slot.originalFrame, target)

    -- 槽位与窗口属性表保持同一个属性，槽位的那份会被写进状态文件（重启后不必再反推）
    slot.mode = mode
    WindowProfile.tags[id] = mode

    if changed then
        -- 恢复目标与尺寸都按属性走，恢复时不再沿用上一个屏幕的大小
        slot.originalFrame = target
        slot.currentSize = { w = target.w, h = target.h }
        WindowProfile.dockStateDirty = true
    end

    -- 预览窗口也只隐藏一次。已换算过尺寸时，旧屏幕上的预览大小不能覆盖新值。
    if not slot.isShowing or not slot.centeredPaused then
        EdgeDock.hideWindow(slotIndex, nil, changed, targetMax)
    end

    return changed
end

-- Edge Dock 槽位恢复目标被修正过就落盘（避免下次重载又读回旧坐标）
function WindowProfile.saveDockState()
    if not WindowProfile.dockStateDirty then return end
    if EdgeDock and EdgeDock.saveState then
        -- 磁盘暂时不可写时保留标记，下一次常规记录重试，不额外启动定时器。
        local ok, saved = pcall(EdgeDock.saveState)
        if not ok or saved == false then return end
    end
    WindowProfile.dockStateDirty = false
end

-- 按布局属性重排所有窗口
function WindowProfile.reapplyAll()
    local windows = not suspended() and not reflowPaused() and currentWindows()
    if not windows then
        finishReapply()
        return 0
    end
    local count, cache = 0, {}
    for _, win in ipairs(windows) do
        local ok, applied = pcall(WindowProfile.apply, win, nil, true, cache)
        if ok and applied then count = count + 1 end
    end

    -- 槽位统一在这里处理（即使窗口也出现在 allWindows 中也只处理一次）。
    if EdgeDock and EdgeDock.slots then
        local maxSlots = (EdgeDock.config and EdgeDock.config.maxSlots) or 9
        for i = 1, maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                local ok, applied = pcall(WindowProfile.applyDocked, slot, i, nil, cache)
                if ok and applied then count = count + 1 end
            end
        end
    end

    finishReapply()
    WindowProfile.saveDockState()
    if count > 0 then
        log("按布局属性重排 %d 个窗口", count)
    end
    return count
end

-- 安排一次按属性重排（显示器变化后调用，去抖）
-- 同时压制这一段（含重排之后一小段）的属性记录：系统搬窗口产生的残留几何不算属性
function WindowProfile.scheduleReapply(delay)
    if suspended() or reflowPaused() then return end
    -- 屏幕再次变化，旧的 200ms 回读不能抢先在过渡几何上重排。
    cancelRetries()
    local wait = delay or WindowProfile.reapplyDelay
    if not WindowProfile.pending then WindowProfile.flushTimer:stop() end
    WindowProfile.pending = true
    WindowProfile.suppressRecording(wait + WindowProfile.settleExtra)
    WindowProfile.reapplyTimer:start(wait)
end

-- 延长「不记录布局属性」的时间：菜单栏状态切换后，应用可能还把窗口钳在旧的
-- 可用高度上（要过一阵才刷新自己的 NSScreen）。这期间录下来的几何是过渡值，
-- 会把「全高」错记成「居中/自由」，所以先压住，等应用允许窗口长高后再记录。
function WindowProfile.suppressRecording(seconds)
    -- 仅保护已经有布局的窗口。启动时和过渡期中新建的窗口仍可建立首份记录。
    local deadline = now() + (seconds or 0)
    for id in pairs(WindowProfile.tags) do protect(id, deadline) end
end

-- 全量记录一遍（启动时和兜底轮询用）
function WindowProfile.recordAll(windows)
    if suspended() then return 0 end
    windows = windows or currentWindows()
    if not windows then return 0 end
    local count, cache = 0, {}
    for _, win in ipairs(windows) do
        local ok, managed = pcall(recordWindow, win, cache)
        if ok and managed then count = count + 1 end
    end
    -- 槽位里的窗口可能不在 allWindows 里，补一遍
    if EdgeDock and EdgeDock.slots then
        local maxSlots = (EdgeDock.config and EdgeDock.config.maxSlots) or 9
        for i = 1, maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                pcall(recordDocked, slot, i, cache)
            end
        end
    end
    WindowProfile.saveDockState()
    return count
end

-- Edge Dock 停靠瞬间记录属性：用「停靠前的真实 frame」识别一次属性，
-- 之后槽位以它为准（并随状态文件落盘），不再拿 slot.originalFrame 反推 ——
-- 否则属性和恢复目标互相引用，originalFrame 一旦是换屏残留值就会永远锁死
-- @return 识别出的属性（调用方应存到 slot.mode）
function WindowProfile.captureDock(win, frame)
    if not win or not frame then return nil end
    local screen, max = screenForRect(frame)
    local mode = WindowProfile.resolveDockLayout(win, frame, screen, max)
    return mode
end

-- ============================================
-- 属性名称（用于提示）
-- ============================================

local RATIO_NAMES = { [0.5] = "1/2", [2/3] = "2/3", [5/6] = "5/6" }
local CORNER_NAMES = { tl = "左上 1/4", tr = "右上 1/4", bl = "左下 1/4", br = "右下 1/4" }
local THIRD_NAMES = { [1] = "左 1/3", [2] = "中 1/3", [3] = "右 1/3" }

function WindowProfile.describe(mode)
    if not mode then return "未记录" end
    local t = mode.type
    if t == "maximized" then return "最大化"
    elseif t == "left-half" then return "左半屏 " .. (RATIO_NAMES[mode.ratio] or "")
    elseif t == "right-half" then return "右半屏 " .. (RATIO_NAMES[mode.ratio] or "")
    elseif t == "top-half" then return "上半屏"
    elseif t == "bottom-half" then return "下半屏"
    elseif t == "center" then return "居中"
    elseif t == "center-two-thirds" then return "居中 2/3"
    elseif t == "third" then return THIRD_NAMES[mode.pos] or "1/3"
    elseif t == "corner" then return CORNER_NAMES[mode.pos] or "1/4"
    elseif t == "full-height" then
        -- 宽度记了分栏宽度时一起显示（跨屏按这个分栏宽度重放）
        local wm = mode.widthMode
        if wm then
            local name = (wm.type == "third") and "1/3" or (RATIO_NAMES[wm.ratio] or "?")
            return "全高（宽 " .. name .. "）"
        end
        return "全高"
    elseif t == "free" then return mode.pinned and "自由（已固定）" or "自由"
    end
    return t
end

-- ============================================
-- 快捷键：切换「自由」属性
-- ============================================

-- 先取得可信几何，再切换属性。拔屏期间宁可保留旧记录，也不能采用槽位的隐藏坐标。
local function toggledMode(win, id, slot)
    local frame, screen, max
    if slot then
        frame = slot.originalFrame
        screen, max = screenForRect(frame)
    else
        frame, screen, max = readGeometry(win)
    end
    if not max then return end
    local current = WindowProfile.tags[id] or (slot and slot.mode)
    local mode
    if current and current.pinned then
        mode = detectLayoutModeForFrame(frame, max, win, screen) or freeMode(frame, max)
    else
        mode = freeMode(frame, max)
        mode.pinned = true
    end
    saveSnapshot(id, max, frame)
    return mode
end

-- ⌃⌥⇧F：固定为「自由」（只按屏幕比例适配，不吸附固定布局），再按一次恢复自动识别
Shortcuts.bind("free", function()
    local win = hs.window.focusedWindow()
    if not isManaged(win) then return end
    local id = windowId(win)
    if not id then return end

    local slot = dockSlotOf(win, id)
    local ok, mode = pcall(toggledMode, win, id, slot)
    if not ok or not mode then
        return Feedback.show("⚠️", "暂时无法读取窗口位置", { timeout = 1.5 })
    end
    cancelRetry(id)
    clearDirty(id)
    WindowProfile.tags[id] = mode
    if slot then
        slot.mode = mode
        WindowProfile.dockStateDirty = true
        WindowProfile.saveDockState()
    end
    local message = mode.pinned and "自由布局 按屏幕比例适配" or "自动识别 " .. WindowProfile.describe(mode)
    Feedback.show("✅", message, { timeout = 1.5 })
end)

-- ============================================
-- 初始化
-- ============================================

local function timed(name, fn, ...)
    if Performance then return Performance.measure("event", name, fn, ...) end
    return fn(...)
end

-- 若启动两秒内发生锁屏，等会话恢复后再建立首份稳定记录。
local function scheduleInitialRecord()
    if WindowProfile.initialRecorded or WindowProfile.startupRecordTimer then return end
    WindowProfile.startupRecordTimer = async.after(2, function()
        WindowProfile.startupRecordTimer = nil
        local count = timed("window_profile.recordAll", WindowProfile.recordAll)
        WindowProfile.initialRecorded = now()
        log("已记录 %d 个窗口的布局属性", count)
    end)
end

function WindowProfile.init()
    WindowProfile.reapplyTimer = hs.timer.delayed.new(WindowProfile.reapplyDelay, function()
        timed("window_profile.reapplyAll", WindowProfile.reapplyAll)
    end)
    if AppExclusions then
        AppExclusions.onChange("reflow", function(paused)
            if not paused then return end
            WindowProfile.reapplyTimer:stop()
            finishReapply()
            -- 即使迅速退出排除应用，也不补跑旧的自动任务；保留手动跨屏操作。
            cancelRetries()
        end)
    end

    -- 显示器配置变化（插拔、改分辨率）→ 等系统搬完窗口，再按属性重排
    WindowProfile.screenWatcher = hs.screen.watcher.new(function()
        log("显示器配置变化，稍后按布局属性重排")
        WindowProfile.scheduleReapply()
    end)
    WindowProfile.screenWatcher:start()

    -- 锁屏 / 睡眠期间 AX 不可用（窗口读不到），显示器变化时没法重排；
    -- 解锁或唤醒后补一次，此时快照仍是变化前的，才能正确换算比例
    local events = hs.caffeinate.watcher
    WindowProfile.caffeinateWatcher = events.new(function(event)
        if event == events.screensDidLock then locked = true
        elseif event == events.screensDidUnlock then locked = false
        elseif event == events.systemWillSleep then sleeping = true
        elseif event == events.systemDidWake or event == events.screensDidWake then sleeping = false
        elseif event == events.sessionDidResignActive then inactive = true
        elseif event == events.sessionDidBecomeActive then inactive = false
        else return end

        if suspended() then
            -- 保留待记录队列和已提交的用户布局，取消所有针对旧几何的计时器。
            WindowProfile.flushTimer:stop()
            WindowProfile.reapplyTimer:stop()
            WindowProfile.pending = false
            cancelRetries(true)
            async.cancel(WindowProfile.startupRecordTimer)
            WindowProfile.startupRecordTimer = nil
            return
        end
        log("解锁/唤醒，稍后按布局属性重排")
        WindowProfile.scheduleReapply(1.0)
        -- 排除应用可能禁止重排，此时也要恢复原来的待记录队列。
        if not WindowProfile.pending and next(WindowProfile.dirty) then WindowProfile.flushTimer:start() end
        scheduleInitialRecord()
    end)
    WindowProfile.caffeinateWatcher:start()

    -- 窗口被拖动 / 缩放（都走 windowMoved）/ 新建 → 更新记录
    WindowProfile.windowFilter = hs.window.filter.new(true)
    WindowProfile.windowFilter:subscribe({
        hs.window.filter.windowMoved,
        hs.window.filter.windowCreated,
    }, function(win)
        WindowProfile.touch(win)
    end)

    WindowProfile.windowFilter:subscribe(hs.window.filter.windowDestroyed, function(win)
        local id = windowId(win) or knownIds[win]
        if not id then return end
        knownIds[win] = nil
        cancelRetry(id)
        WindowProfile.suppressUntil[id] = nil
        clearDirty(id)
        WindowProfile.snapshots[id] = nil
        WindowProfile.tags[id] = nil
        -- 同一进程也会复用窗口 ID，不能等到每分钟的兜底清理才使旧撤销点失效。
        if windowHistory then windowHistory[id] = nil end
        if cycleState then cycleState[id] = nil end
        if thirdCycleState then thirdCycleState[id] = nil end
        if WindowTiling and WindowTiling.forgetWindow then WindowTiling.forgetWindow(id) end
    end)

    -- 过滤器会保留启动时的窗口对象，它可能与后续聚焦、枚举得到的对象不同。
    -- 只读取已跟踪对象的 ID，销毁时即使 AX 已失联也能清掉旧窗口的撤销记录。
    local filter = WindowProfile.windowFilter
    local ok, tracked = pcall(filter.getWindows, filter)
    if ok and tracked then
        for _, win in ipairs(tracked) do windowId(win) end
    end

    -- 与历史清理共用本轮窗口列表，不跨事件缓存可能失效的 AX 对象。
    WindowProfile.recordTimer = async.every(60, function()
        local windows = not suspended() and not WindowProfile.pending and currentWindows()
        if not windows then return end
        if cleanupWindowState then cleanupWindowState(windows) end
        timed("window_profile.recordAll", WindowProfile.recordAll, windows)
    end)
    if windowStateCleanupTimer then
        windowStateCleanupTimer:stop()
        windowStateCleanupTimer = nil
    end

    scheduleInitialRecord()
    log("布局属性管理已启动")
end

WindowProfile.init()
