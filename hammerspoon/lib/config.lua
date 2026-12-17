-- ============================================
-- 全局配置中心
-- 所有用户可配置项都集中在这里
-- ============================================

-- 禁用窗口动画
hs.window.animationDuration = 0

-- 配置文件路径
CONFIG_PATH = os.getenv("HOME") .. "/.hammerspoon/"

-- Edge Dock 状态文件路径
EDGEDOCK_STATE_FILE = CONFIG_PATH .. "edge_dock_state.json"

-- ============================================
-- CapsWriter 开关
-- ============================================

CapsWriterConfig = {
    screenshotEnabled = true,   -- 录音开始时截取聚焦窗口，供远端校对术语
    mouseEnabled = false,  -- 鼠标侧键开关，默认关闭
                           -- true  = 按住侧键录音、松开停止
                           -- false = 不监听侧键，只保留键盘快捷键（见 shortcuts.lua），侧键恢复系统的前进/后退

    -- 客户端自动拉起
    -- 必须由 Hammerspoon 启动（而非 pm2 / 登录项），否则 macOS 不给麦克风权限，录音会全程静音
    autoStart     = true,
    clientPython  = "/Users/yangqian/miniconda3/bin/python",
    clientScript  = "/Users/yangqian/Downloads/CapsWriter-Offline/core_client.py",
    clientWorkDir = "/Users/yangqian/Downloads/CapsWriter-Offline",
    clientLog     = "logs/client_stdout.log",  -- 相对 clientWorkDir
    startTimeout  = 45,                        -- 等待客户端就绪的最长秒数

    -- 远程服务端（跑在另一台机器上，通过 pm2 管理）
    -- 检测到远程端口不可达时自动唤起，无需手动操作
    remoteHost    = "rmsh",                    -- ~/.ssh/config 里的主机名
    remoteService = "capswriter-server",       -- 远程 pm2 进程名
    remoteWorkDir = "/home/yangqian/Downloads/CapsWriter-Offline",
    remotePort    = 6016,                      -- 远程服务端口
    remoteTimeout = 120,                       -- 等待远程端口就绪的最长秒数
}

-- ============================================
-- 修饰键配置
-- ============================================

mash = {"ctrl", "alt"}           -- 主修饰键：Ctrl + Option
mashShift = {"ctrl", "alt", "shift"}  -- Ctrl + Option + Shift

-- ============================================
-- 窗口尺寸微调配置（Ctrl + Opt + / -）
-- ============================================

ResizeConfig = {
    step     = 200,   -- 每按一次加宽/缩窄的像素
    minWidth = 200,  -- 缩窄时的最小宽度（像素）
}

-- ============================================
-- 鼠标贴边吸附（拖动窗口到屏幕边缘）
-- ============================================

MouseSnapConfig = {
    enabled = true,          -- 是否启用
    edgeSize = 24,           -- 左右边缘触发宽度（像素）
    hysteresis = 6,          -- 命中后允许回退或跨分界线的像素数，设为 0 关闭防抖
    topBand = 4,             -- 鼠标距可用区上沿多少像素内属于顶部区域
    topWindowMargin = 20,    -- 窗口上沿距可用区上沿多少像素内算「到顶」
    cornerRatio = 0.08,      -- 四角区域高度占可用高度的比例（限制在 50~120 像素）
    minDrag = 20,            -- 鼠标移动多少像素后才开始判断
    minFrameChange = 8,      -- 窗口位置变化多少像素才认为是在拖动窗口
                             -- （用于排除选文字、拖文件等操作）
    titleBarMax = 100,       -- 鼠标按下位置距窗口上沿不超过多少像素，视为抓的是标题栏
                             -- 窗口已经贴顶、拖不动时，靠这个判断是不是真的在拖窗口
    preview = true,          -- 是否显示半透明预览框
    previewColor = { red = 0.04, green = 0.52, blue = 1.0, alpha = 0.22 },
    previewBorderColor = { red = 0.04, green = 0.52, blue = 1.0, alpha = 0.85 },
}

-- 顶部横向分区（按鼠标水平位置）：
--   最左 1/6      -> 左 1/3
--   左 1/6 ~ 1/3  -> 左 2/3
--   中间 1/3      -> 居中 2/3
--   右 1/3 ~ 5/6  -> 右 2/3
--   最右 1/6      -> 右 1/3

-- ============================================
-- 边距配置
-- ============================================

