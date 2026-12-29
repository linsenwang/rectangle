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
local healthTimer = nil      -- 低频健康检查定时器（可选）
local appWatcher = nil       -- 通知中心进程重启监听
local restartTimer = nil     -- 是否有待执行的重建
local scanTimer = nil        -- 同一批创建事件只补扫一次
local observerGeneration, appGeneration = 0, 0
local needsSeed = false      -- 通知中心稍后才就绪时，仍需预存已有横幅
local seen = {}              -- 通知标识 -> true 或 "unrelated"（已确认来源无关）
local seenOrder, oldest = {}, 1  -- 定长环形队列，写盘时还原为时间顺序
-- AXIdentifier 可能稍后才出现，也可能暂时消失。索引只在内存中保存元素引用和去重键。
-- byKey 用于快速查找，anonymous 单独保留每个缺少标识的元素，包括文本相同的横幅。
local function elementIndex()
    return {byKey = {}, anonymous = {}}
end
local visible, previousScan, recent = elementIndex(), elementIndex(), elementIndex()
local recentOrder, nextRecent = {}, 1
local stateDirty = false
local saveTimer = nil
local lastTriggerAt = 0
local runningTask = nil      -- 正在执行的 hs.task
local async = AutoPolicy.async
local pasteTimer = nil       -- 待执行的自动粘贴定时器

local function cfg()
    return NotificationWatchConfig or {}
end

-- 不支持或没有值是正常缺省。其他异常不可当成缺省，否则可能误用文本哈希触发旧通知。
local function readAttribute(el, name)
    return el:attributeValue(name)
end

local function attr(el, name)
    if not el then return nil end
    local ok, value, err = pcall(readAttribute, el, name)
    if not ok or (err and err ~= "Accessibility API error: attribute unsupported"
            and err ~= "Accessibility API error: no value") then return nil, true end
    return value
end

-- 是否为通知元素（subrole 在不同系统版本上略有差异，按包含匹配）
local function isBanner(el)
    local sub, failed = attr(el, "AXSubrole")
    if failed then return nil end
    if type(sub) ~= "string" then return false end
    return sub == BANNER_SUBROLE or sub:find("NotificationCenter", 1, true) ~= nil
end

-- 收集当前通知中心里的所有通知元素
local function collectBanners(appEl)
    local result = {}

    local function walk(el, depth)
        if not el or depth > 8 then return true end
        local banner = isBanner(el)
        if banner == nil then return false end
        if banner then
            table.insert(result, el)
            return true
        end
        local children, failed = attr(el, "AXChildren")
        if failed then return false end
        for _, child in ipairs(children or {}) do
            if not walk(child, depth + 1) then return false end
        end
        return true
    end

    local windows, failed = attr(appEl, "AXWindows")
    if failed then return end
    for _, win in ipairs(windows or {}) do
        if not walk(win, 0) then return end
    end
    return result
end

-- 通知的可读文本：AXDescription（应用名, 标题, 副标题, 正文），再用标题/正文补齐
local TEXT_FIELDS = {"AXTitle", "AXValue"}
local function bannerText(el, desc)
    local parts, hasValue = {desc}, false
    for _, name in ipairs(TEXT_FIELDS) do
        local v, failed = attr(el, name)
        if failed then return end
        if type(v) == "string" and v ~= "" then
            table.insert(parts, v)
            if name == "AXValue" then hasValue = v:find("%S") ~= nil end
        end
    end
    return table.concat(parts, " "), hasValue
end

-- 极少见的情况下通知没有 AXIdentifier，用文本的哈希当标识（不落明文）
local function textKey(text)
    local ok, digest = pcall(function() return hs.hash.MD5(text) end)
    if ok and digest then return "hash:" .. digest end
    return nil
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

