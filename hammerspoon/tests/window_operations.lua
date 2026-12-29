-- lua tests/window_operations.lua。模拟窗口桥接调用，不操作真实桌面。
package.path = "./lib/?.lua;" .. package.path
local function rect(x, y, w, h) return {x=x, y=y, w=w, h=h} end
local function screen(id)
    return {id=function() return id end, name=function() return "Main" end, frame=function() return rect(0,0,1600,900) end}
end
local main, other = screen(1), screen(2)
local frames, screens, ordered, scans = 0, 0, 0, 0
local function window(id, display, x, w)
    return {
        id=function() return id end, isStandard=function() return true end,
        isMinimized=function() return false end, application=function() end,
        bounds=rect(x,100,w,500),
        frame=function(self) frames = frames + 1 return self.bounds end,
        screen=function() screens = screens + 1 return display end,
        setFrame=function(self, f) self.bounds = f end,
        focus=function(self) self.focused = true end,
    }
end
local a, b, c, d = window(1,main,700,600), window(2,main,100,400),
    window(3,other,0,400), window(4,main,300,200)
local windows = {a,c,b,d}
local keys, focusChanged = {}
local function noop() end
Shortcuts = {bind=function(key, fn) keys[key]=fn end, get=function() return {label='test'} end}
notify = noop
hs = {
    application = {frontmostApplication=noop},
    window = {
        focusedWindow=function() return a end,
        orderedWindows=function() ordered = ordered + 1 return windows end,
        allWindows=function() scans = scans + 1 return windows end,
        filter = {windowFocused="focus", new=function()
            return {subscribe=function(_, _, fn) focusChanged = fn end,
                setSortOrder=noop, getWindows=function() return windows end}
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

-- 首个同屏候选之后的窗口不再查询；再按对调，跨屏时回退首个可用窗口。
keys.stitch()
assert(a.bounds.x == 640 and b.bounds.x == 0 and c.bounds.y == 100)
assert(frames == 3 and screens == 3)
keys.stitch()
assert(a.bounds.x == 0 and b.bounds.x == 960)
windows = {a,c}
keys.stitch()
assert(a.bounds.x == 0 and c.bounds.y == 0)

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

-- 按 bundle 确定微信实例，仅在接口失败时回退全局枚举。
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
