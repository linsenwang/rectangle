-- ============================================
-- CapsWriter UDP 控制器
-- 用 Hammerspoon 监听鼠标侧键和键盘快捷键，绕过 pynput 的限制
-- 直接使用 hs.socket.udp，避免 fork Python 子进程
-- ============================================

local Feedback = require("feedback")
local log = Feedback.logger("CapsWriter")

local M = {}
local async = AutoPolicy.async

-- 参数统一维护在 config.lua，录音组合键跟随快捷键表。
M.config = {}
for key, value in pairs(CapsWriterConfig) do M.config[key] = value end
local dictate = Shortcuts.get("dictate")
M.config.keyMods = dictate.mods
M.config.keyTrigger = dictate.key

-- 内部状态
local isRecording = false
local gesture                    -- 键盘或手柄的短按/长按
local recordingSource            -- 正在等待 START 或已经开始录音的来源
local pressSeq = 0               -- 按键序号：松开时自增，用于丢弃"按下→检查完成"之间已松开的请求
local udpClient                  -- 发送命令的 UDP socket 及最后一包的发送状态
local statusSocket = nil         -- 接收状态回传的 UDP socket
local statusRetryTimer = nil     -- 状态端口绑定失败后的重试定时器
local clientStarting             -- 当前启动请求，停止后令旧回调失效
local generation = 0             -- 停止监听后丢弃尚未返回的探测
local startPoller = nil          -- 启动后轮询客户端是否就绪的定时器
local remoteStarting = false     -- 是否已有远程启动流程在跑
local remoteChecking = false     -- 是否正在探测远程端口
local remoteLastOk = 0           -- 上次探测到远程端口可达的时间（复用 10 秒内不再探测）
local clientServerHost = nil     -- 从客户端 PONG 里学到的服务端地址
local clientServerPort = nil     -- 从客户端 PONG 里学到的服务端端口

-- 显示提示（顶部贴边、右对齐；同通道新提示自动顶掉旧的，避免重叠）
local function showAlert(icon, message, timeout, detail)
    Feedback.show(icon, message, {
        channel = "capswriter",
        detail  = detail,
        align   = "right",
        timeout = timeout or M.config.alertTimeout,
    })
end

local function closeUDP(client)
    local socket = client.socket
    if not socket then return end
    client.socket = nil
    async.cancel(client.timeout)
    client.timeout = nil
    pcall(socket.close, socket)
end

-- :close() 会丢弃待发送的指令。刚松开就停用时，STOP 也可能还在发送队列中。
local function stopUDP()
    local client = udpClient
    if not client then return end
    udpClient = nil
    if client.pending then
        client.timeout = async.after(M.config.pingTimeout or 1.5, function() closeUDP(client) end)
    else
        closeUDP(client)
    end
end

-- 发送 UDP 命令（使用原生 hs.socket.udp，无 shell fork）
-- 坑：hs.socket.udp:send 必须显式给 host/port，只传消息会报
-- "incorrect type 'no value' for argument 3 (expected string)"
local function sendUDP(cmd)
    if not udpClient then
        local ok, sock = pcall(hs.socket.udp.new)
        if ok and sock then
            local client = {socket=sock, sequence=0}
            client.sent = function(tag)
                if tag ~= client.sequence then return end
                client.pending = false
                if client ~= udpClient then closeUDP(client) end
            end
            udpClient = client
            log("UDP 客户端就绪 %s:%d", M.config.host, M.config.port)
        else
            showAlert("❌", "录音控制不可用", 2)
            log("UDP 客户端不可用 %s", tostring(sock))
            return false
        end
    end

    local client = udpClient
    client.sequence = client.sequence + 1
    client.pending = true
    local ok, err = pcall(client.socket.send, client.socket, cmd, M.config.host, M.config.port,
        client.sequence, client.sent)
    if not ok then
        showAlert("❌", "录音指令发送失败", 2, Feedback.preview(tostring(err), 80))
        log("UDP 发送失败 %s", tostring(err))
        -- 连接可能已失效，下次重建
        closeUDP(client)
        udpClient = nil
        return false
    end
    return true
end

