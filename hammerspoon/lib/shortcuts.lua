-- 快捷键只在这里定义。各模块按 ID 注册回调，帮助面板只显示已启用的绑定。
local M = { problems = {}, inCallback = false }
Shortcuts = M
local command = {"ctrl", "alt", "cmd"}
local groups, entries, owners = {}, {}, {}
local symbols = { ctrl = "⌃", alt = "⌥", shift = "⇧", cmd = "⌘" }
local labels = { left = "←", right = "→", up = "↑", down = "↓", space = "空格",
    delete = "⌫", ["return"] = "↵" }

local function group(title)
    groups[#groups + 1] = { title = title, items = {} }
end

local function define(id, mods, key, description, range)
    local flags, prefix = {}, ""
    for _, mod in ipairs(mods) do flags[mod] = true end
    for _, mod in ipairs({"ctrl", "alt", "shift", "cmd"}) do
        if flags[mod] then prefix = prefix .. symbols[mod] end
    end
    local label = prefix .. " " .. (labels[key] or key:upper())
    local entry = { mods = mods, key = key, label = label, description = description, range = range }
    local code = hs.keycodes.map[key]
    local chord = prefix .. "/" .. tostring(code)
    if not code or owners[chord] then
        local problem = not code and "键名无效" or ("与 " .. owners[chord] .. " 冲突")
        M.problems[#M.problems + 1] = label .. " " .. id .. " " .. problem
        entry.invalid = true
    else
        owners[chord] = id
    end
    entries[id] = entry
    table.insert(groups[#groups].items, entry)
end

group("窗口分屏")
define("left", mash, "left", "左半屏循环 (1/2→2/3→5/6)")
define("right", mash, "right", "右半屏循环 (1/2→2/3→5/6)")
define("top", mash, "up", "上半屏")
define("maximize", mash, "return", "最大化（应用边距）")
define("center", mash, "c", "窗口居中")
define("height", mashShift, "up", "最大化高度")
define("undo", mash, "delete", "还原上一位置和大小")
define("large", mash, "l", "居中并稍大 (80%)")

group("四角与三分屏")
define("topLeft", mash, "u", "左上 1/4")
define("topRight", mash, "i", "右上 1/4")
define("bottomLeft", mash, "0", "左下 1/4")
define("bottomRight", mashShift, "2", "右下 1/4")
define("thirdLeft", mash, ",", "左 1/3 循环")
define("thirdRight", mash, ".", "右 1/3 循环")
define("edgeLeft", mash, ";", "靠最左（贴边）")
define("edgeRight", mash, "'", "靠最右（贴边）")

group("窗口调整")
define("wider", mash, "=", "增大宽度")
define("narrower", mash, "-", "减小宽度")
define("swap", mash, "x", "与上个窗口交换位置和层级")
define("free", mashShift, "f", "切换自由布局")
define("west", mashShift, "left", "移到左边屏幕")
define("east", mashShift, "right", "移到右边屏幕")
define("otherScreen", command, "down", "跨显示器移动（保持比例）")

group("Edge Dock")
for _, id in ipairs({"dock", "undock"}) do
    for index = 1, math.min(9, EdgeDockConfig.maxSlots) do
        define(id .. index, id == "dock" and mash or command, tostring(index),
            id == "dock" and "停靠到槽位" or "恢复槽位", id)
    end
end

group("平铺")
define("tileApp", command, "t", "平铺当前应用（连按换布局）")
define("tileAll", command, "a", "平铺所有应用（连按换布局）")
define("tileDev", command, "v", "Code 和 Ghostty 平铺 / 恢复")
define("untile", command, "o", "恢复平铺")
define("stitch", command, "f", "两窗口拼接（连按对调）")
define("gap", command, ";", "设置平铺间距")
define("tileMode", command, "m", "切换多屏分配方式")

group("布局")
define("save", command, "s", "保存布局")
define("restore", command, "r", "恢复布局")
define("restoreDisplay", mash, "d", "恢复显示器布局")
define("saveDisplay", mashShift, "d", "保存显示器布局")

group("输入与剪贴板")
define("paste", command, "p", "逐张粘贴图片（再按取消）")
define("ocr", {"shift", "cmd"}, "3", "截图识别为 Markdown")
define("dictate", {"shift"}, "right", "CapsWriter 按住听写，短按整理上一条")
define("dictationHistory", command, "h", "Raycast 听写历史")
define("lock", KeyboardLockConfig.toggleMods, KeyboardLockConfig.toggleKey, "锁定或解锁键盘")

group("其他")
define("speaker", command, "b", "iLoud 强制重连")
define("info", command, "i", "查看屏幕信息")
define("controls", command, ",", "控制面板")
define("performance", command, ".", "性能监控")
define("help", mash, "/", "按住显示本面板")

function M.get(id)
    return assert(entries[id], "未定义快捷键 " .. id)
end

-- 标明同步的用户操作。异常或嵌套调用后也要恢复，避免误标后续系统重排。
local function userAction(id, fn)
    if not fn then return nil end
    return function(...)
        local previous = M.inCallback
        M.inCallback = true
        local started = Performance and Performance.start()
        local ok, err = xpcall(fn, debug.traceback, ...)
        M.inCallback = previous
        if started then Performance.finish("shortcut", id, started, ok) end
        if not ok then error(err, 0) end
    end
end

function M.bind(id, pressed, released)
    local entry = M.get(id)
    if entry.invalid then return nil end
    if entry.handle then
        M.problems[#M.problems + 1] = "重复注册 " .. id
        return nil
    end
    entry.handle = hs.hotkey.bind(entry.mods, entry.key, userAction(id, pressed), userAction(id, released))
    if not entry.handle then
        M.problems[#M.problems + 1] = "无法启用 " .. entry.label .. " " .. entry.description
    end
    return entry.handle
end

-- 键盘锁使用 eventtap，保留原有的紧急解锁路径。
function M.help()
    local result = {}
    for _, g in ipairs(groups) do
        local items, lastRange, lastKey = {}, nil, nil
        for _, entry in ipairs(g.items) do
            if (entry.handle and entry.handle.enabled) or (entry.active and entry.active()) then
                local key = tonumber(entry.key)
                if entry.range and entry.range == lastRange and key == lastKey + 1 then
                    items[#items][1] = items[#items][1]:gsub("~%d$", "") .. "~" .. key
                else
                    items[#items + 1] = {entry.label, entry.description}
                end
                lastRange, lastKey = entry.range, key
            end
        end
        if #items > 0 then result[#result + 1] = {title = g.title, items = items} end
    end
    if MouseSnap and MouseSnap.isRunning() then
        table.insert(result, {title = "鼠标贴边", items = {
            {"拖动 ↔", "左右边缘半屏"}, {"拖动 ↑", "顶部三分屏或居中 2/3"}, {"拖动 ◤", "四角 1/4 屏"},
        }})
    end
    return result
end

return M
