-- 使用模板图，数字镂空，交给 macOS 处理浅色、深色和菜单选中时的着色。
local function icon(label)
    local canvas = hs.canvas.new({x = 0, y = 0, w = 56, h = 36})
    local ink = {white = 0, alpha = 1}
    canvas:appendElements(
        {type = "rectangle", action = "fill", fillColor = ink,
            frame = {x = 0, y = 4, w = 48, h = 28},
            roundedRectRadii = {xRadius = 7, yRadius = 7}},
        {type = "rectangle", action = "fill", fillColor = ink,
            frame = {x = 50, y = 12, w = 4, h = 12},
            roundedRectRadii = {xRadius = 2, yRadius = 2}},
        {type = "text", text = label, textColor = ink, compositeRule = "destinationOut",
            textAlignment = "center", textFont = hs.styledtext.defaultFonts.boldSystem.name,
            textSize = label == "100" and 20 or 24,
            frame = {x = 0, y = label == "100" and 6 or label == "…" and -2 or 4, w = 48, h = 33}}
    )
    local image = canvas:imageFromCanvas()
    canvas:delete()
    return image:size({w = 28, h = 18})
end

return icon
