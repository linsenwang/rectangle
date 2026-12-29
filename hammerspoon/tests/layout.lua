-- lua tests/layout.lua。两套快捷键共用同一组模拟窗口，所有布局只保存在内存中。
package.path = "./lib/?.lua;" .. package.path
local function rect(x, y, w, h) return {x=x, y=y, w=w, h=h} end
local nameReads, titleReads, frameReads, fullReads = 0, 0, 0, 0
local function screen(id, bounds)
    return {
        id = function() return id end, name = function() nameReads = nameReads + 1 return "屏幕" .. id end,
        bounds = bounds, frame = function(self) return self.bounds end,
        fullFrame = function(self) fullReads = fullReads + 1 return self.bounds end,
    }
end
local primary = screen(1, rect(0, 0, 1000, 800))
local external = screen(2, rect(-800, 0, 800, 600))
local screens = {external, primary}
local function window(id, name, x)
    local app = { name = function() return name end }
    return {
        application = function() return app end, screen = function() return primary end,
        id = function() return id end, isStandard = function() return true end,
        title = function(self) titleReads = titleReads + 1 return self.label end, label = "同名",
        frame = function(self) frameReads = frameReads + 1 return self.bounds end, bounds = rect(x, 10, 300, 780),
        setFrame = function(self, frame) self.bounds = frame self.writes = self.writes + 1 end,
        writes = 0,
    }
