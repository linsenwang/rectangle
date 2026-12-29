-- 按应用名或 bundle ID 暂停自动操作。前台规则只在切换应用或刷新配置时计算，
-- 手势和鼠标事件只读布尔值。空名单不启动 watcher，也不查询前台应用。
local M = {}
local features = {"gestures", "snap", "reflow"}
local rules, active, listeners = {}, {}, {}
local watcher
local panel, fixed = {}, {}

local function normalize(value)
    if type(value) == "string" and value ~= "" then return value:lower() end
end

local function appKeys(app, name)
    if not app then return normalize(name), nil end
    local okBundle, bundle = pcall(function() return app:bundleID() end)
    if not name then
        local ok, value = pcall(function() return app:name() end)
        if ok then name = value end
    end
    return normalize(name), okBundle and normalize(bundle) or nil
end

local function matches(feature, name, bundle)
    -- 应用名和 bundle ID 可以分别命中两种来源，配置文件对整个应用优先。
    local source = (fixed[name] or fixed[bundle]) and rules or panel
    local index = source[feature]
    return index ~= nil and (index[name] == true or index[bundle] == true)
end

function M.describe(name, bundle)
    name, bundle = normalize(name), normalize(bundle)
    local result = {}
    for _, feature in ipairs(features) do
        if matches(feature, name, bundle) then result[feature] = true end
    end
    return result, fixed[name] == true or fixed[bundle] == true
end

function M.frontmost(feature)
    return active[feature] == true
end

-- 自动重排还要跳过后台排除应用的窗口。
function M.window(win, feature)
    if not win or not (rules[feature] or panel[feature]) then return false end
    local ok, app = pcall(function() return win:application() end)
    return ok and matches(feature, appKeys(app))
end

function M.onChange(feature, fn)
    local group = listeners[feature] or {}
    listeners[feature] = group
    group[fn] = true
    return function() group[fn] = nil end
end

local function update(app, name)
    local key, bundle = appKeys(app, name)
    for _, feature in ipairs(features) do
        local paused = matches(feature, key, bundle)
        if paused ~= M.frontmost(feature) then
            active[feature] = paused
            for fn in pairs(listeners[feature] or {}) do
                local ok, err = pcall(fn, paused)
                if not ok then print("[AppExclusions] " .. feature .. " " .. tostring(err)) end
            end
        end
    end
end

local function compile(apps, destination)
    for key, rule in pairs(type(apps) == "table" and apps or {}) do
        local id = normalize(key)
        if id then
            if destination == rules then fixed[id] = true end
            for _, feature in ipairs(features) do
                if rule == true or (type(rule) == "table" and rule[feature] == true) then
                    destination[feature] = destination[feature] or {}
                    destination[feature][id] = true
                end
            end
        end
    end
end

function M.refresh()
    rules, panel, fixed = {}, {}, {}
    local config = AppExclusionsConfig or {}
    compile(config.apps, rules)
    compile(config.panelApps, panel)
    if not next(rules) and not next(panel) then
        if watcher then
            local old = watcher
            watcher = nil
            old:stop()
        end
        update(nil)
        return
    end
    if not watcher then
        local events = hs.application.watcher
        local current
        current = events.new(function(name, event, app)
            if watcher ~= current or event ~= events.activated then return end
            -- 没有应用对象时，不能把旧事件里的名称配给刚切换到前台的新应用。
            if not app then
                app = hs.application.frontmostApplication()
                if app then name = nil end
            end
            update(app, name)
        end)
        watcher = current
        watcher:start()
    end
    update(hs.application.frontmostApplication())
end

AppExclusions = M
M.refresh()
return M
