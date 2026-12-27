-- 鼠标轨迹按弧长采样。坐标原点在左上，保留朝向，允许反向描画。
local M = {}
local samples = 32

local function distance(a, b)
    return math.sqrt((a.x - b.x)^2 + (a.y - b.y)^2)
end

local function normalize(points)
    local p = points[1]
    if not p then return end
    local left, right, top, bottom = p.x, p.x, p.y, p.y
    local lengths = {0}
    for i = 2, #points do
        p = points[i]
        left, right = math.min(p.x, left), math.max(p.x, right)
        top, bottom = math.min(p.y, top), math.max(p.y, bottom)
        lengths[i] = lengths[i-1] + distance(p, points[i-1])
    end
    local w, h = right-left, bottom-top
    local size, length = math.max(w,h), lengths[#points]
    if size == 0 then return end

    local result, j = {}, 2
    for i = 1, samples do
        local d = (i-1)/(samples-1)*length
        while j < #points and lengths[j] <= d do j = j+1 end
        local a, b = points[j-1], points[j]
        local f = (d-lengths[j-1]) / math.max(1e-9, lengths[j]-lengths[j-1])
        result[i] = {
            x = (a.x + (b.x-a.x)*f - (left+right)/2) / size,
            y = (a.y + (b.y-a.y)*f - (top+bottom)/2) / size,
        }
    end
    return result, size, length/size, h/size, w/size
end

-- 对折返线分别检查去程和回程，不要求两段等长。
local function turn(path, axis, sign, size, minReturn)
    local peak, at, backtrack = -math.huge, 1, 0
    for i,p in ipairs(path) do
        local v = sign*p[axis]
        if v > peak then peak, at = v,i end
    end
    local a, b = peak-sign*path[1][axis], peak-sign*path[#path][axis]
    if math.min(a,b) < math.max(8/size, minReturn*math.max(a,b)) then return false end
    for i=2,#path do
        local step = (path[i][axis]-path[i-1][axis])*sign
        backtrack = backtrack + math.max(0,i<=at and -step or step)
    end
    return backtrack < 0.10*(a+b)
end

-- 宽 V 和字母保留模板匹配，支持反向描画。
local templates = {}
local function template(action, coords)
    local points = {}
    for i = 1, #coords, 2 do
        points[#points+1] = {x=coords[i], y=coords[i+1]}
    end
    templates[#templates+1] = {action=action, points=normalize(points)}
end
template("cmdClick", {0,0, 13,100, 31,6})
template("cmdClick", {0,0, 40,100, 80,0})
template("switch", {0,100, 10,0, 17,100})
template("switch", {0,100, 34,0, 68,100})
template("d", {8,0, 8,62, 0,100, 18,99, 37,88, 49,69, 52,40, 45,17, 30,6, 4,0})
template("d", {0,0, 0,100, 50,97, 77,80, 87,50, 77,20, 50,3, 0,0})
template("z", {3,0, 95,8, 0,61, 100,61})
template("z", {0,0, 100,0, 0,100, 100,100})

function M.recognize(points, minSize)
    local path, size, ratio, height, width = normalize(points)
    if not path or size < minSize or ratio > 5 then return end
    if height <= 0.36 and ratio < 2.55 and turn(path,"x",-1,size,0.15) then
        return "close"
    end
    if width < 0.38 and ratio < 2.55 then
        if turn(path,"y",-1,size,0.28) then return "switch" end
        if turn(path,"y",1,size,0.28) then return "cmdClick" end
    end
    local best, score = nil, 0.16
    for _, t in ipairs(templates) do
        local forward, backward = 0, 0
        for i, pt in ipairs(path) do
            forward = forward + distance(pt, t.points[i])
            backward = backward + distance(pt, t.points[samples+1-i])
        end
        local error = math.min(forward, backward)/samples
        if error < score then best, score = t.action, error end
    end
    return best
end

return M