-- ========== 聚焦窗口截图 ==========
-- 录音开始时异步抓一张当前聚焦窗口，写成 PNG + JSON。
-- 用 hs.task 调 screencapture，避免阻塞 Hammerspoon 主线程；
-- 客户端按约定读取截图和元数据，读完即删，避免复用到下一次录音。
local function captureFocusedWindow()
    if not M.config.screenshotEnabled then return end

    local win = hs.window.focusedWindow()
    if not win then
        log("截图跳过 没有聚焦窗口")
        return
    end

    local ok, windowId = pcall(function() return win:id() end)
    if not ok or not windowId then
        log("截图跳过 拿不到窗口 ID")
        return
    end

    local app = win:application()
    local meta = {
        app   = app and app:name() or "",
        title = win:title() or "",
        ts    = os.time(),
    }

    local dir      = M.config.screenshotDir
    local pngPath  = dir .. "/last_shot.png"
    local jsonPath = dir .. "/last_shot.json"

    -- 目录不存在就建；失败也不影响录音，客户端会回退到自己抓图
    pcall(function() hs.fs.mkdir(dir) end)

    async.run("/usr/sbin/screencapture", {"-x", "-o", "-l", tostring(windowId), pngPath}, function(exitCode)
        if exitCode ~= 0 then
            log("截图失败 exit=" .. tostring(exitCode))
            return
        end

        meta.path = pngPath
        local fh = io.open(jsonPath, "w")
        if not fh then
            log("截图元数据写入失败")
            return
        end
        fh:write(hs.json.encode(meta))
        fh:close()
        log("截图完成")
    end, 10)
end

-- 处理 CapsWriter 状态报文
local function handleStatus(data)
    if not data then return end
    local statusType, message = data:match("^%s*STATUS:([^|]+)|%s*(.-)%s*$")
    if not message or message == "" then return end

    -- 客户端已给润色和完成消息加了图标。DONE 也可能是失败，不能一律标成功。
    local icon, text = message:match("^(%S+) (.+)$")
    if icon ~= "✨" and icon ~= "✅" and icon ~= "❌" and icon ~= "⏳" then
        icon, text = nil, message
        if statusType == "PROCESSING" then
            icon = "⏳"
        elseif message:find("失败") or message:find("无法") or message:find("未识别") or message:find("没有采到") then
            icon = "❌"
        elseif message:find("停止输入") then
            icon = "⏹"
        end
    end
    text = text:gsub("%.%.%.$", "…")
    local duration = statusType == "DRAFT" and 38 or statusType == "DRAFT_DONE" and 2.5 or nil
    showAlert(icon, text, duration)
    log("状态更新 %s", text)
end

-- 绑定状态端口
-- hs.socket 绑定失败不会报错，只会返回一个未绑定（localPort = 0）的 socket，
-- 所以必须自己检查，否则会误以为监听已启动，之后再也不重试
local function bindStatusSocket()
    local current = generation
    local sock
    local ok, err = pcall(function()
        sock = hs.socket.udp.server(M.config.statusPort, function(data)
            if generation == current then handleStatus(data) end
        end)
        if not sock or not sock:receive() then return "无法接收状态消息" end
        local info = sock:info()
        if not info or info.localPort ~= M.config.statusPort then return "端口被占用或绑定失败" end
    end)

    if ok and not err then return sock end
    -- receive() 可能返回 nil 或抛错。失败后立即释放端口，以便下一轮重试。
    if sock then pcall(sock.close, sock) end
    return nil, tostring(err)
end

-- 启动 UDP 状态监听（接收 CapsWriter 处理状态）；端口被占时每 5 秒重试
local function startStatusListener()
    if statusRetryTimer then return end
    if statusSocket and not statusSocket:closed() then
        return
    end

    local sock, err = bindStatusSocket()
    if sock then
        statusSocket = sock
        log("UDP 状态监听已启动 port=%d", M.config.statusPort)
        return
    end

    log("UDP 状态监听启动失败 %s port=%d 每 5 秒重试",
        tostring(err), M.config.statusPort)

    local current = generation
    statusRetryTimer = hs.timer.doEvery(5, function()
        if generation ~= current or not statusRetryTimer then return end
        local retried = bindStatusSocket()
        if retried then
            statusSocket = retried
            statusRetryTimer:stop()
            statusRetryTimer = nil
            log("UDP 状态监听已启动（重试成功） port=%d", M.config.statusPort)
        end
    end)
