-- 本地控制面板。打开前锁定目标应用，页面不能自行指定新授权的应用。
local settings = require("control_settings")
local Feedback = require("feedback")
local M = {}
ControlCenter = M
local active
local gestureKeys = {close=true, cmdClick=true, switch=true, d=true, z=true}

local function training()
    local gestures = package.loaded.input_gestures
    return type(gestures) == "table" and gestures.training
end

local function metrics()
    return {enabled=Performance.isEnabled(), rows=Performance.snapshot(),
        threshold=Performance.slowWindowMs, version=Performance.version()}
end

local function state(app)
    local s = settings.read(app)
    s.manual = {}
    for name, service in pairs({night=NightShift, menu=MenuBarAutoHide}) do
        if service.isManual and service.policy and service.policy.started then
            s.manual[name] = service.isManual()
        end
    end
    local model = training()
    if model then
        s.samples = {}
        for _, source in ipairs({"mouse","trackpad"}) do
            local counts = {}
            for k in pairs(gestureKeys) do counts[k] = model.count(source,k) end
            s.samples[source] = counts
        end
    end
    return s
end

local function apply(app, msg)
    if msg.action == "manual" then
        local service = ({night=NightShift, menu=MenuBarAutoHide})[msg.field]
        if not service or not service.policy or not service.policy.started
            or not service.setManual or type(msg.value) ~= "boolean" then return false end
        service.setManual(msg.value)
    elseif msg.action == "clear" then
        local model = training()
        if not model or msg.confirmed ~= true then return false end
        if msg.scope == "all" then return model.clear() end
        if msg.source ~= "mouse" and msg.source ~= "trackpad" then return false end
        if msg.scope == "one" and gestureKeys[msg.field] then return model.clear(msg.source, msg.field) end
        if msg.scope == "device" then return model.clear(msg.source) end
        return false
    elseif msg.action == "monitor" and type(msg.value) == "boolean" then
        Performance.setEnabled(msg.value)
    elseif msg.action == "resetMetrics" then
        Performance.reset()
    else
        return settings.change(app, msg)
    end
    return true
end

local function receive(session, message)
    if active ~= session or type(message) ~= "table" then return end
    local msg = message.body or message
    if type(msg) ~= "table" then return end
    local function render(fn, data)
        session.view:evaluateJavaScript(fn .. "(" .. hs.json.encode(data) .. ")")
    end
    if msg.action == "metrics" then
        if msg.version == Performance.version() then return end
        return render("renderMetrics", metrics())
    end
    local s
    if msg.action == "ready" or msg.action == "refresh" then
        s = state(session.app)
        if msg.action == "ready" then s.page = session.page end
    else
        local ok, result = pcall(apply, session.app, msg)
        local monitoring = msg.action == "monitor" or msg.action == "resetMetrics"
        s = monitoring and metrics() or state(session.app)
        s.notice = ok and result and "已更新" or "未能更新，请检查配置"
        if monitoring then return render("renderMetrics", s) end
    end
    render("renderSettings", s)
end

local function targetApp()
    local front = hs.application.frontmostApplication()
    local app = {name=front and front:name(), bundle=front and front:bundleID()}
    if app.bundle == "org.hammerspoon.Hammerspoon" then return active and active.app or {} end
    return app
end

function M.show(page)
    -- 前台应用刚退出时仍可查看全局设置，但不继承上一个应用的编辑权限。
    local ok, app = pcall(targetApp)
    if not ok then app = {} end
    local screen = Feedback.pointerFrame()
    if not screen or screen.w <= 32 or screen.h <= 64 then return false end
    local file = io.open(hs.configdir .. "/lib/control_center.html", "r")
    if not file then return false end
    local html = file:read("a")
    file:close()
    if not html or html == "" then return false end
    local w, h = math.min(850, screen.w-32), math.min(640, screen.h-64)
    local frame = {x=screen.x+(screen.w-w)/2, y=screen.y+(screen.h-h)/2, w=w, h=h}
    local session = {app=app, page=page == "performance" and "performance" or "app"}
    local bridge = hs.webview.usercontent.new("rectangle")
    bridge:setCallback(function(message) receive(session, message) end)
    local view = hs.webview.new(frame, {privateBrowsing=true, javaScriptCanOpenWindowsAutomatically=false}, bridge)
    if not view then bridge:setCallback(nil) return false end
    if active then active.view:delete() end
    session.view, session.bridge, active = view, bridge, session
    view:windowStyle({"titled","closable","resizable"}):windowTitle("Rectangle · 控制面板")
    view:allowNewWindows(false):allowTextEntry(true):closeOnEscape(true):deleteOnClose(true)
    view:policyCallback(function(kind, _, info)
        if kind == "navigationAction" then
            local url = info.request and info.request.URL
            if type(url) == "table" then url = url.url end
            return url == "about:blank"
        end
        return kind == "navigationResponse"
    end)
    view:windowCallback(function(event)
        if event == "closing" then
            if active == session then active = nil end
            bridge:setCallback(nil)
            session.bridge, session.view = nil, nil
        end
    end)
    view:html(html)
    view:show():bringToFront()
    local window = view:hswindow()
    if window then window:focus() end
    return true
end

Shortcuts.bind("controls", function() M.show() end)
Shortcuts.bind("performance", function() M.show("performance") end)
return M
