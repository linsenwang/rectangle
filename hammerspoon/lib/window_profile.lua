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

local async = AutoPolicy.async
local retries = {}  -- 窗口重排校验，手动布局或窗口销毁时撤销

local function cancelRetry(id)
    local retry = retries[id]
    if not retry then return end
    async.cancel(retry.timer)
    retries[id] = nil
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

-- 窗口当前几何是否已经是「该属性应有的样子」（按属性重排时判断要不要动手）
local function matchesMode(win, mode, screen)
    if not mode or not screen then return false end
    local target = layoutFrameFor(mode, screen:frame(), win, screen)
    if not target then return false end
    local frame = win:frame()
    if not frame then return false end
    local t = WindowProfile.frameTolerance or 4
    return approx(frame.x, target.x, t) and approx(frame.y, target.y, t)
       and approx(frame.w, target.w, t) and approx(frame.h, target.h, t)
end

-- 参与布局属性管理的窗口：跳过非标准窗口和最小化窗口
-- （Edge Dock 槽位里的窗口单独走 applyDocked：它被藏在屏幕外，不能按自身 frame 推断属性）
local function isManaged(win)
    if not win then return false end
    local ok, standard = pcall(function() return win:isStandard() end)
    if not ok or not standard then return false end
    local okMin, minimized = pcall(function() return win:isMinimized() end)
    if okMin and minimized then return false end
    return true
end

-- 取槽位对应的窗口对象
local function slotWindow(slot)
    if not slot then return nil end
    if slot.win then return slot.win end
    if slot.winId and slot.winId ~= 0 and slot.winId ~= -1 then
        return hs.window.get(slot.winId)
    end
    return nil
end

-- 取槽位编号（按槽位表反查）
local function slotIndexOf(slot)
    if not slot or not EdgeDock or not EdgeDock.slots then return nil end
    local maxSlots = (EdgeDock.config and EdgeDock.config.maxSlots) or 9
    for i = 1, maxSlots do
        if EdgeDock.slots[i] == slot then return i end
    end
    return nil
end

-- 找出 rect 所在的屏幕（中心点落在屏幕内，且尺寸不离谱）
local function screenForRect(rect)
    if not rect then return nil end
    local cx, cy = rect.x + rect.w / 2, rect.y + rect.h / 2
    for _, s in ipairs(hs.screen.allScreens()) do
        local f = s:frame()
        if cx >= f.x and cx <= f.x + f.w and cy >= f.y and cy <= f.y + f.h
            and rect.w <= f.w * 2 and rect.h <= f.h * 2 then
            return s
        end
    end
    return nil
end

