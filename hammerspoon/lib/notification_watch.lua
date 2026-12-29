-- ============================================
-- 通知监听：通知内容命中关键词时自动执行命令（签到）
--           并自动复制 / 粘贴「信息」通知里的验证码
-- ============================================
-- 原理：macOS 的通知横幅在「通知中心」(com.apple.notificationcenterui) 进程的
--       AX 树里是 subrole = AXNotificationCenterBanner 的元素，其 AXDescription
--       形如「应用名, 标题, 副标题, 正文」。
--       AXObserver 是系统事件驱动的：有通知 UI 变化才回调，没有通知时零唤醒、
--       零 CPU，所以这里不做轮询。兜底只有两处：
--         · 通知中心进程重启时重建观察者（hs.application.watcher 事件驱动）
--         · 可选的低频健康检查（默认 5 分钟，只查一个本地标志，不遍历 AX 树）
--       已处理的通知 id 会落到 notification_watch_state.json，
--       这样重载配置时不会把通知中心里已有的旧通知再触发一遍。
-- 配置见 config.lua 的 NotificationWatchConfig

local Feedback = require("feedback")
local log = Feedback.logger("NotificationWatch")

local StateFile = require("state_file")
local NC_BUNDLE_ID = "com.apple.notificationcenterui"
local NC_APP_NAME = "Notification Center"

-- 通知元素的 subrole（提醒样式的通知可能是 alert，统一按包含匹配）
local BANNER_SUBROLE = "AXNotificationCenterBanner"

-- 注册到应用元素上的通知类型
local WATCH_NOTIFICATIONS = {
    "AXLayoutChanged",
    "AXCreated",
    "AXWindowCreated",
    "AXValueChanged",
    "AXTitleChanged",
}

-- 已处理通知 id 的持久化文件与最大保留条数
local STATE_FILE = (CONFIG_PATH or (os.getenv("HOME") or "") .. "/.hammerspoon/") .. "notification_watch_state.json"
local MAX_PERSISTED = 200

-- 重载配置时先停掉上一次的监听，避免重复触发
if _G.NotificationWatch and _G.NotificationWatch.stop then
    pcall(_G.NotificationWatch.stop)
end

local M = {}
_G.NotificationWatch = M

local observer = nil         -- hs.axuielement.observer
local ncApp = nil            -- 通知中心应用对象
local healthTimer = nil      -- 低频健康检查定时器（可选）
local appWatcher = nil       -- 通知中心进程重启监听
local restartTimer = nil -- 是否有待执行的重建
local scanTimer = nil        -- 同一批创建事件只补扫一次
local seen = {}              -- 通知标识 -> true（已处理过）
local seenOrder = {}         -- 通知标识，按处理顺序（用于持久化和淘汰）
local stateDirty = false
local saveTimer = nil
local lastTriggerAt = 0
local runningTask = nil      -- 正在执行的 hs.task
local async = AutoPolicy.async
local pasteTimer = nil       -- 待执行的自动粘贴定时器

local function cfg()
    return NotificationWatchConfig or {}
end

-- 读取 AX 属性，元素已销毁时返回 nil
local function readAttribute(el, name)
    return el:attributeValue(name)
end

local function attr(el, name)
    if not el then return nil end
    local ok, v = pcall(readAttribute, el, name)
    if ok then return v end
    return nil
end

-- 是否为通知元素（subrole 在不同系统版本上略有差异，按包含匹配）
local function isBanner(el)
    local sub = attr(el, "AXSubrole")
    if type(sub) ~= "string" then return false end
    return sub == BANNER_SUBROLE or sub:find("NotificationCenter", 1, true) ~= nil
end

-- 收集当前通知中心里的所有通知元素
local function collectBanners()
    local result = {}
    if not ncApp then
        -- 首次调用（如启动时的 seedSeen）可能还没拿到应用对象
        local apps = hs.application.applicationsForBundleID(NC_BUNDLE_ID)
        ncApp = apps and apps[1] or nil
    end
    if not ncApp or not ncApp:isRunning() then return result end

    local okApp, appEl = pcall(hs.axuielement.applicationElement, ncApp)
    if not okApp or not appEl then return result end

    local function walk(el, depth)
        if not el or depth > 8 then return end
        if isBanner(el) then
            table.insert(result, el)
            return
        end
        for _, child in ipairs(attr(el, "AXChildren") or {}) do
            walk(child, depth + 1)
        end
    end

    for _, win in ipairs(attr(appEl, "AXWindows") or {}) do
        walk(win, 0)
    end
    return result
