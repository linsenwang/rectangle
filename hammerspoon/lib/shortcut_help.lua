-- 按住快捷键显示，松开隐藏。内容来自 Shortcuts，面板不获取键盘焦点。
local Feedback = require("feedback")
local M = {}
local themes = {
    light = {
        background = "#FAFAFC", border = "#FFFFFF", rule = "#DCDCE0",
        text = "#1D1D1F", secondary = "#616167", accent = "#007AFF",
        key = "#F0F0F3", keyBorder = "#DCDCE1", keyText = "#343438",
    },
    dark = {
        background = "#252528", border = "#515154", rule = "#414144",
        text = "#F5F5F7", secondary = "#B5B5BB", accent = "#64B5FF",
        key = "#39393D", keyBorder = "#4C4C50", keyText = "#F2F2F7",
    },
}

-- 各组保持原有顺序，按实际行数找出最高列最矮的分法。
local ROW, HEADING, GAP = 32, 31, 22
local SHADOW = 18
local TOP, BOTTOM, PAD, GUTTER, COLUMN = 94, 26, 30, 48, 328
local function split(groups, count)
    local best, height = {}, math.huge
    local starts = {}
    local function visit(col, start, tallest)
        starts[col] = start
        local h = -GAP
        for i = start, #groups - (count - col) do
            h = h + GAP + HEADING + ROW * #groups[i].items
            if h >= height then break end
            if col < count then
                visit(col + 1, i + 1, math.max(h, tallest))
            elseif i == #groups and math.max(h, tallest) < height then
                height = math.max(h, tallest)
                best = {table.unpack(starts)}
            end
        end
    end
    visit(1, 1, 0)
    best[count + 1] = #groups + 1
    return best, height
end

