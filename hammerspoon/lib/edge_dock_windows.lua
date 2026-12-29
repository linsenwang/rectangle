-- Edge Dock 停靠、预览、隐藏和恢复窗口
local Feedback = require("feedback")
local log = Feedback.logger("EdgeDock")

return function(EdgeDock)
    function EdgeDock.readFrame(win)
        if not win then return nil end
        local ok, f = pcall(win.frame, win)
        if ok and f and f.w > 0 and f.h > 0 then return f end
    end

    -- 分辨率事件可能连续到达。隐藏点与尺寸都没变时，不必重复写入辅助功能属性。
    local function position(win, target, live)
        if live and live.x == target.x and live.y == target.y and live.w == target.w and live.h == target.h then
            return true
        end
        return setWinFrame(win, target, nil, live)
    end

    local function lookupUnassigned(slot)
        if EdgeDock.isAssigned(slot.winId, slot) then return end
        local win, owner = EdgeDock.windowById(slot.appName, slot.winId, slot.winTitle, nil, slot.bundleID)
        if not win and owner then
            -- 旧 ID 的标题已变，手动预览和解除也只接受标题唯一匹配的原窗口。
            owner = EdgeDock.resolveApp(slot.appName, nil, slot.winTitle, nil, slot.bundleID)
            if not owner then return end
            local found, id = EdgeDock.matchWindow(slot, owner, false)
            if found then slot.win, slot.winId = found, id end
            return found
        end
        return win
    end

    local function boundWindow(slot)
        if EdgeDock.isSlotWindowAlive(slot) then return slot.win end
        return lookupUnassigned(slot)
    end

    function EdgeDock.isHiddenFrame(frame, screen)
        return frame and screen and math.abs(frame.x - (screen.x + screen.w - 1)) <= 5
            and math.abs(frame.y - (screen.y + screen.h - 1)) <= 5
    end

    -- macOS 可能把角落中的窗口略向上挪，启动扫描和首秒手动换槽需采用相同的边界。
    local function nearRightEdge(frame, screen)
        local dx = frame.x - (screen.x + screen.w)
        return dx >= -50 and dx <= 100
    end

    local function hideOthers(index)
        for i, slot in pairs(EdgeDock.slots) do
            if i ~= index and slot.isShowing and not EdgeDock.hideWindow(i) then
                if EdgeDock.isSlotWindowAlive(slot) then return false end
                -- 刚关闭的预览不应阻塞另一槽位。保留身份，交给后续校验重连。
                slot.isShowing, slot.lastWinFrame = false, nil
            end
        end
        return true
    end

    -- 超出屏幕高度的窗口至少要保留标题栏。
    local function previewRect(index, screen, w, h)
        local _, y, _, height = EdgeDock.getSlotPosition(index, screen)
        local top = math.max(screen.y, math.min(y + (height-h)/2, screen.y + screen.h - h))
        return hs.geometry.rect(screen.x + screen.w - w, top, w, h)
    end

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
        local f = EdgeDock.readFrame(boundWindow(slot))
        if f then return f.w, f.h end
        return slot.originalFrame.w, slot.originalFrame.h
    end

    -- 检查点是否在窗口区域内（用于检测鼠标是否离开窗口）
    -- 优先使用 peek 时缓存的 lastWinFrame，避免高频 AX 调用
    function EdgeDock.isPointInWindow(mouseX, mouseY, win, slot)
        local frame = nil
        if slot and slot.lastWinFrame then
            frame = slot.lastWinFrame
        elseif win then
            frame = EdgeDock.readFrame(win)
        end
        if not frame then return false end
        return mouseX >= frame.x and mouseX <= frame.x + frame.w
               and mouseY >= frame.y and mouseY <= frame.y + frame.h
    end

    local function inspect(win)
        if not win:isStandard() then return end
        local id = win:id()
        if not id or id <= 0 then return end
        local app = win:application()
        local bundleID
        if app and app.bundleID then
            local ok, value = pcall(app.bundleID, app)
            if ok and type(value) == "string" and value ~= "" then bundleID = value end
        end
        return {win=win, winId=id, appName=app and app:name() or "?",
            winTitle=win:title() or "", bundleID=bundleID}, EdgeDock.readFrame(win)
    end

    local function dockScreen(win, live)
        local display = screenForWindowFrame(win, live)
        if display then return display:frame(), display, display:id() end
        return EdgeDock.getCurrentScreen()
    end

    local replacing = {suppressRefresh=true, suppressSave=true}
    local function freeSlot(index, incomingId)
        local old = EdgeDock.slots[index]
        -- ID 被复用时，解除旧绑定会误将要停靠的新窗口移到旧位置。
        return not old or old.winId == incomingId or EdgeDock.undockWindow(index, false, replacing)
    end

    -- 将已停靠的窗口换到另一槽位时保留原始几何和布局属性，不经过先恢复再隐藏的中间状态。
    local function moveSlot(from, to, slot, frame)
        local screen = EdgeDock.getSlotScreenFrame(slot)
        if not screen then return false end
        if slot.isShowing or not EdgeDock.isHiddenFrame(frame, screen) then
            if not EdgeDock.hideWindow(from, frame, nil, screen) then return false end
        end
        if from ~= to then
            if not freeSlot(to, slot.winId) then return false end
            EdgeDock.setSlot(to, slot)
            EdgeDock.setSlot(from, nil)
        end
        EdgeDock.refreshBars()
        EdgeDock.saveState()
        notify("Edge Dock", "已停靠到槽位 " .. to)
        return true
    end

    -- autoPeek=true 时，如果鼠标在窗口上则自动显示。
    function EdgeDock.dockWindow(win, slotIndex, options)
        if not EdgeDock.canOperate() or not win or type(slotIndex) ~= "number" or slotIndex % 1 ~= 0
            or slotIndex < 1 or slotIndex > EdgeDock.config.maxSlots then return false end
        local ok, incoming, liveFrame = pcall(inspect, win)
        if not ok or not liveFrame then return false end
        local winId = incoming.winId
        for i, slot in pairs(EdgeDock.slots) do
            if slot.winId == winId and slot.appName == incoming.appName
                and (not slot.bundleID or slot.bundleID == incoming.bundleID) and EdgeDock.isSlotWindowAlive(slot) then
                if options and options.autoPeek and i ~= slotIndex then return false end
                return moveSlot(i, slotIndex, slot, liveFrame)
            end
        end
        local frame = liveFrame
        local read, screen, winScreenObj, screenId = pcall(dockScreen, win, liveFrame)
        if not read or not screen or screen.w <= 0 or screen.h <= 0 then return false end

        -- 上次在隐藏状态被关闭时，重开的窗口可能还在屏幕外。
        -- 直接以居中坐标计算恢复目标，避免先移动到屏幕中央再隐藏的闪动。
        local hidden = EdgeDock.isHiddenFrame(frame, screen)
        local savedFrame, layoutMode
        if nearRightEdge(frame, screen) then
            savedFrame, layoutMode = EdgeDock.pendingGeometry(incoming, screen, winScreenObj, liveFrame)
        end
        if savedFrame then
            frame = savedFrame
        elseif hidden or (options and options.recoverOffscreen and
            (frame.x >= screen.x + screen.w - 10 or frame.y >= screen.y + screen.h - 10)) then
            frame = hs.geometry.rect(screen.x + (screen.w - frame.w) / 2,
                screen.y + (screen.h - frame.h) / 2, frame.w, frame.h)
        end

        -- 停靠瞬间解析布局属性：如果识别到的是应用启动/恢复过程中的临时小几何，
        -- 而窗口已有可信的历史 mode，就沿用历史 mode 并按它在当前屏幕上重算 frame
        -- （等同换屏时的比例换算），不会把临时小尺寸记成新属性。
        if not savedFrame and WindowProfile and WindowProfile.resolveDockLayout and winScreenObj then
            local resolvedMode, resolvedFrame = WindowProfile.resolveDockLayout(win, frame, winScreenObj, screen)
            layoutMode = resolvedMode
            if resolvedFrame and (resolvedFrame.w ~= frame.w or resolvedFrame.h ~= frame.h) then
                frame = resolvedFrame
            end
        elseif not savedFrame and WindowProfile and WindowProfile.captureDock then
            -- 兼容：没有 resolveDockLayout 时退回旧接口
            layoutMode = WindowProfile.captureDock(win, frame)
        end

        -- 第一次停靠、且历史模式本身也不可信时（例如刚重启 Hammerspoon），
        -- 微信主窗口退回默认停靠布局：按 mode 在当前屏幕算出半宽全高，而不是记下临时小尺寸
        if layoutMode and WindowProfile and WindowProfile.isImplausibleMode
            and WindowProfile.isImplausibleMode(layoutMode)
            and EdgeDock.isMainWeChatSlot(incoming) then
            layoutMode = defaultWeChatDockMode()
            WindowProfile.tags[winId] = layoutMode
            local target = layoutFrameFor(layoutMode, screen, win, winScreenObj)
            if target then
                frame = target
            end
        end

        local shouldShow = false
        if options and options.autoPeek then
            local mouse = hs.mouse.absolutePosition()
            shouldShow = mouse.x >= frame.x and mouse.x <= frame.x + frame.w
                and mouse.y >= frame.y and mouse.y <= frame.y + frame.h
            if shouldShow and not hideOthers(slotIndex) then return false end
        end
        if not freeSlot(slotIndex, winId) then return false end
        local previous = EdgeDock.slots[slotIndex]

        incoming.originalFrame, incoming.mode = frame, layoutMode
        incoming.currentSize = {w=frame.w, h=frame.h}
        incoming.isShowing, incoming.screenId = shouldShow, screenId
        EdgeDock.setSlot(slotIndex, incoming)

        -- 先注册槽位，防止窗口布局模块把隐藏坐标当作用户设置的布局。
        -- 布局修正和停靠合并为一次移动，避免窗口先出现在屏幕中间。
        local target = shouldShow and previewRect(slotIndex, screen, frame.w, frame.h)
            or hs.geometry.rect(screen.x + screen.w - 1, screen.y + screen.h - 1, frame.w, frame.h)
        if not position(win, target, liveFrame) then
            EdgeDock.setSlot(slotIndex, previous)
            EdgeDock.refreshBars()
            EdgeDock.saveState()
            return false
        end
        if savedFrame and layoutMode and WindowProfile and WindowProfile.tags then WindowProfile.tags[winId] = layoutMode end
        -- 新绑定成功后才撤掉其他槽位里的旧 ID，不能通过 undock 再移动一次。
        for i, old in pairs(EdgeDock.slots) do
            if i ~= slotIndex and old.winId == winId then EdgeDock.setSlot(i, nil) end
        end
        if shouldShow then
            EdgeDock.slots[slotIndex].lastWinFrame = target
            pcall(win.raise, win)
            log("槽位 %d 鼠标在窗口内，自动显示窗口", slotIndex)
        end

        EdgeDock.refreshBars()
        EdgeDock.saveState()  -- 保存状态
        notify("Edge Dock", "已停靠到槽位 " .. slotIndex)
        return true
    end

    -- 清理只操作已确认的绑定。重连已失败时不能按同名标题移动另一扇窗口。
    function EdgeDock.clearSlot(slotIndex)
        return EdgeDock.undockWindow(slotIndex, false, replacing)
    end

    -- 检查窗口是否处于居中状态
    function EdgeDock.isWindowCentered(win, screen, currentFrame)
        if not win then return false end
        local frame = currentFrame or EdgeDock.readFrame(win)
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

    -- 显示窗口（直接靠右，在槽位内垂直居中）
    function EdgeDock.peekWindow(slotIndex, screenFrame)
        local slot = EdgeDock.slots[slotIndex]
        if not slot or slot.reopening then return end
        EdgeDock.cancelPointerTimers(slot)

        if slot.isShowing then return end

        -- 优先用缓存窗口对象（判活约 60 µs）；对象已失效时才做 hs.window.get(30-40 ms) 找回
        -- 直接用 slot.win 是不行的：窗口被关闭后对象还在，会被误当成窗口仍然存在
        local win
        local alive, standard = EdgeDock.isSlotWindowAlive(slot)
        if alive then
            win = slot.win
        else
            win = lookupUnassigned(slot)
            if win then
                local ok, isStandard = pcall(function() return win:isStandard() end)
                standard = ok and isStandard
            end
        end

        if not win then
            if not EdgeDock.canRestore() then return end
            -- 窗口已经不在了（可能被误关）：立即交给自动停靠重开主窗口
            if EdgeDock.recoverSlotWindow and EdgeDock.recoverSlotWindow(slotIndex, true) then
                return
            end
            if EdgeDock.preserveMissing() then return end
            -- 没有恢复逻辑：清掉失效槽位，避免小条一直显示为占用
            EdgeDock.setSlot(slotIndex, nil)
            EdgeDock.refreshBars()
            EdgeDock.saveState()
            return
        end

        -- 非标准窗口可能是休眠/唤醒的临时状态，交给验证定时器处理
        if not standard then return end

        slot.win = win
        EdgeDock.showPreview(slotIndex, screenFrame)
    end

    -- 已确认主窗口身份时可直接显示，避免在重连流程里递归查找。
    function EdgeDock.showPreview(slotIndex, screenFrame)
        local slot = EdgeDock.slots[slotIndex]
        local win = slot.win
        if not hideOthers(slotIndex) then return end
        local liveFrame = EdgeDock.readFrame(win)
        if not liveFrame then return end

        -- 使用槽位绑定的屏幕，避免 hideTimer 异步触发时鼠标已切到另一块屏
        local screen = screenFrame or EdgeDock.getSlotScreenFrame(slot)
        if not screen then return end

        local target = previewRect(slotIndex, screen, EdgeDock.getSlotSize(slot))
        if not position(win, target, liveFrame) then return end
        slot.isShowing = true

        -- 缓存窗口 frame 供鼠标移动检测使用
        slot.lastWinFrame = target

        -- 重置居中暂停状态
        slot.centeredPaused = false
        slot.lastPreviewCheck = nil

        -- 将窗口置顶并激活（最前面）
        pcall(win.raise, win)
        pcall(win.focus, win)
    end

    -- 隐藏窗口（移到右下角，只露出1x1像素）
    function EdgeDock.hideWindow(slotIndex, liveFrame, keepSize, screenFrame)
        local slot = EdgeDock.slots[slotIndex]
        if not slot then return end
        EdgeDock.cancelPointerTimers(slot)

        local win = slot.win or lookupUnassigned(slot)

        -- 如果找到窗口，移动它
        if win then
            -- 窗口正在屏幕上显示时，记录用户调整后的尺寸（saveWindowSize=false 时使用）
            liveFrame = liveFrame or EdgeDock.readFrame(win)
            if not keepSize and slot.isShowing and liveFrame and liveFrame.w > 0 and liveFrame.h > 0 then
                slot.currentSize = {w = liveFrame.w, h = liveFrame.h}
            end
            -- 使用槽位绑定的屏幕，避免异步 hide 时跟随鼠标切屏
            local screen = screenFrame or EdgeDock.getSlotScreenFrame(slot)
            if not screen then return false end
            -- 移到屏幕右下角（只露出1x1像素，保持当前尺寸）
            local winW, winH = EdgeDock.getSlotSize(slot)
            local hideX = screen.x + screen.w - 1
            local hideY = screen.y + screen.h - 1
            local target = hs.geometry.rect(hideX, hideY, winW, winH)
            if not position(win, target, liveFrame) then return false end
            slot.win = win
        end

        slot.isShowing = false
        slot.lastWinFrame = nil
        slot.centeredPaused = false
        slot.lastPreviewCheck = nil
        return true
    end

    -- 写入失败时保留槽位和原位置，用户可再次尝试，不让隐藏窗口失去入口。
    function EdgeDock.undockWindow(slotIndex, focus, options)
        local slot = EdgeDock.slots[slotIndex]
        if not slot then return false end
        focus = focus ~= false
        options = options or {}
        local win = boundWindow(slot)
        if not win and not options.stopping and EdgeDock.preserveMissing() then
            if focus and not options.suppressNotify then notify("Edge Dock", "窗口暂时不可用，已保留槽位") end
            return false
        end
        if win then
            local target = slot.originalFrame
            local live = slot.isShowing and EdgeDock.readFrame(win) or nil
            if not EdgeDock.config.saveWindowSize then
                local w, h = EdgeDock.getSlotSize(slot)
                if live then w, h = live.w, live.h end
                target = hs.geometry.rect(target.x, target.y, w, h)
            end
            if not setWinFrame(win, target, nil, live) then
                if focus and not options.suppressNotify then notify("Edge Dock", "暂时无法恢复，已保留槽位") end
                return false
            end
            if focus then pcall(win.focus, win) end
        end
        EdgeDock.setSlot(slotIndex, nil)
        if not options.suppressRefresh then EdgeDock.refreshBars() end
        if not options.suppressSave then EdgeDock.saveState() end
        if focus and not options.suppressNotify then
            notify("Edge Dock", win and "窗口已恢复" or "窗口已关闭，已清理槽位")
        end
        return true
    end

    -- 启动扫描仅对靠近任意屏幕右边缘的候选窗口查询所属屏幕，跨屏时仍按实际归属确认。
    local function possiblyHidden(frame)
        if not frame then return false end
        local screens = EdgeDock.screenCache
        if not screens or #screens == 0 then return true end
        for _, s in ipairs(screens) do
            if nearRightEdge(frame, s.frame) then return true end
        end
        return false
    end

    local function recoverHidden(win, waiting, deferred)
        if next(EdgeDock.slots) and EdgeDock.isAssigned(win:id()) then return end
        if not win:isStandard() then return end
        local frame = EdgeDock.readFrame(win)
        if not possiblyHidden(frame) then return end
        -- 上一次已经停靠的窗口先留在原处。只有恢复结束后仍没有槽位的窗口才需要居中救回。
        if waiting and waiting[win:id()] then
            deferred[#deferred+1] = win
            return
        end
        local display = screenForWindowFrame(win, frame)
        local sf = display and display:frame()
        if sf and nearRightEdge(frame, sf) then
            local newX = sf.x + (sf.w - frame.w) / 2
            local newY = sf.y + (sf.h - frame.h) / 2
            setWinFrame(win, hs.geometry.rect(newX, newY, frame.w, frame.h), nil, frame)
        end
    end

    function EdgeDock.recoverHiddenWindows(windows, waiting)
        if not windows then
            local ok, list = pcall(hs.window.allWindows)
            if not ok or not list then return end
            windows = list
        end
        local deferred = {}
        for _, win in ipairs(windows) do pcall(recoverHidden, win, waiting, deferred) end
        if #deferred > 0 then return deferred end
    end
end
