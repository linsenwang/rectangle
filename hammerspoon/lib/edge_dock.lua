-- ============================================
-- 边缘窗口坞（Edge Dock）- 常驻小条 + 拖拽停靠
-- ============================================

local Feedback = require("feedback")
local logApp = Feedback.logger("EdgeDock", "应用监听")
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

local wakeTimer, screenTimer

-- 槽位是稀疏表。仅在有窗口且系统可用时验证，唤醒补检结束前不提前恢复。
local function updateValidationTimer()
    local timer = EdgeDock.validationTimer
    if not timer then return end
    local active = session and next(EdgeDock.slots) and not EdgeDock.isSystemSleeping
        and not EdgeDock.isScreenLocked and not wakeTimer
    if active then
        if not timer:running() then timer:start() end
    else
        timer:stop()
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
    updateValidationTimer()
end

require("edge_dock_ui")(EdgeDock)
require("edge_dock_match")(EdgeDock)
require("edge_dock_windows")(EdgeDock)
require("edge_dock_state")(EdgeDock)

-- 到期时再次按实际指针位置判断，覆盖拖动、屏幕边界变化等没有 mouseMoved 的情况。
function EdgeDock.isMouseOverSlot(index)
    local pos = hs.mouse.absolutePosition()
    local screen, id = EdgeDock.screenAtPoint(pos.x, pos.y)
    if not screen or id ~= EdgeDock.currentBarScreenId then return false end
    local x, y, _, h = EdgeDock.getSlotPosition(index, screen)
    local r = EdgeDock.config.triggerRange
    return pos.x >= x - r.leftExtend and pos.x <= screen.x + screen.w + r.rightExtend
        and pos.y >= y - r.topExtend and pos.y <= y + h + r.bottomExtend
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
            if not slot.isShowing and EdgeDock.isMouseOverSlot(index) then EdgeDock.peekWindow(index) end
        elseif slot.isShowing and not slot.centeredPaused then
            EdgeDock.hideWindow(index)
        end
    end)
    slot[key] = timer
end

