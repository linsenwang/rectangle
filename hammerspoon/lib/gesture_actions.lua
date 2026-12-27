-- 只在此处合成快捷键、回放鼠标事件和绘制蓝线。
local event = hs.eventtap.event
local T, P = event.types, event.properties
local M = {replayTag=0x47535452}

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

function M.emit(name, e, down)
    if name == "restore" or name == "replay" then
        if not down then return end
        return {down:setProperty(P.eventSourceUserData, M.replayTag),
                e:copy():setProperty(P.eventSourceUserData, M.replayTag)}
    end
    return actions(name, e:location())
end

function M.trail()
    local canvas, frame, lastFrame, timeout
    local function clear()
        if timeout then timeout:stop() timeout=nil end
        if canvas then canvas:delete() canvas=nil end
        lastFrame=nil
    end
    local function update(points, now)
        if not points then clear() return end
        if lastFrame and now-lastFrame < 1/60 then return end
        lastFrame=now
        if not canvas then
            frame = hs.mouse.getCurrentScreen():fullFrame()
            canvas = hs.canvas.new(frame):level(hs.canvas.windowLevels.overlay)
            canvas:clickActivating(false)
            canvas:canvasMouseEvents(false, false, false, false)
            canvas:show()
            timeout=hs.timer.doAfter(5, clear)
        end
        local coords = {}
        for i,p in ipairs(points) do coords[i] = {x=p.x-frame.x, y=p.y-frame.y} end
        canvas[1] = {
            type="segments", action="stroke", coordinates=coords,
            strokeWidth=3, strokeColor={red=0.12, green=0.54, blue=1, alpha=0.90},
        }
    end
    return {update=update, clear=clear}
end

return M
