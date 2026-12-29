-- lua tests/config.lua。用模拟的窗口和辅助功能对象检查配置及窗口操作。
package.path = "./lib/?.lua;" .. package.path
local time, current, front, reads = 0, nil, nil, 0
local ax = { AXEnhancedUserInterface = true }
function ax:attributeValue(key) return self[key] end
function ax:setAttributeValue(key, value) self[key] = value return self end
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

-- 只有屏幕规则时不查所属应用；默认值缺少字段时仍补零，避免分屏计算得到 nil。
do
    local isolated = {application=function() error("不能访问应用") end, screen=win.screen}
    appMargins = {}
    local defaults = getAppMargin(isolated)
    assert(defaults.top==0 and defaults.bottom==0 and defaults.inner==40)
    displayMargins = {External={bottom=12}}
    assert(getAppMargin(isolated, right).bottom==12 and screenReads==0)
    appMargins = {browser={right=100}}
end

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

-- win:screen() 在 Hammerspoon 内部会再次读取 frame。已知位置时直接用同一快照选屏。
local snapshot = {x=-20,y=10,w=800,h=600}
local before = screenReads
hs.screen = {find = function(f) assert(f == snapshot) return left end}
left.frame = function() return area end
local max, display = getWinScreen(win, snapshot)
assert(max == area and display == left and before == screenReads)
assert(screenForWindowFrame(win) == right and screenReads == before + 1)
local lists, frames, fallback = 0, 0, 0
hs.screen.allScreens = function() lists=lists+1 return {left,right} end
hs.screen.find = function() fallback=fallback+1 return right end
left.fullFrame = function() frames=frames+1 return {x=-1000,y=0,w=1000,h=600} end
right.fullFrame = function() frames=frames+1 return {x=0,y=0,w=1200,h=700} end
local batch = {}
for i=-500,0 do
    local selected = screenForWindowFrame(win, {x=i,y=0,w=500,h=100}, batch)
    assert(selected == (i<=-250 and left or right))
end
assert(lists==1 and frames==2 and fallback==0, "同批选屏只查一次全屏区域")
assert(screenForWindowFrame(win, {x=1300,y=800,w=500,h=100},batch)==right and fallback==1)
screenForWindowFrame(win, snapshot, {})
assert(lists==2 and frames==4)
hs.screen = nil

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
-- 同尺寸移动只写一次位置，尺寸改变时仍走零时长的 setFrame。
local moves, resizes = 0, 0
win.setTopLeft = function(_, x, y)
    assert(not ax.AXEnhancedUserInterface and x == 740 and y == 100)
    moves = moves + 1
end
win.setFrame = function(_, _, duration)
    assert(not ax.AXEnhancedUserInterface and duration == 0)
    resizes = resizes + 1
end
local target = {x=740, y=100.5, w=700, h=650}
assert(setWinFrame(win, target, nil, {w=700, h=650}))
assert(moves == 1 and resizes == 0 and ax.AXEnhancedUserInterface)
assert(setWinFrame(win, target, nil, {w=600, h=650}))
assert(moves == 1 and resizes == 1 and ax.AXEnhancedUserInterface)
-- 兼容只提供 setFrame 的窗口；已经失效的 AX 对象不会写入新历史或中断后续操作。
win.setTopLeft = nil
assert(setWinFrame(win, target, nil, {w=700, h=650}))
assert(resizes == 2 and touches == 4)
local function gone() error("window closed") end
local stale = setmetatable({id=gone}, {__index=win})
assert(not setWinFrame(stale, target))
stale.id, stale.application = function() return 12 end, gone
assert(not setWinFrame(stale, target))
assert(resizes == 2 and touches == 4 and ax.AXEnhancedUserInterface)
local transient = setmetatable({id=function() return 13 end, isStandard=gone}, {__index=win})
assert(not setWinFrame(transient, target))
transient.isStandard = win.isStandard
assert(setWinFrame(transient, target), "一次 AX 查询异常不能让下次正常操作失效")
assert(resizes == 3 and touches == 5)
local otherWindow = setmetatable({isStandard=function() return false end}, {__index=win})
assert(not setWinFrame(otherWindow, target), "复用 ID 的非标准窗口不能继承旧对象的检查结果")
local oldSlot = {winId=11, win=otherWindow, appName="Other"}
EdgeDock.slots[7] = oldSlot
assert(dockSlotOf(otherWindow,11)==oldSlot)
assert(not dockSlotOf(win,11), "不同应用复用窗口 ID 时不继承旧槽位")
oldSlot.appName="Browser"
assert(dockSlotOf(win,11)==oldSlot, "同一窗口的另一个 AX 引用仍匹配")
oldSlot.appName="Localized Browser"
EdgeDock.bundleMap = {["Localized Browser"]="com.example.browser"}
app.bundleID = function() return "com.example.browser" end
assert(dockSlotOf(win,11)==oldSlot, "名称本地化后相同的应用标识仍匹配")
EdgeDock.slots[7] = nil
windowHistory[11] = target
cleanupWindowState({stale, win, {id=gone}})
assert(windowHistory[11] == target)
local expired = {id=gone, frame=gone}
assert(not saveWindowState(expired))
restoreWindow(expired)
assert(saveWindowState(expired, target, 14) == target and windowHistory[14]==target)
local all = hs.window.allWindows
hs.window.allWindows = gone
cleanupWindowState()
hs.window.allWindows = all
assert(windowHistory[14]==target, "枚举失败不能清空还原记录")
local trackedReads = 0
WindowProfile.windowFilter = {getWindows=function()
    trackedReads=trackedReads+1
    return {win}
end}
cycleState[11], thirdCycleState[11] = 1, {pos=1}
cleanupWindowState({})
assert(windowHistory[11]==target and cycleState[11] and thirdCycleState[11] and not windowHistory[14])
assert(trackedReads==1, "切换桌面后还原记录和循环状态共用同一份过滤器列表")
cleanupWindowState({win})
assert(trackedReads==1, "全部命中时无需补查")
WindowProfile.windowFilter = nil
windowHistory[11], cycleState[11], thirdCycleState[11] = {}, {}, {}
windowStateCleanupTimer.fire()
assert(not windowHistory[11] and not cycleState[11] and not thirdCycleState[11])
hs.window.allWindows = function() error("无历史记录时不应遍历窗口") end
windowStateCleanupTimer.fire()
print("config OK")
