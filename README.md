# Rectangle 风格 Hammerspoon 窗口管理器

一个功能丰富的 macOS 窗口管理配置，基于 Hammerspoon 实现，灵感来源于 Rectangle Pro。

## Linux / GNOME 迁移

本项目已在 Ubuntu 26.04 / GNOME 50.1 / Wayland 下迁移了核心窗口管理功能，以 GNOME Shell 扩展形式提供。

### 已迁移功能

- 左/右半屏循环（1/2 → 2/3 → 5/6）
- 上半屏、最大化（带边距）、居中、还原
- 四角 1/4 定位
- 左/右 1/3
- 窗口宽度增大/缩小
- 最大化高度、跨显示器移动
- 窗口微调移动（Super + Alt + 方向键）
- 与上一个焦点窗口交换位置
- 应用/显示器特定边距配置

### 未迁移功能

- Edge Dock
- 窗口平铺
- 显示器布局记忆
- 自动停靠
- CapsWriter
- Shottr 截图

### 安装 GNOME 扩展

扩展源码在 `gnome-shell-extension/rectangle-window-manager@yangqian/`。

```bash
# 安装到 GNOME 扩展目录
cp -r gnome-shell-extension/rectangle-window-manager@yangqian \
    ~/.local/share/gnome-shell/extensions/

# 注销并重新登录 GNOME 后启用扩展
gnome-extensions enable rectangle-window-manager@yangqian
```

注意：
- 扩展会自动禁用冲突的系统工作区切换快捷键（`Ctrl+Alt+方向键`），卸载时恢复。
- 如需修改边距或快捷键，编辑扩展目录下的 `config.js` 或使用 `gsettings` / `dconf-editor`。

---

## macOS 安装

