-- 固定配置优先。面板只把用户明确修改的项目写入本机偏好，不改 config.lua。
local M = {}
local key = "rectangle.controls.v1"
local function copy(source)
    local result = {}
    if type(source) ~= "table" then return result end
    for k, v in pairs(source) do result[k] = v end
    return result
end
local saved = hs.settings.get(key)
if type(saved) ~= "table" then saved = {} end
for _, k in ipairs({"excluded", "dock", "allowed"}) do
    if type(saved[k]) ~= "table" then saved[k] = {} end
end

local fixedDock = copy(EdgeDockConfig.appRules)
local function validDockField(field, value)
    if field == "hoverDelay" or field == "hideDelay" then
        return type(value) == "number" and value >= 0 and value < math.huge
    end
    return field == "autoReopen" and type(value) == "boolean"
end

local fixedList = VerificationCodeConfig.pasteAllowlist
local function updateAllowlist()
    if fixedList ~= nil then return end
    if saved.restrict then VerificationCodeConfig.pasteAllowlist = saved.allowed
    else VerificationCodeConfig.pasteAllowlist = nil end
end

AppExclusionsConfig.panelApps = saved.excluded
for name, rule in pairs(saved.dock) do
    -- 旧偏好可能只有部分字段可用。加载时不回写，也不把异常延迟交给鼠标回调。
    if type(name) == "string" and not fixedDock[name] and type(rule) == "table" then
        local valid = {}
        for field, value in pairs(rule) do
            if validDockField(field, value) then valid[field] = value end
        end
        if next(valid) then EdgeDockConfig.appRules[name] = valid end
    end
end
updateAllowlist()

-- 先写入再发布，写偏好失败时沿用上一份有效设置。
local function persist(group, id, value)
    local nextSettings = copy(saved)
    if id then
        nextSettings[group] = copy(saved[group])
        nextSettings[group][id] = value
    else
        nextSettings[group] = value
    end
    hs.settings.set(key, nextSettings)
    saved = nextSettings
end

local features = {gestures=true, snap=true, reflow=true}
local function target(app)
    local name, id = app.name, app.bundle or app.name
    local dockName = name
    if name and isWeChatAppName and isWeChatAppName(name) and not fixedDock[name] then dockName = "WeChat" end
    return name, id, dockName
end

function M.read(app)
    local name, id, dockName = target(app)
    local exclude, locked = AppExclusions.describe(name, id)
    local config = EdgeDockConfig
    local rule = config.appRules[dockName] or {}
    local reopen = rule.autoReopen
    if reopen == nil then reopen = config.autoReopen end
    local allowed = fixedList
    if allowed == nil then allowed = saved.allowed end
    local ids = {}
    if type(allowed) == "table" then
        for bundle, value in pairs(allowed) do
            if type(bundle) == "string" and value == true then ids[#ids+1] = bundle end
        end
    end
    table.sort(ids)
    return {
        name=name, bundle=app.bundle, excluded=exclude, fixedExclusions=locked,
        dock={hoverDelay=rule.hoverDelay or config.hoverDelay, hideDelay=rule.hideDelay or config.hideDelay,
            autoReopen=reopen, fixed=fixedDock[dockName] ~= nil, custom=saved.dock[dockName] ~= nil},
        paste={restricted=VerificationCodeConfig.pasteAllowlist ~= nil, fixed=fixedList ~= nil,
            enabled=VerificationCodeConfig.enabled and VerificationCodeConfig.autoPaste, allowed=ids},
    }
end

function M.change(app, msg)
    local name, id, dockName = target(app)
    local action, field, value = msg.action, msg.field, msg.value
    if action == "exclude" and id and features[field] and type(value) == "boolean" then
        local _, locked = AppExclusions.describe(name, id)
        if locked then return false end
        local rule = copy(saved.excluded[id] or {})
        rule[field] = value or nil
        if not next(rule) then rule = nil end
        persist("excluded", id, rule)
        AppExclusionsConfig.panelApps = saved.excluded
        AppExclusions.refresh()
    elseif (action == "dock" or action == "resetDock") and name and not fixedDock[dockName] then
        local rule
        if action == "dock" then
            if not validDockField(field, value) then return false end
            rule = copy(EdgeDockConfig.appRules[dockName])
            rule[field] = value
        end
        persist("dock", dockName, rule)
        EdgeDockConfig.appRules[dockName] = rule
    elseif action == "restrict" and fixedList == nil and type(value) == "boolean" then
        persist("restrict", nil, value)
        updateAllowlist()
    elseif action == "allow" and fixedList == nil and saved.restrict and type(value) == "boolean" then
        -- 添加只允许来自打开面板时捕获的应用。删除可指定清单中的任意一项。
        local bundle = app.bundle
        if not value then bundle = msg.bundle end
        if type(bundle) ~= "string" or bundle == "" then return false end
        if not value and not saved.allowed[bundle] then return false end
        persist("allowed", bundle, value or nil)
        updateAllowlist()
    else
        return false
    end
    return true
end
return M
