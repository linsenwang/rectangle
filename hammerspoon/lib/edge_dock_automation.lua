-- ============================================
-- 自动停靠：应用打开时自动停靠到指定槽位
-- ============================================

-- 使用 config.lua 中的自动停靠配置

local log = require("feedback").logger("EdgeDock", "自动停靠")

-- 微信主窗口只认下面几个标题：
-- 微信 4.x 的聊天/文章窗口标题可能是 "WeChat (Window)"，小程序窗口标题是小程序名，
-- 自动停靠一律不碰，避免把聊天/小程序窗口贴到槽位。
local WECHAT_BUNDLE_ID = EdgeDock.bundleMap.WeChat
-- 唤醒/显示器重排时微信窗口可能十几秒都取不到，10 秒会过早放弃；
-- 超时后没有后续事件再触发停靠，所以这里留足恢复时间。
local WECHAT_REOPEN_TIMEOUT = 60
local WECHAT_POLL_INTERVAL = 0.5

-- 等待微信主窗口重新打开的轮询计时器（同一时间只允许一个）
local wechatReopenTimer = nil
local reopeningSlot

local after = EdgeDock.after

-- 持久化记录允许缺标题的旧格式。实际窗口必须明确显示主标题。
local function mainTitle(win)
    local ok, title = pcall(win.title, win)
    if ok and title and title ~= "" and isWeChatMainWindowTitle(title) then return title end
end

-- 只处理真正的微信主程序（com.tencent.xinWeChat），排除同名的第二实例 WeChat2
local function isMainWeChatApp(appObj)
    if not appObj then return true end
    local ok, bundleID = pcall(function() return appObj:bundleID() end)
    return ok and bundleID == WECHAT_BUNDLE_ID
end

-- 系统可能复用 ID，隐藏中的窗口还要核对实际位置。
local function availableId(win, targetSlot)
    local ok, id = pcall(win.id, win)
    if not ok or not id or id <= 0 then return end
    for i, slot in pairs(EdgeDock.slots) do
        if slot.winId == id and EdgeDock.isSlotWindowAlive(slot)
            and (i ~= targetSlot or slot.isShowing
                or EdgeDock.isHiddenFrame(EdgeDock.readFrame(win), EdgeDock.getSlotScreenFrame(slot))) then
            return
        end
    end
    return id
end

local mainSlot = EdgeDock.isMainWeChatSlot

-- 稳定且不是「自由/居中」的异常小比例才停靠；
-- 如果一直不可信，最终超时也会继续（后面 resolveDockLayout / 默认 mode 会兜底）
local function acceptableFrame(win, frame)
    if not (WindowProfile and WindowProfile.isImplausibleMode) then return true end
    local ok, plausible = pcall(function()
        local screen = screenForWindowFrame(win, frame)
        if not screen then return true end
        local mode = detectLayoutModeForFrame(frame, screen:frame(), win, screen)
        return not WindowProfile.isImplausibleMode(mode)
    end)
    return not ok or plausible
end

-- 最多取 12 次样本。目标已改变时先退出，避免对刚失效的窗口继续做 AX 查询。
local function whenFrameStable(win, current, done)
    local x, y, w, h
    local remaining = 12
    local function sample()
        if not EdgeDock.canOperate() or not current() then return done(false) end
        local ok, standard = pcall(win.isStandard, win)
        local f = ok and standard and EdgeDock.readFrame(win)
        if not f then return done(false) end
        remaining = remaining - 1
        if remaining == 0 or (x and math.abs(f.x - x) < 1 and math.abs(f.y - y) < 1
                and math.abs(f.w - w) < 1 and math.abs(f.h - h) < 1 and acceptableFrame(win, f)) then
            return done(true)
        end
        x, y, w, h = f.x, f.y, f.w, f.h
        after(0.2, sample)
    end
    sample()
end

