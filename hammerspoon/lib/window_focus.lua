-- 微信文章、公众号和聊天窗口都能单独调整。焦点不可用时才在微信实例内另选主窗口。
-- 自动停靠和重连使用更严格的 findWeChatMainWindow，只接受主实例的主窗口。
local WECHAT_BUNDLE_ID = "com.tencent.xinWeChat"
local WECHAT_MAIN_TITLES = { ["WeChat"] = true, ["Weixin"] = true, ["微信"] = true }

function isWeChatAppName(name)
    local lower = string.lower(name or "")
    return lower == "wechat" or lower == "weixin" or lower == "微信"
end

-- 微信 4.x 的文章和搜索窗口都可能名为 WeChat (Window)。检查当前焦点时不按标题过滤。
local function usableWeChatFrame(win)
    local id = win:id()
    if not id or id <= 0 then return end
    local slot = dockSlotOf(win, id)
    if slot and not slot.isShowing then return end
    if not win:isStandard() or win:isMinimized() then return end
    local frame = win:frame()
    if not frame or frame.w < 50 or frame.h < 50 then return end

    -- 兼顾位于主屏左侧或上方的外接屏。屏幕外只露一小条的窗口不可用。
    local screen = screenForWindowFrame(win, frame)
    if screen then
        local sf = screen:frame()
        if frame.x >= sf.x + sf.w - 10 or frame.x + frame.w <= sf.x + 10
            or frame.y >= sf.y + sf.h - 10 or frame.y + frame.h <= sf.y + 10 then return end
    end
    return frame
end

local function fallbackInfo(win)
    local frame = usableWeChatFrame(win)
    if not frame then return end
    local title = win:title() or ""
    if title ~= "WeChat (Window)" then return title, frame.w * frame.h end
end

local function chooseWeChatWindow(app, candidate)
    if candidate then
        local ok, frame = pcall(usableWeChatFrame, candidate)
        if ok and frame then return candidate end
    end

    local ok, windows = pcall(app.allWindows, app)
    if not ok or not windows then return end
    local main, other
    local mainArea, otherArea = 0, 0
    for _, win in ipairs(windows) do
        if not rawequal(win, candidate) then
            local valid, title, area = pcall(fallbackInfo, win)
            if valid and area then
                if WECHAT_MAIN_TITLES[title] then
                    if area > mainArea then main, mainArea = win, area end
                elseif area > otherArea then
                    other, otherArea = win, area
                end
            end
        end
    end
    -- 所有候选都不可用时不能再返回隐藏的原窗口。
    return main or other
end

function pickWeChatMainWindow(app, candidateWin)
    if not app then return candidateWin end
    local ok, name = pcall(app.name, app)
    if not ok or not isWeChatAppName(name) then return candidateWin end
    return chooseWeChatWindow(app, candidateWin)
end

-- 严格查找允许最小化、停靠或位于屏幕外的主窗口，排除文章、小程序和同名分身。
function findWeChatMainWindow()
    local best, bestArea = nil, 0
    local function consider(win, checkBundle)
        if checkBundle then
            local app = win:application()
            if not app or app:bundleID() ~= WECHAT_BUNDLE_ID then return end
        end
        if not win:isStandard() or not WECHAT_MAIN_TITLES[win:title()] then return end
        local id = win:id()
        if not id or id <= 0 then return end
        local frame = win:frame()
        if not frame or frame.w <= 0 or frame.h <= 0 then return end
        local area = frame.w * frame.h
        if area > bestArea then best, bestArea = win, area end
    end

    -- 一个实例退出时继续查找其他实例。已有结果时不再全局枚举。
    local ok, apps = pcall(hs.application.applicationsForBundleID, WECHAT_BUNDLE_ID)
    if ok and apps then
        local complete = true
        for _, app in ipairs(apps) do
            local read, windows = pcall(app.allWindows, app)
            if read and windows then
                for _, win in ipairs(windows) do pcall(consider, win) end
            else
                complete = false
            end
        end
        if best or complete then return best end
    end
    local read, windows = pcall(hs.window.allWindows)
    if read and windows then
        for _, win in ipairs(windows) do pcall(consider, win, true) end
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

-- 普通应用只查名称。仅微信需要复核 bundle ID，以免影响同名分身。
local function isWeChatApp(app)
    local ok, name = pcall(app.name, app)
    if not ok or not isWeChatAppName(name) then return false end
    local read, bundleID = pcall(app.bundleID, app)
    return read and bundleID == WECHAT_BUNDLE_ID
end

local function resolveFocusedWindow()
    local ok, win = pcall(originalFocusedWindow)
    if not ok then win = nil end
    local read, frontApp = pcall(hs.application.frontmostApplication)
    if not read or not frontApp then return win end

    -- Chrome App / PWA 切换后系统有时仍返回上一应用的窗口。
    -- 已确认失联或属于后台应用的引用不能作为前台查询失败后的兜底。
    local owner
    if win then
        ok, owner = pcall(win.application, win)
        if not ok or (owner and owner ~= frontApp) then win = nil end
    end
    if not win or not owner then
        local found, candidate = pcall(frontApp.focusedWindow, frontApp)
        if not found or not candidate then
            found, candidate = pcall(frontApp.mainWindow, frontApp)
        end
        if found then win = candidate end
    end
    if isWeChatApp(frontApp) then return chooseWeChatWindow(frontApp, win) end
    return win
end

function hs.window.focusedWindow()
    local now = hs.timer.secondsSinceEpoch()
    if cache.invalidated or now < cache.time or now - cache.time >= 0.2 then
        cache.result = resolveFocusedWindow()
        cache.time = now
        cache.invalidated = false
    end
    return cache.result
end
