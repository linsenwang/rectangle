-- 纯策略，不读写硬件。low/high 是固件电量，可能与 macOS 的显示值相差几个百分点。
local M = {}

function M.range(low, high)
    return type(low) == "number" and type(high) == "number"
        and low % 1 == 0 and high % 1 == 0 and low >= 39 and low < high and high <= 100
end

function M.parseRange(text)
    local a, b = text:match("^%s*(%d+)%s*%-%s*(%d+)%s*$")
    a, b = tonumber(a), tonumber(b)
    if M.range(a, b) then return a, b end
end

function M.window(text)
    local h, m, h2, m2 = text:match("^(%d%d?):(%d%d)%s*%-%s*(%d%d?):(%d%d)$")
    if not h then return end
    h, m, h2, m2 = tonumber(h), tonumber(m), tonumber(h2), tonumber(m2)
    local a, b = h * 60 + m, h2 * 60 + m2
    if h < 24 and m < 60 and h2 < 24 and m2 < 60 and a ~= b then return a, b end
end

function M.scheduled(text, minute)
    local a, b = M.window(text or "")
    if not a then return false end
    if a < b then return minute >= a and minute < b end
    return minute >= a or minute < b
end

function M.parse(out)
    local a, b, mode, temp, current = out:match("^%s*(%d+) (%d+) (%d+) ([%d%.%-]+) ([%d%-]+)%s*$")
    if mode ~= "0" and mode ~= "2" then return end
    return { low = tonumber(a), high = tonumber(b), active = mode == "2",
        temp = tonumber(temp), current = tonumber(current) }
end

function M.matches(state, target)
    return state.active == target.active and (not target.active
        or (state.low == target.low and state.high == target.high))
end

-- 纯手动模式不承诺自动恢复，不提供临时策略。
function M.target(p, s, cfg)
    if p.off then return {active = false, name = "系统管理"} end
    local low, high, name = p.low, p.high, "常规限充"
    if s.auto then
        if s.docked and p.dock then low, high, name = p.dock.low, p.dock.high, "合盖外接" end
        if s.ac and M.scheduled(p.schedule, s.minute) then
            low, high, name = 99, 100, "定时充满"
        end
        if s.ac and p.untilTime and p.untilTime > s.now then
            low, high, name = 99, 100, "临时充满"
        end
        -- 固定住触发时的电量，避免每次轮询向下追逐电量。降温后才释放。
        if p.heat and s.ac and ((s.temp and s.temp >= cfg.pauseAt)
            or (p.hold and (not s.temp or s.temp > cfg.resumeAt))) then
            local cap = p.hold or (s.raw and math.floor(s.raw))
            if cap and cap >= 40 then
                high = math.min(high, cap)
                return {active = true, low = math.min(low, high - 1), high = high,
                    name = "高温限充", hold = high}
            end
        end
    end
    return {active = true, low = low, high = high, name = name}
end

return M