local function stopWeChatReopenWait()
    if reopeningSlot then
        reopeningSlot.reopening = nil
        reopeningSlot = nil
    end
    if wechatReopenTimer then
        AutoPolicy.async.cancel(wechatReopenTimer)
        wechatReopenTimer = nil
    end
end

EdgeDock.stopWeChatReopenWait = stopWeChatReopenWait

-- 通过 LaunchServices 的 reopen 事件重新打开微信主窗口
-- （等价于点 Dock 图标；应用还在运行但窗口被关掉时，会重新创建主窗口）
local function reopenWeChatMainWindow()
    log("微信没有主窗口，尝试重新打开主窗口")
    AutoPolicy.async.run("/usr/bin/open", {"-b", WECHAT_BUNDLE_ID}, function(code)
        if code ~= 0 then log("微信主窗口打开失败 exit=" .. tostring(code)) end
    end)
end

-- 在原槽位上接回主窗口。保留原位置和显示器，避免把重开时的临时坐标写入状态文件。
local function attachMain(index, slot, win, preview)
    if EdgeDock.slots[index] ~= slot or not EdgeDock.canOperate() then return false end
    local ok, id = pcall(win.id, win)
    if not ok or not id or id <= 0 or EdgeDock.isAssigned(id, slot) then return false end
    local title = mainTitle(win)
    if not title then return false end
    EdgeDock.cancelPointerTimers(slot)
    slot.win, slot.winId, slot.winTitle = win, id, title
    if slot.mode and WindowProfile and WindowProfile.isTrustedMode and WindowProfile.isTrustedMode(slot.mode) then
        local frame, display = EdgeDock.getSlotScreenFrame(slot)
        local target = frame and layoutFrameFor(slot.mode, frame, win, display)
        if target then
            slot.originalFrame = target
            slot.currentSize = {w=target.w, h=target.h}
        end
        WindowProfile.tags[id] = slot.mode
    end
    -- 已找回主窗口，定位暂时失败也要保留绑定，下次悬停时可重试。
    slot.isShowing, slot.lastWinFrame = false, nil
    if preview and EdgeDock.isMouseOverSlot(index) then
        EdgeDock.showPreview(index)
    else
        EdgeDock.hideWindow(index)
    end
    EdgeDock.refreshBars()
    EdgeDock.saveState()
    return true
end

local function dockWeChatMainWindow(win, targetSlot)
    if not win or not availableId(win, targetSlot) then return false end
    local previous = EdgeDock.slots[targetSlot]
    if previous and not mainSlot(previous) then return false end

    local function doDock(ready)
        -- 窗口仍在变化时保留原绑定。等待中手动停靠或解除停靠的操作优先。
        local id = ready and availableId(win, targetSlot)
        if not id then return end
        if previous then
            if EdgeDock.isSlotWindowAlive(previous) and previous.winId ~= id then return end
            attachMain(targetSlot, previous, win, true)
        elseif mainTitle(win) then
            EdgeDock.dockWindow(win, targetSlot, {autoPeek = true, recoverOffscreen = true})
        end
    end

    whenFrameStable(win, function() return EdgeDock.slots[targetSlot] == previous end, doDock)
    return true
end

-- 重开窗口稳定前保留原槽位。中途关闭、手动换槽、休眠或旧定时器回调都不能丢掉恢复目标。
local function startDockWhenWeChatMainAppears(targetSlot, preserved)
    stopWeChatReopenWait()
    if preserved then
        reopeningSlot = preserved
        preserved.reopening = true
    end

    local waited = 0
    wechatReopenTimer = AutoPolicy.async.every(WECHAT_POLL_INTERVAL, function()
        if not EdgeDock.canOperate() then
            stopWeChatReopenWait()
            return
        end
        waited = waited + WECHAT_POLL_INTERVAL
        if findWeChatMainWindow() then
            local pending = wechatReopenTimer
            AutoPolicy.async.cancel(pending)
            after(0.5, function()
                if wechatReopenTimer ~= pending then return end
                local win = EdgeDock.canOperate() and findWeChatMainWindow()
                if not win then stopWeChatReopenWait() return end
                if not preserved then
                    stopWeChatReopenWait()
                    dockWeChatMainWindow(win, targetSlot)
                    return
                end
                whenFrameStable(win, function() return wechatReopenTimer == pending end, function(ready)
                    if wechatReopenTimer ~= pending then return end
                    stopWeChatReopenWait()
                    if ready then attachMain(targetSlot, preserved, win, true) end
                end)
            end)
        elseif waited >= WECHAT_REOPEN_TIMEOUT then
            stopWeChatReopenWait()
            log("等待微信主窗口超时（" .. WECHAT_REOPEN_TIMEOUT .. " 秒）")
        end
    end)
