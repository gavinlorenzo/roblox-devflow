--!strict
-- One per-user scheduled task per project runs `devflow update` from a mirror,
-- so the tool manager resolves the version that mirror's manifest pins.
local fs = require("@lune/fs")
local Config = require("./config")
local Machine = require("./machine")
local Util = require("./util")

local Scheduler = {}

function Scheduler.taskName(config: Config.Config): string
	return "devflow " .. config.name
end

function Scheduler.state(config: Config.Config): string?
	local state = Util.ps(
		"$t = Get-ScheduledTask -TaskName " .. Util.psQuote(Scheduler.taskName(config)) .. " -ErrorAction SilentlyContinue; if ($t) { [string]$t.State }"
	)
	return if state ~= "" then state else nil
end

function Scheduler.install(config: Config.Config, mirror: string, minutes: number)
	-- The tool manager's shim, not a versioned binary, so updates to the pin apply.
	local devflow = Util.ps("$c = Get-Command devflow -ErrorAction SilentlyContinue; if ($c) { $c.Source }")
	assert(devflow ~= "", "devflow is not on PATH; install it with rokit add --global gavinlorenzo/roblox-devflow, then rerun")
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
			.. `-Description {Util.psQuote("devflow: fast-forwards " .. config.name .. " mirrors and refreshes preview baselines")} -Force | Out-Null`
	)
end

function Scheduler.uninstall(config: Config.Config)
	Util.ps(`Unregister-ScheduledTask -TaskName {Util.psQuote(Scheduler.taskName(config))} -Confirm:$false -ErrorAction SilentlyContinue`)
end

return Scheduler