-- 鼠标移动监听（仅用于悬停检测，不拦截事件）
EdgeDock.mouseWatcher = hs.eventtap.new({hs.eventtap.event.types.mouseMoved}, function(e)
    if EdgeDock.isSystemSleeping or EdgeDock.isScreenLocked then return false end
    -- 单屏空槽时无需取鼠标坐标。多屏仍然要让小条跟随鼠标。
    if not next(EdgeDock.slots) and EdgeDock.screenCache and #EdgeDock.screenCache == 1 then return false end

    local mousePos = e:location()
    local r = EdgeDock.config.triggerRange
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
        local newScreen, newScreenId = EdgeDock.screenAtPoint(mousePos.x, mousePos.y)
        if newScreen then
            screen, screenId = newScreen, newScreenId
            EdgeDock.currentBarScreenId = newScreenId
        end
        EdgeDock.refreshBars()
        EdgeDock.refreshMask()
        -- 如果有正在显示的窗口，先隐藏它（避免窗口留在旧屏幕）
        -- 但处于居中暂停状态的窗口保持显示
        for i = 1, maxSlots do
            local slot = EdgeDock.slots[i]
            if slot and slot.isShowing and not slot.centeredPaused then
                EdgeDock.hideWindow(i)
            end
        end
    end

    -- 每个事件只算一次槽位几何（原先是每个槽位每次事件重复计算 getSlotPosition/getBarHeight）
    if not next(EdgeDock.slots) then return false end
    local rightEdge = screen.x + screen.w
    local slotX = rightEdge - EdgeDock.config.barWidth - (EdgeDock.config.barRightOffset or 5)
    local nearEdge = mousePos.x >= slotX - r.leftExtend and mousePos.x <= rightEdge + r.rightExtend
    local barHeight, startY, slotStep, checkFrame

    -- 悬停检测
    for i = 1, maxSlots do
        local slot = EdgeDock.slots[i]
        if not slot then goto continue end
        if not nearEdge and not slot.isShowing then
            if slot.hoverTimer then cancelHover(slot) end
            goto continue
        end

        if not barHeight then
            barHeight = EdgeDock.getBarHeight(screen)
            startY = screen.y + EdgeDock.config.topMargin
            slotStep = barHeight + EdgeDock.config.barGap
        end
        local sy = startY + (i - 1) * slotStep
        -- 扩大检测区域：屏幕右边缘附近都能触发
        local inSlotArea = nearEdge and mousePos.y >= sy - r.topExtend and mousePos.y <= sy + barHeight + r.bottomExtend

        -- 检测是否在槽位区域 - 显示窗口
        if not inSlotArea then
            if slot.hoverTimer then cancelHover(slot) end
        elseif not slot.isShowing and not slot.hoverTimer and not slot.reopening then
            local delay = ruleValue(slot.appName, "hoverDelay") or 0
            if delay > 0 then
                schedulePointerTimer(i, slot, "hoverTimer", delay)
            else
                EdgeDock.peekWindow(i)
            end
        end
        if not slot.isShowing then goto continue end
        -- 仅窗口滑出时才读取时钟，同一事件的所有槽位共用一次。
        if checkFrame == nil then
            local now = hs.timer.secondsSinceEpoch()
            checkFrame = now - (EdgeDock.lastCenteredCheck or 0) >= 0.2
            if checkFrame then EdgeDock.lastCenteredCheck = now end
        end

        -- 窗口显示期间被关闭：鼠标停在 bar 上也要立即发现并重开，
        -- 不必等 5 秒一次的校验定时器（这里约 200ms 检查一次）
        -- 判活只用缓存对象（约 60 µs），不能调 hs.window.get(id)（30-40 ms）
        if slot.isShowing and checkFrame and not EdgeDock.isSlotWindowAlive(slot) then
            EdgeDock.cancelPointerTimers(slot)
            slot.isShowing = false
            if EdgeDock.recoverSlotWindow then
                EdgeDock.recoverSlotWindow(i)
            end
        end

        -- 检测是否离开窗口区域 - 启动隐藏计时器
        if slot.isShowing then
            local inWindow = EdgeDock.isPointInWindow(mousePos.x, mousePos.y, slot.win, slot)
            -- 扩大槽位检测区域（使用配置参数）
            local inSlot = mousePos.x >= slotX - r.leftExtend - 10 and mousePos.x <= rightEdge + r.rightExtend + 5
                          and mousePos.y >= sy - r.topExtend - 5 and mousePos.y <= sy + barHeight + r.bottomExtend + 5

            -- 检测窗口是否被居中（用户手动居中后需要暂停移出检测）
            -- 节流：约 200ms 检查一次，避免高频 AX 调用
            local currentFrame
            if checkFrame and not slot.centeredPaused then
                local win = slot.win
                if win then
                    currentFrame = win:frame()
                    if currentFrame then
                        -- 记录窗口当前尺寸（saveWindowSize=false 时允许用户调整大小）
                        if not EdgeDock.config.saveWindowSize and currentFrame.w > 0 and currentFrame.h > 0 then
                            slot.currentSize = {w = currentFrame.w, h = currentFrame.h}
                        end
                        -- 如果窗口不在贴边位置（靠右），可能被居中了
                        local winW = EdgeDock.getSlotSize(slot)
                        local showX = screen.x + screen.w - winW
                        if math.abs(currentFrame.x - showX) > 100 then
                            -- 窗口位置偏离贴边位置超过100像素，可能是被居中了
                            -- 检查是否确实在屏幕中央附近
                            if EdgeDock.isWindowCentered(win, screen, currentFrame) then
                                slot.centeredPaused = true
                                slot.wasMouseInWindow = false  -- 重置鼠标状态
                                log("槽位 %d 检测到窗口被居中，暂停移出检测", i)
                            end
                        end
                    end
                end
            end

            -- 检测鼠标是否进入窗口（从外部移到内部）
            local wasInWindow = slot.wasMouseInWindow or false
            if inWindow and not wasInWindow then
                -- 鼠标进入窗口：如果之前是居中暂停状态，且窗口是贴边显示（非居中），才恢复正常检测
                -- 窗口被居中后，不应该因为鼠标进入而恢复检测，否则跨屏幕回来时又会缩回去
                if checkFrame and slot.centeredPaused then
                    local win = slot.win
                    if win then
                        currentFrame = currentFrame or win:frame()
                        if currentFrame then
                            -- 检查窗口是否在贴边位置（靠右）
                            local winW = EdgeDock.getSlotSize(slot)
                            local showX = screen.x + screen.w - winW
                            -- 如果窗口在贴边位置（非居中），才恢复检测
                            if math.abs(currentFrame.x - showX) <= 100 then
                                slot.centeredPaused = false
                                log("槽位 %d 鼠标进入贴边窗口，恢复移出检测", i)
                            end
                        end
                    end
                end
            end
            slot.wasMouseInWindow = inWindow

            -- 既不在窗口内，也不在槽位上
            if not inWindow and not inSlot then
                -- 如果处于居中暂停状态，不隐藏窗口
                if slot.centeredPaused then
                    -- 居中暂停中，忽略移出检测
                    EdgeDock.cancelHide(slot)
                else
                    -- 正常检测：启动隐藏计时器
                    if not slot.hideTimer then
                        schedulePointerTimer(i, slot, "hideTimer", ruleValue(slot.appName, "hideDelay") or 0)
                    end
                end
            else
                -- 还在窗口或槽位上，取消隐藏计时器
                EdgeDock.cancelHide(slot)
            end
        end

        ::continue::
    end

    return false  -- 不拦截事件
end)

