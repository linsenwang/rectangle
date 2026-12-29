-- 顶部先给结果或动作，长预览和错误原因另起一行。
-- 控制台独立记录事件和参数，避免验证码、识别正文等进入日志。
local M = {}

-- 插拔期间 hs.mouse.getCurrentScreen 和 screen:frame 都可能因主屏消失而抛错。
local function pointerFrame(fallback)
    local display = hs.mouse.getCurrentScreen() or (fallback or hs.screen.mainScreen)()
    return display and display:frame()
end

function M.pointerFrame(fallback)
    local ok, frame = pcall(pointerFrame, fallback)
    if ok and frame and frame.w > 0 and frame.h > 0 then return frame end
end

function M.text(icon, message, detail)
    local text = icon and (icon .. " " .. message) or message
    if detail and detail ~= "" then return text .. "\n" .. detail end
    return text
end

function M.show(icon, message, opts)
    opts = opts or {}
    local text = M.text(icon, message, opts.detail)
    if Alert and Alert.show then
        return Alert.show(text, opts)
    end
    -- 配置加载不完整时仍可报告错误。
    return hs.alert.show(text, { atScreenEdge = 1 }, opts.timeout or 2)
end

local function alertWidth()
    local screen = hs.screen.mainScreen()
    return screen and screen:fullFrame().w
end

-- 压成单行，按 UTF-8 字符截断，避免拆开中文字符。
function M.preview(text, limit)
    local flat = text:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    -- hs.alert 不自动换行。按全角字宽预留图标和两侧边距。
    local size = hs and hs.alert and hs.alert.defaultStyle and hs.alert.defaultStyle.textSize
    if size and size > 0 and hs.screen then
        local ok, width = pcall(alertWidth)
        if ok and width then limit = math.min(limit, math.max(1, math.floor(width / size) - 6)) end
    end
    local nextByte = utf8.offset(flat, limit + 1)
    if nextByte and nextByte <= #flat then
        return flat:sub(1, nextByte - 1) .. "…"
    end
    return flat
end

-- 控制台自带时间戳。仅在传入参数时解析格式串，外部文本中的 % 原样保留。
function M.logger(module, topic)
    local prefix = "[" .. module .. "] " .. (topic and topic .. " " or "")
    return function(message, ...)
        if select("#", ...) > 0 then message = string.format(message, ...) end
        for line in message:gmatch("[^\r\n]+") do
            print(prefix .. line)
        end
    end
end

return M
