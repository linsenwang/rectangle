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

local status, failStop, down, up, fire
local now, sent = 0, {}
hs.timer.absoluteTime = function() return now end
hs.timer.doAfter = function(_, fn)
    fire = fn
    return {stop = function() fire = nil end}
end
Shortcuts.bind = function(id, press, release)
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
require("capswriter")
down()
now = 100000000
up()
assert(not fire and table.concat(sent, ",") == "ORGANIZE")
down()
now = 400000000
fire()
up()
assert(table.concat(sent, ",") == "ORGANIZE,START,STOP")
status("STATUS:PROCESSING|✨ 润色中...")
assert(shown == "✨ 润色中…" and opts.channel == "capswriter" and opts.timeout == 0.8)
status("STATUS:DONE|✅ 完成")
assert(shown == "✅ 完成" and output[#output] == "[CapsWriter] 状态更新 完成")
status("STATUS:DONE|识别失败")
assert(shown == "❌ 识别失败")
CapsWriterGamepadStart()
assert(shown == "🎙️ 录音开始")
CapsWriterGamepadStop()
assert(shown == "🛑 录音结束")
CapsWriterGamepadStart()
failStop = true
CapsWriterGamepadStop()
assert(shown:find("^❌ 录音指令发送失败"))
originalPrint("feedback OK")
