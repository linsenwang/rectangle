-- lua tests/window_operations.lua。模拟窗口桥接调用，不操作真实桌面。
package.path = "./lib/?.lua;" .. package.path
local function rect(x, y, w, h) return {x=x, y=y, w=w, h=h} end
local function screen(id)
    return {id=function() return id end, name=function() return "Main" end, frame=function() return rect(0,0,1600,900) end}
end
local main, other = screen(1), screen(2)
local frames, screens, ordered, scans = 0, 0, 0, 0
local moves, resizes, notice = 0, 0
local function window(id, display, x, w)
    return {
        id=function() return id end, isStandard=function() return true end,
        isMinimized=function() return false end, application=function() end,
        bounds=rect(x,100,w,500),
        frame=function(self) frames = frames + 1 return self.bounds end,
        screen=function() screens = screens + 1 return display end,
        setFrame=function(self, f) resizes = resizes + 1 self.bounds = f end,
        setTopLeft=function(self, x, y)
            moves = moves + 1
            self.bounds = rect(x, y, self.bounds.w, self.bounds.h)
        end,
        focus=function(self) self.focused = true end,
    }
end
local a, b, c, d = window(1,main,700,600), window(2,main,100,400),
    window(3,other,0,400), window(4,main,300,200)
local windows = {a,c,b,d}
local candidates, appScans = nil, 0
local owner = {name=function() return "Sample" end, pid=function() return 11 end,
    allWindows=function() appScans=appScans+1 return windows end}
for _, win in ipairs(windows) do win.application = function() return owner end end
local keys, focusChanged = {}
local function noop() end
Shortcuts = {bind=function(key, fn) keys[key]=fn end, get=function() return {label='test'} end}
notify = function(_, text) notice = text end
Alert = {show = function(text) notice = text end}
hs = {
    application = {frontmostApplication=noop},
    window = {
        focusedWindow=function() return a end,
        orderedWindows=function() ordered = ordered + 1 return windows end,
        allWindows=function() scans = scans + 1 return windows end,
        filter = {windowFocused="focus", new=function()
            return {subscribe=function(_, event, fn, immediate)
                    assert(event=="focus" and immediate)
                    focusChanged = fn
                    fn(a)
                end,
                setSortOrder=noop, getWindows=function() return candidates or windows end}
        end},
    },
    geometry = {rect=rect}, timer = {secondsSinceEpoch=os.time, doEvery=noop},
}
dofile("lib/config.lua")
margin = {left=0,right=0,top=0,bottom=0,inner=0}
displayMargins = {screen_1={top=0}}
dofile("lib/window_geometry.lua")
dofile("lib/window_focus.lua")
dofile("lib/window_actions.lua")
dofile("lib/window_split.lua")

-- 原生移动会分别向下取整。奇数尺寸、负原点和不能被三整除的屏宽都要保持各条间距。
do
    local original = margin
    margin = {left=10,right=10,top=7,bottom=4,inner=40}
    for width=1024,3072 do
        local sf = rect(width%2==0 and 0 or -width,-211,width,888)
        local function region(kind, pos)
            local f = layoutFrameFor({type=kind,pos=pos,ratio=0.5},sf)
            for _,v in ipairs({f.x,f.y,f.w,f.h}) do assert(v==math.floor(v)) end
            return f
        end
        local x, y = sf.x+10, sf.y+7
        local right, bottom = sf.x+width-10, sf.y+sf.h-4
        local l, m, r = region("third",1), region("third",2), region("third",3)
        assert(l.x==x and l.x+l.w+40==m.x and m.x+m.w+40==r.x and r.x+r.w==right)
        l, r = region("left-half"), region("right-half")
        assert(l.x==x and l.x+l.w+40==r.x and r.x+r.w==right)
        local tl, tr, br = region("corner","tl"), region("corner","tr"), region("corner","br")
        assert(tl.x==x and tl.x+tl.w+40==tr.x and tr.x+tr.w==right)
        assert(tr.y==y and tr.y+tr.h==br.y and br.y+br.h==bottom)
        local top, lower = region("top-half"), region("bottom-half")
        assert(top.y==y and top.y+top.h==lower.y and lower.y+lower.h==bottom)
    end
    margin.left, margin.right = 900, 900
    assert(not layoutFrameFor({type="left-half", ratio=0.5}, rect(0,0,1600,900)))
    margin = original
end

