-- ============================================
-- 边缘窗口坞（Edge Dock）- 常驻小条 + 拖拽停靠
-- ============================================

local Feedback = require("feedback")
local logPower = Feedback.logger("EdgeDock", "睡眠唤醒")
local logTimer = Feedback.logger("EdgeDock", "定时验证")
local log = Feedback.logger("EdgeDock")

EdgeDock = {
    slots = {},             -- 槽位 {win, originalFrame, appName, isShowing, hideTimer}
    bars = {},              -- 小条 UI 元素
    mask = nil,             -- 右侧遮罩条（遮挡可能露出的窗口边缘）
    currentBarScreenId = nil, -- 当前小条所在的屏幕 id（用于多显示器检测）
    screenCache = nil,       -- 屏幕 frame 缓存（鼠标回调里按坐标查屏用）
    config = EdgeDockConfig, -- 引用全局配置

    -- 应用名到 bundle ID 的映射，避免多处重复定义
    bundleMap = {
        ["WeChat"] = "com.tencent.xinWeChat",
        ["Weixin"] = "com.tencent.xinWeChat",
        ["微信"] = "com.tencent.xinWeChat",
        ["Music"] = "com.apple.Music",
        ["ChatGPT"] = "com.openai.chat",
        ["Safari"] = "com.apple.Safari",
        ["Chrome"] = "com.google.Chrome",
    }
}

-- 统一通过 AutoPolicy 保留定时器引用。停止后即使再次启动，旧回调也不能操作新槽位。
local async = AutoPolicy.async
local session
local function after(delay, fn)
    local current = session
    return async.after(delay, function()
        if current and current == session then fn() end
    end)
end
EdgeDock.after = after

local wakeTimer, screenTimer, wakePending, validateAfterWake
-- 唤醒后 AX 恢复可能慢于屏幕。暂时查不到的窗口仍得保留手动恢复入口。
local WAKE_GRACE_SECONDS = 30

function EdgeDock.canOperate()
    return session ~= nil and not EdgeDock.isSystemSleeping and not EdgeDock.isScreenLocked
        and not EdgeDock.isSessionInactive and #EdgeDock.screenCache > 0
end

function EdgeDock.canRestore()
    return EdgeDock.canOperate() and not screenTimer and not wakeTimer and not wakePending
end

function EdgeDock.preserveMissing()
    return not EdgeDock.canRestore()
        or (EdgeDock.wakeGraceUntil and hs.timer.secondsSinceEpoch() < EdgeDock.wakeGraceUntil)
end

-- macOS 可能按当前系统语言报告微信名称。配置仍以应用名为准，明确设置的别名优先。
function EdgeDock.autoSlot(name)
    local config = AutoDockConfig
    if not config then return end
    local index = config[name]
    if index == nil and isWeChatAppName(name) then
        index = config.WeChat or config.Weixin or config["微信"]
    end
    if type(index) == "number" and index % 1 == 0 and index >= 1 and index <= EdgeDock.config.maxSlots then
        return index
    end
end

