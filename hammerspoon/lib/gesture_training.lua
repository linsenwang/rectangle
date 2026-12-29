-- 只在本机保存归一化轨迹。合并写入，避免在鼠标事件回调中写偏好设置。
local Learning=require("gesture_learning")
local M={}
local function name(source,key) return "rectangle.gestures.v1."..source.."."..key end

function M.new()
    local dirty,timer={}
    local function flush()
        if timer then timer:stop() timer=nil end
        for k,list in pairs(dirty) do
            if list then hs.settings.set(k,list) else hs.settings.clear(k) end
        end
        dirty={}
    end
    local function save(source,key,list)
        -- 清除时覆盖同一组的待写入样本，由 clear 立即落盘。
        dirty[name(source,key)]=list or false
        if list and not timer then timer=hs.timer.doAfter(0.25,flush) end
    end
    local model=Learning.new(function(source,key) return hs.settings.get(name(source,key)) end,save)
    local function recognize(path,minSize,source)
        return model.recognize(path,minSize,source,hs.timer.absoluteTime()/1e9)
    end
    local function resetSession()
        model.resetSession()
        flush()
    end
    local function clear(...)
        local ok,err=model.clear(...)
        if not ok then return false,err end
        return pcall(flush)
    end
    return {recognize=recognize,resetSession=resetSession,clear=clear,count=model.count}
end
return M
