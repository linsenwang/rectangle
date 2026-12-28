-- 一次绘图只输出一条路径。优先使用指针，指针静止时用触控板位移。
local shapes = require("gesture_recognizer")
local M = {}
local maxPoints = 600

function M.new(start, frame)
    local pointer, pad = {start}, {start}
    local origins = frame and frame.count == 2 and frame.points or nil
    local finger, path

    local function append(points, p, threshold)
        local prev = points[#points]
        if (p.x-prev.x)^2 + (p.y-prev.y)^2 < 4 then return end
        if #points > maxPoints then return end
        points[#points+1] = p
        if (p.x-start.x)^2 + (p.y-start.y)^2 >= threshold^2 then path = points end
    end

    local function move(pos)
        append(pointer, pos, 6)
    end

    local function touch(snapshot)
        if path == pointer then return end
        if not origins and snapshot.count == 2 then origins = snapshot.points end
        if not origins then return end
        -- 两指中可能有一指始终不动，选定绘图手指后不再切换。
        local best, candidate = -1
        for id,p in pairs(snapshot.points) do
            local a = origins[id]
            if a and (not finger or finger == id) then
                local dx,dy = (p.x-a.x)*1200, (a.y-p.y)*780
                local distance = dx*dx + dy*dy
                if distance > best then
                    best, candidate = distance, {x=start.x+dx, y=start.y+dy, id=id}
                end
            end
        end
        if candidate and (finger or best >= 12^2) then
            finger = candidate.id
            append(pad, candidate, 12)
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