local function layout(groups, frame)
    local best
    for n = math.min(3, #groups), 1, -1 do
        local starts, content = split(groups, n)
        local w = PAD * 2 + COLUMN * n + GUTTER * (n - 1)
        local h = TOP + content + BOTTOM
        local scale = math.min(1, (frame.w - 2*SHADOW) / w, (frame.h - 2*SHADOW) / h)
        if not best or scale > best.scale then
            best = {starts = starts, scale = scale, width = w, height = h, columns = n}
        end
    end
    return best
end

-- 16 点线框图标，沿用系统蓝。矩形参数依次为 x、y、宽、高、圆角。
local icons = {
    ["窗口分屏"] = {{0,1,16,14,3}, {7.25,1,1.5,14}},
    ["四角与三分屏"] = {{0,0,6.5,6.5,1.5},{9.5,0,6.5,6.5,1.5},
                        {0,9.5,6.5,6.5,1.5},{9.5,9.5,6.5,6.5,1.5}},
    ["窗口调整"] = {{0,4,16,1.5},{0,11,16,1.5},{3,2,3,5},{10,9,3,5}},
    ["Edge Dock"] = {{0,1,16,14,3},{11,4,2,8}},
    ["平铺"] = {{0,1,6,14,1.6},{9,1,7,5.5,1.5},{9,9.5,7,5.5,1.5}},
    ["布局"] = {{0,1,16,14,3},{0,5,16,1.5},{5,5,1.5,10}},
    ["输入与剪贴板"] = {{2,2,12,14,2.5},{5,0,6,4},{5,7,6,1.5},{5,10,4,1.5}},
    ["鼠标贴边"] = {{2.5,0,11,16,5.5},{7.25,3,1.5,4}},
    ["其他"] = {{0,6.5,3,3},{6.5,6.5,3,3},{13,6.5,3,3}},
}

local function center(canvas, screen)
    local size = canvas:size()
    canvas:topLeft({x = math.floor(screen.x + (screen.w - size.w) / 2),
                    y = math.floor(screen.y + (screen.h - size.h) / 2)})
end

-- 可离屏绘制，方便独立检查主题与布局。
function M.render(groups, screen, appearance)
    if #groups == 0 then return end
    local theme = themes[appearance] or themes.light
    local plan = layout(groups, screen)
    local s, w, h = plan.scale, plan.width, plan.height
    local canvas = hs.canvas.new({x=0, y=0, w=math.ceil(w*s)+2*SHADOW, h=math.ceil(h*s)+2*SHADOW})
    canvas:level(hs.canvas.windowLevels.overlay)
    canvas:behaviorAsLabels({"canJoinAllSpaces", "fullScreenAuxiliary", "ignoresCycle", "stationary"})
    canvas:clickActivating(false)
    local elements = {}
    local function rect(x, y, width, height, r, fill, stroke, line)
        elements[#elements + 1] = {
            type = "rectangle", action = fill and (stroke and "strokeAndFill" or "fill") or "stroke",
            frame = {x=SHADOW+x*s, y=SHADOW+y*s, w=width*s, h=height*s},
            roundedRectRadii = {xRadius=r*s, yRadius=r*s},
            fillColor = fill and {hex=fill}, strokeColor = stroke and {hex=stroke},
            strokeWidth = (line or 1)*s,
        }
    end
    local function label(str, x, cy, width, size, color, font, align)
        local style = {
            font = {name=font or ".AppleSystemUIFont", size=size*s},
            color = {hex=color}, paragraphStyle = {alignment=align or "left"},
        }
        local text = hs.styledtext.new(str, style)
        local metrics = canvas:minimumTextSize(text)
        if metrics.w > width*s then
            style.font.size = style.font.size * (width*s - 1) / metrics.w
            text = hs.styledtext.new(str, style)
            metrics = canvas:minimumTextSize(text)
        end
        local note = str:find("（", 1, true) or str:find(" (", 1, true)
        if note then text = text:setStyle({color={hex=theme.secondary}}, note) end
        elements[#elements + 1] = {
            type = "text", text = text,
            frame = {x=SHADOW+x*s, y=SHADOW+math.floor(cy*s - metrics.h/2), w=width*s, h=metrics.h+2},
        }
    end

    rect(0.5, 0.5, w-1, h-1, 20, theme.background, theme.border)
    elements[1].withShadow = true
    elements[1].shadow = {offset={w=0, h=-4}, blurRadius=12, color={white=0, alpha=0.33}}
    -- 标题栏
    rect(PAD, 19, 36, 36, 9, "#007AFF")
    local logo = elements[#elements]
    logo.fillGradient, logo.fillGradientAngle = "linear", 90
    logo.fillGradientColors = {{hex="#0064E8"}, {hex="#30A6FF"}}
    rect(PAD+6.5, 28, 23, 18, 3, nil, "#FFFFFF", 2)
    rect(PAD+16, 28, 2, 18, 1, "#FFFFFF")
    label("Rectangle", PAD+48, 36, 112, 21, theme.text, ".AppleSystemUIFontDemi")
    label("快捷键", PAD+161, 37, 86, 18, theme.secondary, "PingFangSC-Medium")
    if plan.columns > 1 then
        local legend = {"⌃  Control", "⌥  Option", "⇧  Shift", "⌘  Command"}
        local right = w - PAD
        for i = #legend, 1, -1 do
            local width = i == 4 and 96 or (i == 3 and 60 or 78)
            label(legend[i], right-width, 37, width, 14, theme.secondary, nil, "right")
            right = right - width - 12
        end
    end
    rect(PAD, 73, w-PAD*2, 1, 0, theme.rule)

    local function shortcut(item, x, cy)
        local mods, key = item[1]:match("^(.-) (.+)$")
        local chord = item[1]
        if mods == "拖动" then
            chord = "拖动  " .. (key == "◤" and "↖" or key)
        elseif mods then
            -- 使用窄空格分开修饰键，避免 ⌃⌥⇧ 紧贴成一团。
            chord = mods:gsub(utf8.charpattern, "%0 ") .. " " .. key:gsub("~", "–")
        end
        local kw = (key and key:find("~", 1, true)) and 90 or 78
        label(item[2], x, cy, COLUMN-kw-10, 15, theme.text)
        local kx = x + COLUMN - kw
        rect(kx+0.5, cy-11.5, kw-1, 23, 6, theme.key, theme.keyBorder)
        label(chord, kx+2, cy, kw-4, 14, theme.keyText, ".AppleSystemUIFontMedium", "center")
    end

    for col = 1, plan.columns do
        local x, y = PAD + (col-1) * (COLUMN+GUTTER), TOP
        if col > 1 then rect(x-GUTTER/2, TOP, 1, h-TOP-BOTTOM, 0, theme.rule) end
        for index = plan.starts[col], plan.starts[col+1]-1 do
            local g = groups[index]
            for _, shape in ipairs(icons[g.title] or icons["其他"]) do
                local dx, dy, width, height, radius = table.unpack(shape)
                if radius then
                    rect(x+dx, y+3+dy, width, height, radius, nil, theme.accent, 1.6)
                else
                    rect(x+dx, y+3+dy, width, height, 1.5, theme.accent)
                end
            end
            label(g.title, x+25, y+11, COLUMN-25, 16, theme.text, "PingFangSC-Semibold")
            y = y + HEADING
            for _, item in ipairs(g.items) do
                shortcut(item, x, y + ROW/2)
                y = y + ROW
            end
            y = y + GAP
        end
    end
    canvas:replaceElements(elements)
    center(canvas, screen)
    return canvas
end

local canvas, signature
local function show()
    local screen = Feedback.pointerFrame(hs.screen.primaryScreen)
    if not screen then return end
    local appearance, groups = Alert.appearance(), Shortcuts.help()
    local parts = {appearance, screen.w, screen.h}
    for _, group in ipairs(groups) do
        parts[#parts+1] = group.title
        for _, item in ipairs(group.items) do parts[#parts+1] = item[1] .. item[2] end
    end
    local key = table.concat(parts, "\n")
    if canvas and signature == key then
        center(canvas, screen)
    else
        if canvas then canvas:delete() end
        canvas = M.render(groups, screen, appearance)
        signature = key
    end
    if canvas then canvas:show() end
end

local function hide()
    if canvas then canvas:hide() end
end

M.themeWatcher = hs.distributednotifications.new(function()
    if canvas and canvas:isShowing() then show() end
end, "AppleInterfaceThemeChangedNotification")
M.themeWatcher:start()
Shortcuts.bind("help", show, hide)
return M
