-- ============================================
-- 截图 OCR 模块
-- ⇧⌘3 拉框选区 → 远端 Ollama 视觉模型识别 → Markdown(LaTeX) 进剪贴板
-- 真正干活的是 ~/Downloads/local_ocr 下的 ocrmd.py（可单独当 CLI 用）
--
-- 等待期间 ocrmd.py 会把进度写进 progressFile（JSONL），这里定时读，
-- 把模型正在吐的字实时显示在顶部提示里，不用干等。
-- ============================================

local Feedback = require("feedback")
local Paste = require("paste_guard")
local log = Feedback.logger("ScreenshotOCR")

local M = {}

-- 用户配置
M.config = {
    hotkey = Shortcuts.get("ocr").mods,
    key = Shortcuts.get("ocr").key,
    script       = os.getenv("HOME") .. "/Downloads/local_ocr/ocr",   -- 拉框截图 + 识别
    extraArgs    = "--no-notify",                                     -- 提示交给统一弹窗，不再叠系统通知
    autoPaste    = false,                                              -- 识别成功且仍在原窗口时自动按 ⌘V
    alertTimeout = 3.0,                                               -- 结果提示时长（秒）
    previewLen   = 160,                                               -- 提示里预览多少字符
    progressFile = "/tmp/ocr_shot_progress.jsonl",                    -- 识别进度文件
    livePreview  = true,                                              -- 等待时逐字显示识别结果
    progressTick = 0.15,                                              -- 读进度文件的间隔（秒）
    previewTick  = 1.0,                                               -- 进度提示重画的最小间隔（秒），太密会闪
}

-- 内部状态
local running = false            -- 同一时间只允许跑一次
local generation = 0             -- 新截图作废上一轮尚未执行的自动粘贴

-- 显示提示（顶部贴边；同通道新提示自动顶掉旧的，避免重叠）
local function showAlert(icon, message, timeout, detail)
    Feedback.show(icon, message, {
        channel = "ocr",
        timeout = timeout or M.config.alertTimeout,
        detail = detail,
    })
end

-- 读进度文件的最后一条记录（ocrmd.py 每行写一个 JSON）
local function readProgress(path, previousSize)
    local fh = io.open(path, "r")
    if not fh then
        return nil
    end
    -- 通常只需末尾 1 KiB。首行可能被截断，长记录或尾部空行时扩大范围。
    local size = fh:seek("end")
    -- 进度按行追加，等待模型时不重复读取、解码同一条记录。
    if size == previousSize then
        fh:close()
        return nil, size
    end
    local last, span = nil, 1024
    while size and size > 0 do
        local offset = math.max(0, size - span)
        if not fh:seek("set", offset) then break end
        if offset > 0 then fh:read("l") end
        for line in fh:lines() do
            if line ~= "" then last = line end
        end
        if last or offset == 0 then break end
        span = span * 2
    end
    fh:close()
    if not last then
        return nil, size
    end
    local ok, record = pcall(hs.json.decode, last)
    if ok and type(record) == "table" then
        return record, size
    end
    return nil, size
end

-- 等待期间盯着进度文件，把「识别中」以及模型正在吐的字显示出来
local function startProgress(path, startedAt)
    local lastPhase, lastChars, shownAt, lastSize
    local timer
    local function stop()
        if timer then timer:stop() end
        timer = nil
    end

    timer = hs.timer.new(M.config.progressTick, function()
        if not timer then return end
        local now = hs.timer.secondsSinceEpoch()
        if shownAt and now - shownAt < M.config.previewTick then return end
        local record
        record, lastSize = readProgress(path, lastSize)
        if not record then
            return
        end

        if record.p == "stream" then
            -- 重画提示 = 关掉旧窗口再开一个，所以最多每秒一次；只在真的多出字时才重画
            local chars = math.tointeger(record.n)
            if M.config.livePreview and chars and chars >= 0 and chars ~= lastChars then
                shownAt = now
                lastChars = chars
                showAlert("⏳", string.format("识别中… %.1f 秒 %d 字", now - startedAt, chars),
                    30, Feedback.preview(type(record.tail) == "string" and record.tail or "", 70))
            end
        elseif record.p == "scanning" and lastPhase ~= "scanning" and lastPhase ~= "stream" then
            shownAt = now
            showAlert("⏳", "识别中…", 30)
        end
        lastPhase = record.p
        -- 关闭预览时给出识别提示后即可停表，最终结果由任务回调处理。
        if not M.config.livePreview and (lastPhase == "stream" or lastPhase == "scanning") then stop() end
    end)
    timer:start()
    return stop