-- 「自由」属性：窗口相对整块屏幕的比例（用屏幕 frame，不是扣掉边距后的可用区域）
local function freeMode(frame, screen)
    return {
        type = "free",
        relX = (frame.x - screen.x) / screen.w,
        relY = (frame.y - screen.y) / screen.h,
        relW = frame.w / screen.w,
        relH = frame.h / screen.h,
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
    if not isRelativeMode(mode) then return false end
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

-- 解析窗口当前的布局属性，并返回停靠/记录时应使用的 frame
-- 规则：
--   1. 手动固定为「自由」的窗口：按当前 frame 重记
--   2. 当前 frame 识别出的模式可信：用它，frame 不变
--   3. 识别结果不可信、但窗口已有可信的历史模式：沿用历史模式，并按它在当前屏幕上
--      重算 frame —— 也就是「记住上一次设置的 mode，换屏/换分辨率按比例重放」
--   4. 没有可信的历史模式：返回识别结果（调用方可用应用默认模式兜底）
-- @return mode, frame
function WindowProfile.resolveDockLayout(win, frame, screen)
    if not win or not frame or not screen then return nil, frame end
    local id = win:id()
    if not id then return nil, frame end
    local max = screen:frame()

    local existing = WindowProfile.tags[id]
    if existing and existing.pinned then
        local mode = freeMode(frame, max)
        mode.pinned = true
        WindowProfile.tags[id] = mode
        WindowProfile.snapshots[id] = {
            screen = { x = max.x, y = max.y, w = max.w, h = max.h },
            frame = { x = frame.x, y = frame.y, w = frame.w, h = frame.h },
        }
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
    WindowProfile.snapshots[id] = {
        screen = { x = max.x, y = max.y, w = max.w, h = max.h },
        frame = { x = finalFrame.x, y = finalFrame.y, w = finalFrame.w, h = finalFrame.h },
    }

    return chosen, finalFrame
end

-- 记录窗口当前的屏幕与几何，作为「自由」重排和「屏幕是否变化」判断的依据
local function snapshot(win, manual, frame)
    local id = win:id()
    local screen = win:screen()
    if not id or not screen then return end
    frame = frame or win:frame()
    local max = screen:frame()
    if not frame or not max then return end
    local previous = WindowProfile.snapshots[id]
    WindowProfile.snapshots[id] = {
        screen = { x = max.x, y = max.y, w = max.w, h = max.h },
        frame  = { x = frame.x, y = frame.y, w = frame.w, h = frame.h },
        manual = manual or (previous and previous.manual
            and sameRect(previous.screen, max) and sameRect(previous.frame, frame)),
    }
    return screen
end

-- 槽位窗口的布局属性：优先用「停靠瞬间」记录在槽位上的属性；
-- 只有从状态文件恢复、槽位还没带属性的旧数据才用「停靠前 frame」反推（窗口自身已被藏到屏幕外）
local function recordDocked(slot, slotIndex, explicit)
    local win = slotWindow(slot)
    local id = win and win:id()
    local frame = slot and slot.originalFrame
    if not id or not frame or (not explicit and taggingSuppressed(id)) then return end
    local screen = screenForRect(frame)
    if not screen then
        -- 坐标不在任何屏幕上（历史状态里存过屏幕外的隐藏位置）→ 先按当前屏幕修好再推断
        slotIndex = slotIndex or slotIndexOf(slot)
        if slotIndex and WindowProfile.applyDocked then
            WindowProfile.applyDocked(slot, slotIndex, explicit)
            frame = slot.originalFrame
            screen = screenForRect(frame)
        end
        if not screen then return end
    end
    local max = screen:frame()

    -- 记住「停靠前几何 + 它所在的屏幕」：显示器变化时用它换算比例，
    -- 即使那块屏幕已经拔掉也能按比例落到新屏幕上
    WindowProfile.snapshots[id] = {
        screen = { x = max.x, y = max.y, w = max.w, h = max.h },
        frame = { x = frame.x, y = frame.y, w = frame.w, h = frame.h },
    }

    local existing = WindowProfile.tags[id]
    if existing and existing.pinned then
        local mode = freeMode(frame, max)
        mode.pinned = true
        WindowProfile.tags[id] = mode
        slot.mode = mode
        return
    end

    local mode = slot.mode or detectLayoutModeForFrame(frame, max, win, screen) or freeMode(frame, max)

    -- 槽位里的恢复目标如果是临时小几何，但窗口已有可信的历史模式，
    -- 就按历史模式重算恢复目标，而不是把临时尺寸记成新的属性
    if WindowProfile.isImplausibleMode(mode) and WindowProfile.isTrustedMode(existing) then
        mode = existing
        local target = layoutFrameFor(mode, max, win, screen)
        if target then
            slot.originalFrame = target
            slot.currentSize = { w = target.w, h = target.h }
            WindowProfile.snapshots[id] = {
                screen = { x = max.x, y = max.y, w = max.w, h = max.h },
                frame = { x = target.x, y = target.y, w = target.w, h = target.h },
            }
        end
        WindowProfile.dockStateDirty = true
    end

    WindowProfile.tags[id] = mode
    slot.mode = mode
end

-- 非槽位窗口只读一次屏幕和位置。换屏保护期仍更新快照，不改属性。
local function record(win, screen, explicit)
    if not screen then return end
    local id = win:id()
    if not id or (not explicit and WindowProfile.tags[id] and taggingSuppressed(id)) then return end

    local snap = WindowProfile.snapshots[id]
    if not snap then return end
    local frame, max = snap.frame, snap.screen

    local existing = WindowProfile.tags[id]
    if existing and existing.pinned then
        -- 被固定为「自由」的窗口：只刷新相对几何，不改属性类型
        local mode = freeMode(frame, max)
        mode.pinned = true
        WindowProfile.tags[id] = mode
        return
    end

    local detected = detectLayoutModeForFrame(frame, max, win, screen) or freeMode(frame, max)
    if not explicit and WindowProfile.isImplausibleMode(detected) and WindowProfile.isTrustedMode(existing) then
        -- 应用启动/恢复过程中的临时小几何，不要覆盖上一次可信的 mode
        return
    end
    WindowProfile.tags[id] = detected
end

-- 处理待记录队列：窗口停止变化 0.4s 后统一记录
local function flush()
    if WindowProfile.pending then
        -- 显示器变化期间几何是过渡状态，等重排结束再记录
        WindowProfile.flushTimer:start()
        return
    end

    local queue = WindowProfile.dirty
    WindowProfile.dirty = {}
    for id, item in pairs(queue) do
        local win = item.win
        local ok, wid = pcall(function() return win:id() end)
        if ok and wid == id and isManaged(win) and not dragging(win) then
            local slot = dockSlotOf(win)
            if slot then
                -- 槽位窗口：当前位置是「藏在屏幕右下角」，不能当成布局记录
                if not item.snapshotOnly then
                    recordDocked(slot)
                end
            else
                local screen = snapshot(win)
                if not item.snapshotOnly then record(win, screen) end
            end
        end
    end
end

WindowProfile.flushTimer = hs.timer.delayed.new(WindowProfile.recordDelay, flush)

-- ============================================
-- 对外接口
-- ============================================

-- 窗口发生变化（快捷键摆放 / 拖动 / 缩放 / 新建）时标记待记录
-- @param snapshotOnly 只更新几何记录，不改布局属性（重排自身触发的变化用）
function WindowProfile.touch(win, snapshotOnly)
    if not win then return end
    local id = win:id()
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
    WindowProfile.flushTimer:start()
end

-- 快捷键或拖动结束后立即采用用户选择。只撤销该窗口的校验，不解除其他窗口
-- 的过渡保护；稍后到达的系统 AX 通知依然不能把临时尺寸当成属性。
function WindowProfile.userChanged(win, currentFrame)
    if not isManaged(win) then return end
    local id = win:id()
    if not id or id <= 0 then return end
    cancelRetry(id)
    WindowProfile.dirty[id] = nil
    if dockSlotOf(win) then return end
    record(win, snapshot(win, true, currentFrame), true)
end

-- 获取窗口的布局属性
function WindowProfile.getMode(win)
    local id = win and win:id()
    if not id then return nil end
    return WindowProfile.tags[id]
end

-- 在窗口当前所在的屏幕上按属性重排
-- @param mode 指定属性（可选，缺省用记录的属性；都没有则按上次记录的屏幕比例重排）
-- @param automatic 自动批量重排时检查应用排除名单，槽位另外处理。跨屏快捷键不受影响。
-- @return 是否调整过该窗口
function WindowProfile.apply(win, mode, automatic)
    if automatic and reflowPaused(win) then return false end
    if not isManaged(win) or dragging(win) then return false end
    local id = win:id()
    if not id then return false end

    -- 槽位窗口不能直接按属性摆放（会把它从屏幕外拉回来），改走槽位修正
    local slot, slotIndex = dockSlotOf(win)
    if slot then
        if automatic then return false end
        return WindowProfile.applyDocked(slot, slotIndex, true)
    end

    local screen = win:screen()
    if not screen then return false end
    local max = screen:frame()
    local snap = WindowProfile.snapshots[id]

    if not mode then
        -- 识别属性有容差。比如手动调整为接近半屏，只在可用区域变化后才按半屏重算。
        if snap and snap.manual and sameRect(snap.screen, max) and sameRect(snap.frame, win:frame()) then
            return false
        end
        local recorded = WindowProfile.tags[id]
        if recorded then
            -- 有属性就以属性为准：几何已经符合属性就不动它（避免无谓的 setFrame 抖动），
            -- 不符合就摆回去 —— 换屏后系统搬过来的残留几何、应用自己改尺寸都会命中这里
            if matchesMode(win, recorded, screen) then return false end
            mode = recorded
        else
            -- 没属性：只能靠「上次记录的屏幕」判断是否换屏，变了就按相对比例适配
            if not snap or sameRect(snap.screen, max) then return false end
            mode = freeMode(snap.frame, snap.screen)
        end
    end

    cancelRetry(id)
    protect(id, now() + 0.8)
    applyLayoutMode(win, mode, screen)

    -- 回读校验：应用/系统可能钳住尺寸（最小/最大尺寸限制），只写一次就当作完成会让
    -- 「按属性重排」静默失效。隔一小会儿确认一次，还是不对就补写一次（只重试一次，不循环）
    local retry = {automatic = automatic}
    retries[id] = retry
    retry.timer = async.after(0.2, function()
        if retries[id] ~= retry then return end
        retries[id] = nil
        if automatic and reflowPaused(win) then return end
        if not isManaged(win) or win:id() ~= id or dockSlotOf(win) or dragging(win) then return end
        local s = win:screen()
        if not s or matchesMode(win, mode, s) then return end
        protect(id, now() + 0.8)
        applyLayoutMode(win, mode, s)
    end)
    return true
end

-- Edge Dock 槽位窗口的显示器变化处理：
-- 1. 按布局属性重算「从 Dock 恢复时用的 frame」（槽位的 originalFrame）
-- 2. 把藏在屏幕外的位置重新落到当前屏幕的右下角（否则屏幕排布变化后可能露在屏幕里）
-- @return 是否更新过槽位
function WindowProfile.applyDocked(slot, slotIndex, manual)
    local win = slotWindow(slot)
    if not win or not slot.originalFrame then return false end
    if not manual and reflowPaused(win) then return false end
    local id = win:id()
    if not id then return false end

    -- 目标屏幕与 Edge Dock 保持一致：槽位绑定的屏幕，屏幕没了则退回鼠标所在屏幕
    local targetMax, targetScreen = EdgeDock.getSlotScreenFrame(slot)
    if not targetMax then return false end

    -- 参考屏幕：停靠前几何所在的屏幕（可能已经被拔掉），用来换算比例
    local snap = WindowProfile.snapshots[id]
    local refMax = snap and snap.screen
    if not refMax then
        local refScreen = screenForRect(slot.originalFrame)
        refMax = refScreen and refScreen:frame()
    end

    -- 属性优先级：手动固定为「自由」的窗口 > 槽位自带的（停靠时记录）> 窗口属性表
    -- > 按参考屏幕比例换算；参考屏幕也没有（历史状态里存过屏幕外的隐藏坐标）时按目标屏幕钳回屏幕内
    local recorded = WindowProfile.tags[id]
    local mode
    if recorded and recorded.pinned then
        mode = recorded
    else
        mode = slot.mode or recorded or freeMode(slot.originalFrame, refMax or targetMax)
    end

    local target = layoutFrameFor(mode, targetMax, win, targetScreen)
    if not target then return false end

    -- 历史上可能把应用启动时的临时小几何记成了「自由/居中」的小比例。
    -- 换屏/换分辨率时不能继续按这个小比例重放：
    --   1. 优先用窗口属性表里可信的模式；
    --   2. 微信主窗口没有可信模式时，退回默认停靠布局（半宽全高）；
    -- 然后按新屏幕重新计算，才是「记住 mode + 按比例换算」。
    if WindowProfile.isImplausibleMode(mode) then
        local fallback = WindowProfile.isTrustedMode(recorded) and recorded or nil
        if not fallback and slot.appName and isWeChatAppName(slot.appName)
            and isWeChatMainWindowTitle(slot.winTitle) then
            fallback = defaultWeChatDockMode()
        end
        if fallback and fallback ~= mode then
            mode = fallback
            target = layoutFrameFor(mode, targetMax, win, targetScreen) or target
            WindowProfile.dockStateDirty = true
            log("槽位「临时小尺寸」属性已替换为「" ..
                WindowProfile.describe(mode) .. "」")
        end
    end

    local changed = not sameRect(slot.originalFrame, target)

    -- 槽位与窗口属性表保持同一个属性，槽位的那份会被写进状态文件（重启后不必再反推）
    slot.mode = mode
    WindowProfile.tags[id] = mode

    -- 窗口正在预览显示时先收回屏幕外，避免下次隐藏仍用旧屏幕坐标
    if slot.isShowing and not slot.centeredPaused then
        EdgeDock.hideWindow(slotIndex)
    end

    if changed then
        -- 恢复目标与尺寸都按属性走，恢复时不再沿用上一个屏幕的大小
        slot.originalFrame = target
        slot.currentSize = { w = target.w, h = target.h }
        WindowProfile.dockStateDirty = true
    end

    if not slot.isShowing then
        EdgeDock.hideWindow(slotIndex)
    end

    return changed
end

-- Edge Dock 槽位恢复目标被修正过就落盘（避免下次重载又读回旧坐标）
function WindowProfile.saveDockState()
    if not WindowProfile.dockStateDirty then return end
    WindowProfile.dockStateDirty = false
    if EdgeDock and EdgeDock.saveState then
        EdgeDock.saveState()
    end
end

-- 按布局属性重排所有窗口
function WindowProfile.reapplyAll()
    if reflowPaused() then
        WindowProfile.pending = false
        return 0
    end
    local count = 0
    for _, win in ipairs(hs.window.allWindows()) do
        local ok, applied = pcall(WindowProfile.apply, win, nil, true)
        if ok and applied then count = count + 1 end
    end

    -- 槽位统一在这里处理（即使窗口也出现在 allWindows 中也只处理一次）。
    if EdgeDock and EdgeDock.slots then
        local maxSlots = (EdgeDock.config and EdgeDock.config.maxSlots) or 9
        for i = 1, maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                local ok, applied = pcall(WindowProfile.applyDocked, slot, i)
                if ok and applied then count = count + 1 end
            end
        end
    end

    WindowProfile.pending = false
    WindowProfile.saveDockState()
    if count > 0 then
        log("按布局属性重排 %d 个窗口", count)
    end
    return count
end

-- 安排一次按属性重排（显示器变化后调用，去抖）
-- 同时压制这一段（含重排之后一小段）的属性记录：系统搬窗口产生的残留几何不算属性
function WindowProfile.scheduleReapply(delay)
    if reflowPaused() then return end
    local wait = delay or WindowProfile.reapplyDelay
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
    local count = 0
    for _, win in ipairs(windows or hs.window.allWindows()) do
        if isManaged(win) and not dragging(win) then
            if not dockSlotOf(win) then
                record(win, snapshot(win))
            end
            count = count + 1
        end
    end
    -- 槽位里的窗口可能不在 allWindows 里，补一遍
    if EdgeDock and EdgeDock.slots then
        local maxSlots = (EdgeDock.config and EdgeDock.config.maxSlots) or 9
        for i = 1, maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                recordDocked(slot, i)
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
    local id = win:id()
    if not id then return nil end
    local screen = screenForRect(frame)
    local max = screen and screen:frame()
    if not max then return nil end

    local existing = WindowProfile.tags[id]
    local mode
    local finalFrame = frame
    if existing and existing.pinned then
        -- 被手动固定为「自由」的窗口：只刷新相对几何，不改属性类型
        mode = freeMode(frame, max)
        mode.pinned = true
    else
        local detected = detectLayoutModeForFrame(frame, max, win, screen) or freeMode(frame, max)
        -- 临时小几何不覆盖已有可信模式；快照也改用模式重算后的几何
        if WindowProfile.isImplausibleMode(detected) and WindowProfile.isTrustedMode(existing) then
            mode = existing
            finalFrame = layoutFrameFor(mode, max, win, screen) or frame
        else
            mode = detected
        end
    end
    WindowProfile.snapshots[id] = {
        screen = { x = max.x, y = max.y, w = max.w, h = max.h },
        frame = { x = finalFrame.x, y = finalFrame.y, w = finalFrame.w, h = finalFrame.h },
    }
    WindowProfile.tags[id] = mode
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

-- 窗口「有意义的几何」：槽位窗口用停靠前的 frame，其他窗口用实时 frame
local function meaningfulGeometry(win)
    local slot = dockSlotOf(win)
    if slot and slot.originalFrame then
        local screen = screenForRect(slot.originalFrame)
        if screen then return slot.originalFrame, screen:frame() end
    end
    local screen = win:screen()
    local frame = win:frame()
    if not screen or not frame then return nil end
    return frame, screen:frame()
end

-- ⌃⌥⇧F：固定为「自由」（只按屏幕比例适配，不吸附固定布局），再按一次恢复自动识别
Shortcuts.bind("free", function()
    local win = hs.window.focusedWindow()
    if not isManaged(win) then return end
    local id = win:id()
    if not id then return end

    local slot = dockSlotOf(win)
    cancelRetry(id)

    local current = WindowProfile.tags[id]
    if current and current.pinned then
        WindowProfile.tags[id] = nil
        if slot then
            slot.mode = nil
            recordDocked(slot, nil, true)
            slot.mode = WindowProfile.tags[id]
        else
            record(win, snapshot(win), true)
        end
        Feedback.show("✅", "自动识别 " .. WindowProfile.describe(WindowProfile.tags[id]), { timeout = 1.5 })
    else
        local frame, max = meaningfulGeometry(win)
        if frame then
            local mode = freeMode(frame, max)
            mode.pinned = true
            WindowProfile.tags[id] = mode
            if slot then slot.mode = mode end
            Feedback.show("✅", "自由布局 按屏幕比例适配", { timeout = 1.5 })
        end
    end
end)

-- ============================================
-- 初始化
-- ============================================

local function timed(name, fn, ...)
    if Performance then return Performance.measure("event", name, fn, ...) end
    return fn(...)
end

function WindowProfile.init()
    WindowProfile.reapplyTimer = hs.timer.delayed.new(WindowProfile.reapplyDelay, function()
        timed("window_profile.reapplyAll", WindowProfile.reapplyAll)
    end)
    if AppExclusions then
        AppExclusions.onChange("reflow", function(paused)
            if not paused then return end
            WindowProfile.reapplyTimer:stop()
            WindowProfile.pending = false
            -- 即使迅速退出排除应用，也不补跑旧的自动任务；保留手动跨屏操作。
            for id, retry in pairs(retries) do
                if retry.automatic then cancelRetry(id) end
            end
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
    WindowProfile.caffeinateWatcher = hs.caffeinate.watcher.new(function(event)
        if event == hs.caffeinate.watcher.screensDidUnlock
            or event == hs.caffeinate.watcher.screensDidWake
            or event == hs.caffeinate.watcher.sessionDidBecomeActive then
            log("解锁/唤醒，稍后按布局属性重排")
            WindowProfile.scheduleReapply(1.0)
        end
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
        local id = win and win:id()
        if not id then return end
        cancelRetry(id)
        WindowProfile.suppressUntil[id] = nil
        WindowProfile.dirty[id] = nil
        WindowProfile.snapshots[id] = nil
        WindowProfile.tags[id] = nil
    end)

    -- 与历史清理共用本轮窗口列表，不跨事件缓存可能失效的 AX 对象。
    WindowProfile.recordTimer = async.every(60, function()
        local windows = not WindowProfile.pending and hs.window.allWindows() or nil
        if cleanupWindowState then cleanupWindowState(windows) end
        if windows then timed("window_profile.recordAll", WindowProfile.recordAll, windows) end
    end)
    if windowStateCleanupTimer then
        windowStateCleanupTimer:stop()
        windowStateCleanupTimer = nil
    end

    -- 启动时等窗口稳定后记录一遍（保留引用，否则可能被 GC 回收）
    WindowProfile.startupRecordTimer = async.after(2, function()
        local count = timed("window_profile.recordAll", WindowProfile.recordAll)
        WindowProfile.initialRecorded = now()
        log("已记录 %d 个窗口的布局属性", count)
    end)

    log("布局属性管理已启动")
end

WindowProfile.init()
