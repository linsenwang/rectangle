-- Edge Dock 应用选择、窗口匹配和失效重连
local Feedback = require("feedback")
local logCheck = Feedback.logger("EdgeDock", "验证槽位")
local logReconnect = Feedback.logger("EdgeDock", "重连窗口")

return function(EdgeDock)
    -- 槽位窗口是否还活着：只用已缓存的窗口对象判断，不能调 hs.window.get(id)
    -- （那是一次全量 AX 枚举，实测 30-40 ms；这里约 60 µs）
    -- 已关闭的窗口对象 isStandard() 为 false 且 frame 尺寸为 0；
    -- 休眠后暂时变成非标准的窗口 frame 尺寸仍正常，不能当成已关闭
    local function checkWindow(win, winId)
        if winId and win:id() ~= winId then return false end
        if win:isStandard() then return true, true end
        local f = win:frame()
        return f ~= nil and f.w > 0 and f.h > 0, false
    end

    -- 第二个返回值表示是否标准窗口，供同一回调复用，避免重复访问 AX。
    function EdgeDock.isSlotWindowAlive(slot)
        local win = slot and slot.win
        if not win then return false end
        local ok, alive, standard = pcall(checkWindow, win, slot.winId)
        return ok and alive, standard
    end

    -- 解析槽位对应的应用实例
    -- 微信可能存在同名的第二实例（如 WeChat2，bundleID 不同），hs.application.get("WeChat")
    -- 可能拿到没有窗口的那个实例，导致后续 allWindows() 为空、找不到窗口。
    -- 这里优先返回「拥有目标窗口（winId 或标题匹配）」的那个实例。
    function EdgeDock.resolveApp(appName, winId, winTitle)
        local bundleID = EdgeDock.bundleMap[appName]
        local byBundle, byName = nil, nil

        -- 同名实例共用一次窗口查询。
        local win = winId and winId > 0 and hs.window.get(winId)
        local owner = win and win:application()
        local function hasTargetWindow(app)
            if owner and owner:pid() == app:pid() then return true end
            if winTitle and winTitle ~= "" then
                local ok, wins = pcall(function() return app:allWindows() end)
                if ok and wins then
                    for _, w in ipairs(wins) do
                        if w:title() == winTitle then
                            return true
                        end
                    end
                end
            end
            return false
        end

        for _, app in ipairs(hs.application.runningApplications()) do
            local okb, bid = pcall(function() return app:bundleID() end)
            local okn, name = pcall(function() return app:name() end)
            local isBundle = okb and bundleID and bid == bundleID
            local isName = okn and name == appName
            if isBundle or isName then
                if hasTargetWindow(app) then
                    return app, win
                end
                if isBundle and not byBundle then byBundle = app end
                if isName and not byName then byName = app end
            end
        end

        return byBundle or byName or hs.application.get(appName), win
    end

    -- 验证槽位窗口是否仍然有效（后台定时器使用）
    -- 定时器在判活失败后已按 ID 搜过一次，连同应用一起复用本轮查询结果（包括未找到）。
    function EdgeDock.validateSlot(slotIndex, resolvedApp, resolvedWin)
        local slot = EdgeDock.slots[slotIndex]
        if not slot then return nil end

        -- 快速路径：缓存的窗口对象还有效就不做 hs.window.get(id)（30-40 ms 全量 AX 枚举）
        if not resolvedApp and EdgeDock.isSlotWindowAlive(slot) then
            return slot
        end

        EdgeDock.cancelPointerTimers(slot)
        local oldWinId = slot.winId
        local appName = slot.appName or "unknown"

        -- 检查 winId 是否有效（不为 0 或 -1）
        if not oldWinId or oldWinId == 0 or oldWinId == -1 then
            logCheck("槽位 " .. slotIndex .. " " .. appName .. " winId=" .. tostring(oldWinId) .. " 无效，尝试重新连接…")
            -- winId 无效，尝试重新连接
            local reconnectedWin = EdgeDock.tryReconnect(slot, resolvedApp)
            if reconnectedWin then
                local newWinId = reconnectedWin:id()
                logCheck("槽位 " .. slotIndex .. " " .. appName .. " 重新连接成功，新 winId=" .. tostring(newWinId))
                slot.win = reconnectedWin
                slot.winId = newWinId
                return slot
            end
            logCheck("槽位 " .. slotIndex .. " " .. appName .. " 重新连接失败")
            return nil
        end

        -- 尝试通过 winId 获取窗口对象
        local win = resolvedWin
        if not resolvedApp then win = hs.window.get(oldWinId) end
        if win then
            -- 窗口仍然存在，检查是否和之前是同一个窗口对象
            local currentWinId = win:id()
            if currentWinId ~= oldWinId then
                logCheck("槽位 " .. slotIndex .. " " .. appName .. " winId 变化 " .. tostring(oldWinId) .. " → " .. tostring(currentWinId))
                slot.winId = currentWinId
            end

            -- 检查窗口是否是标准窗口
            if win:isStandard() then
                slot.win = win
                return slot
            else
                -- 窗口存在但不是标准窗口（可能是休眠后的临时状态）
                logCheck("槽位 " .. slotIndex .. " " .. appName .. " 窗口存在但非标准，可能是临时状态")
                -- 仍然返回 slot，但不更新 win（让定时器后续再试）
                return slot
            end
        else
            logCheck("槽位 " .. slotIndex .. " " .. appName .. " winId=" .. tostring(oldWinId) .. " 获取失败，尝试重新连接…")
        end

        -- winId 失效，尝试重新连接
        local reconnectedWin = EdgeDock.tryReconnect(slot, resolvedApp)
        if reconnectedWin then
            local newWinId = reconnectedWin:id()
            if newWinId and newWinId ~= 0 then
                logCheck("槽位 " .. slotIndex .. " " .. appName .. " 重新连接成功，新 winId=" .. tostring(newWinId))
                slot.win = reconnectedWin
                slot.winId = newWinId
                return slot
            else
                logCheck("槽位 " .. slotIndex .. " " .. appName .. " 重新连接成功但 winId 无效=" .. tostring(newWinId))
                -- 仍然返回 slot，等待下次验证
                slot.win = reconnectedWin
                return slot
            end
        end

        -- 窗口已关闭或无法重新连接
        logCheck("槽位 " .. slotIndex .. " " .. appName .. " 重新连接失败")
        return nil
    end

    -- 辅助函数：尝试重新连接窗口
    -- 注意：此函数只在确认能找到原窗口时才返回窗口，否则返回 nil
    function EdgeDock.tryReconnect(slot, resolvedApp)

        if not slot or not slot.appName then
            logReconnect("失败 槽位数据不完整")
            return nil
        end

        logReconnect("开始 app=" .. slot.appName .. " savedWinId=" .. tostring(slot.winId) .. " savedTitle=" .. tostring(slot.winTitle))

        -- 已按 ID 查找失败或 ID 无效，按标题选择同名实例即可。
        local app = resolvedApp or EdgeDock.resolveApp(slot.appName, nil, slot.winTitle)
        if not app then
            local bundleID = EdgeDock.bundleMap[slot.appName]
            if bundleID then
                app = hs.application.get(bundleID)
            end
        end

        if not app then
            logReconnect("失败 找不到应用 " .. slot.appName)
            return nil
        end

        -- 微信主窗口：只认主标题 + 主实例；找不到就返回 nil，
        -- 不用聊天/文章/小程序窗口兜底（否则会被部分匹配误连到 "WeChat (Window)"）
        if isWeChatAppName(slot.appName) and isWeChatMainWindowTitle(slot.winTitle) then
            local mainWin = findWeChatMainWindow()
            if mainWin then
                local newId = mainWin:id()
                slot.win = mainWin
                slot.winId = newId
                slot.winTitle = mainWin:title() or slot.winTitle
                logReconnect("微信主窗口 title=[" .. (mainWin:title() or "") .. "] newWinId=" .. tostring(newId))
                return mainWin
            end
            logReconnect("微信主窗口不存在，不退回聊天/小程序窗口")
            return nil
        end

        -- 获取应用的所有窗口
        local windows = app:allWindows()
        logReconnect("应用 " .. slot.appName .. " 找到 " .. #windows .. " 个窗口")

        if #windows == 0 then
            logReconnect("失败 应用 " .. slot.appName .. " 没有窗口")
            return nil
        end

        local candidates = {}
        local nonStandardCandidates = {}

        -- 收集所有窗口（包括非标准窗口作为备选）
        for _, win in ipairs(windows) do
            local title = win:title() or ""
            local id = win:id()
            if win:isStandard() then
                table.insert(candidates, {win = win, title = title, id = id, standard = true})
                logReconnect("标准窗口 id=" .. tostring(id) .. " title=[" .. title .. "] matchWinId=" .. tostring(id == slot.winId))
            else
                table.insert(nonStandardCandidates, {win = win, title = title, id = id, standard = false})
                logReconnect("非标准窗口 id=" .. tostring(id) .. " title=[" .. title .. "] matchWinId=" .. tostring(id == slot.winId))
            end
        end

        -- 如果没有标准窗口，尝试使用非标准窗口（休眠后某些窗口可能暂时变成非标准）
        if #candidates == 0 then
            logReconnect("警告 应用 " .. slot.appName .. " 没有标准窗口，尝试使用非标准窗口")
            if #nonStandardCandidates > 0 then
                -- 优先使用有标题且 id ~= 0 的非标准窗口（更可能是有效窗口）
                for _, cand in ipairs(nonStandardCandidates) do
                    if cand.title ~= "" and cand.id and cand.id ~= 0 then
                        table.insert(candidates, cand)
                    end
                end
                -- 其次使用有标题的（无论 id 是什么）
                if #candidates == 0 then
                    for _, cand in ipairs(nonStandardCandidates) do
                        if cand.title ~= "" then
                            table.insert(candidates, cand)
                        end
                    end
                end
                -- 如果没有有标题的，全部加入
                if #candidates == 0 then
                    candidates = nonStandardCandidates
                end
            end
        end

        if #candidates == 0 then
            logReconnect("失败 应用 " .. slot.appName .. " 没有任何可用窗口")
            return nil
        end

        local targetWin = nil

        -- 匹配策略1: 优先通过 winId 匹配（窗口仍然存在且 ID 未变）
        -- 这是休眠/唤醒后最常见的情况
        -- 注意：winId=-1 是占位符，表示需要重新查找
        if slot.winId and slot.winId ~= 0 and slot.winId ~= -1 then
            for _, cand in ipairs(candidates) do
                if cand.id == slot.winId then
                    targetWin = cand.win
                    logReconnect("成功（winId 匹配） " .. slot.appName .. " id=" .. tostring(slot.winId))
                    break
                end
            end
            if not targetWin then
                logReconnect("winId=" .. tostring(slot.winId) .. " 没有匹配到任何候选窗口")
            end
        else
            logReconnect("没有有效的 savedWinId （" .. tostring(slot.winId) .. "），跳过 winId 匹配")
        end

        -- 匹配策略2: 通过窗口标题匹配（ID 变化但标题相同）
        -- 只在 winId 匹配失败且标题不为空时尝试
        if not targetWin and slot.winTitle and slot.winTitle ~= "" then
            local titleMatches = {}
            for _, cand in ipairs(candidates) do
                -- 完全匹配
                if cand.title == slot.winTitle then
                    table.insert(titleMatches, cand)
                end
            end

            if #titleMatches == 1 then
                -- 只有一个匹配，认为是同一个窗口（标题唯一）
                targetWin = titleMatches[1].win
                logReconnect("成功（标题唯一匹配） " .. slot.appName .. " title=[" .. slot.winTitle .. "]")
            elseif #titleMatches > 1 then
                -- 多个窗口有相同标题，无法确定哪个是原来的
                -- 宁可不连接，也不要连错窗口
                logReconnect("失败 有 " .. #titleMatches .. " 个窗口标题相同，无法确定原窗口 [" .. slot.winTitle .. "]")
                return nil
            else
                -- 没有完全匹配，尝试部分匹配（休眠后标题可能变化，如 Weixin -> WeChat）
                logReconnect("完全匹配失败，尝试部分匹配 savedTitle=[" .. slot.winTitle .. "]")
                local partialMatches = {}
                -- 微信搜索窗口等不应被部分匹配误选（只放实际观察到的标题）
                local searchTitles = { ["WeChat (Window)"] = true }
                for _, cand in ipairs(candidates) do
                    -- 跳过已知的搜索/辅助窗口
                    if not searchTitles[cand.title] then
                        -- 部分匹配：保存的标题包含在候选标题中，或候选标题包含在保存的标题中
                        -- 或者两者有共同的前缀/子串（至少3个字符）
                        local savedLower = string.lower(slot.winTitle)
                        local candLower = string.lower(cand.title)
                        local isMatch = false

                        -- 互相包含
                        if string.find(candLower, savedLower, 1, true) or
                           string.find(savedLower, candLower, 1, true) then
                            isMatch = true
                        end

                        -- 或者应用名匹配（微信的特殊情况：Weixin/WeChat 都包含 Wei）
                        if not isMatch and slot.appName then
                            local appLower = string.lower(slot.appName)
                            if string.find(candLower, appLower, 1, true) or
                               string.find(appLower, candLower, 1, true) then
                                isMatch = true
                            end
                        end

                        if isMatch then
                            table.insert(partialMatches, cand)
                        end
                    end
                end

                if #partialMatches == 1 then
                    targetWin = partialMatches[1].win
                    logReconnect("成功（标题部分匹配） " .. slot.appName .. " saved=[" .. slot.winTitle .. "] found=[" .. partialMatches[1].title .. "]")
                elseif #partialMatches > 1 then
                    logReconnect("部分匹配也有多个结果，放弃匹配")
                else
                    logReconnect("标题匹配失败 没有窗口标题匹配 [" .. slot.winTitle .. "]")
                end
            end
        elseif not targetWin then
            logReconnect("跳过标题匹配 savedTitle=" .. tostring(slot.winTitle))
        end

        -- 匹配策略3: 如果应用只有一个窗口且原窗口没有标题
        -- 这种情况比较少见，需要谨慎处理
        if not targetWin and (not slot.winTitle or slot.winTitle == "") then
            if #candidates == 1 then
                targetWin = candidates[1].win
                logReconnect("成功（单窗口无标题） " .. slot.appName)
            else
                logReconnect("失败 应用有 " .. #candidates .. " 个窗口且原窗口无标题，无法确定")
                return nil
            end
        end

        if targetWin then
            local newId = targetWin:id()
            slot.win = targetWin
            slot.winId = newId
            logReconnect("最终成功 app=" .. slot.appName .. " newWinId=" .. tostring(newId))
            return targetWin
        end

        logReconnect("最终失败 app=" .. slot.appName .. " savedTitle=" .. tostring(slot.winTitle))
        return nil
    end
end
