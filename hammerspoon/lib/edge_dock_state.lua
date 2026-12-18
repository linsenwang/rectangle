-- Edge Dock 状态保存与异步恢复
return function(EdgeDock)
    local after = EdgeDock.after

    -- 保存 Edge Dock 状态到文件
    function EdgeDock.saveState()
        local prefix = EdgeDock.logPrefix()
        local state = {}

        -- 优先复用槽位的窗口对象，每次保存只查找一次失效窗口。
        local windows = {}
        local hasInvalidWindow = false
        for i = 1, EdgeDock.config.maxSlots do
            local slot = EdgeDock.slots[i]
            if slot then
                if slot.winId and slot.winId > 0 then
                    windows[i] = EdgeDock.isSlotWindowAlive(slot) and slot.win or hs.window.get(slot.winId)
                end
                if not windows[i] then
                    hasInvalidWindow = true
                    print(prefix .. " [SAVE_STATE] 警告: 槽位 " .. i .. " (" .. slot.appName .. ") winId=" .. tostring(slot.winId) .. " 可能处于异常状态")
                end
            end
        end

        -- 如果有异常窗口且不是休眠前的保存，尝试读取之前的状态来保留正确的 winId
        local previousState = {}
        if hasInvalidWindow then
            local file = io.open(EDGEDOCK_STATE_FILE, "r")
            if file then
                local content = file:read("*all")
                file:close()
                local ok, decoded = pcall(function() return hs.json.decode(content) end)
                if ok and decoded then
                    for _, item in ipairs(decoded) do
                        previousState[item.slotIndex] = item
                    end
                    print(prefix .. " [SAVE_STATE] 已读取之前保存的状态用于恢复异常槽位")
                end
            end
        end

        for i = 1, EdgeDock.config.maxSlots do
            local slot = EdgeDock.slots[i]
            if not slot then goto continue end

            -- 尝试获取窗口以更新标题和 ID
            local win = windows[i]
            local winTitle = slot.winTitle  -- 默认使用已保存的标题
            local winId = slot.winId        -- 默认使用已保存的 ID

            -- 如果 winId 获取失败，尝试通过应用名和标题重新查找
            if (not win or not win:isStandard()) and slot.appName then
                local app = EdgeDock.resolveApp(slot.appName, slot.winId, slot.winTitle)
                if app then
                    local isWeChatApp = isWeChatAppName(slot.appName)
                    local isMainTitle = isWeChatMainWindowTitle(slot.winTitle)

                    -- 微信特殊处理：
                    -- 1. 保存的是主窗口/无标题时，用 helper 避免选到搜索窗口
                    -- 2. 保存的是聊天/小程序窗口时，只按标题精确匹配，不匹配就不更新，避免把槽位“升级”成主窗口
                    if isWeChatApp and isMainTitle then
                        -- 只认主窗口：主窗口不在时不要退回聊天/小程序窗口
                        win = findWeChatMainWindow()
                    else
                        for _, w in ipairs(app:allWindows()) do
                            if w:isStandard() then
                                -- 优先匹配保存的标题
                                if slot.winTitle and w:title() == slot.winTitle then
                                    win = w
                                    break
                                end
                                -- 非微信：备选第一个标准窗口
                                if not win and not isWeChatApp then
                                    win = w
                                end
                            end
                        end
                    end
                end
            end

            if win and win:isStandard() then
                local newWinId = win:id()
                local newWinTitle = win:title()
                -- 只有当新获取的 winId 有效时才更新（避免休眠时的异常状态覆盖正确状态）
                if newWinId and newWinId ~= 0 then
                    winTitle = newWinTitle
                    winId = newWinId
                    print(prefix .. " [SAVE_STATE] 槽位 " .. i .. ": 更新 winId=" .. tostring(winId) .. ", title=[" .. tostring(winTitle) .. "]")
                else
                    print(prefix .. " [SAVE_STATE] 槽位 " .. i .. ": 检测到无效 winId=" .. tostring(newWinId) .. "，保留原值 winId=" .. tostring(slot.winId))
                    -- 尝试从之前保存的状态恢复（如果当前也是无效值）
                    if (not winId or winId == 0) and previousState[i] and previousState[i].winId and previousState[i].winId ~= 0 then
                        winId = previousState[i].winId
                        winTitle = previousState[i].winTitle or slot.winTitle
                        print(prefix .. " [SAVE_STATE] 槽位 " .. i .. ": 从之前状态恢复 winId=" .. tostring(winId))
                    end
                end
            else
                -- 窗口暂时不可访问，保留之前保存的 winId 和标题
                print(prefix .. " [SAVE_STATE] 槽位 " .. i .. ": 窗口暂时不可访问，保留原 winId=" .. tostring(winId) .. ", title=[" .. tostring(winTitle) .. "]")
                -- 如果当前 winId 无效，尝试从之前保存的状态恢复
                if (not winId or winId == 0) and previousState[i] and previousState[i].winId and previousState[i].winId ~= 0 then
                    winId = previousState[i].winId
                    winTitle = previousState[i].winTitle or slot.winTitle
                    print(prefix .. " [SAVE_STATE] 槽位 " .. i .. ": 从之前状态恢复 winId=" .. tostring(winId))
                end
            end

            -- 最后检查：确保不会保存 winId=0 或 nil
            if not winId or winId == 0 then
                print(prefix .. " [SAVE_STATE] 警告: 槽位 " .. i .. " winId 仍然无效，使用占位符保存")
                -- 使用一个占位符，表示需要下次重新查找
                winId = -1  -- 使用 -1 表示需要重新连接
            end

            -- 只要槽位数据存在就保存（即使窗口暂时不可访问）
            -- 这在休眠前保存时特别重要
            table.insert(state, {
                slotIndex = i,
                appName = slot.appName,
                winTitle = winTitle,
                winId = winId,  -- 保存窗口 ID（虽然重启后会失效，但休眠/唤醒有用）
                screenId = slot.screenId,  -- 保存窗口原本所在的屏幕
                mode = slot.mode,  -- 布局属性：重启后直接用，不必再从 originalFrame 反推
                originalFrame = {
                    x = slot.originalFrame.x,
                    y = slot.originalFrame.y,
                    w = slot.originalFrame.w,
                    h = slot.originalFrame.h
                }
            })

            ::continue::
        end

        -- 原子写入：先写 *.tmp，再 rename，避免写入中途崩溃留下半个 JSON
        local tmpFile = EDGEDOCK_STATE_FILE .. ".tmp"
        local file = io.open(tmpFile, "w")
        if file then
            file:write(hs.json.encode(state))
            file:close()
            os.rename(tmpFile, EDGEDOCK_STATE_FILE)
            print(prefix .. " [SAVE_STATE] 完成: " .. #state .. " 个窗口已保存到 " .. EDGEDOCK_STATE_FILE)
            -- 打印详细保存信息
            for _, item in ipairs(state) do
                print(prefix .. " [SAVE_STATE]   槽位 " .. item.slotIndex .. ": app=" .. item.appName .. ", winId=" .. tostring(item.winId) .. ", title=[" .. tostring(item.winTitle) .. "]")
            end
        else
            print(prefix .. " [SAVE_STATE] 错误: 无法写入文件 " .. EDGEDOCK_STATE_FILE)
        end
    end

    -- 从文件恢复 Edge Dock 状态
    function EdgeDock.restoreState()
        local prefix = EdgeDock.logPrefix()
        local file = io.open(EDGEDOCK_STATE_FILE, "r")
        if not file then
            print(prefix .. " [RESTORE_STATE] 没有找到状态文件: " .. EDGEDOCK_STATE_FILE)
            -- 标记启动完成
            EdgeDock._startupComplete = true
            return
        end

        local content = file:read("*all")
        file:close()

        local ok, state = pcall(function() return hs.json.decode(content) end)
        if not ok or type(state) ~= "table" or #state == 0 then
            print(prefix .. " [RESTORE_STATE] 状态文件解析失败或为空")
            -- 标记启动完成
            EdgeDock._startupComplete = true
            return
        end

        print(prefix .. " [RESTORE_STATE] 开始恢复，文件中有 " .. #state .. " 个槽位记录")

        -- 延迟恢复，等待应用启动
        after(1, function()
            -- 标记启动完成，此后 refreshBars 可以保存状态
            EdgeDock._startupComplete = true

            local restoredCount = 0

            local function finishRestore()
                print(prefix .. " [RESTORE_STATE] 恢复完成: " .. restoredCount .. "/" .. #state .. " 个窗口已恢复")
                -- 刷新小条显示
                EdgeDock.refreshBars()
                if restoredCount > 0 then
                    notify("Edge Dock", "已恢复 " .. restoredCount .. " 个窗口")
                end
            end

            local function processItem(idx)
                local item = state[idx]
                if not item then
                    finishRestore()
                    return
                end

                if type(item) ~= "table" or type(item.slotIndex) ~= "number"
                    or item.slotIndex < 1 or item.slotIndex > EdgeDock.config.maxSlots
                    or item.slotIndex % 1 ~= 0 or type(item.appName) ~= "string"
                    or type(item.originalFrame) ~= "table" then
                    processItem(idx + 1)
                    return
                end

                -- 查找应用
                print(prefix .. " [RESTORE_STATE] 处理槽位 " .. item.slotIndex .. ": app=" .. item.appName .. ", savedWinId=" .. tostring(item.winId) .. ", savedTitle=[" .. tostring(item.winTitle) .. "]")

                local function doRestore(app, attempt)
                    attempt = attempt or 0

                    -- 异步等待期间，用户可能已经占用了这个槽位。
                    if EdgeDock.slots[item.slotIndex] then
                        processItem(idx + 1)
                        return
                    end

                    -- 微信主窗口：严格按主标题 + 主实例查找，找不到就跳过，
                    -- 不使用聊天/文章/小程序窗口兜底
                    local strictWeChatMain = isWeChatAppName(item.appName) and isWeChatMainWindowTitle(item.winTitle)

                    local targetWin = nil

                    -- 安全检查：确保 app 是有效的应用对象且有 allWindows 方法
                    if app and type(app.allWindows) == "function" then
                        if strictWeChatMain then
                            targetWin = findWeChatMainWindow()
                            if targetWin then
                                print(prefix .. " [RESTORE_STATE]   微信主窗口匹配成功: id=" .. tostring(targetWin:id()))
                            else
                                print(prefix .. " [RESTORE_STATE]   微信主窗口不存在，跳过该槽位")
                            end
                        else
                            -- 查找匹配的窗口
                            local windows = app:allWindows()
                            local candidates = {}

                            -- 收集所有标准窗口
                            for _, win in ipairs(windows) do
                                if win:isStandard() then
                                    table.insert(candidates, {
                                        win = win,
                                        title = win:title() or "",
                                        id = win:id()
                                    })
                                end
                            end

                            -- 匹配策略1: 优先通过 winId 匹配（如果窗口仍然存在）
                            if item.winId then
                                print(prefix .. " [RESTORE_STATE]   尝试winId匹配: " .. tostring(item.winId))
                                for _, cand in ipairs(candidates) do
                                    print(prefix .. " [RESTORE_STATE]     检查候选: id=" .. tostring(cand.id) .. ", title=[" .. cand.title .. "]")
                                    if cand.id == item.winId then
                                        targetWin = cand.win
                                        print(prefix .. " [RESTORE_STATE]   winId匹配成功: " .. item.appName .. ", id=" .. tostring(item.winId))
                                        break
                                    end
                                end
                                if not targetWin then
                                    print(prefix .. " [RESTORE_STATE]   winId匹配失败: 没有候选窗口匹配 " .. tostring(item.winId))
                                end
                            end

                            -- 匹配策略2: 通过窗口标题匹配
                            -- 只在标题唯一时匹配，避免连错窗口
                            if not targetWin and item.winTitle and item.winTitle ~= "" then
                                local titleMatches = {}
                                for _, cand in ipairs(candidates) do
                                    if cand.title == item.winTitle then
                                        table.insert(titleMatches, cand)
                                    end
                                end

                                if #titleMatches == 1 then
                                    targetWin = titleMatches[1].win
                                    print("[EdgeDock] 恢复时标题唯一匹配: " .. item.appName .. ", title=" .. item.winTitle)
                                elseif #titleMatches > 1 then
                                    -- 多个窗口有相同标题，无法确定哪个是原来的
                                    -- 从文件恢复时也保持严格，避免连错窗口
                                    print("[EdgeDock] 恢复失败: 有 " .. #titleMatches .. " 个窗口标题相同，无法确定原窗口: " .. item.winTitle)
                                    -- 不设置 targetWin，跳过此槽位
                                end
                            end

                            -- 匹配策略3: 如果应用只有一个窗口且原窗口没有标题
                            if not targetWin and (not item.winTitle or item.winTitle == "") then
                                if #candidates == 1 then
                                    targetWin = candidates[1].win
                                    print("[EdgeDock] 恢复时单窗口无标题匹配: " .. item.appName)
                                else
                                    print("[EdgeDock] 恢复失败: 应用有 " .. #candidates .. " 个窗口且原窗口无标题，无法确定: " .. item.appName)
                                    -- 不设置 targetWin，跳过此槽位
                                end
                            end
                        end

                        if targetWin then
                            print(prefix .. " [RESTORE_STATE]   槽位 " .. item.slotIndex .. " 恢复成功: " .. item.appName .. ", newWinId=" .. tostring(targetWin:id()))

                            -- 使用槽位记录的屏幕，避免启动时小条/窗口被放到错误显示器
                            local screen, targetScreen = EdgeDock.getSlotScreenFrame(item)

                            -- 恢复 originalFrame
                            local frame = hs.geometry.rect(
                                item.originalFrame.x,
                                item.originalFrame.y,
                                item.originalFrame.w,
                                item.originalFrame.h
                            )

                            -- 布局属性（mode）才是恢复的权威来源：
                            --   1. 属性正常：按属性在当前屏幕重算恢复目标（半屏/1/3/全高/相对比例）；
                            --   2. 属性是历史上被临时小几何污染出来的相对小尺寸：
                            --      换回可信模式（微信主窗口没有可信模式时用默认的半宽全高）；
                            --   3. 老状态文件没有属性：按恢复目标识别一次。
                            local mode = item.mode
                            if WindowProfile and WindowProfile.isImplausibleMode then
                                if not mode and WindowProfile.captureDock then
                                    mode = WindowProfile.captureDock(targetWin, frame)
                                end
                                if WindowProfile.isImplausibleMode(mode) then
                                    local trusted = WindowProfile.getMode(targetWin)
                                    if not WindowProfile.isTrustedMode(trusted)
                                        and isWeChatAppName(item.appName)
                                        and isWeChatMainWindowTitle(item.winTitle) then
                                        trusted = defaultWeChatDockMode()
                                    end
                                    if WindowProfile.isTrustedMode(trusted) then
                                        mode = trusted
                                        print(prefix .. " [RESTORE_STATE]   布局属性由临时小尺寸修正为「"
                                            .. WindowProfile.describe(mode) .. "」")
                                    end
                                end
                                if mode then
                                    local target = layoutFrameFor(mode, screen, targetWin, targetScreen)
                                    if target then frame = target end
                                    -- 属性表与槽位保持一致，后续记录/换屏都从这个属性出发
                                    WindowProfile.tags[targetWin:id()] = mode
                                end
                            end

                            -- 不保存大小时，允许用户调整后的尺寸生效；但如果实时尺寸比
                            -- 属性目标小得太多（应用恢复过程中的临时小几何），仍以属性为准
                            local effW, effH = frame.w, frame.h
                            if not EdgeDock.config.saveWindowSize then
                                local liveFrame = targetWin:frame()
                                if liveFrame and liveFrame.w > 0 and liveFrame.h > 0
                                    and not (liveFrame.w < frame.w * 0.6 and liveFrame.h < frame.h * 0.6) then
                                    effW, effH = liveFrame.w, liveFrame.h
                                end
                            end

                            -- 获取槽位位置
                            local sx, sy, sw, sh = EdgeDock.getSlotPosition(item.slotIndex, screen)

                            -- 计算窗口在槽位区域内的垂直居中位置
                            local winY = sy + (sh - effH) / 2
                            if winY < screen.y then
                                winY = screen.y
                            end
                            if winY + effH > screen.y + screen.h then
                                winY = screen.y + screen.h - effH
                            end

                            -- 保存到槽位
                            EdgeDock.setSlot(item.slotIndex, {
                                win = targetWin,
                                winId = targetWin:id(),
                                winTitle = item.winTitle or targetWin:title() or "",
                                originalFrame = frame,
                                mode = mode,  -- 布局属性：状态文件里有就用它（修正过尺寸时用重新识别的）
                                currentSize = {w = effW, h = effH},  -- 记录当前尺寸（saveWindowSize=false 时使用）
                                appName = item.appName,
                                isShowing = false,
                                hideTimer = nil,
                                slotY = sy,
                                slotHeight = sh,
                                winY = winY,
                                screenId = item.screenId,  -- 保留原屏幕信息
                            })

                            -- 隐藏窗口到屏幕右下角
                            local hideX = screen.x + screen.w - 1
                            local hideY = screen.y + screen.h - 1
                            setWinFrame(targetWin, hs.geometry.rect(hideX, hideY, effW, effH))

                            restoredCount = restoredCount + 1
                        else
                            print(prefix .. " [RESTORE_STATE]   槽位 " .. item.slotIndex .. " 恢复失败: 未找到匹配窗口 (" .. item.appName .. ")")
                        end
                    elseif app then
                        -- app 对象存在但不是有效的应用对象（例如可能是错误保存的 timer 对象）
                        print(prefix .. " [RESTORE_STATE]   槽位 " .. item.slotIndex .. " 恢复失败: 应用对象无效 (" .. item.appName .. ")，清理槽位")
                    else
                        print(prefix .. " [RESTORE_STATE]   槽位 " .. item.slotIndex .. " 恢复失败: 应用未运行 (" .. item.appName .. ")")
                    end

                    -- 微信主窗口可能刚启动/刚唤醒，窗口的 AX 标准状态尚未就绪，重试几次
                    if not targetWin and strictWeChatMain and attempt < 3 then
                        print(prefix .. " [RESTORE_STATE]   微信主窗口暂不可用，1 秒后重试 (" .. (attempt + 1) .. "/3)")
                        after(1, function()
                            doRestore(EdgeDock.resolveApp(item.appName, item.winId, item.winTitle), attempt + 1)
                        end)
                        return
                    end

                    -- 链式处理下一个槽位，避免同步阻塞主线程
                    processItem(idx + 1)
                end

                local app = EdgeDock.resolveApp(item.appName, item.winId, item.winTitle)
                if not app then
                    -- 尝试启动应用
                    print(prefix .. " [RESTORE_STATE]   尝试启动应用: " .. item.appName)
                    hs.application.launchOrFocus(item.appName)
                    -- 异步等待应用启动，不再 usleep 阻塞主线程
                    after(0.5, function()
                        app = EdgeDock.resolveApp(item.appName, item.winId, item.winTitle)
                        if app then
                            print(prefix .. " [RESTORE_STATE]   应用启动成功: " .. item.appName)
                        else
                            print(prefix .. " [RESTORE_STATE]   应用启动失败: " .. item.appName)
                        end
                        doRestore(app)
                    end)
                else
                    doRestore(app)
                end
            end

            processItem(1)
        end)
    end
end