end

-- @param dockExisting 主窗口已经存在时是否直接停靠
--   true  - 启动/窗口新建：直接停靠
--   false - 应用重新激活：只在主窗口不存在（被误关）时重开，不打断正在使用的窗口
local function autoDockWeChat(dockExisting, appName)
    local targetSlot = EdgeDock.autoSlot(appName)
    if not targetSlot or wechatReopenTimer then return end
    local canReopen = EdgeDock.autoReopenEnabled(appName)
    if not dockExisting and not canReopen then return end

    local mainWin = findWeChatMainWindow()
    if mainWin then
        if not dockExisting then
            return
        end
        dockWeChatMainWindow(mainWin, targetSlot)
        return
    end

    if not canReopen then return end
    local slot = EdgeDock.slots[targetSlot]
    if slot then
        if mainSlot(slot) then EdgeDock.recoverSlotWindow(targetSlot) end
        return
    end

    reopenWeChatMainWindow()
    startDockWhenWeChatMainAppears(targetSlot)
end

-- 供 Edge Dock 调用：鼠标停在槽位上时发现窗口已经关闭，
-- 立即重开主窗口并贴边，而不是等 5 秒一次的校验定时器
function EdgeDock.recoverSlotWindow(slotIndex, preview)
    local slot = EdgeDock.slots[slotIndex]
    -- 手动停靠的文章、聊天和小程序窗口不在这里重开。
    if not EdgeDock.canOperate() or not slot or not mainSlot(slot) then return false end

    -- 只处理主微信实例的槽位（手动停靠 WeChat2 的窗口不在这里重开）
    if slot.win then
        local ok, bundleID = pcall(function()
            local app = slot.win:application()
            return app and app:bundleID()
        end)
        if ok and bundleID and bundleID ~= WECHAT_BUNDLE_ID then
            return false
        end

        local okTitle, title = pcall(function() return slot.win:title() end)
        if okTitle and title and title ~= "" and not isWeChatMainWindowTitle(title) then
            return false
        end
    end

    -- 已经在等待重开了
    if wechatReopenTimer then
        return true
    end

    local mainWin = findWeChatMainWindow()
    if mainWin then return attachMain(slotIndex, slot, mainWin, preview) end

    if not EdgeDock.autoReopenEnabled(slot.appName) then return false end
    log("槽位 " .. slotIndex .. " 暂时找不到微信主窗口，重新打开并等待恢复")

    -- 等待期间保留槽位记录和 originalFrame：窗口可能只是唤醒后暂时取不到，
    -- 立刻清槽会让 bar 消失，恢复超时后也没有入口再重试。
    EdgeDock.cancelPointerTimers(slot)
    slot.isShowing = false
    slot.centeredPaused = false
    slot.lastPreviewCheck = nil
    -- 绑定和持久化信息尚未变化，窗口稳定接回后再写入一次。
    reopenWeChatMainWindow()
    startDockWhenWeChatMainAppears(slotIndex, slot)
    return true
end

