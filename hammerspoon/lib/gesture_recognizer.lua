-- 鼠标轨迹按弧长采样。坐标原点在左上，保留朝向，允许反向描画。
local M = {}
local samples = 32
local featureLimit = 0.26
local sqrt = math.sqrt
M.samples = samples

local function distance(a, b)
    local dx,dy = a.x-b.x, a.y-b.y
    return sqrt(dx*dx + dy*dy)
end

local function normalize(points, count, minSize)
    count = count or samples
    local p = points[1]
    if not p then return end
    local left, right, top, bottom = p.x, p.x, p.y, p.y
    local lengths = {0}
    for i = 2, #points do
        p = points[i]
        if p.x < left then left = p.x elseif p.x > right then right = p.x end
        if p.y < top then top = p.y elseif p.y > bottom then bottom = p.y end
        lengths[i] = lengths[i-1] + distance(p, points[i-1])
    end
    local w, h = right-left, bottom-top
    local size, length = math.max(w,h), lengths[#points]
    -- 太短或过度折返的输入无需分配采样坐标。模板和分段特征不受此限制。
    if size == 0 or (minSize and (size < minSize or length/size > 5)) then return end

    local result, j = {}, 2
    local cx, cy = (left+right)/2, (top+bottom)/2
    for i = 1, count do
        local d = (i-1)/(count-1)*length
        while j < #points and lengths[j] <= d do j = j+1 end
        local a, b = points[j-1], points[j]
        local f = (d-lengths[j-1]) / math.max(1e-9, lengths[j]-lengths[j-1])
        result[i] = {
            x = (a.x + (b.x-a.x)*f - cx) / size,
            y = (a.y + (b.y-a.y)*f - cy) / size,
        }
    end
    return result, length/size, h/size, w/size
end

-- 在原始轨迹上找转折点。整条线等距采样时，短回程可能落在两个采样点之间。
local function turn(points, axis, sign)
    local peak, at, backtrack = -math.huge, 1, 0
    for i,p in ipairs(points) do
        local v = sign*p[axis]
        if v > peak then peak, at = v,i end
    end
    local a, b = peak-sign*points[1][axis], peak-sign*points[#points][axis]
    -- 只给抖动设绝对下限，长线上的小折返也能参与匹配。
    if math.min(a,b) < 8 then return end
    -- 关窗的两个端点都必须在拐点的水平方向，排除向下拐的拖动。
    if axis=="x" and (math.abs(points[at].y-points[1].y) > a*0.8
        or math.abs(points[at].y-points[#points].y) > b*0.8) then return end
    for i=2,#points do
        local step = (points[i][axis]-points[i-1][axis])*sign
        backtrack = backtrack + math.max(0,i<=at and -step or step)
    end
    if backtrack >= 0.10*(a+b) then return end
    -- 两段独立缩放，保留各自的方向和弯曲。回程所占比例作为连续特征。
    local first, second = {}, {}
    for i=1,at do first[i]=points[i] end
    for i=at,#points do second[#second+1]=points[i] end
    local path = normalize(first, samples/2)
    for _,p in ipairs(normalize(second, samples/2)) do path[#path+1]=p end
    return {path=path, balance=b/(a+b)}, math.min(a,b) >= math.min(12, 8+0.02*math.max(a,b))
end

local function errorBetween(path, ref, reversible, ceiling)
    local forward, backward = 0, 0
    local limit = ceiling and ceiling*samples or math.huge
    for i = 1, samples do
        local pt = path[i]
        forward = forward + distance(pt, ref[i])
        if reversible then
            backward = backward + distance(pt, ref[samples+1-i])
            -- 两个方向的累积误差都已不可能改善当前模板得分。
            if forward >= limit and backward >= limit then return ceiling end
        end
    end
    return (reversible and math.min(forward,backward) or forward)/samples
end

function M.difference(a,b)
    if a.balance and b.balance then
        return errorBetween(a.path,b.path,false) + 0.08*math.abs(a.balance-b.balance)
    end
    return errorBetween(a.path,b.path,true)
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

-- 先独立判定原始规则和可供学习的候选。个人样本不能绕过方向和折返检查。
function M.analyze(points, minSize)
    local path, ratio, height, width = normalize(points,samples,minSize)
    if not path then return end
    local f,clear = {},{}
    if ratio < 2.55 then
        if height <= 0.50 then f.close,clear.close = turn(points,"x",-1) end
        if height >= 0.64 then
            f.switch,clear.switch = turn(points,"y",-1)
            f.cmdClick,clear.cmdClick = turn(points,"y",1)
        end
    end
    local errors = {}
    for _,t in ipairs(templates) do
        -- 折返方向不符的 V 不会进入候选；字母仍需计算，供后续学习使用。
        if t.action=="d" or t.action=="z" or (f[t.action] and clear[t.action]) then
            local ceiling = errors[t.action] or featureLimit
            errors[t.action] = errorBetween(path,t.points,true,ceiling)
        end
    end
    for _,key in ipairs({"d","z"}) do
        if errors[key] < featureLimit then f[key] = {path=path} end
    end
    local action, confident
    if clear.close and height <= 0.36 then
        action, confident = "close", height <= 0.30
    elseif width < 0.38 and clear.switch and not f.cmdClick then
        action, confident = "switch", width < 0.32
    elseif width < 0.38 and clear.cmdClick and not f.switch then
        action, confident = "cmdClick", width < 0.32
    else
        local best, runner = 0.16, math.huge
        for key,err in pairs(errors) do
            if f[key] and clear[key]~=false then
                if err < best then
                    if action then runner = best end
                    action, best = key, err
                else
                    runner = math.min(runner,err)
                end
            end
        end
        if runner-best < 0.025 then action=nil end
        confident = action and best <= 0.10 and runner-best >= 0.05
    end
    return {action=action, confident=confident, features=f}
end

function M.recognize(points, minSize)
    local drawing = M.analyze(points, minSize)
    return drawing and drawing.action
end

return M
