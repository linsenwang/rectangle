-- 每根手指只跟踪一次完整的按下和抬起。忽略穿插在触点帧间的空手势事件。
local M = {}

function M.new(cfg)
    local state
    local function reset() state = nil end

    local function update(touches, now, blocked, buttonDown)
        if state and now - state.last > cfg.pressSeconds then reset() end
        if not touches or #touches == 0 then return false end
        if not state then
            state = {start=now, device=touches[1].device, fingers={}, count=0, live=0}
        end
        local s = state
        s.last = now
        if blocked or now - s.start > cfg.pressSeconds then s.invalid = true end

        for _, t in ipairs(touches) do
            local pos, id = t.normalizedPosition, t.identity
            if t.type ~= "indirect" or t.resting or t.device ~= s.device or not pos or not id
                or t.phase == "cancelled" then
                s.invalid = true
            elseif t.phase == "began" then
                if s.fingers[id] or s.releasing or now - s.start > cfg.joinSeconds then
                    s.invalid = true
                end
                s.fingers[id] = pos
                s.count, s.live = s.count+1, s.live+1
                if s.count > 3 then s.invalid = true end
            else
                local origin = s.fingers[id]
                if not origin then
                    s.invalid = true
                else
                    local dx, dy = pos.x-origin.x, pos.y-origin.y
                    if dx*dx + dy*dy > cfg.tapMovement^2 then s.invalid = true end
                    if t.phase == "ended" then
                        s.releasing = true
                        s.fingers[id], s.live = nil, s.live-1
                    end
                end
            end
        end
        if buttonDown and s.live == 3 then s.pressed = true end
        if s.invalid then
            -- 拖移或取消后，等待所有手指离开才重新识别。
            for _, t in ipairs(touches) do if t.touching then return false end end
            reset()
        elseif s.live == 0 then
            reset()
            -- 轻点仍需快速抬起。实体按键先松开时由 release 消费本次手势。
            return s.count == 3 and (s.pressed or now - s.start <= cfg.tapSeconds)
        end
        return false
    end
    local function cancel()
        if state then state.invalid = true end
    end
    local function pending(now)
        return state and not state.invalid and state.count == 3
            and now - state.start <= cfg.pressSeconds
    end
    local function press(now)
        if pending(now) and state.live == 3 then
            state.pressed = true
            return true
        end
        return false
    end
    local function release(now)
        if pending(now) and state.pressed then
            -- 余下的抬指事件不能再触发一次轻点。
            cancel()
            return true
        end
        return false
    end
    return {update=update, cancel=cancel, reset=reset, pending=pending, press=press, release=release}
end

return M
