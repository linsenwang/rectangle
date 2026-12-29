-- ============================================
-- 手柄服务启动器：蓝牙连上 Pro Controller / Xbox 等手柄时自动启动 xbox
-- 依赖 blueutil（brew install blueutil）与 pm2
-- 优先监听系统 HID 插拔，再用 blueutil 确认蓝牙状态；监听不可用时恢复轮询。
-- 连上时立即检查 pm2，已在运行则交给 concom 的 SDL 热插拔处理。
-- 下一轮蓝牙检查时，若同一进程仍未发现任何手柄，重启一次恢复 SDL。
-- 默认断开后保留待机进程，避免每次重连都要重启 Python、SDL 和输入后端。
-- 如需断开后停止服务，可将 stopOnDisconnect 改为 true。
-- ============================================

local Feedback = require("feedback")
local log = Feedback.logger("GamepadLauncher")

GamepadLauncher = GamepadLauncher or GamepadHook or {}
_G.GamepadHook = GamepadLauncher  -- 兼容原控制台接口

local config = {
    -- 手柄名称匹配（Lua 模式，按小写比较）
    namePatterns = {
        "pro controller",
        "xbox",
        "dualsense",
        "dualshock",
        "8bitdo",
        "gamepad",
        "controller",
    },

    pm2 = "/opt/homebrew/bin/pm2",
    -- Hammerspoon 的 PATH 只有 /usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin，
    -- 而 pm2 的 shebang 是 #!/usr/bin/env node；直接 exec 会 127，
    -- 所以经 /usr/bin/env 临时补上 Homebrew 的 PATH 再调用
    pm2Path = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
    pm2Name = "xbox",
    ecosystem = os.getenv("HOME") .. "/Downloads/concom/ecosystem.config.js",
    blueutil = "/opt/homebrew/bin/blueutil",

    watchdogInterval = 20,   -- 原生监听运行时仅低频复核，防止遗漏热插拔
    pollInterval = 3,         -- 已连接时的检查间隔（秒）
    connectInterval = 0.75,   -- 等待连接时更快发现手柄
    stopOnDisconnect = false, -- 让 concom 自己按 idle_action 待机或退出
    stopDelay = 20,          -- 断开后等这么久再停，避免瞬断导致反复启停
    checkOnLoad = true,      -- 加载配置时检查一次当前已连接的手柄
    alertOnStart = true,     -- 启动/停止时用 Alert 弹窗提示
    alertOnStop = true,
}

local M = GamepadLauncher

local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- 统一弹窗，同一通道互斥，新的顶掉旧的
local function popup(icon, message)
    Feedback.show(icon, message, { channel = "gamepad", timeout = 2 })
end

-- ============================================
-- 异步执行与定时器：统一走 AutoPolicy.async（内部保留引用，避免被 GC 回收）
-- ============================================

local run, after, cancel = AutoPolicy.async.run, AutoPolicy.async.after, AutoPolicy.async.cancel

