-- lua tests/window_tiling.lua。模拟三块屏幕，验证平铺、切换模式和快捷键撤销。
package.path = "./lib/?.lua;" .. package.path
local function rect(x,y,w,h) return {x=x, y=y, w=w, h=h} end
local function screen(id)
    return {id = function() return id end,
        frame = function() return rect((id - 1) * 1000, 0, 1000, 800) end}
end
local left, middle, right = screen(1), screen(2), screen(3)
local screens, mouse = {left, middle, right}, right
local function app(name, pid)
    return {
        name = function() return name end, pid = function() return pid end,
        allWindows = function(self) return self.windows end, windows = {},
    }
end
local code, term = app("Code", 11), app("Ghostty", 22)
local apps = {Code = code, Ghostty = term}
local windows, scans = {}, 0
local function window(owner, display)
    local id = #windows + 1
    local win = {
        id = function() return id end, application = function() return owner end,
        screen = function() return display end, isStandard = function() return true end,
        title = function() return "test" end, subrole = function() return "AXStandardWindow" end,
        bounds = rect(10 * id, 55, 200, 600), reads = 0, writes = 0,
        frame = function(self) self.reads = self.reads + 1 return self.bounds end,
        setFrame = function(self, f) self.writes = self.writes + 1 self.bounds = f end,
    }
    windows[id] = win
    owner.windows[#owner.windows + 1] = win
    return win
end
local a, b = window(code, middle), window(code, middle)
local c, d = window(term, left), window(term, right)
local docked = window(code, right)
EdgeDock = {slots = {[7] = {winId = docked:id()}}}
local keys, focused = {}, a
Shortcuts = {bind = function(id, fn) keys[id] = fn end}
Alert = {show = function() end}
function notify() end
hs = {
    timer = {doEvery = function() end, secondsSinceEpoch = os.time},
    geometry = {rect = rect},
    window = {allWindows = function() scans = scans + 1 return windows end,
        focusedWindow = function() return focused end},
    application = {get = function(name) return apps[name] end},
    screen = {allScreens = function() return screens end, mainScreen = function() return left end},
    mouse = {getCurrentScreen = function() return mouse end},
}
TilingConfig = {mode="single", layout="row", minWindowWidth=0, spacing=0}
dofile("lib/window_geometry.lua")
dofile("lib/window_tiling.lua")

-- 不能整除的区域无缝覆盖，包括负原点、最后一列和网格最后一行。
local area = rect(-1000, 10, 1000, 799)
for count = 2, 9 do
    local rs = WindowTiling.layoutRects(count, area)
    assert(rs[1].x == -1000 and rs[count].x + rs[count].w == 0)
    for i = 2, count do assert(rs[i-1].x + rs[i-1].w == rs[i].x) end
end
TilingConfig.layout = "grid"
local grid = WindowTiling.layoutRects(3, area)
assert(grid[3].x == -750 and grid[3].y == grid[1].y + grid[1].h)
TilingConfig.layout = "row"
TilingConfig.minWindowWidth = 600
local row, gap = WindowTiling.layoutRects(5, rect(0,0,2560,1440))
assert(row[1].w == 600 and row[2].x == 490 and row[5].x == 1960 and gap < 0)
TilingConfig.minWindowWidth = 0

keys.tileApp()
assert(a.bounds.x == 0 and b.bounds.x == 500 and a.reads == 1 and docked.writes == 0)
keys.tileMode()
keys.tileAll()
assert(a.bounds.x == 0 and b.bounds.x == 500 and c.bounds.x == 1000 and d.bounds.x == 2000)
keys.untile()
assert(c.bounds.x == 30 and d.bounds.x == 40 and b.bounds.x == 500)
keys.untile()
assert(a.bounds.x == 10 and b.bounds.x == 20)

keys.tileMode()
keys.tileAll()
assert(a.bounds.x == 1000 and b.bounds.x == 1500 and c.bounds.x == 0 and d.bounds.x == 2000)
keys.untile()
assert(a.bounds.x == 10 and b.bounds.x == 20 and d.bounds.x == 40)

keys.tileMode()
mouse = nil
keys.tileDev()
assert(not next(WindowTiling.originalLayouts))
mouse = right
keys.tileDev()
assert(a.bounds.x == 2000 and d.bounds.x == 2750)
keys.tileDev()
assert(a.bounds.x == 10 and d.bounds.x == 40 and not next(WindowTiling.originalLayouts))

keys.tileApp()
local added = window(code, right)
keys.tileApp()
EdgeDock.slots[3] = {winId = b:id()}
local before = b.writes
keys.untile()
assert(a.bounds.x == 10 and added.bounds.x == 60 and b.writes == before and docked.writes == 0)
assert(not next(WindowTiling.originalLayouts))

-- 撤销时只遍历一次窗口。重试只补写失败的窗口，跳过已被其他进程复用的 ID。
keys.tileAll()
local setFrame = a.setFrame
a.setFrame = function() error("mock AX failure") end
d.application = function() return code end
scans = 0
keys.untile()
assert(scans == 1 and #WindowTiling.originalLayouts._all_windows_ == 1)
assert(c.bounds.x == 30 and d.bounds.x ~= 40)
local cWrites = c.writes
a.setFrame = setFrame
keys.untile()
assert(a.bounds.x == 10 and c.writes == cWrites and not next(WindowTiling.originalLayouts))
print("window_tiling OK")
