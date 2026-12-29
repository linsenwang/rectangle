-- ============================================
-- 键盘锁：临时锁定键盘，避免误触（擦键盘、宠物/小孩踩键盘等）
-- 快捷键：Ctrl+L 启停（锁定状态下再按一次解锁）
-- 实现：一个常驻的 hs.eventtap 监听键盘事件
--       未锁定：全部放行，只顺手识别 Ctrl+L（不影响其他快捷键）
--       已锁定：吞掉所有按键，仅 Ctrl+L 例外（否则无法解锁自己）
-- 应急解锁（键盘失效时用鼠标）：
--       1. Hammerspoon 菜单栏图标 → Reload Config（或退出重开）
--          锁定状态只存在内存里，重载即恢复；shutdown 回调还会先把事件监听停掉
--       2. 终端执行 hs -c "KeyboardLock.unlock('cli')"
-- ============================================

local Feedback = require("feedback")
local log = Feedback.logger("KeyboardLock")

local previous = _G.KeyboardLock
if previous and previous.stop then previous.stop() end
local M = {}

-- 用户配置来自全局配置 lib/config.lua 的 KeyboardLockConfig（没配就用默认值）
local cfg = _G.KeyboardLockConfig or {}

M.config = {
    mods            = cfg.toggleMods or {"ctrl"},   -- 启停锁定的修饰键
    key             = cfg.toggleKey or "l",         -- 启停锁定的按键（hs.keycodes.map 里的名字）
    blockMediaKeys  = cfg.blockMediaKeys ~= false,  -- 是否连音量/亮度等媒体键一起拦
    autoUnlockAfter = cfg.autoUnlockAfter or 0,     -- 锁定多久后自动解锁（秒），0 = 不自动解锁
    flashTimeout    = 2.5,                          -- 锁定/解锁提示的显示时长（秒）
    keyFlash        = cfg.keyFlash or "🔒",         -- 锁定期间按到按键闪出的提示（只放这个 emoji）
    keyFlashTimeout = cfg.keyFlashTimeout or 0.5,   -- 上面这个 emoji 的显示时长（秒）
}

-- 事件类型 / 属性常量
local KEY_DOWN       = hs.eventtap.event.types.keyDown
local KEY_UP         = hs.eventtap.event.types.keyUp
local SYSTEM_DEFINED = hs.eventtap.event.types.systemDefined
local AUTO_REPEAT    = hs.eventtap.event.properties.keyboardEventAutorepeat

-- 参与「恰好按下」判断的修饰键：mods 里没写的修饰键被按下时不算触发
local MOD_FLAGS   = {"ctrl", "cmd", "alt", "shift"}

local toggleKeyCode = hs.keycodes.map[M.config.key]
local shortcut = Shortcuts.get("lock")
local enabled = toggleKeyCode ~= nil and not shortcut.invalid

local requiredMods = {}
for _, m in ipairs(M.config.mods) do
    requiredMods[m] = true
end

-- 内部状态
local lockSession               -- 每次加锁独立标记，旧计时器不能干扰下一次锁定
local running = false
local toggleHeld = false         -- 启停按键的按下已拦截，连发和松键也需成对处理
local keyFlashTimer = nil        -- 按键提示的复位计时器
local autoUnlockTimer = nil

-- ============================================
-- 工具函数
-- ============================================

-- 秒数转中文描述（用于提示条）
local function durationText(seconds)
    if seconds % 60 == 0 then
        return string.format("%d 分钟", math.floor(seconds / 60))
    end
    return string.format("%d 秒", math.floor(seconds))
end

-- 短暂提示（顶部贴边；同通道新提示自动顶掉旧的，避免叠在一起）
local function flash(message, timeout)
    Alert.show(message, {
        channel = "keyboard_lock",
        edge    = 1,
        timeout = timeout or M.config.flashTimeout,
    })
end

-- 锁定期间按到按键时闪出的提示（默认只有一个 🔒）
-- 连续敲键时，上一条还在显示就不重建，避免「关掉再打开」造成的闪烁
local function flashLockedKey()
    if keyFlashTimer then return end
    flash(M.config.keyFlash, M.config.keyFlashTimeout)
    local session = lockSession
    keyFlashTimer = hs.timer.doAfter(M.config.keyFlashTimeout, function()
        if session == lockSession then keyFlashTimer = nil end
    end)
end

-- 解锁时取消仍在等待的按键提示。
local function resetKeyFlash()
    if keyFlashTimer then
        keyFlashTimer:stop()
        keyFlashTimer = nil
    end
end

local function cancelAutoUnlock()
    if autoUnlockTimer then
        autoUnlockTimer:stop()
        autoUnlockTimer = nil
    end
end

