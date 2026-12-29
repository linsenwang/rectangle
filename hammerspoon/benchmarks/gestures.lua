-- 同一输入跑五轮，计进程 CPU 时间中位数。样本只保存在本进程中。
package.path = (arg[1] or "lib") .. "/?.lua;" .. package.path
local Contacts = require("touch_contacts")
local Shapes = require("gesture_recognizer")
local Learning = require("gesture_learning")

local function measure(name, replay)
    local times = {}
    for i = 1, 5 do
        collectgarbage("collect")
        local start = os.clock()
        replay()
        times[i] = (os.clock() - start) * 1000
    end
    table.sort(times)
    print(("%s  %.1f ms"):format(name, times[3]))
end

local touches = {}
for i = 1, 3 do
    touches[i] = {identity=i, type="indirect", device="pad", phase="moved",
        normalizedPosition={x=i/5, y=0.5}}
end
measure("三指移动 300000 帧", function()
    local contacts = Contacts.new()
    for i = 1, 300000 do contacts.update(touches, i) end
    local frame = assert(contacts.current(300000))
    assert(frame.valid and frame.count == 3)
end)

local function fold(y1, x2, y2)
    return {{x=100,y=y1}, {x=0,y=0}, {x=x2,y=y2}}
end
local stroke = fold(0, 90, 0)
measure("识别折返 10000 笔", function()
    for _ = 1, 10000 do assert(Shapes.recognize(stroke, 30) == "close") end
end)

local function learn()
    local saved = {}
    local samples = Learning.new(
        function(_, key) return saved[key] end,
        function(_, key, list) saved[key] = list end)
    for a = -15, 15, 5 do
        for b = -15, 15, 5 do
            for _, x in ipairs({20, 50, 90, 170, 300}) do
                assert(samples.recognize(fold(a,x,b), 30, "mouse", 90) == "close")
            end
        end
    end
    assert(samples.count("mouse", "close") == 50)
end
measure("学习折返 245 笔", learn)

-- 单独计数，避免包装函数影响耗时。学习模块加载时会绑定距离函数。
local calls, difference = 0, Shapes.difference
Shapes.difference = function(a, b)
    calls = calls + 1
    return difference(a,b)
end
package.loaded.gesture_learning = nil
Learning = require("gesture_learning")
learn()
print(("学习样本距离计算  %d 次"):format(calls))
