-- Edge Dock 的屏幕缓存、小条与遮罩
return function(EdgeDock)
    -- 缓存应用颜色
    EdgeDock.appColorCache = {}

    -- 检测当前外观模式（深色/浅色），复用统一弹窗模块的检测逻辑
    function EdgeDock.getAppearanceMode()
        return Alert.appearance()
    end

    -- 获取当前模式的颜色配置
    function EdgeDock.getCurrentColors()
        local mode = EdgeDock.getAppearanceMode()
        return EdgeDock.config.colors[mode] or EdgeDock.config.colors.dark
    end

    -- 获取应用在当前模式下的颜色
    function EdgeDock.getKnownAppColor(appName)
        local colorEntry = EdgeDockConfig.knownAppColors[appName]
        if not colorEntry then
            return nil
        end

        local mode = EdgeDock.getAppearanceMode()
        local color = nil

        -- 优先返回当前模式的颜色
        if colorEntry[mode] then
            color = colorEntry[mode]
        elseif mode == "dark" and colorEntry.light then
            -- 深色模式回退到浅色
            color = colorEntry.light
        elseif mode == "light" and colorEntry.dark then
            -- 浅色模式回退到深色
            color = colorEntry.dark
        else
            -- 都没有的话返回第一个可用的
            color = colorEntry.dark or colorEntry.light
        end

        return color
    end

    -- 获取应用图标的颜色
    function EdgeDock.getAppIconColor(appName)
        -- 获取当前模式用于缓存键
        local mode = EdgeDock.getAppearanceMode()
        local cacheKey = appName .. "_" .. mode

        -- 检查缓存
        if EdgeDock.appColorCache[cacheKey] then
            return EdgeDock.appColorCache[cacheKey]
        end

        -- 1. 先检查已知应用颜色表（支持深浅模式）
        local knownColor = EdgeDock.getKnownAppColor(appName)
        if knownColor then
            local color = EdgeDock.brightenColor(knownColor, 1.3)
            color.alpha = 0.85
            EdgeDock.appColorCache[cacheKey] = color
            return color
        end

        -- 2. 使用名称生成颜色
        local color = EdgeDock.generateColorFromName(appName)
        color.alpha = 0.3
        EdgeDock.appColorCache[cacheKey] = color
        return color
    end

    -- 根据应用名生成稳定颜色
    function EdgeDock.generateColorFromName(appName)
        local hash = 0
        for i = 1, #appName do
            hash = hash + string.byte(appName, i) * i * 31
        end
        hash = hash % 360

        -- HSL to RGB
        local hue = hash / 360
        local s, l = 0.75, 0.6

        local function hue2rgb(p, q, t)
            if t < 0 then t = t + 1 end
            if t > 1 then t = t - 1 end
            if t < 1/6 then return p + (q - p) * 6 * t end
            if t < 1/2 then return q end
            if t < 2/3 then return p + (q - p) * (2/3 - t) * 6 end
            return p
        end

        local q = l < 0.5 and l * (1 + s) or l + s - l * s
        local p = 2 * l - q

        return {
            red = hue2rgb(p, q, hue + 1/3),
            green = hue2rgb(p, q, hue),
            blue = hue2rgb(p, q, hue - 1/3),
            alpha = 0.9
        }
    end

    -- 亮度增加函数
    function EdgeDock.brightenColor(color, factor)
        factor = factor or 1.3
        return {
            red = math.min(1, color.red * factor),
            green = math.min(1, color.green * factor),
            blue = math.min(1, color.blue * factor),
            alpha = color.alpha
        }
    end

    -- 获取鼠标所在的屏幕对象
    function EdgeDock.getCurrentScreenObject()
        return hs.mouse.getCurrentScreen() or hs.screen.mainScreen()
    end

    -- 获取鼠标所在的屏幕
    function EdgeDock.getCurrentScreen()
        return EdgeDock.getCurrentScreenObject():frame()
    end

    -- 屏幕 frame 缓存：mouseMoved 是高频回调，里面不能调 hs.mouse.getCurrentScreen()/screen:frame()
    -- （两者合计约 57 µs/事件，内部是 WindowServer 往返）
    function EdgeDock.refreshScreenCache()
        local list = {}
        for _, s in ipairs(hs.screen.allScreens()) do
            local f = s:frame()
            if f then
                list[#list + 1] = { id = s:id(), frame = f }
            end
        end
        EdgeDock.screenCache = list
    end

    -- 按坐标取屏幕（纯内存计算）：返回 frame, 屏幕 id
    -- 坐标落在两块屏幕之间的空隙时取最近的一块
    function EdgeDock.screenAtPoint(x, y)
        local list = EdgeDock.screenCache
        if not list or #list == 0 then
            EdgeDock.refreshScreenCache()
            list = EdgeDock.screenCache or {}
        end

        for i = 1, #list do
            local f = list[i].frame
            if x >= f.x and x < f.x + f.w and y >= f.y and y < f.y + f.h then
                return f, list[i].id
            end
        end

        local best, bestId, bestDist = nil, nil, math.huge
        for i = 1, #list do
            local f = list[i].frame
            local dx = math.max(f.x - x, 0, x - (f.x + f.w))
            local dy = math.max(f.y - y, 0, y - (f.y + f.h))
            local d = dx * dx + dy * dy
            if d < bestDist then
                bestDist, best, bestId = d, f, list[i].id
            end
        end
        return best, bestId
    end

    -- 根据 screenId 查找屏幕对象
    function EdgeDock.getScreenById(screenId)
        for _, s in ipairs(hs.screen.allScreens()) do
            if s:id() == screenId then
                return s
            end
        end
        return nil
    end

    -- 获取槽位绑定的屏幕 frame（优先使用槽位记录的 screenId，避免跟随鼠标切屏）
    function EdgeDock.getSlotScreenFrame(slot)
        if slot and slot.screenId then
            local screen = EdgeDock.getScreenById(slot.screenId)
            if screen then
                return screen:frame()
            end
        end
        return EdgeDock.getCurrentScreen()
    end

    -- 计算小条高度（根据屏幕高度自动分配）
    function EdgeDock.getBarHeight(screenFrame)
        local screen = screenFrame or EdgeDock.getCurrentScreen()
        local availableHeight = screen.h - EdgeDock.config.topMargin - EdgeDock.config.bottomMargin
        local totalGap = (EdgeDock.config.maxSlots - 1) * EdgeDock.config.barGap
        return math.floor((availableHeight - totalGap) / EdgeDock.config.maxSlots)
    end

    -- 获取槽位位置（根据屏幕高度自动分布）
    function EdgeDock.getSlotPosition(slotIndex, screenFrame)
        local screen = screenFrame or EdgeDock.getCurrentScreen()
        local barHeight = EdgeDock.getBarHeight(screen)
        local startY = screen.y + EdgeDock.config.topMargin
        local x = screen.x + screen.w - EdgeDock.config.barWidth - (EdgeDock.config.barRightOffset or 5)
        local y = startY + (slotIndex - 1) * (barHeight + EdgeDock.config.barGap)
        return x, y, EdgeDock.config.barWidth, barHeight
    end

    -- 创建/刷新右侧遮罩条（2px宽，遮挡可能被推出的窗口边缘）
    function EdgeDock.refreshMask()
        -- 如果配置为不显示，删除已有遮罩条并返回
        if EdgeDock.config.showMask == false then
            if EdgeDock.mask then
                EdgeDock.mask:delete()
                EdgeDock.mask = nil
            end
            return
        end

        if EdgeDock.mask then
            EdgeDock.mask:delete()
        end

        -- 获取当前模式的颜色
        local colors = EdgeDock.getCurrentColors()

        local screen = EdgeDock.getCurrentScreen()
        -- 2px宽，全屏高，放在最右侧
        EdgeDock.mask = hs.canvas.new({x = screen.x + screen.w - 2, y = screen.y, w = 2, h = screen.h})
        EdgeDock.mask:appendElements({
            type = "rectangle",
            action = "fill",
            fillColor = colors.mask,
        })
        EdgeDock.mask:level(hs.canvas.windowLevels.overlay)
        EdgeDock.mask:show()
    end

    -- 初始化 bars（一次性创建，后续只更新内容）
    function EdgeDock.initBars()
        -- 如果已经初始化过，先清理
        for _, bar in ipairs(EdgeDock.bars) do
            if bar.canvas then bar.canvas:delete() end
        end
        EdgeDock.bars = {}

        -- 获取当前模式的颜色
        local colors = EdgeDock.getCurrentColors()

        -- 获取当前屏幕
        local screen = EdgeDock.getCurrentScreen()
        -- 记录小条所在的屏幕（数字 id，避免每个鼠标事件都拼字符串）
        EdgeDock.currentBarScreenId = EdgeDock.getCurrentScreenObject():id()

        -- 创建 bars（初始为空槽位样式）
        for i = 1, EdgeDock.config.maxSlots do
            local x, y, w, h = EdgeDock.getSlotPosition(i, screen)
            local bar = hs.canvas.new({x = x, y = y, w = w, h = h})
            bar:level(hs.canvas.windowLevels.popUpMenu)
            -- 初始添加一个空槽位样式元素
            bar:appendElements({
                type = "rectangle",
                action = "fill",
                fillColor = colors.emptyBar,
                roundedRectRadii = {xRadius = 4, yRadius = 4},
            })
            bar:show()
            table.insert(EdgeDock.bars, {
                canvas = bar,
                slotIndex = i,
            })
        end
    end

    -- 刷新所有小条（复用 canvas，只更新位置和内容）
    function EdgeDock.refreshBars()
        -- 如果 bars 还没初始化，先初始化
        if #EdgeDock.bars == 0 then
            EdgeDock.initBars()
            return
        end

        -- 获取当前模式的颜色
        local colors = EdgeDock.getCurrentColors()

        -- 获取当前屏幕
        local screen = EdgeDock.getCurrentScreen()

        for i = 1, EdgeDock.config.maxSlots do
            local bar = EdgeDock.bars[i]
            if not bar or not bar.canvas then goto continue end

            -- 更新小条位置（支持多显示器切换）
            local x, y, w, h = EdgeDock.getSlotPosition(i, screen)
            bar.canvas:frame({x = x, y = y, w = w, h = h})

            local slot = EdgeDock.slots[i]

            -- 安全地移除旧内容（使用 pcall 避免索引越界错误）
            pcall(function() bar.canvas:removeElement(1) end)

            if slot then
                -- 有窗口 - 应用图标颜色
                local iconColor = EdgeDock.getAppIconColor(slot.appName) or {alpha = 0.85, red = 0.5, green = 0.5, blue = 0.5}
                local brightColor = EdgeDock.brightenColor(iconColor, 1.25)

                bar.canvas:appendElements({
                    type = "rectangle",
                    action = "fill",
                    fillColor = brightColor,
                    roundedRectRadii = {xRadius = 4, yRadius = 4},
                })
            else
                -- 空槽位
                bar.canvas:appendElements({
                    type = "rectangle",
                    action = "fill",
                    fillColor = colors.emptyBar,
                    roundedRectRadii = {xRadius = 4, yRadius = 4},
                })
            end

            ::continue::
        end
    end
end