local function startAutoUnlock(session)
    cancelAutoUnlock()
    local seconds = M.config.autoUnlockAfter
    if seconds and seconds > 0 then
        autoUnlockTimer = hs.timer.doAfter(seconds, function()
            if session ~= lockSession then return end
            autoUnlockTimer = nil
            M.unlock("timeout")
        end)
    end
end

-- ============================================
-- 事件识别
-- ============================================

local function modsMatch(flags)
    for _, m in ipairs(MOD_FLAGS) do
        if (flags[m] == true) ~= (requiredMods[m] == true) then
            return false
        end
    end
    return true
end

-- ============================================
-- 公共接口
-- ============================================

function M.lock(source)
    if lockSession or not running or not M.tap:isEnabled() then return end
    local hint = "键盘已锁定"
    local seconds = M.config.autoUnlockAfter
    if seconds and seconds > 0 then
        hint = hint .. " " .. durationText(seconds) .. "后自动解锁"
    end
    flash(Feedback.text("🔒", hint))
    -- 提示或定时器初始化抛错时，事件回调会放行，不能留下未完成的锁定。
    local session = {}
    startAutoUnlock(session)
    lockSession = session
    log("已锁定 source=" .. tostring(source))
end

function M.unlock(source)
    if not lockSession then return end
    lockSession = nil

    cancelAutoUnlock()
    resetKeyFlash()
    -- 重载/退出时不弹提示（马上就没了，弹出来只会晃一下）
    if source ~= "shutdown" then
        flash(Feedback.text("🔓", source == "timeout" and "键盘已自动解锁" or "键盘已解锁"))
    end

    log("已解锁 source=" .. tostring(source))
end

function M.toggle(source)
    if lockSession then
        M.unlock(source)
    else
        M.lock(source)
    end
end

function M.isLocked()
    return lockSession ~= nil
end

-- ============================================
-- 事件监听：锁定状态下吞掉全部按键
-- ============================================

local eventTypes = {KEY_DOWN, KEY_UP}
if M.config.blockMediaKeys then
    table.insert(eventTypes, SYSTEM_DEFINED)
end

local function handleEvent(event)
    if not running then return false end
    local kind = event:getType()
    if kind == KEY_DOWN then
        if event:getKeyCode() == toggleKeyCode then
            if event:getProperty(AUTO_REPEAT) == 1 then
                return toggleHeld or lockSession ~= nil
            end
            toggleHeld = false
            if modsMatch(event:getFlags()) then
                M.toggle("hotkey")
                toggleHeld = true
                return true
            end
        end
        if lockSession and event:getProperty(AUTO_REPEAT) ~= 1 then flashLockedKey() end
    elseif kind == KEY_UP and toggleHeld and event:getKeyCode() == toggleKeyCode then
        toggleHeld = false
        return true
    elseif kind == SYSTEM_DEFINED and lockSession then
        flashLockedKey()
    end
    return lockSession ~= nil
end

M.tap = hs.eventtap.new(eventTypes, function(event)
    local ok, swallow = pcall(handleEvent, event)
    if not ok then
        -- 出错就放行，绝不把键盘卡死；同时避免事件监听到超时被系统禁用
        log("事件处理异常，已放行 " .. tostring(swallow))
        return false
    end
    return swallow
end)

-- 重载或停止时先让排队事件失效。退出回调还需保留 CapsWriter 等模块的收尾工作。
local previousShutdownCallback, shutdownInstalled
local function shutdown()
    M.stop()
    if type(previousShutdownCallback) == "function" then previousShutdownCallback() end
end

function M.stop()
    running, toggleHeld = false, false
    M.unlock("shutdown")
    pcall(M.tap.stop, M.tap)
    -- 后续模块可能已接管回调并保留了 shutdown，此时不能拆链或在下次启动时重复安装。
    if hs.shutdownCallback == shutdown then
        hs.shutdownCallback = previousShutdownCallback
        shutdownInstalled = false
    end
end

function M.start()
    if not enabled then
        log("快捷键不可用（%q），键盘锁未启用",
            tostring(M.config.key))
        return false
    end

    if running and M.tap:isEnabled() then return true end
    local ok, started = pcall(M.tap.start, M.tap)
    if ok and started and M.tap:isEnabled() then
        if not shutdownInstalled then
            previousShutdownCallback = hs.shutdownCallback
            hs.shutdownCallback = shutdown
            shutdownInstalled = true
        end
        running = true
        log("监听已启动 快捷键 %s 媒体键=%s 自动解锁=%s",
            shortcut.label,
            tostring(M.config.blockMediaKeys),
            M.config.autoUnlockAfter > 0 and durationText(M.config.autoUnlockAfter) or "关闭")
        return true
    end

    log("监听启动失败 " .. tostring(started))
    return false
end

-- 便于 IPC / AppleScript 调用：hs -c "KeyboardLock.unlock('cli')"
_G.KeyboardLock = M

M.start()
shortcut.active = function() return M.tap:isEnabled() end

return M
