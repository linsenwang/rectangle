-- 模拟键盘事件和可能在 stop 后才送达的回调，不安装真实事件监听。
package.path = "./lib/?.lua;" .. package.path
local timers, taps, alerts = {}, {}, {}
local shutdowns = 0
local types = {keyDown=1,keyUp=2,systemDefined=3}
hs = {
    timer = {doAfter=function(delay, fn)
        local timer = {delay=delay, fire=fn, stop=function(self) self.stopped=true end}
        timers[#timers+1] = timer
        return timer
    end},
    eventtap = {
        event = {types=types, properties={keyboardEventAutorepeat=9}},
        new = function(events, fn)
            local tap = {events=events, handle=fn}
            function tap:start() self.enabled=true return self end
            function tap:stop() self.enabled=false end
            function tap:isEnabled() return self.enabled==true end
            taps[#taps+1] = tap
            return tap
        end,
    },
    keycodes = {map={l=37,k=40}},
    shutdownCallback = function() shutdowns=shutdowns+1 end,
}
local shortcut = {label="⌃ L"}
Shortcuts = {get=function(id) assert(id=="lock") return shortcut end}
Alert = {show=function(text, options)
    assert(options.channel=="keyboard_lock")
    alerts[#alerts+1] = text
end}
KeyboardLockConfig = {autoUnlockAfter=60}
local function event(kind, code, mods, repeated)
    return {
        getType=function() return kind end, getKeyCode=function() return code end,
        getFlags=function() return mods or {} end,
        getProperty=function(_, id) assert(id==9) return repeated and 1 or 0 end,
    }
end
local toggle = event(types.keyDown,37,{ctrl=true})
local up = event(types.keyUp,37)
local repeated = event(types.keyDown,37,{ctrl=true},true)
local ordinary = event(types.keyDown,40)
local lock = dofile("lib/keyboard_lock.lua")
local tap = lock.tap
assert(KeyboardLock==lock and shortcut.active() and #tap.events==3)
assert(not tap.handle(ordinary) and not tap.handle(up))
assert(not tap.handle(event(types.keyDown,37,{ctrl=true,shift=true})))
assert(not tap.handle(repeated) and not lock.isLocked())
assert(tap.handle(toggle) and lock.isLocked())
assert(tap.handle(repeated) and tap.handle(up) and lock.isLocked())
assert(tap.handle(ordinary) and tap.handle(event(types.systemDefined)))
assert(#alerts==2 and #timers==2 and timers[1].delay==60 and timers[2].delay==0.5)
assert(tap.handle(toggle) and not lock.isLocked() and timers[1].stopped and timers[2].stopped)
assert(tap.handle(repeated) and tap.handle(up), "解锁键的连发和松键不能漏给当前应用")
assert(not tap.handle(ordinary) and not tap.handle(event(types.keyDown,37)))

lock.lock("cli")
assert(tap.handle(ordinary))
local before = #alerts
timers[2].fire()
assert(tap.handle(ordinary) and #alerts==before, "旧提示的回调不能重置新一轮的提示")
timers[1].fire()
assert(lock.isLocked(), "旧自动解锁回调不能解除新锁")
timers[3].fire()
assert(not lock.isLocked() and timers[4].stopped)
assert(not tap.handle(ordinary))

-- 重载同一脚本后只留一份监听，旧回调失效；关闭时仍链到先前的退出处理。
lock.lock("cli")
KeyboardLockConfig = {toggleKey="k", toggleMods={"alt"}, blockMediaKeys=false}
local replacement = dofile("lib/keyboard_lock.lua")
assert(not tap:isEnabled() and not lock.isLocked() and not tap.handle(toggle))
assert(timers[5].stopped and not replacement.isLocked() and #replacement.tap.events==2)
local custom = event(types.keyDown,40,{alt=true})
assert(replacement.tap.handle(custom) and replacement.isLocked())
replacement.unlock("cli")
assert(not replacement.tap.handle(ordinary))
replacement.lock("cli")
before = #alerts
hs.shutdownCallback()
assert(not replacement.isLocked() and not replacement.tap:isEnabled() and shutdowns==1)
assert(#alerts==before and not replacement.tap.handle(custom))
shortcut.invalid = true
local disabled = dofile("lib/keyboard_lock.lua")
disabled.lock("cli")
assert(not disabled.isLocked() and not shortcut.active(), "不可用的快捷键不能留下无法解锁的状态")

-- 后续模块可能在键盘锁之后安装退出处理。重启监听不能把同一个回调串进链中两次。
shortcut.invalid = nil
local active = dofile("lib/keyboard_lock.lua")
local show = Alert.show
Alert.show = function() error("模拟显示器切换中") end
assert(not active.tap.handle(custom) and not active.isLocked(),
    "启停处理出错并放行时，不能默默进入锁定状态")
Alert.show = show
assert(not active.tap.handle(event(types.keyUp,40)) and not active.tap.handle(ordinary))
local oldShutdown, calls = hs.shutdownCallback, 0
hs.shutdownCallback = function()
    calls = calls + 1
    assert(calls == 1, "重启监听不能造成退出回调递归")
    oldShutdown()
end
active.stop()
assert(active.start() and active.start() and active.tap.handle(custom))
hs.shutdownCallback()
assert(calls==1 and shutdowns==2 and not active.isLocked() and not active.tap:isEnabled())
print("keyboard_lock OK")