-- 单屏空槽时连鼠标事件都不需要接收，多屏仍要让小条跟随指针。
-- 槽位是稀疏表。唤醒补检结束前不提前恢复定时校验。
local function updateWatchers()
    local timer = EdgeDock.validationTimer
    if not timer then return end
    local active, occupied = EdgeDock.canOperate(), next(EdgeDock.slots) ~= nil
    local listen = active and (occupied or #EdgeDock.screenCache > 1)
    local mouse = EdgeDock.mouseWatcher
    if listen ~= mouse:isEnabled() then
        if listen then mouse:start() else mouse:stop() end
    end
    local validate = active and occupied and not wakeTimer and not wakePending
    if validate ~= timer:running() then
        if validate then timer:start() else timer:stop() end
    end
end

-- 仅按已记录的应用名取配置，未指定的字段继承全局值，保留 false 和 0。
local function ruleValue(appName, key)
    local config = EdgeDock.config
    local rules = config.appRules
    local rule = rules and rules[appName]
    if not rule and rules and rules.WeChat and isWeChatAppName(appName) then rule = rules.WeChat end
    if rule and rule[key] ~= nil then return rule[key] end
    return config[key]
end

function EdgeDock.autoReopenEnabled(appName)
    return ruleValue(appName, "autoReopen") ~= false
end

function EdgeDock.cancelHide(slot)
    if not slot or not slot.hideTimer then return end
    async.cancel(slot.hideTimer)
    slot.hideTimer = nil
end

local function cancelHover(slot)
    if not slot or not slot.hoverTimer then return end
    async.cancel(slot.hoverTimer)
    slot.hoverTimer = nil
end

function EdgeDock.cancelPointerTimers(slot)
    cancelHover(slot)
    EdgeDock.cancelHide(slot)
end

local function cancelAllPointerTimers()
    for _, slot in pairs(EdgeDock.slots) do EdgeDock.cancelPointerTimers(slot) end
end

function EdgeDock.setSlot(index, slot)
    local previous = EdgeDock.slots[index]
    EdgeDock.cancelPointerTimers(previous)
    if previous and previous.reopening then EdgeDock.stopWeChatReopenWait() end
    EdgeDock.slots[index] = slot
    updateWatchers()
end

require("edge_dock_ui")(EdgeDock)
require("edge_dock_match")(EdgeDock)
require("edge_dock_windows")(EdgeDock)
require("edge_dock_state")(EdgeDock)

-- 相邻小条的扩展区可能重叠。每次只选最近的一个槽位，避免同一事件反复切换。
local function hoveredSlot(pos, screen)
    local config, r = EdgeDock.config, EdgeDock.config.triggerRange
    local right = screen.x + screen.w
    local left = right - config.barWidth - (config.barRightOffset or 5)
    if pos.x < left - r.leftExtend or pos.x > right + r.rightExtend then return end
    local h = EdgeDock.getBarHeight(screen)
    local y = screen.y + config.topMargin
    local closest, distance
    for i = 1, config.maxSlots do
        if EdgeDock.slots[i] and pos.y >= y - r.topExtend and pos.y <= y + h + r.bottomExtend then
            local d = math.abs(pos.y - y - h / 2)
            if not distance or d < distance then closest, distance = i, d end
        end
        y = y + h + config.barGap
    end
    return closest
end

function EdgeDock.isMouseOverSlot(index)
    local pos = hs.mouse.absolutePosition()
    local screen, id = EdgeDock.screenAtPoint(pos.x, pos.y)
    return screen and id == EdgeDock.currentBarScreenId and hoveredSlot(pos, screen) == index
end

-- 保留小条周围的容错区。从小条移入预览时，不因短暂越界收起窗口。
local function inPreview(index, slot, pos, screen)
    if EdgeDock.isPointInWindow(pos.x, pos.y, slot.win, slot) then return true end
    local x, y, _, h = EdgeDock.getSlotPosition(index, screen)
    local r = EdgeDock.config.triggerRange
    return pos.x >= x - r.leftExtend - 10 and pos.x <= screen.x + screen.w + r.rightExtend + 5
        and pos.y >= y - r.topExtend - 5 and pos.y <= y + h + r.bottomExtend + 5
end

-- 鼠标回调可复用小条布局时的屏幕区域；切屏事件到达后、缓存刷新前改用实时查询。
local function pointerScreen(slot)
    if screenTimer then return end
    return EdgeDock.cachedFrame(slot.screenId or EdgeDock.currentBarScreenId)
end

-- 定期同步真实边界。即将收起时也核对一次，避免刚调整大小或居中就被误收起。
local function refreshPreview(slot, screen)
    local win = slot.win
    local frame = EdgeDock.readFrame(win)
    if not frame then return end
    slot.lastWinFrame = frame
    local size = slot.currentSize
    if not EdgeDock.config.saveWindowSize and (not size or size.w ~= frame.w or size.h ~= frame.h) then
        slot.currentSize = {w = frame.w, h = frame.h}
    end
    screen = pointerScreen(slot) or screen
    local atEdge = math.abs(frame.x + frame.w - screen.x - screen.w) <= 100
    if atEdge then
        slot.centeredPaused = false
    elseif not slot.centeredPaused and EdgeDock.isWindowCentered(win, screen, frame) then
        slot.centeredPaused = true
    end
    return frame
end

local function hideIfOutside(index, slot, pos, screen)
    local frame = refreshPreview(slot, screen)
    if not slot.centeredPaused and not inPreview(index, slot, pos, screen) then
        EdgeDock.hideWindow(index, frame, nil, pointerScreen(slot))
    end
end

-- 仅进入或离开时创建定时器；同一槽位在等待期间可能被移除或重连到另一扇窗口。
local function schedulePointerTimer(index, slot, key, delay)
    local win, winId = slot.win, slot.winId
    local timer
    timer = after(delay, function()
        if slot[key] ~= timer then return end
        slot[key] = nil
        if EdgeDock.slots[index] ~= slot or slot.win ~= win or slot.winId ~= winId then return end
        if key == "hoverTimer" then
            if not slot.isShowing and EdgeDock.isMouseOverSlot(index) then EdgeDock.peekWindow(index, pointerScreen(slot)) end
        elseif slot.isShowing and not slot.centeredPaused then
            local pos = hs.mouse.absolutePosition()
            local screen, id = EdgeDock.screenAtPoint(pos.x, pos.y)
            if not screen or id ~= EdgeDock.currentBarScreenId then return end
            hideIfOutside(index, slot, pos, screen)
        end
    end)
    slot[key] = timer
end

-- 鼠标移动监听（仅用于悬停检测，不拦截事件）
EdgeDock.mouseWatcher = hs.eventtap.new({hs.eventtap.event.types.mouseMoved}, function(e)
    if not EdgeDock.canOperate() then return false end
    -- 单屏空槽时无需取鼠标坐标。多屏仍然要让小条跟随鼠标。
    if not next(EdgeDock.slots) and EdgeDock.screenCache and #EdgeDock.screenCache == 1 then return false end

    local mousePos = e:location()
    local maxSlots = EdgeDock.config.maxSlots

    -- 屏幕按坐标从缓存查（不调 hs.mouse.getCurrentScreen/screen:frame，两者合计约 57 µs）
    local screen, screenId = EdgeDock.screenAtPoint(mousePos.x, mousePos.y)
    if not screen then return false end

    -- 检测屏幕变化，如果鼠标移动到了不同屏幕，重新定位小条
    if EdgeDock.currentBarScreenId == nil then
        EdgeDock.currentBarScreenId = screenId
    elseif EdgeDock.currentBarScreenId ~= screenId then
        cancelAllPointerTimers()
        EdgeDock.currentBarScreenId = screenId
        -- 排列/分辨率可能刚变过：先重建缓存，再用新几何
        EdgeDock.refreshScreenCache()
        updateWatchers()
        local newScreen, newScreenId = EdgeDock.screenAtPoint(mousePos.x, mousePos.y)
        if not newScreen then return false end
        screen, screenId = newScreen, newScreenId
        EdgeDock.currentBarScreenId = newScreenId
        EdgeDock.refreshBars(screen, screenId)
        EdgeDock.refreshMask(screen)
        -- 如果有正在显示的窗口，先隐藏它（避免窗口留在旧屏幕）
        -- 但处于居中暂停状态的窗口保持显示
        for i = 1, maxSlots do
            local slot = EdgeDock.slots[i]
            if slot and slot.isShowing and not slot.centeredPaused then
                EdgeDock.hideWindow(i)
            end
        end
    end

    if not next(EdgeDock.slots) then return false end
    local hovered = hoveredSlot(mousePos, screen)
    for i = 1, maxSlots do
        local slot = EdgeDock.slots[i]
        if not slot then goto continue end
        if i ~= hovered then
            if slot.hoverTimer then cancelHover(slot) end
        elseif not slot.isShowing and not slot.hoverTimer and not slot.reopening then
            local delay = ruleValue(slot.appName, "hoverDelay") or 0
            if delay > 0 then
                schedulePointerTimer(i, slot, "hoverTimer", delay)
            else
                EdgeDock.peekWindow(i, pointerScreen(slot))
            end
            goto continue
        end
        if not slot.isShowing then goto continue end
        local now = hs.timer.secondsSinceEpoch()
        local checkFrame = now - (slot.lastPreviewCheck or 0) >= 0.2
        if checkFrame then slot.lastPreviewCheck = now end

        -- 窗口显示期间被关闭：鼠标停在 bar 上也要立即发现并重开，
        -- 不必等 5 秒一次的校验定时器（这里约 200ms 检查一次）
        -- 判活只用缓存对象（约 60 µs），不能调 hs.window.get(id)（30-40 ms）
        if checkFrame and not EdgeDock.isSlotWindowAlive(slot) then
            EdgeDock.cancelPointerTimers(slot)
            slot.isShowing = false
            if EdgeDock.recoverSlotWindow then EdgeDock.recoverSlotWindow(i, true) end
            goto continue
        end

        local frame
        if checkFrame then frame = refreshPreview(slot, screen) end
        if slot.centeredPaused or inPreview(i, slot, mousePos, screen) then
            EdgeDock.cancelHide(slot)
        elseif not slot.hideTimer then
            local delay = ruleValue(slot.appName, "hideDelay") or 0
            if delay > 0 then
                schedulePointerTimer(i, slot, "hideTimer", delay)
            elseif checkFrame then
                EdgeDock.hideWindow(i, frame, nil, pointerScreen(slot))
            else
                hideIfOutside(i, slot, mousePos, screen)
            end
        end

        ::continue::
    end

    return false  -- 不拦截事件
end)

-- 解锁、切回当前用户和重新检测到显示器的顺序不固定。三个条件都满足后只补检一次。
local function resumePending()
    if not EdgeDock.canOperate() or wakeTimer then return end
    if wakePending then
        EdgeDock.wakeGraceUntil = hs.timer.secondsSinceEpoch() + WAKE_GRACE_SECONDS
        wakeTimer = after(1, validateAfterWake)
    else
        EdgeDock.resumeRestore()
    end
end

-- 异步屏幕查询生效时立即刷新，同时保留显示器变化事件作为兜底。
function EdgeDock.refreshDisplay()
    async.cancel(screenTimer)
    screenTimer = nil
    if not session then return end
    cancelAllPointerTimers()
    EdgeDock.refreshScreenCache()
    updateWatchers()
    if #EdgeDock.screenCache == 0 then return end
    -- 屏幕刚变化时重新按指针选屏，不使用上次的屏幕 ID。
    EdgeDock.currentBarScreenId = nil
    local frame, id = EdgeDock.barScreen()
    if not frame then return end
    EdgeDock.refreshBars(frame, id)
    EdgeDock.refreshMask(frame)
    resumePending()
end

EdgeDock.screenWatcher = hs.screen.watcher.new(function()
    if not session then return end
    cancelAllPointerTimers()
    async.cancel(screenTimer)
    screenTimer = after(0.3, EdgeDock.refreshDisplay)
end)

-- 自动停靠的应用（如微信）：槽位恢复应交给 EdgeDock.recoverSlotWindow，
-- 不能用“验证失败两次就清槽”的逻辑，否则窗口只是短暂不可访问也会被清掉。
local function isAutoDockSlot(slot)
    return slot ~= nil and EdgeDock.autoSlot(slot.appName) ~= nil
end

-- 唤醒后窗口可能被系统/布局恢复逻辑挪回可见区域，需要重新藏到槽位隐藏点
local function hideReconnected(index, slot, oldTitle, batch)
    local win = slot.win
    if not win or not oldTitle or oldTitle == "" then return end
    local ok, title = pcall(win.title, win)
    -- 重连后再次确认标题，防止枚举期间切换了文档。
    if not ok or not title or title == "" or (oldTitle ~= title
        and not (isWeChatAppName(slot.appName) and isWeChatMainWindowTitle(oldTitle)
            and isWeChatMainWindowTitle(title))) then return end
    local valid, standard = pcall(win.isStandard, win)
    if not valid or not standard then return end
    local live, screen = EdgeDock.readFrame(win), EdgeDock.getSlotScreenFrame(slot, batch)
    if live and screen and not EdgeDock.isHiddenFrame(live, screen) then
        EdgeDock.hideWindow(index, live, true, screen)
    end
end

-- 合盖后系统往往先唤醒，再解锁。锁屏期间 AX 的空结果不能当作应用已退出。
validateAfterWake = function()
    wakeTimer, wakePending = nil, nil
    if not EdgeDock.isScreenLocked and not EdgeDock.isSessionInactive and not EdgeDock.isSystemSleeping then
        EdgeDock.refreshDisplay()
    end
    if not EdgeDock.canOperate() then
        wakePending = true
        return
    end
    local batch = {}
    for i = 1, EdgeDock.config.maxSlots do
        local slot = EdgeDock.slots[i]
        if slot and not slot.reopening then
            local oldTitle = slot.winTitle
            local valid, reconnected = EdgeDock.validateSlot(i, nil, nil, batch)
            if valid then
                slot.failCount = 0
                if slot.isShowing then
                    EdgeDock.hideWindow(i)
                elseif reconnected or isAutoDockSlot(slot) then
                    hideReconnected(i, slot, oldTitle, batch)
                end
            elseif isAutoDockSlot(slot) and EdgeDock.recoverSlotWindow then
                -- 暂时失联时保留原槽位，由自动停靠逻辑决定是否重开。
                EdgeDock.recoverSlotWindow(i)
            end
        end
    end
    if next(EdgeDock.slots) then EdgeDock.saveState() end
end

EdgeDock.caffeinateWatcher = hs.caffeinate.watcher.new(function(eventType)
    if not session then return end
    local events = hs.caffeinate.watcher
    if eventType == events.systemDidWake then
        EdgeDock.isSystemSleeping = false
        EdgeDock.wakeGraceUntil = hs.timer.secondsSinceEpoch() + WAKE_GRACE_SECONDS
        for _, slot in pairs(EdgeDock.slots) do slot.failCount = 0 end
        async.cancel(wakeTimer)
        wakeTimer = after(5, validateAfterWake)
        logPower("系统唤醒")
    elseif eventType == events.systemWillSleep then
        EdgeDock.isSystemSleeping = true
        async.cancel(wakeTimer)
        wakeTimer, wakePending = nil, nil
        if next(EdgeDock.slots) then EdgeDock.saveState() end
        logPower("系统即将休眠")
    elseif eventType == events.screensDidWake then
        EdgeDock.isSystemSleeping = false
    elseif eventType == events.screensDidLock then
        EdgeDock.isScreenLocked = true
    elseif eventType == events.screensDidUnlock then
        EdgeDock.isScreenLocked = false
    elseif eventType == events.sessionDidResignActive then
        EdgeDock.isSessionInactive = true
    elseif eventType == events.sessionDidBecomeActive then
        EdgeDock.isSessionInactive = false
    else
        return
    end
    if not EdgeDock.canOperate() then
        cancelAllPointerTimers()
        if EdgeDock.stopWeChatReopenWait then EdgeDock.stopWeChatReopenWait() end
    end
    updateWatchers()
    resumePending()
end)

-- 外观模式变化监听
EdgeDock.appearanceWatcher = hs.distributednotifications.new(function()
    log("外观模式变化，刷新颜色")
    -- 清除颜色缓存，让应用颜色根据新模式重新计算
    EdgeDock.appColorCache = {}
    after(0.5, function()
        EdgeDock.refreshBars()
        EdgeDock.refreshMask()
    end)
end, "AppleInterfaceThemeChangedNotification")


-- 只在缓存对象失效时查找应用和窗口。整轮复用一次查询结果，包括未找到的情况。
local function validateMissing(i, slot, inWakeGrace, batch)
    local app, win, uncertain = EdgeDock.resolveApp(slot.appName, slot.winId, slot.winTitle, batch, slot.bundleID)
    if not app then
        if inWakeGrace or uncertain then return false end
        -- ID 和应用都已确认不存在，不再按标题或 ID 搜索一次。
        EdgeDock.setSlot(i, nil)
        return true
    end

    local oldId, oldTitle = slot.winId, slot.winTitle
    local valid, reconnected = EdgeDock.validateSlot(i, app, win, batch)
    if valid then
        slot.failCount = 0
        if reconnected and not slot.isShowing then hideReconnected(i, slot, oldTitle, batch) end
        return oldId ~= slot.winId or oldTitle ~= slot.winTitle
    end
    -- 唤醒、自动停靠和缓存对象暂不可用时保留记录，不能据此判定窗口关闭。
    if inWakeGrace or isAutoDockSlot(slot) or not oldId or oldId <= 0 or not slot.win then return false end
    local ok, standard = pcall(slot.win.isStandard, slot.win)
    if not ok or not standard then return false end
    slot.failCount = (slot.failCount or 0) + 1
    if slot.failCount >= 3 then return EdgeDock.clearSlot(i) end
    return false
end

local function validateSlots()
    local missing, abnormal, normal
    for i, slot in pairs(EdgeDock.slots) do
        if not slot.reopening then
            local alive, standard = EdgeDock.isSlotWindowAlive(slot)
            if alive then
                slot.failCount = 0
                if standard then normal = true else abnormal = true end
            else
                missing = missing or {}
                missing[#missing+1] = i
                if slot.winId and slot.winId > 0 then normal = true end
            end
        end
    end
    -- 常态没有失联窗口，不需要分配检查表、读时钟或调用 hs.window.get。
    if not missing or (abnormal and not normal) then return end
    local grace = EdgeDock.preserveMissing()
    local changed = false
    local batch = missing[2] and {} or nil
    for _, i in ipairs(missing) do
        local slot = EdgeDock.slots[i]
        if slot then
            local ok, updated = pcall(validateMissing, i, slot, grace, batch)
            if not ok then logTimer("槽位 %d 校验失败，下轮重试", i)
            elseif updated then changed = true end
        end
    end
    if changed then
        EdgeDock.refreshBars()
        EdgeDock.saveState()
    end
end

-- 启动
function EdgeDock.start()
    if session then return end
    session = {}
    -- 启动恢复和鼠标回调共用屏幕缓存。
    EdgeDock.refreshScreenCache()

    -- 启动监听器（在恢复状态前启动，以便恢复后的窗口能被正确处理）
    EdgeDock.screenWatcher:start()
    EdgeDock.caffeinateWatcher:start()
    EdgeDock.appearanceWatcher:start()

    -- 系统状态标志（由事件驱动维护，避免轮询）
    EdgeDock.isScreenLocked = false
    EdgeDock.isSystemSleeping = false
    EdgeDock.isSessionInactive = false

    -- 5 秒校验同时处理应用退出。terminated 事件通常不含应用名，无需再挂同周期的重复检查。
    local current = session
    EdgeDock.validationTimer = hs.timer.new(5, function()
        if session == current and EdgeDock.canRestore() then
            validateSlots()
        end
    end)

    updateWatchers()
    -- 从文件恢复状态（必须在 refreshBars 之前，否则空状态会覆盖文件）
    EdgeDock.restoreState(true)

    -- 初始化小条和遮罩（在恢复状态后，这样小条能正确显示停靠的窗口）
    EdgeDock.refreshBars()
    EdgeDock.refreshMask()
    if EdgeDock.startAutomation then EdgeDock.startAutomation() end
end

-- 停止
function EdgeDock.stop()
    session = nil
    cancelAllPointerTimers()
    EdgeDock.cancelRestore()
    async.cancel(wakeTimer)
    async.cancel(screenTimer)
    wakeTimer, screenTimer, wakePending, EdgeDock.wakeGraceUntil = nil, nil, nil, nil
    if EdgeDock.stopWeChatReopenWait then EdgeDock.stopWeChatReopenWait() end
    -- 批量恢复窗口，避免逐个聚焦、通知、写文件
    for i = 1, EdgeDock.config.maxSlots do
        if EdgeDock.slots[i] then
            EdgeDock.undockWindow(i, false, {stopping=true, suppressNotify=true, suppressSave=true, suppressRefresh=true})
        end
    end

    -- 清理小条 canvas，防止内存泄漏
    EdgeDock.clearBars()
    EdgeDock.screenCache = nil

    if EdgeDock.mask then
        EdgeDock.mask:delete()
        EdgeDock.mask = nil
    end
    EdgeDock.mouseWatcher:stop()
    EdgeDock.screenWatcher:stop()
    EdgeDock.caffeinateWatcher:stop()
    EdgeDock.appearanceWatcher:stop()
    if EdgeDock.validationTimer then
        EdgeDock.validationTimer:stop()
        EdgeDock.validationTimer = nil
    end
    -- 停止自动停靠监听器
    if EdgeDock.autoDockWatcher then
        EdgeDock.autoDockWatcher:stop()
        EdgeDock.autoDockWatcher = nil
    end
    if EdgeDock.autoDockWindowFilter then
        EdgeDock.autoDockWindowFilter:unsubscribeAll()
        EdgeDock.autoDockWindowFilter = nil
    end
end

-- 快捷键：停靠到槽位 1-9 (Ctrl+Opt+数字)
-- 根据 maxSlots 配置动态绑定，支持 1-9 槽位
for i = 1, math.min(EdgeDock.config.maxSlots, 9) do
    Shortcuts.bind("dock" .. i, function()
        if not EdgeDock.canOperate() then return end
        local win = hs.window.focusedWindow()
        EdgeDock.dockWindow(win, i)
    end)
end

-- 快捷键：恢复槽位 1-9 (Ctrl+Opt+Cmd+数字)
-- 根据 maxSlots 配置动态绑定，支持 1-9 槽位
for i = 1, math.min(EdgeDock.config.maxSlots, 9) do
    Shortcuts.bind("undock" .. i, function()
        if EdgeDock.canOperate() then EdgeDock.undockWindow(i) end
    end)
end

-- 启动
EdgeDock.start()
