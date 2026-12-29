-- 模拟 WebView 与消息队列，验证页面不能更换授权对象或跨会话调用旧回调。
package.path = "./lib/?.lua;" .. package.path
local bindings, views, stored, last = {}, {}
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
    json = {encode=function(data) last=data return "{}" end},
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
    function view:asHSWindow() return nil end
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
    count=function() return 5 end,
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
v.send({action="clear",scope="one",source="trackpad",field="z",confirmed=true})
assert(cleared.n==2 and cleared[1]=="trackpad" and cleared[2]=="z")
v.send({action="manual",field="night",value=true})
assert(manual and last.manual.night)
bindings.performance()
assert(not v.bridge.callback and last.page=="performance")
v.send({action="manual",field="night",value=false})
assert(manual)
local current = views[2]
current.send({body={action="metrics"}})
assert(not last.enabled and #last.rows==0 and current.js:match("^renderMetrics"))
current.send({action="monitor",value=true})
assert(Performance.isEnabled() and hs.window.get ~= originalGet)
current.send({action="monitor",value=false})
assert(not Performance.isEnabled() and hs.window.get == originalGet)
current:delete()
assert(not current.bridge.callback)
print("control_center OK")