end

-- 停止 UDP 状态监听
local function stopStatusListener()
    if statusRetryTimer then
        statusRetryTimer:stop()
        statusRetryTimer = nil
    end
    if statusSocket then
        pcall(function() statusSocket:close() end)
        statusSocket = nil
        log("状态监听已停止")
    end
end

-- ========== 客户端自动拉起 ==========
local probing
local function cancelProbe()
    local request = probing
    if not request then return end
    probing = nil
    async.cancel(request.timeout)
    if request.socket then pcall(function() request.socket:close() end) end
    request.socket, request.timeout, request.callbacks = nil, nil, nil
end

-- 判断客户端是否真的能用：发 PING 等 PONG
-- 不能只看端口是否被占用——进程卡死时端口还在监听，但不会回包，那才是最常见的故障
local function checkClientReady(callback, userAction)
    -- 同时触发时可共用 PING。新的按键不能等旧探测超时，客户端可能刚刚上线。
    local now = hs.timer.absoluteTime()
    local waiting = probing and probing.callbacks or {}
    waiting[userAction and "input" or "startup"] = callback
    if probing then
        if not userAction or probing.started >= now then return end
        cancelProbe()
    end
    local request = {callbacks=waiting, started=now}
    probing = request

    local function finish(ready)
        if probing ~= request then return end
        local callbacks = request.callbacks
        cancelProbe()
        for _, fn in pairs(callbacks) do
            local ok, err = pcall(fn, ready)
            if not ok then log("处理探测结果失败 %s", tostring(err)) end
        end
    end

    local ok, receiving = pcall(function()
        request.socket = hs.socket.udp.new(function(data)
            if probing ~= request or not data then return end
            local msg = tostring(data):gsub("%s+$", "")
            -- 新客户端会回 "PONG <addr> <port>"，顺手把服务端地址记下来，
            -- 后面用 nc 探测时就不能再用 ssh 别名了（nc 不读 ~/.ssh/config）
            if msg:match("^PONG") then
                local host, port = msg:match("^PONG%s+(%S+)%s+(%d+)")
                if host then
                    clientServerHost = host
                    clientServerPort = tonumber(port) or clientServerPort
                end
                finish(true)
            end
        end)
        -- 必须先 send 再 receive：先 receive 时 socket 还没绑上本地端口，收不到回包
        if not request.socket:send("PING", M.config.host, M.config.port) then return end
        request.timeout = async.after(M.config.pingTimeout, function() finish(false) end)
        return request.socket:receive()
    end)

    -- 本机创建、发送或接收失败不能证明客户端失联，只有有效探测超时才能清理旧客户端。
    if probing == request and (not ok or not receiving) then
        log("本机 UDP 探测失败")
        finish(nil)
    end
end

-- 杀掉占着控制端口、但已经不再响应 PING 的旧客户端
-- 只针对 core_client.py，避免误伤（Hammerspoon 自己也连着这个端口，lsof 会列出它）
local function killStaleClient(callback)
    local cmd = string.format(
        'for pid in $(/usr/sbin/lsof -nP -t -iUDP:%d 2>/dev/null); do '
        .. 'if /bin/ps -o command= -p "$pid" | /usr/bin/grep -q core_client; then '
        .. '/bin/kill -9 "$pid" && echo "killed $pid"; fi; done',
        M.config.port)
    -- lsof 在进程多时可能耗时数百毫秒，不能在按键回调中同步等待。
    async.run("/bin/sh", {"-c", cmd}, function(code, output, err)
        if output:find("killed") then
            log("已清理失去响应的旧客户端 " .. output:gsub("%s+$", ""))
        end
        if code == -1 then log("检查旧客户端失败 %s", err) end
        callback(code ~= -1)
    end, 8)
end