-- 应用关闭检测
EdgeDock.appWatcher = hs.application.watcher.new(function(appName, eventType, appObj)
    if eventType == hs.application.watcher.terminated then
        local relevant = false
        for _, slot in pairs(EdgeDock.slots) do
            if slot.appName == appName then relevant = true break end
        end
        if not relevant then return end
        -- 增加延迟到 5 秒，给系统更多恢复时间，避免误判休眠唤醒为应用关闭
        after(5, function()
            -- 检查所有槽位
            local changed = false
            logApp("开始检查槽位 app=%s", appName or "unknown")
            for i = 1, EdgeDock.config.maxSlots do
                local slot = EdgeDock.slots[i]
                if slot then
                    if slot.appName == appName then
                        logApp("检查槽位 %d app=%s winId=%s", i, slot.appName, tostring(slot.winId))
                        -- 使用 validateSlot 来验证和重新连接
                        local validSlot = EdgeDock.validateSlot(i)
                        if not validSlot then
                            logApp("槽位 " .. i .. " 确认关闭，清理槽位")
                            EdgeDock.clearSlot(i)
                            changed = true
                        else
                            logApp("槽位 " .. i .. " 验证通过（可能是误报）")
                        end
                    end
                end
            end
            if changed then
                logApp("有槽位被清理，刷新界面并保存状态")
                EdgeDock.refreshBars()
                EdgeDock.saveState()
            else
                logApp("没有槽位需要清理")
            end
        end)
    end
end)

-- 异步屏幕查询生效时立即刷新，同时保留显示器变化事件作为兜底。
function EdgeDock.refreshDisplay()
    async.cancel(screenTimer)
    screenTimer = nil
    if not session then return end
    cancelAllPointerTimers()
    EdgeDock.refreshScreenCache()
    local screen = EdgeDock.getCurrentScreenObject()
    if not screen then return end
    EdgeDock.currentBarScreenId = screen:id()
    EdgeDock.refreshBars()
    EdgeDock.refreshMask()
end

EdgeDock.screenWatcher = hs.screen.watcher.new(function()
    cancelAllPointerTimers()
    async.cancel(screenTimer)
    screenTimer = after(0.3, EdgeDock.refreshDisplay)
end)

-- 唤醒后窗口恢复需要时间。这段时间内的验证失败只重试，不累计清理计数：
-- 微信主窗口在唤醒瞬间经常暂时取不到，之前会连续两次唤醒后被当成已关闭清槽。
local WAKE_GRACE_SECONDS = 30

-- 自动停靠的应用（如微信）：槽位恢复应交给 EdgeDock.recoverSlotWindow，
-- 不能用“验证失败两次就清槽”的逻辑，否则窗口只是短暂不可访问也会被清掉。
local function isAutoDockSlot(slot)
    return slot ~= nil and AutoDockConfig ~= nil and AutoDockConfig[slot.appName] ~= nil
end

