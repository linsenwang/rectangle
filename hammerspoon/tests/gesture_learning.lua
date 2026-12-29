package.path="./lib/?.lua;"..package.path
local shapes=require("gesture_recognizer")
local comparisons,difference=0,shapes.difference
shapes.difference=function(a,b)
    comparisons=comparisons+1
    return difference(a,b)
end
local Learning=require("gesture_learning")
local function path(...)
    local p,v={}, {...}
    for i=1,#v,2 do p[#p+1]={x=v[i],y=v[i+1]} end
    return p
end
local function fold(h)
    return path(100,100*h,0,0,100,100*h)
end
local function create(storage)
    return Learning.new(function(source,key) return storage[source..key] end,
        function(source,key,list) storage[source..key]=list end)
end

-- 从同一条长线折回 12 到 900 点，包含回程比去程还长的情况。
local storage={}
local model=create(storage)
for i,b in ipairs({12,15,30,61,120,250,399,401,630,900}) do
    assert(model.recognize(path(400,0,0,0,b,0),30,"mouse",i)=="close")
    assert(model.recognize(path(0,400,0,0,0,b),30,"mouse",i)=="switch")
    assert(model.recognize(path(0,0,0,400,0,400-b),30,"mouse",i)=="cmdClick")
end
local n=model.count("mouse","close")
assert(n>=3 and n<10)
comparisons=0
for i=1,100 do model.recognize(path(400,0,0,0,399,0),30,"mouse",10+i) end
assert(model.count("mouse","close")==n)
assert(comparisons<=100*n, "同一笔识别和去重应共用一轮近邻比较")
assert(storage.mouseclose[1].balance<0.04)
assert(storage.mouseclose[n].balance>0.6)
for _,points in ipairs({
    path(400,0,0,0),path(400,0,0,0,7,0),path(400,0,0,0,12,28),
    path(0,0,400,0,0,0),path(400,0,0,0,230,0,30,0),path(10,0,0,0,10,0)
}) do
    assert(not model.recognize(points,30,"mouse",111),"单向拖动、抖动或多次反转不能执行动作")
end

-- 原始规则认不出的轨迹，先从两种近邻获得支持，稳定重复后成为另一条新轨迹的近邻。
model=create({})
local function draw(h,now,source) return model.recognize(fold(h),30,source or "mouse",now) end
assert(not shapes.recognize(fold(0.37),30))
assert(draw(0.16,1)=="close" and draw(0.26,2)=="close")
assert(not draw(0.46,3))
assert(draw(0.37,10)=="close" and draw(0.37,11)=="close")
assert(model.count("mouse","close")==2)
assert(draw(0.37,12)=="close" and model.count("mouse","close")==3)
assert(draw(0.46,13)=="close")
assert(not draw(0.46,14,"trackpad"))
assert(not draw(0.56,15))

-- 漏识别后重复画对。超时、跨设备及单次重试均不够，三次独立重试后生效。
storage={}
model=create(storage)
for i=1,4 do
    assert(not draw(0.41,i*10))
    assert(draw(0.12,i*10+4)=="close")
    assert(not draw(0.41,i*10+5))
    assert(draw(0.12,i*10+6,"trackpad")=="close")
end
for i=1,3 do
    assert(not draw(0.41,50+i*3))
    assert(draw(0.12,51+i*3)=="close")
end
assert(draw(0.41,70)=="close")
model=create(storage)
assert(draw(0.41,71)=="close" and not draw(0.41,72,"trackpad"))
model.clear()
assert(not next(storage) and not draw(0.41,73))
assert(draw(0,74)=="close")

-- 清除另一设备或动作不打断重试学习；清除目标动作同时移除其候选和上次漏识别。
local original=model
model=create({})
for i=1,3 do
    assert(not draw(0.41,2*i))
    assert(model.clear("trackpad"))
    assert(model.clear("mouse","switch"))
    assert(draw(0.12,2*i+1)=="close")
end
assert(draw(0.41,8)=="close")
assert(model.clear("mouse","close"))
for i=1,2 do
    assert(not draw(0.41,10+2*i))
    assert(draw(0.12,11+2*i)=="close")
end
assert(not draw(0.41,16))
assert(model.clear("mouse","close"))
assert(draw(0.12,17)=="close")
for i=1,2 do
    assert(not draw(0.41,18+2*i))
    assert(draw(0.12,19+2*i)=="close")
end
assert(not draw(0.41,24))
model=original

-- 去程很长时，极短回程和较明显的回程归一化后几乎相同，也应能通过重试学会。
local short=create({})
for i=1,3 do
    assert(not short.recognize(path(400,0,0,0,9,0),30,"mouse",2*i))
    assert(short.recognize(path(400,0,0,0,16,0),30,"mouse",2*i+1)=="close")
end
assert(short.recognize(path(400,0,0,0,9,0),30,"mouse",8)=="close")
assert(not short.recognize(path(400,0,0,0,4,0),30,"mouse",9))

-- 两个字母继续以原模板为起点。
assert(model.recognize(path(0,0,100,0,0,100,100,100),30,"mouse",75)=="z")
assert(model.recognize(path(0,0,0,100,50,97,77,80,87,50,77,20,50,3,0,0),30,"mouse",76)=="d")
assert(model.count("mouse","z")==1 and model.count("mouse","d")==1)
assert(create({mouseclose={false,{path={}}}}).count("mouse","close")==0)
local malformed=shapes.analyze(fold(0.1),30).features.close
malformed.retried="false"
assert(create({mouseclose={malformed}}).count("mouse","close")==0)
malformed.retried=false
malformed.path[1].x=0/0
assert(create({mouseclose={malformed}}).count("mouse","close")==0)

