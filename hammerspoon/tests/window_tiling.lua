-- lua tests/window_tiling.lua。模拟三块屏幕，验证平铺、切换模式和快捷键撤销。
package.path = "./lib/?.lua;" .. package.path
local function rect(x,y,w,h) return {x=x, y=y, w=w, h=h} end
local screenFrames = 0
local function screen(id)
    return {id = function() return id end,
        frame = function()
            screenFrames = screenFrames + 1
            return rect((id - 1) * 1000, 0, 1000, 800)
        end}
end
local left, middle, right = screen(1), screen(2), screen(3)
local screens, mouse = {left, middle, right}, right
local function app(name, pid)
    return {
        name = function() return name end, pid = function() return pid end,
        allWindows = function(self) self.scans = self.scans + 1 return self.windows end,
        windows = {}, scans = 0,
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
        isVisible = function(self) return not self.hidden end,
        isFullScreen = function(self) return self.fullScreen or false end,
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
local message
Alert = {show = function(text) message = text end}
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

-- 旧布局在大间距和密集窗口下也不能把最后几格推到屏幕外。
for _, style in ipairs({"row", "grid"}) do
    TilingConfig.layout = style
    for _, minimum in ipairs({0,600}) do
        TilingConfig.minWindowWidth = minimum
        for _, bounds in ipairs({rect(-1084,20,1084,1582), rect(1350,-676,862,676)}) do
            for _, spacing in ipairs({0,25,99999,-99999}) do
                local rects = WindowTiling.layoutRects(33, bounds, spacing)
                assert(#rects == 33)
                for i, r in ipairs(rects) do
                    assert(r.w > 0 and r.h > 0 and r.x >= bounds.x and r.y >= bounds.y)
                    assert(r.x + r.w <= bounds.x + bounds.w and r.y + r.h <= bounds.y + bounds.h)
                    if i > 1 and style == "row" and minimum == 0 and spacing == 0 then
                        assert(rects[i-1].x + rects[i-1].w == r.x)
                    end
                end
            end
        end
    end
end
TilingConfig.layout = "row"
TilingConfig.minWindowWidth = 0

keys.tileApp()
assert(screenFrames == 1, "单屏平铺只查目标屏幕")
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

-- 使用实际配置。交换系统枚举顺序也不会打乱主副窗，切换焦点或超时则重新开始。
local now = 100
hs.timer.secondsSinceEpoch = function() return now end
dofile("lib/config.lua")
WindowTiling.config = TilingConfig
assert(TilingConfig.layout == "auto")
EdgeDock.slots[3] = nil
b.bounds = rect(20, 55, 200, 600)
d.application = function() return term end
local hidden, full = window(code, left), window(code, left)
hidden.hidden, full.fullScreen = true, true
focused = b
hs.screen.mainScreen = function() return middle end
keys.tileApp()
assert(b.bounds.x == 1000 and b.bounds.h == 800 and a.bounds.x == 1500 and added.bounds.y == 400)
assert(hidden.writes == 0 and full.writes == 0 and docked.writes == 0)
assert(message:find("左侧主窗") and message:find("再按"))
code.windows[1], code.windows[4] = code.windows[4], code.windows[1]
now = now + 1
keys.tileApp()
assert(b.bounds.w == 333 and a.bounds.x == 1333 and added.bounds.x == 1667)
assert(message:find("左右等分"))
keys.tileApp()
assert(b.bounds.w == 500)
now = now + 3
keys.tileApp()
assert(b.bounds.w == 500)
focused = a
keys.tileApp()
assert(a.bounds.x == 1000 and a.bounds.w == 500)
keys.untile()
assert(a.bounds.x == 10 and b.bounds.x == 20 and added.bounds.x == 60)

-- 窗口集合有变化时回到默认排法，不把新窗口误判为连按。
added.hidden = true
keys.tileApp()
assert(a.bounds.w == 500 and b.bounds.x == 1500)
keys.tileApp()
assert(a.bounds.w == 600 and b.bounds.x == 1600)
added.hidden = false
keys.tileApp()
assert(a.bounds.w == 500 and b.bounds.h == 400)
keys.untile()
assert(a.bounds.x == 10 and b.bounds.x == 20 and added.bounds.x == 60)

-- 临时隐藏后重新参与平铺，仍要恢复隐藏前的原始尺寸。
keys.tileApp()
added.hidden = true
keys.tileApp()
assert(a.bounds.w == 500 and b.bounds.h == 800)
added.hidden = false
keys.tileApp()
assert(a.bounds.w == 500 and b.bounds.h == 400)
keys.untile()
assert(added.bounds.x == 60 and added.bounds.w == 200)

-- 全局平铺与开发工具的快捷键仍互相独立。
added.hidden = true
keys.tileAll()
assert(a.bounds.w == 500 and a.bounds.h == 400)
keys.tileAll()
assert(a.bounds.w == 450 and a.bounds.h == 800)
keys.untile()
keys.tileDev()
assert(a.bounds.x == 2000 and a.bounds.h == 400)
keys.tileDev()
assert(a.bounds.x == 10 and not next(WindowTiling.originalLayouts))
assert(hidden.writes == 0 and full.writes == 0 and docked.writes == 0)

-- 有按 PID 查找的接口时，撤销只扫描参与平铺的应用。列表或单窗读取失败可重试。
local pidReads = 0
hs.application.applicationForPID = function(pid)
    pidReads = pidReads + 1
    return ({[11]=code, [22]=term})[pid]
end
keys.tileApp()
assert(a.bounds.w == 500 and b.bounds.w == 500)
scans, code.scans, term.scans = 0, 0, 0
local all = code.allWindows
code.allWindows = function() error("app busy") end
keys.untile()
assert(message:find("重试") and #WindowTiling.originalLayouts.Code_original == 2)
code.allWindows = all
local read = b.frame
b.frame = function() error("window temporarily unavailable") end
keys.untile()
assert(a.bounds.x == 10 and b.bounds.w == 500 and #WindowTiling.originalLayouts.Code_original == 1)
local aWrites = a.writes
b.frame = read
keys.untile()
assert(b.bounds.x == 20 and a.writes == aWrites and not next(WindowTiling.originalLayouts))
assert(scans == 0 and pidReads == 3 and code.scans == 2 and term.scans == 0)

-- 首次写入失败的窗口没有改变，不应在撤销时覆盖其后续手动调整。
added.hidden = false
local write = added.setFrame
added.setFrame = function() error("cannot move") end
keys.tileApp()
assert(message:find("1 个窗口调整失败") and #WindowTiling.originalLayouts.Code_original == 2)
added.setFrame = write
added.bounds = rect(75,40,510,550)
keys.untile()
assert(added.bounds.x == 75 and added.bounds.w == 510 and a.bounds.x == 10 and b.bounds.x == 20)

-- 失联候选不能打断平铺。已参加过平铺的窗口暂时读不到时保留首次位置。
code.windows[#code.windows+1] = {id=function() error("gone") end}
code.windows[#code.windows+1] = {id=function() return 101 end, isStandard=function() error("gone") end}
keys.tileApp()
local addedRead = added.frame
added.frame = function() error("busy") end
keys.tileApp()
assert(a.bounds.w == 500 and b.bounds.h == 800)
added.frame = addedRead
table.remove(code.windows)
table.remove(code.windows)
keys.untile()
assert(added.bounds.x == 75 and added.bounds.w == 510 and not next(WindowTiling.originalLayouts))
added.hidden = true

-- 各屏独立模式复用筛选时的实时矩形。再次平铺不能用第一次的撤销快照分组。
TilingConfig.mode = "perScreen"
local fullReads, screenScans, finds = 0, 0, 0
for _, display in ipairs(screens) do
    display.fullFrame = function(self)
        fullReads = fullReads + 1
        return rect((self:id() - 1) * 1000, 0, 1000, 800)
    end
end
hs.screen.allScreens = function() screenScans = screenScans + 1 return screens end
hs.screen.find = function(f)
    finds = finds + 1
    return f.x < 0 and left or screens[1 + f.x // 1000]
end
d.bounds = rect(40,55,200,600)
local participants = {a,b,c,d}
local function reads()
    return a.reads + b.reads + c.reads + d.reads
end
for _, win in ipairs(participants) do
    win.screen = function(self) return hs.screen.find(self:frame()) end
end
local initialReads = reads()
scans = 0
keys.tileAll()
assert(reads() == initialReads + 4 and scans == 1)
assert(screenScans == 1 and fullReads == 3 and finds == 0)
-- 跨屏占用面积 150:250 归到中屏，等分时归到枚举顺序中的第一屏。
b.bounds = rect(850,50,400,400)
c.bounds = rect(900,50,200,400)
d.bounds = rect(2010,50,300,400)
keys.tileAll()
assert(reads() == initialReads + 8 and d.bounds.x == 2000 and d.bounds.w == 1000)
assert(b.bounds.x == 1000 and b.bounds.w == 1000 and c.bounds.x < 1000)
assert(screenScans == 2 and fullReads == 6 and finds == 0)
-- 完全离屏时沿用 Hammerspoon 的最近显示器查找。
d.bounds = rect(-610,50,300,400)
keys.tileAll()
assert(finds == 1 and d.bounds.x < 1000 and reads() == initialReads + 12)
pidReads, code.scans, term.scans = 0, 0, 0
keys.untile()
assert(scans == 3 and pidReads == 2 and code.scans == 1 and term.scans == 1)
assert(a.bounds.x == 10 and b.bounds.x == 20 and c.bounds.x == 30 and d.bounds.x == 40)

-- 相同尺寸只写位置。窗口已经到位时不再写入，时钟回拨不触发连按。
TilingConfig.mode = "single"
a.bounds, b.bounds = rect(1500,0,500,800), rect(1000,0,500,800)
local moves, writes = 0, a.writes + b.writes
for _, win in ipairs({a,b}) do
    win.setTopLeft = function(self, x, y)
        moves = moves + 1
        self.bounds = rect(x,y,self.bounds.w,self.bounds.h)
    end
end
keys.tileApp()
assert(a.bounds.x == 1000 and b.bounds.x == 1500 and moves == 2)
-- 已经在目标位置时也要作废换屏期间排队的旧属性和回读校验。
local pending = {[a] = "right-half", [b] = "left-half"}
WindowProfile = {userChanged = function(win, current)
    assert(current == win.bounds and pending[win])
    pending[win] = nil
end}
now = now - 10
keys.tileApp()
assert(a.bounds.w == 500 and moves == 2 and not next(pending))
WindowProfile = nil
keys.untile()
assert(moves == 4 and a.writes + b.writes == writes)
assert(a.bounds.x == 1500 and b.bounds.x == 1000 and not next(WindowTiling.originalLayouts))

-- 一扇窗口暂时丢失 ID，仍能平铺其他两扇。连续几次失败也不丢失或重复添加撤销点。
added.hidden = false
for _, missingId in ipairs({function() error("AX unavailable") end, function() return nil end,
        function() return 0 end}) do
    added.bounds = rect(555,161,552,510)
    keys.tileApp()
    local id = added.id
    added.id = missingId
    for _ = 1, 3 do
        keys.tileApp()
        local snapshot = WindowTiling.originalLayouts.Code_original
        assert(#snapshot == 3 and snapshot.activeCount == 2 and snapshot[3].id == id())
    end
    -- 撤销时仍读不到 ID，其他窗口正常复原，仅重试失联窗口。
    keys.untile()
    local retry = WindowTiling.originalLayouts.Code_original
    assert(#retry == 1 and retry[1].id == id() and message:find("重试"))
    added.id = id
    keys.untile()
    assert(added.bounds.x == 555 and added.bounds.w == 552 and not next(WindowTiling.originalLayouts))
end

-- 连应用也暂时不可读，不能无限追加记录。窗口销毁后清除待重试的快照。
keys.tileApp()
local addedId, owner = added.id, added.application
added.id = function() return nil end
added.application = function() error("busy") end
keys.tileApp()
keys.untile()
assert(#WindowTiling.originalLayouts.Code_original == 1)
WindowTiling.forgetWindow(addedId())
assert(not next(WindowTiling.originalLayouts))
added.id, added.application = addedId, owner

-- 未知 ID 属于另一个进程时，不能使已离开窗口集合的记录一直留下来。
added.hidden = true
local globalWindows = hs.window.allWindows
hs.window.allWindows = function() return {a,b,c,d} end
keys.tileAll()
local unknown = {id=function() error("gone") end, application=function() return code end}
hs.window.allWindows = function() return {a,b,c,unknown} end
keys.tileAll()
assert(#WindowTiling.originalLayouts._all_windows_ == 3)
hs.window.allWindows = globalWindows
local dWrites = d.writes
keys.untile()
assert(d.writes == dWrites)

-- 相同进程内不断换窗，失联的另一扇窗始终只能占一个名额。读数恢复后清掉未见的旧记录。
added.hidden = false
code.allWindows = function() return {a,b,added,unknown} end
keys.tileApp()
for i = 1, 20 do
    added.id = function() return 100 + i end
    keys.tileApp()
    local snapshot = WindowTiling.originalLayouts.Code_original
    assert(#snapshot == 4 and snapshot.activeCount == 3)
end
code.allWindows, added.id = all, addedId
keys.tileApp()
assert(#WindowTiling.originalLayouts.Code_original == 3)
keys.untile()

-- 销毁时清掉各份快照。同一进程随后复用 ID，新窗不应被旧撤销记录移动。
keys.tileApp()
added.hidden = true
keys.tileApp()
keys.tileAll()
local appLayout, globalLayout = WindowTiling.originalLayouts.Code_original, WindowTiling.originalLayouts._all_windows_
assert(#appLayout == 3 and appLayout.activeCount == 2)
WindowTiling.forgetWindow(added:id())
assert(#appLayout == 2 and appLayout.activeCount == 2)
WindowTiling.forgetWindow(b:id())
assert(#appLayout == 1 and appLayout.activeCount == 1 and #globalLayout == 3 and globalLayout.activeCount == 3)
b.bounds = rect(550,210,900,780)
keys.untile()
keys.untile()
assert(b.bounds.x == 550 and b.bounds.w == 900 and not next(WindowTiling.originalLayouts))

-- 活动窗口减少后不能把下一次按键当作同一组的连按。
added.hidden = false
keys.tileApp()
WindowTiling.forgetWindow(added:id())
added.hidden = true
keys.tileApp()
assert(a.bounds.w == 500)
WindowTiling.forgetWindow(a:id())
WindowTiling.forgetWindow(b:id())
assert(not next(WindowTiling.originalLayouts))

-- get 会按子串和窗口标题匹配。仅运行 Xcode 时不能把它误当 Code。
local xcode = app("Xcode", 33)
xcode.windows = {a,b}
hs.application.get = function() return xcode end
keys.tileDev()
assert(xcode.scans == 0 and not next(WindowTiling.originalLayouts))
hs.application.runningApplications = function() return {xcode} end
keys.tileDev()
assert(xcode.scans == 0 and not next(WindowTiling.originalLayouts))
-- 默认配置名称都匹配时，跳过 bundle ID 读取。
local bundleReads = 0
code.bundleID = function() bundleReads = bundleReads + 1 return "com.example.Code" end
hs.application.runningApplications = function() return {xcode,term,code} end
keys.tileDev()
assert(bundleReads == 0 and WindowTiling.originalLayouts._dev_tools_original_)
keys.tileDev()
-- 仍支持配置 bundle ID。应用列表顺序不能覆盖用户配置顺序，也不能重复查询同一应用。
WindowTiling.devToolApps = {"com.example.Code", "Ghostty", "Code"}
TilingConfig.layout = "row"
code.scans, term.scans = 0, 0
keys.tileDev()
assert(code.scans == 1 and term.scans == 1 and xcode.scans == 0 and bundleReads == 1)
assert(math.max(a.bounds.x,b.bounds.x) < math.min(c.bounds.x,d.bounds.x))
WindowTiling.forgetWindow(c:id())
c.bounds = rect(101,202,803,604)
keys.tileDev()
assert(c.bounds.x == 101 and c.bounds.w == 803 and not next(WindowTiling.originalLayouts))

-- 部分窗口已切到其他桌面。本次只恢复可见的，返回原桌面后还能继续撤销。
local active = {a,b,c,d}
local filterReads = 0
WindowProfile = {windowFilter={getWindows=function() filterReads=filterReads+1 return {a,b,c,d} end}}
hs.window.allWindows = function() return active end
hs.application.applicationForPID = nil
local originalB = b.bounds
keys.tileAll()
local tiledB = b.bounds
active = {a,c,d}
keys.tileAll()
assert(#WindowTiling.originalLayouts._all_windows_==4 and filterReads==1)
keys.untile()
assert(b.bounds==tiledB and #WindowTiling.originalLayouts._all_windows_==1 and filterReads==2)
active = {a,b,c,d}
keys.untile()
assert(b.bounds.x==originalB.x and b.bounds.w==originalB.w and not next(WindowTiling.originalLayouts))

-- 后台过滤器暂不可用仍可恢复当前桌面，剩余窗口下一次补齐。
keys.tileAll()
active = {a,c,d}
WindowProfile.windowFilter.getWindows = function() error("busy") end
keys.untile()
assert(#WindowTiling.originalLayouts._all_windows_==1)
active = {a,b,c,d}
keys.untile()
assert(b.bounds.x==originalB.x and b.bounds.w==originalB.w and not next(WindowTiling.originalLayouts))

-- 过滤器补查时同步报告应用退出。即使删除了前两个条目，后面两扇也都要恢复。
local originalC, originalD = c.bounds, d.bounds
keys.tileAll()
active = {c,d}
WindowProfile.windowFilter.getWindows = function()
    WindowTiling.forgetWindow(a:id())
    WindowTiling.forgetWindow(b:id())
    return active
end
keys.untile()
assert(c.bounds.x==originalC.x and c.bounds.w==originalC.w and d.bounds.x==originalD.x and d.bounds.w==originalD.w)
assert(not next(WindowTiling.originalLayouts))
print("window_tiling OK")