end

-- 脚本先写剪贴板再退出，回调到达前用户可能已复制其它内容。发送前同时核对内容和版本。
local function clipboardContains(out)
    local ok, text = pcall(hs.pasteboard.getContents)
    return ok and type(text) == "string" and (text == out or text:gsub("%s+$", "") == out)
end

-- 拉框截图 → OCR → 剪贴板（可选自动粘贴）
local function captureAndOcr()
    if running then
        showAlert("⏳", "上次识别仍在进行", 1.2)
        return
    end
    running = true
    generation = generation + 1
    local request = generation
    local target = M.config.autoPaste and Paste.capture()

    local progressPath = M.config.progressFile
    os.remove(progressPath)
    local stopProgress = startProgress(progressPath, hs.timer.secondsSinceEpoch())

    local command = string.format("%s %s --progress-file '%s'",
        M.config.script, M.config.extraArgs, progressPath)

    AutoPolicy.async.run("/bin/bash", {"-c", command}, function(exitCode, stdout, stderr)
        if generation ~= request or not running then return end
        running = false
        stopProgress()
        os.remove(progressPath)

        local out = stdout and stdout:gsub("%s+$", "") or ""

        if exitCode ~= 0 then
            local err = (stderr or ""):gsub("%s+$", "")
            local reason = err ~= "" and Feedback.preview(err, 100)
                or ("脚本退出码 " .. tostring(exitCode))
            showAlert("❌", "识别失败", 4, reason)
            log("识别失败 exit=%s%s", tostring(exitCode), err ~= "" and (" " .. reason) or "")
            return
        end

        if out == "" then
            -- 用户按 Esc 取消了选区，静默收场
            log("已取消（未选中区域）")
            return
        end

        local preview = Feedback.preview(out, M.config.previewLen)
        local count = utf8.len(out) or #out
        if M.config.autoPaste then
            local revision = Paste.revision()
            AutoPolicy.async.after(0.15, function()
                if generation ~= request then return end
                -- 读取长文本可能阻塞。读完再核对截图开始时的窗口和识别完成时的剪贴板版本。
                local sameText = clipboardContains(out)
                if not M.config.autoPaste or not Paste.matches(target) then
                    showAlert("⏹", "无法确认原粘贴窗口，已跳过自动粘贴")
                    return
                end
                if not sameText or not revision or Paste.revision() ~= revision then
                    showAlert("⏹", "剪贴板已更改，已跳过自动粘贴")
                    return
                end
                if not pcall(hs.eventtap.keyStroke, {"cmd"}, "v", 0, target.app) then
                    showAlert("❌", "自动粘贴失败，结果已复制")
                    return
                end
                showAlert("✅", "已粘贴", nil, preview)
                log("已粘贴 %d 个字符", count)
            end)
        else
            showAlert("✅", preview)
            log("已复制 %d 个字符", count)
        end
    end)
end

-- ========== 快捷键 ==========
M.hotkey = Shortcuts.bind("ocr", captureAndOcr)

-- ========== 公共接口 ==========
-- 供 hs 命令行 / AppleScript 手动触发：
--   hs -c 'OcrShotRun()'
_G.OcrShotRun = captureAndOcr

function M.trigger()
    captureAndOcr()
end

log("已加载 快捷键 %s script=%s", Shortcuts.get("ocr").label, M.config.script)

return M