-- 默认边距（所有应用和显示器的默认值）
margin = {
    left = 10,      -- 左侧边距（距离屏幕左边缘）
    right = 10,      -- 右侧边距（距离屏幕右边缘）
    top = 0,         -- 顶部边距（距离屏幕上边缘）
    bottom = 0,      -- 底部边距（距离屏幕下边缘）
    inner = 40,      -- 中间边距（窗口之间的空隙）
}

-- 应用特定边距配置（可选）
-- 应用名（不区分大小写） -> 边距增量（相对默认边距的增减量，不是绝对边距）
-- 只写需要调整的字段，未写的字段视为 0（即沿用默认边距）
appMargins = {
    -- Chrome 右侧留得更宽
    ["Google Chrome"] = { right = 100 },
    -- NetNewsWire 左侧贴边、右侧留宽：左边距 11 - 11 = 0，右边距 11 + 49 = 60
    ["NetNewsWire"] = { left = -10, right = 50 },
    -- 与默认边距一致的可以留空（Code 当前无需调整）
    ["Code"] = {},
}

-- 显示器特定边距配置（可选）
-- 支持通过屏幕名称或屏幕ID匹配，值与 appMargins 一样是相对默认边距的增量
-- 与 appMargins 的增量叠加（不是二选一）：应用配置在显示器配置的基础上继续增减
displayMargins = {
    -- 示例：内置显示器（与默认边距一致时留空即可）
    -- ["Built-in Retina Display"] = {},

    -- 示例：特定外接显示器（通过名称匹配）
    -- ["LG ULTRAWIDE"] = { left = 19, right = 19, inner = 20 },  -- 即 30 / 30 / 60

    -- 示例：通过屏幕ID匹配（使用 screen_ID 格式）
    -- ["screen_69731840"] = { left = 4, right = 4, inner = 5 },  -- 即 15 / 15 / 45

    -- Mi Monitor：底部留出 160（默认 0 + 160），给底部区域让位
    ["Mi Monitor"] = {
        -- left = 400,
        -- bottom = 160,   -- 底部边距（距离屏幕下边缘）
    }
}

-- 应用+显示器组合配置（在显示器/应用增量之上再叠加）
-- 格式：["应用名"] = { ["显示器名"] = {边距增量} }
appDisplayMargins = {
    -- 示例：Chrome 在外接显示器上再收一点边距
    -- ["Google Chrome"] = {
    --     ["DELL U2723QE"] = { left = 89, right = 9, inner = 10 },   -- 即 100 / 20 / 50
    --     ["screen_69731840"] = { left = 69 },                       -- 即 80 / 11 / 40
    -- },
}

-- ============================================
-- Edge Dock 配置
-- ============================================

