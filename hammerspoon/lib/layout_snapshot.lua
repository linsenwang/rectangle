-- 工作区和显示器布局共用窗口快照。屏幕、窗口索引只在一次操作内有效。
local M = {}

function M.capture()
    local layout, screens = {}, {}
    for _, win in ipairs(hs.window.allWindows()) do
        if win:isStandard() and not dockSlotOf(win) then
            local app, screen = win:application(), win:screen()
            local name = app and app:name()
            local f = name and screen and win:frame()
            if f then
                local id = screen:id()
                screens[id] = screens[id] or {frame = screen:frame(), name = screen:name()}
                local sf = screens[id].frame
                layout[#layout + 1] = {
                    app = name, title = win:title(), winId = win:id(),
                    x = f.x, y = f.y, w = f.w, h = f.h,
                    screenId = id, screenName = screens[id].name,
                    screenX = sf.x, screenY = sf.y, screenW = sf.w, screenH = sf.h,
                }
            end
        end
    end
    return layout
end

local function valid(item)
    return type(item) == "table" and type(item.app) == "string"
        and type(item.x) == "number" and type(item.y) == "number"
        and type(item.w) == "number" and item.w > 0
        and type(item.h) == "number" and item.h > 0
end

-- 同一窗口只分配一次。先为所有记录保留 ID 匹配，再按标题、应用依次补齐，
-- 避免较早的模糊匹配抢走后续的精确匹配。工作区始终要求标题一致。
local function match(layout, display)
    local apps, byId, matches = {}, {}, {}
    for _, item in ipairs(layout) do
        if valid(item) then
            apps[item.app] = apps[item.app] or {titles = {}, windows = {}}
        end
    end
    if not next(apps) then return matches end
    for _, win in ipairs(hs.window.allWindows()) do
        local app = win:application()
        local group = app and apps[app:name()]
        local id = group and win:id()
        if id and id > 0 and not byId[id] and win:isStandard() and not dockSlotOf(win) then
            local title = win:title() or ""
            local candidate = {win = win, group = group, title = title}
            byId[id] = candidate
            group.windows[#group.windows + 1] = candidate
            local queue = group.titles[title] or {}
            group.titles[title] = queue
            queue[#queue + 1] = candidate
        end
    end

    local function take(queue)
        if not queue then return end
        local i = queue.nextIndex or 1
        while queue[i] and queue[i].used do i = i + 1 end
        queue.nextIndex = i + 1
        if queue[i] then
            queue[i].used = true
            return queue[i].win
        end
    end

    for i, item in ipairs(layout) do
        local candidate = valid(item) and byId[item.winId]
        if candidate and not candidate.used and candidate.group == apps[item.app]
            and (display or candidate.title == (item.title or "")) then
            candidate.used = true
            matches[i] = candidate.win
        end
    end
    for i, item in ipairs(layout) do
        if not matches[i] and valid(item) then
            matches[i] = take(apps[item.app].titles[item.title or ""])
        end
    end
    if display then
        for i, item in ipairs(layout) do
            if not matches[i] and valid(item) then
                matches[i] = take(apps[item.app].windows)
            end
        end
    end
    return matches
end

-- 工作区按原屏幕比例映射，旧文件缺少屏幕尺寸时沿用绝对坐标。
local function workspaceRect(item, sf)
    if type(item.screenW) == "number" and item.screenW > 0
        and type(item.screenH) == "number" and item.screenH > 0
        and type(item.screenX) == "number" and type(item.screenY) == "number" then
        local sx, sy = sf.w / item.screenW, sf.h / item.screenH
        return hs.geometry.rect(sf.x + (item.x - item.screenX) * sx,
            sf.y + (item.y - item.screenY) * sy, item.w * sx, item.h * sy)
    end
    return hs.geometry.rect(item.x, item.y, item.w, item.h)
end

-- 显示器布局按绝对坐标恢复，全高窗口跟随可用高度。
local function displayRect(item, sf)
    local w, h = math.min(item.w, sf.w), math.min(item.h, sf.h)
    if type(item.screenH) == "number" and math.abs(item.h - item.screenH) < 20 then
        h = sf.h
    end
    local x = math.max(sf.x, math.min(item.x, sf.x + sf.w - w))
    local y = math.max(sf.y, math.min(item.y, sf.y + sf.h - h))
    return hs.geometry.rect(x, y, w, h)
end

function M.restore(layout, screens, mode)
    if #screens == 0 or #layout == 0 then return 0 end
    local display = mode == "display"
    local byId, byName = {}, {}
    for _, screen in ipairs(screens) do
        local name, frame = display and screen:name(), screen:frame()
        byId[screen:id()] = frame
        if name and not byName[name] then byName[name] = frame end
    end
    local matches = match(layout, display)
    local restored = 0
    for i, item in ipairs(layout) do
        local win = matches[i]
        if win then
            local sf = byId[item.screenId]
            if not sf and display then sf = byName[item.screenName] end
            if not sf then
                local screen = (not display and win:screen()) or hs.screen.mainScreen()
                sf = screen and (byId[screen:id()] or screen:frame())
            end
            if sf then
                local rect = display and displayRect(item, sf) or workspaceRect(item, sf)
                if setWinFrame(win, rect) then restored = restored + 1 end
            end
        end
    end
    return restored
end

return M
