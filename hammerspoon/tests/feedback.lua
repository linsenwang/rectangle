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
hs = {
    timer = {new = timer, secondsSinceEpoch = function() return 1 end},
    eventtap = {keyStroke = nop, new = nop, event = {types={}, properties={}}},
    allowAppleScript = nop,
}
Shortcuts = {get = function(id) return {label = id} end, bind = nop}
AutoPolicy = {async = {run = function(_, _, cb) finish = cb end, after = immediate, cancel = nop}}

hs.alert = {defaultStyle = {textSize = 20}}
hs.screen = {mainScreen = function() return {fullFrame = function() return {w=200} end} end}
assert(Feedback.preview("中文预览测试", 160) == "中文预览…")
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
assert(shown == "✅ 已粘贴\n中文" and not table.concat(output):find("中文"))
ocr.trigger()
finish(1, "", "连接失败\n请重试")
assert(shown == "❌ 识别失败\n连接失败 请重试")

-- 大型 JSONL 从末尾读取，节流期间不再解码；末行超过一个块时仍要读完整。
local tick, clock, decoded = nil, 10, {}
hs.timer.new = function(_, fn) tick = fn return timer() end
hs.timer.secondsSinceEpoch = function() return clock end
hs.json = {decode = function(line)
    decoded[#decoded+1] = line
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
finish(0, "", "")

local status, failStop, down, up, fire
local now, sent = 0, {}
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
CapsWriterConfig = {host="localhost", port=1, statusPort=2, alertTimeout=0.8, triggerButton=4, keyEnabled=true}
hs.socket = {udp = {
    server = function(port, callback)
        status = callback
        return {receive = function(self) return self end, info = function() return {localPort=port} end}
    end,
    new = function(cb)
        return {
            send = function(_, cmd)
                if cmd == "STOP" and failStop then error("mock") end
                if cmd ~= "PING" then sent[#sent + 1] = cmd end
            end,
            receive = function() cb("PONG") end, close = nop,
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
hs.socket.udp.new = function() error("模拟无应答") end
AutoPolicy.async.run = function(path, args, cb)
    assert(path == "/bin/sh" and args[2]:find("lsof"))
    cleanups[#cleanups+1] = cb
end
hs.execute = function() spawns = spawns + 1 end
hs.timer.doEvery = function(_, fn) poll = fn return timer() end
writer.start()
writer.stop()
writer.start()
cleanups[1](0, "", "")
assert(spawns == 0 and #cleanups == 2)
cleanups[2](-1, "", "timeout")
assert(spawns == 0)
writer.stop()
writer.start()
cleanups[3](0, "", "")
assert(spawns == 1 and poll)
writer.stop()
originalPrint("feedback OK")
