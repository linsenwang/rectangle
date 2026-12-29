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

    -- 拔插屏幕时连 allScreens、id 和鼠标所在屏幕都可能暂时不可读。
    local function read(fn, ...)
        if not fn then return end
        local ok, value = pcall(fn, ...)
        if ok then return value end
    end

    local function bounds(screen)
        local f = screen and read(screen.frame, screen)
        if f and f.w > 0 and f.h > 0 then return f end
    end

    function EdgeDock.getCurrentScreenObject()
        return read(hs.mouse.getCurrentScreen) or read(hs.screen.mainScreen)
    end

    function EdgeDock.getCurrentScreen()
        return bounds(EdgeDock.getCurrentScreenObject())
    end

    -- 鼠标事件只读缓存；显示器失联时不沿用旧坐标。
    function EdgeDock.refreshScreenCache()
        local list = {}
        for _, s in ipairs(read(hs.screen.allScreens) or {}) do
            local id = read(s.id, s)
            local f = id and bounds(s)
            if f then list[#list + 1] = {id=id, frame=f} end
        end
        EdgeDock.screenCache = list
    end

    function EdgeDock.cachedFrame(id)
        for _, display in ipairs(EdgeDock.screenCache or {}) do
            if display.id == id then return display.frame end
        end
    end

    -- 小条的占用或颜色变化不影响选屏。单屏直接复用缓存，避免 getCurrentScreen 再次枚举。
    function EdgeDock.barScreen()
        local list, id = EdgeDock.screenCache, EdgeDock.currentBarScreenId
        if list and #list == 1 then return list[1].frame, list[1].id end
        local cached = id and EdgeDock.cachedFrame(id)
        if cached then return cached, id end
        if not list or #list == 0 then return end
        local pos = read(hs.mouse.absolutePosition)
        if pos then return EdgeDock.screenAtPoint(pos.x, pos.y) end
        return list[1].frame, list[1].id
    end

    -- 按坐标取屏幕（纯内存计算）：返回 frame, 屏幕 id
    -- 坐标落在两块屏幕之间的空隙时取最近的一块
    function EdgeDock.screenAtPoint(x, y)
        local list = EdgeDock.screenCache
        if not list or #list == 0 then return end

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

    -- 读不到屏幕列表时不能贸然跨屏移动。已确认原屏拔出时才回退到鼠标所在屏幕。
    function EdgeDock.getScreenById(screenId, cache)
        local screens = cache and cache.screens or read(hs.screen.allScreens)
        if not screens or #screens == 0 then return nil, true end
        if cache then cache.screens = screens end
        local incomplete
        for _, s in ipairs(screens) do
            local id = read(s.id, s)
            if not id then incomplete = true
            elseif id == screenId then return s end
        end
        return nil, incomplete
    end

    -- 同时返回屏幕对象，重排时可直接匹配显示器边距，无需再按坐标遍历屏幕。
    function EdgeDock.getSlotScreenFrame(slot, cache)
        local id = slot and slot.screenId
        local screen, incomplete
        if id then screen, incomplete = EdgeDock.getScreenById(id, cache) end
        if incomplete then return end
        if not screen then
            screen = EdgeDock.getCurrentScreenObject()
            id = screen and read(screen.id, screen)
            if not id then return end
        end
        local frame = cache and cache[id] or bounds(screen)
        if cache then cache[id] = frame end
        return frame, screen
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

    -- 避免在每次停靠、恢复时给所有 canvas 发相同的位置更新。
    local function updateFrame(bar, x, y, w, h)
        local f = bar.frame
        if f.x == x and f.y == y and f.w == w and f.h == h then return end
        bar.frame = {x = x, y = y, w = w, h = h}
        bar.canvas:frame(bar.frame)
    end

    -- 创建/刷新右侧遮罩条（2px宽，遮挡可能被推出的窗口边缘）
    function EdgeDock.refreshMask(screen)
        if EdgeDock.config.showMask == false then
            if EdgeDock.mask then
                EdgeDock.mask:delete()
                EdgeDock.mask = nil
            end
            return
        end

        local color = EdgeDock.getCurrentColors().mask
        screen = screen or EdgeDock.barScreen()
        if not screen then return end
        local frame = {x = screen.x + screen.w - 2, y = screen.y, w = 2, h = screen.h}
        if EdgeDock.mask then
            EdgeDock.mask:frame(frame)
            EdgeDock.mask:elementAttribute(1, "fillColor", color)
            return
        end
        EdgeDock.mask = hs.canvas.new(frame)
        EdgeDock.mask:appendElements({type = "rectangle", action = "fill", fillColor = color})
        EdgeDock.mask:level(hs.canvas.windowLevels.overlay)
        EdgeDock.mask:show()
    end

    function EdgeDock.clearBars()
        for _, bar in ipairs(EdgeDock.bars) do
            if bar.canvas then bar.canvas:delete() end
        end
        EdgeDock.bars = {}
        EdgeDock.currentBarScreenId = nil
    end

    function EdgeDock.initBars()
        EdgeDock.clearBars()
        EdgeDock.refreshBars()
    end

    -- 每个小条只创建一个矩形，外观或占用变化时仅更新它的颜色。
    function EdgeDock.refreshBars(screen, id)
        local colors = EdgeDock.getCurrentColors()
        if not screen then screen, id = EdgeDock.barScreen() end
        if not screen then return end
        if id then EdgeDock.currentBarScreenId = id end

        for i = 1, EdgeDock.config.maxSlots do
            local x, y, w, h = EdgeDock.getSlotPosition(i, screen)
            local slot = EdgeDock.slots[i]
            -- 应用色按应用名和外观缓存。直接比较缓存引用，外观切换时缓存会失效。
            local color = slot and EdgeDock.getAppIconColor(slot.appName) or colors.emptyBar
            local bar = EdgeDock.bars[i]
            if not bar then
                local frame = {x = x, y = y, w = w, h = h}
                local canvas = hs.canvas.new(frame)
                canvas:level(hs.canvas.windowLevels.popUpMenu)
                canvas:appendElements({
                    type = "rectangle",
                    action = "fill",
                    fillColor = slot and EdgeDock.brightenColor(color, 1.25) or color,
                    roundedRectRadii = {xRadius = 4, yRadius = 4},
                })
                canvas:show()
                EdgeDock.bars[i] = {canvas = canvas, slotIndex = i, frame = frame, color = color}
            else
                updateFrame(bar, x, y, w, h)
                if bar.color ~= color then
                    bar.canvas:elementAttribute(1, "fillColor", slot and EdgeDock.brightenColor(color, 1.25) or color)
                    bar.color = color
                end
            end
        end
    end
end