-- 首个同屏候选之后的窗口不再查询；再按对调，跨屏时回退首个可用窗口。
keys.stitch()
assert(a.bounds.x == 640 and b.bounds.x == 0 and c.bounds.y == 100)
assert(frames == 3 and screens == 3)
assert(resizes == 2 and moves == 0)
keys.stitch()
assert(a.bounds.x == 0 and b.bounds.x == 960)
assert(resizes == 2 and moves == 2, "对调只写两个位置")
windows = {a,c}
keys.stitch()
assert(a.bounds.x == 0 and c.bounds.y == 0)

-- 屏幕宽度不能整除时，每扇窗口保留首次分配到的实际宽度，连按不漂移。
local screenFrame = main.frame
main.frame = function() return rect(-1601,25,1601,899) end
a.bounds, b.bounds = rect(-1500,100,500,500), rect(-600,100,500,500)
windows = {a,b}
keys.stitch()
assert(a.bounds.x == -1601 and a.bounds.w == 801 and b.bounds.w == 800)
local initialResizes = resizes
for i = 1, 4 do
    keys.stitch()
    assert(a.bounds.w == 801 and b.bounds.w == 800 and resizes == initialResizes)
    assert(a.bounds.x == (i%2 == 1 and -801 or -1601))
end
main.frame = screenFrame

-- 筛选时失联的窗口不能阻断后续候选。写入中断则回滚另一扇，不能提示成功。
local stale = window(5,main,0,500)
local hidden = window(6,main,0,500)
stale.id = function() error("window gone") end
hidden.isVisible = function() return false end
windows = {a,stale,hidden,b}
a.bounds, b.bounds = rect(100,60,600,500), rect(800,60,400,500)
local setFrame = b.setFrame
b.setFrame = function() error("mock second write") end
keys.stitch()
assert(notice:find("失败") and a.bounds.x == 100 and a.bounds.w == 600 and b.bounds.x == 800)
b.setFrame = setFrame
keys.stitch()
assert(notice:find("左右拼接") and a.bounds.x == 0 and b.bounds.x == 960)

-- 交换时应只读取一次窗口列表、每个窗口的矩形和屏幕；保留原几何供撤销。
windows = {a,b,c,d}
a.bounds, b.bounds = rect(0,0,800,900), rect(800,0,800,900)
focusChanged(b)
focusChanged(a)
frames, screens = 0, 0
keys.swap()
assert(a.bounds.x == 800 and b.bounds.x == 0 and b.focused)
assert(ordered == 1 and frames == 2 and screens == 2)
assert(windowHistory[1].x == 0 and windowHistory[2].x == 800)
a.bounds = rect(147,30,626,423)
frames, screens = 0, 0
keys.left()
assert(frames == 1 and screens == 1 and windowHistory[1].x == 147)
keys.left()
assert(a.bounds.w > 1000)
keys.undo()
assert(a.bounds.x == 147)

-- 本机 hs.window:screen() 会再次调用 self:frame()。在已知矩形时直接用 hs.screen.find。
local displays = {other, main}
local displayReads, screenLists, fullFrames = 0, 0, 0
local function position(display, x, y)
    display.fullFrame = function()
        fullFrames = fullFrames + 1
        return rect(x, y, 1600, 900)
    end
    display.frame = function()
        displayReads = displayReads + 1
        return rect(x, y, 1600, 900)
    end
end
position(main, 0, 0)
position(other, 1600, 0)
hs.screen = {
    allScreens = function() screenLists = screenLists + 1 return displays end,
    find = function(f) return f.x >= 1600 and other or main end,
}
for _, win in ipairs(windows) do
    win.screen = function(self) screens = screens + 1 return hs.screen.find(self:frame()) end
end
c.bounds = rect(1900, 0, 400, 400)
windows = {a,c,b,d}
a.bounds, b.bounds = rect(100,50,500,480), rect(900,50,500,480)
frames, screens = 0, 0
keys.stitch()
assert(a.bounds.x == 0 and b.bounds.x == 800 and frames == 3 and screens == 0)
assert(screenLists == 1 and fullFrames == 2, "跨屏候选共用一次屏幕枚举")
local oldMoves, oldResizes = moves, resizes
frames, displayReads = 0, 0
keys.swap()
assert(a.bounds.x == 800 and b.bounds.x == 0 and frames == 2 and displayReads == 1)
assert(screenLists == 2 and fullFrames == 4, "交换窗口重新读取一次屏幕列表和各自的全屏区域")
assert(moves == oldMoves + 2 and resizes == oldResizes)

-- 第二扇窗口拒绝交换时，恢复第一扇，不覆盖撤销点或抢走焦点。
local historyA, historyB = windowHistory[1], windowHistory[2]
local move = b.setTopLeft
b.setTopLeft = function() error("window closed") end
b.focused = false
keys.swap()
assert(a.bounds.x == 800 and b.bounds.x == 0 and not b.focused and notice:find("失败"))
assert(windowHistory[1] == historyA and windowHistory[2] == historyB)
b.setTopLeft = move
local readFrame = b.frame
b.frame = function() return nil end
keys.swap()
assert(a.bounds.x == 800 and not b.focused)
b.frame = readFrame