EdgeDockConfig = {
    maxSlots = 7,       -- 最大槽位数（1-9）
    barWidth = 4,       -- 小条宽度（像素）
    topMargin = 6,      -- 顶部边距（距离屏幕上边缘）
    bottomMargin = 6,   -- 底部边距（距离屏幕下边缘）
    barGap = 10,        -- 小条之间的空隙（像素）
    barRightOffset = 3, -- 小条距离屏幕右边缘的偏移（像素）
    hideDelay = 0,      -- 鼠标离开后多久收起（秒），0表示立即收起
    showMask = false,      -- 是否显示右侧遮罩条（遮挡窗口边缘露出的一小角）
    saveWindowSize = false, -- 是否保存/强制恢复窗口大小
                            -- false（默认）：不锁定窗口大小，预览时可自由调整大小，解除停靠时保留当前大小
                            -- true：停靠时锁定窗口大小，预览/隐藏/解除停靠都使用停靠时的尺寸

    -- 鼠标触发范围配置（像素）
    triggerRange = {
        leftExtend = 7,   -- 槽位左侧向左扩展的触发范围
        rightExtend = 5,  -- 屏幕右边缘向右扩展的触发范围
        topExtend = 5,    -- 槽位顶部向上扩展的触发范围
        bottomExtend = 5, -- 槽位底部向下扩展的触发范围
    },

    -- 深色/浅色模式颜色配置
    colors = {
        dark = {
            emptyBar = {alpha = 0.3, red = 0.3, green = 0.3, blue = 0.3},      -- 空槽位颜色
            emptyText = {alpha = 0, red = 1, green = 1, blue = 1},              -- 空槽位文字颜色
            highlightOccupied = {alpha = 0.9, red = 0.3, green = 0.7, blue = 1.0},  -- 高亮-有窗口
            highlightEmpty = {alpha = 0.6, red = 0.5, green = 0.5, blue = 0.5},     -- 高亮-空槽位
            highlightText = {alpha = 1, red = 1, green = 1, blue = 1},          -- 高亮文字颜色
            normalOccupiedText = {alpha = 1, red = 0, green = 0, blue = 0},     -- 正常-有窗口文字
            mask = {alpha = 1, red = 0, green = 0, blue = 0},                   -- 遮罩条颜色
        },
        light = {
            emptyBar = {alpha = 0.2, red = 0.7, green = 0.7, blue = 0.7},      -- 空槽位颜色（浅灰）
            emptyText = {alpha = 0, red = 0.3, green = 0.3, blue = 0.3},        -- 空槽位文字颜色（深灰）
            highlightOccupied = {alpha = 0.9, red = 0.2, green = 0.5, blue = 0.9},  -- 高亮-有窗口（深蓝）
            highlightEmpty = {alpha = 0.5, red = 0.6, green = 0.6, blue = 0.6},     -- 高亮-空槽位
            highlightText = {alpha = 1, red = 1, green = 1, blue = 1},          -- 高亮文字颜色
            normalOccupiedText = {alpha = 1, red = 1, green = 1, blue = 1},     -- 正常-有窗口文字（浅色模式用白色）
            mask = {alpha = 1, red = 0, green = 0, blue = 0},                   -- 遮罩条颜色
        }
    },

    -- 已知应用颜色表（支持深色/浅色模式）
    -- 如果不指定某个模式，则回退到另一个模式
    knownAppColors = {
        ["WeChat"] = {
            dark  = {red = 0.40, green = 0.65, blue = 0.45},
            light = {red = 0.15, green = 0.35, blue = 0.20},
        },
        ["ChatGPT"] = {
            dark  = {red = 0.65, green = 0.65, blue = 0.65},
            light = {red = 0.18, green = 0.18, blue = 0.18},
        },
        ["Music"] = {
            dark  = {red = 1.00, green = 0.30, blue = 0.38},
            light = {red = 0.45, green = 0.18, blue = 0.25},
        },
        ["Kimi"] = {
            dark  = {red = 0.55, green = 0.60, blue = 0.80},
            light = {red = 0.28, green = 0.38, blue = 0.60},
        },
        ["Safari"] = {
            dark  = {red = 0.25, green = 0.65, blue = 1.00},
            light = {red = 0.05, green = 0.38, blue = 0.80},
        },
        ["Chrome"] = {
            dark  = {red = 1.00, green = 0.40, blue = 0.20},
            light = {red = 0.65, green = 0.18, blue = 0.05},
        },
        ["Code"] = {
            dark  = {red = 0.25, green = 0.55, blue = 0.95},
            light = {red = 0.05, green = 0.30, blue = 0.60},
        },
        ["Terminal"] = {
            dark  = {red = 0.70, green = 0.70, blue = 0.70},
            light = {red = 0.12, green = 0.12, blue = 0.12},
        },
    }
}

-- ============================================
-- 窗口平铺配置
-- ============================================

TilingConfig = {
    spacing = 0,        -- 默认间距（可以是负数，表示重叠）
    mode = "single",    -- 默认模式: "single" | "multi" | "perScreen"
                        -- "single" - 只在主显示器平铺所有窗口
                        -- "multi"  - 将窗口均匀分配到所有显示器
                        -- "perScreen" - 每个显示器平铺自己的窗口
    layout = "row",     -- 排布方式: "row" - 所有窗口左右排成一排（默认）
                        --           "grid" - 按宽高比铺成网格（如 4 个窗口 2x2）
    targetAspect = 1.6, -- layout = "grid" 时的单元格理想宽高比（宽/高）
    minWindowWidth = 600, -- 窗口最小宽度：单元格宽度小于该值时，间距自动变成负数
                          -- （相邻窗口重叠），尽量让每个窗口保持这个宽度；0 表示关闭
}

-- ============================================
-- 自动停靠配置
-- ============================================

AutoDockConfig = {
    -- 应用名 = 槽位编号 (1-9)
    ["Music"] = 5,  -- Apple Music 停靠到槽位 5
    -- ["ChatGPT"] = 2,
    ["WeChat"] = 1, -- 微信停靠到槽位 1
}

-- ============================================
-- 显示器布局记忆配置
-- ============================================

DisplayLayoutConfig = {
    -- 状态文件路径（相对于 CONFIG_PATH）
    stateFile = "display_layouts.json",
}

-- ============================================
-- 通知监听配置（通知内容命中关键词时自动执行命令）
-- ============================================