-- 鼠标和触控板可能都用右键并移动指针，根据两指触点分开记录。
local session=require("gesture_session").new({drawings=true,drawButton=1,minSize=30},nil,
    function(points,size,source) return model.recognize(points,size,source,80) end)
local function line()
    session.mouse("down",1,0.01,{x=400,y=0})
    session.mouse("drag",1,0.05,{x=0,y=0})
    local _,action=session.mouse("up",1,0.10,{x=20,y=0})
    assert(action=="close")
end
line()
assert(model.count("mouse","close")==2 and model.count("trackpad","close")==0)
session.reset()
local touches={}
for i=1,2 do touches[i]={type="indirect",device="pad",identity=i,phase="began",
    normalizedPosition={x=i*0.1,y=0.5}} end
session.touches(touches,0)
line()
assert(model.count("trackpad","close")==1)

-- 偏好设置延迟写入，切换 BTT 前要落盘，重置时清掉旧数据。
local saved,callback={},nil
hs={settings={
    get=function(k) return saved[k] end,set=function(k,v) saved[k]=v end,
    clear=function(k) saved[k]=nil end
},timer={
    absoluteTime=function() return 2e9 end,
    doAfter=function(_,fn) callback=fn return {stop=function() callback=nil end} end
}}
local training=require("gesture_training").new()
assert(training.recognize(fold(0.15),30,"mouse")=="close")
assert(callback and not next(saved))
local scheduled=callback
training.resetSession(true)
assert(callback==scheduled and not next(saved),"事件回调中的暂停不能同步写偏好设置")
training.resetSession()
assert(not callback and next(saved))
assert(training.recognize(fold(0.15),30,"trackpad")=="close")
local nextBatch=callback
scheduled()
assert(callback==nextBatch and not saved["rectangle.gestures.v1.trackpad.close"],
    "已入队的旧回调不能提前写入和停止新批次")
nextBatch()
assert(not callback and saved["rectangle.gestures.v1.trackpad.close"])
training=require("gesture_training").new()
assert(training.count("mouse","close")==1)
training.clear()
assert(not callback and not next(saved))

-- 仅清一组时覆盖待写入的旧值，同时保留其他待写入的动作和设备。
local function reload() return require("gesture_training").new() end
local tasks={
    close=fold(0.15), switch=path(0,400,0,0,0,380), cmdClick=path(0,0,0,400,0,20),
    d=path(0,0,0,100,50,97,77,80,87,50,77,20,50,3,0,0),
    z=path(0,0,100,0,0,100,100,100),
}
for key,points in pairs(tasks) do
    assert(training.recognize(points,30,"mouse")==key)
    assert(training.recognize(points,30,"trackpad")==key)
end
local pending=assert(callback)
local function invalid(...)
    local ok,err=training.clear(...)
    assert(ok==false and type(err)=="string" and #err>0)
    assert(callback==pending and not next(saved))
    assert(training.count("mouse","close")==1 and training.count("trackpad","close")==1)
end
invalid(nil)
invalid(nil,"close")
invalid("mouse",nil)
invalid("touch")
invalid("trackpad","invalid")
invalid("mouse","close","extra")
assert(training.clear("mouse","close") and not callback)
pending() -- 即使延迟回调残留，也不能恢复已清除的数据。
training=reload()
for key in pairs(tasks) do
    assert(training.count("mouse",key)==(key=="close" and 0 or 1))
    assert(training.count("trackpad",key)==1)
end
assert(training.clear("trackpad"))
training=reload()
for key in pairs(tasks) do
    assert(training.count("trackpad",key)==0)
    assert(training.count("mouse",key)==(key=="close" and 0 or 1))
end
assert(training.clear() and not callback and not next(saved))

-- 偏好设置写入失败时向调用者报告，之后可再次清除。
assert(training.recognize(fold(0.15),30,"mouse")=="close")
training.resetSession()
local clearSetting=hs.settings.clear
hs.settings.clear=function() error("clear failed") end
local ok,err=training.clear("mouse","close")
assert(ok==false and err:find("clear failed",1,true))
hs.settings.clear=clearSetting
assert(training.clear("mouse","close") and not next(saved))

-- 后台写入失败不能中断 BTT 轮询。保留待写样本，偏好设置恢复后可继续保存。
local setSetting=hs.settings.set
hs.settings.set=function() error("save failed") end
assert(training.recognize(fold(0.15),30,"mouse")=="close")
assert(pcall(callback) and not callback and not next(saved))
assert(pcall(training.resetSession) and not next(saved))
hs.settings.set=setSetting
training.resetSession()
assert(reload().count("mouse","close")==1)

-- 覆盖多种不同斜率、折返位置，存满后仍然限制每个动作的空间。
local full=create({})
comparisons=0
for a=-15,15,5 do
    for b=-15,15,5 do
        for _,c in ipairs({20,50,90,170,300}) do
            assert(full.recognize(path(100,a,0,0,c,b),30,"mouse",90)=="close")
        end
    end
end
assert(full.count("mouse","close")==50)
assert(full.count("trackpad","close")==0)
-- 每笔最多比较 50 个近邻一轮，另有新样本与至多 49 个旧样本之间的库内比较。
-- 初次满额时允许完整计算 50×49/2 对；之后不能重复全量计算。
assert(comparisons <= 245*100 + 1225)