end

-- 通知的可读文本：AXDescription（应用名, 标题, 副标题, 正文），再用标题/正文补齐
local TEXT_FIELDS = {"AXTitle", "AXValue"}
local function bannerText(el, desc)
    local parts = {}
    if type(desc) == "string" and desc ~= "" then parts[1] = desc end
    for _, name in ipairs(TEXT_FIELDS) do
        local v = attr(el, name)
        if type(v) == "string" and v ~= "" then
            table.insert(parts, v)
        end
    end
    return table.concat(parts, " ")
end

-- 极少见的情况下通知没有 AXIdentifier，用文本的哈希当标识（不落明文）
local function textKey(text)
    local ok, digest = pcall(function() return hs.hash.md5(text) end)
    if ok and digest then return "hash:" .. digest end
    return nil
end

local function bannerKey(el)
    local id = attr(el, "AXIdentifier")
    if type(id) == "string" and id ~= "" then return id end
    local desc = attr(el, "AXDescription")
    local text = bannerText(el, desc)
    if text == "" then return nil end
    return textKey(text), desc, text
end

-- 返回命中的关键词，未命中返回 nil
local function hitKeyword(text)
    if not text or text == "" then return nil end
    for _, kw in ipairs(cfg().keywords or {}) do
        if kw ~= "" and text:find(kw, 1, true) then return kw end
    end
    return nil
end

-- ============================================
-- 信息验证码自动复制 / 粘贴
-- ============================================
-- 只处理「信息」应用的通知：识别到验证码后把验证码本身写进剪贴板，
-- 默认再直接按一次 Cmd+V 粘贴到前台应用，最后用 lib/alert.lua 的统一样式弹提示。

local CODE_KEYWORDS = {
    "验证码", "校验码", "验证代码", "动态码", "动态密码", "确认码", "安全码",
    "verification code", "passcode", "one-time code", "security code", "otp", "code",
}

-- 从关键词之后的文本里取验证码：优先连续 4~8 位数字，
-- 兼容「123 456」「1234 5678」这种分组写法；11 位手机号、年份等会被长度过滤掉
local function firstCode(tail)
    local a, b = tail:match("(%d%d%d%d)[ %-](%d%d%d%d)")
    if a then return a .. b end
    local c, d = tail:match("(%d%d%d)[ %-](%d%d%d)")
    if c then return c .. d end
    local e, f, g = tail:match("(%d%d)[ %-](%d%d)[ %-](%d%d)")
    if e then return e .. f .. g end
    for run in tail:gmatch("%d+") do
        if #run >= 4 and #run <= 8 then return run end
    end
    return nil
end

local function extractCode(text)
    if type(text) ~= "string" or text == "" then return nil end

    -- Google 常见的「G-123456」形式
    local google = text:match("[Gg]%s*%-%s*(%d%d%d%d%d%d)")
    if google then return "G-" .. google end

    local lower = text:lower()
    for _, kw in ipairs(CODE_KEYWORDS) do
        local start = 1
        while true do
            local _, e = lower:find(kw, start, true)
            if not e then break end
            local code = firstCode(text:sub(e + 1, e + 60))
            if code then return code end
            start = e + 1
        end
    end
    return nil
end

