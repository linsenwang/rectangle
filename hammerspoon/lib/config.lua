-- ============================================
-- 全局配置中心
-- 窗口、停靠和自动化设置。快捷键见 shortcuts.lua。
-- ============================================

-- 禁用窗口动画
hs.window.animationDuration = 0

-- 本机路径随当前用户和 Hammerspoon 配置目录变化，远程路径单独设置。
local home = os.getenv("HOME")
local downloads = home .. "/Downloads/"
local capsWriterDir = downloads .. "CapsWriter-Offline"
CONFIG_PATH = (hs.configdir or (home .. "/.hammerspoon")):gsub("/+$", "") .. "/"
EDGEDOCK_STATE_FILE = CONFIG_PATH .. "edge_dock_state.json"

-- ⌃⌥⌘ , 打开控制面板。这里的固定规则优先于面板内保存的规则。
AppExclusionsConfig = {
    apps = {
        -- ["Keynote"] = true,  -- 手势、吸附、自动重排全部暂停
        -- ["com.microsoft.rdc.macos"] = {gestures=true, snap=true, reflow=true},
    },
}

-- 默认不采集。按 ⌃⌥⌘ . 可临时开启，设为 true 可从启动时开始统计。
PerformanceConfig = {enabled=false, slowWindowMs=30}

-- 电池菜单。首次读取沿用现有固件区间，菜单选择保存到 hs.settings。
BatteryConfig = {
    enabled = true,
    low = 79, high = 80,             -- 未设置区间时的预设
    poll = 30,                       -- 睡眠期间由固件维持最后一次设置
    pauseAt = 38, resumeAt = 35,     -- 可选高温限充，单位 °C
    topUpHours = 6,                  -- 临时充满最长持续时间，拔电提前结束
}

-- 手势开关。BTT 在运行时默认让它处理，避免一次手势触发两次。
GestureConfig = {
    deferToBTT = true,
    threeFingerTap = false,  -- 轻触不关闭窗口
    threeFingerPress = true, -- 保留按下触控板后松键关闭
    minPressSeconds = 0.035, -- 过滤轻触补发的瞬时点击和短促回弹
    closeInterval = 0.15,    -- 两次三指关闭的最短间隔（秒）
    tapSeconds = 0.25,       -- 从第一指落下到最后一指抬起
    joinSeconds = 0.10,      -- 仅轻触要求三指在此时间内落下
    tapMovement = 0.035,     -- 单指最大位移，按触控板宽高归一化
    drawings = true,
    learning = true,         -- 右键和双指绘图分别学习，仅保存在本机
    drawButton = 1,          -- 1 右键，2 中键，3 后退侧键
    minSize = 30,            -- 轨迹最小跨度（屏幕点）
    showTrail = true,
    button3Right = false,    -- 与 BTT 全局 Button 3 的停用状态一致
}

-- ============================================
-- CapsWriter 开关
-- ============================================

CapsWriterConfig = {
    host          = "127.0.0.1",  -- 本机客户端 UDP 地址
    port          = 6018,
    statusPort    = 6019,         -- 处理状态回传端口
    pingTimeout   = 1.5,          -- 等待 PING 回包的秒数
    alertTimeout  = 0.8,
    keyEnabled    = true,         -- 按键见 shortcuts.lua 的 dictate
    tapSeconds    = 1.0,          -- 键盘与手柄共用。短按取整理稿，按住听写
    triggerButton = 4,            -- 3 为后退，4 为前进
    suppress      = true,         -- 监听时拦截侧键原有功能
    screenshotDir = home .. "/Library/Caches/CapsWriter",
    screenshotEnabled = true,   -- 录音开始时截取聚焦窗口，供远端校对术语
    mouseEnabled = false,  -- 鼠标侧键开关，默认关闭
                           -- true  = 按住侧键录音、松开停止
                           -- false = 不监听侧键，只保留键盘快捷键（见 shortcuts.lua），侧键恢复系统的前进/后退

    -- 客户端自动拉起
    -- 必须由 Hammerspoon 启动（而非 pm2 / 登录项），否则 macOS 不给麦克风权限，录音会全程静音
    autoStart     = true,
    clientPython  = home .. "/miniconda3/bin/python",
    clientScript  = capsWriterDir .. "/core_client.py",
    clientWorkDir = capsWriterDir,
    clientLog     = "logs/client_stdout.log",  -- 相对 clientWorkDir
    startTimeout  = 45,                        -- 等待客户端就绪的最长秒数

    -- 远程服务端（跑在另一台机器上，通过 pm2 管理）
    -- 检测到远程端口不可达时自动唤起，无需手动操作
    remoteEnabled = true,
    remoteProbeHost = "",                      -- 留空时使用客户端 PONG 返回的地址
    remoteHost    = "rmsh",                    -- ~/.ssh/config 里的主机名
    remoteService = "capswriter-server",       -- 远程 pm2 进程名
    remoteWorkDir = "/home/yangqian/Downloads/CapsWriter-Offline",
    remotePort    = 6016,                      -- 远程服务端口
    remoteTimeout = 120,                       -- 等待远程端口就绪的最长秒数
}

