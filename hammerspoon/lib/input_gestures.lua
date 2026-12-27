local cfg = GestureConfig
local M = {}
local recognizer = require("gesture_recognizer")
local tap = require("trackpad_gestures").new(cfg)
local event = hs.eventtap.event
local T, P = event.types, event.properties
local replayTag = 0x47535452
local right = cfg.drawButton == 1
local down = right and T.rightMouseDown or T.otherMouseDown
local drag = right and T.rightMouseDragged or T.otherMouseDragged
local up = right and T.rightMouseUp or T.otherMouseUp

local keys = {
    close = {{"cmd"}, "w"},
    switch = {{"cmd"}, "tab"},
    d = {{"ctrl","shift"}, "d"},
    z = {{"shift","cmd"}, "f"},
    arrow = {{}, "right"},
}

local function actions(name, pos)
    if name == "cmdClick" then
        return {event.newMouseEvent(T.leftMouseDown, pos, {"cmd"}),
                event.newMouseEvent(T.leftMouseUp, pos, {"cmd"})}
    end
    -- 显式传入全部修饰键，避免多修饰键组合被 newKeyEventSequence 截断。
    local mods, key = table.unpack(keys[name])
    local press = event.newKeyEvent(mods, key, true)
    local release = event.newKeyEvent(mods, key, false)
    if name == "switch" then
        return {event.newKeyEvent("cmd", true):setFlags({cmd=true}), press, release,
                event.newKeyEvent("cmd", false):setFlags({})}
    end
    return {press, release}
end

local function bttRunning()
    return cfg.deferToBTT and #hs.application.applicationsForBundleID("com.hegenberg.BetterTouchTool") > 0
end

local function blocked(e)
    local f = e:getFlags()
    return f.cmd or f.ctrl or f.alt or f.shift or f.fn or (KeyboardLock and KeyboardLock.isLocked())
end

local stroke, sideDown, heldLeft
local function clear()
    if stroke then
        if stroke.canvas then stroke.canvas:delete() end
        stroke.timer:stop()
        stroke = nil
    end
end

-- 每帧最多更新一次。画布不接收鼠标事件，松键或超时就销毁。
local function preview(s, now, points)
    if not cfg.showTrail or now - s.lastFrame < 1/60 then return end
    s.lastFrame = now
    if not s.canvas then
        s.frame = hs.mouse.getCurrentScreen():fullFrame()
        s.canvas = hs.canvas.new(s.frame):level(hs.canvas.windowLevels.overlay)
        s.canvas:clickActivating(false)
        s.canvas:canvasMouseEvents(false, false, false, false)
        s.canvas:show()
    end
    local coords = {}
    for i,p in ipairs(points or s.points) do
        coords[i] = {x=p.x-s.frame.x, y=p.y-s.frame.y}
    end
    s.canvas[1] = {
        type="segments", action="stroke", coordinates=coords,
        strokeWidth=3, strokeColor={red=0.12, green=0.54, blue=1, alpha=0.90},
    }
end

local function releasePress(e)
    if not cfg.threeFingerTap or not tap.release(e:timestamp()/1e9) then return end
    if not blocked(e) and not bttRunning() then return actions("close") end
end

local pad, recentLeft
local function beginStroke(e, left, passed)
    clear()
    stroke = {
        down=e:copy(), points={e:location()}, lastFrame=0, left=left, passed=passed,
        touchClick=cfg.threeFingerTap and tap.press(e:timestamp()/1e9),
        timer=hs.timer.doAfter(5, clear),
    }
end

