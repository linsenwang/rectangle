-- 非空的触摸帧给出当前触点和本帧结束的触点。只用上一帧定位手指，不累加触点。
local M = {}
local staleAfter = 1

-- 系统有时会给移动中的同一根手指换 ID。优先匹配原 ID，其余按最近位置一一对应。
local function nearest(available, p)
    local best, dist
    for id,q in pairs(available) do
        local d = (p.x-q.x)^2 + (p.y-q.y)^2
        if not dist or d < dist then best, dist = id, d end
    end
    return best
end

function M.new()
    local frame
    local function reset() frame = nil end

    local function update(touches, now)
        if not touches or #touches == 0 then return nil end
        local points, ended, available, ids = {}, {}, {}, {}
        local device = touches[1].device
        local valid, count = not frame or frame.device == device, 0
        if frame and frame.device == device then
            for id,p in pairs(frame.points) do available[id] = p end
            -- 预留未换 ID 的手指，使结果与事件数组的顺序无关。
            for i,t in ipairs(touches) do
                if available[t.identity] then
                    ids[i], available[t.identity] = t.identity, nil
                end
            end
        end
        for i,t in ipairs(touches) do
            local p = t.normalizedPosition
            if t.type ~= "indirect" or t.resting or not t.identity or not p or t.device ~= device then
                valid = false
            else
                local id = ids[i]
                if not id and t.phase ~= "began" then
                    id = nearest(available, p)
                    if id then available[id] = nil end
                end
                id = id or t.identity
                if points[id] or ended[id] then valid = false end
                if t.phase == "cancelled" or t.phase == "ended" or t.touching == false then
                    if t.phase == "cancelled" then valid = false end
                    ended[id] = p
                else
                    points[id] = p
                    count = count + 1
                end
            end
        end
        local result = {points=points, ended=ended, count=count, at=now, device=device, valid=valid}
        frame = count > 0 and result or nil
        return result
    end

    local function current(now)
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