end
local a, b = window(1, "浏览器", 100), window(2, "浏览器", 400)
local docked, other = window(3, "浏览器", 999), window(4, "编辑器", 0)
local windows = {a, b, docked, other}
local windowReads, screenReads = 0, 0
hs = {
    timer = {doEvery = function() end, secondsSinceEpoch = os.time},
    geometry = {rect = rect},
    window = {allWindows = function() windowReads = windowReads + 1 return windows end},
    screen = {
        allScreens = function() screenReads = screenReads + 1 return screens end,
        mainScreen = function() return primary end,
    },
}
EdgeDock = {slots = {[7] = {winId = 3}}}
local keys, files, writeError, readError, title = {}, {}
Shortcuts = { bind = function(id, fn) keys[id] = fn end }
Alert = { show = function() end }
function notify(msg, detail) title = msg .. detail end
CONFIG_PATH = "/mock/"
DisplayLayoutConfig = { stateFile = "display.json" }
package.loaded.state_file = {
    read = function(path)
        if readError then return nil, "invalid JSON" end
        if not files[path] then return nil, "missing", 2 end
        return files[path]
    end,
    write = function(path, data)
        if writeError then return nil, "write failed" end
        files[path] = data
        return true
    end,
}
require("window_geometry")
require("workspace_layout")
require("display_layout")
assert(screenReads == 0 and windowReads == 0)
assert(not WorkspaceLayout.save("a/b") and not WorkspaceLayout.save("  "))
assert(WorkspaceLayout.save("办公"))
assert(nameReads == 1, "同屏多个窗口只查一次显示器名称")
local saved = files["/mock/layout_办公.json"]
assert(#saved == 3 and saved[1].winId == 1 and saved[3].winId == 4)
writeError = true
assert(not WorkspaceLayout.save("办公") and WorkspaceLayout.savedLayouts["办公"] == saved)
writeError = false

-- 交换枚举顺序并改变屏幕原点与尺寸，同标题窗口仍各自恢复一次。
windows = {docked, b, a, other}
primary.bounds = rect(50, 20, 2000, 1600)
WorkspaceLayout.savedLayouts = {}
assert(WorkspaceLayout.restore("办公"))
assert(a.bounds.x == 250 and b.bounds.x == 850 and b.bounds.y == 40 and b.bounds.w == 600)
assert(a.writes == 1 and b.writes == 1 and docked.writes == 0)
assert(screenReads == 1 and windowReads == 3)

-- 没有 ID 和屏幕尺寸的旧工作区仅按标题匹配，不挪动标题不同的窗口。
files["/mock/layout_old.json"] = {
    {app="浏览器", title="同名", x=10, y=0, w=250, h=100},
    {app="浏览器", title="同名", x=20, y=0, w=250, h=100},
    {app="浏览器", title="同名", x=30, y=0, w=250, h=100},
    {app="编辑器", title="找不到", x=40, y=0, w=250, h=100},
    false, {app="浏览器"},
}
assert(WorkspaceLayout.restore("old"))
assert(b.bounds.x == 10 and a.bounds.x == 20 and other.writes == 1 and docked.writes == 0)

keys.saveDisplay()
local display = files["/mock/display.json"]
assert(#display["1_2"] == 3)
screens = {primary}
keys.saveDisplay()
assert(display["1"] and display["1_2"])
readError = true
keys.saveDisplay()
assert(title:find("失败"))
readError = false

-- 复用的 ID 已属于其他应用，不能抢走后面的精确匹配。旧布局可缺少 screenH。
screens = {primary, external}
display["1_2"] = {
    {app="浏览器", winId=4, title="旧标题", x=-700, y=50, w=900, h=600, screenName="屏幕2"},
    {app="浏览器", winId=2, title="重命名", x=555, y=90, w=250, h=790, screenH=800, screenId=1},
    {app="浏览器", winId=3, title="同名", x=111, y=99, w=300, h=400},
}
local c = window(5, "浏览器", 0)
c.label = "不同"
windows = {b, a, c, other, docked}
windowReads, screenReads = 0, 0
keys.restoreDisplay()
assert(windowReads == 1 and screenReads == 1)
assert(a.bounds.x == 111 and b.bounds.x == 555 and b.bounds.y == 20 and b.bounds.h == 1600)
assert(c.bounds.x == -800 and c.bounds.w == 800 and other.writes == 1 and docked.writes == 0)
assert(require("layout_snapshot").restore({false, {}}, screens, "display") == 0 and windowReads == 1)

-- 真实的 win:screen() 会再次读取窗口矩形。捕获时只读一遍，显示器布局
-- 全部命中 ID 时无需再查窗口标题或屏幕名称。工作区仍必须校验标题。
local snapshot = require("layout_snapshot")
windows = {a, b, other, docked}
hs.screen.find = function() return primary end
for _, win in ipairs(windows) do
    win.screen = function(self) return hs.screen.find(self:frame()) end
end
frameReads, screenReads, fullReads = 0, 0, 0
local exact = snapshot.capture()
assert(#exact == 3 and frameReads == 3 and screenReads == 1 and fullReads == 2)
titleReads, nameReads = 0, 0
assert(snapshot.restore(exact, screens, "display") == 3)
assert(titleReads == 0 and nameReads == 0)
b.label = "已改名"
assert(snapshot.restore(exact, screens, "workspace") == 2 and titleReads == 3)
assert(snapshot.restore(exact, screens, "display") == 3)

-- 重复的 AX 记录不应占用下一扇同名窗口的名额。
windows = {a, a, b}
local unique = snapshot.capture()
assert(#unique == 2 and unique[1].winId == 1 and unique[2].winId == 2)

-- 生成显示器组合的键时只排序 ID，交叠面积相等仍按实际枚举顺序决定所属屏幕。
local tie = window(20, "跨屏", -125)
tie.bounds = rect(-125,100,300,100)
screens, windows = {external, primary}, {tie, b}
screenReads, fullReads = 0, 0
keys.saveDisplay()
assert(screenReads == 1 and fullReads == 2)
assert(display["1_2"][1].screenId == 2 and display["1_2"][2].screenId == 1)
screens = {primary, external}

-- 捕获、匹配或写入时，单个窗口失联不影响其它窗口。
local missing = window(99, "浏览器", 0)
missing.application = function() error("AX 已失效") end
windows = {missing, a, b}
assert(WorkspaceLayout.save("部分可用") and #WorkspaceLayout.savedLayouts["部分可用"] == 2)
assert(snapshot.restore(exact, screens, "display") == 2)
local originalApp, appReads = a.application, 0
a.application = function()
    appReads = appReads + 1
    if appReads > 1 then error("匹配后关闭") end
    return originalApp()
end
local before = b.writes
assert(snapshot.restore(exact, screens, "display") == 1 and b.writes == before + 1)
a.application = originalApp

-- 没读到有效快照时不覆盖旧文件。屏幕列表里失效的对象不影响其它屏幕。
windows = {missing}
assert(not WorkspaceLayout.save("办公") and files["/mock/layout_办公.json"] == saved)
local savedDisplay = display["1_2"]
keys.saveDisplay()
assert(title:find("失败") and display["1_2"] == savedDisplay)
windows = {a, b, other}
local obsolete = screen(77)
obsolete.frame = function() error("显示器已断开") end
assert(snapshot.restore(exact, {obsolete, primary}, "display") == 3)
assert(snapshot.restore(exact, {obsolete}, "display") == 0)
local broken = {app="浏览器", title="同名", x=math.huge, y=0, w=400, h=300}
assert(snapshot.restore({broken}, screens, "display") == 0)
hs.window.allWindows = function() error("正在唤醒") end
assert(not WorkspaceLayout.save("办公") and files["/mock/layout_办公.json"] == saved)
assert(not WorkspaceLayout.restore("办公"))
hs.window.allWindows = function() return {a, b} end
hs.screen.allScreens = function() error("正在切换显示器") end
assert(not WorkspaceLayout.restore("办公") and title:find("失败"))
keys.saveDisplay()
assert(title:find("失败") and display["1_2"] == savedDisplay)
keys.restoreDisplay()
assert(title:find("失败"))
hs.screen.allScreens = function() return {primary, {id = function() return nil end}} end
keys.saveDisplay()
assert(title:find("失败") and not display["1_nil"])
print("layout OK")
