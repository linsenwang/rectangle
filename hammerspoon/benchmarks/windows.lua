-- 离线回放双屏平铺与撤销，包含快捷键写入后 WindowProfile 的实际几何回读。
package.path = (arg[1] or "lib") .. "/?.lua;" .. package.path
local function rect(x,y,w,h) return {x=x,y=y,w=w,h=h} end
local function noop() end
local function yes() return true end
local function no() return false end
local function watcher() return {start=noop,stop=noop,subscribe=noop} end
local function clock() return 100 end
local calls, reads, writes = 0, 0, 0
local function display(id, x, w, h)
    return {
        id=function() return id end, name=function() return "Display " .. id end,
        -- ScreenFrame 已有可用区域缓存。Hammerspoon 的 fullFrame 仍要查主屏。
        frame=function() return rect(x,24,w,h-24) end,
        fullFrame=function() hs.screen.allScreens() return rect(x,0,w,h) end,
    }
end
local screens = {display(1,0,1600,900), display(2,1600,1920,1080)}
local function main() return screens[1] end

-- 与 hs.screen.find(rect) 一样按最大相交面积选屏。回放中的窗口始终有屏内区域。
local function find(f)
    local best, area = nil, 0
    for _, screen in ipairs(hs.screen.allScreens()) do
        local s = screen:fullFrame()
        local w = math.min(f.x+f.w, s.x+s.w) - math.max(f.x, s.x)
        local h = math.min(f.y+f.h, s.y+s.h) - math.max(f.y, s.y)
        if w > 0 and h > 0 and w*h > area then best,area = screen,w*h end
    end
    return assert(best)
end

local windows, original, keys = {}, {}, {}
local function all() return windows end
local app = {name=function() return "Editor" end, pid=function() return 10 end, allWindows=all}
local function owner() return app end
for id=1,33 do
    original[id] = rect((id==3 and 1700 or 100)+id,50+id,480,300)
    windows[id] = {
        id=function() return id end, application=owner, isStandard=yes, isVisible=yes,
        isFullScreen=no, isMinimized=no, subrole=function() return "AXStandardWindow" end,
        title=function() return "Document "..id end, bounds=original[id],
        frame=function(self) reads=reads+1 return self.bounds end,
        screen=function(self) return find(self:frame()) end,
        setFrame=function(self,f) writes=writes+1 self.bounds=f end,
    }
end

hs = {
    window={allWindows=all, orderedWindows=all, filter={new=watcher},
        get=function(id) return windows[id] end, focusedWindow=function() return windows[1] end},
    screen={allScreens=function() calls=calls+1 return screens end, mainScreen=main,
        find=find, watcher={new=watcher}},
    application={applicationForPID=owner}, mouse={getCurrentScreen=main},
    timer={delayed={new=watcher},doEvery=watcher,doAfter=watcher,secondsSinceEpoch=clock},
    geometry={rect=rect}, caffeinate={watcher={new=watcher}},
}
Shortcuts = {inCallback=true, bind=function(name, fn) keys[name]=fn end}
AutoPolicy = {async={after=watcher,every=watcher,cancel=noop}}
package.loaded.feedback = {show=noop,logger=function() return noop end}
require("config")
require("window_geometry")
require("window_actions")
require("window_tiling")
require("window_profile")

local function run(key)
    calls, reads, writes = 0, 0, 0
    keys[key]()
    assert(writes == #windows, "未处理全部窗口")
    print(("%-9s %-8s  屏幕枚举 %3d  窗口读取 %3d  写入 %2d"):format(TilingConfig.mode,key,calls,reads,writes))
end
for _, mode in ipairs({"single","multi","perScreen"}) do
    TilingConfig.mode = mode
    run("tileAll")
    run("untile")
    for i, w in ipairs(windows) do
        local a,b = original[i],w.bounds
        assert(a.x==b.x and a.y==b.y and a.w==b.w and a.h==b.h, "未还原窗口 "..i)
    end
end
