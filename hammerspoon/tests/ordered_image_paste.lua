-- 用弱引用检查正常完成、取消和失败后原图都可回收。
package.path = "./lib/?.lua;" .. package.path
local pending, sent, writes, fail = nil, 0, 0, false
local revision, keyError = 0, false
local images = setmetatable({}, {__mode="v"})
local function nop() end
local window, pid = 42, 9
local app = {pid=function() return pid end,
    focusedWindow=function() return {id=function() return window end} end}
hs = {
    application = {frontmostApplication = function() return app end},
    timer = {doAfter = function(_, fn)
        pending = fn
        return {stop = function() pending = nil end}
    end},
    pasteboard = {
        changeCount = function() return revision end,
        readURL = nop,
        readImage = function()
            images[1], images[2] = {id=1}, {id=2}
            return {images[1], images[2]}
        end,
        writeObjects = function(objects)
            writes = writes + 1
            if #objects == 2 then
                assert(objects[1].id == 1 and objects[2].id == 2)
            else
                assert(objects[1].id == sent + 1)
                if fail then return false end
            end
            revision = revision + 1
            return true
        end,
    },
    eventtap = {keyStroke = function(_, key, delay, target)
        assert(key=="v" and delay==0 and target==app)
        if keyError then error("按键发送失败") end
        sent = sent + 1
    end},
}
Shortcuts = {bind=nop, get=function() return {label="paste"} end}
local shutdowns=0
hs.shutdownCallback=function() shutdowns=shutdowns+1 end
local paste = require("ordered_image_paste")
paste.config.showAlert = false
local function released(count)
    assert(not pending and writes == count)
    collectgarbage("collect")
    assert(not next(images))
    writes, sent = 0, 0
end
paste.run()
while pending do pending() end
assert(sent == 2)
released(3)
paste.run()
paste.cancel()
released(2)
-- 首张写入失败，原剪贴板未变，禁止再写一次剥掉其他格式。第二张失败仍要还原。
fail = true
paste.run()
released(1)
fail = false
paste.run()
pending()
fail = true
pending()
assert(sent == 1)
released(3)
fail = false

-- 提示绘制可能比复制操作慢。首张写入前再查一次，失败也不可认领其他应用的新版本。
paste.config.showAlert = true
Alert = {show=function()
    revision=revision+1
    Alert.show=nop
end}
paste.run()
released(0)
paste.config.showAlert = false
local writeObjects = hs.pasteboard.writeObjects
hs.pasteboard.writeObjects = function()
    writes=writes+1
    revision=revision+1
    return false
end
paste.run()
released(1)
-- 写入成功到读取版本之间也可能有人复制。此时不能把新版本用于发送或还原。
hs.pasteboard.writeObjects = function(items)
    assert(writeObjects(items))
    revision=revision+1
    return true
end
paste.run()
assert(sent==0)
released(1)
hs.pasteboard.writeObjects = writeObjects
-- 重载后计时器不会再触发，仍需还原多图并转交其他退出回调。
paste.run()
local abandoned = pending
hs.shutdownCallback()
abandoned()
assert(shutdowns==1 and sent==0)
released(2)

-- 取消后立即重开，旧批次的等待回调不能发送按键或推进下一张。
paste.run()
local lateSettle = pending
paste.cancel()
released(2)
paste.run()
local first = pending
lateSettle()
assert(pending == first and sent == 0)
pending()
local lateStep = pending
paste.cancel()
assert(sent == 1)
released(2)
paste.run()
first = pending
lateStep()
assert(pending == first and writes == 1)
paste.cancel()
released(2)

-- 第一张发送前切到同应用的另一窗口，或两张之间切换进程。停止并恢复原图。
paste.run()
window = 43
pending()
assert(sent == 0)
released(2)
paste.run()
pending()
pid = 10
pending()
assert(sent == 1)
released(2)
paste.run()
window = nil
pending()
assert(sent == 0)
released(2)
paste.run()
released(0)
window = 42

-- 期间用户又复制了内容，不能误贴，也不能覆盖新的剪贴板。
paste.run()
revision = revision + 1
pending()
assert(sent == 0)
released(1)
paste.run()
pending()
revision = revision + 1
pending()
assert(sent == 1)
released(1)
paste.run()
revision = revision + 1
paste.cancel()
released(1)

-- 发送按键异常也必须收尾，下次触发可立即重试。
keyError = true
paste.run()
pending()
assert(sent == 0)
released(2)
keyError = false
paste.config.restoreClipboard = false
paste.run()
while pending do pending() end
assert(sent == 2)
released(2)

-- 大图读取期间剪贴板也可能被改写，第一张都不能再写入。
local readImage = hs.pasteboard.readImage
hs.pasteboard.readImage = function()
    window = 77
    return readImage()
end
paste.run()
released(0)
hs.pasteboard.readImage = function()
    revision = revision + 1
    return readImage()
end
paste.run()
released(0)
hs.pasteboard.readImage = function() error("模拟读取失败") end
paste.run()
released(0)
hs.pasteboard.readImage = readImage
paste.config.restoreClipboard = true
paste.run()
local changeCount = hs.pasteboard.changeCount
hs.pasteboard.changeCount = function() error("模拟剪贴板不可用") end
pending()
released(1)
hs.pasteboard.changeCount = changeCount

-- 混合 URL 只粘贴图片。还原时需保留无关文件和网页链接的顺序。
hs.pasteboard.readURL = function()
    return {
        {filePath="/tmp/一 #.JPG"}, {url="https://example.org/"},
        {filePath="/tmp/readme.txt"}, {filePath="/tmp/end.svg"},
    }
end
local captured = {}
hs.pasteboard.writeObjects = function(objects)
    captured[#captured + 1] = objects
    revision = revision + 1
    return true
end
paste.run()
while pending do pending() end
assert(sent == 2 and #captured == 3)
assert(captured[1][1].url == "file:///tmp/%E4%B8%80%20%23.JPG")
assert(captured[2][1].url == "file:///tmp/end.svg")
local restored = captured[3]
assert(#restored == 4 and restored[1].url == captured[1][1].url and restored[2].url == "https://example.org/")
assert(restored[3].url == "file:///tmp/readme.txt" and restored[4].url == captured[2][1].url)

-- readURL 也可能直接返回 URL 字符串。网页图片仍不作为本机文件粘贴。
captured, sent = {}, 0
hs.pasteboard.readURL = function()
    return {"file:///tmp/a%20b.jpg", "https://example.org/photo.png", {url="file:///tmp/c.PNG"}}
end
paste.run()
while pending do pending() end
assert(sent == 2 and #captured == 3)
assert(captured[1][1].url == "file:///tmp/a%20b.jpg" and captured[2][1].url == "file:///tmp/c.PNG")
assert(#captured[3] == 3 and captured[3][2].url == "https://example.org/photo.png")

local shown
paste.config.showAlert = true
Alert = {show = function(message) shown = message end}
hs.pasteboard.writeObjects = function(objects)
    if #objects ~= 1 then return false end
    revision=revision+1
    return true
end
paste.run()
while pending do pending() end
assert(shown:find("剪贴板还原失败"))
