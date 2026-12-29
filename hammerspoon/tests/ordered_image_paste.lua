-- 用弱引用检查正常完成、取消和失败后原图都可回收。
package.path = "./lib/?.lua;" .. package.path
local pending, sent, writes, fail = nil, 0, 0, false
local images = setmetatable({}, {__mode="v"})
local function nop() end
hs = {
    timer = {doAfter = function(_, fn)
        pending = fn
        return {stop = function() pending = nil end}
    end},
    pasteboard = {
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
            return true
        end,
    },
    eventtap = {keyStroke = function() sent = sent + 1 end},
}
Shortcuts = {bind=nop, get=function() return {label="paste"} end}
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
fail = true
paste.run()
released(2)
