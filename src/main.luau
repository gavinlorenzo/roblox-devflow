--!strict
-- devflow: keeps Roblox project checkouts, local Rojo servers and Studio preview
-- baselines current, and runs isolated, source-verified Studio previews of task
-- worktrees. Project specifics live in each repository's devflow.json.
local fs = require("@lune/fs")
local process = require("@lune/process")
local Baselines = require("./baselines")
local Config = require("./config")
local Embedded = require("./embedded")
local Git = require("./git")
local Init = require("./newconfig")
local Machine = require("./machine")
local Mirrors = require("./mirrors")
local Plugin = require("./plugin")
local Preview = require("./preview")
local Rojo = require("./rojo")
local Scheduler = require("./scheduler")
local Setup = require("./setup")
local Skill = require("./skill")
local Util = require("./util")

local VERSION = "0.2.0"

local USAGE = [[
devflow ]] .. VERSION .. [[ - Roblox checkout, Rojo and Studio preview workflow

Run from any checkout of a project that has devflow.json.

  devflow init                     Write a devflow.json for this repository
  devflow skill install [--project]  Teach your coding agents devflow (--project: in this repository)
  devflow setup [--mirror DIR]     Do every machine setup step an agent can; list the user's
  devflow check                    Freshness report; exit 2 if this checkout is STALE
  devflow update [--restart-rojo]  Fast-forward clean mirrors, refresh baselines
  devflow install [--minutes 5]    Schedule `update` for this Windows user
  devflow uninstall                Remove the scheduled update
  devflow hold | resume            Pause / resume mirror updates
  devflow baselines [--refresh]    Report (or download) preview baseline places
  devflow baselines import <Place> <file.rbxl>   Use a place saved from Studio instead
  devflow key set                  Store this user's Open Cloud key (DPAPI)
  devflow plugin install           Add the preview bridge to the Rojo plugin
  devflow rojo restart             Point the mirror's Rojo servers at the mirror

  devflow preview start [--places A,B] [--worktree DIR] [--studio EXE] [--port 34900]
  devflow preview status --session ID [--studio-id Place=ID ...] [--snapshot Place=DIGEST ...]
  devflow preview stop --session ID
  devflow preview clean            Delete the place copies of finished previews
  devflow preview preflight        Print the Luau to run in a preview's Edit model before Play
  devflow version
]]

type Args = { positional: { string }, flags: { [string]: { string } } }

local function parse(argv: { string }): Args
	local args: Args = { positional = {}, flags = {} }
	local index = 1
	while index <= #argv do
		local value = argv[index]
		local flag = value:match("^%-%-([%w%-]+)$")
		if flag then
			local list = args.flags[flag] or {}
			args.flags[flag] = list
			local nextValue = argv[index + 1]
			if nextValue and not nextValue:match("^%-%-") then
				table.insert(list, nextValue)
				index += 1
			else
				table.insert(list, "true")
			end
		else
			table.insert(args.positional, value)
		end
		index += 1
	end
	return args
end

