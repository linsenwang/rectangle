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
    local function finished(code, stdout)
        M.running[key] = nil
        local status = code == 0 and stdout:gsub("%s+$", "") or ("失败，退出码 " .. code)
        M.last[key] = os.date("%F %T") .. " " .. status
        log("%s %s %s", job.name, target.folder, status)
        if code ~= 0 then
            Feedback.show("⚠️", job.name .. "未完成，请检查外置盘、权限和空间", {timeout = 5})
        end
    end
    local task = hs.task.new(writer.clientPython, finished, args)
    M.running[key] = task
    if not task or not task:start() then finished(-1, "") end
end

function M.run()
    local mounted = {}
    for _, volume in pairs(hs.fs.volume.allVolumes()) do
        if volume.NSURLVolumeIsInternalKey == false and not volume.NSURLVolumeIsReadOnlyKey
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

local function schedule()
    if M.delay then M.delay:stop() end
    M.delay = hs.timer.doAfter(3, M.run)
end
M.watcher = hs.fs.volume.new(function(event)
    if event == hs.fs.volume.didMount or event == hs.fs.volume.didRename then schedule() end
end):start()
M.timer = hs.timer.doEvery(cfg.intervalSeconds, M.run)
schedule()
return M
