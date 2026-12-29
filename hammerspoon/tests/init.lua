-- 按真实 init.lua 顺序加载。只读取项目源码，所有系统接口、状态文件和按键均使用模拟对象。
local function noop() end
local function list() return {} end
local function chain(self) return self end
local function disabled() error("禁止执行外部操作") end
local function missing() return nil, "mock missing file", 2 end
io.open, io.popen, os.remove, os.rename, os.execute = missing, disabled, disabled, disabled, disabled
os.getenv = function(key) if key == "HOME" then return "/test" end end
local function constants()
    local n = 0
    return setmetatable({}, {__index=function(t,k) n=n+1 t[k]=n return n end})
end
local function start(self) self.enabled=true return self end
local function stop(self) self.enabled=false return self end
local function enabled(self) return self.enabled==true end
local function watcher(cb)
    return {start=start, stop=stop, running=enabled, isEnabled=enabled, callback=cb}
end
local function events()
    local t = constants()
    t.new = watcher
    return t
end
local function timer(delay, fn)
    assert(type(delay)=="number" and type(fn)=="function")
    return watcher(fn)
end
local function started(delay, fn) return timer(delay,fn):start() end
local function rect(x,y,w,h) return {x=x,y=y,w=w,h=h} end
local mt = {frame=function() return rect(0,25,1600,875) end}
local screen = setmetatable({id=function() return 1 end, name=function() return "Built-in" end,
    fullFrame=function() return rect(0,0,1600,900) end}, {__index=mt})
local function current() return screen end
local function newSocket(port)
    return {info=function() return {localPort=port} end, send=chain, receive=chain, close=stop, closed=noop}
end
local function filter()
    return {subscribe=chain, unsubscribeAll=chain, setSortOrder=chain, getWindows=list}
end
local wf = events()
wf.new = filter
local keys, dialogs, notices, loads, seen = 0, {}, {}, 0, {}
local function bind(mods,key,press,release)
    local chord = table.concat(mods, "+") .. "/" .. key
    assert(not seen[chord], "重复快捷键 " .. chord)
    seen[chord] = true
    keys = keys+1
    return {enabled=true, enable=start, disable=stop, press=press, release=release}
end
local function newCanvas()
    return {show=chain, appendElements=chain, frame=chain, level=chain, delete=noop,
        imageFromCanvas=function()return{size=chain}end}
end
local function attributes(path)
    if path=="/test" then return {uid=501} end
    if path:match("^%./bin/") then return {modification=1} end
end
local reloads, shutdowns = 0, 0
hs = {
    configdir=".", shutdownCallback=function() shutdowns=shutdowns+1 end,
    console={maxOutputHistory=noop}, allowAppleScript=noop, reload=function() reloads=reloads+1 end,
    timer={secondsSinceEpoch=function() return 100 end, absoluteTime=function() return 1 end,
        new=timer, doEvery=started, doAfter=started, delayed={new=timer}},
    host={interfaceStyle=noop}, settings={get=noop,set=disabled,clear=disabled},
    hotkey={bind=bind}, keycodes={map=constants()}, alert={defaultStyle={},show=noop},
    window={get=noop, focusedWindow=noop, allWindows=list, orderedWindows=list, filter=wf},
    application={watcher=events(),frontmostApplication=noop,applicationsForBundleID=list,
        runningApplications=list, get=noop},
    geometry={rect=rect},getObjectMetatable=function(name) assert(name=="hs.screen") return mt end,
    screen={allScreens=function() return {screen} end, mainScreen=current,primaryScreen=current,watcher=events()},
    canvas={new=newCanvas,windowLevels=constants(),windowBehaviors=constants()},
    distributednotifications={new=watcher}, caffeinate={watcher=events()},
    eventtap={event={types=constants(),properties=constants()},new=function(_,cb) return watcher(cb) end},
    mouse={getCurrentScreen=current,absolutePosition=function()return{x=10,y=10} end},
    task={new=function() return {start=start,terminate=stop} end}, execute=disabled,
    fs={attributes=attributes,dir=function() return string.gmatch("config.lua window_context.lua","%S+") end,
        volume={allVolumes=list,new=watcher}},
    menubar={new=function()return{setIcon=chain,setTooltip=chain,setTitle=chain,setMenu=chain,delete=noop}end},
    styledtext={defaultFonts={boldSystem={name="System"}}},
    battery={percentage=function() return 70 end,powerSource=function()return "Battery Power"end,watcher=events()},
    wifi={currentNetwork=noop,interfaceDetails=list,watcher=events()},
    network={interfaces=list,configuration={open=function()return{monitorKeys=chain,setCallback=chain,start=start}end}},
    audiodevice={allOutputDevices=list}, socket={udp={new=newSocket,server=newSocket}},
    notify={new=function(info) return {send=function() notices[#notices+1]=info end} end},
    dialog={blockAlert=function(_,detail) dialogs[#dialogs+1]=detail end},
}
package.preload["hs.ipc"] = function() end
local orig = loadfile
loadfile = function(file,mode)
    loads=loads+1
    return orig(file,mode)
end
dofile("init.lua")
assert(#dialogs==0,table.concat(dialogs,"\n"))
assert(#notices==1 and notices[1].title:find("已加载",1,true))
assert(loads==1,"启动只应补查未加载的脚本")
assert(keys>40 and NightShift.policy.started and require("battery_control").policy.started)
assert(not EdgeDock.mouseWatcher:isEnabled() and not EdgeDock.validationTimer:running())
assert(#Shortcuts.problems==0 and #Shortcuts.help()>0)
assert(package.loaded.window_utils == package.loaded.window_geometry)
assert(package.loaded.auto_dock == package.loaded.edge_dock_automation)

-- 切屏期间焦点窗口失联，仍然能查看其余屏幕。没有屏幕时给出明确提示。
local originalFocus, originalScreens = hs.window.focusedWindow, hs.screen.allScreens
local text, style
hs.alert.show = function(msg, options) text, style=msg, options end
hs.window.focusedWindow = function() return {screen=disabled} end
Shortcuts.get("info").handle.press()
assert(text:find("Built-in",1,true))
assert(style.textStyle.paragraphStyle.alignment=="left")
hs.screen.allScreens = function() return {{frame=disabled},screen} end
Shortcuts.get("info").handle.press()
assert(text:find("屏幕 2 Built-in",1,true))
hs.mouse.getCurrentScreen = disabled
Shortcuts.get("help").handle.press()
hs.mouse.getCurrentScreen = current
hs.screen.allScreens = list
Shortcuts.get("info").handle.press()
assert(text:find("暂未就绪",1,true))
hs.window.focusedWindow, hs.screen.allScreens = originalFocus, originalScreens

-- 听写按键仍按住时无需解析全部文件。松开后仍要先预检再重载。
local writer=require("capswriter")
local dictate=Shortcuts.get("dictate").handle
dictate.press()
assert(writer.isCapturing() and not Shortcuts.inCallback)
assert(ReloadChecked()==false and reloads==0 and loads==1)
dictate.release()
assert(not writer.isCapturing())
ReloadChecked()
assert(reloads==1 and loads==4)
loadfile = function(file,mode)
    if file == "./lib/window_context.lua" then return nil, file..":8: mock error" end
    return orig(file,mode)
end
ReloadChecked()
assert(reloads==1 and #dialogs==1 and dialogs[1]:match("mock error"))
assert(KeyboardLock.tap:isEnabled())
hs.shutdownCallback()
assert(not KeyboardLock.tap:isEnabled() and shutdowns==1,"退出清理应调用先前的回调且仅一次")
print("init OK")
