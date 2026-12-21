-- 验证目标矩形的覆盖范围、朝向、间距和主窗比例。
package.path = "./lib/?.lua;" .. package.path
local layout = require("tile_layout")
local config = {minWindowWidth = 600, targetAspect = 1.6}
local wide = {x=0, y=25, w=2560, h=1415}
local tall = {x=-1080, y=-133, w=1080, h=1920}

local two = layout.rects(2, wide, config)
assert(two[1].w == 1280 and two[2].x == 1280)
local three = layout.rects(3, wide, config)
assert(three[1].w == 1408 and three[1].h == wide.h)
assert(three[2].x == 1408 and three[3].x == 1408 and three[3].y == 733)
local four = layout.rects(4, wide, config)
assert(four[1].w == 1280 and four[4].x == 1280 and four[4].y == 733)
local five = layout.rects(5, wide, config)
assert(five[1].w == 1280 and five[3].x == 0 and five[5].w == 853)
local vertical = layout.rects(3, tall, config)
assert(vertical[1].w == tall.w and vertical[2].y == vertical[3].y and vertical[3].x == -540)
local spaced = layout.rects(3, wide, config, 9)
assert(spaced[1].x == 9 and spaced[1].y == wide.y + 9)
assert(spaced[2].x - spaced[1].x - spaced[1].w == 9)
assert(spaced[3].y - spaced[2].y - spaced[2].h == 9)
local overlap = layout.rects(2, wide, config, -13)
assert(overlap[1].x == 0 and overlap[1].w - overlap[2].x == 13)

-- 全部落在屏幕内。零间距时每个像素恰好覆盖一次，有间距时留出足够空隙。
for _, area in ipairs({wide, tall, {x=-1439, y=11, w=1439, h=837}}) do
    for n = 1, 24 do
        for _, alternate in ipairs({false, true}) do
            for _, requested in ipairs({0, 7, -7, 99999, -99999}) do
                local rects, gap = layout.rects(n, area, config, requested, alternate)
                assert(#rects == n)
                local size = 0
                for i, r in ipairs(rects) do
                    assert(r.w > 0 and r.h > 0)
                    local pad = math.max(0, gap)
                    assert(r.x >= area.x + pad and r.y >= area.y + pad)
                    assert(r.x + r.w <= area.x + area.w - pad and r.y + r.h <= area.y + area.h - pad)
                    size = size + r.w * r.h
                    for j = 1, i - 1 do
                        local s = rects[j]
                        assert(r.x >= s.x+s.w+gap or s.x >= r.x+r.w+gap
                            or r.y >= s.y+s.h+gap or s.y >= r.y+r.h+gap)
                    end
                end
                if gap == 0 then assert(size == area.w * area.h) end
            end
        end
    end
end
print("tile_layout OK")
