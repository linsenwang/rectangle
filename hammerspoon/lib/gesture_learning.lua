-- 内置规则提供种子。重复出现且有近邻支持的画法可以成为新的参照。
local shapes = require("gesture_recognizer")
local M = {}
local actions = {"close","cmdClick","switch","d","z"}
local limit = 50
local difference = shapes.difference

local function valid(t,key)
    if type(t)~="table" or type(t.path)~="table" or #t.path~=shapes.samples then return false end
    if key=="d" or key=="z" then
        if t.balance~=nil then return false end
    elseif type(t.balance)~="number" or not (t.balance>0 and t.balance<1) then return false end
    for i=1,shapes.samples do
        local p=t.path[i]
        if type(p)~="table" or type(p.x)~="number" or type(p.y)~="number"
            or math.abs(p.x)>1 or math.abs(p.y)>1 then return false end
    end
    return true
end

-- 样本不取平均。满额时只在新画法能增加覆盖范围时替换最相似的一对中的一个。
local function insert(list, sample)
    local nearest,index=math.huge,nil
    for i,t in ipairs(list) do
        local d=difference(t,sample)
        if d<nearest then nearest,index=d,i end
    end
    if nearest<0.012 then
        -- 同一形状在不同跨度下可能只有短回程那次未通过抗抖检查。
        if not sample.retried or list[index].retried then return false end
        list[index]=sample
        return true
    end
    if #list==limit then
        local remove
        for i=1,#list-1 do
            for j=i+1,#list do
                local d=difference(list[i],list[j])
                if d<nearest then nearest,remove=d,i end
            end
        end
        if not remove then return false end
        table.remove(list,remove)
    end
    list[#list+1]=sample
    return true
end

-- 两个不同的近邻共同支持，或与多次重试确认的轨迹高度接近。冲突时不猜。
local function match(lists,drawing)
    local best,score,second=nil,math.huge,math.huge
    for key,feature in pairs(drawing.features) do
        local radius=key=="close" and 0.065 or 0.09
        local nearest,support=math.huge,0
        for _,sample in ipairs(lists[key]) do
            local err=difference(feature,sample)
            if err<radius then
                nearest=math.min(nearest,err)
                support=support+((sample.retried and err<0.03) and 2 or 1)
            end
        end
        if support>=2 then
            if nearest<score then
                best,score,second=key,nearest,score
            else
                second=math.min(second,nearest)
            end
        end
    end
    if best and (second-score<0.025 or (drawing.action and best~=drawing.action)) then
        return nil,true
    end
    return drawing.action or best,false,best
end

function M.new(read,write)
    local store,previous,candidates={},nil,{}
    for _,source in ipairs({"mouse","trackpad"}) do
        store[source]={}
        for _,key in ipairs(actions) do
            local list,raw={},read(source,key)
            if type(raw)=="table" then
                for i=1,math.min(limit,#raw) do
                    if valid(raw[i],key) then list[#list+1]=raw[i] end
                end
            end
            store[source][key]=list
        end
    end

    local function remember(source,key,sample)
        local list=store[source][key]
        if insert(list,sample) then write(source,key,list) end
    end

    -- 候选只暂存在内存，不能参与判定。多次相近的观测才晋升，单次重试不会改规则。
    local function observe(source,key,sample,retried)
        for i,c in ipairs(candidates) do
            if c.source==source and c.key==key and c.retried==retried and difference(c.sample,sample)<0.03 then
                c.count=c.count+1
                if c.count >= (key=="close" and 3 or 2) then
                    table.remove(candidates,i)
                    c.sample.retried=retried
                    remember(source,key,c.sample)
                end
                return
            end
        end
        if #candidates>=24 then table.remove(candidates,1) end
        candidates[#candidates+1]={source=source,key=key,sample=sample,retried=retried,count=1}
    end

    local function recognize(points,minSize,source,now)
        local prev=previous
        previous=nil
        local drawing=shapes.analyze(points,minSize)
        if not drawing then return end
        local result,ambiguous,learned=match(store[source],drawing)
        if ambiguous then return end
        if not result then
            previous={source=source,at=now,features=drawing.features}
            return
        end
        local sample=drawing.features[result]
        if drawing.confident then
            remember(source,result,sample)
            -- 仅可靠的内置手势可以给紧邻的漏识别轨迹提供重试证据，不补发动作。
            if prev and prev.source==source and now-prev.at<=2.5 then
                local missed=prev.features[result]
                if missed and difference(missed,sample)<0.115 then
                    observe(source,result,missed,true)
                end
            end
        elseif learned then
            observe(source,result,sample,false)
        end
        return result
    end

    local function resetSession()
        previous,candidates=nil,{}
    end
    local function clear()
        resetSession()
        for source,lists in pairs(store) do
            for key in pairs(lists) do
                lists[key]={}
                write(source,key,nil)
            end
        end
    end
    local function count(source,key) return #store[source][key] end
    return {recognize=recognize,resetSession=resetSession,clear=clear,count=count}
end
return M