-- AXDescription 以「应用名, 标题, …」开头。仅有应用名时返回空串，未匹配时返回 nil。
local function appContent(desc, names)
    for _, name in ipairs(names or {}) do
        if name ~= "" and desc:sub(1, #name) == name then
            local rest = desc:sub(#name + 1)
            -- 分隔符按完整 UTF-8 字符比较，不能只取中文逗号的首字节。
            if rest == "" then return rest end
            local content = rest:match("^,(.*)") or rest:match("^，(.*)") or rest:match("^%s+%-%s+(.*)")
            if content then return content end
        end
    end
end

local function known(key)
    return seen[key] or visible.byKey[key] or previousScan.byKey[key] or recent.byKey[key]
end

-- 先筛选来源，只对目标应用读取正文。第二个返回值为 false 时，已确认这是无关应用。
local function readBanner(el, key, seeding, knownID)
    -- AXCreated 可能早于来源信息就绪，等后续事件再去重。
    local desc = attr(el, "AXDescription")
    local conf = VerificationCodeConfig or {}
    if type(desc) ~= "string" or desc == "" then
        if knownID then return key, conf end
        return
    end
    local codeBody = conf.enabled ~= false and appContent(desc, conf.appNames)
    local keywordBody = appContent(desc, cfg().appNames)
    local body = codeBody or keywordBody
    if not body then return key, false end
    -- 从磁盘恢复的标识第一次对应到实际元素时，只需确认来源，后续缺失 ID 也能去重。
    if knownID then return key, conf end

    local text, hasValue = bannerText(el, desc)
    if not text then return end
    -- 不给尚无正文的占位文本去重。两个独立的横幅都可能暂时只显示「信息」。
    local incomplete = not hasValue and not body:find("%S")
    if not key and not incomplete then
        key = textKey(text)
        if not key or seeding or known(key) then return key end
    end
    local code = codeBody and extractCode(text)
    local keyword = not code and keywordBody and hitKeyword(text)
    if incomplete and not code and not keyword then return end
    return key or textKey(text), conf, code, keyword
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
    local pid = app:pid()
    if not pid or pid <= 0 then return end
    local el = attr(hs.axuielement.systemWideElement(), "AXFocusedUIElement")
    if not el or el:pid() ~= pid then return end
    local role, roleFailed = attr(el, "AXSubrole")
    local enabled, enabledFailed = attr(el, "AXEnabled")
    if roleFailed or enabledFailed or role == "AXSecureTextField" or enabled == false then return end
    if conf.pasteOnlyInTextFields ~= false and not EDITABLE_ROLES[attr(el, "AXRole")] then return end
    local revision = hs.pasteboard.changeCount()
    if type(revision) ~= "number" then return end
    return {app = app, bundleID = bundleID, pid = pid, window = id, field = el, revision = revision}
end

local function canStillPaste(target, code)
    local current = pasteTarget()
    return current and current.bundleID == target.bundleID and current.pid == target.pid
        and current.window == target.window and current.field == target.field
        and current.revision == target.revision and hs.pasteboard.getContents() == code
end

local function pasteAndNotify(code, conf)
    local ok, target = pcall(pasteTarget)
    Feedback.show("✅", code, { channel = "verification-code", timeout = conf.alertTimeout or 3 })
    if not ok or not target then return end

    pasteTimer = async.after(conf.pasteDelay or 0.3, function()
        pasteTimer = nil
        local valid, matches = pcall(canStillPaste, target, code)
        if not valid or not matches then
            log("粘贴条件已变化，取消自动粘贴")
            return
        end
        local sent = pcall(hs.eventtap.keyStroke, {"cmd"}, "v", 0, target.app)
        log(sent and "已自动粘贴验证码" or "自动粘贴失败")
    end)
end

local lastCopiedCode = nil
local lastCopiedAt = 0

local function handleVerificationCode(conf, code)
    local now = hs.timer.secondsSinceEpoch()
    if code == lastCopiedCode and now - lastCopiedAt < (conf.dedupeSeconds or 30) then
        return
    end
    async.cancel(pasteTimer)
    pasteTimer = nil
    local ok, written = pcall(hs.pasteboard.setContents, code)
    if not ok or not written then
        log("复制验证码失败")
        return
    end

    lastCopiedCode, lastCopiedAt = code, now
    log("已复制验证码")
    pasteAndNotify(code, conf)
end

-- ============================================
-- 已处理通知 id 的持久化
-- ============================================

local function saveState()
    local order = seenOrder
    if oldest ~= 1 then
        order = table.move(seenOrder, oldest, MAX_PERSISTED, 1, {})
        table.move(seenOrder, 1, oldest - 1, #order + 1, order)
    end
    local saved, err = StateFile.write(STATE_FILE, { seen = order })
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

local function markSeen(key, alreadyChecked)
    if not key or key == "" or (not alreadyChecked and known(key)) then return false end
    seen[key] = true
    if #seenOrder == MAX_PERSISTED then
        local dropped = seenOrder[oldest]
        seen[dropped] = nil
        seenOrder[oldest] = key
        oldest = oldest % MAX_PERSISTED + 1
    else
        seenOrder[#seenOrder + 1] = key
    end
    return true
end

local function loadState()
    local data = StateFile.read(STATE_FILE)
    if not data or type(data.seen) ~= "table" then return end

    local restored = 0
    for i = math.max(1, #data.seen - MAX_PERSISTED + 1), #data.seen do
        local key = data.seen[i]
        if type(key) == "string" and markSeen(key) then
            restored = restored + 1
        end
    end
    if restored > 0 then
        log("已恢复 %d 条已处理通知记录", restored)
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

-- 同一 AX 元素可能由不同 Lua 对象包装，不能依赖表键的原始相等判断。
local function previousKey(index, el, id)
    -- 两个仅有来源名的横幅可以有同一哈希，因而要逐个保留匿名元素的身份。
    local matched
    for previous, marker in pairs(index.anonymous) do
        if previous == el then
            local key = index == recent and marker.key or marker
            if not id then return key end
            -- 同一元素可能出现在多个 AX 分支，迁移时要清掉所有等价包装。
            index.anonymous[previous] = nil
            if index.byKey[key] == previous then index.byKey[key] = nil end
            if index == recent then
                -- 直接事件就地更新原槽位，避免迁移时把其他仍在等待标识的横幅挤出队列。
                marker.key, marker.el = id, el
                index.byKey[id] = el
            end
            matched = key
        end
    end
    if not id then
        for key, previous in pairs(index.byKey) do
            if previous == el then return key, true end
        end
    end
    return matched
end

-- 仅在缺少稳定标识的一端比较元素。两个不同的有效标识可复用同一横幅显示新消息。
local function previousIdentity(el, id)
    local visibleKey, identified = previousKey(visible, el, id)
    if visibleKey and not id then return visibleKey, identified end
    local olderKey, olderID = previousKey(previousScan, el, id)
    if olderKey and not id then return olderKey, olderID end
    local recentKey, recentID = previousKey(recent, el, id)
    if visibleKey or olderKey then return id, true, true end
    if recentKey then return id or recentKey, id ~= nil or recentID end
end

-- 直达事件到第一次补扫之间也要去重。使用单独的定长队列，避免无关通知挤掉已执行的动作。
local function rememberRecent(key, el, id)
    if recent.byKey[key] == el or (not id and recent.anonymous[el]) then return end
    -- 多个独立横幅可能共用一个文本哈希。淘汰时只移除本槽位对应的引用。
    local slot = recentOrder[nextRecent]
    if slot then
        if rawequal(recent.byKey[slot.key], slot.el) then recent.byKey[slot.key] = nil end
        if recent.anonymous[slot.el] == slot then recent.anonymous[slot.el] = nil end
    else
        slot = {}
        recentOrder[nextRecent] = slot
    end
    slot.key, slot.el = key, el
    nextRecent = nextRecent % MAX_PERSISTED + 1
    recent.byKey[key] = el
    if not id then recent.anonymous[el] = slot end
end

local function processBanner(el, current, seeding)
    local id, failed = attr(el, "AXIdentifier")
    if id ~= nil and type(id) ~= "string" then id, failed = nil, true end
    if id == "" then id = nil end
    if id and not current and (seen[id] == "unrelated" or recent.byKey[id] == el
            or visible.byKey[id] == el) then return end

    local stableID = id ~= nil
    local knownID = id and known(id)  -- 元素迁移前检查，迁移会同步更新 recent
    local key, codeConfig, code, keyword
    if (knownID and current) or (seeding and id) then
        key = id
    elseif not failed then
        key, codeConfig, code, keyword = readBanner(el, id, seeding, knownID)
    end

    -- 新的无关通知只记标识，不逐一比较 AX 对象。
    local prior, identified, promoted
    local checkIdentity = id and (knownID or codeConfig or not key) or (not id and (current or key))
    if not seeding and checkIdentity then
        prior, identified, promoted = previousIdentity(el, id)
        if prior then
            key = type(prior) == "string" and prior or nil
            if identified then id = key end
        end
    end
    local added = not knownID and markSeen(key, stableID)
    if codeConfig == false and seen[key] then seen[key] = "unrelated" end
    if current then
        if key then current.byKey[key] = el end
        if not id and (key or seeding or prior) then current.anonymous[el] = key or true end
    elseif promoted then
        visible.byKey[key] = el
    elseif key and (codeConfig or prior or (not id and not added)) then
        rememberRecent(key, el, id)
    end
    if not added then return end
    if seeding then
        stateDirty = true
        return
    end
    scheduleSave()
    if prior then return end
    -- 已可见的元素被新消息复用时，下一次补扫前也要记住它的新标识。
    if not current and id and (code or keyword) then
        for oldKey, previous in pairs(visible.byKey) do
            if previous == el then
                visible.byKey[oldKey], visible.byKey[id] = nil, el
                break
            end
        end
    end
    if code then
        handleVerificationCode(codeConfig, code)
    elseif keyword then
        runCommand("命中「" .. keyword .. "」")
    end
end

-- 启动时只预存已有横幅。最近两轮扫描按整批替换，容忍 AX 树刷新时暂缺一项。
-- 不按位置截断，避免新横幅插到队首、旧横幅被挤出历史队列后重放。
local function scan(appEl, seeding)
    local banners = collectBanners(appEl)
    if not banners then return false end  -- AX 树读取不完整时保留上轮可见集合
    local current = elementIndex()
    for _, el in ipairs(banners) do
        processBanner(el, current, seeding)
    end
    previousScan, visible = visible, current
    if seeding and stateDirty then
        pcall(saveState)
        if stateDirty then scheduleSave() end
    end
    return true
end

local function stopObserver()
    observerGeneration = observerGeneration + 1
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
    local ncApp = apps and apps[1]
    if not ncApp or not ncApp:isRunning() then
        log("未找到通知中心进程，5 秒后重试")
        scheduleRestart(5)
        return
    end

    local okApp, appEl = pcall(hs.axuielement.applicationElement, ncApp)
    if not okApp or not appEl then
        log("获取通知中心 AX 元素失败，5 秒后重试")
        scheduleRestart(5)
        return
    end
    if needsSeed then
        if not scan(appEl, true) then
            log("读取已有通知失败，5 秒后重试")
            scheduleRestart(5)
            return
        end
        needsSeed = false
    end

    local okNew, obs = pcall(hs.axuielement.observer.new, ncApp:pid())
    if not okNew or not obs then
        log("创建观察者失败 %s", tostring(obs))
        scheduleRestart(5)
        return
    end
    observer = obs

    local generation = observerGeneration
    observer:callback(function(_, element, notification)
        if generation ~= observerGeneration then return end
        local banner = isBanner(element)
        if banner == nil then return end
        if banner then
            processBanner(element)
        elseif not scanTimer and (notification == "AXCreated" or notification == "AXWindowCreated") then
            -- 同一窗口会连续创建多个子元素。仅合并兜底扫描，横幅事件仍立即处理。
            scanTimer = async.after(0, function()
                scanTimer = nil
                scan(appEl)
            end)
        end
    end)

    local registered = false
    for _, name in ipairs(WATCH_NOTIFICATIONS) do
        local okAdd, err = pcall(observer.addWatcher, observer, appEl, name)
        if okAdd then
            registered = true
        else
            log("注册 %s 失败 %s", name, tostring(err))
        end
    end

    if not registered or not pcall(observer.start, observer) then
        log("无法启动通知监听，5 秒后重试")
        stopObserver()
        scheduleRestart(5)
        return
    end
    log("已开始监听通知，关键词 %s", table.concat(cfg().keywords or {}, "、"))
    return appEl
end

-- 通知中心进程退出时观察者会失效，重新启动时重建
local function startAppWatcher()
    local generation = appGeneration
    appWatcher = hs.application.watcher.new(function(appName, event, app)
        if generation ~= appGeneration then return end
        if event ~= hs.application.watcher.terminated and event ~= hs.application.watcher.launched then return end
        local bid = app and app:bundleID()
        local isNC = bid == NC_BUNDLE_ID or (bid == nil and appName == NC_APP_NAME)
        if not isNC then return end

        if event == hs.application.watcher.terminated then
            log("通知中心进程已退出，等待其重启")
            stopObserver()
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
        if observer then
            local ok, running = pcall(observer.isRunning, observer)
            if ok and running then return end
        end
        log("观察者未在运行，重建监听")
        stopObserver()
        local appEl = startObserver()
        if appEl then scan(appEl) end  -- 把期间漏掉的通知补上
    end)
end

-- 停止监听（供重载或手动关闭使用）
function M.stop()
    appGeneration = appGeneration + 1
    stopObserver()
    visible, previousScan, recent = elementIndex(), elementIndex(), elementIndex()
    recentOrder, nextRecent = {}, 1
    lastCopiedCode, lastCopiedAt = nil, 0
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
    needsSeed = true
    startObserver()
    startAppWatcher()
    startHealthCheck()
end

M.start()