NotificationWatchConfig = {
    enabled = true,              -- 是否启用监听
    appNames = {"QQ"},           -- 仅允许这些应用的通知触发签到，按横幅开头的应用名匹配
    keywords = {"签到"},          -- 通知文本命中任一关键词即触发（应用名/标题/副标题/正文都会匹配）
    command = "/Users/yangqian/Downloads/unified_export/rollcall/rollcall_checkin.sh",
    -- 执行 command 前补进 PATH 的目录（冒号分隔）；Hammerspoon 继承的是 launchd 的
    -- 最小环境，PATH 只有 /usr/bin:/bin:/usr/sbin:/sbin，而签到链路要用 homebrew 的
    -- sqlcipher 解密 QQ 库，缺了它会直接报「未找到 sqlcipher」退出。留空表示不修改 PATH。
    extraPath = "/opt/homebrew/bin:/usr/local/bin",
    cooldown = 60,               -- 两次触发之间的最小间隔（秒），避免事件风暴重复执行
    healthCheckInterval = 300,   -- 观察者健康检查间隔（秒），0 表示不检查
                                 -- 监听本身是事件驱动的（有通知才唤醒），这里只是防止观察者被系统断开后失联
    notifyOnTrigger = true,      -- 触发时发一条系统通知
}

-- ============================================
-- 信息验证码自动复制 / 粘贴配置
-- ============================================
-- 通知监听（notification_watch）识别到这些应用的通知里含验证码时，
-- 把验证码本身写入剪贴板，默认再直接粘贴到当前前台应用的输入框里，
-- 并用统一弹窗提示（见 lib/alert.lua）。

VerificationCodeConfig = {
    enabled = true,
    -- 通知横幅开头的应用名（中文系统为「信息」，英文系统为「Messages」）
    appNames = {"信息", "Messages", "iMessage"},
    alertTimeout = 3,     -- 弹窗显示时长（秒）
    dedupeSeconds = 30,   -- 同一验证码在此时间内重复出现时不再复制
    autoPaste = true,     -- 复制后直接按 Cmd+V 粘贴到前台应用（false 则只复制）
    pasteDelay = 0,     -- 自动粘贴前等待的秒数（等剪贴板写入、横幅事件结束）
    -- 只在焦点是输入框时粘贴，避免把验证码打进密码框、按钮等位置
    pasteOnlyInTextFields = true,
}

-- ============================================
-- 键盘锁配置（临时锁定键盘，见 lib/keyboard_lock.lua）
-- ============================================

KeyboardLockConfig = {
    toggleMods      = {"ctrl"},   -- 启停锁定的修饰键
    toggleKey       = "l",        -- 启停锁定的按键，即 Ctrl+L
    blockMediaKeys  = true,       -- 是否连音量/亮度等媒体键一起拦截
                                  -- （true 时锁定期间按音量键不会有反应）
    keyFlash        = "🔒",        -- 锁定期间按到按键时闪出的提示（只显示这一个 emoji）
    keyFlashTimeout = 0.5,         -- 上面这个 emoji 的显示时长（秒）
    autoUnlockAfter = 0,          -- 锁定超过该秒数后自动解锁（0 = 不自动解锁，默认）
                                  -- 不自动解锁时，万一启停键失灵：Hammerspoon 菜单栏图标
                                  -- → Reload Config（重载即解锁，见 lib/keyboard_lock.lua）
}

-- ============================================
-- 应用窗口自动关闭配置（见 lib/auto_close.lua）
-- ============================================
-- apps 的格式：[应用名或 bundle ID] = 闲置秒数
-- 应用切到后台超过指定秒数后，关闭它的窗口（应用本身不会退出）。
-- 完全事件驱动：切后台挂一次性定时器，应用回到前台/窗口获得焦点即取消。
-- 单个应用也可以写成 { idleSeconds = 秒数, closeFullScreen = true/false }。

AutoCloseConfig = {
    enabled = true,           -- 是否启用
    closeFullScreen = false,  -- 全局默认：是否连全屏窗口一起关
                              -- （视频通话/屏幕共享/全屏播放时建议保持 false）
    apps = {
        ["QQ"] = 60,          -- QQ 切到后台 1 分钟后关闭它的窗口
        -- ["WeChat"] = 300,  -- 微信闲置 5 分钟
        -- ["com.tencent.xinWeChat"] = 300,  -- 也可以用 bundle ID
    },
}

-- ============================================
-- 配置加载完成
-- ============================================

print("[Config] 配置已加载")

-- ============================================
-- 工具函数（配置相关）
-- ============================================

-- 获取屏幕标识（名称或ID）
function getScreenIdentifier(screen)
    if not screen then return nil end
    return screen:name() or ("screen_" .. screen:id())
