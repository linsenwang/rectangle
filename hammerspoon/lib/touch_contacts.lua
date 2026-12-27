-- 按设备和触点 ID 合并增量帧。返回独立快照，按键可以保存当时的坐标。
local M = {}
local staleAfter = 1

function M.new()
    local frame
    local function reset() frame = nil end

    local function update(touches, now)
        if not touches or #touches == 0 then return nil end
        local previous = frame
        -- 休眠或重载可能漏掉全部抬指。只在整帧都是新触点时丢弃旧设备状态。
        if previous and now - previous.at > staleAfter then
            previous = nil
            for _,t in ipairs(touches) do
                if t.phase ~= "began" then previous = frame break end
            end
        end
        local points, ended = {}, {}
        if previous then
            for id,p in pairs(previous.points) do points[id] = p end
        end
        local device = previous and previous.device or touches[1].device
        local valid = not previous or previous.valid
        for _,t in ipairs(touches) do
            local id, p = t.identity, t.normalizedPosition
            if t.type ~= "indirect" or t.resting or not id or not p or t.device ~= device then
                valid = false
            elseif t.phase == "cancelled" or t.phase == "ended" then
                if t.phase == "cancelled" or not points[id] then valid = false end
                points[id], ended[id] = nil, p
            else
                if t.phase == "began" and points[id] then valid = false end
                points[id] = p
            end
        end
        local count = 0
        for _ in pairs(points) do count = count + 1 end
        local result = {points=points, ended=ended, count=count, at=now, device=device, valid=valid}
        frame = count > 0 and result or nil
        return result
    end

    local function current(now)
        -- 不用陈旧的触点拦截普通鼠标。静止后再次按压可通过随后的触点帧确认。
        if frame and now - frame.at <= staleAfter then return frame end
    end
    return {update=update, current=current, reset=reset}
end

-- 松指帧的最终坐标也参与判断，避免快速拖动被识别成点按。
function M.moved(origin, frame, limit)
    for id,p in pairs(origin) do
        local q = frame.points[id] or frame.ended[id]
        if q and (p.x-q.x)^2 + (p.y-q.y)^2 > limit^2 then return true end
    end
    return false
end

return M
