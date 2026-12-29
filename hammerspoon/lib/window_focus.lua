-- 微信窗口选择辅助
-- 微信的搜索/隐藏窗口常被误识别为前台窗口，这里提供主窗口选择逻辑。
-- 语义：
--   candidateWin 可用（标准、可见、非槽位、非屏幕外）时原样返回 —— 用户聚焦哪个窗口就操作哪个，
--     这样文章窗口 / 公众号窗口 / 聊天窗口才能各自独立调整位置；
--   candidateWin 不可用或传 nil 时，才回退去挑「微信主窗口」（标题 WeChat/Weixin/微信）。
-- 需要主窗口的调用方（自动停靠、Edge Dock 槽位）应显式传 nil。
-- ============================================

local log = require("feedback").logger("WindowFocus")

local WECHAT_BUNDLE_ID = "com.tencent.xinWeChat"
local WECHAT_MAIN_TITLES = { ["WeChat"] = true, ["Weixin"] = true, ["微信"] = true }

function isWeChatAppName(name)
    local lower = string.lower(name or "")
    return lower == "wechat" or lower == "weixin" or lower == "微信"
end

function pickWeChatMainWindow(app, candidateWin)
    if not app then return candidateWin end

    if not isWeChatAppName(app:name()) then return candidateWin end

    -- 微信 4.x 的正文/文章窗口和搜索窗口标题都叫「WeChat (Window)」，光看标题分不开。
    -- 这个列表只在「候选窗口不可用、需要另找主窗口」时用来排除，
    -- 绝不用来否定用户当前聚焦的窗口（否则文章窗口会被当成搜索窗口换掉）
    local searchTitles = {
        ["WeChat (Window)"] = true,
    }

    -- 判断窗口是否被 Edge Dock 隐藏（避免把看不见的槽位窗口当成用户正在操作的窗口）
    -- 只收集 isShowing=false 的槽位：窗口滑出显示时是可见、可聚焦的，
    -- 不能因为它的 winId 还在槽位里就排除，否则聚焦主窗口按快捷键会误操作其他微信窗口。
    local dockedHiddenWinIds = {}
    if EdgeDock and EdgeDock.slots then
        for _, slot in pairs(EdgeDock.slots) do
            if slot and slot.winId and not slot.isShowing then
                dockedHiddenWinIds[slot.winId] = true
            end
        end
    end

    -- 判断窗口能不能作为「用户正在操作的窗口」：标准窗口、未最小化、拿得到有效 id、
    -- 未被 Edge Dock 隐藏、没被藏到屏幕外、尺寸正常。
    -- 注意：这里不按标题否定窗口——文章窗口和搜索窗口同名，按标题否定会把用户正在调整的
    -- 文章窗口换成公众号窗口，导致这两个窗口无法区分
    local function usableFrame(win)
        if not win then return false end

        local wid = win:id()
        if not wid or wid <= 0 then return false end

        if not win.isStandard or not win:isStandard() then return false end

        local okMin, minimized = pcall(function() return win:isMinimized() end)
        if okMin and minimized then return false end

        if dockedHiddenWinIds[wid] then return false end

        local okFrame, frame = pcall(function() return win:frame() end)
        if not okFrame or not frame or frame.w < 50 or frame.h < 50 then return false end

        -- 被藏到屏幕外的窗口（例如 Edge Dock 的隐藏位置）不算可用
        local screen = win:screen()
        if screen then
            local sf = screen:frame()
            if frame.x >= sf.x + sf.w - 10 or frame.y >= sf.y + sf.h - 10 then
                return false
            end
        end

        return frame
    end

    -- 候选窗口本身可用就直接用：用户聚焦哪个微信窗口就操作哪个，
    -- 这样文章窗口、公众号窗口、聊天窗口才能各自独立调整位置
    if usableFrame(candidateWin) then
        return candidateWin
    end

    local ok, allWindows = pcall(function() return app:allWindows() end)
    if not ok or not allWindows then return candidateWin end

    local bestMain = nil
    local bestOther = nil

    for _, win in ipairs(allWindows) do
        local frame = usableFrame(win)
        if frame then
            local title = win:title() or ""
            local area = frame.w * frame.h

            if not searchTitles[title] then
                if WECHAT_MAIN_TITLES[title] then
                    if not bestMain or area > bestMain.area then
                        bestMain = { win = win, area = area, title = title }
                    end
                else
                    if not bestOther or area > bestOther.area then
                        bestOther = { win = win, area = area, title = title }
                    end
                end
            end
        end
    end

    if bestMain then
        log("选择主窗口 title=[" .. bestMain.title .. "]")
        return bestMain.win
    end
    if bestOther then
        log("未找到主标题，选择最大可用窗口 title=[" .. bestOther.title .. "]")
        return bestOther.win
    end

    return candidateWin
end