end

-- 在配置表中查找匹配的边距项：精确名称 → screen_<id> → 大小写不敏感
local function lookupMarginConfig(configs, key, screen)
    if not configs or not key then return nil end
    if configs[key] then return configs[key] end
    if screen then
        local idKey = "screen_" .. screen:id()
        if configs[idKey] then return configs[idKey] end
    end
    for name, config in pairs(configs) do
        if string.lower(name) == string.lower(key) then
            return config
        end
    end
    return nil
end

-- 分层叠加边距：默认边距 + 各层增量（显示器 → 应用 → 应用+显示器）
-- appMargins / displayMargins / appDisplayMargins 里写的都是相对默认边距的增量，
-- 未写的字段视为 0（沿用默认边距）；各层增量相加（不是覆盖），因此显示器配置的 bottom
-- 对写了自身左右边距的应用（如 Chrome）同样生效
local MARGIN_FIELDS = {"left", "right", "top", "bottom", "inner"}

local function mergeMargin(layers)
    local result = {}
    for _, field in ipairs(MARGIN_FIELDS) do
        result[field] = margin[field] or 0
    end
    -- layers 里可能夹着 nil（该层没有配置）；ipairs 会在第一个 nil 处停止，
    -- 从而漏掉后面的层（例如显示器无配置时应用增量被整段跳过），所以这里用 pairs 遍历，
    -- 它只访问实际存在的键。累加的是整数，遍历顺序不影响结果
    for _, cfg in pairs(layers) do
        if cfg then
            for _, field in ipairs(MARGIN_FIELDS) do
                local v = cfg[field]
                if v then result[field] = result[field] + v end
            end
        end
    end
    return result
end

-- 获取边距配置（分层叠加：默认边距 + 显示器/应用/应用+显示器增量）
-- 内部实现：实际查询逻辑
local function computeAppMargin(win)
    local app = win:application()
    local appName = app and app:name() or nil
    local screen = win:screen()
    local screenId = getScreenIdentifier(screen)

    -- 1. 应用+显示器组合配置（最具体）
    local appDisplayCfg = lookupMarginConfig(appDisplayMargins[appName], screenId, screen)
    -- 2. 应用特定配置
    local appCfg = lookupMarginConfig(appMargins, appName)
    -- 3. 显示器特定配置
    local displayCfg = lookupMarginConfig(displayMargins, screenId, screen)

    -- 4. 把各层增量叠加到默认边距上
    return mergeMargin({displayCfg, appCfg, appDisplayCfg})
end

-- 边距查询缓存：同一窗口在一次快捷键处理中会被多次查询（getUsableArea / detectLayoutMode 等），
-- 短 TTL 缓存避免重复的 win:application() / screen:name() 桥接调用
local marginCache = {}       -- key: winId -> { time = number, margin = table }
local MARGIN_CACHE_TTL = 1.0 -- 秒

function getAppMargin(win)
    if not win then return margin end

    local wid = win:id()
    local now = hs.timer.secondsSinceEpoch()
    if wid then
        local cached = marginCache[wid]
        if cached and now - cached.time < MARGIN_CACHE_TTL then
            return cached.margin
        end
    end

    local result = computeAppMargin(win)
    if wid then
        marginCache[wid] = { time = now, margin = result }
    end
    return result
end

-- 计算屏幕可用区域（扣除边距后的区域）
-- @param max 屏幕 frame
-- @param win 可选，窗口对象，用于获取应用特定边距
function getUsableArea(max, win)
    local m = win and getAppMargin(win) or margin
    -- computeAppMargin 已把各层边距合并成完整配置，这里只做兜底
    local top = m.top or 0
    local bottom = m.bottom or 0
    return {
        x = max.x + m.left,
        y = max.y + top,
        w = max.w - m.left - m.right,
        h = max.h - top - bottom
    }
end

-- ============================================
-- 通用工具函数
-- ============================================

function notify(title, message)
    hs.notify.new({title = title, informativeText = message}):send()
end

-- ============================================
-- 微信窗口选择辅助
-- 微信的搜索/隐藏窗口常被误识别为前台窗口，这里提供主窗口选择逻辑。
-- 语义：
--   candidateWin 可用（标准、可见、非槽位、非屏幕外）时原样返回 —— 用户聚焦哪个窗口就操作哪个，
--     这样文章窗口 / 公众号窗口 / 聊天窗口才能各自独立调整位置；
--   candidateWin 不可用或传 nil 时，才回退去挑「微信主窗口」（标题 WeChat/Weixin/微信）。
-- 需要主窗口的调用方（自动停靠、Edge Dock 槽位）应显式传 nil。
-- ============================================