-- 拉起客户端（逐出到 launchd 名下，配置重载或 Hammerspoon 退出后仍然存活）
-- 三个坑：
--   1) hs.execute 会同步等待子进程的 stdout 管道关闭，所以必须用 (...) >> 日志 2>&1 < /dev/null &
--      把后台子进程的标准流全部接管，否则子 shell 一直攥着管道，Hammerspoon 主线程会永久卡死
--   2) 对 (...) 的重定向是在外层 shell 的工作目录下解析的，不受里面 cd 影响，所以日志必须用绝对路径
--   3) 子进程会继承 Hammerspoon 的所有 FD，包括 6019 的状态监听 socket。Hammerspoon 重载时
--      自己关了它，子进程却还攥着，新监听再也绑不上（hs.socket 绑定失败不报错），状态弹窗就没了。
--      所以 exec 之前先把 3~63 号 FD 全部关掉
local function spawnClient()
    local logPath = M.config.clientLog
    if logPath:sub(1, 1) ~= "/" then
        logPath = M.config.clientWorkDir .. "/" .. logPath
    end

    local closeFDs = {}
    for fd = 3, 63 do
        closeFDs[#closeFDs + 1] = fd .. ">&-"
    end

    local cmd = string.format(
        '(cd "%s" && exec %s && exec "%s" "%s") >> "%s" 2>&1 < /dev/null &',
        M.config.clientWorkDir, table.concat(closeFDs, " "),
        M.config.clientPython, M.config.clientScript, logPath)
    hs.execute(cmd)
    log("已启动客户端 script=%s log=%s", M.config.clientScript, logPath)
end

-- ========== 远程服务端唤起 ==========
-- 服务端跑在另一台机器（默认 rmsh）上，用 pm2 管理。这里通过 ssh 异步执行：
-- 端口没在监听时才启动/重启，然后在远端轮询端口，直到就绪或超时。
-- 必须用 hs.task 异步执行，否则 ssh 期间 Hammerspoon 主线程会被卡住。
local function remoteStartCommand()
    return string.format(
        'if ss -lnt | grep -q ":%d "; then echo READY; exit 0; fi; '
        .. 'pid=$(pm2 pid %s 2>/dev/null | tr -d "[:space:]"); '
        .. 'if [ "$pid" = "0" ] || [ -z "$pid" ]; then '
        .. 'pm2 restart %s >/dev/null 2>&1 '
        .. '|| pm2 start "%s/ecosystem.config.js" --only %s >/dev/null 2>&1; '
        .. 'else '
        .. 'pm2 restart %s >/dev/null 2>&1; '
        .. 'fi; '
        .. 'for i in $(seq 1 %d); do '
        .. 'if ss -lnt | grep -q ":%d "; then echo READY; exit 0; fi; '
        .. 'sleep 1; done; echo TIMEOUT; exit 1',
        M.config.remotePort,
        M.config.remoteService,
        M.config.remoteService, M.config.remoteWorkDir, M.config.remoteService,
        M.config.remoteService,
        M.config.remoteTimeout, M.config.remotePort)
end

-- 唤起远程服务；启动中重复触发只会提示，不会重复 ssh
local function wakeRemoteServer()
    if remoteStarting then
        showAlert("⏳", "远程服务启动中…", 2)
        return
    end

    remoteStarting = true
    local current = generation
    showAlert("⏳", "正在启动远程服务… 约 30 秒", 3)

    async.run("/usr/bin/ssh", {
        "-o", "ConnectTimeout=6", "-o", "BatchMode=yes",
        M.config.remoteHost, remoteStartCommand(),
    }, function(exitCode, stdout, stderr)
        -- 停止监听不会中断已发出的远端启动。任务结束前重新启用也只允许一次 SSH。
        remoteStarting = false
        if generation ~= current then return end

        local out = tostring(stdout or "")
        if exitCode == 0 and out:find("READY", 1, true) then
            remoteLastOk = os.time()
            showAlert("✅", "远程服务已就绪", 2)
            log("远程服务已就绪 host=" .. M.config.remoteHost)
            return
        end

        local detail = tostring(stderr or "")
        if detail:gsub("%s+", "") == "" then detail = out end
        detail = detail:gsub("%s+$", "")
        showAlert("❌", "远程服务启动失败", 4, Feedback.preview(detail, 100))
        log("远程服务启动失败 exit=%s %s",
            tostring(exitCode), detail)
    end, M.config.remoteTimeout + 20)
end

-- 异步探测远程端口（nc -z），避免网络不通时主线程卡住
local function checkRemoteServer(callback)
    -- 优先用客户端 PONG 回来的真实地址；nc 不读 ~/.ssh/config，不能直接传 rmsh
    local host = clientServerHost
    if (not host or host == "") and M.config.remoteProbeHost ~= "" then
        host = M.config.remoteProbeHost
    end
    if not host or host == "" then
        host = M.config.remoteHost
    end
    local port = clientServerPort or M.config.remotePort

    async.run("/usr/bin/nc", {"-z", "-G", "2", tostring(host), tostring(port)}, function(code)
        callback(code == 0)
    end, 3)
end

-- 确保远程服务可用：可达就直接返回，不可达则自动唤起
-- callback(ok)：ok=false 表示当前不可用（已开始后台唤起或正在启动）
local function ensureRemoteServer(callback)
    local function report(ok)
        if callback then callback(ok) end
    end

    if not M.config.remoteEnabled then
        report(true)
        return
    end

    if remoteStarting or remoteChecking then
        report(false)
        return
    end

    -- 10 秒内已确认可达就不再探测，避免每次按键都起 nc 进程
    if os.time() - remoteLastOk < 10 then
        report(true)
        return
    end

    remoteChecking = true
    local current = generation
    checkRemoteServer(function(reachable)
        if generation ~= current then return end
        remoteChecking = false
        if reachable then
            remoteLastOk = os.time()
            report(true)
            return
        end
        log("远程端口不可达")
        report(false)
        wakeRemoteServer()
    end)
end

-- 每次只允许一个冷启动请求。停止监听时丢弃正在清理或等待 PONG 的旧结果。
local function startClient()
    local request = {}
    clientStarting = request
    showAlert("⏳", "正在启动录音客户端…", 2)
    killStaleClient(function(ok)
        if clientStarting ~= request then return end
        if not ok then
            clientStarting = nil
            showAlert("❌", "检查录音客户端失败，请重试", 3)
            return
        end
        spawnClient()
        local deadline = os.time() + M.config.startTimeout
        startPoller = hs.timer.doEvery(2, function()
            if clientStarting ~= request or probing then return end
            checkClientReady(function(ok)
                if clientStarting ~= request then return end
                if ok then
                    startPoller:stop()
                    startPoller = nil
                    clientStarting = nil
                    showAlert("✅", "可以说话了", 2)
                    log("客户端已就绪")
                    -- 冷启动时也要等客户端 PONG 回来拿到真实地址后再探测远端
                    ensureRemoteServer()
                elseif os.time() > deadline then
                    startPoller:stop()
                    startPoller = nil
                    clientStarting = nil
                    showAlert("❌", "录音客户端启动超时", 3, "请查看客户端日志")
                    log("客户端启动超时")
                end
            end)
        end)
    end)
end

-- 确保客户端在运行；未运行时自动拉起并轮询等待就绪
-- onResult(ready, starting)：ready 为 true 可接收 START，false 未就绪，nil 本机探测失败。
local function ensureClientRunning(onResult, userAction)
    local function report(ready, starting)
        if onResult then onResult(ready, starting) end
    end

    -- 已有启动流程在跑时不要再拉一遍（否则会并发起两个客户端，抢同一个端口）
    if clientStarting then
        report(false, true)
        return
    end

    local current = generation
    checkClientReady(function(ready)
        if generation ~= current then return end
        if ready == nil then
            report(nil, false)
            return
        end
        if ready then
            report(true, false)
            return
        end
        if not M.config.autoStart then
            report(false, false)
            return
        end
        if clientStarting then          -- 探测的这段时间里可能已有别的调用开始了启动
            report(false, true)
            return
        end

        startClient()
        report(false, true)
    end, userAction)
end

-- 开始录音（带来源标记防止重复触发）
-- 先确认客户端在运行，未运行则自动拉起，本次按键不录音
local function startRecording(source)
    if recordingSource or (gesture and gesture.source ~= source) then return end
    recordingSource = source

    pressSeq = pressSeq + 1
    local mySeq = pressSeq

    ensureClientRunning(function(ready, starting)
        if mySeq ~= pressSeq then return end      -- 检查期间已松手，丢弃这次
        if not ready then
            recordingSource = nil
            if ready == nil then
                showAlert("❌", "无法探测录音客户端", 2)
            elseif not starting then
                showAlert("❌", "录音客户端未运行", 2, "自动启动已关闭")
            end
            return
        end
        -- 先开始本地录音；网络探测或远端唤醒不能挡住本次采集。
        if not sendUDP("START") then recordingSource = nil return end
        isRecording = true
        if source == "mouse" then showAlert("🎙️", "录音开始") end
        log("录音开始 source=%s", source)
        captureFocusedWindow()
        ensureRemoteServer()
    end, true)
end

-- 停止录音（带来源标记）
local function stopRecording(source)
    if recordingSource ~= source then return end
    recordingSource = nil
    pressSeq = pressSeq + 1                       -- 作废尚未完成的 START
    if isRecording then
        local sent = sendUDP("STOP")
        isRecording = false
        if not sent then return end  -- 保留发送失败提示
        showAlert("🛑", "录音结束")
        log("录音结束 source=%s", source)
    end
end

-- ========== 鼠标监听器 ==========

M.mouseTap = hs.eventtap.new({
    hs.eventtap.event.types.otherMouseDown,
    hs.eventtap.event.types.otherMouseUp,
}, function(event)
    local btn = event:getProperty(hs.eventtap.event.properties.mouseEventButtonNumber)
    if btn ~= M.config.triggerButton then
        return false
    end

    local etype = event:getType()

    if etype == hs.eventtap.event.types.otherMouseDown then
        startRecording("mouse")
        return M.config.suppress
    elseif etype == hs.eventtap.event.types.otherMouseUp then
        stopRecording("mouse")
        return M.config.suppress
    end

    return false
end)

-- ========== 键盘和手柄共用同一套短按、长按判断 ==========

local tapSeconds = M.config.tapSeconds or 1.0

function M.isCapturing()
    return gesture ~= nil or isRecording
end

-- 强制重载时，Lua 中的松键回调会消失，而 Python 仍在录音。
-- 退出时尽力收尾，下一次加载再补发一次，避免 socket 先于异步发送被回收。
local pendingStop = "capswriter.interruptedCommand"
local previousShutdown = hs.shutdownCallback
hs.shutdownCallback = function()
    if M.isCapturing() then
        local cmd = isRecording and "STOP" or "UNPRIME"
        hs.settings.set(pendingStop, cmd)
        sendUDP(cmd)
    end
    if type(previousShutdown) == "function" then previousShutdown() end
end
local interrupted = hs.settings.get(pendingStop)
if interrupted == "STOP" or interrupted == "UNPRIME" then
    sendUDP(interrupted)
    hs.settings.clear(pendingStop)
end

local function pressDictate(source)
    if gesture or recordingSource then return end
    local key = {source=source, at=hs.timer.absoluteTime()}
    gesture = key
    -- 按下立即采集。短按撤销本次缓冲，长按才写盘、截图和上传。
    key.primed = sendUDP("PRIME")
    if key.primed then showAlert("🎙️", "正在录音…", tapSeconds + 0.8) end
    key.hold = hs.timer.doAfter(tapSeconds, function()
        if gesture ~= key then return end
        key.long = true
        startRecording(source)
    end)
end

local function releaseDictate(source, cancelled)
    local key = gesture
    if not key or key.source ~= source then return end
    gesture = nil
    key.hold:stop()
    local elapsed = (hs.timer.absoluteTime() - key.at) / 1e9
    log("%s 按键 %.3f 秒 %s", source, elapsed,
        cancelled and "中断" or key.long and "听写" or "短按")
    if key.primed and not isRecording then sendUDP("UNPRIME") end
    if key.long then
        stopRecording(source)
        return
    end
    if cancelled then
        showAlert("⏹", "已取消录音")
        return
    end
    if isRecording then return end
    if elapsed >= tapSeconds then
        showAlert("⏳", "请按住至录音就绪", 2)
        return
    end
    showAlert("⏳", "正在获取整理稿…", 2)
    pressSeq = pressSeq + 1
    local seq = pressSeq
    ensureClientRunning(function(ready, starting)
        if seq ~= pressSeq or isRecording or gesture then return end
        if ready then
            sendUDP("ORGANIZE")
        elseif ready == nil then
            showAlert("❌", "无法探测录音客户端", 2)
        elseif not starting then
            showAlert("❌", "录音客户端未运行", 2)
        end
    end, true)
end

M.keyBinding = M.config.keyEnabled and Shortcuts.bind("dictate", function()
    pressDictate("keyboard")
end, function()
    releaseDictate("keyboard")
end)

-- 历史界面与录音操作统一由 Raycast 扩展维护。
function M.openHistory()
    if not hs.urlevent.openURL("raycast://extensions/linsenwang/capswriter-history/history") then
        showAlert("❌", "无法打开 Raycast 听写历史", 2)
    end
end
M.historyBinding = Shortcuts.bind("dictationHistory", M.openHistory)

-- ========== 公共接口 ==========

function M.start()
    local started = {}

    if M.config.mouseEnabled and M.mouseTap and not M.mouseTap:isEnabled() then
        M.mouseTap:start()
        table.insert(started, "鼠标侧键 " .. M.config.triggerButton)
    end

    if M.keyBinding and M.config.keyEnabled then
        M.keyBinding:enable()
        table.insert(started, dictate.label)
    end

    -- 启动 UDP 状态监听
    startStatusListener()

    -- 客户端没在跑就拉起来；等 PONG 带回服务端地址后再探测远端。
    -- 否则 Hammerspoon 重载后 clientServerHost 为空，nc 会拿 rmsh 别名去解析，
    -- 误报“远程端口不可达”并白等一次远程唤醒。
    ensureClientRunning(function(ready)
        if ready then
            ensureRemoteServer()
        end
    end)

    if #started > 0 then
        showAlert("🎙️", "录音监听已启动 " .. table.concat(started, " "), 2)
    end
end

function M.stop()
    generation = generation + 1
    clientStarting = nil
    remoteChecking = false
    cancelProbe()
    if gesture then releaseDictate(gesture.source, true) end
    if recordingSource then stopRecording(recordingSource) end
    if M.mouseTap and M.mouseTap:isEnabled() then
        M.mouseTap:stop()
    end
    if M.keyBinding then
        M.keyBinding:disable()
    end
    if startPoller then
        startPoller:stop()
        startPoller = nil
    end
    stopStatusListener()
    stopUDP()
    showAlert("🛑", "录音监听已停止", 2)
end

function M.isRunning()
    local mouseRunning = M.mouseTap and M.mouseTap:isEnabled()
    local keyRunning = M.keyBinding and M.keyBinding.enabled
    return mouseRunning or keyRunning
end

-- ========== 手柄外部调用接口 ==========
-- 供手柄映射工具通过 AppleScript 调用：
-- osascript -e 'tell application "Hammerspoon" to execute lua code "CapsWriterGamepadStart()"'
_G.CapsWriterGamepadStart = function()
    pressDictate("gamepad")
end
_G.CapsWriterGamepadStop = function()
    releaseDictate("gamepad")
end
-- 切层或断连只收尾，不能把自动释放当成用户短按。
_G.CapsWriterGamepadCancel = function()
    releaseDictate("gamepad", true)
end

-- 外部唤起远程服务端（也可手动在 Hammerspoon 控制台调用）
_G.CapsWriterWakeServer = wakeRemoteServer

-- 启用 AppleScript 支持，允许外部程序（如手柄映射工具）调用 Hammerspoon
local appleScriptResult = hs.allowAppleScript(true)
log("AppleScript enabled=%s", tostring(appleScriptResult))

-- 自动启动
M.start()

log("已加载 host=%s:%d button=%d mouse=%s suppress=%s 快捷键 %s",
    M.config.host, M.config.port, M.config.triggerButton,
    tostring(M.config.mouseEnabled),
    tostring(M.config.suppress), dictate.label)

return M
