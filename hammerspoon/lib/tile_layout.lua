-- 自适应平铺。这里只计算目标矩形，不读取窗口，也不改变焦点。
local Layout = {}
local mainRatio = {[2] = 0.60, [3] = 0.55}

local function round(v)
    return math.floor(v + 0.5)
end

-- 每行相差至多一个窗口。用平均宽高比选行数，同时优先避免最密的一行过窄。
local function gridRows(count, area, config, gap)
    if count == 4 and area.w >= area.h then return 2 end
    local target = config.targetAspect or 1.6
    local minWidth = config.minWindowWidth or 0
    local bestRows, bestScore
    for rows = 1, count do
        local cols = math.ceil(count / rows)
        local width = (area.w + gap) * rows / count - gap
        local height = (area.h + gap) / rows - gap
        local narrowest = (area.w + gap) / cols - gap
        if narrowest > 0 and height > 0 then
            local score = math.abs(math.log(width / height / target))
                + math.max(0, minWidth / narrowest - 1)
            if not bestScore or score < bestScore then
                bestRows, bestScore = rows, score
            end
        end
    end
    return bestRows or 1
end

-- 只对分界线取整，奇数尺寸和负坐标也不会积累舍入误差。
local function slice(area, horizontal, first, last, gap)
    local start = horizontal and area.x or area.y
    local length = horizontal and area.w or area.h
    local a = round(start + (length + gap) * first)
    local b = round(start + (length + gap) * last) - gap
    if horizontal then return {x=a, y=area.y, w=b-a, h=area.h} end
    return {x=area.x, y=a, w=area.w, h=b-a}
end

local function grid(rects, area, count, rows, gap)
    local base, extra = count // rows, count % rows
    for row = 1, rows do
        local band = slice(area, false, (row-1) / rows, row / rows, gap)
        -- 较少的窗口放在前面，当前窗口能分到较大的格子。
        local cols = base + (row > rows - extra and 1 or 0)
        for col = 1, cols do
            rects[#rects+1] = slice(band, true, (col-1) / cols, col / cols, gap)
        end
    end
end

function Layout.rects(count, area, config, spacing, alternate)
    local rects = {}
    if count <= 0 then return rects, 0 end
    -- 正间距内外一致，负间距只在内部重叠。限制异常输入，避免产生负尺寸。
    local limit = math.floor(math.min(area.w, area.h) / (2 * (count + 1)))
    local gap = math.max(-limit, math.min(limit, round(spacing or 0)))
    local pad = math.max(0, gap)
    local box = {x=area.x+pad, y=area.y+pad, w=area.w-2*pad, h=area.h-2*pad}
    local horizontal = box.w >= box.h
    if count == 1 then return {box}, gap, "铺满" end

    -- 三窗默认突出主窗，连按改为等分。其他数量先等分，连按突出主窗。
    local useMain = (count == 3 and not alternate) or (count ~= 3 and alternate)
    if useMain then
        local ratio = mainRatio[count] or 0.45
        if horizontal and count == 3 then
            -- 窄屏优先留足副窗宽度，最多退到对半分。
            local maxRatio = (box.w - (config.minWindowWidth or 0)) / (box.w + gap)
            ratio = math.max(0.5, math.min(ratio, maxRatio))
        end
        rects[1] = slice(box, horizontal, 0, ratio, gap)
        local side = slice(box, horizontal, ratio, 1, gap)
        local rows
        if count <= 3 then
            rows = horizontal and count - 1 or 1
        else
            rows = gridRows(count - 1, side, config, gap)
        end
        grid(rects, side, count - 1, rows, gap)
        return rects, gap, horizontal and "左侧主窗" or "上方主窗"
    end

    local rows
    if count <= 3 then
        rows = horizontal and 1 or count
    else
        rows = gridRows(count, box, config, gap)
    end
    grid(rects, box, count, rows, gap)
    local name = rows == 1 and "左右等分" or (rows == count and "上下等分" or "网格")
    return rects, gap, name
end

return Layout