function pickWeChatMainWindow(app, candidateWin)
    if not app then return candidateWin end

    local appName = app:name() or ""
    local lowerName = string.lower(appName)
    if lowerName ~= "wechat" and lowerName ~= "weixin" and lowerName ~= "微信" then
        return candidateWin
    end

    local mainTitles = { ["WeChat"] = true, ["Weixin"] = true, ["微信"] = true }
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

    local function isDockedHiddenWindow(win)
        if not win then return false end
        local wid = win:id()
        return wid ~= nil and dockedHiddenWinIds[wid] == true or false
    end

    -- 判断窗口能不能作为「用户正在操作的窗口」：标准窗口、未最小化、拿得到有效 id、
    -- 未被 Edge Dock 隐藏、没被藏到屏幕外、尺寸正常。
    -- 注意：这里不按标题否定窗口——文章窗口和搜索窗口同名，按标题否定会把用户正在调整的
    -- 文章窗口换成公众号窗口，导致这两个窗口无法区分
    local function isUsableWindow(win)
        if not win then return false end

        local wid = win:id()
        if not wid or wid <= 0 then return false end

        if not win.isStandard or not win:isStandard() then return false end

        local okMin, minimized = pcall(function() return win:isMinimized() end)
        if okMin and minimized then return false end

        if isDockedHiddenWindow(win) then return false end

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

        return true
    end

    -- 候选窗口本身可用就直接用：用户聚焦哪个微信窗口就操作哪个，
    -- 这样文章窗口、公众号窗口、聊天窗口才能各自独立调整位置
    if isUsableWindow(candidateWin) then
        return candidateWin
    end

    local ok, allWindows = pcall(function() return app:allWindows() end)
    if not ok or not allWindows then return candidateWin end

    local bestMain = nil
    local bestOther = nil

    for _, win in ipairs(allWindows) do
        if isUsableWindow(win) then
            local title = win:title() or ""
            local frame = win:frame()
            local area = frame and (frame.w * frame.h) or 0

            if not searchTitles[title] then
                if mainTitles[title] then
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
        print("[WeChatHelper] 选择主窗口: title=[" .. bestMain.title .. "]")
        return bestMain.win
    end
    if bestOther then
        print("[WeChatHelper] 未找到主标题，选择最大可用窗口: title=[" .. bestOther.title .. "]")
        return bestOther.win
    end

    return candidateWin
end

-- 严格查找「微信主窗口」：只认标题 WeChat / Weixin / 微信，且必须属于
-- 主微信实例（com.tencent.xinWeChat，排除同名的 WeChat2 双开实例）。
-- 与 pickWeChatMainWindow 不同，这里绝不回退到聊天/文章/小程序窗口，
-- 供自动停靠、槽位恢复/重连等「只应操作主窗口」的场景使用。
function findWeChatMainWindow()
    local bundleID = "com.tencent.xinWeChat"
    local mainTitles = { ["WeChat"] = true, ["Weixin"] = true, ["微信"] = true }

    local best = nil
    local bestArea = -1

    for _, win in ipairs(hs.window.allWindows()) do
        local okApp, app = pcall(function() return win:application() end)
        if okApp and app then
            local okBundle, winBundle = pcall(function() return app:bundleID() end)
            local okStd, standard = pcall(function() return win:isStandard() end)
            local title = win:title() or ""
            if okBundle and winBundle == bundleID and okStd and standard and mainTitles[title] then
                local area = 0
                pcall(function()
                    local f = win:frame()
                    area = (f and f.w * f.h) or 0
                end)
                if area > bestArea then
                    bestArea = area
                    best = win
                end
            end
        end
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

local WECHAT_MAIN_TITLES = { ["WeChat"] = true, ["Weixin"] = true, ["微信"] = true }

function isWeChatAppName(name)
    local lower = string.lower(name or "")
    return lower == "wechat" or lower == "weixin" or lower == "微信"
end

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

-- 焦点缓存：事件驱动失效（见 rectangle.lua 的窗口过滤器）+ 0.2s 兜底 TTL
-- 相比固定短 TTL，绝大多数调用直接命中缓存，只在焦点真正变化时才做 AX 查询
_G._hsFocusedWindowCache = _G._hsFocusedWindowCache or { time = 0, result = nil, invalidated = false }

-- 供其他模块在检测到焦点变化时调用，立即让缓存失效
function invalidateFocusedWindowCache()
    _G._hsFocusedWindowCache.invalidated = true
