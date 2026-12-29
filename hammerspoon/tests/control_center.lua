-- 模拟 WebView 与消息队列，验证页面不能更换授权对象或跨会话调用旧回调。
package.path = "./lib/?.lua;" .. package.path
local bindings, views, stored, last = {}, {}
local encodes, counts = 0, 0
local bundle = "com.example.Reader"
local function nop() end
hs = {
    configdir = ".",
    application = {frontmostApplication=function() return {
        name=function() return "Reader" end, bundleID=function() return bundle end,
    } end},
    mouse = {getCurrentScreen=function() return {
        frame=function() return {x=-1400, y=0, w=1400, h=900} end,
    } end},
    timer = {absoluteTime=function() return 1 end},
    settings = {get=nop, set=function(_, data) stored=data end},
    json = {encode=function(data) encodes=encodes+1 last=data return "{}" end},
    window = {},
    webview = {usercontent={new=function(name)
        assert(name=="rectangle")
        return {setCallback=function(self, cb) self.callback=cb end}
    end}},
}
hs.webview.new = function(frame, options, bridge)
    assert(frame.x<0 and options.privateBrowsing and not options.javaScriptCanOpenWindowsAutomatically)
    local view = {bridge=bridge, send=bridge.callback}
    for _, name in ipairs({"windowTitle","windowStyle","closeOnEscape","deleteOnClose","allowTextEntry",
        "show","bringToFront"}) do view[name] = function(self) return self end end
    function view:allowNewWindows(value) assert(not value) return self end
    function view:hswindow() return nil end
    function view:windowCallback(fn) self.event=fn end
    function view:policyCallback(fn) self.policy=fn end
    function view:delete() self.event("closing") end
    function view:html(source)
        assert(source:find("rectangle.postMessage",1,true))
        self.send({body={action="ready"}})
    end
    function view:evaluateJavaScript(js) self.js=js end
    views[#views+1]=view
    return view
end

require("config")
require("performance")
local originalGet = function() end
hs.window.get = originalGet
require("performance_hooks")
assert(hs.window.get == originalGet)
require("control_settings")
require("app_exclusions")
Shortcuts = {bind=function(id, fn) bindings[id]=fn end}
local cleared, manual
package.loaded.input_gestures = {training={
    count=function() counts=counts+1 return 5 end,
    clear=function(...) cleared=table.pack(...) return true end,
}}
NightShift = {policy={started=true}, isManual=function() return manual==true end, setManual=function(b) manual=b end}
require("control_center")
bindings.controls()
local v=views[1]
assert(last.page=="app" and last.bundle==bundle and last.samples.mouse.close==5)
assert(v.policy("navigationAction",v,{request={URL={url="about:blank"}}}))
assert(not v.policy("navigationAction",v,{request={URL={url="https://example.org"}}}))
assert(not v.policy("navigationAction",v,{request={URL="file:///test"}}))
v.send({action="restrict",value=true})
bundle="com.example.Different"
v.send({action="allow",value=true,bundle=bundle})
assert(stored.allowed["com.example.Reader"] and not stored.allowed[bundle])
v.send({action="clear",scope="all"})
assert(not cleared)
-- clear(nil) 和 clear(device,nil) 在学习模块表示清空所有或整个设备。缺字段时必须拒绝。
for _, msg in ipairs({
    {scope="one",source="mouse"}, {scope="one",source="mouse",field="other"},
    {scope="one",field="z"}, {scope="device"}, {scope="device",source="other"},
}) do
    msg.action, msg.confirmed = "clear", true
    v.send(msg)
    assert(not cleared)
end
v.send({action="clear",scope="one",source="trackpad",field="z",confirmed=true})
assert(cleared.n==2 and cleared[1]=="trackpad" and cleared[2]=="z")
v.send({action="clear",scope="device",source="mouse",confirmed=true})
assert(cleared.n==1 and cleared[1]=="mouse")
v.send({action="clear",scope="all",confirmed=true})
assert(cleared.n==0)
NightShift.policy.started=false
v.send({action="manual",field="night",value=true})
assert(manual==nil)
NightShift.policy.started=true
v.send({action="manual",field="night",value=true})
assert(manual and last.manual.night)
bindings.performance()
assert(not v.bridge.callback and last.page=="performance")
v.send({action="manual",field="night",value=false})
assert(manual)
local current = views[2]
current.send({body={action="metrics"}})
assert(not last.enabled and #last.rows==0 and current.js:match("^renderMetrics"))
local oldVersion, oldEncodes, oldCounts = last.version, encodes, counts
assert(type(oldVersion)=="number" and last.threshold==30)
for _=1,100 do current.send({action="metrics",version=oldVersion}) end
assert(encodes==oldEncodes and counts==oldCounts, "未变化的指标不应复制或发送给页面")
current.send({action="monitor",value=true})
assert(Performance.isEnabled() and hs.window.get ~= originalGet)
assert(last.enabled and last.version~=oldVersion and counts==oldCounts)
local token=Performance.taskStarted("pending")
current.send({action="monitor",value=false})
assert(not Performance.isEnabled() and hs.window.get == originalGet)
assert(last.rows[1].running==1)
oldVersion=last.version
Performance.taskFinished(token,true)
current.send({action="metrics",version=oldVersion})
assert(last.version~=oldVersion and last.rows[1].running==0, "暂停后也应更新运行任务数")
current.send({action="resetMetrics"})
assert(#last.rows==0 and counts==oldCounts, "性能操作不需要读取手势样本")
-- 切屏时没有新屏幕不销毁旧面板。前台应用退出后不让新面板误改上个应用。
local getScreen = hs.mouse.getCurrentScreen
hs.screen = {mainScreen=nop}
hs.mouse.getCurrentScreen = nop
assert(not ControlCenter.show() and current.bridge.callback and #views==2)
local function unplugged() error("主屏已拔出") end
hs.mouse.getCurrentScreen = unplugged
assert(not ControlCenter.show() and current.bridge.callback and #views==2)
hs.mouse.getCurrentScreen = function() return {frame=unplugged} end
assert(not ControlCenter.show() and current.bridge.callback and #views==2)
hs.mouse.getCurrentScreen = getScreen
hs.application.frontmostApplication = function()
    return {name=function() error("AX unavailable") end}
end
assert(ControlCenter.show() and not current.bridge.callback)
assert(not last.name and not last.bundle)
local previous = stored
views[3].send({action="allow",value=true,bundle=bundle})
assert(stored==previous and not stored.allowed[bundle])
views[3]:delete()
assert(not views[3].bridge.callback)
print("control_center OK")
