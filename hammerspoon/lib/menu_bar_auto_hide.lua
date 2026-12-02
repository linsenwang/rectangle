-- ============================================
-- 菜单栏自动隐藏策略
-- 连接外置显示器时：Automatically hide and show the menu bar = In Full Screen Only
-- 仅使用内置屏幕时：Automatically hide and show the menu bar = Always
-- 依赖 System Events 自动化权限（首次设置会弹窗请求）
-- ============================================

MenuBarAutoHide = MenuBarAutoHide or {}

local function log(msg)
    print("[MenuBarAutoHide] " .. msg)
end

-- In Full Screen Only 对应 _HIHideMenuBar=0 + AppleMenuBarVisibleInFullscreen=0
-- Never 对应 AppleMenuBarVisibleInFullscreen=1，先归零避免落到 Never
local function ensureFullscreenBarVisible()
    local out = hs.execute("defaults read .GlobalPreferences AppleMenuBarVisibleInFullscreen 2>/dev/null")
    if out:gsub("%s+", "") ~= "0" then
        hs.execute("defaults write .GlobalPreferences AppleMenuBarVisibleInFullscreen -bool false")
    end
end

local function currentAutoHide()
    local ok, res = hs.osascript.applescript(
        'tell application "System Events" to get autohide menu bar of dock preferences')
    if ok and type(res) == "boolean" then
        return res
    end
    -- AppleScript 不可用时退回读偏好
    local out = hs.execute("defaults read .GlobalPreferences _HIHideMenuBar 2>/dev/null")
    return out:gsub("%s+", "") == "1"
end

local permissionWarned = false

-- 菜单栏隐藏状态会改变真实可用区域，但 hs.screen:frame() 不会立刻跟上
-- （macOS 要过一阵才刷新 Hammerspoon 里的 NSScreen 值）。如果 WindowProfile
-- 按旧值重排，窗口会贴着「旧」顶边摆好，等菜单栏收起/展开后就留出一条空带。
-- 所以设置生效后先让 ScreenFrame 读一次真实可用区域，再触发重排。
--
-- 另外，各应用自己缓存的 NSScreen 也可能滞后一轮：菜单栏收起、可用区域
-- 变大时，应用会先把窗口高度钳在旧值上，等它的屏幕参数刷新后才能长高。
-- 所以重排做几轮（读实时可用区域 + 按属性重排），让窗口晚一点也能对上。
local REFLOW_DELAYS = { 0.5, 3, 10 }

local function reflowWindowsAfterMenuBar()
    if not (WindowProfile and WindowProfile.scheduleReapply) then return end
    for _, delay in ipairs(REFLOW_DELAYS) do
        AutoPolicy.async.after(delay, function()
            if ScreenFrame and ScreenFrame.refresh then
                ScreenFrame.refresh(true)
            end
            WindowProfile.scheduleReapply(0.2)
        end)
    end
end

-- AppleScript 设置会立即生效；defaults 写入需要重新登录
local function setAutoHide(hide)
    local ok, _, err = hs.osascript.applescript(string.format(
        'tell application "System Events" to set autohide menu bar of dock preferences to %s',
        hide and "true" or "false"))
    if ok then return true end

    log("AppleScript 设置失败：" .. hs.inspect(err))
    hs.execute(string.format(
        "defaults write .GlobalPreferences _HIHideMenuBar -bool %s", hide and "true" or "false"))
    if not permissionWarned then
        permissionWarned = true
        notify("菜单栏自动隐藏未立即生效",
            "请在 系统设置 > 隐私与安全性 > 自动化 中允许 Hammerspoon 控制 System Events")
    end
    return false
end

-- 启动瞬间 hs.screen.allScreens() 可能还是空的（外接屏尚未枚举出来）。
-- 这时既不能按内置屏把菜单栏设成 Always，也不能立刻下结论，等 init 里的补检。
local function screenMode()
    local screens = hs.screen.allScreens()
    if #screens == 0 then
        return nil
    end
    if #screens > 1 then
        return true
    end
    return not AutoPolicy.isBuiltinScreen(screens[1])
end

local function apply(_, reason)
    local external = screenMode()
    if external == nil then
        log(reason .. "：屏幕列表尚未就绪，稍后补检")
        return
    end

    local hide = not external
    ensureFullscreenBarVisible()

    if currentAutoHide() == hide then
        log(string.format("%s：%s，菜单栏设置无需变更", reason, external and "外接屏" or "内置屏"))
        return
    end

    if setAutoHide(hide) then
        log(string.format("%s：%s，菜单栏改为 %s", reason,
            external and "外接屏" or "内置屏",
            hide and "Always" or "In Full Screen Only"))
        -- 应用刷新自己的 NSScreen 需要时间，这段时间窗口可能还被钳在旧高度上；
        -- 先压住属性记录、延长兜底重排窗口，避免把过渡几何记成布局属性。
        if WindowProfile and WindowProfile.suppressRecording then
            WindowProfile.suppressRecording(180)
        end
        if ScreenFrame and ScreenFrame.settle then
            ScreenFrame.settle(180)
        end
        reflowWindowsAfterMenuBar()
    end
end

local policy = AutoPolicy.new({
    name = "MenuBarAutoHide",
    -- 必须早于 WindowProfile 的 1.2 秒重排：菜单栏设置会改变可见区域，
    -- 晚于它执行会让窗口按旧的顶边摆好、菜单栏再动，从而留出空带
    debounce = 0.8,   -- 屏幕变化去抖（秒）
    wakeDelay = 3,    -- 唤醒后等显示器重新识别
    apply = apply,
})

MenuBarAutoHide.policy = policy

function MenuBarAutoHide.init()
    policy:start()

    -- 启动后补检：屏幕构成在 Hammerspoon 刚起来时可能不准（尤其合盖只接外接屏），
    -- 而菜单栏设置写错后不会自己恢复。延迟重看几次，代价只有一次屏幕列表读取。
    for _, delay in ipairs({2, 6, 12}) do
        AutoPolicy.async.after(delay, function()
            policy:refresh("启动补检")
        end)
    end
end

MenuBarAutoHide.init()
