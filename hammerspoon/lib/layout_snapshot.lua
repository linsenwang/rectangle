-- 工作区和显示器布局共用窗口快照。屏幕、窗口索引只在一次操作内有效。
local M = {}

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

local function validRect(f)
    return f and finite(f.x) and finite(f.y)
        and finite(f.w) and f.w > 0 and finite(f.h) and f.h > 0
end

local function allWindows()
    local ok, windows = pcall(hs.window.allWindows)
    if ok and type(windows) == "table" then return windows end
end

function M.currentScreens()
    local ok, screens = pcall(hs.screen.allScreens)
    if ok and type(screens) == "table" and #screens > 0 then return screens end
end

function M.capture(availableScreens)
    local windows = allWindows()
    if not windows then return nil, "无法读取窗口列表" end
    local layout, screens, seen = {}, {}, {}
    local cache = {screens = availableScreens}
    local function captureWindow(win)
        local standard = win:isStandard()
        if standard == nil then return false end
        if not standard then return end
        local winId = win:id()
        if not finite(winId) or winId <= 0 then return false end
        if seen[winId] or dockSlotOf(win, winId) then return end
        local app = win:application()
        local name = app and app:name()
        local f = name and win:frame()
        if not validRect(f) then return false end
        local screen = screenForWindowFrame(win, f, cache)
        local id = screen and screen:id()
        if not id then return false end
        if not screens[id] then
            local bounds = screen:frame()
            if not validRect(bounds) then return false end
            screens[id] = {frame = bounds, name = screen:name()}
        end
        local sf = screens[id].frame
        return {
            app = name, title = win:title(), winId = winId,
            x = f.x, y = f.y, w = f.w, h = f.h,
            screenId = id, screenName = screens[id].name,
            screenX = sf.x, screenY = sf.y, screenW = sf.w, screenH = sf.h,
        }
    end

    -- 枚举后窗口仍可能被关闭。保留其它窗口的结果，全部失联时不要覆盖之前的布局。
    local failed = false
    for _, win in ipairs(windows) do
        local ok, item = pcall(captureWindow, win)
        if not ok or item == false then
            failed = true
        elseif item then
            seen[item.winId] = true
            layout[#layout + 1] = item
        end
    end
    if failed and #layout == 0 then return nil, "无法读取窗口位置" end
    return layout
end

-- 同一窗口只分配一次。先为所有记录保留 ID 匹配，再按标题、应用依次补齐，
-- 避免较早的模糊匹配抢走后续的精确匹配。工作区始终要求标题一致。
local function match(layout, display)
    local apps, byId, matches, valid = {}, {}, {}, {}
    for i, item in ipairs(layout) do
        if type(item) == "table" and type(item.app) == "string" and validRect(item) then
            apps[item.app] = apps[item.app] or {windows = {}}
            valid[#valid + 1] = i
        end
    end
    local windows = #valid > 0 and allWindows()
    if not windows then return matches end
    local function addWindow(win)
        local app = win:application()
        local group = app and apps[app:name()]
        local id = group and win:id()
        if id and id > 0 and not byId[id] and win:isStandard() and not dockSlotOf(win, id) then
            local candidate = {win = win, group = group}
            byId[id] = candidate
            group.windows[#group.windows + 1] = candidate
        end
    end
    for _, win in ipairs(windows) do pcall(addWindow, win) end

    -- 精确 ID 可以恢复显示器布局。只有工作区校验或回退匹配才需要读标题。
    local function titleOf(candidate)
        if candidate.title == nil then
            local ok, title = pcall(candidate.win.title, candidate.win)
            if not ok then candidate.used = true return end
            candidate.title = title or ""
        end
        return candidate.title
    end

    local function indexTitles(group)
        local titles = {}
        for _, candidate in ipairs(group.windows) do
            local title = not candidate.used and titleOf(candidate)
            if title then
                local queue = titles[title] or {}
                titles[title] = queue
                queue[#queue + 1] = candidate
            end
        end
        return titles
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

    for _, i in ipairs(valid) do
        local item = layout[i]
        local candidate = byId[item.winId]
        if candidate and not candidate.used and candidate.group == apps[item.app]
            and (display or titleOf(candidate) == (item.title or "")) then
            candidate.used = true
            matches[i] = candidate.win
        end
    end
    for _, i in ipairs(valid) do
        if not matches[i] then
            local item = layout[i]
            local group = apps[item.app]
            group.titles = group.titles or indexTitles(group)
            matches[i] = take(group.titles[item.title or ""])
        end
    end
    if display then
        for _, i in ipairs(valid) do
            if not matches[i] then
                matches[i] = take(apps[layout[i].app].windows)
            end
        end
    end
    return matches
end

-- 工作区按原屏幕比例映射，旧文件缺少屏幕尺寸时沿用绝对坐标。
local function workspaceRect(item, sf)
    if finite(item.screenW) and item.screenW > 0
        and finite(item.screenH) and item.screenH > 0
        and finite(item.screenX) and finite(item.screenY) then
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
    if not screens or #screens == 0 or #layout == 0 then return 0 end
    local display = mode == "display"
    local cache = {screens = screens}
    local byId, byName, active, main = {}, nil, {}
    local function addScreen(screen)
        local id, frame = screen:id(), screen:frame()
        if id and validRect(frame) then
            byId[id] = frame
            active[#active + 1] = {screen = screen, frame = frame}
        end
    end
    for _, screen in ipairs(screens) do pcall(addScreen, screen) end
    if #active == 0 then return 0 end

    local function restoreWindow(win, item)
        local sf = byId[item.screenId]
        if not sf and display and item.screenName then
            if not byName then
                byName = {}
                for _, entry in ipairs(active) do
                    local ok, name = pcall(entry.screen.name, entry.screen)
                    if ok and name and not byName[name] then byName[name] = entry.frame end
                end
            end
            sf = byName[item.screenName]
        end
        local currentFrame
        if not sf and not display then
            currentFrame = win:frame()
            local current = screenForWindowFrame(win, currentFrame, cache)
            sf = current and byId[current:id()]
        end
        if not sf then
            if not main then
                local screen = hs.screen.mainScreen()
                main = screen and byId[screen:id()] or active[1].frame
            end
            sf = main
        end
        local rect = display and displayRect(item, sf) or workspaceRect(item, sf)
        return validRect(rect) and setWinFrame(win, rect, nil, currentFrame)
    end

    local matches = match(layout, display)
    local restored = 0
    for i, item in ipairs(layout) do
        local win = matches[i]
        if win then
            local ok, moved = pcall(restoreWindow, win, item)
            if ok and moved then restored = restored + 1 end
        end
    end
    return restored
end

return M