-- 应用启动监听器（自动停靠）
local function onApplication(appName, eventType, appObj)
    if eventType == hs.application.watcher.launched then
        local targetSlot = EdgeDock.autoSlot(appName)
        if not targetSlot then
            return
        end

        -- 微信：只认主窗口，启动后等窗口创建完成再贴边
        if isWeChatAppName(appName) then
            if not isMainWeChatApp(appObj) then
                log("忽略非主微信实例")
                return
            end
            log("WeChat 启动，等待主窗口创建…")
            after(1.5, function()
                if EdgeDock.canOperate() then autoDockWeChat(true, appName) end
            end)
            return
        end

        -- 其它应用保持原有逻辑：槽位空闲时停靠第一个标准窗口
        if EdgeDock.slots[targetSlot] then
            log(appName .. " 启动，但槽位 " .. targetSlot .. " 已被占用")
            return
        end

        log(appName .. " 启动，等待窗口创建…")

        after(1.5, function()
            if not EdgeDock.canOperate() or EdgeDock.slots[targetSlot] then return end
            -- 同名进程可能拥有完全不同的窗口，只使用发出本次启动事件的实例。
            local app = appObj or EdgeDock.resolveApp(appName)
            if not app or not EdgeDock.matchesOwner(app, appName) then
                log("无法获取应用 " .. appName)
                return
            end

            local target
            local ok, windows = pcall(app.allWindows, app)
            if not ok or not windows then return end
            for _, win in ipairs(windows) do
                local read, standard = pcall(win.isStandard, win)
                if read and standard then
                    target = win
                    break
                end
            end

            if not target then
                log(appName .. " 没有可停靠的窗口")
                return
            end

            if EdgeDock.dockWindow(target, targetSlot, {autoPeek = true}) then
                log("将 " .. appName .. " 停靠到槽位 " .. targetSlot)
            end
        end)

    elseif eventType == hs.application.watcher.activated then
        -- 微信窗口被误关后重新激活应用时，尝试重开主窗口并贴边。
        -- 主窗口还在（停靠中或正在显示）时不做任何事。
        if not isWeChatAppName(appName) then return end
        if not EdgeDock.autoSlot(appName) then return end
        if not isMainWeChatApp(appObj) then return end
        autoDockWeChat(false, appName)
    end
end

-- 兜底监听：微信主窗口被重新创建时（启动 / 误关后点 Dock 图标回来）自动贴边
local function onWindow(win)
    local okApp, app = pcall(function() return win:application() end)
    if not okApp or not app then return end
    local okBundle, bundleID = pcall(function() return app:bundleID() end)
    if not okBundle or bundleID ~= WECHAT_BUNDLE_ID then return end

    if not mainTitle(win) then return end

    local okName, name = pcall(app.name, app)
    local targetSlot = EdgeDock.autoSlot(okName and name or "WeChat")
    if not targetSlot then return end

    -- 等窗口完成布局再贴边
    after(0.8, function()
        -- 重开流程的轮询会负责停靠，这里不重复处理
        if wechatReopenTimer or not EdgeDock.canOperate() then return end
        local mainWin = findWeChatMainWindow()
        if mainWin then
            dockWeChatMainWindow(mainWin, targetSlot)
        end
    end)
end

-- 停止后重新启动会创建新的监听器。队列里迟到的旧事件不能作用于新会话。
function EdgeDock.startAutomation()
    if EdgeDock.autoDockWatcher then return end
    local watcher
    watcher = hs.application.watcher.new(function(...)
        if EdgeDock.autoDockWatcher == watcher and EdgeDock.canOperate() then onApplication(...) end
    end)
    EdgeDock.autoDockWatcher = watcher
    local filter = hs.window.filter.new({"WeChat", "Weixin", "微信"})
    EdgeDock.autoDockWindowFilter = filter
    filter:subscribe(hs.window.filter.windowCreated, function(win)
        if EdgeDock.autoDockWindowFilter == filter and EdgeDock.canOperate() then onWindow(win) end
    end)
    watcher:start()
    log("已启动")
end

EdgeDock.findWeChatMainWindow = findWeChatMainWindow
EdgeDock.startAutomation()
