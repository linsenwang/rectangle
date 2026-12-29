-- ============================================
-- 双窗口左右分屏
-- 类似 macOS 左右分屏：把「当前窗口」和「上一个焦点窗口」左右并排铺满整块屏幕，
-- 宽度按两个窗口原本的宽度比例分配，高度占满。
-- 完全忽略应用边距 / 显示器边距 / 窗口间距（无视所有边界设定）。
-- 两个窗口可以是同一个应用的两个窗口。
-- 快捷键：Ctrl+Option+Cmd+F
-- ============================================

local log = require("feedback").logger("WindowSplit")

WindowSplit = {}
_G.StitchFullscreen = WindowSplit  -- 兼容原控制台接口

-- 窗口可能在焦点列表生成后关闭。每个候选独立读取，复用本次的 ID、矩形和屏幕。
local function readCandidate(win, screens, skipId)
    if not win then return end
    local id = win:id()
    if not id or id <= 0 or id == skipId or dockSlotOf(win, id) or not win:isStandard() then return end
    if win.isVisible then
        if not win:isVisible() then return end
    elseif win:isMinimized() then
        return
    end
    if win.isFullScreen and win:isFullScreen() then return end

    local frame = win:frame()
    if not frame or frame.w < 50 or frame.h < 50 then return end
    local screen = screenForWindowFrame(win, frame, screens)
    local screenId = screen and screen:id()
    if screenId then
        return {win = win, id = id, frame = frame, screen = screen, screenId = screenId}
    end
end

local focusOrderFilter = hs.window.filter.new(true)
focusOrderFilter:setSortOrder(hs.window.filter.sortByFocusedLast)

-- 按焦点顺序只查到第一个同屏窗口。没有同屏候选时用首个可用窗口。
local function pickTwoWindows(screens)
    local ok, focused = pcall(readCandidate, hs.window.focusedWindow(), screens)
    if not ok or not focused then return end
    local read, windows = pcall(focusOrderFilter.getWindows, focusOrderFilter)
    if not read or not windows then return focused end

    local fallback, byPid = {}, {}
    for _, win in ipairs(windows) do
        local valid, other = pcall(readCandidate, win, screens, focused.id)
        if valid and other then
            if other.screenId == focused.screenId then
                if windowOnCurrentSpace(other, byPid) then return focused, other end
            else
                fallback[#fallback+1] = other
            end
        end
    end
    for _, other in ipairs(fallback) do
        if windowOnCurrentSpace(other, byPid) then return focused, other end
    end
    return focused
end

local lastStitch

-- 同一对窗口仍左右并排铺满整块屏幕时再按一次对调。
local function canSwap(left, right, sf)
    if not lastStitch or left.screenId ~= right.screenId or lastStitch.screenId ~= left.screenId
        or lastStitch.left ~= left.id or lastStitch.right ~= right.id then return false end
    local function near(a, b)
        return math.abs(a - b) < 2
    end
    local a, b = left.frame, right.frame
    return near(a.x, sf.x) and near(a.y, sf.y) and near(a.h, sf.h)
        and near(b.x, sf.x + a.w) and near(b.y, sf.y) and near(b.h, sf.h)
        and near(a.w + b.w, sf.w)
end

function WindowSplit.stitch()
    local screens = {}
    local left, right = pickTwoWindows(screens)
    if not left then return notify("拼接全屏", "当前没有可用窗口") end
    if not right then return notify("拼接全屏", "只有一个窗口，无法拼接") end
    local ok, sf = pcall(left.screen.frame, left.screen)
    if not ok or not sf or sf.w < 2 or sf.h <= 0 then
        return notify("拼接全屏", "无法获取屏幕区域")
    end
    screens[left.screenId] = sf

    -- 同屏按中心位置决定左右，重合或跨屏时当前窗口在左。
    local fa, fb = left.frame, right.frame
    if left.screenId == right.screenId and fa.x + fa.w / 2 > fb.x + fb.w / 2 then
        left, right = right, left
    end
    if canSwap(left, right, sf) then left, right = right, left end

    -- 用实际宽度计算比例，奇数屏宽时对调后仍保留各自分到的像素。
    local total = left.frame.w + right.frame.w
    local splitW = math.floor(sf.w * left.frame.w / total + 0.5)
    splitW = math.max(1, math.min(sf.w - 1, splitW))
    local leftRect = hs.geometry.rect(sf.x, sf.y, splitW, sf.h)
    local rightRect = hs.geometry.rect(sf.x + splitW, sf.y, sf.w - splitW, sf.h)
    if not setWinFrame(left.win, leftRect, nil, left.frame, screens) then
        return notify("拼接全屏", "调整左侧窗口失败")
    end
    if not setWinFrame(right.win, rightRect, nil, right.frame, screens) then
        -- 后一扇失联时尽量恢复第一扇，不记入成功的拼接。
        local restored = setWinFrame(left.win, left.frame, nil, nil, screens)
        return notify("拼接全屏", restored and "调整右侧窗口失败" or "右侧窗口调整失败，左侧未能还原")
    end

    lastStitch = {left = left.id, right = right.id, screenId = left.screenId}
    local percent = math.floor(splitW / sf.w * 100 + 0.5)
    notify("拼接全屏", string.format("左右拼接 %d%% / %d%%", percent, 100 - percent))
end

-- 快捷键：拼接全屏（Ctrl+Option+Cmd+F）
Shortcuts.bind("stitch", function()
    WindowSplit.stitch()
end)

log("已加载 快捷键 %s", Shortcuts.get("stitch").label)