end

-- 判断应用是否为微信（先按名称快速判断，再确认 bundleID，避免对每个应用做 bundleID 查询）
local function isWeChatApp(app)
    if not app then return false end
    local ok, name = pcall(function() return app:name() end)
    if not ok or not name then return false end
    local lower = string.lower(name)
    if lower ~= "wechat" and lower ~= "weixin" and lower ~= "微信" then
        return false
    end
    local okb, bundleID = pcall(function() return app:bundleID() end)
    return okb and bundleID == "com.tencent.xinWeChat"
end

function hs.window.focusedWindow()
    local cache = _G._hsFocusedWindowCache
    local now = hs.timer.secondsSinceEpoch()

    if not cache.invalidated and now - cache.time < 0.2 then
        return cache.result
    end
    cache.invalidated = false

    local win = originalFocusedWindow()
    local frontApp = hs.application.frontmostApplication()

    if not frontApp then
        cache.time = now
        cache.result = win
        return win
    end

    -- 快捷路径：原函数返回的窗口已经属于最前台应用（最常见情况），
    -- 通过应用对象比较跳过 bundleID 的重复 AX 查询
    if win then
        local app = win:application()
        if app and app == frontApp then
            if isWeChatApp(frontApp) then
                local fixed = pickWeChatMainWindow(frontApp, win)
                if fixed then
                    cache.time = now
                    cache.result = fixed
                    return fixed
                end
            end
            cache.time = now
            cache.result = win
            return win
        end
    end

    -- 原函数返回的窗口不属于最前台应用（Chrome App / PWA 等），直接询问前台应用的聚焦窗口
    local isWeChat = isWeChatApp(frontApp)

    local ok, appWin = pcall(function() return frontApp:focusedWindow() end)
    if ok and appWin then
        if isWeChat then
            local fixed = pickWeChatMainWindow(frontApp, appWin)
            if fixed then
                cache.time = now
                cache.result = fixed
                return fixed
            end
        end
        cache.time = now
        cache.result = appWin
        return appWin
    end

    -- 备选：最前台应用的主窗口
    local ok2, mainWin = pcall(function() return frontApp:mainWindow() end)
    if ok2 and mainWin then
        if isWeChat then
            local fixed = pickWeChatMainWindow(frontApp, mainWin)
            if fixed then
                cache.time = now
                cache.result = fixed
                return fixed
            end
        end
        cache.time = now
        cache.result = mainWin
        return mainWin
    end

    cache.time = now
    cache.result = win
    return win
end

print("[Config] hs.window.focusedWindow 已补丁：优先使用前台应用的 focusedWindow，并修复微信搜索窗口误识别")

-- 快速设置窗口 frame（无动画，解决 AXEnhancedUserInterface 问题）
-- 按应用缓存 AX 状态：多数应用没有启用 AXEnhancedUserInterface，
-- 缓存后可跳过 applicationElement 创建及属性读写的额外 AX 调用
local axUiStateCache = {}   -- key: "pid|appName" -> { enhanced = bool, axApp = ax or nil }

-- 窗口 isStandard 短 TTL 缓存：批量移动（平铺/布局恢复）时避免对同一窗口重复 AX 查询
local standardCache = {}    -- key: winId -> { time = number, standard = bool }

local function windowIsStandard(win)
    local wid = win:id()
    if not wid then
        local ok, std = pcall(function() return win:isStandard() end)
        return ok and std or false
    end
    local cached = standardCache[wid]
    local now = hs.timer.secondsSinceEpoch()
    if cached and now - cached.time < 2.0 then
        return cached.standard
    end
    local ok, std = pcall(function() return win:isStandard() end)
    std = ok and std or false
    standardCache[wid] = { time = now, standard = std }
    return std
end

