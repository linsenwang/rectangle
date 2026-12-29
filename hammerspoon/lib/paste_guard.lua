-- 延迟发送 ⌘V 前重新核对系统前台窗口，不能使用带缓存或主窗口回退的焦点查询。
local M = {}

local function focused()
    local app = hs.application.frontmostApplication()
    local pid = app and app:pid()
    local win = pid and app:focusedWindow()
    local id = win and win:id()
    if pid and pid > 0 and id and id > 0 then return app, pid, id end
end

function M.capture()
    local ok, app, pid, id = pcall(focused)
    if ok and app then return {app=app, pid=pid, window=id} end
end

function M.matches(target)
    if not target then return false end
    local ok, app, pid, id = pcall(focused)
    return ok and app ~= nil and pid == target.pid and id == target.window
end

function M.revision()
    local ok, count = pcall(hs.pasteboard.changeCount)
    if ok and type(count) == "number" then return count end
end

return M
