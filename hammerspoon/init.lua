-- ============================================
-- Rectangle 风格窗口管理器配置
-- 主修饰键：Ctrl + Option
-- ============================================

-- 添加 lib 目录到模块搜索路径
package.path = hs.configdir .. "/lib/?.lua;" .. package.path

-- 启用 Hammerspoon IPC，便于 hs 命令行调试
pcall(function() require("hs.ipc") end)

-- 控制台回滚历史上限（字符数，默认 100000）
hs.console.maxOutputHistory(10000)

-- ============================================
-- 已由 require 解析的模块无需再次编译，加载完成后补查未启用的脚本。
-- ============================================
local Preflight = require("preflight")
local Feedback = require("feedback")
local log = Feedback.logger("Config")
local logScreen = Feedback.logger("ScreenInfo")

-- 逐个 require：单个模块出错只影响它自己，不会中断后面的模块
local loadFailures = {}

-- 旧模块名复用同一份加载结果，控制台里的旧 require 不会重复注册快捷键或监听器。
local function loadModule(name, previousName)
    local started = PerformanceConfig and PerformanceConfig.enabled and hs.timer.absoluteTime()
    local ok, err = pcall(require, name)
    if started and Performance then Performance.finish("module", name, started, ok) end
    if ok then
        if previousName then package.loaded[previousName] = package.loaded[name] end
        return
    end
    local message = tostring(err)
        :gsub("^error loading module '.-' from file '.-':\n?", "")
        :gsub("^\t", "")
    loadFailures[#loadFailures + 1] = name .. ": " .. message
    log("模块加载失败 %s %s", name, message)
end

function notify(title, message)
    hs.notify.new({title = title, informativeText = message}):send()
end

-- 按依赖顺序加载模块
loadModule("config")                                -- 用户配置
loadModule("performance")                           -- 会话内性能统计
loadModule("control_settings")                      -- 合并面板设置与固定规则
loadModule("app_exclusions")                        -- 监听前台应用变化
loadModule("window_geometry", "window_utils")       -- 边距计算、窗口调整和还原
loadModule("window_focus")                          -- 前台窗口选择和微信主窗口识别
loadModule("performance_hooks")                     -- 监测窗口查询
loadModule("shortcuts")                             -- 快捷键定义、冲突检测和帮助内容
loadModule("alert")                                 -- 统一弹窗（需早于其它模块加载）
loadModule("auto_policy")                           -- 检测→调整类工具的公共骨架（屏幕/合盖快照、去抖调度）
loadModule("battery_control")                       -- 电池菜单、固件限充、临时充满与自动策略
loadModule("screen_frame")                          -- 修正菜单栏状态切换后 hs.screen:frame() 的滞后
loadModule("window_actions", "rectangle")           -- 窗口移动、缩放、分屏、交换和布局计算
loadModule("mouse_snap")                            -- 鼠标贴边吸附（拖动窗口到边缘）
loadModule("workspace_layout", "layout")            -- 按名称保存和恢复工作区
loadModule("edge_dock")                             -- Edge Dock（必须在 window_tiling 之前加载）
loadModule("window_tiling", "tiling")               -- 窗口平铺（依赖 EdgeDock）
loadModule("window_split", "stitch_fullscreen")     -- 两个窗口按原宽度比例左右分屏（依赖 WindowTiling）
loadModule("edge_dock_automation", "auto_dock")     -- 应用启动后自动停靠（依赖 EdgeDock）
loadModule("window_auto_close", "auto_close")       -- 应用窗口闲置自动关闭（不退出应用）
loadModule("display_layout")                        -- 按显示器组合保存和恢复布局
loadModule("menu_bar_auto_hide")                    -- 菜单栏自动隐藏：外接屏 In Full Screen Only / 内置屏 Always
loadModule("night_shift")                           -- Night Shift：外接屏 + 合盖时打开，用内置屏时关闭
loadModule("window_profile")                        -- 窗口布局属性：屏幕变化后按属性重排
loadModule("capswriter")                            -- CapsWriter 录音控制（键盘、鼠标侧键和手柄）
loadModule("input_gestures")                        -- 触控板三指点按和鼠标绘图
-- 与 Ghostty 配置一起管理，未安装该配置时跳过。
local codexInput = os.getenv("HOME") .. "/Downloads/ghostty/codex-input.lua"
if hs.fs.attributes(codexInput, "mode") == "file" then
    package.preload["ghostty_codex_input"] = function() return dofile(codexInput) end
    loadModule("ghostty_codex_input")
end
loadModule("external_sync")                         -- 指定外置卷接入后备份资料、归档听写
loadModule("notification_watch")                    -- 通知监听：签到通知自动执行脚本 / 信息验证码自动复制并粘贴
loadModule("bluetooth_auto_on", "wifi_bluetooth")   -- 连上指定 Wi-Fi 或有线网络时打开蓝牙
loadModule("iloud_reconnect", "iloud_fix")          -- iLoud 首次连接音量过小时自动断开重连
loadModule("gamepad_launcher", "gamepad_hook")      -- 连接手柄时通过 pm2 启动 xbox
loadModule("shortcut_help", "keybindings")          -- 按住快捷键显示帮助面板
loadModule("screenshot_ocr", "ocr_shot")            -- 截图 OCR 成 Markdown(LaTeX) (⇧⌘3)
loadModule("ordered_image_paste", "ordered_paste")  -- 剪贴板多图按顺序逐张粘贴 (⌃⌥⌘P)
loadModule("keyboard_lock")                         -- 键盘锁：Ctrl+L 启停锁定

loadModule("control_center")                        -- 控制面板与性能监控

-- ============================================
-- 屏幕信息查看（用于配置显示器边距）
-- ============================================

local function screenDetail(screen, i)
    local frame, id = screen:frame(), screen:id()
    if frame and id then
        return string.format("屏幕 %d %s  %.0f × %.0f  ID %d  screen_%d",
            i, screen:name() or "未知", frame.w, frame.h, id, id)
    end
end

-- 显示当前所有屏幕的信息（Ctrl+Opt+Cmd+I）
local function showScreenInfo()
    local info = {}
    local read, screens = pcall(hs.screen.allScreens)
    for i, screen in ipairs(read and screens or {}) do
        local ok, detail = pcall(screenDetail, screen, i)
        if ok and detail then info[#info + 1] = detail end
    end

    local win = hs.window.focusedWindow()
    if win then
        -- 切屏期间焦点窗口可能已关闭或暂时找不到所属屏幕。仍展示可读的屏幕列表。
        local ok, detail = pcall(function()
            local screen, app = win:screen(), win:application()
            if not screen then return end
            local m = getAppMargin(win, screen)
            return string.format("当前窗口 %s  %s  ID %d\n边距 左 %d  右 %d  上 %d  下 %d  内 %d",
                app and app:name() or "未知", screen:name() or "未知", screen:id(),
                m.left, m.right, m.top or 0, m.bottom or 0, m.inner)
        end)
        if ok and detail then info[#info+1] = detail end
    end

    local msg = #info > 0 and table.concat(info, "\n") or "显示器暂未就绪"
    Alert.show(msg, { timeout = 4, align = "left" })
    logScreen(msg)
end
if Shortcuts then Shortcuts.bind("info", showScreenInfo) end

-- Window Context: 自动截屏 OCR 并维护窗口上下文记忆
-- require("window_context")

local problems = Preflight.checkUnloaded()
for _, failure in ipairs(Shortcuts and Shortcuts.problems or {}) do
    problems[#problems + 1] = failure
end
for _, failure in ipairs(loadFailures) do
    problems[#problems + 1] = failure
end
Preflight.report(problems)

-- 控制台里用 ReloadChecked() 重载：语法有问题就弹窗，不重载
_G.ReloadChecked = function()
    local writer = package.loaded.capswriter
    if writer and writer.isCapturing() then
        log("正在听写，已跳过配置重载")
        return false
    end
    local errors = Preflight.check()
    if #errors > 0 then
        Preflight.report(errors)
        return
    end
    hs.reload()
end

-- ============================================
-- 启动提示
-- ============================================

if #problems == 0 then
    notify("Rectangle 风格管理器已加载", "⌃⌥⌘ , 打开控制面板 · 按住 ⌃⌥ / 查看快捷键")
    log("配置已加载")
end
