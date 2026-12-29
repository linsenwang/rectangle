-- 输入为触点帧和鼠标按键，输出为是否拦截及一个动作名称。此层不调用 hs。
local Contacts = require("touch_contacts")
local Trackpad = require("trackpad_gestures")
local Drawing = require("gesture_drawing")
local M = {}

-- 按键有时先于触点到达。只在短暂的起始阶段允许补指，已开始的绘图不能变成关闭。
local settleSeconds = 0.085
-- 触点结束与松键可能乱序，最多容许两帧。抬指本身永远不触发实体按压动作。
local releaseGrace = 0.035
-- 紧贴松键的重复按下可能持续数百毫秒，不能只比较两次松键的间隔。
local minReleaseSeconds = 0.005

function M.new(cfg, onPress, recognizeDrawing)
    local pad = Trackpad.new(cfg)
    local active, lastClose

    local function reset()
        pad.reset()
        active, lastClose = nil, nil
    end

    local function path()
        if active and active.mode == "draw" then return active.drawing.path() end
    end

    local function pendingClickButton()
        if active and active.captured and active.mode == "draw" and not path() then
            return active.button
        end
    end

    local function needsTouchState()
        return (active and active.mode ~= "cancel") or cfg.threeFingerTap
    end

    local function handedBack()
        return active and active.mode == "cancel" and not active.captured
    end

    -- 先按事件类型和按键过滤，已交还系统的拖动无需再跨到 hs 读取坐标等信息。
    local function needsMouseState(phase, button)
        if phase == "down" then
            -- 仅按下另一键时复核旧键是否仍按住，区分双键与丢失松键事件。
            if handedBack() and active.button ~= button then return true, active.button end
            return true
        end
        if not active then return phase == "drag" and cfg.drawings and button == cfg.drawButton end
        return active.button == button and (phase == "up" or not handedBack())
    end

    local function classify(button, frame)
        local n = frame and frame.count or 0
        if frame and (not frame.valid or n > 3) then return "cancel" end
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
        -- 只从上次有效关闭计时，回弹不推迟下次正常按压。
        local source = s.liftAt and "upAfterLift" or "up"
        local duration = now - s.at
        local gap = lastClose and now - lastClose
        local result = "close"
        if s.liftAt and now-s.liftAt > releaseGrace then
            result = "late"
        elseif duration < (cfg.minPressSeconds or 0.035) then
            result = "short"
        elseif lastClose and (s.at-lastClose < minReleaseSeconds or gap < (cfg.closeInterval or 0.15)) then
            result = "duplicate"
        else
            lastClose = now
        end
        if onPress then onPress(now, duration, gap, source, result) end
        if result == "close" then return result end
    end

    local function touches(list, now, held, blocked)
        local tapped, frame = pad.update(list, now, blocked, held ~= nil)
        if not frame then return false end
        local s = active
        -- 完整轻触期间没有按钮按下，也能确认先前交还系统的按键已松开。
        if tapped and (not s or handedBack()) then
            active = nil
            return false,"close"
        end
        if not s then return false end
        if blocked or not frame.valid or frame.count > 3 or s.liftAt then s.mode = "cancel" end
        if s.mode == "cancel" then return false end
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
                -- 触点全部消失但按键仍按住时，取消本次识别，避免拖移结束被当成关闭。
                s.liftAt = now
                if held == s.button then s.mode = "cancel" end
                if onPress then onPress(now, now-s.at, nil, "lift", s.mode=="cancel" and "held" or "wait") end
            end
        end
        return false
    end

    local function mouse(phase, button, now, pos, blocked, previousHeld)
        if phase == "down" then
            if active and (active.liftAt or (handedBack() and not previousHeld)) then active = nil end
            if active and active.button ~= button then
                active.mode = "cancel"
                return false
            end
            return begin(button, now, pos, blocked)
        end
        local s = active
        if not s and phase == "drag" and button == cfg.drawButton and cfg.drawings then
            -- 漏掉右键按下时，仍可从第一帧拖动恢复绘图。
            s = {button=button, at=now, start=pos, captured=false}
            selectMode(s, blocked and "cancel" or "draw")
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
            -- 交还系统后保留绘图键的取消状态到松键，否则下一帧会误走漏按下恢复。
            local restore = s.captured
            if button == cfg.drawButton and cfg.drawings then
                s.mode, s.captured, s.drawing = "cancel", false, nil
            else
                active = nil
            end
            if restore then return true,"restore" end
            return false
        end

        active = nil
        if s.mode == "press" then
            if (pos.x-s.start.x)^2 + (pos.y-s.start.y)^2 >= 4^2 then return s.captured end
            return s.captured,finishPress(s, now)
        elseif s.mode == "draw" then
            if s.drawing.path() then return s.captured,s.drawing.recognize(cfg.minSize, recognizeDrawing) end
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

    return {mouse=mouse, touches=touches, scroll=scroll, path=path, reset=reset,
        needsTouchState=needsTouchState, needsMouseState=needsMouseState, pendingClickButton=pendingClickButton}
end

return M
