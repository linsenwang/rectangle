-- 仅手动保存和恢复。换屏、唤醒后的自动重排由 window_profile 负责。
local Snapshot = require("layout_snapshot")
local StateFile = require("state_file")
local path = CONFIG_PATH .. DisplayLayoutConfig.stateFile
local ENOENT = 2  -- macOS 文件不存在的错误码

local function screenKey(screens)
    local ids = {}
    for _, screen in ipairs(screens) do
        ids[#ids + 1] = tostring(screen:id())
    end
    table.sort(ids)
    return table.concat(ids, "_")
end

local function report(action, detail)
    notify("显示器布局", action .. detail)
    Alert.show("显示器布局" .. action .. "\n" .. detail, { timeout = 1.5 })
end

Shortcuts.bind("saveDisplay", function()
    local key = screenKey(hs.screen.allScreens())
    if key == "" then return report("保存失败", "未找到显示器") end

    -- 只有文件不存在时才新建，读取失败时保留其它屏幕组合的数据。
    local layouts, err, code = StateFile.read(path)
    if code == ENOENT then layouts = {} end
    if not layouts then return report("保存失败", err) end

    local layout = Snapshot.capture()
    layouts[key] = layout
    local saved, problem = StateFile.write(path, layouts)
    if not saved then return report("保存失败", problem) end
    report("已保存", #layout .. " 个窗口")
end)

Shortcuts.bind("restoreDisplay", function()
    local screens = hs.screen.allScreens()
    local layouts, err, code = StateFile.read(path)
    if not layouts and code ~= ENOENT then return report("恢复失败", err) end
    local layout = layouts and layouts[screenKey(screens)]
    if type(layout) ~= "table" then
        return report("恢复失败", "当前显示器组合没有保存的布局")
    end
    local count = Snapshot.restore(layout, screens, "display")
    report("已恢复", string.format("%d/%d 个窗口", count, #layout))
end)
