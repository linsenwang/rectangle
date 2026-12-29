-- 模拟焦点切换、失联窗口、微信文章与主窗口，不向真实应用发送指令。
package.path = "./lib/?.lua;" .. package.path
local now, front, focused, failFocus = 100
local rawReads, globalScans = 0, 0
local callbacks = {}
local primary = {frame = function() return {x=0, y=25, w=1600, h=875} end}
local left = {frame = function() return {x=-1600, y=25, w=1600, h=875} end}
local function noop() end
Shortcuts = {bind = noop}
hs = {
    timer = {secondsSinceEpoch = function() return now end, doEvery = noop},
    screen = {find = function(frame) return frame.x < 0 and left or primary end},
    application = {frontmostApplication = function() return front end},
    window = {
        focusedWindow = function()
            rawReads = rawReads + 1
            if failFocus then error("AX busy") end
            return focused
        end,
        allWindows = function() globalScans = globalScans + 1 return {} end,
        filter = {
            windowFocused = "focus", windowUnfocused = "blur", windowDestroyed = "destroy",
            new = function()
                return {subscribe = function(_, event, cb) callbacks[event] = cb end}
            end,
        },
    },
}
dofile("lib/window_geometry.lua")
dofile("lib/window_focus.lua")
dofile("lib/window_actions.lua")

local function app(name, bundle)
    return {
        names = 0, scans = 0, windows = {},
        name = function(self) self.names = self.names + 1 return name end,
        bundleID = function() return bundle end,
        focusedWindow = function(self) return self.focused end,
        mainWindow = function(self) return self.main end,
        allWindows = function(self) self.scans = self.scans + 1 return self.windows end,
    }
end

local function window(id, owner, label, x, y, width)
    local win = {
        frames = 0, titles = 0, id = function() return id end,
        application = function() return owner end,
        isStandard = function() return true end,
        isMinimized = function() return false end,
        title = function(self) self.titles = self.titles + 1 return label end,
        frame = function(self)
            self.frames = self.frames + 1
            return {x=x or 50, y=y or 80, w=width or 550, h=500}
        end,
        screen = function(self) return hs.screen.find(self:frame()) end,
    }
    owner.windows[#owner.windows + 1] = win
    return win
end

-- 缓存仅覆盖当前焦点。窗口失焦、关闭或系统时间回拨时立即失效。
local editor, browser = app("Editor"), app("Browser")
local first, second = window(1, editor), window(2, editor)
front, focused = editor, first
callbacks.focus(first)
assert(hs.window.focusedWindow() == first and hs.window.focusedWindow() == first and rawReads == 1)
focused = second
callbacks.blur(first)
assert(hs.window.focusedWindow() == second and rawReads == 2)
callbacks.focus(second)
assert(hs.window.focusedWindow() == second)
focused = nil
callbacks.destroy(second)
assert(hs.window.focusedWindow() == nil)
now, focused = 90, first
assert(hs.window.focusedWindow() == first)

-- 系统短暂返回上一应用时，不应把按键操作落到后台窗口。
front = browser
invalidateFocusedWindowCache()
assert(not hs.window.focusedWindow())
local web = window(3, browser)
browser.main = web
browser.focusedWindow = function() error("no focused window") end
now = now + 1
assert(hs.window.focusedWindow() == web)
first.application = function() error("closed") end
now = now + 1
assert(hs.window.focusedWindow() == web)
failFocus = true
now = now + 1
assert(hs.window.focusedWindow() == web)
failFocus = false

-- 微信文章窗口与搜索窗口同标题，用户选中的文章优先。可见槽位仍能操作。
local wechat = app("WeChat", "com.tencent.xinWeChat")
local article = window(4, wechat, "WeChat (Window)", -1550, 40)
local main = window(5, wechat, "微信")
front, focused = wechat, article
EdgeDock = {slots = {[7] = {winId=4, isShowing=true}}}
callbacks.focus(article)
assert(hs.window.focusedWindow() == article)
assert(article.frames == 1 and article.titles == 0 and wechat.scans == 0 and wechat.names == 1)

-- 屏幕四边之外、异常引用和搜索框都不能抢走候选，负原点屏幕上的正常窗口仍合法。
EdgeDock.slots[7].isShowing = false
local broken = window(6, wechat, "WeChat")
broken.title = function() error("closed") end
window(7, wechat, "WeChat", -3000, 50, 1100)
window(8, wechat, "WeChat", 1600, 50, 1100)
window(9, wechat, "WeChat", 50, -600, 1100)
window(10, wechat, "WeChat", 50, 900, 1100)
window(11, wechat, "WeChat (Window)", 40, 50, 1200)
local badId = window(12, wechat, "Weixin")
badId.id = function() error("window gone") end
invalidateFocusedWindowCache()
assert(hs.window.focusedWindow() == main and main.frames == 1 and wechat.scans == 1)
main.isMinimized = function() return true end
invalidateFocusedWindowCache()
assert(not hs.window.focusedWindow(), "没有合格候选时不能操作隐藏窗口")
local chat = window(13, wechat, "会话")
invalidateFocusedWindowCache()
assert(hs.window.focusedWindow() == chat)

-- 同名分身不套用主实例的微信选择逻辑。
local clone = app("WeChat", "com.example.WeChat2")
local cloneWindow = window(14, clone, "WeChat")
front, focused = clone, cloneWindow
callbacks.focus(cloneWindow)
assert(hs.window.focusedWindow() == cloneWindow and clone.scans == 0 and cloneWindow.frames == 0)

-- 严格查找允许隐藏或最小化的主窗口，排除无效 ID 和无法读取几何的引用。
local strictApp = app("微信", "com.tencent.xinWeChat")
local stale = window(15, strictApp, "Weixin")
stale.frame = function() error("gone") end
window(0, strictApp, "WeChat", 0, 25, 1500)
hs.application.applicationsForBundleID = function() return {strictApp} end
assert(not findWeChatMainWindow() and globalScans == 0)
local strict = window(16, strictApp, "微信")
strict.isMinimized = function() return true end
hs.application.applicationsForBundleID = function()
    return {{allWindows=function() error("restarting") end}, strictApp}
end
assert(findWeChatMainWindow() == strict and globalScans == 0)
hs.application.applicationsForBundleID = function() error("unsupported") end
hs.window.allWindows = function() return {cloneWindow, strict, badId} end
assert(findWeChatMainWindow() == strict)
hs.window.allWindows = function() error("AX busy") end
assert(not findWeChatMainWindow())
print("window_focus OK")
