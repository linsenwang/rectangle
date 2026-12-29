-- 非空的触摸帧给出当前触点和本帧结束的触点。只用上一帧定位手指，不累加触点。
local M = {}
local staleAfter = 1
-- 触点快照只读，绝大部分帧没有抬指。
local noEnded = {}

-- 系统有时会给移动中的同一根手指换 ID。优先匹配原 ID，其余按最近位置一一对应。
local function nearest(available, p)
    local best, dist
    for id,q in pairs(available) do
        local d = (p.x-q.x)^2 + (p.y-q.y)^2
        if not dist or d < dist then best, dist = id, d end
    end
    return best
end

-- 只有换 ID 才需要复制上一帧。先预留所有未变的 ID，避免被前面的新 ID 抢走。
local function unmatched(previous, touches)
    local available, seen = {}, {}
    for id,p in pairs(previous) do available[id] = p end
    for _,t in ipairs(touches) do
        local id = t.identity
        if id then
            -- 先校验原 ID，避免同一个新 ID 在最近点匹配时被分配给两根手指。
            if seen[id] then return {}, false end
            seen[id], available[id] = true, nil
        end
    end
    return available, true
end

function M.new()
    local frame
    local function reset() frame = nil end

    local function update(touches, now)
        if not touches or #touches == 0 then return nil end
        local points, ended, available = {}, noEnded
        local device = touches[1].device
        local valid, count = not frame or frame.device == device, 0
        local previous = valid and frame and frame.points
        for i=1,#touches do
            local t = touches[i]
            local p = t.normalizedPosition
            if t.type ~= "indirect" or t.resting or not t.identity or not p or t.device ~= device then
                valid = false
            else
                local id = t.identity
                if previous and t.phase ~= "began" and not previous[id] then
                    if not available then
                        local unique
                        available, unique = unmatched(previous, touches)
                        valid = valid and unique
                    end
                    id = nearest(available, p) or id
                    available[id] = nil
                end
                if points[id] or ended[id] then valid = false end
                if t.phase == "cancelled" or t.phase == "ended" or t.touching == false then
                    if t.phase == "cancelled" then valid = false end
                    if ended == noEnded then ended = {} end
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