-- isVisible 不能排除别的桌面。拼接时同一进程只查询一次，交换时复用当前层叠列表。
candidates, windows, appScans = {a,b,d}, {a,d}, 0
a.bounds, b.bounds, d.bounds = rect(30,60,600,500), rect(820,60,600,500), rect(940,20,500,400)
keys.stitch()
assert(appScans==1 and d.bounds.y==0 and b.bounds.x==820 and b.bounds.y==60)
local before = a.bounds
keys.swap()
assert(a.bounds==before and b.bounds.x==820 and notice:find("当前桌面"))
candidates, windows = nil, {a,b,c,d}
-- 820 / 1600 * 1600 在浮点运算中略小于 820，不应每次互换后左移一个像素。
a.bounds = rect(30,60,600,500)
keys.swap()
assert(a.bounds.x==820 and b.bounds.x==30)
-- 辅助应用不在 orderedWindows 中，允许按候选进程补查一次，不能猜测前后顺序。
local orderedWindows = hs.window.orderedWindows
hs.window.orderedWindows = function() return {} end
owner.kind, appScans, b.focused = function() return 0 end, 0, false
keys.swap()
assert(a.bounds.x==30 and b.bounds.x==820 and appScans==1 and not b.focused)
windows = {a}
keys.swap()
assert(a.bounds.x==30 and b.bounds.x==820 and appScans==2 and notice:find("当前桌面"))
hs.window.orderedWindows, windows = orderedWindows, {a,b,c,d}

-- 循环应经过中间位置，按相反方向则从新方向的起点开始。
local function thirds(key, order)
    for _, pos in ipairs(order) do
        frames = 0
        keys[key]()
        assert(frames == 1 and math.abs(a.bounds.x - (pos-1)*1600/3) < 1)
        assert(math.abs(a.bounds.w - 1600/3) < 1 and a.bounds.h == 900)
    end
end
thirds("thirdLeft", {1,2,3,1,2})
thirds("thirdRight", {3,2,1,3})
keys.undo()
assert(a.bounds.x == 0, "三分屏仍可撤销到上一个位置")

-- 大间距下左右循环必须扣除内边距。写入失败不能推进循环或覆盖还原点。
margin.inner = 120
cleanupWindowState(windows)
a.bounds = rect(137,40,500,480)
for _, key in ipairs({"left", "right"}) do
    keys[key]()
    assert(a.bounds.w == 740)
    local resize = a.setFrame
    a.setFrame = function() error("mock write") end
    keys[key]()
    a.setFrame = resize
    for _, ratio in ipairs({2/3,5/6,1/2}) do
        keys[key]()
        assert(math.abs(a.bounds.w - 1480 * ratio) < 1)
        local x = key == "left" and 0 or 1600 - a.bounds.w
        assert(math.abs(a.bounds.x - x) < 1)
    end
    keys.undo()
    assert(a.bounds.x == 137 and a.bounds.w == 500)
end
margin.inner = 0
cleanupWindowState(windows)

-- 手动摆好的居中位置在首次半屏前也可建立还原点。
a.bounds = rect(550,210,500,480)
keys.left()
keys.left()
keys.undo()
assert(a.bounds.x == 550 and a.bounds.y == 210 and a.bounds.w == 500)
a.bounds = rect(137,40,500,480)

-- 居中、贴边只写位置。重复同一操作无需重写，也不能把原先的撤销点冲掉。
oldMoves, oldResizes, frames = moves, resizes, 0
keys.center()
keys.center()
assert(frames == 2 and a.bounds.x == 550 and a.bounds.y == 210)
keys.undo()
assert(a.bounds.x == 137 and moves == oldMoves + 1 and resizes == oldResizes + 1)
oldMoves, oldResizes = moves, resizes
keys.edgeLeft()
keys.edgeRight()
assert(a.bounds.x == 1100 and a.bounds.w == 500 and moves == oldMoves + 2 and resizes == oldResizes)

-- 切屏只读每块屏幕一次，避免排序重复取 frame。窗口所在屏幕与目标屏幕的边距不同。
local west = screen(3)
position(west, -1600, 0)
displays = {other, main, west}
displayMargins.screen_2 = {left=20, right=40, inner=10}
a.bounds = rect(0,0,800,900)
frames, displayReads, screenLists, fullFrames = 0, 0, 0, 0
keys.otherScreen()
assert(a.bounds.x == 1620 and a.bounds.w == 765 and frames == 1 and displayReads == 3)
assert(screenLists == 1 and fullFrames == 3, "当前屏幕匹配和选下一屏共用同一轮枚举")
assert(displays[1] == other)
keys.otherScreen()
assert(a.bounds.x == -1600 and a.bounds.w == 800)

