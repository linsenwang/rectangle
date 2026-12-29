-- Lua 离线回放。模拟失联、ID 复用和重载期间的用户操作，不碰实际状态文件。
package.path = "./lib/?.lua;" .. package.path
local function noop() end
local function rect(x,y,w,h) return {x=x,y=y,w=w,h=h} end
local screen = {id=function() return 1 end, frame=function() return rect(0,0,1600,1000) end}
local function app(name, pid)
    return {name=function() return name end, pid=function() return pid end, windows={},
        allWindows=function(self) return self.windows end}
end
local reader, other = app("Reader", 1), app("Other", 2)
local current = {}
local function window(owner, id, title)
    local win = {
        id=function() return id end, application=function() return owner end,
        screen=function() return screen end, isStandard=function() return true end,
        title=function() return title end, bounds=rect(50,100,750,800),
        frame=function(self) return self.bounds end, focus=noop, raise=noop,
    }
    current[id] = win
    owner.windows[#owner.windows+1] = win
    return win
end
local a, b = window(reader, 11, "First"), window(reader, 12, "Second")
local foreign = window(other, 21, "First")
local function record(win, index)
    return {slotIndex=index, winId=win:id(), winTitle=win:title(), appName=win:application():name(),
        originalFrame=win:frame(), screenId=1}
end
local function slot(win, index)
    local s = record(win, index)
    s.win = win
    return s
end
local disk, saves, scans, queue = {}, 0, 0, {}
package.loaded.state_file = {
    read=function() return disk end,
    write=function(_, data) disk=data saves=saves+1 return true end,
}
local function after(_, cb) queue[#queue+1] = cb end
local function tick() table.remove(queue,1)() end
local function fail() error("AX unavailable") end
hs = {
    window={get=function(id) scans=scans+1 return current[id] end},
    application={
        get=function() end, runningApplications=function() scans=scans+1 return {reader, other} end,
        launchOrFocus=fail,
    },
    geometry={rect=rect}, mouse={absolutePosition=function() return {x=0,y=0} end},
}
local dock = {config={maxSlots=7, saveWindowSize=true}, slots={}, bundleMap={}, after=after,
    canOperate=function() return true end,
    canRestore=function() return true end,
    preserveMissing=function() return false end,
    getSlotScreenFrame=function() return screen:frame(), screen end,
    getSlotPosition=function(i) return 1590, (i-1)*140, 5, 130 end,
    refreshBars=noop, cancelPointerTimers=noop, autoReopenEnabled=function() return false end,
    getCurrentScreen=screen.frame,
}
function dock.setSlot(i, s) dock.slots[i]=s end
function isWeChatAppName() return false end
function isWeChatMainWindowTitle() return false end
function screenForWindowFrame(win) return win:screen() end
local writes = 0
function setWinFrame(win, target)
    if win.fail then return false end
    writes = writes + 1
    win.bounds = target
    return true
end
notify=noop
require("edge_dock_match")(dock)
require("edge_dock_windows")(dock)
require("edge_dock_state")(dock)

-- 保存只记录当前绑定。失联时不能把同一应用中无关的第一扇窗口写进文件。
local lost = slot(b, 7)
lost.win, current[12], reader.windows = nil, nil, {a}
dock.slots[7] = lost
assert(dock.saveState())
assert(disk[1].winId==12 and disk[1].winTitle=="Second", "保存时不能猜测窗口身份")
assert(scans==0, "保存时不枚举应用或窗口")
lost.win = {id=fail}
assert(dock.saveState() and disk[1].winId==12 and scans==0)
lost.winId = nil
assert(dock.saveState() and disk[1].winId==12, "同一槽位可以沿用可信的旧 ID")
lost.appName = "Other"
assert(dock.saveState() and disk[1].winId==-1, "其它应用占用此槽位后不能继承旧 ID")
current[12], reader.windows = b, {a,b}
dock.slots[7] = slot(b,7)
local title = b.title
b.title = fail
assert(dock.saveState() and disk[1].winTitle=="Second")
b.title = function() return "Renamed" end
assert(dock.saveState() and dock.slots[7].winTitle=="Renamed")
b.title = fail
assert(dock.saveState() and disk[1].winTitle=="Renamed", "临时不可读时仍须保留新标题")
b.title = title
-- ID 被别的进程复用时，不能移动该进程的窗口。原应用仍有同标题窗口则重连。
lost = record(b,7)
lost.winId = foreign:id()
dock.slots[7] = lost
local owner, found = dock.resolveApp(lost.appName, lost.winId, lost.winTitle)
assert(owner==reader and not found, "跨应用复用的 ID 不能通过所属应用检查")
assert(dock.validateSlot(7, owner, found)==lost and lost.win==b and lost.winId==12)
scans = 0
owner, found = dock.resolveApp("Reader", 11, "First")
assert(owner==reader and found==a and scans==1, "ID 和所属应用均命中时无需遍历所有应用")
-- 空标题不是任意标题的子串。重名和已分配到其他槽位的窗口也不能抢占。
local empty = window(reader, 13, "")
local duplicate = window(reader, 14, "First")
reader.windows = {empty}
assert(not dock.tryReconnect({appName="Reader",winTitle="Lost"}, reader))
reader.windows = {a,duplicate}
assert(not dock.tryReconnect({appName="Reader",winTitle="First"}, reader))
reader.windows = {b}
assert(not dock.tryReconnect({appName="Reader",winTitle="Second"}, reader))
reader.windows = {{id=fail},a}
assert(dock.tryReconnect({appName="Reader",winTitle="First"}, reader)==a)
reader.windows = {a,b}

-- hs.application.get 按名称的子串或窗口标题模糊查找，不能用来确认应用身份。
hs.application.get = function() return other end
assert(not dock.resolveApp("Read", nil, "First"))
hs.application.get = nil
-- 更新中的状态不能被启动时的旧回调覆盖，手动保存也要带上尚未恢复的槽位。
dock.slots = {}
disk = {record(a, 1), record(b, 2)}
dock.restoreState()
dock.slots[3] = slot(a,3)
assert(dock.saveState() and #disk==2 and disk[1].slotIndex==2 and disk[2].slotIndex==3)
tick()
assert(not dock.slots[1] and dock.slots[2].win==b and dock.slots[3].win==a and writes==1)
assert(a.bounds.x==50 and b.bounds.x==1599)
-- 旧恢复代次作废。坏记录和暂时失联的窗口不能阻止其他槽位恢复。
b.bounds = rect(50,100,750,800)
dock.slots = {}
disk = {record(a,1)}
dock.restoreState()
local bad = record(a,2)
bad.originalFrame = {x="bad",y=0,w=-5,h=200}
disk = {bad, record(a,4), record(b,5), record(b,6)}
dock.restoreState()
a.fail = true
tick()
assert(not next(dock.slots))
tick()
assert(not dock.slots[2] and not dock.slots[4] and dock.slots[5].win==b and not dock.slots[6])
assert(writes==2, "同一窗口只能进一个槽，定位失败不能留下空壳槽位")
a.fail = false
b.bounds = rect(50,100,750,800)

-- 解除停靠失败后保留原位置和重试入口，替换也不能挤掉无法恢复的旧窗口。
dock.slots = {}
writes, saves = 0, 0
assert(dock.dockWindow(a,1))
assert(a.bounds.x == 1599 and writes==1 and saves==1)
local original = dock.slots[1]
a.fail = true
assert(not dock.undockWindow(1) and dock.slots[1]==original)
assert(not dock.dockWindow(b,1) and dock.slots[1]==original and b.bounds.x==50)
assert(writes==1 and saves==1)
a.fail = false
-- 移动已隐藏的槽位无需先把窗口摆回屏幕，又藏到角落。
assert(dock.dockWindow(a,7))
assert(not dock.slots[1] and dock.slots[7].originalFrame.x==50)
assert(writes==1 and saves==2)
assert(dock.undockWindow(7) and a.bounds.x==50 and saves==3)
assert(not dock.dockWindow(a,0) and not dock.dockWindow(a,8))
assert(not dock.dockWindow({isStandard=fail},1))
-- 直接解除停靠也保留用户刚刚调整过的尺寸，无需等待下一次鼠标移动。
dock.config.saveWindowSize=false
assert(dock.dockWindow(a,1))
dock.peekWindow(1)
a.bounds = rect(700,50,900,850)
assert(dock.undockWindow(1) and a.bounds.w==900 and a.bounds.h==850)
assert(a.bounds.x==50 and a.bounds.y==100)
-- 失效 ID 指向其它应用时，预览和清理均不得触碰该应用的窗口。
local function orphan()
    local s=record(a,1)
    s.winId = foreign:id()
    dock.slots[1] = s
end
writes = 0
orphan()
dock.peekWindow(1)
orphan()
dock.undockWindow(1)
orphan()
dock.clearSlot(1)
assert(writes==0)

-- 应用 B 拿到应用 A 的旧 ID 时，不能取消 A 按标题恢复新窗口的机会。
dock.slots = {}
local queued = record(a,1)
queued.winId = foreign:id()
disk = {queued}
dock.restoreState()
assert(dock.dockWindow(foreign,2))
assert(#disk==2 and disk[1].appName=="Reader")
tick()
assert(dock.slots[1].win==a and dock.slots[2].win==foreign)
assert(disk[1].winId==a:id() and disk[2].winId==foreign:id())
assert(dock.undockWindow(1) and dock.undockWindow(2))

-- 同一应用重用 ID，优先找回标题完全匹配的原文档。只更新恢复成功的 ID。
local originalDoc = record(a,1)
originalDoc.winId = b:id()
local missingDoc = record(b,2)
missingDoc.winTitle, missingDoc.winId = "Missing", 999
disk = {originalDoc,missingDoc}
local beforeSaves = saves
dock.restoreState()
tick()
assert(dock.slots[1].win==a and not dock.slots[2] and b.bounds.x==50)
assert(saves==beforeSaves+1 and #disk==2 and disk[1].winId==a:id() and disk[2].winId==999)
assert(dock.undockWindow(1))

-- 同名、同标题且复用 ID 的应用也可能是不同的产品。启动只请求保存的应用标识。
do
    local editor, clone = app("编辑器",5), app("Editor",6)
    editor.bundleID = function() return "org.example.editor" end
    clone.bundleID = function() return "org.other.editor" end
    local real = window(editor, 31, "Draft")
    local otherDraft = window(clone, 32, "Draft")
    local running, reopen = hs.application.runningApplications, dock.autoReopenEnabled
    hs.application.runningApplications = function() return {clone} end
    local launched
    hs.application.launchOrFocusByBundleID = function(bundle) launched = bundle end
    dock.autoReopenEnabled = function() return true end
    local item = record(otherDraft,1)
    item.bundleID = editor:bundleID()
    disk = {item}
    dock.restoreState()
    tick()
    assert(launched==item.bundleID and not dock.slots[1] and otherDraft.bounds.x==50)
    hs.application.runningApplications = function() return {clone,editor} end
    tick()
    assert(dock.slots[1].win==real and real.bounds.x==1599 and otherDraft.bounds.x==50)
    assert(dock.undockWindow(1))
    assert(dock.dockWindow(real,1) and disk[1].bundleID==editor:bundleID())
    assert(dock.undockWindow(1))
    hs.application.runningApplications, dock.autoReopenEnabled = running, reopen
end

-- 同产品的多个实例同时打开同名文档。旧 ID 失效后不能凭应用枚举顺序选中其中之一。
do
    local first, second = app("Editor", 9), app("Editor", 10)
    local running, reopen = hs.application.runningApplications, dock.autoReopenEnabled
    local bundle, reads, launches = "org.example.editor", 0, 0
    first.bundleID = function() reads=reads+1 return bundle end
    second.bundleID = first.bundleID
    local left = window(first,71,"Outline")
    local right = window(second,72,"Outline")
    local item = record(right,1)
    item.bundleID, item.winId = bundle, 70
    disk = {item}
    hs.application.runningApplications = function() return {first,second} end
    hs.application.launchOrFocusByBundleID = function() launches=launches+1 end
    dock.autoReopenEnabled = function() return true end
    dock.restoreState()
    tick()
    assert(not dock.slots[1] and launches==0 and left.bounds.x==50 and right.bounds.x==50)
    local batch = {}
    reads = 0
    for _=1,7 do
        local owner, _, uncertain = dock.resolveApp("Editor",nil,"Outline",batch,bundle)
        assert(not owner and uncertain)
    end
    assert(reads==2, "同一批次只核对一次进程身份")
    -- 同一产品的另一个进程拿到了旧 ID，但另一扇窗口才保有原文档。
    left.title = function() return "Personal" end
    item.winId = left:id()
    dock.restoreState()
    tick()
    assert(dock.slots[1].win==right and left.bounds.x==50)
    assert(dock.undockWindow(1))
    first.bundleID = fail
    hs.application.runningApplications = function() return {first} end
    local owner, _, uncertain = dock.resolveApp("Editor",nil,"Outline",nil,bundle)
    assert(not owner and uncertain, "标识不可读不能当作应用已经退出")
    hs.application.runningApplications = fail
    item.winId = 70 -- 上一次成功恢复已经把磁盘记录更新成 72。
    disk = {item}
    dock.restoreState()
    tick()
    assert(launches==0 and not next(dock.slots))
    hs.application.runningApplications, dock.autoReopenEnabled = running, reopen
end

-- 恢复等待期间，另一个文档占用同应用的旧 ID。手动停靠它不应取消原文档恢复。
local pendingDoc = record(a,1)
pendingDoc.winId = b:id()
disk = {pendingDoc}
dock.restoreState()
assert(dock.dockWindow(b,2) and #disk==2)
tick()
assert(dock.slots[1].win==a and dock.slots[2].win==b)
assert(dock.undockWindow(1) and dock.undockWindow(2))

-- 模拟热重载，窗口已在隐藏点时不先居中也不重写。初次寻找遗留窗和恢复各遍历一次。
local group, originalGet = {}, hs.window.get
disk, scans, writes = {}, 0, 0
for i=1,7 do
    local w = window(reader,50+i,"Doc "..i)
    group[i], disk[i] = w, record(w,i)
    w.bounds = rect(1599,999,750,800)
end
hs.window.get = fail
hs.window.allWindows = function() scans=scans+1 return group end
dock.restoreState(true)
assert(scans==1 and writes==0)
tick()
assert(scans==2 and writes==0)
for i=1,7 do
    assert(dock.slots[i].win==group[i] and dock.slots[i].originalFrame.x==50)
end
-- 一个槽位在等待中被手动占用，只救回失去入口的窗口。
dock.slots = {}
dock.restoreState(true)
dock.slots[2] = slot(foreign,2)
tick()
assert(writes==1 and group[2].bounds.x==425 and dock.slots[2].win==foreign)
-- 启动期间显式停用。回收延迟的隐藏窗口，旧回调不得再把它们藏回去。
dock.slots = {}
group[2].bounds = rect(1599,999,750,800)
dock.restoreState(true)
dock.cancelRestore()
tick()
assert(writes==8 and not next(dock.slots))
for i=1,7 do assert(group[i].bounds.x==425) end
hs.window.get, hs.window.allWindows = originalGet, nil
reader.windows = {a,b}

-- 延迟恢复的首秒内手动换槽和正常恢复共用尺寸规则。系统会把隐藏点略向上挪动。
for _, lockSize in ipairs({false,true}) do
    dock.config.saveWindowSize = lockSize
    local w = group[1]
    w.bounds = rect(125,100,600,700)
    disk = {record(w,1)}
    w.bounds = rect(1599,975,750,800)
    hs.window.allWindows = function() return {w} end
    dock.restoreState(true)
    assert(dock.dockWindow(w,3))
    tick()
    assert(not dock.slots[1] and dock.slots[3].originalFrame.x==125)
    assert(dock.undockWindow(3) and w.bounds.x==125 and w.bounds.y==100)
    assert(w.bounds.w==(lockSize and 600 or 750))
end
hs.window.allWindows, dock.config.saveWindowSize = nil, false

-- 同应用重用已关闭窗口的 ID。首次定位失败保留旧记录，成功后同一 ID 只有一个入口。
assert(dock.dockWindow(a,1))
local stale = dock.slots[1]
a.isStandard, a.frame = fail, fail
local fresh = window(reader, a:id(), "New")
fresh.bounds = rect(140,120,600,550)
fresh.fail = true
assert(not dock.dockWindow(fresh,1) and dock.slots[1]==stale)
fresh.fail = false
assert(dock.dockWindow(fresh,3))
assert(not dock.slots[1] and #disk==1 and disk[1].slotIndex==3)
dock.slots[1] = stale -- 兼容旧版本遗留的重复记录。
writes = 0
assert(dock.undockWindow(1) and writes==0 and fresh.bounds.x==1599)
fresh.bounds = rect(320,120,600,550) -- 系统把隐藏窗口挪回可见区域。
assert(dock.dockWindow(fresh,7) and writes==1 and fresh.bounds.x==1599)
assert(dock.undockWindow(7) and fresh.bounds.x==140)

-- 主窗口必须核验微信实例，文章不能通过 ID 或标题片段匹配到主窗口。
require("window_focus")
dock.bundleMap.WeChat = "com.tencent.xinWeChat"
local wx, clone = app("WeChat",3), app("WeChat",4)
wx.bundleID = function() return dock.bundleMap.WeChat end
local main = window(wx,41,"WeChat")
local copy = window(clone,42,"WeChat")
assert(not dock.windowById("WeChat",copy:id(),"WeChat"))
assert(dock.windowById("WeChat",main:id(),"WeChat")==main)
local articleTitle = "WeChat (Window)"
local article = {appName="WeChat", winId=main:id(), winTitle=articleTitle}
assert(not dock.windowById("WeChat",main:id(),articleTitle))
assert(not dock.matchWindow(article,wx,true))
article.winId = 88
assert(not dock.matchWindow(article,wx,true))
local chat = window(wx,43,articleTitle)
assert(dock.matchWindow(article,wx,true)==chat)
-- 微信主窗复用了旧文章 ID，启动期间手动停靠主窗不应取消文章按标题恢复。
local queuedChat = record(chat,2)
queuedChat.winId = main:id()
disk = {queuedChat}
hs.application.runningApplications = function() return {wx} end
dock.restoreState()
assert(dock.dockWindow(main,1) and #disk==2)
tick()
assert(dock.slots[2].win==chat and dock.slots[1].win==main)
assert(disk[1].winId==main:id() and disk[2].winId==chat:id())
-- 已关闭的预览不能阻塞另一槽，仍可定位的预览写入失败则不应弹出第二扇窗口。
dock.peekWindow(1)
main.fail = true
dock.peekWindow(2)
assert(dock.slots[1].isShowing and not dock.slots[2].isShowing)
main.isStandard, main.frame = fail, fail
dock.peekWindow(2)
assert(not dock.slots[1].isShowing and dock.slots[2].isShowing)
print("Edge Dock recovery OK")
