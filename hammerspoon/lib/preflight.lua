-- 用当前 Hammerspoon 的 Lua 解析配置，只编译，不执行。
local M = {}
local Feedback = require("feedback")
local log = Feedback.logger("Preflight")

function M.check()
    local errors, files = {}, {"init.lua"}
    local root = hs.configdir .. "/"
    local ok, err = pcall(function()
        for name in hs.fs.dir(root .. "lib") do
            if name:match("%.lua$") then
                files[#files + 1] = "lib/" .. name
            end
        end
    end)
    if not ok then errors[#errors + 1] = tostring(err) end
    table.sort(files)
    for _, file in ipairs(files) do
        local chunk, problem = loadfile(root .. file, "t")
        if not chunk then
            if problem:sub(1, #root) == root then problem = problem:sub(#root + 1) end
            errors[#errors + 1] = problem
        end
    end
    return errors
end

-- 弹出错误详情（非空才弹），完整内容同时写进控制台
function M.report(problems, title)
    if not problems or #problems == 0 then
        return
    end

    local shown = problems
    local extra = ""
    if #problems > 8 then
        shown = {}
        for i = 1, 8 do
            shown[i] = problems[i]
        end
        extra = string.format("\n…还有 %d 项，详见控制台", #problems - 8)
    end

    local detail = table.concat(shown, "\n") .. extra
    log("配置检查失败 %d 项\n%s", #problems, table.concat(problems, "\n"))
    local message = title or "配置检查失败"

    if hs.dialog and hs.dialog.blockAlert then
        hs.dialog.blockAlert(Feedback.text("❌", message), detail, "知道了")
    else
        Feedback.show("❌", message, { detail = problems[1], timeout = 10 })
    end
end

return M
