-- lua tests/window_geometry.lua。模拟 Hammerspoon 的 AX 返回值和失效对象，不调用桌面。
package.path = "./lib/?.lua;" .. package.path
local logs = {}
package.loaded.feedback = {logger = function()
    return function(message) logs[#logs+1] = message end
end}

local attribute = "AXEnhancedUserInterface"
local pid, appName, enabled = 1, "Browser", true
local created, reads, writes, touches = 0, 0, 0, 0
local createFailure, readFailure, disableFailure, restoreFailures, lastElement
local app = {pid=function() return pid end, name=function() return appName end}
local function fail(problem)
    if problem == "throw" then error("AXErrorCannotComplete") end
    if problem == "empty" then return nil end
    return nil, problem
end
local function applicationElement(owner)
    assert(owner == app)
    created = created + 1
    if createFailure then return fail(createFailure) end
    local element = {}
    function element:attributeValue(key)
        assert(key == attribute)
        reads = reads + 1
        if readFailure then return fail(readFailure) end
        return enabled
    end
    function element:setAttributeValue(key, value)
        assert(key == attribute)
        writes = writes + 1
        if not value and disableFailure then return fail(disableFailure) end
        if value and restoreFailures and #restoreFailures > 0 then
            return fail(table.remove(restoreFailures, 1))
        end
        enabled = value
        return self
    end
    -- 属性简写会额外枚举 attributeNames 并丢失错误。这里让意外使用简写的测试失败。
    local function forbidden() error("unexpected AX property access") end
    lastElement = setmetatable(element, {__index=forbidden, __newindex=forbidden})
    return lastElement
end
hs = {
    timer = {doEvery=function() end, secondsSinceEpoch=function() return 1 end},
    axuielement = {applicationElement=applicationElement},
}
WindowProfile = {touch=function() touches = touches + 1 end}
dofile("lib/window_geometry.lua")

local duringMove, failMove, onMove
local target = {x=300,y=25,w=750,h=600}
local win = {
    id=function() return 1 end, application=function() return app end, isStandard=function() return true end,
    setFrame=function(_, rect, duration)
        assert(rect == target and duration == 0)
        duringMove = enabled
        if onMove then onMove() end
    end,
    setTopLeft=function(_, x, y)
        assert(x == target.x and y == target.y)
        duringMove = enabled
        if failMove then error("window unavailable") end
    end,
}
local function move(expected, current)
    local before = touches
    duringMove = nil
    assert(setWinFrame(win, target, nil, current) == not failMove)
    assert(duringMove == expected)
    assert(touches == before + (failMove and 0 or 1))
end

-- 缓存的是对象，用户对当前开关做出的两次更改都应立即生效。
move(false)
assert(enabled and created == 1 and reads == 1 and writes == 2)
enabled = false
move(false)
assert(not enabled and created == 1 and reads == 2 and writes == 2)
enabled = true
move(false, target)
assert(enabled and created == 1 and reads == 3 and writes == 4)
failMove = true
move(false, target)
assert(enabled and writes == 6)
failMove = false

-- 同一应用嵌套移动时，内层看到暂时关闭的状态，不能提前恢复外层的开关。
local beforeNested = touches
onMove = function()
    onMove = nil
    assert(not enabled and setWinFrame(win, target) and not enabled)
end
assert(setWinFrame(win, target) and enabled and writes == 8 and touches == beforeNested + 2)

-- 已确认不支持该属性的进程只查询一次，另一应用复用 PID 或定期清理后重新查询。
for _, problem in ipairs({"Attribute is not supported by target", "AXErrorAttributeUnsupported", -25205}) do
    cleanupWindowState({})
    readFailure = problem
    local objects, queries, changes = created, reads, writes
    for _ = 1, 100 do move(true) end
    assert(created == objects + 1 and reads == queries + 1 and writes == changes)
    readFailure, appName = nil, appName .. "2"
    move(false)
    assert(enabled and writes == changes + 2)
end

-- 明确不可写也只尝试一次。进程标识无效时，不在不同对象间共享结论。
local beforeReads, beforeWrites = reads, writes
disableFailure = "AXError -25205"
for _ = 1, 100 do move(true) end
assert(reads == beforeReads + 1 and writes == beforeWrites + 1)
disableFailure, pid, readFailure = nil, 0, "AXErrorAttributeUnsupported"
move(true)
readFailure = nil
move(false)
assert(enabled)
pid = 1

-- 无值、超时和异常均不能被当作不支持属性，下次定位应立即重新查询。
for _, problem in ipairs({"empty", "AXErrorCannotComplete", "throw"}) do
    for _, phase in ipairs({"create","read","disable"}) do
        cleanupWindowState({})
        local changes = writes
        if phase == "create" then createFailure = problem
        elseif phase == "read" then readFailure = problem
        else disableFailure = problem end
        move(true)
        assert(enabled and writes == changes + (phase == "disable" and 1 or 0))
        createFailure, readFailure, disableFailure = nil, nil, nil
        move(false)
        assert(enabled)
    end
end

-- 恢复时出现瞬时写入错误，同步重建对象并重试。永久失败要留下原因，不能延迟强开。
local objects, changes = created, writes
restoreFailures = {"AXErrorCannotComplete"}
move(false)
assert(enabled and writes == changes + 3 and created == objects + 1)
-- 旧对象在移动中失效，连取方法都抛错。不能跳过恢复或阻止成功的定位被记录。
objects, changes = created, writes
onMove = function() lastElement.setAttributeValue = nil end
move(false)
onMove = nil
assert(enabled and writes == changes + 2 and created == objects + 1)

-- 进程身份变化后禁止重新取对象去写新应用。
objects, changes = created, writes
restoreFailures = {"AXErrorCannotComplete"}
onMove = function() appName = "Replacement" end
move(false)
onMove = nil
assert(not enabled and created == objects and writes == changes + 2)
move(false)
assert(not enabled and created == objects + 1 and writes == changes + 2)
enabled = true
local before = #logs
changes = writes
restoreFailures = {"throw", "AXErrorCannotComplete"}
move(false)
assert(not enabled and writes == changes + 3 and #logs > before)
assert(logs[#logs]:find("恢复") and logs[#logs]:find("AXErrorCannotComplete"))
move(false)
assert(not enabled and writes == changes + 3)
-- 保持快捷键回读与屏幕缓存传递，恢复完成后再通知布局模块。
local cache, notified = {}, false
enabled = true
WindowProfile.userChanged = function(w, frame, screens)
    assert(enabled and w == win and frame == nil and screens == cache)
    notified = true
end
assert(setWinFrame(win, target, true, nil, cache) and notified)
-- 同一窗口可能由多个 AX 对象表示。标识优先于本地化名称，读取失败时仍保护隐藏窗。
local slot = {winId=1, win={}, appName="Browser", bundleID="org.example.browser"}
EdgeDock = {slots={[7]=slot}}
appName, app.bundleID = "浏览器", function() return slot.bundleID end
assert(dockSlotOf(win)==slot)
appName, app.bundleID = "Browser", function() return "org.other.browser" end
assert(not dockSlotOf(win))
app.bundleID = function() error("unavailable") end
assert(dockSlotOf(win)==slot)

-- 过滤器读取失败时不能删除其它桌面上的撤销记录。
local filterReads = 0
WindowProfile.windowFilter = {getWindows=function() filterReads=filterReads+1 error("busy") end}
windowHistory[1], cycleState[1] = target, 2
cleanupWindowState({})
assert(filterReads==1 and windowHistory[1]==target and cycleState[1]==2)
WindowProfile.windowFilter.getWindows=function() return {} end
cleanupWindowState({})
assert(not windowHistory[1] and not cycleState[1])
print("window_geometry OK")