-- 通知横幅的 AXDescription 以「应用名, 标题, …」开头
local function isFromApp(desc, names)
    if type(desc) ~= "string" then return false end
    for _, name in ipairs(names or {}) do
        if name ~= "" and desc:sub(1, #name) == name then
            local rest = desc:sub(#name + 1)
            -- 分隔符按完整 UTF-8 字符比较，不能只取中文逗号的首字节。
            if rest == "" or rest:sub(1, 1) == "," or rest:sub(1, #"，") == "，"
                or rest:match("^%s+%-%s+") then
                return true
            end
        end
    end
    return false
end

-- 自动粘贴的可用性判断 ============================================

-- 能接收文字的控件角色
local EDITABLE_ROLES = {
    AXTextField = true,
    AXTextArea = true,
    AXComboBox = true,
    AXSearchField = true,
}

-- 这些前台应用不粘贴（系统界面发过去的按键不会进到输入框）
local SKIP_PASTE_BUNDLE_IDS = {
    [NC_BUNDLE_ID] = true,
    ["com.apple.loginwindow"] = true,
    ["org.hammerspoon.Hammerspoon"] = true, -- 控制面板也有可编辑的数值框
    ["com.apple.ScreenSaver.Engine"] = true,
}

-- nil 沿用原规则。显式配置时只接受以 bundle ID 为键、true 为值的表。
local function permitsPaste(allowlist, bundleID)
    if allowlist == nil then return true end
    if type(allowlist) ~= "table" or type(bundleID) ~= "string"
        or rawget(allowlist, bundleID) ~= true then return false end
    for id, allowed in next, allowlist do
        if type(id) ~= "string" or id == "" or allowed ~= true then return false end
    end
    return true
end

-- 校验前台进程、窗口、焦点控件。无法确认焦点时保留剪贴板，交给用户粘贴。
local function pasteTarget()
    -- 发出按键前也要读取最新配置，允许用户在等待期间撤销授权。
    local conf = VerificationCodeConfig
    if type(conf) ~= "table" or conf.enabled == false or conf.autoPaste == false then return end
    local app = hs.application.frontmostApplication()
    if not app then return end
    local bundleID = app:bundleID()
    if SKIP_PASTE_BUNDLE_IDS[bundleID] or not permitsPaste(conf.pasteAllowlist, bundleID) then return end
    local win = app:focusedWindow()
    local id = win and win:id()
    if not id or id <= 0 then return end
    local el = attr(hs.axuielement.systemWideElement(), "AXFocusedUIElement")
    if not el or el:pid() ~= app:pid() then return end
    if attr(el, "AXSubrole") == "AXSecureTextField" or attr(el, "AXEnabled") == false then return end
    if conf.pasteOnlyInTextFields ~= false and not EDITABLE_ROLES[attr(el, "AXRole")] then return end
    return {app = app, bundleID = bundleID, pid = app:pid(), window = id, field = el}
end

local function pasteAndNotify(code, conf)
    local ok, target = pcall(pasteTarget)
    local revision = ok and target and hs.pasteboard.changeCount()
    Feedback.show("✅", code, { channel = "verification-code", timeout = conf.alertTimeout or 3 })
    if not ok or not target then return end

    pasteTimer = async.after(conf.pasteDelay or 0.3, function()
        pasteTimer = nil
        local valid, current = pcall(pasteTarget)
        if not valid or not current or current.bundleID ~= target.bundleID
            or current.pid ~= target.pid or current.window ~= target.window
            or current.field ~= target.field or hs.pasteboard.changeCount() ~= revision
            or hs.pasteboard.getContents() ~= code then
            log("粘贴条件已变化，取消自动粘贴")
            return
        end
        local sent = pcall(hs.eventtap.keyStroke, {"cmd"}, "v", 0, target.app)
        log(sent and "已自动粘贴验证码" or "自动粘贴失败")
    end)
end

local lastCopiedCode = nil
local lastCopiedAt = 0

-- 返回 true 表示这条通知已按验证码处理（不再走签到关键词）
local function handleVerificationCode(conf, text)
    local code = extractCode(text)
    if not code then return false end

    local now = hs.timer.secondsSinceEpoch()
    if code == lastCopiedCode and now - lastCopiedAt < (conf.dedupeSeconds or 30) then
        return true
    end
    async.cancel(pasteTimer)
    pasteTimer = nil
    local ok, written = pcall(hs.pasteboard.setContents, code)
    if not ok or not written then
        log("复制验证码失败")
        return true
    end

    lastCopiedCode, lastCopiedAt = code, now
    log("已复制验证码")
    pasteAndNotify(code, conf)
    return true
end

-- ============================================
-- 已处理通知 id 的持久化
-- ============================================

local function saveState()
    local saved, err = StateFile.write(STATE_FILE, { seen = seenOrder })
    if saved then
        stateDirty = false
    else
        log("通知记录保存失败 %s", tostring(err))
    end
end

-- 写盘去抖：一批通知进来只写一次
local function scheduleSave()
    stateDirty = true
    if saveTimer then return end
    saveTimer = async.after(2, function()
        saveTimer = nil
        if stateDirty then
            pcall(saveState)
        end
    end)
end

local function markSeen(key)
    if not key or seen[key] then return false end
    seen[key] = true
    table.insert(seenOrder, key)
    while #seenOrder > MAX_PERSISTED do
        local oldest = table.remove(seenOrder, 1)
        if oldest then seen[oldest] = nil end
    end
    scheduleSave()
    return true
end

local function loadState()
    local data = StateFile.read(STATE_FILE)
    if not data or type(data.seen) ~= "table" then return end

    local restored = 0
    for _, key in ipairs(data.seen) do
        if type(key) == "string" and not seen[key] then
            seen[key] = true
            table.insert(seenOrder, key)
            restored = restored + 1
        end
    end
    if restored > 0 then
        log("已恢复 %d 条已处理通知记录", restored)
    end
end

-- 把当前通知中心里已有的通知标记为已处理（避免重载配置时补触发旧通知）
local function seedSeen()
    for _, el in ipairs(collectBanners()) do
        markSeen(bannerKey(el))
    end
    if stateDirty then
        pcall(saveState)
    end
end

-- 执行配置里的命令（异步，不阻塞 Hammerspoon）
local function runCommand(reason)
    local now = hs.timer.secondsSinceEpoch()
    local cooldown = cfg().cooldown or 60

    if runningTask then
        log("上一次任务仍在运行，跳过 %s", reason)
        return
    end
    if now - lastTriggerAt < cooldown then
        log("冷却中（还剩 %.0f 秒），跳过 %s", cooldown - (now - lastTriggerAt), reason)
        return
    end

    local command = cfg().command
    if not command or command == "" then
        log("未配置 command，跳过")
        return
    end

    lastTriggerAt = now
    log("触发命令 %s（%s）", command, reason)
    if cfg().notifyOnTrigger then
        notify("检测到签到通知", "正在执行 " .. (command:match("[^/]+$") or command))
    end

    -- Hammerspoon 继承的是 launchd 的最小环境，PATH 只有 /usr/bin:/bin:/usr/sbin:/sbin，
    -- 而签到链路要用 homebrew 的 sqlcipher 解密 QQ 库；缺了它 export_qq_chat.py 会直接
    -- 报「未找到 sqlcipher」退出，看起来就像「读不到 QQ 数据」。这里先补一段 PATH 再 exec，
    -- 其余环境（HOME 等）照旧继承，不做替换。
    local extraPath = cfg().extraPath
    if extraPath == nil then extraPath = "/opt/homebrew/bin:/usr/local/bin" end

    local shellCmd = command
    if extraPath ~= "" then
        shellCmd = string.format('export PATH="%s:$PATH"; exec %s', extraPath, command)
    end

    runningTask = true
    async.run("/bin/bash", {"-c", shellCmd}, function(code)
        runningTask = nil
        if code == 0 then
            log("命令执行完成")
        else
            log("命令执行失败 exit=%s", tostring(code))
            notify("签到脚本失败", "exit " .. tostring(code))
        end
    end)
end

-- 处理一条通知（按标识去重）
local function processBanner(el)
    local key, desc, text = bannerKey(el)
    if not key or not markSeen(key) then return end

    -- 先按来源筛选，再跨进程读取标题和正文。无标识时复用计算哈希所读的文本。
    if not text then desc = attr(el, "AXDescription") end
    local conf = VerificationCodeConfig or {}
    local checkCode = conf.enabled ~= false and isFromApp(desc, conf.appNames)
    local checkKeyword = isFromApp(desc, cfg().appNames)
    if not checkCode and not checkKeyword then return end

    text = text or bannerText(el, desc)
    if checkCode and handleVerificationCode(conf, text) then return end
    if not checkKeyword then return end
    local kw = hitKeyword(text)
    if kw then
        runCommand("命中「" .. kw .. "」")
    end
end

local function scan()
    for _, el in ipairs(collectBanners()) do
        processBanner(el)
    end
end

local function stopObserver()
    async.cancel(scanTimer)
    scanTimer = nil
    if observer then
        pcall(function() observer:stop() end)
        observer = nil
    end
end

-- 前向声明：scheduleRestart 与观察者回调都要用到
local startObserver

local function scheduleRestart(delay)
    if restartTimer then return end
    restartTimer = async.after(delay or 5, function()
        restartTimer = nil
        startObserver()
    end)
end

startObserver = function()
    if observer then return end

    local apps = hs.application.applicationsForBundleID(NC_BUNDLE_ID)
    ncApp = apps and apps[1] or nil
    if not ncApp or not ncApp:isRunning() then
        ncApp = nil
        log("未找到通知中心进程，5 秒后重试")
        scheduleRestart(5)
        return
    end

    local okNew, obs = pcall(hs.axuielement.observer.new, ncApp:pid())
    if not okNew or not obs then
        log("创建观察者失败 %s", tostring(obs))
        scheduleRestart(5)
        return
    end
    observer = obs

    observer:callback(function(_, element, notification)
        if isBanner(element) then
            processBanner(element)
        elseif not scanTimer and (notification == "AXCreated" or notification == "AXWindowCreated") then
            -- 同一窗口会连续创建多个子元素。仅合并兜底扫描，横幅事件仍立即处理。
            scanTimer = async.after(0, function()
                scanTimer = nil
                scan()
            end)
        end
    end)

    local okApp, appEl = pcall(hs.axuielement.applicationElement, ncApp)
    if not okApp or not appEl then
        log("获取通知中心 AX 元素失败，5 秒后重试")
        stopObserver()
        scheduleRestart(5)
        return
    end

    for _, name in ipairs(WATCH_NOTIFICATIONS) do
        local okAdd, err = pcall(function() return observer:addWatcher(appEl, name) end)
        if not okAdd then
            log("注册 %s 失败 %s", name, tostring(err))
        end
    end

    observer:start()
    log("已开始监听通知，关键词 %s", table.concat(cfg().keywords or {}, "、"))
end

-- 通知中心进程退出时观察者会失效，重新启动时重建
local function startAppWatcher()
    appWatcher = hs.application.watcher.new(function(appName, event, app)
        if event ~= hs.application.watcher.terminated and event ~= hs.application.watcher.launched then return end
        local bid = app and app:bundleID()
        local isNC = bid == NC_BUNDLE_ID or (bid == nil and appName == NC_APP_NAME)
        if not isNC then return end

        if event == hs.application.watcher.terminated then
            log("通知中心进程已退出，等待其重启")
            stopObserver()
            ncApp = nil
        elseif event == hs.application.watcher.launched then
            log("通知中心进程已启动，重建监听")
            scheduleRestart(2)
        end
    end)
    appWatcher:start()
end

-- 低频健康检查：只判断观察者是否还在运行，不遍历 AX 树（开销可忽略）
-- healthCheckInterval = 0 可完全关闭
local function startHealthCheck()
    local interval = cfg().healthCheckInterval
    if interval == nil then interval = 300 end
    if interval <= 0 then return end

    healthTimer = async.every(interval, function()
        if observer and observer:isRunning() then return end
        log("观察者未在运行，重建监听")
        stopObserver()
        startObserver()
        scan()  -- 把期间漏掉的通知补上
    end)
end

-- 停止监听（供重载或手动关闭使用）
function M.stop()
    stopObserver()
    async.cancel(pasteTimer)
    async.cancel(healthTimer)
    async.cancel(saveTimer)
    async.cancel(restartTimer)
    pasteTimer, healthTimer, saveTimer, restartTimer = nil, nil, nil, nil
    if appWatcher then
        appWatcher:stop()
        appWatcher = nil
    end
    if stateDirty then
        pcall(saveState)
    end
end

function M.start()
    M.stop()
    if cfg().enabled == false then
        log("已禁用（NotificationWatchConfig.enabled = false）")
        return
    end
    loadState()
    seedSeen()
    startObserver()
    startAppWatcher()
    startHealthCheck()
end

M.start()
