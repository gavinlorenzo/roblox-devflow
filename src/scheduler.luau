--!strict
-- One per-user scheduled task per project runs `devflow update` from a mirror,
-- so the tool manager resolves the version that mirror's manifest pins.
local fs = require("@lune/fs")
local Config = require("./config")
local Machine = require("./machine")
local Util = require("./util")

local Scheduler = {}

-- Task Scheduler results for "running now", "has not run yet" and "stopped by the user".
local NOT_FAILURES = { 0x41301, 0x41303, 0x41306 }

function Scheduler.taskName(config: Config.Config): string
	return "devflow " .. config.name
end

export type Status = { kind: "missing" } | { kind: "ok", state: string } | { kind: "broken", reason: string }

-- Task Scheduler still shows "Ready" for a task that cannot start, so this also
-- checks the folder the task runs in and the result of its last run.
function Scheduler.status(config: Config.Config, mirror: string?): Status
	local task = Util.psJson(
		"$t = Get-ScheduledTask -TaskName " .. Util.psQuote(Scheduler.taskName(config)) .. " -ErrorAction SilentlyContinue; "
			.. "if ($t) { @{ State = [string]$t.State; Directory = [string]$t.Actions[0].WorkingDirectory; "
			.. "Result = [long]($t | Get-ScheduledTaskInfo).LastTaskResult } | ConvertTo-Json -Compress }"
	)
	if not task then
		return { kind = "missing" }
	elseif not fs.isDir(task.Directory) then
		return { kind = "broken", reason = `its folder {task.Directory} no longer exists` }
	elseif mirror and not Util.samePath(task.Directory, mirror) then
		return { kind = "broken", reason = `it runs in {task.Directory}, not in the mirror {mirror}` }
	elseif task.State == "Disabled" then
		return { kind = "broken", reason = "it is disabled" }
	elseif task.Result ~= 0 and not table.find(NOT_FAILURES, task.Result) then
		return { kind = "broken", reason = string.format("its last run failed with code 0x%X", task.Result) }
	end
	return { kind = "ok", state = task.State }
end

function Scheduler.install(config: Config.Config, mirror: string, minutes: number)
	-- The tool manager's shim, not a versioned binary, so updates to the pin apply.
	local devflow = Util.ps("$c = Get-Command devflow -ErrorAction SilentlyContinue; if ($c) { $c.Source }")
	assert(devflow ~= "", "devflow is not on PATH; install it with rokit add --global gavinlorenzo/roblox-devflow devflow, then rerun")
	-- conhost --headless keeps the periodic run from flashing a console window.
	-- A machine copy of devflow.json lets the task run in mirrors whose commit predates it.
	local copy = Util.join(Machine.project(config.name), "devflow.json")
	fs.copy(Util.join(config.root, Config.FILE), copy, true)
	local arguments = Util.psQuote(`--headless "{devflow}" update --config "{copy}"`)
	Util.ps(
		`$action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument {arguments} -WorkingDirectory {Util.psQuote(mirror)}; `
			.. `$triggers = @((New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes {minutes})), (New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME)); `
			.. "$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10); "
			.. `Register-ScheduledTask -TaskName {Util.psQuote(Scheduler.taskName(config))} -Action $action -Trigger $triggers -Settings $settings `
			.. `-Description {Util.psQuote("devflow: fast-forwards " .. config.name .. " mirrors and refreshes place copies")} -Force | Out-Null`
	)
end

function Scheduler.uninstall(config: Config.Config)
	Util.ps(`Unregister-ScheduledTask -TaskName {Util.psQuote(Scheduler.taskName(config))} -Confirm:$false -ErrorAction SilentlyContinue`)
end

return Scheduler
