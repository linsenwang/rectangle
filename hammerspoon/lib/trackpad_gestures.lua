-- 轻触只关心一次落指到抬指。实体按压的生命周期由 gesture_session 管理。
local Contacts = require("touch_contacts")
local M = {}

function M.new(cfg)
    local contacts = Contacts.new()
    local tap
    local function reset()
        contacts.reset()
        tap = nil
    end
    local function cancel()
        if tap then tap.cancelled = true end
    end

    local function update(touches, now, blocked, buttonDown)
        local frame = contacts.update(touches, now)
        if not frame then return false end
        if not cfg.threeFingerTap then
            tap = nil
            return false, frame
        end
        if not tap then tap = {start=now, origins={}, count=0} end
        if tap.cancelled or blocked or buttonDown or not frame.valid or frame.count > 3
            or now-tap.start > cfg.tapSeconds then
            -- 取消后仍由 contacts 更新触点，直到全部抬起，无需再逐指检查位移。
            if frame.count == 0 then tap = nil else tap.cancelled = true end
            return false, frame
        end
        for _,t in ipairs(touches) do
            if t.phase == "began" and t.identity then
                if tap.releasing or now-tap.start > cfg.joinSeconds then cancel() end
                tap.origins[t.identity] = t.normalizedPosition
                tap.count = tap.count + 1
            end
        end
        -- 非空帧是完整快照。遗漏抬指时不能把先后两组手指拼成一次轻触。
        if frame.count == 3 and tap.count == 3 then tap.complete = true end
        if next(frame.ended) then tap.releasing = true end
        if Contacts.moved(tap.origins, frame, cfg.tapMovement) then cancel() end
        if frame.count > 0 then return false, frame end
        local matched = not tap.cancelled and tap.count == 3 and tap.complete == true
        tap = nil
        return matched, frame
    end
    return {update=update, current=contacts.current, cancel=cancel, reset=reset}
end

return M
