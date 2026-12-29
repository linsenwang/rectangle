-- Edge Dock 状态保存与异步恢复
local Feedback = require("feedback")
local logSave = Feedback.logger("EdgeDock", "保存状态")
local logRestore = Feedback.logger("EdgeDock", "恢复状态")

local StateFile = require("state_file")

return function(EdgeDock)
    local after = EdgeDock.after
    local pending  -- 延迟恢复期间尚未处理的原始记录，以槽位号为键
    local paused, deferred

    local function validId(id)
        return type(id) == "number" and id > 0 and id % 1 == 0
    end

    -- 同一应用也可能复用窗口 ID，不能让新文档继承旧文档的尺寸或取消它的恢复。
    local function sameWindow(item, slot)
        if not validId(slot.winId) or item.winId ~= slot.winId then return false end
        local expected = item.bundleID or EdgeDock.bundleMap[item.appName]
        if expected then
            if expected ~= slot.bundleID then return false end
        elseif item.appName ~= slot.appName then return false end
        return not item.winTitle or item.winTitle == "" or item.winTitle == slot.winTitle
            or (EdgeDock.isMainWeChatSlot(item) and EdgeDock.isMainWeChatSlot(slot))
    end

    local function reassigned(item)
        for _, slot in pairs(EdgeDock.slots) do
            if sameWindow(item, slot) then return true end
        end
        return false
    end

    -- 保存只记录当前绑定，失联时保留旧身份。枚举应用、重新匹配窗口交给验证和恢复流程。
    function EdgeDock.saveState()
        local state, previous = {}, nil
        for i = 1, EdgeDock.config.maxSlots do
            local slot = EdgeDock.slots[i]
            local queued = pending and pending[i]
            if queued and (slot or reassigned(queued)) then
                -- 等待期间用户已占用此槽，或已把窗口停到另一处。
                pending[i], queued = nil, nil
            end
            if queued then
                state[#state+1] = queued
            elseif slot then
                local id, title = slot.winId, slot.winTitle
                if validId(id) then
                    if EdgeDock.canOperate() then
                        local _, standard = EdgeDock.isSlotWindowAlive(slot)
                        if standard then
                            local ok, current = pcall(slot.win.title, slot.win)
                            if ok and type(current) == "string" and current ~= "" then
                                title, slot.winTitle = current, current
                            end
                        end
                    end
                else
                    -- 仅当槽位、应用和标题均未改变时沿用上次成功保存的 ID。
                    if not previous then
                        previous = {}
                        for _, item in ipairs(StateFile.read(EDGEDOCK_STATE_FILE) or {}) do
                            if type(item) == "table" and type(item.slotIndex) == "number" then
                                previous[item.slotIndex] = item
                            end
                        end
                    end
                    local old = previous[i]
                    id = old and old.appName == slot.appName and old.winTitle == title
                        and old.bundleID == slot.bundleID and validId(old.winId) and old.winId or -1
                end
                local f = slot.originalFrame
                state[#state+1] = {
                    slotIndex = i, appName = slot.appName, winTitle = title, winId = id,
                    bundleID = slot.bundleID, screenId = slot.screenId, mode = slot.mode,
                    originalFrame = {x = f.x, y = f.y, w = f.w, h = f.h},
                }
            end
        end

        local saved, err = StateFile.write(EDGEDOCK_STATE_FILE, state)
        if not saved then
            logSave("保存失败 " .. tostring(err))
            return false
        end
        logSave("已保存 " .. #state .. " 个窗口")
        return true
    end

    local function finite(n)
        return type(n) == "number" and n > -math.huge and n < math.huge
    end

    local function validRecord(item)
        if type(item) ~= "table" or not validId(item.slotIndex)
            or item.slotIndex > EdgeDock.config.maxSlots
            or type(item.appName) ~= "string" or item.appName == ""
            or (item.bundleID ~= nil and (type(item.bundleID) ~= "string" or item.bundleID == ""))
            or (item.winTitle ~= nil and type(item.winTitle) ~= "string")
            or (item.winId ~= nil and not finite(item.winId)) then return false end
        local f = item.originalFrame
        return type(f) == "table" and finite(f.x) and finite(f.y)
            and finite(f.w) and f.w > 0 and finite(f.h) and f.h > 0
    end

    -- 按保存的属性重建目标；历史上由临时小窗口生成的属性，优先用现有可信模式纠正。
    local function restoreGeometry(item, win, screen, display)
        local f = item.originalFrame
        local frame = hs.geometry.rect(f.x, f.y, f.w, f.h)
        local mode = type(item.mode) == "table" and item.mode or nil
        if WindowProfile and WindowProfile.isImplausibleMode then
            if not mode and WindowProfile.captureDock then mode = WindowProfile.captureDock(win, frame) end
            if WindowProfile.isImplausibleMode(mode) then
                local trusted = WindowProfile.getMode(win)
                if not WindowProfile.isTrustedMode(trusted)
                    and EdgeDock.isMainWeChatSlot(item) then
                    trusted = defaultWeChatDockMode()
                end
                if WindowProfile.isTrustedMode(trusted) then mode = trusted end
            end
            if mode then frame = layoutFrameFor(mode, screen, win, display) or frame end
        end
        return frame, mode
    end

    -- 应用启动过程中的临时小尺寸不能覆盖已记录的目标。
    local function restoreSize(frame, live)
        if not EdgeDock.config.saveWindowSize and live
            and not (live.w < frame.w*0.6 and live.h < frame.h*0.6) then
            return live.w, live.h
        end
        return frame.w, frame.h
    end

    -- 热重载后的首秒里，用户可能已经换槽。隐藏点不能覆盖停靠前的真实位置。
    function EdgeDock.pendingGeometry(slot, screen, display, live)
        if not pending then return end
        for _, item in pairs(pending) do
            if sameWindow(item, slot) then
                local frame, mode = restoreGeometry(item, slot.win, screen, display)
                local w, h = restoreSize(frame, live)
                return hs.geometry.rect(frame.x, frame.y, w, h), mode
            end
        end
    end

    local function restoreWindow(item, win, id, batch)
        local screen, display = EdgeDock.getSlotScreenFrame(item, batch)
        if not screen then return false end
        local frame, mode = restoreGeometry(item, win, screen, display)
        local live = EdgeDock.readFrame(win)
        local w, h = restoreSize(frame, live)
        local index = item.slotIndex
        local target = hs.geometry.rect(screen.x + screen.w - 1, screen.y + screen.h - 1, w, h)
        EdgeDock.setSlot(index, {
            win=win, winId=id, winTitle=item.winTitle or win:title() or "",
            originalFrame=frame, mode=mode, currentSize={w=w,h=h},
            appName=item.appName, bundleID=item.bundleID, isShowing=false, screenId=item.screenId,
        })
        if not live or live.x ~= target.x or live.y ~= target.y or live.w ~= w or live.h ~= h then
            local ok, moved = pcall(setWinFrame, win, target, nil, live)
            if not ok or not moved then
                EdgeDock.setSlot(index, nil)
                return false
            end
        end
        if mode and WindowProfile and WindowProfile.tags then WindowProfile.tags[id] = mode end
        return true
    end

    -- 返回本次是否成功和重试前需等待的秒数。重试期间重新核对槽位，不抢占手动操作。
    local function attemptRestore(item, attempt, batch)
        if EdgeDock.slots[item.slotIndex] then return false end
        local app, win, uncertain = EdgeDock.resolveApp(item.appName, item.winId, item.winTitle, batch, item.bundleID)
        if uncertain then return false end
        if not app and attempt == 0 then
            if not EdgeDock.autoReopenEnabled(item.appName) then return false end
            local bundle = item.bundleID or EdgeDock.bundleMap[item.appName]
            if bundle then
                hs.application.launchOrFocusByBundleID(bundle)
            else
                hs.application.launchOrFocus(item.appName)
            end
            return false, 0.5
        end
        if app then
            local id = item.winId
            if not win or not win:isStandard() then
                win, id = EdgeDock.matchWindow(item, app, false, batch)
            end
            if win and not EdgeDock.isAssigned(id) then return restoreWindow(item, win, id, batch) end
        end
        if attempt < 3 and EdgeDock.isMainWeChatSlot(item) then
            return false, 1
        end
        return false
    end

    -- 锁屏时不轮询，也不启动应用。解锁或唤醒补检后，从当前记录继续。
    function EdgeDock.resumeRestore()
        if paused and EdgeDock.canRestore() then
            after(0.3, paused)
            paused = nil
        end
    end

    function EdgeDock.cancelRestore()
        pending, paused = nil, nil
        if deferred then
            EdgeDock.recoverHiddenWindows(deferred)
            deferred = nil
        end
    end

    -- 标题找回的窗口可能换了 ID。只更新本轮成功恢复且未被手动换走的记录，
    -- 避免下一次重载重新匹配，也不能以当前槽位表覆盖本次暂未恢复的记录。
    local function saveNewIds(updates)
        local state = StateFile.read(EDGEDOCK_STATE_FILE)
        if not state then return end
        local changed
        for _, item in ipairs(state) do
            local update = validRecord(item) and updates[item.slotIndex]
            if update and EdgeDock.slots[item.slotIndex] == update.slot and item.winId == update.old.winId
                and item.appName == update.old.appName and item.winTitle == update.old.winTitle
                and item.bundleID == update.old.bundleID then
                item.winId, changed = update.slot.winId, true
            end
        end
        if changed then
            local ok, err = StateFile.write(EDGEDOCK_STATE_FILE, state)
            if not ok then logSave("更新窗口 ID 失败 " .. tostring(err)) end
        end
    end

    function EdgeDock.restoreState(startup)
        EdgeDock.cancelRestore()
        local state, err = StateFile.read(EDGEDOCK_STATE_FILE)
        local items, run = {}, {}
        local waiting = startup and {} or nil
        for _, item in ipairs(state or {}) do
            if validRecord(item) and not run[item.slotIndex] then
                run[item.slotIndex] = item
                items[#items+1] = item
                if waiting and validId(item.winId) then waiting[item.winId] = true end
            end
        end
        if startup then deferred = EdgeDock.recoverHiddenWindows(nil, next(waiting) and waiting) end
        pending, paused = run, nil
        EdgeDock._startupComplete = #items == 0
        if #items == 0 then
            pending = nil
            if err then logRestore(err) end
            return
        end

        local index, attempt, restored, updates = 1, 0, 0, nil
        local function process()
            if pending ~= run then return end
            if not EdgeDock.canRestore() then
                paused = process
                return
            end
            local batch = items[index+1] and {} or nil
            while items[index] do
                local item = items[index]
                if run[item.slotIndex] then
                    local ok, moved, delay = pcall(attemptRestore, item, attempt, batch)
                    if not ok then
                        logRestore("槽位 %d 暂时无法恢复，继续检查其他槽位", item.slotIndex)
                    elseif delay then
                        attempt = attempt + 1
                        after(delay, process)
                        return
                    elseif moved then
                        restored = restored + 1
                        local slot = EdgeDock.slots[item.slotIndex]
                        if slot.winId ~= item.winId then
                            updates = updates or {}
                            updates[item.slotIndex] = {old=item, slot=slot}
                        end
                    end
                    run[item.slotIndex] = nil
                end
                index, attempt = index + 1, 0
            end
            EdgeDock.cancelRestore()
            EdgeDock._startupComplete = true
            if updates then saveNewIds(updates) end
            logRestore("已恢复 %d/%d 个窗口", restored, #items)
            EdgeDock.refreshBars()
            if restored > 0 then notify("Edge Dock", "已恢复 " .. restored .. " 个窗口") end
        end
        after(1, process)
    end
end
