-- 一次绘图只输出一条路径。优先使用指针，指针静止时用触控板位移。
local shapes = require("gesture_recognizer")
local M = {}
local maxPoints = 600
local padWidth, padHeight, padThreshold = 1200, 780, 12

function M.new(start, frame)
    local pointer, pad = {start}, {start}
    local origins = frame and frame.count == 2 and frame.points or nil
    local finger, path

    local function append(points, x, y, threshold, point)
        local prev = points[#points]
        local dx,dy = x-prev.x, y-prev.y
        if dx*dx + dy*dy < 4 or #points > maxPoints then return end
        points[#points+1] = point or {x=x, y=y, id=finger}
        dx,dy = x-start.x, y-start.y
        if dx*dx + dy*dy >= threshold*threshold then path = points end
    end

    local function move(pos)
        append(pointer, pos.x, pos.y, 6, pos)
    end

    local function touch(snapshot)
        if path == pointer then return end
        if not origins and snapshot.count == 2 then origins = snapshot.points end
        if not origins then return end
        -- 两指中可能有一指始终不动，选定绘图手指后不再切换。
        if not finger then
            local best, candidate = -1
            for id,p in pairs(snapshot.points) do
                local a = origins[id]
                if a then
                    local dx,dy = (p.x-a.x)*padWidth, (a.y-p.y)*padHeight
                    local distance = dx*dx + dy*dy
                    if distance > best then best, candidate = distance, id end
                end
            end
            if best < padThreshold^2 then return end
            finger = candidate
        end
        local p = snapshot.points[finger]
        if p then
            local a = origins[finger]
            append(pad, start.x+(p.x-a.x)*padWidth, start.y+(a.y-p.y)*padHeight, padThreshold)
        end
    end

    local function recognize(minSize, classifier)
        if path and #path <= maxPoints then
            return (classifier or shapes.recognize)(path,minSize,origins and "trackpad" or "mouse")
        end
    end
    return {move=move, touch=touch, path=function() return path end, recognize=recognize}
end

return M
