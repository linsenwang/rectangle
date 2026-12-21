-- lua tests/config.lua。用模拟的窗口和辅助功能对象检查配置及窗口操作。
package.path = "./lib/?.lua;" .. package.path
local time, current, front, reads = 0, nil, nil, 0
local ax = { AXEnhancedUserInterface = true }
hs = {
    configdir = "/tmp/custom-hammerspoon/",
    window = {
        focusedWindow = function() reads = reads + 1 return current end,
        allWindows = function() return {} end,
    },
    application = { frontmostApplication = function() return front end },
    axuielement = { applicationElement = function() return ax end },
    timer = {
        secondsSinceEpoch = function() return time end,
        doEvery = function(_, fn) return { fire = fn } end,
    },
}
dofile("lib/config.lua")
assert(CONFIG_PATH == hs.configdir and EDGEDOCK_STATE_FILE == CONFIG_PATH .. "edge_dock_state.json")
assert(not windowStateCleanupTimer and not getAppMargin)
dofile("lib/window_geometry.lua")
dofile("lib/window_focus.lua")

local function screen(id, name)
    return { id = function() return id end, name = function() return name end }
end
local left, right = screen(1, "Left"), screen(2, "External")
local active, screenReads = left, 0
local app = { name = function() return "Browser" end, pid = function() return 7 end }
local win = {
    id = function() return 11 end,
    isStandard = function() return true end,
    application = function() return app end,
    screen = function() screenReads = screenReads + 1 return active end,
}
margin = {left=10, right=10, inner=40}
appMargins = {browser={right=100}}
displayMargins, appDisplayMargins = {}, {}
assert(getAppMargin(win).right == 110 and screenReads == 0)

-- 精确名称优先于 ID，ID 优先于忽略大小写的名称。各层增量叠加。
displayMargins = {Left={left=4}, screen_1={left=90}, external={top=99}, screen_2={top=30}}
appDisplayMargins = {BROWSER={external={right=-50, bottom=3}}}
assert(getAppMargin(win).left == 14)
local area, m = getUsableArea({x=1000,y=0,w=800,h=600}, win, right)
assert(m.right == 60 and area.x == 1010 and area.y == 30 and area.w == 730 and area.h == 567)
assert(getAppMargin(win).left == 14)
active = right
assert(getAppMargin(win).top == 30, "跨屏后立即更新边距")
assert(getAppMargin(win) == getAppMargin(win), "同屏复用缓存")

-- 刚切换应用时，系统可能短暂返回旧窗口。
current, front = win, app
assert(hs.window.focusedWindow() == win and hs.window.focusedWindow() == win and reads == 1)
local other = {}
front = {name=function() return "PWA" end, focusedWindow=function() return other end}
invalidateFocusedWindowCache()
assert(hs.window.focusedWindow() == other)
front.focusedWindow = function() error("mock") end
front.mainWindow = function() return win end
time = time + 0.3
assert(hs.window.focusedWindow() == win)

-- 微信文章窗口可以独立调整，隐藏到槽位后应回退到主窗口。
local wechat = {name=function() return "WeChat" end, bundleID=function() return "com.tencent.xinWeChat" end}
local function wechatWindow(id, title)
    return {
        application=function() return wechat end, id=function() return id end,
        title=function() return title end, isStandard=function() return true end,
        isMinimized=function() return false end, screen=function() return nil end,
        frame=function() return {x=0,y=0,w=800,h=600} end,
    }
end
local article, main = wechatWindow(20, "WeChat (Window)"), wechatWindow(21, "微信")
wechat.allWindows = function() return {article, main} end
current, front = article, wechat
invalidateFocusedWindowCache()
assert(hs.window.focusedWindow() == article)
EdgeDock = {slots={{winId=20, isShowing=false}}}
invalidateFocusedWindowCache()
assert(hs.window.focusedWindow() == main)

-- 写入失败不能留下关闭的辅助功能或记录错误的布局，重试时也须恢复原状态。
local touches = 0
WindowProfile = { touch = function() touches = touches + 1 end }
win.setFrame = function() error("mock setFrame") end
windowHistory[11] = {}
restoreWindow(win)
assert(windowHistory[11] and ax.AXEnhancedUserInterface and touches == 0)
win.setFrame = function(_, _, duration) assert(not ax.AXEnhancedUserInterface and duration == 0) end
restoreWindow(win)
assert(not windowHistory[11] and ax.AXEnhancedUserInterface and touches == 1)
windowHistory[11], cycleState[11], thirdCycleState[11] = {}, {}, {}
windowStateCleanupTimer.fire()
assert(not windowHistory[11] and not cycleState[11] and not thirdCycleState[11])
hs.window.allWindows = function() error("无历史记录时不应遍历窗口") end
windowStateCleanupTimer.fire()
print("config OK")
