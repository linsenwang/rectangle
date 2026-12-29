-- 指定卷挂载时与持续连接期间自动同步。磁盘操作由后台进程完成。
local Feedback = require("feedback")
local log = Feedback.logger("外置同步")
local cfg = ExternalSyncConfig
local writer = CapsWriterConfig
local M = { running = {}, last = {} }
if not cfg or not cfg.enabled then return M end

local function launch(job, target)
    local key = target.uuid .. "/" .. target.folder
    if M.running[key] then return end
    local args
    if job.kind == "capswriter" and (job.mode == "rsync" or
        (job.mode == "move" and #job.targets == 1 and job.keepHours)) then
        args = { writer.clientWorkDir .. "/archive_recordings.py",
                 "--mode", job.mode, "--hours", tostring(job.keepHours or 24) }
    elseif not job.kind and job.source and job.mode == "rsync" then
        args = { CONFIG_PATH .. "lib/sync_folder.py", "--source", job.source }
    else
        log("已跳过无效配置 %s", job.name)
        return
    end
    for _, value in ipairs({"--volume", target.uuid, "--folder", target.folder}) do
        table.insert(args, value)
    end
    local token = Performance and Performance.taskStarted(job.kind == "capswriter"
        and "external_sync · archive" or "external_sync · rsync")
    local completed
    local function finished(code, stdout)
        if completed then return end
        completed = true
        if token then Performance.taskFinished(token, code == 0) end
        M.running[key] = nil
        local status = code == 0 and stdout:gsub("%s+$", "") or ("失败，退出码 " .. code)
        M.last[key] = os.date("%F %T") .. " " .. status
        log("%s %s %s", job.name, target.folder, status)
        if code ~= 0 then
            Feedback.show("⚠️", job.name .. "未完成，请检查外置盘、权限和空间", {timeout = 5})
        end
    end
    local created, task = pcall(hs.task.new, writer.clientPython, finished, args)
    if not created or not task then return finished(-1, "") end
    M.running[key] = task
    local ok, started = pcall(task.start, task)
    if not ok or not started then finished(-1, "") end
end

local function run(paths)
    local volumes = hs.fs.volume.allVolumes()
    -- 路径只用来筛选事件。挂载点无法对应时回退到全检，最终仍按 UUID 匹配。
    for path in pairs(paths or {}) do
        if not volumes[path] then paths = nil; break end
    end
    local mounted = {}
    for path, volume in pairs(volumes) do
        if (not paths or paths[path]) and volume.NSURLVolumeIsInternalKey == false
            and not volume.NSURLVolumeIsReadOnlyKey
            and volume.NSURLVolumeUUIDStringKey then
            mounted[volume.NSURLVolumeUUIDStringKey:upper()] = true
        end
    end
    for _, job in ipairs(cfg.jobs) do
        for _, target in ipairs(job.targets) do
            if mounted[target.uuid:upper()] then launch(job, target) end
        end
    end
end

function M.run() run() end

-- 合并三秒内接入的多块盘，避免挂载无关卷也触发已连接盘的全量校验。
-- 启动或缺少路径时要检查所有目标，后续事件不能缩小范围。
local pending = {}
local function schedule(info)
    local path = info and info.path
    if type(path) ~= "string" or path == "" then
        pending = nil
    elseif pending then
        pending[path] = true
    end
    if M.delay then M.delay:stop() end
    M.delay = hs.timer.doAfter(3, function()
        local paths = pending
        pending, M.delay = {}, nil
        run(paths)
    end)
end
M.watcher = hs.fs.volume.new(function(event, info)
    if event == hs.fs.volume.didMount or event == hs.fs.volume.didRename then schedule(info) end
end):start()
M.timer = hs.timer.doEvery(cfg.intervalSeconds, M.run)
schedule()
return M
