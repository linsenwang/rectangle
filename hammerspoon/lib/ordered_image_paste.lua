-- ============================================
-- 图片顺序粘贴
-- 剪贴板里有多张图片时，很多人一次性 ⌘V 进去，AI 软件并行上传会导致顺序乱掉。
-- 这里改成：每按一次把「一张」图片放进剪贴板 → ⌘V → 隔一小段时间再下一张，
-- 顺序就是剪贴板里的原始顺序（Finder 里选中的顺序）。
--
-- 用法：
--   1. 在 Finder 里按顺序选好图片，⌘C
--   2. 切到 AI 软件输入框，按 ⌃⌥⌘P
--   3. 等待图片一张张贴完；中途再按一次 ⌃⌥⌘P 可取消
-- ============================================

local Feedback = require("feedback")
local Paste = require("paste_guard")
local log = Feedback.logger("OrderedImagePaste")

local M = {}

M.config = {
    hotkey = Shortcuts.get("paste").mods,
    key = Shortcuts.get("paste").key,
    interval = 0.2,                    -- 每贴完一张，等多久再贴下一张（秒）
    settle   = 0.08,                    -- 写好剪贴板后等多久再按 ⌘V（秒）
    restoreClipboard = true,            -- 贴完后把剪贴板恢复成原来的多张
    showAlert = true,                   -- 顶部提示
}

-- 允许作为「图片」粘贴的文件后缀
local IMAGE_EXTENSIONS = {
    png = true, jpg = true, jpeg = true, jfif = true,
    gif = true, webp = true, heic = true, heif = true,
    tif = true, tiff = true, bmp = true, avif = true, svg = true,
}

local state  -- 每次粘贴独立的批次，取消后旧定时器不能推进新批次。

local function showAlert(icon, message, timeout, detail)
    if not M.config.showAlert then
        return
    end
    Feedback.show(icon, message, {
        channel = "ordered_paste",
        detail  = detail,
        timeout = timeout or 1.8,
    })
end

-- 绝对路径 → file:// URL（逐字节 percent-encode，中文/空格/特殊符号都能用）
local function fileURL(path)
    local encoded = path:gsub("[^%w%-%._~/]", function(ch)
        return string.format("%%%02X", ch:byte())
    end)
    return "file://" .. encoded
end

local function isImageFile(path)
    local ext = path:match("%.([%w]+)$")
    return ext ~= nil and IMAGE_EXTENSIONS[ext:lower()] == true
end

