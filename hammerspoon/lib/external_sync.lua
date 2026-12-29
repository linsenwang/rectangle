-- 指定卷挂载时与持续连接期间自动同步。磁盘操作由后台进程完成。
local Feedback = require("feedback")
local log = Feedback.logger("外置同步")
local cfg = ExternalSyncConfig
local writer = CapsWriterConfig or {}
local M = { running = {}, last = {} }
if not cfg or not cfg.enabled then return M end
require("auto_policy")
local async = AutoPolicy.async
local pending
local previousVolumes -- 只记上一轮出现的已配置 UUID，不跨批次缓存同步结果

local function nonempty(value)
    return type(value) == "string" and value ~= ""
end

-- 只规范内部去重键，传给后台脚本的 UUID 和目录仍使用原值。
local function targetKey(target)
    if type(target) ~= "table" or not nonempty(target.uuid) or not nonempty(target.folder)
        or target.folder:sub(1,1) == "/" then return end
    local parts = {}
    for part in target.folder:gmatch("[^/]+") do
        if part == ".." then return end
        if part ~= "." then parts[#parts+1] = part end
    end
    if #parts == 0 then return end
    local uuid = target.uuid:upper()
    return uuid .. "/" .. table.concat(parts, "/"), uuid
end

-- 不能先过滤错误目标再判断单目标，稀疏表的 # 也不代表实际目标数。
local function canMove(job)
    local hours = tonumber(job.keepHours)
    return job.mode == "move" and hours and hours >= 0 and hours < math.huge
        and next(job.targets) == 1 and next(job.targets, 1) == nil
end

local function launch(job, target, key, path)
    if M.running[key] then return end
    local name = nonempty(job.name) and job.name or "外置同步"
    local args
    if job.kind == "capswriter" and nonempty(writer.clientWorkDir)
        and (job.mode == "rsync" or canMove(job)) then
        args = { writer.clientWorkDir .. "/archive_recordings.py",
                 "--mode", job.mode, "--hours", tostring(job.keepHours or 24) }
    elseif not job.kind and nonempty(job.source) and job.mode == "rsync" then
        args = { CONFIG_PATH .. "lib/sync_folder.py", "--source", job.source }
    else
        log("已跳过无效配置 %s", name)
        return
    end
    for _, value in ipairs({"--volume", target.uuid, "--folder", target.folder}) do
        table.insert(args, value)
    end
    -- 本项目的复制脚本可在子进程启动后再核对挂载点。听写归档使用独立的命令行接口。
    if not job.kind then
        args[#args+1] = "--mount"
        args[#args+1] = path
    end
    local token = Performance and Performance.taskStarted(job.kind == "capswriter"
        and "external_sync · archive" or "external_sync · rsync")
    -- 记录属于这次挂载。拔盘只会移除对应记录，迟到的完成回调不会写入重挂后的状态。
    local check, completed
    if pending then
        check = {path=path, uuid=target.uuid:upper()}
        pending.checks[key] = check
    end
    local function finished(code, stdout)
        if completed then return end
        completed = true
        if token then Performance.taskFinished(token, code == 0) end
        M.running[key] = nil
        if check then check.done = code == 0 end
        local status = code == 0 and (stdout or ""):gsub("%s+$", "") or ("失败，退出码 " .. tostring(code))
        M.last[key] = os.date("%F %T") .. " " .. status
        log("%s %s %s", name, target.folder, status)
        if code ~= 0 then
            Feedback.show("⚠️", name .. "未完成，请检查外置盘、权限和空间", {timeout = 5})
        end
    end
    local created, task = pcall(hs.task.new, writer.clientPython, finished, args)
    if not created or not task then return finished(-1, "") end
    M.running[key] = task
    local ok, started = pcall(task.start, task)
    if not ok or not started then finished(-1, "") end
end

local function listVolumes()
    local ok, volumes = pcall(hs.fs.volume.allVolumes)
    if not ok or type(volumes) ~= "table" then
        log("暂时无法读取卷信息")
        return
    end
    -- 配置只指定 UUID，无法区分同 UUID 的多个副本。先检查所有卷，再筛选可写外置盘。
    -- false 表示这次枚举中存在冲突，第三块同 UUID 卷也不能覆盖它。
    local mounted = {}
    for path, volume in pairs(volumes) do
        local uuid = type(volume) == "table" and volume.NSURLVolumeUUIDStringKey
        if nonempty(uuid) and nonempty(path) then
            uuid = uuid:upper()
            mounted[uuid] = mounted[uuid] == nil and path or false
        end
    end
    return volumes, mounted
end

local function writableExternal(volume)
    return type(volume) == "table" and volume.NSURLVolumeIsInternalKey == false
        and not volume.NSURLVolumeIsReadOnlyKey
end

local function run(batch)
    local paths = batch and batch.paths
    if type(cfg.jobs) ~= "table" or not nonempty(writer.clientPython) then
        log("缺少同步任务或 Python 配置")
        return
    end
    local volumes, mounted = listVolumes()
    if not volumes then return end
    -- 全部路径丢失时沿用 UUID 全检。部分路径失效可能是漏了改名通知，
    -- 这时只额外补查新出现的目标，避免让原本已挂载的其他盘重复归档。
    local matched, missing = false, false
    if paths then
        for path, current in pairs(paths) do
            if volumes[path] then matched = true
            elseif current then missing = true end
        end
        if missing and not matched then paths = nil end
    end
    local previous = previousVolumes
    previousVolumes = {}
    if not next(mounted) then return end
    for i, job in ipairs(cfg.jobs) do
        if type(job) ~= "table" or type(job.targets) ~= "table" then
            log("已跳过无效任务 %d", i)
        else
            for j, target in ipairs(job.targets) do
                local key, uuid = targetKey(target)
                local path = mounted[uuid]
                if not key then
                    log("已跳过任务 %d 的无效目标 %d", i, j)
                elseif path == false then
                    log("已跳过任务 %d 的目标 %d，卷 UUID 对应多个挂载点", i, j)
                elseif path and writableExternal(volumes[path]) then
                    previousVolumes[uuid] = true
                    local check = batch and batch.checks[key]
                    local selected = not paths or paths[path] ~= nil
                    if not selected and missing then
                        selected = (previous and not previous[uuid]) or (check and paths[check.path])
                    end
                    if selected and not (check and check.done) then launch(job, target, key, path) end
                end
            end
        end
    end
end

function M.run() run() end

-- 仅在改名信息不完整且本批有检查记录时复核 UUID。否则随后若又弹出重挂，
-- 旧记录仍指向改名前的路径，会误认为新一轮接入已同步。
local function previousPath(info, renamed, checks)
    if nonempty(info.oldPath) then return info.oldPath end
    if not renamed or not next(checks) then return end
    local volumes, mounted = listVolumes()
    if volumes and writableExternal(volumes[info.path]) then
        for _, check in pairs(checks) do
            if mounted[check.uuid] == info.path then return check.path end
        end
    end
end

-- 合并三秒内接入的多块盘。启动或事件缺少路径时必须全检，后续事件不能缩小范围。
-- 定期或手动检查可与挂载延迟重叠，只跳过同一批次中已成功的目标。
local function schedule(info, renamed)
    local path = type(info) == "table" and info.path
    local batch = pending or {paths={}, checks={}}
    if not nonempty(path) then
        batch.paths = nil
    else
        local old = previousPath(info, renamed, batch.checks)
        if old then
            if batch.paths then batch.paths[old] = nil end
            for _, check in pairs(batch.checks) do
                if check.path == old then check.path = path end
            end
        elseif renamed and batch.paths then
            -- 没带旧路径时，此前的挂载点可能已经过期。仍在的继续匹配，
            -- 消失的不再触发全检，避免刚改名就弹出后误扫其它盘。
            for old in pairs(batch.paths) do batch.paths[old] = false end
        end
        if batch.paths then batch.paths[path] = true end
    end
    pending = batch
    -- async.cancel 同时撤销已排队的旧回调，同批次可以直接共享路径和成功记录。
    async.cancel(M.delay)
    M.delay = async.after(3, function()
        pending, M.delay = nil, nil
        run(batch)
    end)
end
M.watcher = hs.fs.volume.new(function(event, info)
    if event == hs.fs.volume.didMount or event == hs.fs.volume.didRename then
        schedule(info, event == hs.fs.volume.didRename)
    elseif event == hs.fs.volume.didUnmount and pending and type(info) == "table" and nonempty(info.path) then
        for key, check in pairs(pending.checks) do
            if check.path == info.path then pending.checks[key] = nil end
        end
        if not pending.paths then return end
        pending.paths[info.path] = nil
        if not next(pending.paths) then
            pending = nil
            async.cancel(M.delay)
            M.delay = nil
        end
    end
end):start()
M.timer = hs.timer.doEvery(cfg.intervalSeconds, M.run)
schedule()
return M