-- 严格查找「微信主窗口」：只认标题 WeChat / Weixin / 微信，且必须属于
-- 主微信实例（com.tencent.xinWeChat，排除同名的 WeChat2 双开实例）。
-- 与 pickWeChatMainWindow 不同，这里绝不回退到聊天/文章/小程序窗口，
-- 供自动停靠、槽位恢复/重连等「只应操作主窗口」的场景使用。
function findWeChatMainWindow()
    local best = nil
    local bestArea = -1

    local function consider(win)
        if not win:isStandard() or not WECHAT_MAIN_TITLES[win:title()] then return end
        local ok, frame = pcall(function() return win:frame() end)
        local area = ok and frame and frame.w * frame.h or 0
        if area > bestArea then
            bestArea = area
            best = win
        end
    end

    -- 重连时可能连续查找多次，只枚举对应 bundle 的窗口。旧版 API 或枚举异常时兜底。
    local ok, apps = pcall(hs.application.applicationsForBundleID, WECHAT_BUNDLE_ID)
    if ok and apps then
        for _, app in ipairs(apps) do
            local read, windows = pcall(function() return app:allWindows() end)
            if not read or not windows then
                ok = false
                break
            end
            for _, win in ipairs(windows) do pcall(consider, win) end
        end
        if ok then return best end
    end
    for _, win in ipairs(hs.window.allWindows()) do
        pcall(function()
            local app = win:application()
            if app and app:bundleID() == WECHAT_BUNDLE_ID then consider(win) end
        end)
    end

    return best
end

-- ============================================
-- 微信主窗口的默认停靠布局
-- ============================================
-- 布局属性（mode）才是窗口几何的权威来源：半屏 / 1/3 / 全高 / 自由 等。
-- 换屏时都是按 mode 在新屏幕上重算，而不是沿用旧像素值。
-- 这里只定义一种情况：微信主窗口还没有任何可信 mode（例如首次停靠、历史状态被
-- 临时几何污染）时，用哪个默认布局。默认取「可用宽度一半 + 全高」，
-- 也就是以前正常时的尺寸；之后用户拖动/缩放仍会按新的 mode 记录。

-- 仅微信主窗口使用默认停靠布局；聊天/文章/小程序窗口标题不是主标题，保持原样
function isWeChatMainWindowTitle(title)
    return title == nil or title == "" or WECHAT_MAIN_TITLES[title] == true
end

function defaultWeChatDockMode()
    return {
        type = "full-height",
        relX = 0.25,        -- 水平大致居中
        relW = 0.5,
        widthMode = { type = "left-half", ratio = 0.5 },  -- 宽度按可用宽度的 1/2 重算
    }
end

-- ============================================
-- 修复：hs.window.focusedWindow() 在切换到 Chrome App/PWA 后返回旧窗口的问题
-- ============================================

-- 把原始引用存入独立全局，重载时判重，避免逐层嵌套
if not _G._hsWindowFocusedWindowOriginal then
    _G._hsWindowFocusedWindowOriginal = hs.window.focusedWindow
end
local originalFocusedWindow = _G._hsWindowFocusedWindowOriginal

-- 焦点缓存：事件驱动失效（见 window_actions.lua 的窗口过滤器）+ 0.2s 兜底 TTL
-- 相比固定短 TTL，绝大多数调用直接命中缓存，只在焦点真正变化时才做 AX 查询
local cache = { time = 0, invalidated = true }

-- 供其他模块在检测到焦点变化时调用，立即让缓存失效
function invalidateFocusedWindowCache()
    cache.invalidated = true
end

-- 判断应用是否为微信（先按名称快速判断，再确认 bundleID，避免对每个应用做 bundleID 查询）
local function isWeChatApp(app)
    if not app then return false end
    local ok, name = pcall(function() return app:name() end)
    if not ok or not isWeChatAppName(name) then return false end
    local okb, bundleID = pcall(function() return app:bundleID() end)
    return okb and bundleID == WECHAT_BUNDLE_ID
end

local function resolveFocusedWindow()
    local win = originalFocusedWindow()
    local frontApp = hs.application.frontmostApplication()
    if not frontApp then return win end

    -- Chrome App / PWA 切换后，系统有时仍返回上一应用的窗口。
    if not win or win:application() ~= frontApp then
        local ok, candidate = pcall(function() return frontApp:focusedWindow() end)
        if not ok or not candidate then
            ok, candidate = pcall(function() return frontApp:mainWindow() end)
        end
        if not ok or not candidate then return win end
        win = candidate
    end
    if isWeChatApp(frontApp) then return pickWeChatMainWindow(frontApp, win) or win end
    return win
end

function hs.window.focusedWindow()
    local now = hs.timer.secondsSinceEpoch()
    if cache.invalidated or now - cache.time >= 0.2 then
        cache.result = resolveFocusedWindow()
        cache.time = now
        cache.invalidated = false
    end
    return cache.result
end
