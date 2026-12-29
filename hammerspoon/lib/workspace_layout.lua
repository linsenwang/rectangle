-- 按名称保存工作区，恢复时保留各窗口在屏幕上的相对位置。
local Snapshot = require("layout_snapshot")
local StateFile = require("state_file")
WorkspaceLayout = { savedLayouts = {} }
_G.LayoutManager = WorkspaceLayout  -- 兼容原控制台接口

local function layoutFilePath(name)
    if type(name) ~= "string" or not name:find("%S") or name:find("[/%z]") then
        notify("布局名称无效", "请输入不含 / 的布局名称")
        return nil
    end
    return CONFIG_PATH .. "layout_" .. name .. ".json"
end

function WorkspaceLayout.save(name)
    local path = layoutFilePath(name)
    if not path then return false end
    local layout, problem = Snapshot.capture()
    if not layout then
        notify("布局保存失败", problem)
        return false
    end
    local saved, err = StateFile.write(path, layout)
    if not saved then
        notify("布局保存失败", err)
        return false
    end
    WorkspaceLayout.savedLayouts[name] = layout
    notify("布局保存", name .. " (" .. #layout .. " 个窗口)")
    return true
end

function WorkspaceLayout.restore(name)
    local path = layoutFilePath(name)
    if not path then return false end
    local layout, err = WorkspaceLayout.savedLayouts[name]
    if not layout then
        layout, err = StateFile.read(path)
        if not layout then
            notify("恢复失败", err)
            return false
        end
        WorkspaceLayout.savedLayouts[name] = layout
    end
    local screens = Snapshot.currentScreens()
    if not screens then
        notify("布局恢复失败", "未找到显示器")
        return false
    end
    local count = Snapshot.restore(layout, screens, "workspace")
    notify("布局恢复", string.format("%s (%d/%d 个窗口)", name, count, #layout))
    return count > 0
end

-- 保存/恢复布局快捷键
Shortcuts.bind("save", function()
    local button, name = hs.dialog.textPrompt("保存布局", "名称:", "work", "保存", "取消")
    if button == "保存" and name ~= "" then
        WorkspaceLayout.save(name)
    end
end)

Shortcuts.bind("restore", function()
    local button, name = hs.dialog.textPrompt("恢复布局", "名称:", "work", "恢复", "取消")
    if button == "恢复" and name ~= "" then
        WorkspaceLayout.restore(name)
    end
end)