function setWinFrame(win, rect)
    if not win or not win.isStandard or not windowIsStandard(win) then return end

    local app = win:application()
    local appKey = nil
    local cachedAx = nil
    if app then
        local okPid, pid = pcall(function() return app:pid() end)
        local okName, appName = pcall(function() return app:name() end)
        if okPid and okName then
            appKey = pid .. "|" .. appName
            cachedAx = axUiStateCache[appKey]
        end
    end

    if cachedAx then
        -- 已缓存该应用的 AX 状态
        if cachedAx.enhanced and cachedAx.axApp then
            local axApp = cachedAx.axApp
            local ok, err = pcall(function()
                axApp.AXEnhancedUserInterface = false
                win:setFrame(rect, 0)
                axApp.AXEnhancedUserInterface = true
            end)
            if not ok then
                print("[setWinFrame] 设置窗口 frame 失败: " .. tostring(err))
            end
        else
            -- 未启用该选项：直接设置，避免额外 AX 调用
            local ok, err = pcall(function() win:setFrame(rect, 0) end)
            if not ok then
                print("[setWinFrame] 设置窗口 frame 失败: " .. tostring(err))
            end
        end
        return
    end

    -- 首次遇到该应用：读取并缓存 AX 状态
    local axApp, wasEnhanced = nil, false
    if app then
        local okEl, el = pcall(hs.axuielement.applicationElement, app)
        if okEl and el then
            axApp = el
            local okRead, v = pcall(function() return el.AXEnhancedUserInterface end)
            wasEnhanced = okRead and v == true or false
        end
    end

    if appKey then
        axUiStateCache[appKey] = { enhanced = wasEnhanced, axApp = axApp }
    end

    if wasEnhanced and axApp then
        local ok, err = pcall(function()
            axApp.AXEnhancedUserInterface = false
            win:setFrame(rect, 0)
            axApp.AXEnhancedUserInterface = true
        end)
        if not ok then
            print("[setWinFrame] 设置窗口 frame 失败: " .. tostring(err))
        end
    else
        local ok, err = pcall(function() win:setFrame(rect, 0) end)
        if not ok then
            print("[setWinFrame] 设置窗口 frame 失败: " .. tostring(err))
        end
    end
end

-- 包装 setWinFrame：写入后通知 WindowProfile 记录该窗口的布局属性，
-- 这样显示器变化后可以按属性重排（见 lib/window_profile.lua）
local rawSetWinFrame = setWinFrame

function setWinFrame(win, rect, userAction)
    rawSetWinFrame(win, rect)
    if WindowProfile and WindowProfile.touch then
        -- 快捷键同步调用；鼠标吸附异步执行，显式传入 userAction。
        if WindowProfile.userChanged and (userAction or (Shortcuts and Shortcuts.inCallback)) then
            WindowProfile.userChanged(win)
        else
            WindowProfile.touch(win)
        end
    end
end

-- 获取当前窗口和屏幕信息
function getWinScreen(win)
    if not win then return nil, nil end
    local screen = win:screen()
    if not screen then return nil, nil end
    return screen:frame(), screen
end

-- ============================================
-- 窗口状态管理
-- ============================================

-- 存储还原信息（每个窗口）
windowHistory = {}

-- 循环状态记录：每个窗口的左右半屏循环状态
cycleState = {}

-- 三分之一循环状态
thirdCycleState = {}

-- 保存窗口原始状态
function saveWindowState(win)
    if not win then return end
    local id = win:id()
    if id then
        windowHistory[id] = win:frame()
    end
end

-- 还原窗口
function restoreWindow(win)
    if not win then return end
    local id = win:id()
    if id and windowHistory[id] then
        setWinFrame(win, windowHistory[id])
        windowHistory[id] = nil
        cycleState[id] = nil       -- 清除循环状态
        thirdCycleState[id] = nil  -- 清除三分屏循环状态
    end
end

-- 清理已关闭窗口的状态，避免长会话内存无限累积
function cleanupWindowState()
    local allWindows = hs.window.allWindows()
    local validIds = {}
    for _, win in ipairs(allWindows) do
        local id = win:id()
        if id then
            validIds[id] = true
        end
    end

    local function prune(tbl, name)
        local before = 0
        for _ in pairs(tbl) do before = before + 1 end
        for id in pairs(tbl) do
            if not validIds[id] then
                tbl[id] = nil
            end
        end
        local after = 0
        for _ in pairs(tbl) do after = after + 1 end
        if before ~= after then
            print(string.format("[Config] 清理 %s: %d -> %d", name, before, after))
        end
    end

    prune(windowHistory, "windowHistory")
    prune(cycleState, "cycleState")
    prune(thirdCycleState, "thirdCycleState")

    -- 清理短期缓存（边距 / isStandard），避免窗口大量开闭后无限增长
    marginCache = {}
    standardCache = {}
end

-- 每 60 秒清理一次历史状态
-- 必须保留定时器引用：hs.timer 的重复定时器一旦被 GC 就不再触发（此前这个清理是死掉的）
windowStateCleanupTimer = hs.timer.doEvery(60, cleanupWindowState)

-- 辅助函数：检查值是否在范围内
function approx(a, b, tolerance)
    tolerance = tolerance or 10
    return math.abs(a - b) < tolerance
end