local function addPoint(points, p)
    local prev = points[#points]
    if (p.x-prev.x)^2 + (p.y-prev.y)^2 < 4 then return false end
    points[#points+1] = p
    return (p.x-points[1].x)^2 + (p.y-points[1].y)^2 >= 6^2
end

-- 有些双指按压只产生滚动事件，指针不动。此时用移动幅度较大的那根手指补足轨迹。
local function trackPad(touches, now, e)
    local count = 0
    for _,t in ipairs(touches) do
        if t.touching and t.type=="indirect" and not t.resting then count=count+1 end
    end
    if count >= 3 then
        pad, recentLeft = nil, nil
        if stroke and stroke.left and not stroke.moved then
            if not stroke.passed then heldLeft=stroke.down end
            clear()
        end
        return
    end
    if count==2 then
        pad=now
        -- 按键事件与触点帧有时颠倒。已放行的按下事件必须配对放行松开。
        if not stroke and recentLeft and now-recentLeft:timestamp()/1e9 <= 0.065
            and e:getButtonState(0) and not blocked(e) and not bttRunning() then
            beginStroke(recentLeft,true,true)
            recentLeft=nil
        end
    else
        pad=nil
    end
    local s=stroke
    if not s or s.cancelled or s.touchClick or s.moved or count==0 then return end
    if count==2 then s.origins=s.origins or {} end
    if not s.origins then return end
    local best,delta=0,nil
    for _,t in ipairs(touches) do
        local p,id=t.normalizedPosition,t.identity
        if t.touching and p and id and not t.resting then
            local a=s.origins[id] or p
            s.origins[id]=a
            local dx,dy=(p.x-a.x)*1200,(a.y-p.y)*780
            if (not s.finger or s.finger==id) and dx*dx+dy*dy>=best then
                best,delta=dx*dx+dy*dy,{x=s.points[1].x+dx,y=s.points[1].y+dy,id=id}
            end
        end
    end
    if delta and (s.finger or best>=12^2) then
        s.finger=delta.id
        s.padPoints=s.padPoints or {s.points[1]}
        addPoint(s.padPoints,delta)
        if #s.padPoints>600 then s.cancelled=true return end
        preview(s,now,s.padPoints)
    end
end

local function handle(e)
    local kind = e:getType()
    if kind == T.gesture then
        local touches = e:getTouches()
        if touches and #touches > 0 then
            local now = e:timestamp()/1e9
            if cfg.drawings and right then trackPad(touches,now,e) end
            if cfg.threeFingerTap then
                local pressed = e:getButtonState(0) or e:getButtonState(1)
                local tapped = tap.update(touches, now, blocked(e) or (stroke and stroke.moved), pressed)
                if stroke and (tapped or tap.press(now)) then stroke.touchClick = true end
                if tapped and not bttRunning() then return false, actions("close") end
            end
        end
        return false
    end
    if e:getProperty(P.eventSourceUserData) == replayTag then return false end
    if kind == T.leftMouseDown then
        heldLeft, recentLeft = nil, nil
        if cfg.threeFingerTap and not blocked(e) and tap.press(e:timestamp()/1e9) then
            heldLeft = e:copy()
            return true
        end
        if right and cfg.drawings and not stroke and not blocked(e) then
            if pad and e:timestamp()/1e9-pad < 0.12 and not bttRunning() then
                beginStroke(e,true,false)
                return true
            end
            recentLeft=e:copy()
        end
        return false
    elseif stroke and stroke.left and (kind == T.leftMouseUp or kind == T.leftMouseDragged) then
        kind = kind == T.leftMouseUp and up or drag
    elseif kind == T.leftMouseUp then
        recentLeft = nil
        local suppress = heldLeft ~= nil
        heldLeft = nil
        return suppress, releasePress(e)
    elseif kind == T.scrollWheel then
        -- 双指按住绘图时可能夹带惯性滚动，避免丢弃已经画好的整条线。
        tap.cancel()
        return stroke ~= nil
    elseif kind == T.leftMouseDragged then
        recentLeft = nil
        if heldLeft and tap.pending(e:timestamp()/1e9) then
            local a, b = heldLeft:location(), e:location()
            if (a.x-b.x)^2 + (a.y-b.y)^2 < 4^2 then return true end
        end
        tap.cancel()
        if stroke then stroke.cancelled = true end
        if heldLeft then
            -- 三指开始移动时补回按下事件，让系统继续处理拖移。
            local press = heldLeft
            heldLeft = nil
            return true, {press:setProperty(P.eventSourceUserData, replayTag),
                          e:copy():setProperty(P.eventSourceUserData, replayTag)}
        end
        return false
    end
    if kind == T.otherMouseDown then tap.cancel() end
    local button = e:getProperty(P.mouseEventButtonNumber)
    if cfg.button3Right and button == 3 and (not cfg.drawings or cfg.drawButton ~= 3) then
        if kind == T.otherMouseDown and not blocked(e) and not bttRunning() then
            sideDown = true
            return true, actions("arrow")
        elseif sideDown and kind == T.otherMouseUp then
            sideDown = false
            return true
        end
    end
    -- 右键事件自带独立类型。只有 otherMouse 系列才需要按键编号来区分。
    if not cfg.drawings or (not right and button ~= cfg.drawButton) then return false end
    if kind == down then
        clear()
        if blocked(e) or bttRunning() then return false end
        beginStroke(e)
        return true
    end
    -- 监听器刚恢复或初始按下被其他应用截走，仍可从第一帧右键拖动开始。
    if right and kind == drag and not stroke and not blocked(e) and not bttRunning() then
        beginStroke(e, false, true)
    end
    local s = stroke
    if not s or (kind ~= drag and kind ~= up) then return false end
    if blocked(e) then s.cancelled = true end
    local p, points = e:location(), s.points
    if not s.cancelled and addPoint(points,p) then s.moved=true end
    if #points > 600 then s.cancelled = true end
    if kind == drag then
        if s.moved and not s.cancelled then
            tap.cancel()
            preview(s, e:timestamp()/1e9)
        end
        return true
    end
    clear()
    local consume = not s.passed
    if s.cancelled then return consume end
    if not s.moved and s.padPoints then
        points=s.padPoints
        s.moved=true
    end
    if not s.moved then
        if s.passed then return false end
        if s.touchClick then return true, releasePress(e) end
        -- 原样回放普通点击，保留坐标、点击次数和设备信息。
        return true, {s.down:setProperty(P.eventSourceUserData, replayTag),
                      e:copy():setProperty(P.eventSourceUserData, replayTag)}
    end
    local name = recognizer.recognize(points, cfg.minSize)
    if name and not bttRunning() then return consume, actions(name, p) end
    return consume
end

M.listener = hs.eventtap.new({
    T.gesture, T.leftMouseDown, T.leftMouseUp, T.leftMouseDragged, T.scrollWheel,
    T.rightMouseDown, T.rightMouseDragged, T.rightMouseUp,
    T.otherMouseDown, T.otherMouseDragged, T.otherMouseUp,
}, handle)

local function sync()
    if bttRunning() then
        if M.listener:isEnabled() then
            M.listener:stop()
            clear()
            tap.reset()
            sideDown, heldLeft, recentLeft, pad = false, nil, nil, nil
        end
    elseif not M.listener:isEnabled() then
        M.listener:start()
    end
end

-- BTT 是菜单栏应用，后台启动时不一定发出 application.watcher 通知。
-- 定时查询也覆盖登录、唤醒和重启。动作发出前另查一次，封住切换间隙。
if cfg.deferToBTT then M.monitor = hs.timer.doEvery(0.5, sync) end
sync()
return M
