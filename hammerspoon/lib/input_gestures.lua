-- Hammerspoon 适配层。把原始事件交给一个按压会话，再执行其返回的动作。
local cfg = GestureConfig
-- 仅在内存保留最近 12 次三指按压的判定，不采集按键内容、窗口、坐标。
local recentPresses = {}
local function recordPress(at, duration, gap, source, result)
    if #recentPresses == 12 then table.remove(recentPresses, 1) end
    recentPresses[#recentPresses+1] = {
        at=at, duration=duration, gap=gap, source=source, result=result,
    }
end
local training = cfg.drawings and cfg.learning and require("gesture_training").new()
local session = require("gesture_session").new(cfg, recordPress, training and training.recognize)
local actions = require("gesture_actions")
local trail = actions.trail()
local M = {recentPresses=recentPresses, training=training}
local event = hs.eventtap.event
local T, P = event.types, event.properties
local savedDown, sideDown, pendingRelease
local paused, stopped = true, false

local function bttRunning()
    return cfg.deferToBTT and #hs.application.applicationsForBundleID("com.hegenberg.BetterTouchTool") > 0
end

local function blocked(e)
    local f = e:getFlags()
    return f.cmd or f.ctrl or f.alt or f.shift or f.fn or (KeyboardLock and KeyboardLock.isLocked())
end

local function reset(inMouseEvent)
    session.reset()
    trail.clear()
    savedDown, sideDown, pendingRelease = nil, nil, nil
    if training then training.resetSession(inMouseEvent) end
end

local function pause(inMouseEvent)
    if M.listener:isEnabled() then M.listener:stop() end
    if paused then return end
    paused = true
    reset(inMouseEvent)
end

-- BTT 启动时，已拦下且尚未绘图的点击仍可完成配对。最多等到下次轮询。
local function pauseForBTT(inMouseEvent, newButton)
    local button = not pendingRelease and savedDown and session.pendingClickButton()
    if button and button ~= newButton and M.listener:isEnabled() then
        pendingRelease = button
        return
    end
    pause(inMouseEvent)
end

local phases = {
    [T.leftMouseDown]="down", [T.rightMouseDown]="down", [T.otherMouseDown]="down",
    [T.leftMouseDragged]="drag", [T.rightMouseDragged]="drag", [T.otherMouseDragged]="drag",
    [T.leftMouseUp]="up", [T.rightMouseUp]="up", [T.otherMouseUp]="up",
}
local buttons = {
    [T.leftMouseDown]=0, [T.leftMouseDragged]=0, [T.leftMouseUp]=0,
    [T.rightMouseDown]=1, [T.rightMouseDragged]=1, [T.rightMouseUp]=1,
}

local function handle(e)
    if paused then return false end
    local kind = e:getType()
    if pendingRelease then
        local phase = phases[kind]
        if not phase then return false end
        local button = buttons[kind] or e:getProperty(P.mouseEventButtonNumber)
        if button ~= pendingRelease or e:getProperty(P.eventSourceUserData) == actions.replayTag then return false end
        local down = savedDown
        pause(true)
        if phase == "down" then return false end
        if phase == "up" and blocked(e) then return true end
        return true,actions.emit("restore",e,down)
    end
    if kind == T.scrollWheel then return session.scroll() end
    local consume, action, now
    if kind == T.gesture then
        local touches = e:getTouches()
        if not touches or #touches == 0 then return false end
        now = e:timestamp()/1e9
        -- 未按下且禁用轻触时只需更新触点，跳过鼠标按键、修饰键和绘图查询。
        if not session.needsTouchState() then return session.touches(touches, now) end
        local held = e:getButtonState(0) and 0 or (e:getButtonState(1) and 1 or nil)
        if not held and cfg.threeFingerTap and cfg.drawings and (cfg.drawButton or 0)>1
            and e:getButtonState(cfg.drawButton) then held=cfg.drawButton end
        consume, action = session.touches(touches, now, held, blocked(e))
    else
        local phase = phases[kind]
        if not phase then return false end
        local button = buttons[kind] or e:getProperty(P.mouseEventButtonNumber)
        local arrow = cfg.button3Right and button == 3 and (not cfg.drawings or cfg.drawButton ~= 3)
        local previous
        if not arrow then
            if button > 1 and (not cfg.drawings or button ~= cfg.drawButton) then return false end
            local needed
            needed,previous = session.needsMouseState(phase,button)
            if not needed then return false end
        end
        if e:getProperty(P.eventSourceUserData) == actions.replayTag then return false end
        -- 轮询间隙发现 BTT 已启动时一并暂停后续事件，避免拖动被当成漏按下的绘图。
        if phase == "down" and bttRunning() then pauseForBTT(true,button) return false end
        if arrow then
            if phase == "down" and not blocked(e) then
                sideDown = true
                return true,actions.emit("arrow",e)
            elseif sideDown and phase == "up" then
                sideDown = false
                return true
            end
            return false
        end
        now = e:timestamp()/1e9
        local previousHeld = previous and e:getButtonState(previous)
        consume,action = session.mouse(phase,button,now,e:location(),blocked(e),previousHeld)
        if phase == "down" and consume then savedDown = e:copy() end
    end
    if cfg.showTrail then trail.update(session.path(),now) end
    local down = savedDown
    if action == "restore" or (phases[kind]=="up" and consume) then savedDown=nil end
    if action then
        if action~="replay" and action~="restore" and bttRunning() then pause(true) return consume end
        return consume,actions.emit(action,e,down)
    end
    return consume
end

M.listener = hs.eventtap.new({
    T.gesture, T.leftMouseDown, T.leftMouseUp, T.leftMouseDragged, T.scrollWheel,
    T.rightMouseDown, T.rightMouseDragged, T.rightMouseUp,
    T.otherMouseDown, T.otherMouseDragged, T.otherMouseUp,
}, handle)

local function sync()
    if stopped then return end
    if AppExclusions and AppExclusions.frontmost("gestures") then return pause() end
    if bttRunning() then return pauseForBTT() end
    local enabled = M.listener:isEnabled()
    -- 监听意外中断或移交中 BTT 已退出，丢弃可能缺失事件的半次操作。
    if pendingRelease or (not paused and not enabled) then reset() end
    if not enabled then M.listener:start() end
    paused = false
end

local unsubscribe = AppExclusions and AppExclusions.onChange("gestures", sync)
-- BTT 是菜单栏应用，后台启动时不一定发出 application.watcher 通知。
-- 定时查询也覆盖登录、唤醒和重启。动作发出前另查一次，封住切换间隙。
if cfg.deferToBTT then M.monitor = hs.timer.doEvery(0.5, sync) end
function M.stop()
    if stopped then return end
    paused, stopped = true, true
    if unsubscribe then unsubscribe() end
    if M.monitor then M.monitor:stop() end
    M.listener:stop()
    reset()
end
sync()
return M
