-- 仅手动保存和恢复。换屏、唤醒后的自动重排由 window_profile 负责。
local Feedback = require("feedback")

local Snapshot = require("layout_snapshot")
local StateFile = require("state_file")
local path = CONFIG_PATH .. DisplayLayoutConfig.stateFile
local ENOENT = 2  -- macOS 文件不存在的错误码

local function currentDisplay()
    local screens = Snapshot.currentScreens()
    if not screens then return end
    local ids = {}
    for _, screen in ipairs(screens) do
        -- 插拔时对象可能已经失效。不能按缺少某块屏幕的组合覆盖旧布局。
        local ok, id = pcall(screen.id, screen)
        if not ok or not id then return end
        ids[#ids + 1] = tostring(id)
    end
    table.sort(ids)
    return table.concat(ids, "_"), screens
end

local function report(icon, action, detail)
    notify(Feedback.text(icon, action), detail)
    Feedback.show(icon, action, { timeout = 1.5, detail = detail })
end

Shortcuts.bind("saveDisplay", function()
    local key, screens = currentDisplay()
    if not key then return report("❌", "布局保存失败", "未找到显示器") end

    -- 只有文件不存在时才新建，读取失败时保留其它屏幕组合的数据。
    local layouts, err, code = StateFile.read(path)
    if code == ENOENT then layouts = {} end
    if not layouts then return report("❌", "布局保存失败", err) end

    local layout, captureError = Snapshot.capture(screens)
    if not layout then return report("❌", "布局保存失败", captureError) end
    layouts[key] = layout
    local saved, problem = StateFile.write(path, layouts)
    if not saved then return report("❌", "布局保存失败", problem) end
    report("✅", "布局已保存", #layout .. " 个窗口")
end)

Shortcuts.bind("restoreDisplay", function()
    local key, screens = currentDisplay()
    if not key then return report("❌", "布局恢复失败", "未找到显示器") end
    local layouts, err, code = StateFile.read(path)
    if not layouts and code ~= ENOENT then return report("❌", "布局恢复失败", err) end
    local layout = layouts and layouts[key]
    if type(layout) ~= "table" then
        return report("❌", "布局恢复失败", "当前显示器组合没有保存的布局")
    end
    local count = Snapshot.restore(layout, screens, "display")
    local detail = string.format("%d/%d 个窗口", count, #layout)
    if count == 0 then return report("❌", "未恢复任何窗口", detail) end
    report("✅", "布局已恢复", detail)
end)