-- 唤醒后窗口可能被系统/布局恢复逻辑挪回可见区域，需要重新藏到槽位隐藏点
local function isWindowHiddenInSlot(slot, win)
    if not win then return false end
    local ok, frame = pcall(function() return win:frame() end)
    if not ok or not frame then return false end
    local screen = EdgeDock.getSlotScreenFrame(slot)
    local hideX = screen.x + screen.w - 1
    local hideY = screen.y + screen.h - 1
    return math.abs(frame.x - hideX) <= 5 and math.abs(frame.y - hideY) <= 5
end

-- 系统休眠/唤醒/锁屏监听（事件驱动，避免轮询）
EdgeDock.caffeinateWatcher = hs.caffeinate.watcher.new(function(eventType)
    if eventType == hs.caffeinate.watcher.systemDidWake then
        EdgeDock.isSystemSleeping = false
        EdgeDock.wakeGraceUntil = hs.timer.secondsSinceEpoch() + WAKE_GRACE_SECONDS
        logPower("系统唤醒")
        logPower("当前槽位状态")
        for i = 1, EdgeDock.config.maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                -- 新一次唤醒重新计数：旧失败次数可能来自上次唤醒的瞬时不可访问
                slot.failCount = 0
                logPower("槽位 " .. i .. " app=" .. slot.appName .. " winId=" .. tostring(slot.winId) .. " isShowing=" .. tostring(slot.isShowing))
            else
                logPower("槽位 " .. i .. " 空")
            end
        end
        async.cancel(wakeTimer)
        wakeTimer = after(5, function()
            wakeTimer = nil
            updateValidationTimer()
            logPower("开始验证槽位…")
            -- 唤醒后强制验证所有槽位，优先尝试重新连接
            local reconnectedCount = 0
            local failedSlots = {}
            for i = 1, EdgeDock.config.maxSlots do
                local slot = EdgeDock.slots[i]
                if slot then
                    logPower("验证槽位 " .. i .. " " .. slot.appName .. "…")
                    local validSlot = EdgeDock.validateSlot(i)
                    if validSlot then
                        reconnectedCount = reconnectedCount + 1
                        logPower("槽位 " .. i .. " 验证成功，新 winId=" .. tostring(validSlot.winId))
                        if slot.failCount and slot.failCount > 0 then
                            logPower("槽位 " .. i .. " 验证恢复，重置失败计数")
                            slot.failCount = 0
                        end
                        -- 确保窗口还在隐藏位置
                        if slot.isShowing then
                            logPower("槽位 " .. i .. " 之前在显示状态，重新隐藏")
                            EdgeDock.hideWindow(i)
                        elseif isAutoDockSlot(slot) and EdgeDock.recoverSlotWindow then
                            local win = validSlot.win
                            local okStd, standard = pcall(function() return win:isStandard() end)
                            if okStd and standard and not isWindowHiddenInSlot(slot, win) then
                                logPower("槽位 " .. i .. " 的窗口不在隐藏位置，重新贴边")
                                EdgeDock.recoverSlotWindow(i)
                            end
                        end
                    else
                        table.insert(failedSlots, i .. "(" .. (slot.appName or "?") .. ")")
                        -- 自动停靠的槽位（微信）：窗口只是暂时取不到时不能清槽，
                        -- 交给恢复逻辑重新找窗口 / 重开主窗口并贴回原槽位。
                        local recovered = isAutoDockSlot(slot)
                            and EdgeDock.recoverSlotWindow
                            and EdgeDock.recoverSlotWindow(i)
                        if recovered then
                            logPower("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 验证失败，已交给恢复逻辑")
                        else
                            slot.failCount = (slot.failCount or 0) + 1
                            logPower("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 无法重新连接，失败次数=" .. slot.failCount)
                            if slot.failCount >= 2 then
                                logPower("槽位 " .. i .. " 连续 2 次唤醒验证失败，清理槽位")
                                EdgeDock.clearSlot(i)
                            end
                        end
                    end
                else
                    logPower("槽位 " .. i .. " 为空，跳过")
                end
            end
            EdgeDock.refreshDisplay()
            EdgeDock.saveState()
            logPower("恢复完成 成功 %d 失败 %d", reconnectedCount, #failedSlots)
            if #failedSlots > 0 then logPower("失败槽位 " .. table.concat(failedSlots, " ")) end
        end)
        updateValidationTimer()
    elseif eventType == hs.caffeinate.watcher.systemWillSleep then
        EdgeDock.isSystemSleeping = true
        cancelAllPointerTimers()
        logPower("系统即将休眠")
        logPower("当前槽位状态")
        for i = 1, EdgeDock.config.maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                logPower("槽位 " .. i .. " app=" .. slot.appName .. " winId=" .. tostring(slot.winId) .. " title=[" .. tostring(slot.winTitle) .. "]")
            else
                logPower("槽位 " .. i .. " 空")
            end
        end
        async.cancel(wakeTimer)
        wakeTimer = nil
        updateValidationTimer()
        EdgeDock.saveState()
        logPower("休眠准备完成")
    elseif eventType == hs.caffeinate.watcher.screensDidWake then
        EdgeDock.isSystemSleeping = false
        updateValidationTimer()
    elseif eventType == hs.caffeinate.watcher.screensDidLock then
        EdgeDock.isScreenLocked = true
        cancelAllPointerTimers()
        updateValidationTimer()
        logPower("屏幕已锁定")
    elseif eventType == hs.caffeinate.watcher.screensDidUnlock then
        EdgeDock.isScreenLocked = false
        updateValidationTimer()
        logPower("屏幕已解锁")
    end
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


-- 启动
function EdgeDock.start()
    if session then return end
    session = {}
    -- 启动恢复和鼠标回调共用屏幕缓存。
    EdgeDock.refreshScreenCache()
    -- 先恢复可能被之前实例藏起来的窗口（这些不在状态文件中）
    EdgeDock.recoverHiddenWindows()

    -- 启动监听器（在恢复状态前启动，以便恢复后的窗口能被正确处理）
    EdgeDock.mouseWatcher:start()
    EdgeDock.appWatcher:start()
    EdgeDock.screenWatcher:start()
    EdgeDock.caffeinateWatcher:start()
    EdgeDock.appearanceWatcher:start()

    -- 系统状态标志（由事件驱动维护，避免轮询）
    EdgeDock.isScreenLocked = false
    EdgeDock.isSystemSleeping = false

    -- 首个槽位写入时启动，最后一个清空时暂停。
    EdgeDock.validationTimer = hs.timer.new(5, function()
        local changed = false
        local now = hs.timer.secondsSinceEpoch()
        local inWakeGrace = EdgeDock.wakeGraceUntil and now < EdgeDock.wakeGraceUntil

        -- 锁屏或休眠期间跳过验证（由 watcher 事件维护标志位）
        if EdgeDock.isSystemSleeping or EdgeDock.isScreenLocked then
            logTimer("系统休眠/锁屏中，跳过验证")
            return
        end

        -- 额外检查：如果所有窗口都是非标准且 id=0，可能是系统正在恢复中
        -- 判活走缓存对象（hs.window.get 每次 30-40 ms）
        local allAbnormal = true
        local hasAnyWindow = false
        local checked = {}
        for i = 1, EdgeDock.config.maxSlots do
            local slot = EdgeDock.slots[i]
            if slot and slot.winId and slot.winId ~= 0 then
                local alive, standard = EdgeDock.isSlotWindowAlive(slot)
                checked[i] = alive
                if not alive then
                    -- 窗口已经没了：正常进入验证/清理流程
                    allAbnormal = false
                    break
                end
                hasAnyWindow = true
                if standard then
                    allAbnormal = false
                    break
                end
            end
        end
        if hasAnyWindow and allAbnormal then
            logTimer("检测到所有窗口都是非标准状态，系统可能正在恢复，跳过验证")
            return
        end

        for i = 1, EdgeDock.config.maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                -- 缓存仍有效时，跳过枚举所有应用和窗口。
                local alive = checked[i]
                if alive == nil then alive = EdgeDock.isSlotWindowAlive(slot) end
                if alive then
                    slot.failCount = 0
                    goto continue_slot
                end
                local app, win = EdgeDock.resolveApp(slot.appName, slot.winId, slot.winTitle)
                if not app then
                    -- 应用已关闭，尝试通过 bundle ID 查找
                    local bundleID = EdgeDock.bundleMap[slot.appName]
                    if bundleID then
                        app = hs.application.get(bundleID)
                    end
                end

                if not app then
                    -- 应用确实已关闭，直接清理槽位
                    logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 应用已关闭，清理槽位")
                    EdgeDock.clearSlot(i)
                    changed = true
                    goto continue_slot
                end

                -- 应用还在运行，使用 validateSlot 进行验证
                local validSlot = EdgeDock.validateSlot(i, app, win)
                if not validSlot then
                    -- 验证失败，检查是否是窗口异常状态（如 winId=0 或窗口非标准）
                    -- 如果是异常状态，不增加失败计数，等待窗口恢复
                    local isAbnormalState = false

                    -- 检查1: winId 为 0 或 -1（无效值）
                    if not slot.winId or slot.winId == 0 or slot.winId == -1 then
                        isAbnormalState = true
                        logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " winId=" .. tostring(slot.winId) .. " 无效，可能是休眠后的临时状态，跳过")
                    else
                        -- 检查2: 窗口对象还在但不是标准窗口（休眠后常见）
                        -- 用缓存对象判断，不再做一次 hs.window.get（30-40 ms）
                        local win = slot.win
                        if win then
                            local okStd, standard = pcall(function() return win:isStandard() end)
                            if not okStd or not standard then
                                isAbnormalState = true
                                logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 窗口暂时为非标准状态，跳过")
                            end
                        else
                            -- 检查3: 没有缓存对象但应用还在运行（可能是暂时的）
                            isAbnormalState = true
                            logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 应用还在但窗口对象缺失，可能是临时状态，跳过")
                        end
                    end

                    if not isAbnormalState then
                        if inWakeGrace then
                            -- 唤醒后窗口还没完全恢复：只等待，不累计失败次数
                            logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 唤醒恢复宽限期内，跳过失败计数")
                        elseif isAutoDockSlot(slot) then
                            -- 自动停靠槽位（微信）保留记录，窗口关闭时由悬停/唤醒恢复逻辑重开
                            logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 自动停靠槽位，保留等待恢复")
                        else
                            -- 真正的验证失败，增加失败计数
                            slot.failCount = (slot.failCount or 0) + 1
                            logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 验证失败，失败次数=" .. slot.failCount)

                            -- 连续 3 次失败才清理（给窗口恢复留出时间）
                            if slot.failCount >= 3 then
                                logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 连续 3 次验证失败，清理槽位")
                                EdgeDock.clearSlot(i)
                                changed = true
                            end
                        end
                    end
                else
                    -- 验证成功，重置失败计数
                    if slot.failCount and slot.failCount > 0 then
                        logTimer("槽位 " .. i .. " " .. (slot.appName or "unknown") .. " 验证恢复，重置失败计数")
                        slot.failCount = 0
                    end
                end

                ::continue_slot::
            end
        end
        if changed then
            logTimer("有槽位被清理，刷新界面并保存状态")
            EdgeDock.refreshBars()
            EdgeDock.saveState()
        end
    end)

    updateValidationTimer()
    -- 从文件恢复状态（必须在 refreshBars 之前，否则空状态会覆盖文件）
    EdgeDock.restoreState()

    -- 初始化小条和遮罩（在恢复状态后，这样小条能正确显示停靠的窗口）
    EdgeDock.refreshBars()
    EdgeDock.refreshMask()
end

-- 停止
function EdgeDock.stop()
    session = nil
    async.cancel(wakeTimer)
    async.cancel(screenTimer)
    wakeTimer, screenTimer = nil, nil
    if EdgeDock.stopWeChatReopenWait then EdgeDock.stopWeChatReopenWait() end
    -- 批量恢复窗口，避免逐个聚焦、通知、写文件
    for i = 1, EdgeDock.config.maxSlots do
        if EdgeDock.slots[i] then
            EdgeDock.undockWindow(i, false, { suppressNotify = true, suppressSave = true, suppressRefresh = true })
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
    EdgeDock.appWatcher:stop()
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
        local win = hs.window.focusedWindow()
        EdgeDock.dockWindow(win, i)
    end)
end

-- 快捷键：恢复槽位 1-9 (Ctrl+Opt+Cmd+数字)
-- 根据 maxSlots 配置动态绑定，支持 1-9 槽位
for i = 1, math.min(EdgeDock.config.maxSlots, 9) do
    Shortcuts.bind("undock" .. i, function()
        EdgeDock.undockWindow(i)
    end)
end

-- 启动
EdgeDock.start()
