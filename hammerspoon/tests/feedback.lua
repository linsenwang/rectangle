-- 模拟弹窗、录音客户端和 OCR，不触发实际录音、截图或粘贴。
package.path = "./lib/?.lua;" .. package.path
local Feedback = require("feedback")
local output, shown, opts, originalPrint = {}, nil, nil, print
print = function(line) output[#output + 1] = line end
Alert = {show = function(text, options) shown, opts = text, options end}

local log = Feedback.logger("Test")
log("进度 50%\r\n下一行")
assert(output[1] == "[Test] 进度 50%" and output[2] == "[Test] 下一行")
assert(Feedback.preview("  中文\n 100%  ", 7) == "中文 100%")
assert(Feedback.preview("你好🎙世界", 3) == "你好🎙…")
assert(Feedback.text("❌", "失败", "") == "❌ 失败")

local function nop() end
local function timer() return {start = nop, stop = nop} end
local function immediate(_, fn) fn() end
local finish
local revision, pastes, keyDelay = 0, 0
local content = "中文\n"
local focus = 21
local editor = {pid=function() return 1 end, focusedWindow=function() return {id=function() return focus end} end}
hs = {
    application = {frontmostApplication = function() return editor end},
    timer = {new = timer, secondsSinceEpoch = function() return 1 end},
    pasteboard = {changeCount = function() return revision end, getContents = function() return content end},
    eventtap = {keyStroke = function(_, _, delay, target)
        assert(target == editor)
        pastes, keyDelay = pastes + 1, delay
    end,
        new = nop, event = {types={}, properties={}}},
    allowAppleScript = nop,
}
Shortcuts = {get = function(id) return {label = id} end, bind = nop}
AutoPolicy = {async = {run = function(_, _, cb) finish = cb end, after = immediate, cancel = nop}}

hs.alert = {defaultStyle = {textSize = 20}}
hs.screen = {mainScreen = function() return {fullFrame = function() return {w=200} end} end}
assert(Feedback.preview("中文预览测试", 160) == "中文预览…")
hs.screen.mainScreen = function() return {fullFrame=function() error("已拔出") end} end
assert(Feedback.preview("中文预览测试", 5) == "中文预览测…")
hs.screen = nil

local ocr = require("screenshot_ocr")
ocr.config.progressFile = os.tmpname()
ocr.config.previewLen = 3
ocr.trigger()
ocr.trigger()
assert(shown == "⏳ 上次识别仍在进行" and opts.channel == "ocr")
finish(0, "中文示例\n", "")
assert(shown == "✅ 中文示…" and opts.timeout == ocr.config.alertTimeout)
assert(output[#output] == "[ScreenshotOCR] 已复制 4 个字符")
ocr.config.autoPaste = true
ocr.trigger()
finish(0, "中文", "")
assert(shown == "✅ 已粘贴\n中文" and not table.concat(output):find("中文") and keyDelay == 0)
-- 脚本写入剪贴板与退出通知到达之间也可能有新的复制操作。
content = "另一条复制内容"
ocr.trigger()
finish(0, "识别结果", "")
assert(pastes==1 and shown:find("已跳过自动粘贴"))
content = "示例"
local read = hs.pasteboard.getContents
hs.pasteboard.getContents = function() error("剪贴板读取失败") end
ocr.trigger()
finish(0, "示例", "")
assert(pastes==1 and shown:find("已跳过自动粘贴"))
hs.pasteboard.getContents = read
ocr.trigger()
finish(1, "", "连接失败\n请重试")
assert(shown == "❌ 识别失败\n连接失败 请重试")

-- 自动粘贴有 150 ms 延迟，不能贴出用户刚复制的另一条内容或干扰下一次截图。
local pasteLater
AutoPolicy.async.after = function(delay, fn) assert(delay == 0.15) pasteLater = fn end
-- 识别期间或取回长文本时切窗，均不能把结果发送给新窗口。
ocr.trigger()
focus = 23
finish(0, "示例", "")
pasteLater()
assert(pastes == 1 and shown:find("原粘贴窗口"))
hs.pasteboard.getContents = function() focus = 24 return content end
ocr.trigger()
finish(0, "示例", "")
pasteLater()
assert(pastes == 1 and shown:find("原粘贴窗口"))
hs.pasteboard.getContents = read
ocr.trigger()
finish(0, "示例", "")
focus = 22
pasteLater()
assert(pastes == 1 and shown:find("原粘贴窗口"))
ocr.trigger()
finish(0, "示例", "")
ocr.config.autoPaste = false
pasteLater()
assert(pastes == 1 and shown:find("已跳过自动粘贴"))
ocr.config.autoPaste = true
ocr.trigger()
finish(0, "示例", "")
revision = revision + 1
pasteLater()
assert(pastes == 1 and shown:find("剪贴板已更改"))
ocr.trigger()
finish(0, "示例", "")
ocr.trigger()
pasteLater()
assert(pastes == 1)
finish(0, "", "")
AutoPolicy.async.after = immediate

-- 大型 JSONL 从末尾读取，节流期间不再解码；末行超过一个块时仍要读完整。
local tick, clock, decoded, stops = nil, 10, {}, 0
hs.timer.new = function(_, fn)
    tick = fn
    return {start=nop, stop=function() stops = stops + 1 end}
end
hs.timer.secondsSinceEpoch = function() return clock end
hs.json = {decode = function(line)
    decoded[#decoded+1] = line
    if line == "scanning" then return {p="scanning"} end
    if line == "invalid" then return {p="stream", n={}, tail=true} end
    return {p="stream", n=#decoded, tail="预览"}
end}
ocr.trigger()
local function append(line)
    local f = assert(io.open(ocr.config.progressFile, "a"))
    f:write(line, "\n\n")
    f:close()
end
append(("old\n"):rep(4000) .. "latest")
tick()
assert(decoded[1] == "latest" and shown:find("1 字"))
local long = ("中"):rep(2000)
append(long)
clock = 10.9
tick()
assert(#decoded == 1)
clock = 11
tick()
assert(decoded[2] == long and shown:find("2 字"))
clock = 12
for _ = 1, 50 do tick() end
assert(#decoded == 2)
finish(0, "", "")
assert(stops == 1)
local staleTick = tick
ocr.trigger()
append("scanning")
staleTick()
assert(#decoded == 2)
for _ = 1, 50 do tick() end
assert(#decoded == 3 and shown == "⏳ 识别中…")
append("invalid")
clock = 13
tick()
append("valid")
clock = 14
tick()
assert(shown:find("5 字"))
finish(0, "", "")
ocr.config.livePreview = false
ocr.trigger()
append("stream")
tick()
assert(stops == 3)
finish(0, "", "")
assert(stops == 3)

local status, failStop, down, up, fire
local now, sent = 0, {}
local timeouts = {}
AutoPolicy.async.after = function(delay, fn)
    assert(delay == 1.5)
    local t = {fire=fn, stop=function(self) self.stopped = true end}
    timeouts[#timeouts+1] = t
    return t
end
AutoPolicy.async.cancel = function(t) if t then t:stop() end end
hs.timer.absoluteTime = function() return now end
hs.timer.doAfter = function(delay, fn)
    assert(delay == 1.0)
    fire = fn
    return {stop = function() fire = nil end}
end
Shortcuts.bind = function(id, press, release)
    if id == "dictationHistory" then return press end
    assert(id == "dictate")
    down, up = press, release
    return {enable=nop, disable=nop}
end
CapsWriterConfig = {host="localhost", port=1, statusPort=2, pingTimeout=1.5, alertTimeout=0.8, triggerButton=4, keyEnabled=true}
hs.socket = {udp = {
    server = function(port, callback)
        status = callback
        return {receive = function(self) return self end, info = function() return {localPort=port} end}
    end,
    new = function(cb)
        return {
            send = function(self, cmd, _, _, tag, onSent)
                if cmd == "STOP" and failStop then error("mock") end
                if cmd ~= "PING" then sent[#sent + 1] = cmd end
                if onSent then onSent(tag) end
                return self
            end,
            receive = function(self) cb("PONG") return self end, close = nop,
        }
    end,
}}
local opened
local settings, chained = {}, false
hs.settings = {
    get = function(k) return settings[k] end,
    set = function(k,v) settings[k] = v end,
    clear = function(k) settings[k] = nil end,
}
hs.shutdownCallback = function() chained = true end
hs.urlevent = {openURL = function(url) opened = url return true end}
local writer = require("capswriter")
writer.historyBinding()
assert(opened == "raycast://extensions/linsenwang/capswriter-history/history" and #sent == 0)
down()
assert(shown == "🎙️ 正在录音…" and sent[1] == "PRIME")
now = 100000000
up()
assert(not fire and table.concat(sent, ",") == "PRIME,UNPRIME,ORGANIZE")
sent = {}
down()
now = 850000000
up()
assert(table.concat(sent, ",") == "PRIME,UNPRIME,ORGANIZE")
assert(shown == "⏳ 正在获取整理稿…")
status("STATUS:DRAFT|⏳ 正在生成整理稿…")
assert(shown == "⏳ 正在生成整理稿…" and opts.timeout >= 35)
status("STATUS:DRAFT_DONE|✅ 已追加整理稿")
assert(shown == "✅ 已追加整理稿" and opts.timeout >= 2)
sent = {}
down()
now = 2000000000
fire()
up()
assert(table.concat(sent, ",") == "PRIME,START,STOP")
status("STATUS:PROCESSING|✨ 润色中...")
assert(shown == "✨ 润色中…" and opts.channel == "capswriter" and opts.timeout == 0.8)
status("STATUS:DONE|✅ 完成")
assert(shown == "✅ 完成" and output[#output] == "[CapsWriter] 状态更新 完成")
status("STATUS:DONE|识别失败")
assert(shown == "❌ 识别失败")
CapsWriterGamepadStart()
assert(shown == "🎙️ 正在录音…" and sent[#sent] == "PRIME")
now = now + 800000000
CapsWriterGamepadStop()
assert(sent[#sent] == "ORGANIZE")
CapsWriterGamepadStart()
CapsWriterGamepadCancel()
assert(sent[#sent] == "UNPRIME")
CapsWriterGamepadStart()
fire()
assert(shown == "🎙️ 正在录音…")
CapsWriterGamepadStop()
assert(shown == "🛑 录音结束")
CapsWriterGamepadStart()
fire()
failStop = true
CapsWriterGamepadStop()
assert(shown:find("^❌ 录音指令发送失败"))
failStop = false
assert(not writer.isCapturing())
down()
assert(writer.isCapturing())
hs.shutdownCallback()
assert(chained and sent[#sent] == "UNPRIME" and settings["capswriter.interruptedCommand"] == "UNPRIME")
fire()
hs.shutdownCallback()
assert(sent[#sent] == "STOP" and settings["capswriter.interruptedCommand"] == "STOP")
package.loaded.capswriter = nil
local count = #sent
writer = require("capswriter")
assert(not writer.isCapturing() and #sent == count + 1 and sent[#sent] == "STOP" and not next(settings))
-- 客户端无应答时，清理异步完成后才允许启动。停止后返回的旧任务不能再拉起客户端。
writer.stop()
writer.config.autoStart = true
writer.config.clientWorkDir, writer.config.clientPython = "/mock", "/mock/python"
writer.config.clientScript, writer.config.clientLog, writer.config.startTimeout = "fake.py", "log", 10
local cleanups, spawns, poll = {}, 0
AutoPolicy.async.run = function(path, args, cb)
    assert(path == "/bin/sh" and args[2]:find("lsof"))
    cleanups[#cleanups+1] = cb
end
hs.execute = function() spawns = spawns + 1 end
hs.timer.doEvery = function(_, fn) poll = fn return timer() end
-- 探测 socket 本地故障时，不得把客户端当成失联并执行清理脚本。
local function chain(self) return self end
hs.socket.udp.new = function() error("模拟创建失败") end
writer.start()
writer.stop()
hs.socket.udp.new = function() return {send=nop, receive=chain, close=nop} end
writer.start()
writer.stop()
hs.socket.udp.new = function() return {send=chain, receive=nop, close=nop} end
writer.start()
assert(timeouts[#timeouts].stopped)
timeouts[#timeouts].fire()
writer.stop()
assert(#cleanups == 0)
hs.socket.udp.new = function() return {send=chain, receive=chain, close=nop} end
local function startAndTimeOut()
    writer.start()
    assert(not timeouts[#timeouts].stopped)
    timeouts[#timeouts].fire()
end
startAndTimeOut()
writer.stop()
startAndTimeOut()
cleanups[1](0, "", "")
assert(spawns == 0 and #cleanups == 2)
cleanups[2](-1, "", "timeout")
assert(spawns == 0)
writer.stop()
startAndTimeOut()
cleanups[3](0, "", "")
assert(spawns == 1 and poll)
writer.stop()

-- 启动探测和同一时刻的按键共用一次 PING。停止后不能再发录音命令或远程指令。
local probes, jobs, mouse, lastSend = {}, {}
sent, timeouts = {}, {}
hs.socket.udp.new = function(cb)
    local socket = {
        reply = cb, receive = chain, close = function(self) self.closed = true end,
        send = function(self, cmd, _, _, tag, sentCallback)
            if cmd == "PING" then return self end
            sent[#sent+1] = cmd
            lastSend = {socket=self, tag=tag, onSent=sentCallback}
            return self
        end,
    }
    if cb then probes[#probes+1] = socket end
    return socket
end
AutoPolicy.async.run = function(path, args, cb)
    jobs[#jobs+1] = {path=path, args=args, finish=cb}
end
hs.eventtap.event.types = {otherMouseDown=1, otherMouseUp=2}
hs.eventtap.new = function(_, callback)
    local enabled = false
    mouse = function(kind)
        callback({getProperty=function() return 4 end, getType=function() return kind end})
    end
    return {
        isEnabled=function() return enabled end,
        start=function() enabled = true end,
        stop=function() enabled = false end,
    }
end
CapsWriterConfig.mouseEnabled, CapsWriterConfig.pingTimeout = true, 1.5
CapsWriterConfig.remoteEnabled, CapsWriterConfig.remoteHost = true, "mock"
CapsWriterConfig.remotePort, CapsWriterConfig.remoteTimeout = 1234, 10
CapsWriterConfig.remoteWorkDir, CapsWriterConfig.remoteService = "/mock", "mock"
poll()
assert(#probes == 0)
package.loaded.capswriter = nil
writer = require("capswriter")
mouse(1)
assert(#probes == 1 and #timeouts == 1)
writer.stop()
assert(probes[1].closed and timeouts[1].stopped)
local stopped, oldStatus = shown, status
oldStatus("STATUS:DONE|过期")
assert(shown == stopped)
writer.start()
probes[1].reply("PONG stale 9999")
timeouts[1].fire()
assert(#jobs == 0 and #sent == 0)
probes[2].reply("PONG")
assert(probes[2].closed and timeouts[2].stopped and jobs[1].path == "/usr/bin/nc")
assert(jobs[1].args[4] == "mock" and jobs[1].args[5] == "1234")
writer.stop()
writer.start()
probes[3].reply("PONG server 4567")
assert(#jobs == 2 and jobs[2].args[4] == "server" and jobs[2].args[5] == "4567")
jobs[1].finish(1, "", "")
assert(#jobs == 2)
jobs[2].finish(1, "", "")
assert(#jobs == 3 and jobs[3].path == "/usr/bin/ssh")
writer.stop()
writer.start()
probes[4].reply("PONG")
assert(#jobs == 3)  -- SSH 仍在执行，不应重复启动远程服务。
writer.stop()
stopped = shown
jobs[3].finish(0, "READY", "")
assert(shown == stopped)

-- 松键先于探测返回时不应补录。其他来源的松键也不能中断已开始的录音。
writer.config.remoteEnabled = false
writer.start()
mouse(1)
mouse(2)
probes[5].reply("PONG")
assert(#sent == 0)
down()
fire()
mouse(1)
mouse(2)
probes[6].reply("PONG")
mouse(2)
assert(table.concat(sent, ",") == "PRIME,START")
up()
mouse(1)
probes[7].reply("PONG")
assert(writer.isCapturing())
writer.stop()
assert(not writer.isCapturing() and table.concat(sent, ",") == "PRIME,START,STOP,START,STOP")
-- UDP close 会丢弃待发送的包，停用时等 STOP 发出再关套接字。超时也要回收。
assert(not lastSend.socket.closed)
lastSend.onSent(lastSend.tag)
assert(lastSend.socket.closed and timeouts[#timeouts].stopped)
writer.start()
down()
writer.stop()
assert(sent[#sent] == "UNPRIME" and not lastSend.socket.closed)
timeouts[#timeouts].fire()
assert(lastSend.socket.closed)
lastSend.onSent(lastSend.tag)

-- 加载时 PING 丢失，长按开始时客户端已经上线，旧超时不能再触发清理。
writer.config.autoStart = true
sent = {}
local jobCount = #jobs
writer.start()
local previous, deadline = probes[#probes], timeouts[#timeouts]
now = now + 200000000
down()
now = now + 1050000000
fire()
assert(previous.closed and deadline.stopped and previous ~= probes[#probes])
probes[#probes].reply("PONG")
local start = lastSend
previous.reply("PONG")
deadline.fire()
up()
writer.stop()
writer.stop()
assert(#jobs == jobCount and table.concat(sent, ",") == "PRIME,START,STOP")
-- 刚松开就停用，迟到的 START 发送回调不能提前关闭仍在发送 STOP 的 socket。
start.onSent(start.tag)
assert(not lastSend.socket.closed)
lastSend.onSent(lastSend.tag)
assert(lastSend.socket.closed and timeouts[#timeouts].stopped)

-- 绑定重试的回调即使已入队，也不能在停止后重新监听。
local binds, released = 0, 0
hs.socket.udp.server = function()
    binds = binds + 1
    return {
        receive=function(self) if binds == 1 then return self end end,
        info=function() return {localPort=0} end,
        close=function() released = released + 1 end,
    }
end
writer.start()
poll()
assert(binds == 2 and released == 2)
writer.stop()
poll()
assert(binds == 2)
originalPrint("feedback OK")
