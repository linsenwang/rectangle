-- 输入为触点帧和鼠标按键，输出为是否拦截及一个动作名称。此层不调用 hs。
local Contacts = require("touch_contacts")
local Trackpad = require("trackpad_gestures")
local Drawing = require("gesture_drawing")
local M = {}

-- 按键有时先于触点到达。只在短暂的起始阶段允许补指，已开始的绘图不能变成关闭。
local settleSeconds = 0.085
local minPressSeconds = 0.012  -- 排除 macOS 在轻触时同一毫秒补发的按下和松开

function M.new(cfg)
    local pad = Trackpad.new(cfg)
    local active

    local function reset()
        pad.reset()
        active = nil
    end

    local function path()
        if active and active.mode == "draw" then return active.drawing.path() end
    end

    local function classify(button, frame)
        local n = frame and frame.count or 0
        if frame and (not frame.valid or n > 3) then return "pass" end
        if cfg.threeFingerPress and n == 3 and (button == 0 or button == 1) then
            return "press"
        end
        if cfg.drawings and (button == cfg.drawButton
            or (cfg.drawButton == 1 and button == 0 and n == 2)) then
            return "draw"
        end
        return "pass"
    end

    local function selectMode(s, mode, frame)
        s.mode = mode
        if mode == "press" then
            s.origin = frame.points
            s.drawing = nil
        elseif mode == "draw" then
            s.drawing = Drawing.new(s.start, frame)
        end
    end

    local function begin(button, now, pos, blocked)
        pad.cancel()
        local frame = pad.current(now)
        local mode = blocked and "cancel" or classify(button, frame)
        -- 先放行的按下必须配对放行松开，即使后续触点把本次操作确认为手势。
        active = {button=button, at=now, start=pos, captured=mode=="draw" or mode=="press"}
        selectMode(active, mode, frame)
        return active.captured
    end

    local function finishPress(s, now)
        s.mode = "done"
        if now-s.at >= minPressSeconds then return "close" end
    end

    local function touches(list, now, held, blocked)
        local tapped, frame = pad.update(list, now, blocked, held ~= nil)
        if not frame then return false end
        local s = active
        if not s then
            if tapped then return false,"close" end
            return false
        end
        if blocked or not frame.valid or frame.count > 3 then s.mode = "cancel" end
        -- 只允许从普通点击升级为绘图或按压，从未移动的绘图升级为按压。
        if now-s.at <= settleSeconds and held == s.button and not path() then
            local mode = classify(s.button, frame)
            if (s.mode == "pass" and mode ~= "pass") or (s.mode == "draw" and mode == "press") then
                selectMode(s, mode, frame)
            end
        end
        if s.mode == "draw" then
            s.drawing.touch(frame)
        elseif s.mode == "press" then
            for id in pairs(frame.points) do
                if not s.origin[id] then s.mode = "cancel" return false end
            end
            if Contacts.moved(s.origin, frame, cfg.tapMovement) then
                s.mode = "cancel"
            elseif frame.count == 0 then
                -- 某些设备先上报全部抬指，稍后才发 mouseUp。
                return false,finishPress(s, now)
            end
        end
        return false
    end

    local function mouse(phase, button, now, pos, blocked)
        if phase == "down" then
            if active and active.button ~= button then
                active.mode = "cancel"
                return false
            end
            return begin(button, now, pos, blocked)
        end
        local s = active
        if not s and phase == "drag" and button == cfg.drawButton and cfg.drawings and not blocked then
            -- 漏掉右键按下时，仍可从第一帧拖动恢复绘图。
            s = {button=button, at=now, start=pos, captured=false}
            selectMode(s, "draw")
            active = s
        end
        if not s or s.button ~= button then return false end
        if blocked then s.mode = "cancel" end
        if s.mode == "draw" then s.drawing.move(pos) end
        if phase == "drag" then
            if s.mode == "draw" then return true end
            if s.mode == "press" and (pos.x-s.start.x)^2 + (pos.y-s.start.y)^2 < 4^2 then
                return true
            end
            -- 拖移交还系统，后续松键也直接放行。
            active = nil
            if s.captured then return true,"restore" end
            return false
        end

        active = nil
        if s.mode == "press" then
            if (pos.x-s.start.x)^2 + (pos.y-s.start.y)^2 >= 4^2 then return s.captured end
            return s.captured,finishPress(s, now)
        elseif s.mode == "draw" then
            if s.drawing.path() then return s.captured,s.drawing.recognize(cfg.minSize) end
            if s.captured then return true,"replay" end
        end
        return s.captured
    end

    local function scroll()
        pad.cancel()
        if active and active.mode == "draw" then return true end
        if active then active.mode = "cancel" end
        return false
    end

    return {mouse=mouse, touches=touches, scroll=scroll, path=path, reset=reset}
end

return M
