-- 在焦点窗口修正安装后包裹公共查询，保留所有返回值和原有错误。
-- 关闭时恢复原函数，不覆盖其他模块后来安装的包装。
if not Performance then return end
local hooks = {}
for _, name in ipairs({"allWindows", "orderedWindows", "get", "focusedWindow"}) do
    local query = hs.window[name]
    if type(query) == "function" then
        hooks[name] = {original=query, measured=function(...)
            return Performance.measure("window", name, query, ...)
        end}
    end
end

function Performance.updateWindowHooks()
    local enabled = Performance.isEnabled()
    for name, hook in pairs(hooks) do
        if enabled and hs.window[name] == hook.original then
            hs.window[name] = hook.measured
        elseif not enabled and hs.window[name] == hook.measured then
            hs.window[name] = hook.original
        end
    end
end
Performance.updateWindowHooks()