local function flag(args: Args, name: string): string?
	local list = args.flags[name]
	return list and list[#list]
end

local function sessionFlag(args: Args): string
	local session = flag(args, "session")
	assert(session, "pass --session <id or path to session.json>")
	return session
end

local function pairsFlag(args: Args, name: string): { [string]: string }
	local result = {}
	local values: { string } = args.flags[name] or {}
	for _, value in values do
		local key, item = value:match("^([^=]+)=(.+)$")
		assert(key, `--{name} expects Place=value`)
		result[key :: string] = item :: string
	end
	return result
end

local function check(config: Config.Config): number
	local ref = Config.mainRef(config)
	local here = Git.toplevel(process.cwd) or config.root
	if not Git.fetch(here) then
		print(`WARNING: git fetch failed; comparing against the last fetched {ref}`)
	end
	local origin = Git.origin(here)
	if not Config.acceptsOrigin(config, origin) then
		print(`WARNING: origin is {origin or "unset"}; devflow.json expects {table.concat(config.repository.origins, " or ")}`)
	end
	local fresh = Git.freshness(here, ref)
	local stale = fresh.behind > 0
	local state = if stale then "STALE" else "CURRENT"
	print(`This checkout: {state} - {here} on '{fresh.branch}', {fresh.behind} behind / {fresh.ahead} ahead of {ref}, {#fresh.dirty} uncommitted`)
	if stale then
		print(`  Code, instructions and state here are older than {ref}. Merge {ref} into your task branch, or start a worktree from it.`)
	end
	local mirrors = Mirrors.find(config)
	if fs.isFile(Machine.holdFile(config.name)) then
		print("Mirror updates: HELD (devflow resume)")
	end
	for _, mirror in mirrors do
		local m = Git.freshness(mirror.path, ref)
		local tail = Mirrors.localTail(config, mirror.path, m.dirty)
		local note = if tail.ok == false then " - blocked: " .. tail.reason else ""
		if mirror.detached and m.branch == "" then
			local problem = Mirrors.reattachProblem(config, mirror, m.dirty)
			note = if problem then " - blocked: " .. problem else " - detached HEAD; the next update switches it back"
		end
		print(`Mirror {Mirrors.label(mirror)} ({mirror.branch}): {m.behind} behind / {m.ahead} ahead{note}`)
	end
	local serving = Mirrors.serving(config, mirrors)
	for _, status in Rojo.serverStatus(config, serving and serving.path) do
		local warn = if status.source ~= "mirror" or not status.responding then "WARNING: " else ""
		print(`{warn}Rojo {status.place} :{status.port} - {status.source}{if status.responding or not status.pid then "" else ", not responding"}`)
	end
	for _, status in Baselines.sync(config, false) do
		print(if status.status == "stale" or status.status == "unknown" then "WARNING: " .. status.message else status.message)
	end
	local needsKey = false
	for _, place in config.places do
		needsKey = needsKey or place.assetSource ~= nil
	end
	if needsKey and not Machine.getKey() then
		print("WARNING: no Open Cloud key on this machine; baselines cannot refresh (devflow setup lists the steps)")
	end
	local scheduled = Scheduler.status(config, serving and serving.path)
	if scheduled.kind == "broken" then
		print(`WARNING: the scheduled update is not working: {scheduled.reason}. `
			.. `Run devflow setup{if serving or not config.repository.serveBranch then "" else " --mirror <directory>"} to repair it, or devflow uninstall to remove it`)
	elseif #config.repository.mirrorBranches > 0 then
		print(`Scheduled update: {if scheduled.kind == "ok" then scheduled.state else "NOT INSTALLED (devflow setup)"}`)
	end
	local versionOk, version = pcall(Rojo.version, here)
	if not versionOk then
		print("WARNING: " .. Util.message(version))
	elseif not Plugin.installed(version) then
		print("WARNING: Studio's Rojo plugin lacks this version of the devflow bridge (devflow setup)")
	end
	return if stale then 2 else 0
end

local function update(config: Config.Config, restartRojo: boolean)
	local function report(message: string)
		print(message)
		Machine.log(config.name, message)
	end
	if not Git.fetch(config.root) then
		report("fetch: failed; will retry")
		return
	end
	local mirrors = Mirrors.find(config)
	for _, mirror in mirrors do
		local ok, result = pcall(Mirrors.update, config, mirror)
		report(`{Mirrors.label(mirror)}: {if ok then result else "failed: " .. Util.message(result)}`)
	end
	for _, status in Baselines.sync(config, true) do
		report(status.message)
	end
	local serving = Mirrors.serving(config, mirrors)
	if restartRojo and serving then
		for _, message in Rojo.restart(config, serving.path) do
			report(message)
		end
	end
end

local function requireMirror(config: Config.Config): Mirrors.Mirror
	local serving = Mirrors.serving(config, Mirrors.find(config))
	if not serving then
		local branch = config.repository.serveBranch
		error(if branch then `No checkout on {branch}; run devflow setup --mirror <directory>` else "devflow.json lists no mirrorBranches, so there is no mirror", 0)
	end
	return serving
end

local function main(argv: { string }): number
	local args = parse(argv)
	local command = args.positional[1]
	local sub = args.positional[2]
	if not command or command == "help" or flag(args, "help") then
		print(USAGE)
		return 0
	elseif command == "version" then
		print(VERSION)
		return 0
	elseif command == "init" then
		Init.run()
		return 0
	elseif command == "skill" and sub == "install" then
		local root = Git.toplevel(process.cwd)
		assert(not flag(args, "project") or root, "--project needs a git repository")
		Skill.install(if flag(args, "project") then root else nil)
		return 0
	elseif command == "key" and sub == "set" then
		Machine.setKey()
		return 0
	elseif command == "plugin" and sub == "install" then
		print(Plugin.install())
		return 0
	elseif command == "preview" and sub == "preflight" then
		print(Embedded.preflight)
		return 0
	elseif command == "preview" and sub == "watch" then
		Preview.watch(sessionFlag(args))
		return 0
	elseif command == "preview" and sub == "stop" then
		local session = flag(args, "session")
		assert(session, "usage: devflow preview stop --session <id or session.json>")
		-- Cleanup must remain possible after its worktree/config has been removed.
		local file = if fs.isFile(session) then Util.full(session) else Preview.resolve(Config.load(nil, flag(args, "config")), session)
		Preview.stop(file)
		return 0
	end
	local config = Config.load(nil, flag(args, "config"))
	if command == "setup" then
		return Setup.run(config, flag(args, "mirror"))
	elseif command == "check" then
		return check(config)
	elseif command == "update" then
		update(config, flag(args, "restart-rojo") ~= nil)
	elseif command == "install" then
		local mirror = requireMirror(config)
		Scheduler.install(config, mirror.path, tonumber(flag(args, "minutes")) or 5)
		print(`Installed scheduled task '{Scheduler.taskName(config)}' from {mirror.path}. Log: {Machine.logFile(config.name)}`)
	elseif command == "uninstall" then
		Scheduler.uninstall(config)
		print("Removed scheduled task " .. Scheduler.taskName(config))
	elseif command == "hold" then
		fs.writeFile(Machine.holdFile(config.name), "held\n")
		print("Mirror updates held; devflow resume restarts them")
	elseif command == "resume" then
		if fs.isFile(Machine.holdFile(config.name)) then
			fs.removeFile(Machine.holdFile(config.name))
		end
		print("Mirror updates resumed")
	elseif command == "baselines" and sub == "import" then
		local place, file = args.positional[3], args.positional[4]
		assert(place and file, "usage: devflow baselines import <Place> <file.rbxl>")
		print(Baselines.import(config, place, Util.full(file)))
	elseif command == "baselines" then
		local failed = false
		for _, status in Baselines.sync(config, flag(args, "refresh") ~= nil) do
			print(status.message)
			failed = failed or status.status == "failed" or status.status == "stale"
		end
		print("Directory: " .. Baselines.directory(config))
		return if failed then 1 else 0
	elseif command == "rojo" and sub == "restart" then
		local messages = Rojo.restart(config, requireMirror(config).path)
		print(if #messages == 0 then "All mirror Rojo servers already serve the mirror" else table.concat(messages, "\n"))
	elseif command == "preview" and sub == "clean" then
		Preview.clean(config)
	elseif command == "preview" and sub == "start" then
		local places = flag(args, "places")
		local names = if places then places:split(",") else {}
		if not places then
			for _, place in config.places do
				table.insert(names, place.name)
			end
		end
		Preview.start(config, flag(args, "worktree"), names, flag(args, "studio"), tonumber(flag(args, "port")) or 34900)
	elseif command == "preview" and sub == "status" then
		Preview.status(config, Preview.resolve(config, sessionFlag(args)), pairsFlag(args, "studio-id"), pairsFlag(args, "snapshot"))
	else
		print(USAGE)
		return 64
	end
	return 0
end

local ok, result = pcall(main, process.args)
if not ok then
	print("devflow: " .. Util.message(result))
	process.exit(1)
end
process.exit(result)