-- readURL 的返回值既可能是 URL 字符串，也可能是 LuaSkin 转换的 NSURL 表。
local function collectURLs()
    local urls = hs.pasteboard.readURL(nil, true)
    if type(urls) == "string" or (type(urls) == "table" and (urls.filePath or urls.url)) then
        urls = {urls}
    end
    if type(urls) ~= "table" then return end

    local items, restore = {}, {}
    for _, entry in ipairs(urls) do
        local url, path = entry
        if type(entry) == "table" then
            path = entry.filePath
            url = path and fileURL(path) or entry.url
        end
        if type(url) == "string" then
            local item = {url = url}
            restore[#restore + 1] = item
            -- 已编码的 URL 原样写回，避免再次转义空格和中文。
            if not path and url:sub(1, 7):lower() == "file://" then path = url:match("^[^?#]+") end
            if path and isImageFile(path) then items[#items + 1] = item end
        end
    end
    if #items > 0 then return items, restore end
end

-- 收集剪贴板里的图片：
--   · Finder 复制的文件 → 按原顺序返回 file URL（保留文件语义，AI 软件怎么收就怎么收）
--   · 浏览器/截图复制的图片数据 → 返回 hs.image 对象
-- 同时给出「还原剪贴板」用的对象列表。
local function collect()
    local items, restore = collectURLs()
    if items then return items, restore end

    local images = hs.pasteboard.readImage(nil, true)
    if type(images) ~= "table" then return end
    if images.__luaSkinType then images = {images} end
    if #images > 0 then return images, images end
end

local function finish(icon, message, quiet)
    local batch = state
    state = nil
    if batch.timer then batch.timer:stop() end
    local result = string.format("%s %d 张", message, batch.index - 1)
    -- 只还原自己写入的剪贴板，不能覆盖用户中途复制的内容。
    if M.config.restoreClipboard and batch.revision and batch.revision == Paste.revision() then
        local ok, restored = pcall(hs.pasteboard.writeObjects, batch.restore)
        if not ok or not restored then
            icon, result = "⚠️", result .. "，剪贴板还原失败"
        end
    end
    -- 释放本次粘贴的原图引用，取消或写入失败也要清理。
    batch.items, batch.restore, batch.timer = nil, nil, nil
    if not quiet then showAlert(icon, result, 2.2) end
    log(result)
end

local function schedule(delay, callback)
    local batch = state
    local timer
    timer = hs.timer.doAfter(delay, function()
        if state ~= batch or batch.timer ~= timer then return end
        if batch.index <= batch.total and not Paste.matches(batch.target) then
            finish("⏹", "目标窗口已切换，已粘贴")
            return
        end
        if batch.revision ~= Paste.revision() then
            finish("⏹", "剪贴板已更改，已粘贴")
            return
        end
        callback()
    end)
    batch.timer = timer
end

local function step(original)
    if state.index > state.total then
        finish("✅", "已按顺序粘贴")
        return
    end

    -- 首张写入前还没有剪贴板所有权。读取大图和显示进度提示期间可能已经切窗或复制。
    if original and not Paste.matches(state.target) then
        finish("⏹", "目标窗口已切换，已粘贴")
        return
    end
    if original and original ~= Paste.revision() then
        finish("⏹", "剪贴板已更改，已粘贴")
        return
    end
    local called, written = pcall(hs.pasteboard.writeObjects, {state.items[state.index]})
    if not called or not written then
        finish("❌", "写入剪贴板失败，已粘贴")
        return
    end
    -- writeObjects 一次只取得一次所有权。如有其他程序抢先复制，不能认领它的内容再贴出或还原。
    local expected = (original or state.revision) + 1
    if Paste.revision() ~= expected then
        state.revision = nil
        finish("⏹", "剪贴板已更改，已粘贴")
        return
    end
    state.revision = expected

    schedule(M.config.settle, function()
        if not pcall(hs.eventtap.keyStroke, {"cmd"}, "v", 0, state.target.app) then
            finish("❌", "发送粘贴按键失败，已粘贴")
            return
        end
        state.index = state.index + 1
        schedule(M.config.interval, step)
    end)
end

-- 触发一次顺序粘贴；正在粘贴时再触发 = 取消
function M.run()
    if state then
        finish("⏹", "已取消，已粘贴")
        return
    end

    local target = Paste.capture()
    if not target then
        showAlert("⏹", "无法确认粘贴窗口，请先聚焦目标窗口")
        return
    end
    local original = Paste.revision()
    local ok, items, restore = pcall(collect)
    if not original or not ok then
        showAlert("❌", "读取剪贴板失败")
        return
    end
    if original ~= Paste.revision() then
        showAlert("⏹", "剪贴板已更改，已取消粘贴")
        return
    end
    if not items or #items == 0 then
        showAlert("❌", "剪贴板里没有图片", 2.5, "先在 Finder 选中图片按 ⌘C")
        return
    end

    state = {items=items, restore=restore, index=1, total=#items, target=target}

    log("开始粘贴 %d 张 间隔 %.2f 秒", state.total, M.config.interval)
    showAlert("📋", string.format("按顺序粘贴 %d 张… 再按一次取消", state.total),
        (M.config.settle + M.config.interval) * state.total + 2)
    step(original)
end

function M.cancel()
    if state then
        M.run()
    end
end

M.hotkey = Shortcuts.bind("paste", M.run)

-- 重载后等待中的定时器不会继续执行，退出前尽力还原仍由本批次持有的剪贴板。
local previousShutdown = hs.shutdownCallback
hs.shutdownCallback = function()
    if state then pcall(finish, nil, "停止，已粘贴", true) end
    if type(previousShutdown) == "function" then previousShutdown() end
end

-- 供 hs 命令行 / 自动化调用：
--   hs -c 'OrderedPasteRun()'
_G.OrderedPasteRun = M.run
_G.OrderedPasteCancel = M.cancel

log("已加载 快捷键 %s", Shortcuts.get("paste").label)

return M
