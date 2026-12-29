-- 外接屏 + 合盖时打开 Night Shift，其他情况关闭。
-- 通过 CoreBrightness 私有接口切换，工具缺失或源码更新时异步编译。
local log = require("feedback").logger("NightShift")
local async = AutoPolicy.async
NightShift = NightShift or {}

local tool = hs.configdir .. "/bin/nightshift"
local source = tool .. ".m"

local function trim(value)
    return (tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function mtime(path)
    local attributes = hs.fs.attributes(path)
    return attributes and attributes.modification or 0
end

local function describe(snapshot)
    if snapshot.external and snapshot.lidClosed then return "外接屏 + 合盖" end
    if snapshot.external then return "内置屏 + 外接屏" end
    return snapshot.lidClosed and "合盖（无外接屏）" or "内置屏"
end

local function cancelRequest(self)
    local request = self.request
    self.request, self.nextReason, self.noScreens = nil, nil, nil
    -- 已启动的写入尽量中止。查询和共享的合盖检测只丢弃结果，等回调释放 busy。
    if request and request.write then pcall(request.write.terminate, request.write) end
end

-- 只保留一个进行中的任务和最新的刷新请求，切屏或唤醒期间丢弃旧查询。
local function finish(self)
    self.busy, self.request = false, nil
    local reason = self.nextReason
    self.nextReason = nil
    if reason and self:isReady() then self:refresh(reason) end
end

local function apply(self, reason)
    if not self:isReady() then return end
    if self.busy then
        self.nextReason = reason
        return
    end
    local request = {}
    self.busy, self.request = true, request
    async.run(tool, {"status"}, function(code, out, err)
        if self.request ~= request or not self:isReady() then return finish(self) end
        local actual = trim(out)
        if code ~= 0 or (actual ~= "on" and actual ~= "off") then
            log("读取 Night Shift 状态失败 " .. trim(err .. out))
            return finish(self)
        end
        -- 读取完毕后再取最新屏幕状态，可一并处理查询期间到达的请求。
        reason = self.nextReason or reason
        self.nextReason = nil
        AutoPolicy.snapshotAsync(function(snapshot)
            if self.request ~= request or self.nextReason or not self:isReady() then return finish(self) end
            if snapshot.screensAvailable == false then
                -- 唤醒后若显示器枚举稍晚，补查一次即可，持续离线仍交给分钟轮询。
                if not self.noScreens then self:debounced() end
                self.noScreens = true
                return finish(self)
            end
            self.noScreens = nil
            if snapshot.lidKnown == false then return finish(self) end
            local want = snapshot.external and snapshot.lidClosed and "on" or "off"
            if want == actual then return finish(self) end
            request.write = async.run(tool, {want}, function(rc, result, detail)
                if self.request ~= request then return finish(self) end
                if rc == 0 and trim(result) == want then
                    log("%s %s，Night Shift 已%s", reason, describe(snapshot), want == "on" and "打开" or "关闭")
                else
                    log("设置 Night Shift 失败 " .. trim(detail .. result))
                end
                finish(self)
            end, 5)
        end)
    end, 5)
end

local policy = AutoPolicy.new({
    name = "NightShift",
    debounce = 1.5,
    wakeDelay = 3,
    poll = 60, -- Night Shift 自身的定时计划可能在两次屏幕事件之间改动状态。
    apply = apply,
    onManual = cancelRequest,
    onSleep = cancelRequest,
    onStop = cancelRequest,
})
NightShift.policy = policy

function NightShift.setManual(enabled) return policy:setManual(enabled) end
function NightShift.isManual() return policy:isManual() end

function NightShift.apply(reason)
    policy:refresh(reason or "手动")
end

local function unavailable(detail)
    log(detail)
    notify("Night Shift 自动切换未启用", "无法准备 bin/nightshift，详见控制台")
end

local binaryTime, sourceTime = mtime(tool), mtime(source)
if binaryTime > 0 and binaryTime >= sourceTime then
    policy:start()
elseif sourceTime == 0 then
    unavailable("找不到 " .. source)
else
    log("正在编译 nightshift 工具…")
    async.run("/usr/bin/clang", {"-O2", "-fobjc-arc", "-framework", "Foundation", "-o", tool, source},
        function(code, out, err)
            if policy.started == false or NightShift.policy ~= policy then return end
            if code ~= 0 then return unavailable("编译失败 " .. trim(err .. out)) end
            policy:start()
        end, 45)
end
