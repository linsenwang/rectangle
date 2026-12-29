-- lua tests/control_settings.lua。用独立副本模拟本机偏好的序列化与配置重载。
local function clone(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for k, v in pairs(value) do result[k] = clone(v) end
    return result
end

local safari = {name="Safari", bundle="com.apple.Safari"}
local notes = {name="Notes", bundle="com.apple.Notes"}
local wechat = {name="微信", bundle="com.tencent.xinWeChat"}
local front = {name=function() return safari.name end, bundleID=function() return safari.bundle end}
local saved, fail, writes = nil, false, 0
hs = {
    settings = {
        get = function(key)
            assert(key == "rectangle.controls.v1")
            return clone(saved)
        end,
        set = function(key, data)
            assert(key == "rectangle.controls.v1")
            if fail then error("mock write failed") end
            saved, writes = clone(data), writes + 1
        end,
    },
    application = {
        frontmostApplication = function() return front end,
        watcher = {new=function() return {start=function() end, stop=function() end} end},
    },
}
function isWeChatAppName(name) return name == "微信" or name == "WeChat" end

local settings
local function reload(exclusions, dock, allowlist)
    AppExclusionsConfig = {apps=exclusions or {}}
    EdgeDockConfig = {appRules=dock or {}, hoverDelay=0.1, hideDelay=0.2, autoReopen=true}
    VerificationCodeConfig = {enabled=true, autoPaste=true, pasteAllowlist=allowlist}
    local before = writes
    settings = dofile("lib/control_settings.lua")
    dofile("lib/app_exclusions.lua")
    assert(writes == before, "加载配置不能回写偏好")
end
local function change(app, action, field, value, bundle)
    local before = writes
    local accepted = settings.change(app, {action=action, field=field, value=value, bundle=bundle})
    assert(writes == before + (accepted and 1 or 0), "只有有效改动才写入一次偏好")
    return accepted
end

reload()
local initial = settings.read(safari)
assert(not initial.paste.restricted and initial.paste.enabled and not initial.paste.fixed)
assert(not initial.fixedExclusions and not next(initial.excluded))
assert(not initial.dock.fixed and not initial.dock.custom)
assert(not change({}, "exclude", "snap", true))
assert(not change(safari, "exclude", "unknown", true))
assert(not change(safari, "exclude", "snap", 1))
for _, feature in ipairs({"gestures", "snap", "reflow"}) do
    assert(change(safari, "exclude", feature, true))
    assert(AppExclusions.frontmost(feature), "面板改动应立即更新前台应用规则")
end
assert(not next(settings.read(notes).excluded))
assert(change(safari, "exclude", "snap", false))
assert(not AppExclusions.frontmost("snap") and AppExclusions.frontmost("gestures"))
assert(change({name="NoID"}, "exclude", "snap", true))

-- 仅按应用名写入 Dock，允许 0 和 false，其他字段沿用默认设置。
assert(not change({}, "dock", "hideDelay", 1))
assert(not change(safari, "dock", "unknown", true))
assert(not change(safari, "dock", "autoReopen", 0))
for _, value in ipairs({-1, "0", math.huge, 0/0}) do
    assert(not change(safari, "dock", "hideDelay", value))
end
assert(change(safari, "dock", "hoverDelay", 0))
assert(change(safari, "dock", "autoReopen", false))
assert(change(wechat, "dock", "hideDelay", 0.4))
assert(saved.dock.WeChat.hideDelay == 0.4 and not saved.dock["微信"])
assert(settings.read(notes).dock.autoReopen)

-- 消息不能指定要授权的新应用，删除时可以指定清单中已有的目标。
assert(not change(safari, "allow", nil, true))
assert(not change(safari, "restrict", nil, "true"))
assert(change(safari, "restrict", nil, true))
assert(next(VerificationCodeConfig.pasteAllowlist) == nil, "空白名单仅复制")
assert(not change({name="NoID"}, "allow", nil, true, notes.bundle))
assert(not change({bundle=""}, "allow", nil, true))
assert(not change(safari, "allow", nil, 1))
assert(change(safari, "allow", nil, true, notes.bundle))
assert(saved.allowed[safari.bundle] and not saved.allowed[notes.bundle])
assert(not change(safari, "allow", nil, false, notes.bundle))
assert(change(notes, "allow", nil, true))
assert(table.concat(settings.read(safari).paste.allowed, ",") == "com.apple.Notes,com.apple.Safari")
assert(change(safari, "allow", nil, false, notes.bundle))
assert(not VerificationCodeConfig.pasteAllowlist[notes.bundle])

reload()
local restored = settings.read(safari)
assert(restored.excluded.gestures and restored.excluded.reflow and not restored.excluded.snap)
assert(AppExclusions.frontmost("reflow") and settings.read({name="NoID"}).excluded.snap)
assert(restored.dock.custom and restored.dock.hoverDelay == 0 and restored.dock.hideDelay == 0.2)
assert(not restored.dock.autoReopen and settings.read(wechat).dock.hideDelay == 0.4)
assert(restored.paste.restricted and #restored.paste.allowed == 1)
assert(VerificationCodeConfig.pasteAllowlist[safari.bundle])
fail = true
assert(not pcall(change, safari, "allow", nil, false, safari.bundle))
fail = false
assert(VerificationCodeConfig.pasteAllowlist[safari.bundle] and saved.allowed[safari.bundle])
assert(change(safari, "restrict", nil, false))
reload()
assert(VerificationCodeConfig.pasteAllowlist == nil and not settings.read(safari).paste.restricted)
assert(change(safari, "restrict", nil, true))
assert(VerificationCodeConfig.pasteAllowlist[safari.bundle], "重新启用限制时保留清单")

-- 即使文件按名称设置，面板按 bundle ID 保存，仍由文件统一管理。
reload({Safari={snap=true}})
local named = settings.read(safari)
assert(named.fixedExclusions and named.excluded.snap and not named.excluded.reflow)
assert(AppExclusions.frontmost("snap") and not AppExclusions.frontmost("gestures"))

-- 固定规则只覆盖本次运行，移除固定规则后仍可恢复之前的面板设置。
reload({["COM.APPLE.SAFARI"]={snap=true}, Notes=true},
    {Safari={hideDelay=0.7}, WeChat={autoReopen=false}}, {[notes.bundle]=true})
local fixed = settings.read(safari)
assert(fixed.fixedExclusions and fixed.excluded.snap and not fixed.excluded.gestures)
assert(not AppExclusions.frontmost("reflow") and AppExclusions.frontmost("snap"))
assert(settings.read(notes).fixedExclusions and settings.read(notes).excluded.reflow)
assert(not change(safari, "exclude", "snap", false))
assert(fixed.dock.fixed and fixed.dock.hoverDelay == 0.1 and fixed.dock.hideDelay == 0.7)
assert(fixed.dock.autoReopen and not settings.read(wechat).dock.autoReopen)
assert(not change(wechat, "dock", "autoReopen", true))
assert(not change(safari, "resetDock"))
assert(fixed.paste.fixed and fixed.paste.allowed[1] == notes.bundle)
assert(not VerificationCodeConfig.pasteAllowlist[safari.bundle])
assert(not change(safari, "allow", nil, true))
assert(not change(safari, "restrict", nil, false))
reload(nil, nil, {})
assert(settings.read(safari).paste.fixed and not change(safari, "allow", nil, true))
assert(not next(VerificationCodeConfig.pasteAllowlist))

reload()
assert(VerificationCodeConfig.pasteAllowlist[safari.bundle] and not settings.read(safari).dock.autoReopen)
assert(change(safari, "exclude", "gestures", false))
assert(change(safari, "exclude", "reflow", false))
assert(change(safari, "resetDock"))
reload()
assert(not saved.excluded[safari.bundle] and not next(settings.read(safari).excluded))
assert(not saved.dock.Safari and settings.read(safari).dock.autoReopen and not settings.read(safari).dock.custom)
assert(settings.read(wechat).dock.hideDelay == 0.4)

-- 重载不发布异常字段。保留有效的 0 和 false，后续编辑也不能带回坏值。
saved.dock.Safari = {hoverDelay="1",hideDelay=0,autoReopen=false}
saved.dock.Notes = {hoverDelay=-1,hideDelay=math.huge,autoReopen="false"}
reload()
local clean = settings.read(safari).dock
assert(clean.hoverDelay==0.1 and clean.hideDelay==0 and not clean.autoReopen)
assert(saved.dock.Safari.hoverDelay=="1" and not EdgeDockConfig.appRules.Notes)
assert(change(safari,"dock","hideDelay",0.05))
assert(saved.dock.Safari.hoverDelay==nil and EdgeDockConfig.appRules.Safari.autoReopen==false)
assert(change(notes,"resetDock") and not saved.dock.Notes)
print("control_settings OK")