-- 外置盘自动同步。用卷 UUID 识别，不依赖卷名和挂载路径。
-- 普通目录用 rsync，targets 可追加多块盘，各自增量复制，不删除目标多余文件。
-- 听写专用任务支持 rsync 或 move。move 仅允许一个目标，校验成功才释放旧媒体。
local colorful = "EA2F1AAA-9434-4296-BBB7-CEA8B3B9F80D"
ExternalSyncConfig = {
    enabled = true,
    intervalSeconds = 3600,  -- 接入、加载配置时执行，持续连接时每小时再检查
    jobs = {
        {
            name = "听写归档", kind = "capswriter", mode = "move", keepHours = 24,
            targets = { { uuid = colorful, folder = "CapsWriter/Recordings" } },
        },
        {
            name = "课程资料", source = home .. "/xmu_lnt", mode = "rsync",
            targets = {
                { uuid = colorful, folder = "xmu_lnt" },
                -- { uuid = "另一块盘的卷 UUID", folder = "备份/xmu_lnt" },
            },
        },
    },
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
    left = 10,       -- 左侧边距（距离屏幕左边缘）
    right = 10,      -- 右侧边距（距离屏幕右边缘）
    top = 0,         -- 顶部边距（距离屏幕上边缘）
    bottom = 0,      -- 底部边距（距离屏幕下边缘）
    inner = 40,      -- 中间边距（窗口之间的空隙）
}

-- 下列三张表只填增量，按字段累加到默认边距。应用名不区分大小写。
appMargins = {
    ["Google Chrome"] = { right = 100 },             -- 右侧共 110
    ["NetNewsWire"] = { left = -10, right = 50 },    -- 左侧贴边，右侧共 60
}

-- ⌃⌥⌘ I 查看屏幕名称和 ID。同一层先匹配精确名称，再匹配 ID，最后忽略名称大小写。
displayMargins = {
    -- ["Mi Monitor"] = { bottom = 160 },
    -- ["screen_69731840"] = { left = 5, right = 5, inner = 5 },
}

appDisplayMargins = {
    -- ["Google Chrome"] = {
    --     ["Mi Monitor"] = { right = -50 },  -- 右侧共 10 + 100 - 50 = 60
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
    hoverDelay = 0,     -- 进入槽位到滑出的秒数
    autoReopen = true,  -- 允许自动重开已关闭的应用或微信主窗口
    appRules = {
        -- ["WeChat"] = {hoverDelay=0.18, hideDelay=0.3, autoReopen=false},
    },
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
    mode = "single",    -- single 集中在当前屏（开发工具跟随鼠标），multi 均分到各屏，perScreen 各屏独立
    layout = "auto",    -- auto 自适应，row 保留原来的一排，grid 保留固定单元格网格
    repeatSeconds = 2,  -- 自适应布局下连按 T / A 切换排法，0 关闭
    targetAspect = 1.6, -- 网格单元格的理想宽高比
    minWindowWidth = 600, -- 自适应布局选列时的参考宽度，旧版 row / grid 下允许重叠以保宽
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
    command = downloads .. "unified_export/rollcall/rollcall_checkin.sh",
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
    -- nil 使用控制面板的白名单设置（初始不限制）。{} 只复制，指定表时由此处管理。
    pasteAllowlist = nil, -- 例如 {["com.apple.Safari"]=true}，按精确 bundle ID 匹配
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
-- 应用窗口自动关闭配置（见 lib/window_auto_close.lua）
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
