-- 只在本机保存归一化轨迹。合并写入，避免在鼠标事件回调中写偏好设置。
local Learning=require("gesture_learning")
local M={}
local function name(source,key) return "rectangle.gestures.v1."..source.."."..key end

function M.new()
    local dirty,timer={}
    local generation=0
    local function flush()
        if timer then timer:stop() timer=nil end
        for k,list in pairs(dirty) do
            if list then hs.settings.set(k,list) else hs.settings.clear(k) end
            dirty[k]=nil
        end
    end
    local function flushPending()
        -- 偏好写入异常不能让调用方的 BTT 定时器退出。显式 clear 仍向调用者报告错误。
        if next(dirty) and not pcall(flush) then
            print("[Gestures] 本机手势样本保存失败，将在下次写入时重试")
        end
    end
    local function save(source,key,list)
        -- 清除时覆盖同一组的待写入样本，由 clear 立即落盘。
        dirty[name(source,key)]=list or false
        if list and not timer then
            generation=generation+1
            local batch=generation
            timer=hs.timer.doAfter(0.25,function()
                if timer and generation==batch then flushPending() end
            end)
        end
    end
    local model=Learning.new(function(source,key) return hs.settings.get(name(source,key)) end,save)
    local function recognize(path,minSize,source)
        return model.recognize(path,minSize,source,hs.timer.absoluteTime()/1e9)
    end
    local function resetSession(inMouseEvent)
        model.resetSession()
        -- 按键回调先于定时检查发现 BTT 时，沿用已有写入定时器。
        if not inMouseEvent then flushPending() end
    end
    local function clear(...)
        local ok,err=model.clear(...)
        if not ok then return false,err end
        return pcall(flush)
    end
    return {recognize=recognize,resetSession=resetSession,clear=clear,count=model.count}
end
return M
