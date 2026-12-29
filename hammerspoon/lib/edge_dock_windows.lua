-- Edge Dock 停靠、预览、隐藏和恢复窗口
local Feedback = require("feedback")
local logClear = Feedback.logger("EdgeDock", "清理槽位")
local log = Feedback.logger("EdgeDock")

return function(EdgeDock)
    local after = EdgeDock.after

    -- 获取槽位窗口当前应使用的尺寸（宽/高）
    -- saveWindowSize=true  : 始终使用停靠时保存的尺寸
    -- saveWindowSize=false : 优先使用最近一次在屏幕上观察到的尺寸（允许用户调整窗口大小）
    -- 槽位尺寸本身由布局属性（mode）决定：停靠、恢复、换屏时都会按 mode 重算，
    -- 这里只是读取当前应使用的大小，不再单独做尺寸修正。
    function EdgeDock.getSlotSize(slot)
        if not slot or not slot.originalFrame then return 0, 0 end
        if EdgeDock.config.saveWindowSize then
            return slot.originalFrame.w, slot.originalFrame.h
        end
        -- 优先使用最近一次在屏幕上观察到的尺寸（窗口被隐藏到屏幕外后 win:frame() 尺寸可能不准）
        if slot.currentSize and slot.currentSize.w > 0 and slot.currentSize.h > 0 then
            return slot.currentSize.w, slot.currentSize.h
        end
        -- 兜底：读取窗口当前 frame（窗口在屏幕上时尺寸准确）
        local win = slot.win or (slot.winId and hs.window.get(slot.winId))
        if win then
            local f = win:frame()
            if f and f.w > 0 and f.h > 0 then
                return f.w, f.h
            end
        end
        return slot.originalFrame.w, slot.originalFrame.h
    end

    -- 检查点是否在窗口区域内（用于检测鼠标是否离开窗口）
    -- 优先使用 peek 时缓存的 lastWinFrame，避免高频 AX 调用
    function EdgeDock.isPointInWindow(mouseX, mouseY, win, slot)
        local frame = nil
        if slot and slot.lastWinFrame then
            frame = slot.lastWinFrame
        elseif win then
            frame = win:frame()
        end
        if not frame then return false end
        return mouseX >= frame.x and mouseX <= frame.x + frame.w
               and mouseY >= frame.y and mouseY <= frame.y + frame.h
    end

    -- 将窗口停靠到槽位
    -- @param win 窗口对象
    -- @param slotIndex 槽位索引
    -- @param options 可选参数表 {autoPeek = boolean}，autoPeek=true 表示如果鼠标在窗口上则自动显示
    function EdgeDock.dockWindow(win, slotIndex, options)
        if not win or not win:isStandard() then return false end

        options = options or {}
        local winId = win:id()
        local replacing = {suppressRefresh = true, suppressSave = true}

        -- 如果窗口已经在其他槽位，先移除
        for i, slot in pairs(EdgeDock.slots) do
            if slot and slot.winId == winId then
                EdgeDock.undockWindow(i, false, replacing)
                break
            end
        end

        -- 如果槽位被占用，恢复那个窗口
        if EdgeDock.slots[slotIndex] then
            EdgeDock.undockWindow(slotIndex, false, replacing)
        end

        local app = win:application()
        local frame = win:frame()

        -- 使用窗口自身所在的屏幕（支持多显示器，避免跟随鼠标漂移）
        local winScreenObj = win:screen()
        local screen = winScreenObj and winScreenObj:frame() or EdgeDock.getCurrentScreen()

        -- 停靠瞬间解析布局属性：如果识别到的是应用启动/恢复过程中的临时小几何，
        -- 而窗口已有可信的历史 mode，就沿用历史 mode 并按它在当前屏幕上重算 frame
        -- （等同换屏时的比例换算），不会把临时小尺寸记成新属性。
        local layoutMode = nil
        if WindowProfile and WindowProfile.resolveDockLayout and winScreenObj then
            local resolvedMode, resolvedFrame = WindowProfile.resolveDockLayout(win, frame, winScreenObj)
            layoutMode = resolvedMode
            if resolvedFrame and (resolvedFrame.w ~= frame.w or resolvedFrame.h ~= frame.h) then
                setWinFrame(win, resolvedFrame)
                frame = resolvedFrame
            end
        elseif WindowProfile and WindowProfile.captureDock then
            -- 兼容：没有 resolveDockLayout 时退回旧接口
            layoutMode = WindowProfile.captureDock(win, frame)
        end

        -- 第一次停靠、且历史模式本身也不可信时（例如刚重启 Hammerspoon），
        -- 微信主窗口退回默认停靠布局：按 mode 在当前屏幕算出半宽全高，而不是记下临时小尺寸
        if layoutMode and WindowProfile and WindowProfile.isImplausibleMode
            and WindowProfile.isImplausibleMode(layoutMode)
            and isWeChatAppName(app and app:name())
            and isWeChatMainWindowTitle(win:title()) then
            layoutMode = defaultWeChatDockMode()
            WindowProfile.tags[win:id()] = layoutMode
            local target = layoutFrameFor(layoutMode, screen, win)
            if target then
                setWinFrame(win, target)
                frame = target
            end
        end

        -- 获取槽位位置（基于窗口所在屏幕）
        local sx, sy, sw, sh = EdgeDock.getSlotPosition(slotIndex, screen)

        -- 计算窗口在槽位区域内的垂直居中位置
        local winY = sy + (sh - frame.h) / 2

        -- 确保窗口不会超出屏幕顶部和底部
        if winY < screen.y then
            winY = screen.y
        end
        if winY + frame.h > screen.y + screen.h then
            winY = screen.y + screen.h - frame.h
        end

        log("槽位 %d y=%.0f h=%.0f 窗口高=%.0f winY=%.0f", slotIndex, sy, sh, frame.h, winY)

        -- 计算窗口显示位置（靠右）
        local showX = screen.x + screen.w - frame.w

        -- 检查鼠标是否当前在窗口区域内（用于 autoPeek 模式）
        local mousePos = hs.mouse.absolutePosition()
        local isMouseInWindow = mousePos.x >= frame.x and mousePos.x <= frame.x + frame.w
                                and mousePos.y >= frame.y and mousePos.y <= frame.y + frame.h

        -- 如果启用了 autoPeek 且鼠标在窗口上，则先显示窗口
        local shouldShow = options.autoPeek and isMouseInWindow

        EdgeDock.setSlot(slotIndex, {
            win = win,
            winId = winId,
            winTitle = win:title() or "",  -- 保存窗口标题用于恢复时匹配
            originalFrame = frame,
            mode = layoutMode,  -- 布局属性（停靠时记录；屏幕变化后按它重算恢复目标，并随状态文件落盘）
            currentSize = {w = frame.w, h = frame.h},  -- 记录停靠时的尺寸（saveWindowSize=false 时用于允许用户调整大小）
            appName = app and app:name() or "?",
            isShowing = shouldShow,
            hideTimer = nil,
            slotY = sy,         -- 槽位顶部 Y
            slotHeight = sh,    -- 槽位高度
            winY = winY,        -- 窗口实际显示的 Y（垂直居中）
            screenId = winScreenObj and winScreenObj:id(),  -- 记录窗口原本所在的屏幕
        })

        if shouldShow then
            -- 鼠标在窗口上，显示窗口到右侧
            setWinFrame(win, hs.geometry.rect(showX, winY, frame.w, frame.h))
            -- 缓存窗口 frame 供鼠标检测使用
            EdgeDock.slots[slotIndex].lastWinFrame = {x = showX, y = winY, w = frame.w, h = frame.h}
            -- 将窗口置顶
            win:raise()
            log("槽位 %d 鼠标在窗口内，自动显示窗口", slotIndex)
        else
            -- 隐藏到当前屏幕右下角（只露出1x1像素，保持尺寸）
            local hideX = screen.x + screen.w - 1
            local hideY = screen.y + screen.h - 1
            setWinFrame(win, hs.geometry.rect(hideX, hideY, frame.w, frame.h))
        end

        EdgeDock.refreshBars()
        EdgeDock.saveState()  -- 保存状态
        notify("Edge Dock", "已停靠到槽位 " .. slotIndex)
        return true
    end

    -- 安全清理槽位：如果窗口仍存在，先恢复原位置，避免遗落在角落
    function EdgeDock.clearSlot(slotIndex)
        local slot = EdgeDock.slots[slotIndex]
        if not slot then return end

        local win = slot.win

        -- 尝试通过 winId 重新获取
        if not win and slot.winId and slot.winId ~= 0 and slot.winId ~= -1 then
            win = hs.window.get(slot.winId)
        end

        -- 对于 WeChat 等应用，尝试通过标题再找找
        if not win and slot.appName and slot.winTitle and slot.winTitle ~= "" then
            local app = EdgeDock.resolveApp(slot.appName, nil, slot.winTitle)
            if not app then
                local bundleID = EdgeDock.bundleMap[slot.appName]
                if bundleID then
                    app = hs.application.get(bundleID)
                end
            end
            if app and type(app.allWindows) == "function" then
                for _, w in ipairs(app:allWindows()) do
                    if w:title() == slot.winTitle then
                        win = w
                        break
                    end
                end
            end
        end

        if win and slot.originalFrame then
            logClear("槽位 " .. slotIndex .. " " .. (slot.appName or "unknown") .. " 窗口仍存在，恢复到原位置")
            local restoreFrame = slot.originalFrame
            -- 不保存大小时，只恢复位置，保留当前（用户调整过的）大小
            if not EdgeDock.config.saveWindowSize then
                local winW, winH = EdgeDock.getSlotSize(slot)
                restoreFrame = hs.geometry.rect(slot.originalFrame.x, slot.originalFrame.y, winW, winH)
            end
            setWinFrame(win, restoreFrame)
        else
            logClear("槽位 " .. slotIndex .. " " .. (slot.appName or "unknown") .. " 窗口已不存在，直接清理")
        end

        EdgeDock.setSlot(slotIndex, nil)
    end

    -- 检查窗口是否处于居中状态
    function EdgeDock.isWindowCentered(win, screen, currentFrame)
        if not win then return false end
        local frame = currentFrame or win:frame()
        if not frame then return false end

        -- 计算可用区域（考虑边距）
        local area = getUsableArea(screen, win)

        -- 计算可用区域中心位置（允许一定误差）
        local centerX = area.x + (area.w - frame.w) / 2
        local centerY = area.y + (area.h - frame.h) / 2
        local tolerance = 20  -- 误差容忍度（像素）

        -- 检查窗口是否在可用区域中心附近
        local isCenteredX = math.abs(frame.x - centerX) < tolerance
        local isCenteredY = math.abs(frame.y - centerY) < tolerance

        return isCenteredX and isCenteredY
    end

    -- 显示窗口（滑出到右边，保持大小，在槽位内垂直居中）
    function EdgeDock.peekWindow(slotIndex)
        local slot = EdgeDock.slots[slotIndex]
        if not slot or slot.reopening then return end
        EdgeDock.cancelPointerTimers(slot)

        -- 如果窗口已经显示且处于居中暂停状态，不再重新定位（避免鼠标跨屏幕时打断居中状态）
        if slot.isShowing and slot.centeredPaused then
            return
        end

        -- 优先用缓存窗口对象（判活约 60 µs）；对象已失效时才做 hs.window.get(30-40 ms) 找回
        -- 直接用 slot.win 是不行的：窗口被关闭后对象还在，会被误当成窗口仍然存在
        local win
        local alive, standard = EdgeDock.isSlotWindowAlive(slot)
        if alive then
            win = slot.win
        else
            win = slot.winId and hs.window.get(slot.winId) or nil
            if win then
                local ok, isStandard = pcall(function() return win:isStandard() end)
                standard = ok and isStandard
            end
        end

        if not win then
            -- 窗口已经不在了（可能被误关）：立即交给自动停靠重开主窗口
            if EdgeDock.recoverSlotWindow and EdgeDock.recoverSlotWindow(slotIndex) then
                return
            end
            -- 没有恢复逻辑：清掉失效槽位，避免小条一直显示为占用
            EdgeDock.setSlot(slotIndex, nil)
            EdgeDock.refreshBars()
            EdgeDock.saveState()
            return
        end

        -- 非标准窗口可能是休眠/唤醒的临时状态，交给验证定时器处理
        if not standard then return end

        -- 更新引用
        slot.win = win

        log("显示槽位 %d winY=%.0f", slotIndex, slot.winY)

        -- 先隐藏其他所有正在显示的窗口（单选模式）
        for i = 1, EdgeDock.config.maxSlots do
            if i ~= slotIndex then
                local otherSlot = EdgeDock.slots[i]
                if otherSlot and otherSlot.isShowing then
                    EdgeDock.hideWindow(i)
                end
                -- 取消其他窗口的隐藏计时器
                EdgeDock.cancelHide(otherSlot)
            end
        end

        if not slot.isShowing then
            -- 使用槽位绑定的屏幕，避免 hideTimer 异步触发时鼠标已切到另一块屏
            local screen = EdgeDock.getSlotScreenFrame(slot)

            -- 更新槽位位置（可能在不同的显示器上）
            local sx, sy, sw, sh = EdgeDock.getSlotPosition(slotIndex, screen)
            slot.slotY = sy
            slot.slotHeight = sh

            -- 获取窗口当前应使用的尺寸（saveWindowSize=false 时跟随用户调整）
            local winW, winH = EdgeDock.getSlotSize(slot)

            -- 重新计算窗口在槽位区域内的垂直居中位置
            local winY = sy + (sh - winH) / 2
            if winY < screen.y then
                winY = screen.y
            end
            if winY + winH > screen.y + screen.h then
                winY = screen.y + screen.h - winH
            end
            slot.winY = winY

            -- 靠右显示，保持当前大小不变，y 坐标垂直居中于槽位
            local showX = screen.x + screen.w - winW

            setWinFrame(win, hs.geometry.rect(showX, slot.winY, winW, winH))
            slot.isShowing = true

            -- 缓存窗口 frame 供鼠标移动检测使用
            slot.lastWinFrame = {x = showX, y = slot.winY, w = winW, h = winH}

            -- 重置居中暂停状态
            slot.centeredPaused = false
            slot.wasMouseInWindow = false

            -- 将窗口置顶并激活（最前面）
            win:raise()
            win:focus()
            -- 稍微延迟再次确保置顶
            after(0.05, function()
                if EdgeDock.slots[slotIndex] == slot and slot.win == win and slot.isShowing and win:isStandard() then
                    win:raise()
                    win:focus()
                end
            end)
        end
    end

    -- 隐藏窗口（移到右下角，只露出1x1像素）
    function EdgeDock.hideWindow(slotIndex)
        local slot = EdgeDock.slots[slotIndex]
        if not slot then return end
        EdgeDock.cancelPointerTimers(slot)

        -- 尝试获取窗口对象
        local win = slot.win
        if not win then
            if slot.winId then
                win = hs.window.get(slot.winId)
            end
        end

        -- 如果找到窗口，移动它
        if win then
            -- 窗口正在屏幕上显示时，记录用户调整后的尺寸（saveWindowSize=false 时使用）
            if slot.isShowing then
                local liveFrame = win:frame()
                if liveFrame and liveFrame.w > 0 and liveFrame.h > 0 then
                    slot.currentSize = {w = liveFrame.w, h = liveFrame.h}
                end
            end
            -- 使用槽位绑定的屏幕，避免异步 hide 时跟随鼠标切屏
            local screen = EdgeDock.getSlotScreenFrame(slot)
            -- 移到屏幕右下角（只露出1x1像素，保持当前尺寸）
            local winW, winH = EdgeDock.getSlotSize(slot)
            local hideX = screen.x + screen.w - 1
            local hideY = screen.y + screen.h - 1
            setWinFrame(win, hs.geometry.rect(hideX, hideY, winW, winH))
            slot.win = win
        end

        slot.isShowing = false
        slot.centeredPaused = false
        slot.wasMouseInWindow = false
    end

    -- 完全恢复窗口
    -- options: { suppressNotify = true, suppressSave = true, suppressRefresh = true }
    function EdgeDock.undockWindow(slotIndex, focus, options)
        focus = focus ~= false  -- 默认 true
        options = options or {}
        local slot = EdgeDock.slots[slotIndex]
        if not slot then return end

        -- 尝试获取窗口
        local win = slot.win
        if not win and slot.winId then
            win = hs.window.get(slot.winId)
        end

        if win then
            local restoreFrame = slot.originalFrame
            -- 不保存大小时，只恢复位置，保留当前（用户调整过的）大小
            if not EdgeDock.config.saveWindowSize then
                local winW, winH = EdgeDock.getSlotSize(slot)
                restoreFrame = hs.geometry.rect(slot.originalFrame.x, slot.originalFrame.y, winW, winH)
            end
            setWinFrame(win, restoreFrame)
            if focus then win:focus() end
        else
            log("恢复时窗口已失效 " .. (slot.appName or "unknown"))
        end

        EdgeDock.setSlot(slotIndex, nil)
        if not options.suppressRefresh then
            EdgeDock.refreshBars()
        end
        if not options.suppressSave then
            EdgeDock.saveState()
        end

        if focus and not options.suppressNotify then
            notify("Edge Dock", "窗口已恢复")
        end
    end

    -- 启动扫描仅对靠近任意屏幕右边缘的候选窗口查询所属屏幕，跨屏时仍按实际归属确认。
    local function nearRightEdge(frame, screen)
        local dx = frame.x - (screen.x + screen.w)
        return dx >= -50 and dx <= 100
    end

    local function possiblyHidden(frame)
        if not frame then return false end
        local screens = EdgeDock.screenCache
        if not screens or #screens == 0 then return true end
        for _, s in ipairs(screens) do
            if nearRightEdge(frame, s.frame) then return true end
        end
        return false
    end

    -- 恢复所有可能被之前脚本实例藏起来的窗口
    function EdgeDock.recoverHiddenWindows()
        for _, win in ipairs(hs.window.allWindows()) do
            if win:isStandard() then
                local frame = win:frame()
                local winScreen = possiblyHidden(frame) and win:screen()
                local winScreenFrame = winScreen and winScreen:frame()

                if winScreenFrame and nearRightEdge(frame, winScreenFrame) then
                    -- 窗口被藏在右边，恢复到屏幕内（居中），保持原始尺寸
                    local newX = winScreenFrame.x + (winScreenFrame.w - frame.w) / 2
                    local newY = winScreenFrame.y + (winScreenFrame.h - frame.h) / 2
                    setWinFrame(win, hs.geometry.rect(newX, newY, frame.w, frame.h))
                    log("恢复窗口 " .. (win:application():name() or "Unknown"))
                end
            end
        end
    end
end
