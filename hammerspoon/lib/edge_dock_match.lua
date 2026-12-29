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

    -- 失联路径中窗口或应用可能在枚举后随时退出。
    local function read(object, method)
        if not object or not object[method] then return nil end
        local ok, value = pcall(object[method], object)
        if ok then return value end
    end

    function EdgeDock.isMainWeChatSlot(item)
        return isWeChatAppName(item.appName) and isWeChatMainWindowTitle(item.winTitle)
            and (not item.bundleID or item.bundleID == EdgeDock.bundleMap.WeChat)
    end

    -- 有可靠的 bundle ID 时不再降级为同名匹配。旧格式按已知映射或完整应用名查找。
    function EdgeDock.matchesOwner(app, name, bundleID)
        local expected = bundleID or EdgeDock.bundleMap[name]
        if not expected then return read(app, "name") == name end
        local actual = read(app, "bundleID")
        if actual and actual ~= "" then return actual == expected end
        if read(app, "name") == name then return nil end -- 同名但暂时无法确认
        return false
    end

    -- hs.window.get 每次都会调用 allWindows。同一批失联槽位只枚举一次，不跨异步回调缓存。
    local function findWindow(id, batch)
        if batch and hs.window.allWindows then
            if not batch.byId then
                local ok, windows = pcall(hs.window.allWindows)
                batch.byId = {}
                if ok then
                    for _, candidate in ipairs(windows or {}) do
                        local key = read(candidate, "id")
                        if key then batch.byId[key] = candidate end
                    end
                end
            end
            return batch.byId[id]
        end
        local ok, win = pcall(hs.window.get, id)
        if ok then return win end
    end

    -- 系统会回收窗口 ID。只有应用也吻合时，才能直接用重新查到的对象操作窗口。
    function EdgeDock.windowById(appName, id, title, batch, bundleID)
        if type(id) ~= "number" or id <= 0 then return nil end
        local win = findWindow(id, batch)
        if not win or read(win, "id") ~= id then return nil end
        local owner = read(win, "application")
        if not EdgeDock.matchesOwner(owner, appName, bundleID) then return nil end
        if isWeChatAppName(appName) then
            local current = read(win, "title")
            if isWeChatMainWindowTitle(title) and (not bundleID or bundleID == EdgeDock.bundleMap.WeChat) then
                if not current or current == ""
                    or not isWeChatMainWindowTitle(current) then return nil end
            elseif current ~= title then
                -- 手动停靠的文章和聊天不能因同一应用复用了 ID 而变成主窗口。
                return nil
            end
        elseif title and title ~= "" and read(win, "title") ~= title then
            -- 同一进程也会复用 ID，只把所属应用交给调用者继续按原文档标题查找。
            return nil, owner
        end
        return win, owner
    end

    function EdgeDock.isAssigned(id, except)
        if not id or id <= 0 then return false end
        for _, slot in pairs(EdgeDock.slots) do
            if slot ~= except and slot.winId == id then return true end
        end
        return false
    end

    -- 同一批失联槽位往往属于同一个应用。每种身份只检查一次进程列表。
    local function matchingApps(name, bundleID, batch)
        local key = name .. "\0" .. (bundleID or "")
        if batch.matches and batch.matches[key] then return batch.matches[key] end
        if batch.apps == nil then
            local ok, list = pcall(hs.application.runningApplications)
            batch.apps = ok and type(list) == "table" and list or false
        end
        if not batch.apps then return end
        local matches = {}
        for _, app in ipairs(batch.apps) do
            local matched = EdgeDock.matchesOwner(app, name, bundleID)
            if matched then matches[#matches+1] = app
            elseif matched == nil then matches.uncertain = true end
        end
        batch.matches = batch.matches or {}
        batch.matches[key] = matches
        return matches
    end

    -- 第三个返回值表示无法确认应用的身份，调用者不能当作应用已退出而清槽或拉起进程。
    function EdgeDock.resolveApp(appName, winId, winTitle, batch, bundleID)
        local win, owner = EdgeDock.windowById(appName, winId, winTitle, batch, bundleID)
        if win then return owner, win end
        local matches = matchingApps(appName, bundleID, batch or {})
        if not matches then return nil, nil, true end
        if #matches == 0 then return nil, nil, matches.uncertain end
        if #matches == 1 then return matches[1] end
        -- 多个实例都持有同名文档时，枚举顺序无法判断原窗口。微信主窗口另有专门选择逻辑。
        if isWeChatAppName(appName) and isWeChatMainWindowTitle(winTitle)
            and (not bundleID or bundleID == EdgeDock.bundleMap.WeChat) then return matches[1] end
        if not winTitle or winTitle == "" then return nil, nil, true end
        local selected
        for _, app in ipairs(matches) do
            local windows = read(app, "allWindows")
            if not windows then return nil, nil, true end
            for _, candidate in ipairs(windows) do
                if read(candidate, "title") == winTitle then
                    if selected then return nil, nil, true end
                    selected = app
                    break
                end
            end
        end
        return selected, nil, not selected
    end

    -- 启动恢复只接受标准窗口，运行中重连还兼容休眠后的非标准窗口。
    local function candidates(app, reconnect, batch)
        if batch and batch.candidates and batch.candidates[app] then return batch.candidates[app] end
        local result, bestRank = {}, 0
        for _, win in ipairs(read(app, "allWindows") or {}) do
            local standard = read(win, "isStandard")
            if standard or (reconnect and standard == false) then
                local id = read(win, "id")
                local title = read(win, "title") or ""
                if id and id > 0 then
                    local rank = standard and 3 or (title ~= "" and 2 or 1)
                    if rank > bestRank then bestRank, result = rank, {} end
                    if rank == bestRank then
                        result[#result+1] = {win=win, id=id, title=title}
                    end
                end
            end
        end
        if batch then
            batch.candidates = batch.candidates or {}
            batch.candidates[app] = result
        end
        return result
    end

    local function selectWindow(item, app, reconnect, batch)
        if EdgeDock.isMainWeChatSlot(item) then return findWeChatMainWindow() end
        local list = candidates(app, reconnect, batch)
        local title = item.winTitle or ""
        local exact, exactCount = nil, 0
        -- 只要重新绑定，换屏重排就可能移动新窗口。标题片段不能确认文档身份。
        for _, c in ipairs(list) do
            if c.id == item.winId and (c.title == title or title == "") then return c.win end
            if title ~= "" and c.title == title then
                exact, exactCount = c.win, exactCount + 1
            end
        end
        if title == "" and #list == 1 then return list[1].win end
        if exactCount == 1 then return exact end
    end

    function EdgeDock.matchWindow(item, app, reconnect, batch)
        local win = selectWindow(item, app, reconnect, batch)
        local id = read(win, "id")
        if id and id > 0 and not EdgeDock.isAssigned(id, item) then return win, id end
    end

    function EdgeDock.tryReconnect(slot, resolvedApp, batch)
        if not slot or not slot.appName then return nil end
        -- 已按 ID 查找失败或 ID 无效，按标题选择同名实例即可。
        local app = resolvedApp or EdgeDock.resolveApp(slot.appName, nil, slot.winTitle, batch, slot.bundleID)
        if not app then return nil end
        local win, id = EdgeDock.matchWindow(slot, app, true, batch)
        if not win then return nil end
        slot.win, slot.winId = win, id
        slot.winTitle = read(win, "title") or slot.winTitle
        logReconnect("已重连 %s id=%d", slot.appName, id)
        return win
    end

    -- 定时器已按 ID 搜过一次时复用本轮结果（包括未找到），避免重复全量枚举。
    function EdgeDock.validateSlot(slotIndex, resolvedApp, resolvedWin, batch)
        local slot = EdgeDock.slots[slotIndex]
        if not slot then return nil end
        if not resolvedApp and EdgeDock.isSlotWindowAlive(slot) then return slot end
        EdgeDock.cancelPointerTimers(slot)
        local win = resolvedWin
        if not resolvedApp then
            resolvedApp, win = EdgeDock.resolveApp(slot.appName, slot.winId, slot.winTitle, batch, slot.bundleID)
            if not resolvedApp then return end
        end
        if win and not EdgeDock.isAssigned(slot.winId, slot) then
            local standard = read(win, "isStandard")
            if standard then slot.win = win end
            -- 休眠后可能暂时变成非标准窗口，保留记录，留待下一轮确认。
            if standard ~= nil then return slot, standard end
        end
        if EdgeDock.tryReconnect(slot, resolvedApp, batch) then return slot, true end
        logCheck("槽位 %d %s 暂时无法重新连接", slotIndex, slot.appName or "unknown")
    end
end