-- 手动固定为自由布局后，即使尺寸接近半屏也应按原比例移动，取消固定才按边距重新分栏。
local mode = {type="free", pinned=true, relX=0, relY=0, relW=786/1600, relH=1}
local applied = 0
WindowProfile = {
    getMode = function() return mode end,
    apply = function(win, layout)
        assert(win == a and layout == mode)
        applied = applied + 1
    end,
}
other.frame = function() return rect(1600,0,1200,750) end
a.bounds = rect(0,0,786,900)
keys.otherScreen()
assert(a.bounds.x == 1600 and a.bounds.w == 589.5 and a.bounds.h == 750)
mode = nil
a.bounds = rect(0,0,786,900)
keys.otherScreen()
assert(a.bounds.x == 1620 and a.bounds.w == 565)

-- 连续左右跨屏只重放最后一次。没有相邻屏幕，或用户已切换布局时，不再写回旧属性。
local timers = {}
AutoPolicy = {async = {
    after = function(delay, callback)
        assert(delay == 0.15)
        local timer = {fire=callback}
        timers[#timers+1] = timer
        return timer
    end,
    cancel = function(timer) timer.cancelled = true end,
}}
mode = {type="left-half", ratio=0.5}
a.moveOneScreenWest = function(self) return self end
a.moveOneScreenEast = function(self) return self end
keys.west()
keys.east()
assert(#timers == 2 and timers[1].cancelled)
timers[1].fire()
timers[2].fire()
assert(applied == 1)
keys.west()
mode = {type="maximized"}
timers[3].fire()
a.moveOneScreenEast = noop
keys.east()
assert(applied == 1 and #timers == 3)
keys.west()
EdgeDock = {slots={[3]={winId=1, win=a, isShowing=false}}}
timers[4].fire()
keys.west()
assert(applied == 1 and #timers == 4, "窗口刚被藏入槽位时不能继续跨屏或补写位置")
EdgeDock = nil
WindowProfile, AutoPolicy = nil, nil

-- 焦点窗口在按键与读几何之间关闭，所有定位操作都应退出并保留现有还原记录。
local stored, read = windowHistory[1], a.frame
local buttons = {"left","right","top","maximize","center","height","large","topLeft",
    "topRight","bottomLeft","bottomRight","thirdLeft","thirdRight","wider","narrower",
    "edgeLeft","edgeRight","otherScreen","swap","stitch"}
oldMoves, oldResizes = moves, resizes
for _, bad in ipairs({function() end, function() error("mock AX") end}) do
    a.frame = bad
    for _, key in ipairs(buttons) do keys[key]() end
    assert(moves == oldMoves and resizes == oldResizes and windowHistory[1] == stored)
end
a.frame = read

-- macOS 仍将隐藏的窗口报告为焦点时，普通布局键不得将其挪出槽位。
local docked = {winId=1, win=a, isShowing=false}
EdgeDock = {slots={[7]=docked}}
local last = rect(137,40,500,480)
windowHistory[1] = last
a.bounds = rect(1599,899,500,480)
frames = 0
for _, key in ipairs(buttons) do keys[key]() end
keys.undo()
assert(frames==0 and a.bounds.x==1599 and windowHistory[1]==last)
docked.isShowing = true
keys.undo()
assert(a.bounds.x==137 and not windowHistory[1], "显示中的槽位仍可正常使用布局键")
EdgeDock = nil

-- 按 bundle 确定微信实例，仅在接口失败时回退全局枚举。
b.bounds, d.bounds = rect(120,60,800,650), rect(300,80,500,450)
local wechat = {bundleID=function() return "com.tencent.xinWeChat" end,
    allWindows=function() return {d,b,c} end}
hs.application.applicationsForBundleID = function(bundle)
    assert(bundle == "com.tencent.xinWeChat")
    return {wechat}
end
for _, win in ipairs({b,c,d}) do win.application = function() return wechat end end
b.title, c.title, d.title = function() return "WeChat" end, function() return "文章" end, function() return "微信" end
assert(findWeChatMainWindow() == b and scans == 0)
hs.application.applicationsForBundleID = function() return {} end
assert(not findWeChatMainWindow() and scans == 0)
hs.application.applicationsForBundleID = function() error("模拟旧接口") end
assert(findWeChatMainWindow() == b and scans == 1)
print("window_operations OK")