-- pm2 是 node 脚本，必须带上 Homebrew PATH 才能找到 node；
-- 同时 pm2 在 stdin 是未关闭的管道时会一直等 EOF，不退出，
-- 所以用 sh 把 stdin 重定向到 /dev/null 再 exec
local function runPm2(args, cb)
    local full = {"-c", 'exec "$@" < /dev/null', "sh",
                  "/usr/bin/env", "PATH=" .. config.pm2Path, config.pm2}
    for _, arg in ipairs(args) do
        full[#full + 1] = arg
    end
    run("/bin/sh", full, cb, 30)
end

-- ============================================
-- 蓝牙设备识别
-- ============================================

local state = {
    pad = nil,          -- 当前连接的手柄 { name, address }
    watching = false,   -- 原生 HID 监听器已就绪
    pollAgain = false,  -- 查询期间收到了新事件
    polling = false,    -- blueutil 查询进行中
    pm2Busy = false,    -- pm2 操作进行中
    startPending = false, -- 在下一次成功轮询时补做被占用的启动请求
    retries = 0,        -- 本次连接剩余的启动重试次数
    verifyAt = nil,     -- 本次连接仅复查一次，给 SDL 留出热插拔时间
    stopTimer = nil,    -- 待执行的停止
}

local poll
local lastError = nil

local function logError(kind, msg)
    if lastError == kind then return end
    lastError = kind
    if msg then log("%s", msg) end
end

local function isGamepadName(name)
    local lowerName = string.lower(tostring(name or ""))
    for _, pattern in ipairs(config.namePatterns) do
        if lowerName:find(pattern) then return true end
    end
    return false
end

local function firstPad(devices)
    local first
    for _, device in ipairs(devices) do
        if device.connected and isGamepadName(device.name) then
            if not first or device.name < first.name then first = device end
        end
    end
    -- 多只手柄同时连接时固定选一只，避免来回切换
    if first then return {name = first.name, address = first.address} end
end

-- 查询当前已连接的手柄；cb(pad or nil, failed)
-- failed=true 表示查询本身失败，此时不能把 nil 当成"手柄已断开"
local function query(cb)
    run(config.blueutil, {"--connected", "--format", "json"}, function(code, out, err)
        if code ~= 0 then
            logError("blueutil", "读取蓝牙设备失败 " .. trim(err ~= "" and err or out))
            cb(nil, true)
            return
        end

        local ok, devices = pcall(hs.json.decode, out)
        if not ok or type(devices) ~= "table" then
            logError("json", "解析 blueutil 输出失败")
            cb(nil, true)
            return
        end

        lastError = nil
        cb(firstPad(devices), false)
    end, 5)
end

-- ============================================
-- pm2 启停
-- ============================================

-- 仅在 SDL 没发现任何手柄时有此标记。重启前要与 PM2 的当前 PID 核对。
local function waitingPid()
    local file = io.open(config.ecosystem:gsub("[^/]+$", ".concom-waiting.lock"), "r")
    if not file then return nil end
    local pid = file:read("n")
    file:close()
    return pid
end

-- cb(status, pid)：未注册时 status 为 false，失败为 nil
-- pm2 jlist 全量输出约 80KB，会把 hs.task 的输出管道塞满导致进程不退出，
-- 所以在 shell 里先用 jq 过滤出目标进程的状态再交给 hs.task
local function pm2Status(cb)
    run("/bin/sh", {
        "-c",
        'set -o pipefail; n="$0"; f="$1"; shift; ' ..
            'exec "$@" < /dev/null | /usr/bin/jq -r --arg n "$n" "$f"',
        config.pm2Name,
        '.[] | select(.name == $n) | [.pm2_env.status, .pid] | @tsv',
        "/usr/bin/env", "PATH=" .. config.pm2Path, config.pm2, "jlist",
    }, function(code, out, err)
        local row = trim(out)
        if code ~= 0 or (row == "" and trim(err) ~= "") then
            cb(nil)
            return
        end
        if row == "" then return cb(false) end
        local status, pid = row:match("^([^\t]+)\t(%d+)$")
        cb(status, tonumber(pid))
    end, 10)
end

local function stopXbox(reason)
    if state.pm2Busy then return end
    state.pm2Busy = true
    runPm2({"stop", config.pm2Name}, function(code, out, err)
        state.pm2Busy = false
        if code == 0 then
            log(reason .. "，xbox 已停止")
            if config.alertOnStop then popup("🛑", "手柄已断开，xbox 已停止") end
        else
            log("停止 xbox 失败 %s", trim(err ~= "" and err or out))
        end
    end)
end

local function startFailed(message)
    state.pm2Busy = false
    if state.pad and state.retries > 0 then
        state.retries = state.retries - 1
        state.startPending = true
        M.pollTimer:setNextTrigger(config.connectInterval)
        log("%s，下次检查时重试", message)
    else
        log("%s", message)
    end
end

local function startXbox(recoverPid)
    if state.pm2Busy then return end
    state.startPending = false
    state.pm2Busy = true
    local started = hs.timer.absoluteTime()

    pm2Status(function(status, pid)
        -- 查询期间可能已断开或重载模块，避免启动过期请求。
        if not state.pad or M.refresh ~= poll then
            state.pm2Busy = false
            return
        end
        local padName = state.pad.name
        if recoverPid then
            -- 复查期间可能已激活、换手柄或手动停掉服务。只恢复原进程一次。
            if status ~= "online" or pid ~= recoverPid or waitingPid() ~= pid or state.startPending then
                state.pm2Busy = false
                return
            end
            log("蓝牙已连接 %s，SDL 仍未发现手柄，重启 xbox 恢复", padName)
        elseif status == nil then
            startFailed("读取 pm2 状态失败")
            return
        elseif status == "online" then
            state.pm2Busy = false
            log("手柄 %s 已连接，xbox 已在运行（检查耗时 %.0f ms）",
                padName, (hs.timer.absoluteTime() - started) / 1e6)
            return
        end

        -- 已注册但停止/报错时用 restart；从未注册时用 ecosystem 启动
        local args
        if status == false then
            args = {"start", config.ecosystem, "--only", config.pm2Name}
        else
            args = {"restart", config.pm2Name}
        end

        runPm2(args, function(code, out, err)
            if M.refresh ~= poll then return end
            if code == 0 then
                state.pm2Busy = false
                log("手柄 %s 已连接，pm2 已启动 xbox（耗时 %.0f ms）",
                    padName, (hs.timer.absoluteTime() - started) / 1e6)
                if config.alertOnStart then popup("✅", "xbox 已启动 " .. padName) end
            else
                startFailed("启动 xbox 失败 " .. trim(err ~= "" and err or out))
            end
        end)
    end)
end

-- ============================================
-- 状态切换
-- ============================================

local function scheduleStop()
    cancel(state.stopTimer)
    state.stopTimer = after(config.stopDelay, function()
        state.stopTimer = nil
        M._stopTimer = nil
        query(function(current, failed)
            if failed then
                log("确认手柄状态失败，跳过本次停止")
                return
            end
            if current or state.pad or M.refresh ~= poll then
                log("停止请求已失效，跳过")
                return
            end
            stopXbox("手柄已断开")
        end)
    end)
    M._stopTimer = state.stopTimer
end

local function handleState(pad)
    local previous = state.pad

    if pad then
        state.pad = pad
        cancel(state.stopTimer)
        state.stopTimer = nil
        M._stopTimer = nil

        if not previous or previous.address ~= pad.address then
            log("检测到手柄已连接 %s", pad.name)
            state.startPending = true
            state.retries = 2
            state.verifyAt = hs.timer.absoluteTime() + 2e9
        end
        if state.startPending then
            startXbox()
        elseif state.verifyAt and not state.pm2Busy and hs.timer.absoluteTime() >= state.verifyAt then
            state.verifyAt = nil
            local pid = waitingPid()
            if pid then startXbox(pid) end
        end
        return
    end

    if not previous then return end

    state.pad = nil
    state.verifyAt = nil
    state.startPending = false
    log("手柄已断开 %s", previous.name)

    if config.stopOnDisconnect then
        scheduleStop()
    end
end

poll = function()
    if state.polling then
        state.pollAgain = true
        return
    end
    state.polling = true
    query(function(pad, failed)
        state.polling = false
        if M.refresh ~= poll then return end
        if not failed then handleState(pad) end
        local delay = state.watching and config.watchdogInterval
            or (state.pad and config.pollInterval or config.connectInterval)
        if failed then delay = config.pollInterval end
        if not failed and state.verifyAt then
            -- pm2 尚未返回时无法复查 SDL，避免这段时间每 200 ms 启动一次 blueutil。
            local minimum = state.pm2Busy and config.connectInterval or 0.2
            delay = math.min(delay, math.max(minimum, (state.verifyAt - hs.timer.absoluteTime()) / 1e9))
        end
        if state.startPending then delay = config.connectInterval end
        if state.pollAgain then
            state.pollAgain = false
            delay = 0.05
        end
        M.pollTimer:setNextTrigger(delay)
    end)
end

-- ============================================
-- 启动 / 重载
-- ============================================

-- 监听器只发送设备增减信号。连接早期蓝牙列表可能尚未更新，短暂延后再复核一次。
local function watchHID()
    local source = config.ecosystem:gsub("[^/]+$", "engine/hid_watch.sh")
    if not hs.fs.attributes(source) then return end
    local task
    local function changed(attached, readyOnly)
        if M.refresh ~= poll then return end
        -- 系统休眠时可能错过断开。唤醒后同一手柄仍需检查 SDL 是否就绪。
        if attached and state.pad and waitingPid() then
            state.verifyAt = hs.timer.absoluteTime() + 2e9
        end
        -- 就绪信号不代表插拔。加载时已发起查询，只需保留稍后的复核。
        if not (readyOnly and config.checkOnLoad) then poll() end
        cancel(M._settleTimer)
        M._settleTimer = after(0.5, function()
            M._settleTimer = nil
            if M.refresh == poll then poll() end
        end)
    end
    task = hs.task.new("/bin/sh", function(code)
        if M.refresh ~= poll then return end
        M.hidWatcher = nil
        state.watching = false
        log("HID 监听退出（%s），恢复蓝牙轮询", tostring(code))
        poll()
    end, function(_, out)
        if M.refresh ~= poll then return false end
        local ready = out and out:find("R", 1, true)
        if ready then
            state.watching = true
            log("已启用 HID 插拔监听")
        end
        -- 同一个输出块可能同时带有就绪和插拔事件。
        local deviceEvent = out and out:find("[+-]")
        if ready or deviceEvent then
            changed(out:find("+", 1, true), not deviceEvent)
        end
        return true
    end, {source, "--devices"})
    if task and task:start() then M.hidWatcher = task end
    M.wakeWatcher = hs.caffeinate.watcher.new(function(event)
        if event == hs.caffeinate.watcher.systemDidWake then changed(true) end
    end):start()
end

if M.hidWatcher then
    M.hidWatcher:terminate()
    M.hidWatcher = nil
end
if M.wakeWatcher then
    M.wakeWatcher:stop()
    M.wakeWatcher = nil
end
cancel(M._settleTimer)
M._settleTimer = nil
if M.pollTimer then
    M.pollTimer:stop()
    M.pollTimer = nil
end
-- 重载时取消上一轮还没触发的定时器，避免旧闭包继续启停
cancel(M._startTimer)
cancel(M._stopTimer)
cancel(M._loadTimer)
M._startTimer = nil
M._stopTimer = nil
M._loadTimer = nil

M.refresh = poll

M.status = function()
    return {
        pad = state.pad and state.pad.name or nil,
        padAddress = state.pad and state.pad.address or nil,
        startPending = state.startPending,
        pm2Busy = state.pm2Busy,
        watchingHID = state.watching,
        stopPending = state.stopTimer ~= nil,
    }
end

M.pollTimer = hs.timer.doEvery(config.pollInterval, poll)
watchHID()

if config.checkOnLoad then
    -- 加载时补一次检测：手柄已连着但 xbox 没跑时也能拉起来
    poll()
end

log("已启动 连接手柄时自动启动 " .. config.pm2Name ..
    (config.stopOnDisconnect and ("，断开 " .. config.stopDelay .. " 秒后停止") or "，断开后保留待机"))