1. 安装 [Hammerspoon](https://www.hammerspoon.org/)
2. 将 `hammerspoon/` 下的 `init.lua`、`lib/` 和 `bin/` 一起放到 `~/.hammerspoon/`
3. 重新加载 Hammerspoon 配置

## 快捷键

主修饰键为 `Ctrl + Option` (⌃⌥)。按住 `⌃⌥ /` 查看已启用的快捷键。
在 `hammerspoon/lib/shortcuts.lua` 中修改按键映射，重载时会检测冲突，帮助面板也会同步更新。

### 基础窗口管理

| 快捷键 | 功能 |
|--------|------|
| `⌃⌥ ←` | 左半屏 (循环: 1/2 → 2/3 → 5/6) |
| `⌃⌥ →` | 右半屏 (循环: 1/2 → 2/3 → 5/6) |
| `⌃⌥ ↑` | 上半屏 |
| `⌃⌥ ↵` | 最大化 (带边距) |
| `⌃⌥ ⌫` | 还原窗口 |
| `⌃⌥ C` | 窗口居中 |
| `⌃⌥ L` | 几乎最大化 (留边距) |
| `⌃⌥ ;` | 靠最左 (保持大小) |
| `⌃⌥ '` | 靠最右 (保持大小) |
| `⌃⌥ ,` | 左 1/3 |
| `⌃⌥ .` | 右 1/3 |

### 四角定位

| 快捷键 | 功能 |
|--------|------|
| `⌃⌥ U` | 左上 1/4 |
| `⌃⌥ I` | 右上 1/4 |
| `⌃⌥ 0` | 左下 1/4 |
| `⌃⌥⇧ 2` | 右下 1/4 |

### 窗口大小调整

| 快捷键 | 功能 |
|--------|------|
| `⌃⌥ =` | 增大窗口 |
| `⌃⌥ -` | 缩小窗口 |

### 显示器切换

| 快捷键 | 功能 |
|--------|------|
| `⌃⌥⇧ ←` | 移到左侧显示器 |
| `⌃⌥⇧ →` | 移到右侧显示器 |
| `⌃⌥⇧ ↑` | 最大化高度 |
| `⌃⌥⇧ F` | 当前窗口布局属性设为「自由」（再按一次恢复自动识别） |

### 窗口布局属性（屏幕变化后自动重排）

每个窗口都会自动记录一个**布局属性**：最大化 / 居中 / 左半屏 1/2 / 左 1/3 / 四角 1/4 / 全高 / 自由。

插拔外接显示器、切换分辨率或跨屏移动后，窗口会按自己的属性在新屏幕上重新计算，
不会再沿用上一个屏幕的像素尺寸（半屏窗口到新屏幕上仍然是半屏）。

- **属性来源**：每次用快捷键摆放窗口、或手动拖动/缩放窗口后自动识别，窗口的当前形态就是它的属性
- **属性是权威**：按属性摆完会回读校验，几何对不上属性就再补写一次；
  换屏后系统把窗口原样搬到新屏、尺寸还是旧屏像素值的「残留几何」不会被当成属性，
  也不会被记成新属性（否则会固化成错的属性，此后每次换屏都按错比例算）
- **自由**：识别不出固定布局的窗口记为「自由」，按屏幕比例适配（原来占屏宽 50%，到新屏幕仍是 50%）
- **固定自由**：`⌃⌥⇧ F` 把窗口明确钉成「自由」，不再吸附固定布局；再按一次恢复自动识别
- **Edge Dock**：属性在**停靠瞬间**按「停靠前的真实位置」记录，并随 Dock 状态一起落盘；
  显示器变化后按属性重算槽位的恢复目标，从 Dock 恢复（`⌃⌥⌘ 1~7`）时按属性落到新屏幕，
  不再回到上一个屏幕的像素坐标
- **尺寸按分栏重放，不按像素比例**：窗口宽度能认出是某个分栏宽度（1/3、1/2、2/3、5/6）时，
  属性里记的是「分栏宽度」而不是屏幕像素比例 —— 换到别的分辨率的屏幕上仍然是正好三分之一宽
  （例如内置屏 1920 上三分之一 = 606.67，2560 宽的屏上三分之一 = 686.67），
  不会变成一个和分栏无关的比例值。位置记的是相对屏幕的 relX
- 全高（高度占满可用高度）的窗口记为「全高」；宽度是分栏宽度时记为「全高（宽 1/3）」这种形式
- 最小化窗口不参与

实现见 `lib/window_profile.lua`（属性记录与屏幕变化重排）和 `lib/window_actions.lua`（布局计算 `detectLayoutMode` / `applyLayoutMode`）。

### Edge Dock（边缘窗口坞）

屏幕右侧默认显示 7 个小条，用于快速暂存和查看窗口。

| 快捷键 | 功能 |
|--------|------|
| `⌃⌥ 1~7` | 停靠当前窗口到对应槽位 |
| `⌃⌥⌘ 1~7` | 从对应槽位恢复窗口 |

槽位范围由 `EdgeDockConfig.maxSlots` 决定。无停靠窗口、锁屏和休眠时暂停定期校验。

**Edge Dock 交互：**
- 鼠标靠近小条 → 窗口滑出显示
- 鼠标离开窗口 → 立即自动收回
- 同时只能显示一个窗口（单选模式）

### 窗口平铺

先点一下希望放在主位置的窗口，再按 `⌃⌥⌘ T` 平铺当前应用，或按 `⌃⌥⌘ A` 平铺所有应用。**两秒内再按一次同一组合键**可在两种排法之间切换。换焦点、增减窗口或超过两秒后，下次从默认排法开始。

| 每屏窗口数 | 默认排法 | 连按一次 |
| --- | --- | --- |
| 2 | 对半分 | 当前窗口占 60% |
| 3 | 当前窗口在左，另外两个在右侧上下排列 | 三列等宽 |
| 4 | 横屏四等分 | 当前窗口在左，其他窗口在右侧分组 |
| 5 个及以上 | 按屏幕比例分行，每行铺满 | 当前窗口在左，其他窗口在右侧分组 |

竖屏会将主窗放在上方，两窗或三窗等分时改为上下排列。以 2560 × 1415 的横屏为例，五个窗口会排成上二下三。自适应布局默认不主动重叠，应用自身的最小尺寸可能限制实际效果。

| 快捷键 | 功能 |
|--------|------|
| `⌃⌥⌘ T` | 平铺当前应用，再按切换布局 |
| `⌃⌥⌘ A` | 平铺所有应用，再按切换布局 |
| `⌃⌥⌘ O` | 撤销当前应用或全局平铺，优先撤销较新的一次 |
| `⌃⌥⌘ V` | 平铺 Code 和 Ghostty，再按一次恢复 |
| `⌃⌥⌘ M` | 切换单屏、多屏均分和各屏独立模式 |
| `⌃⌥⌘ F` | 将最近聚焦的两个窗口拼接全屏，再按一次对调 |
| `⌃⌥⌘ ;` | 设置平铺间距，正数留空，负数重叠 |

切换多次排法后，一次撤销即可恢复首次平铺前的位置。新增窗口会回到首次参与平铺时的位置。隐藏、最小化、全屏、已停靠到 Edge Dock 的窗口不参与平铺或撤销。

在 `hammerspoon/lib/config.lua` 的 `TilingConfig` 中可调整默认值。

```lua
TilingConfig = {
    spacing = 0,          -- 自适应布局的窗口间距，正数同时用作外边距
    mode = "single",      -- 单屏集中、跨屏均分或各屏独立
    layout = "auto",      -- 自适应布局
    repeatSeconds = 2,    -- 连按切换的时间窗口，设为 0 可关闭
    targetAspect = 1.6,   -- 网格的理想宽高比
    minWindowWidth = 600, -- 自适应布局选择列数时的参考宽度
}
```

将 `layout` 设为 `"row"` 可恢复原来的一排，设为 `"grid"` 可使用固定单元格、末行居中的网格。这两种布局在宽度不足时允许自动重叠，设 `minWindowWidth = 0` 可关闭自动重叠。

- `"single"` 将窗口集中到当前焦点所在屏幕（默认），Code 和 Ghostty 专用快捷键跟随鼠标。
- `"multi"` 将窗口均匀分配到所有显示器，例如 4 个窗口在 3 块屏幕上按 2、1、1 分配。
- `"perScreen"` 保持窗口所属屏幕，每块屏幕分别排布。

### 工作区与显示器布局

| 快捷键 | 功能 |
|--------|------|
| `⌃⌥⌘ S` / `⌃⌥⌘ R` | 按名称保存 / 恢复工作区布局 |
| `⌃⌥⇧ D` / `⌃⌥ D` | 保存 / 恢复当前显示器组合的布局 |
| `⌃⌥⌘ I` | 查看屏幕信息和当前窗口边距 |

- **工作区布局**保存在 `layout_<名称>.json`，适合在不同分辨率下按比例恢复位置和大小。仅匹配同一应用中标题一致的窗口，重名时优先使用窗口 ID。
- **显示器布局**保存在 `DisplayLayoutConfig.stateFile`（默认 `display_layouts.json`），适合同一组屏幕上的固定位置。恢复时按应用匹配，依次使用窗口 ID、标题和剩余窗口。全高窗口跟随可用屏幕高度。
- 两种布局都跳过 Edge Dock 中的窗口。每个窗口最多恢复一次，不会自动打开已关闭的窗口。插拔显示器时仍由「窗口布局属性」自动重排。

### 输入与剪贴板

| 快捷键 | 功能 |
|--------|------|
| `⇧ →` | 按住录音，松开停止。CapsWriter 开始录音时截取聚焦窗口，供远端校对术语。将 `CapsWriterConfig.screenshotEnabled` 设为 `false` 可关闭截图 |
| `⌃⌥⌘ P` | 逐张粘贴剪贴板中的图片，再按取消 |
| `⇧⌘ 3` | 截图识别为 Markdown |
| `⌃ L` | 锁定或解锁键盘 |

通知监听只对 `NotificationWatchConfig.appNames` 内的应用执行签到脚本，默认仅 QQ。
验证码仍会复制到剪贴板并显示短暂提示。仅在能确认焦点处于可编辑控件，且应用、窗口、控件及剪贴板均未改变时自动粘贴。
在 `lib/config.lua` 将 `VerificationCodeConfig.autoPaste` 设为 `false` 可只复制。

### 触控板与鼠标手势

BetterTouchTool（BTT）运行时，Hammerspoon 暂停下表中的手势，退出 BTT 后自动接管。只关闭 BTT 设置窗口不会触发接管。开关和阈值在 `hammerspoon/lib/config.lua` 的 `GestureConfig`。

| 操作 | 发送的按键 |
|------|----------|
| 触控板三指按下并松开 | ⌘W |
| 按住右键向左划，再向右折返一段 | ⌘W |
| 按住右键画 V（先下后上） | ⌘ + 左键点击松开处 |
| 按住右键先上后下 | ⌘Tab |
| 按住右键画 D | ⌃⇧D |
| 按住右键画 Z | ⇧⌘F |

在触控板上用两指按出咔哒感，保持按下再移动，蓝线会显示绘图轨迹。双指不按下时仍可正常滚动。绘图在松键时识别，最小跨度为 30 个屏幕点。单击右键仍会打开菜单，按住 Option 再按右键可绕过绘图。全局 Button 3 → 右方向键默认关闭，可设 `button3Right = true`。Button 4 仍由 CapsWriter 处理。

三指按压（`threeFingerPress`）默认开启。单指滑动后可直接补两指按下，无需先抬手。三根手指可以一直放在触控板上，每次按下再松开关闭一次，按住期间不会连续关闭。只有收到匹配的松键事件才会关闭。若所有手指先离开且系统已报告按钮松开，最多等待 35 毫秒接收松键事件。

默认过滤短于 35 毫秒的按压（`minPressSeconds`），两次三指关闭至少相隔 150 毫秒（`closeInterval`）。这两个配置的单位都是秒。上次关闭后 5 毫秒内开始的按压也按重复事件处理，即使它很久后才松开。过滤掉的事件不会延长间隔。拖移、滚动、按住修饰键或出现第四指都会取消识别。轻触关闭默认停用，如需恢复可将 `threeFingerTap` 设为 `true`。只有轻触要求三指在 100 毫秒内落下、250 毫秒内全部抬起。

## Edge Dock 使用说明

### 什么是 Edge Dock？

屏幕右侧默认显示 7 个小条。下图展示前 5 个槽位。

```
┌────────────────────────────┐
│                       [W]  │  ← 槽位1：微信 (白色=有窗口)
│                            │     (空隙)
│                       [ ]  │  ← 槽位2：空 (暗色=可用)
│                            │     (空隙)
│                       [S]  │  ← 槽位3：Slack
│                            │     (空隙)
│                       [ ]  │  ← 槽位4：空
│                            │     (空隙)
│                       [T]  │  ← 槽位5：Telegram
└────────────────────────────┘
```

### 停靠窗口

1. 激活要停靠的窗口
2. 按 `⌃⌥ 1-7` 选择槽位
3. 窗口会滑到屏幕右侧边缘藏起来

### 查看停靠的窗口

- 鼠标靠近对应小条 → 窗口滑出
- 可以操作窗口（回复消息等）
- 鼠标离开窗口 → 立即自动收回

### 恢复窗口

按 `⌃⌥⌘ 1-7` 把窗口从 Dock 恢复出来，回到原来的位置和大小。

显示器变化后，恢复时会按窗口的「布局属性」在新屏幕上重新计算（见上方「窗口布局属性」），
不会再沿用上一个屏幕的尺寸和坐标。

### 适用场景

- **即时通讯**：微信、Slack、Telegram 等需要快速查看但不需要一直显示的窗口
- **参考文档**：查阅资料时把浏览器页面临存
- **音乐播放**：Spotify、网易云音乐等

## 配置中心

日常修改集中在两个文件。

| 文件 | 可以调整的内容 |
| --- | --- |
| `hammerspoon/lib/config.lua` | 窗口边距、鼠标吸附、平铺、Edge Dock、CapsWriter、通知、键盘锁和自动关闭 |
| `hammerspoon/lib/shortcuts.lua` | 快捷键组合、帮助面板的分组和说明 |

本机脚本路径以当前用户的主目录为起点，布局和停靠状态保存在 Hammerspoon 的配置目录。CapsWriter 的远程主机和工作目录在 `CapsWriterConfig` 中单独指定。

### 按功能查找模块

下表中的文件都在 `hammerspoon/lib/` 下。编辑后可在 Hammerspoon 控制台运行 `ReloadChecked()` 预检并重载。

| 功能 | 文件 |
| --- | --- |
| 快捷键定义与帮助面板 | `shortcuts.lua` 定义按键，`shortcut_help.lua` 绘制面板 |
| 触控板和鼠标输入 | `input_gestures.lua` 对接系统事件和 BTT，`touch_contacts.lua` 跟踪触点，`trackpad_gestures.lua` 判断轻触 |
| 按压与绘图 | `gesture_session.lua` 管理一次按压，`gesture_drawing.lua` 收集轨迹，`gesture_recognizer.lua` 匹配形状，`gesture_actions.lua` 发送按键、回放点击和绘制蓝线 |
| 屏幕提示与日志 | `feedback.lua` 格式化内容，`alert.lua` 控制弹窗样式和位置 |
| 窗口位置与大小 | `window_geometry.lua` 计算边距、设置和还原位置，`window_actions.lua` 处理分屏、移动和交换 |
| 窗口选择与自动关闭 | `window_focus.lua` 选择前台窗口，`window_auto_close.lua` 关闭闲置窗口 |
| 多窗口排列 | `window_tiling.lua` 管理平铺和撤销，`tile_layout.lua` 计算自适应布局，`window_split.lua` 将两个窗口左右并排 |
| 布局保存与恢复 | `workspace_layout.lua` 按工作区名称保存，`display_layout.lua` 按显示器组合保存，两者共用 `layout_snapshot.lua` |
| 贴边与停靠 | `mouse_snap.lua` 处理拖动吸附，`edge_dock.lua` 管理槽位，`edge_dock_automation.lua` 处理自动停靠 |
| 截图与粘贴 | `screenshot_ocr.lua` 识别截图，`ordered_image_paste.lua` 按顺序粘贴图片 |
| 设备自动化 | `bluetooth_auto_on.lua` 按网络开启蓝牙，`iloud_reconnect.lua` 重连音箱，`gamepad_launcher.lua` 启动手柄服务 |
| 电池限充 | `battery_control.lua` 管理菜单和供电事件，`battery_policy.lua` 计算充电区间，`bin/charge-limit.c` 操作固件 |

原有的 `OcrShotRun()`、`OrderedPasteRun()`、`OrderedPasteCancel()` 和手柄录音接口仍可使用。配置加载后，旧模块名和新模块名共用同一份 `require` 缓存。

## 边距配置

在 `lib/config.lua` 的 `margin` 中设置默认边距。其余三张表只写需要调整的字段，正数增加边距，负数减小边距。每个字段的最终值等于**默认值 + 显示器增量 + 应用增量 + 应用与显示器组合增量**。

```lua
margin = {
    left = 10, right = 10, top = 0, bottom = 0,
    inner = 40,  -- 分屏窗口之间的间距
}

appMargins = {
    ["Google Chrome"] = { right = 100 },
    ["NetNewsWire"] = { left = -10, right = 50 },
}

-- 以下是可选示例。默认没有为特定屏幕增加边距。
displayMargins = {
    ["Mi Monitor"] = { bottom = 160 },
    ["screen_69731840"] = { left = 5, right = 5, inner = 5 },
}

appDisplayMargins = {
    ["Google Chrome"] = {
        ["Mi Monitor"] = { right = -50 },
    },
}
```

按上面的示例，Chrome 在 Mi Monitor 上的右边距为 `10 + 100 - 50 = 60`，底边距为 `160`。在没有单独设置的屏幕上，Chrome 的右边距为 `110`，底边距为 `0`。

应用名匹配时忽略大小写。按 `⌃⌥⌘ I` 查看屏幕名称、ID 和当前窗口的实际边距。同一张表中，屏幕先按名称精确匹配，再匹配 `screen_<ID>`，最后尝试忽略名称大小写。每层只使用第一条匹配的规则。

## Edge Dock 配置

在 `config.lua` 中调整 Edge Dock 外观和行为：

```lua
EdgeDockConfig = {
    maxSlots = 7,       -- 最大槽位数（1-9）
    barWidth = 4,       -- 小条宽度
    topMargin = 6,      -- 顶部边距
    bottomMargin = 6,   -- 底部边距
    barGap = 10,        -- 小条间距
    hideDelay = 0,      -- 自动收起延迟（秒）
    saveWindowSize = false, -- 解除停靠时保留当前大小
    
    -- 鼠标触发范围
    triggerRange = {
        leftExtend = 7,
        rightExtend = 5,
        topExtend = 5,
        bottomExtend = 5,
    },
    
    -- 颜色配置
    colors = { dark = {...}, light = {...} },
    
    -- 应用图标颜色
    knownAppColors = {
        ["WeChat"] = { dark = {...}, light = {...} },
        ["Chrome"] = { dark = {...}, light = {...} },
    }
}
```

```lua
knownAppColors = {
    ["WeChat"] = {
        dark = {red = 0.35, green = 0.55, blue = 0.40},  -- 深色模式：去饱和微信绿
        light = {red = 0.20, green = 0.65, blue = 0.30}, -- 浅色模式：更鲜艳的微信绿
    },
    ["Safari"] = {
        dark = {red = 0.15, green = 0.55, blue = 0.95},  -- 深色模式：Safari蓝
        light = {red = 0.10, green = 0.50, blue = 0.95}, -- 浅色模式：稍深的Safari蓝
    },
    -- ... 其他应用
}
```

如果某个模式未定义，会自动回退到另一个模式的颜色。

### 自动停靠配置

设置特定应用打开时自动停靠到指定槽位：

```lua
AutoDockConfig = {
    ["Music"] = 5,    -- Apple Music 打开时自动停靠到槽位 5
    ["WeChat"] = 1,   -- 微信打开时自动停靠到槽位 1
    -- ["Safari"] = 2,  -- 可选示例
}
```

## 高级功能

### 恢复被藏的窗口

如果 Hammerspoon 崩溃或配置重载，可能有些窗口被藏在屏幕边缘。配置会在启动时自动检测并恢复这些窗口。

### 屏幕变化适配

连接/断开外接显示器、切换分辨率时：

- Edge Dock 会自动重新定位
- 窗口会按各自的「布局属性」自动重排（见上方「窗口布局属性」）

## 故障排除

**Q: 鼠标卡死了/窗口乱跳？**
A: 重新加载 Hammerspoon 配置，或重启 Hammerspoon。

**Q: 窗口找不到了？**
A: 重新加载配置，会自动恢复被藏在边缘的窗口。

**Q: 小条不显示？**
A: 确保 Hammerspoon 有屏幕录制权限（系统设置 → 隐私与安全 → 屏幕录制）。

## 致谢

- [Rectangle](https://rectangleapp.com/) - 灵感来源
- [Hammerspoon](https://www.hammerspoon.org/) - 强大的 macOS 自动化工具

## Hammerspoon 外置盘同步

`hammerspoon/lib/config.lua` 的 `ExternalSyncConfig.jobs` 配置每个源目录。载入配置、卷挂载或改名后三秒检查，持续连接时默认每小时运行。只匹配已挂载、可写的外置卷。用 `diskutil info "/Volumes/卷名"` 查询 Volume UUID。换名后仍能匹配，同名的其他盘不会触发。

普通文件夹用 `mode = "rsync"`，一个源可以在 `targets` 中列出多块盘。每个目标使用独立、专用的卷内相对路径，接入哪块就复制到哪块。示例中的 UUID 需要替换。

```lua
{
    name = "课程资料", source = home .. "/xmu_lnt", mode = "rsync",
    targets = {
        { uuid = "第一块盘的卷 UUID", folder = "xmu_lnt" },
        { uuid = "第二块盘的卷 UUID", folder = "备份/xmu_lnt" },
    },
}
```

- 通过配置的 Python 和 `/opt/homebrew/bin/rsync` 做单向校验复制，不删除目标多余文件。更新前将被替换的版本放入卷根目录的 `.sync-history/目标目录/时间与随机编号/`。保留符号链接，链接指向的其他目录不会被复制。课程媒体库需另行备份。
- `kind = "capswriter"` 使用听写项目内的 `archive_recordings.py`，需启用本机长期保存。可用 `rsync` 仅复制，或用单目标 `move` 先校验再释放满 `keepHours` 的录音和截图。点击历史仍能查看保留的文字。
- 修改配置后重载，或在 Hammerspoon 控制台执行 `require("external_sync").run()`。用 `hs.inspect(require("external_sync").last)` 查看本次加载后各个目标的最近结果。传输期间请勿拔盘。历史版本不会自动删除，需留意剩余空间。

## 电池限充

点击 macOS 菜单栏的**电池图标**。图标内的数字表示充电上限，悬停可查看恢复阈值、上限和充电状态。菜单内可查看实际电量、电流、温度、循环次数和满充容量。固件与系统显示的电量可能相差几个百分点，系统充电标志也可能延迟约一分钟更新。

接电时更改限充区间后，菜单每秒读取一次电流，持续最多 75 秒。若连续 3 次读数均不大于零，但系统仍显示充电中，菜单会注明「已停充（按电流判断）」。手动将上限降到当前显示电量或更低时，还会短暂提示停充。快速采样只读取状态，硬件实际充停时机由固件决定。

- **常规限充** 提供预设及自定义区间。输入 `75-80` 表示下限 75%、上限 80%，固件决定实际充停时机。首次运行沿用已有区间。菜单选择保存在 Hammerspoon 的 `chargeLimit.v1` 设置中。
- **临时充到 100%** 设置 99%～100%，检测到拔电、手动结束或经过 6 小时后恢复其他策略。
- **每日充满时段** 在设定时间内允许充满，例如 `22:30-07:00`。仅在接电时生效，结束后恢复其他策略，不能保证某个时刻一定满电。
- **合盖外接限充** 在合盖且使用外接显示器时切换到单独的区间。再次点击可取消。
- **高温限充** 在电池温度达到 38 °C 时把上限收紧至触发时的原始电量或更低的既有上限，降到 35 °C 后恢复。仅在能读取传感器且原始电量至少为 40% 时触发。这项功能不会强制断开电源。
- **关闭限充，交还系统** 禁用固件限充，停止自动写入。再次启用后恢复之前的常规区间。

自动调节按高温、临时充满、每日时段、合盖外接、常规限充的顺序选择策略。后四项中选出当前区间后，高温策略可以进一步收紧上限。默认仅使用常规限充。供电和显示器变化、唤醒时重新检查，每 30 秒补查一次。Hammerspoon 退出或电脑睡眠期间不能切换策略，已有固件设置可能持续生效。检测到 AlDente 运行时暂停写入，请避免同时使用多个限充软件。

### 安装和撤销

仅适用于能读写 `bfD0`、`bfE0`、`bfF0` 的 Apple Silicon 固件。已在 M4、macOS 15.8.2 上验证。私有接口可能随固件升级改变。首次编译需要 Xcode 命令行工具。在 `hammerspoon` 目录执行 `make bin/charge-limit` 可重新编译，`bin/charge-limit status` 依次输出下限、上限、模式（2 开、0 关）、摄氏温度及电流（mA）。

手动模式下，改动需要逐次系统授权。选择 **启用自动调节（一次授权）** 或运行 `bin/charge-access install` 安装 root 所有的 `/Library/PrivilegedHelperTools/local.hammerspoon.charge-limit`，并为当前 UID 写入 `/private/etc/sudoers.d/hs-charge-limit-<UID>`。该账户下的进程可免密调用这个工具的 `set LOW HIGH`（39 ≤ LOW < HIGH ≤ 100）和 `off`。工具拒绝其他写入参数，校验每次写入，失败时尝试恢复。更新 C 工具后需重新安装才能替换已授权的副本。

要停用，请先在菜单选择 **关闭限充，交还系统**，再选择 **移除自动授权** 或运行 `bin/charge-access remove`。仅移除授权不会清除固件设置。若要隐藏菜单，将 `lib/config.lua` 的 `BatteryConfig.enabled` 设为 `false` 后重载。

## Hammerspoon 检查与测试

在 Hammerspoon 控制台执行 `ReloadChecked()` 可用当前 Lua 版本预检并重载配置。检测出语法错误时保留当前配置。

在仓库根目录运行以下命令，需要 Make 和 Lua 5.4（含 `luac`）。检查会逐个解析 Lua 文件，并在独立进程中运行各组测试。窗口、通知、剪贴板和设备均使用模拟对象，文件读写测试只操作临时文件。

```sh
make -C hammerspoon check
```

在 `hammerspoon/` 目录下可用 `make syntax` 单独检查语法，或用 `lua tests/window_tiling.lua` 运行一组测试。
