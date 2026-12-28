--!strict
-- devflow: opens git worktrees of a Roblox game in Studio, playtests and tests them,
-- brings building work back into git, and keeps local checkouts current. Project
-- specifics live in each repository's devflow.json.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")
local Embedded = require("./embedded")
local Baselines = require("./baselines")
local Building = require("./building")
local Combine = require("./combine")
local Config = require("./config")
local Git = require("./git")
local Huddle = require("./huddle")
local InGame = require("./ingame")
local Init = require("./newconfig")
local Machine = require("./machine")
local Mirrors = require("./mirrors")
local Play = require("./play")
local Rojo = require("./rojo")
local Scheduler = require("./scheduler")
local Session = require("./session")
local Setup = require("./setup")
local Skill = require("./skill")
local Staging = require("./staging")
local Studio = require("./studio")
local Testing = require("./testing")
local Unit = require("./unit")
local Util = require("./util")
local Window = require("./window")

local VERSION = "0.6.5"

local USAGE = [[
devflow ]] .. VERSION .. [[ - build and test a Roblox game from git worktrees

Set up
  devflow init                     Write a devflow.json for this repository
  devflow setup [--mirror DIR]     Install what is missing and list what is left to do
  devflow skill install [--project]  Teach your coding agents devflow (--project: in this repository)
  devflow key set                  Store your Open Cloud key, encrypted for this Windows user

Work on this worktree. Add --places A,B to choose places, or --worktree DIR.
Add --with BRANCH[,BRANCH] to open, play or test it together with other developers' branches
  devflow open [--for-user]        Open it in Studio, or update its open window
                                   (--for-user: leave it open for the user to test in)
  devflow play [--seconds 10] [--keep]   Update, press Play, and report errors with a screenshot
      [--setup a,b=1]              Bring the game to a situation from setups.luau first
      [--players 2]                Play with several players, each in their own window
  devflow buttons                  List the buttons on screen in the playtest
  devflow click NAME               Click a button by its name, text or path
  devflow test [NAME] [--unit]     Run the project's tests (--unit: only those that need no Studio)
  devflow run server|client CODE   Run Luau (or a .luau file) inside the playtest, as the game
  devflow shots [NAME]             Take pictures from the project's fixed cameras
  devflow capture PATH FILE.rbxm   Save something built in the window into the worktree
  devflow close                    Close its windows without saving
  devflow windows                  List every open devflow window
  devflow stage [--dry-run]        Publish this commit to the staging game

Keep this machine current
  devflow check                    Report old checkouts and broken parts; exit 2 if this checkout is STALE
  devflow baselines [--refresh]    Report (or download) copies of the published places
  devflow baselines import <Place> <file.rbxl>   Use a place saved from Studio instead
  devflow clean                    Delete leftover place copies of closed windows
  devflow update [--restart-rojo]  Fast-forward clean mirrors, refresh baselines
  devflow install [--minutes 5] | uninstall   Add or remove the scheduled update
  devflow hold | resume            Pause / resume mirror updates
  devflow rojo restart             Point the mirror's Rojo servers at the mirror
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

local function chosenPlaces(config: Config.Config, args: Args): { Config.Place }
	local names = flag(args, "places")
	if not names then
		return config.places
	end
	local places = {}
	for _, name in names:split(",") do
		table.insert(places, Config.place(config, name))
	end
	return places
end

local function withStudio(action: (client: Studio.Client) -> number): number
	local client = Studio.connect()
	local ok, result = pcall(action, client)
	Studio.disconnect(client)
	if not ok then
		error(result, 0)
	end
	return result
end

-- Closes windows that nobody uses any more. A problem here never stops the real command.
local function closeIdle(config: Config.Config, except: string?)
	local ok, problem = pcall(function()
		local idle = Window.idle(config, except)
		if #idle > 0 then
			withStudio(function(client): number
				for _, state in idle do
					Window.closeIdle(client, state)
				end
				return 0
			end)
		end
		local open = {}
		for _, state in Window.all(config) do
			if Util.ownedAlive(state.studio) then
				table.insert(open, state.worktree)
			end
		end
		Combine.clean(config, open)
	end)
	if not ok then
		print("WARNING: could not close unused windows: " .. Util.message(problem))
	end
end

-- Works on every place at the same time, and adds up what the action returns.
local function together<T>(items: { T }, action: (client: Studio.Client, item: T) -> number): number
	local total, running = 0, #items
	local problems = {}
	for _, item in items do
		task.spawn(function()
			local ok, result: any = pcall(withStudio, function(client): number
				return action(client, item)
			end)
			if ok then
				total += result
			else
				table.insert(problems, Util.message(result))
			end
			running -= 1
		end)
	end
	while running > 0 do
		task.wait(0.05)
	end
	if #problems > 0 then
		error(table.concat(problems, "\n"), 0)
	end
	return total
end

-- Commands that work on one worktree. The worktree's own devflow.json applies.
local function work(command: string, args: Args): number?
	local worktree = Window.defaultWorktree(flag(args, "worktree"))
	local config = Config.load(worktree)
	local builds = command == "open" or command == "play" or command == "test"
	local with = flag(args, "with")
	if with then
		assert(with ~= "true", "--with needs a branch, such as --with ben/crates")
		assert(command ~= "stage" and command ~= "capture", `devflow {command} works on one branch, so it cannot use --with`)
		local branches = with:split(",")
		worktree = if builds then Combine.prepare(config, worktree, branches) else Combine.path(config, worktree, branches)
		assert(fs.isDir(worktree), `Nothing is open with {with}; run devflow play --keep --with {with}`)
		config = Config.load(worktree)
	end
	local options = { combined = if with then "with " .. with else nil, studio = flag(args, "studio"), discard = flag(args, "discard") ~= nil }

	local function ensure(client: Studio.Client, place: Config.Place): string
		local started = os.clock()
		local state, id, outcome = Window.ensure(client, config, worktree, place, options)
		if flag(args, "for-user") then
			Window.leaveForUser(state)
		end
		print(`{place.name}: {outcome} in {string.format("%.0f", os.clock() - started)} s, {state.branch} @ {state.sourceSha:sub(1, 8)}, studio_id {id}`)
		return id
	end

	-- The window that --studio-id or --places names, or this worktree's only open one.
	local function playing(client: Studio.Client): string
		local chosen = flag(args, "studio-id")
		if chosen then
			return chosen
		end
		local found = {}
		for _, place in chosenPlaces(config, args) do
			local ok, _, id = pcall(Window.current, client, config, worktree, place)
			if ok then
				table.insert(found, id)
			end
		end
		assert(#found > 0, "Nothing is open here; run devflow play --keep")
		assert(#found == 1, "Several places are open; choose one with --places")
		return found[1]
	end

	if builds then
		closeIdle(config, worktree)
	end
	if command == "open" then
		return together(chosenPlaces(config, args), function(client, place)
			ensure(client, place)
			return 0
		end)
	elseif command == "play" then
		local seconds = tonumber(flag(args, "seconds") or "10")
		assert(seconds, "--seconds needs a number")
		local setups, setup = Testing.setups(config, worktree), flag(args, "setup")
		local names = if setup then setup:split(",") else {}
		local players = tonumber(flag(args, "players") or "1")
		assert(players, "--players needs a number")
		local failed = together(chosenPlaces(config, args), function(client, place)
			local id = ensure(client, place)
			local directory = Play.runDirectory(config, "play-" .. place.name)
			local errors = 0
			local ok, problem = pcall(function()
				local session = Session.start(client, id, players)
				Testing.applySetups(session, directory, setups, names)
				Util.wait(seconds)
				local entries = Play.logs(session)
				Play.printLogs(place.name, entries, Play.writeLogs(directory, entries))
				for index, player in session.clients do
					local name = if players == 1 then "client" else `player{index}`
					print(`  Screenshot: {Play.screenshot(client, player, "Client", Util.join(directory, name))}`)
				end
				errors = #Play.errors(entries)
				if flag(args, "keep") then
					print(`{place.name} is still playing. Explore it with devflow run and the Studio MCP tools. devflow play or devflow close stops it`)
					if players > 1 then
						print(`  server: {session.server}\n  players: {table.concat(session.clients, ", ")}`)
					end
				end
			end)
			if not ok or not flag(args, "keep") then
				pcall(Session.stop, client, id)
			end
			if not ok then
				error(problem, 0)
			end
			return errors
		end)
		return if failed > 0 then 1 else 0
	elseif command == "run" then
		local side, code = args.positional[2], args.positional[3]
		assert((side == "server" or side == "client") and code, "usage: devflow run <server|client> <code or file.luau> [--places Place] [--studio-id ID]")
		return withStudio(function(client)
			local id = playing(client)
			local source = if code:match("%.luau$") then fs.readFile(code) else code
			local chunks = {
				{ name = "t", file = "devflow", source = Embedded.helpers },
				{ name = "extend", file = "helpers.luau", source = Testing.setups(config, worktree).helpers },
			}
			local value = InGame.run(client, id, if side == "server" then "Server" else "Client", chunks, "extend(t)\n" .. source)
			print(if type(value) == "string" then value else serde.encode("json", value, true))
			return 0
		end)
	elseif command == "click" then
		local button = args.positional[2]
		assert(button, "usage: devflow click <button name, text or path> [--places Place]")
		return withStudio(function(client)
			Play.click(client, playing(client), button)
			return 0
		end)
	elseif command == "buttons" then
		return withStudio(function(client)
			print(Studio.run(client, playing(client), "Client", "local WANTED, SECONDS\n" .. Embedded.gui))
			return 0
		end)
	elseif command == "test" then
		local filter = args.positional[2]
		local directory = Testing.directory(config, worktree)
		local suites = Unit.find(config, directory, filter)
		local tests: { Testing.Test } = if flag(args, "unit") then {} else Testing.find(config, worktree, filter)
		if #tests + #suites == 0 then
			error(`No tests{if filter then ` matching {filter}` else ""} in {directory}`, 0)
		end
		if #suites > 0 then
			local started = os.clock()
			local passed, failed = Unit.run(config, worktree, suites)
			print(`{passed} of {passed + failed} unit tests passed ({string.format("%.1f", os.clock() - started)} s)`)
			if failed > 0 or #tests == 0 then
				return if failed > 0 then 1 else 0
			end
		end
		local setups = Testing.setups(config, worktree)
		local places: { Config.Place } = {}
		local byPlace: { [string]: { Testing.Test } } = {}
		for _, test in tests do
			if not byPlace[test.place] then
				byPlace[test.place] = {}
				table.insert(places, Config.place(config, test.place))
			end
			table.insert(byPlace[test.place], test)
		end
		local failed = together(places, function(client, place)
			return Testing.run(client, config, ensure(client, place), setups, byPlace[place.name])
		end)
		print(`{#tests - failed} of {#tests} tests passed`)
		if failed == 0 and not filter then
			Testing.recordPass(config, worktree)
		end
		return if failed > 0 then 1 else 0
	elseif command == "shots" then
		if #config.cameras == 0 then
			error('devflow.json has no cameras; add { "name", "place", "position", "lookAt" } entries under "cameras"', 0)
		end
		return withStudio(function(client)
			local directory = Play.runDirectory(config, "shots-" .. (args.positional[2] or "current"):gsub("[^%w%-_]", "-"))
			local count = 0
			for _, place in chosenPlaces(config, args) do
				count += Building.shots(client, config, ensure(client, place), place.name, directory)
			end
			print(`Took {count} pictures in {directory}`)
			return 0
		end)
	elseif command == "capture" then
		local path, output = args.positional[2], args.positional[3]
		assert(path and output and output:match("%.rbxm$"), "usage: devflow capture <Workspace.Thing> <file.rbxm> [--places Place]")
		local places = chosenPlaces(config, args)
		assert(#places == 1, "This project has several places; choose one with --places")
		return withStudio(function(client)
			local state, id = Window.current(client, config, worktree, places[1])
			local file = Util.full(output)
			local parts = Building.capture(client, id, path, file, config.limits.parts)
			print(`Saved {path} ({parts} parts) to {file}`)
			if Building.isMapped(worktree, places[1], path, state.directory) then
				Building.markCaptured(client, id, path)
				print("Your Rojo project includes it, so it is part of this branch. Commit the file to keep it.")
				return 0
			end
			print(`Your Rojo project does not include it yet. In {places[1].project}, {Building.mapping(places[1], worktree, path, file)}`)
			print("Then run the same capture command again.")
			return 1
		end)
	elseif command == "close" then
		return withStudio(function(client)
			local wanted = {}
			for _, place in chosenPlaces(config, args) do
				wanted[place.name] = true
			end
			for _, state in Window.all(config) do
				if Util.samePath(state.worktree, worktree) and wanted[state.place] and Util.ownedAlive(state.studio) then
					if not options.discard then
						Window.assertNoBuilding(client, state)
					end
					Window.close(client, state)
					print(`Closed {state.place}`)
				end
			end
			return 0
		end)
	elseif command == "stage" then
		local names = {}
		for _, place in chosenPlaces(config, args) do
			if flag(args, "places") or config.staging[place.name] then
				table.insert(names, place.name)
			end
		end
		if #names == 0 then
			error('devflow.json has no staging places; add { "Place": id } under "staging"', 0)
		end
		local targets = Staging.targets(config, names)
		local problem = Staging.problem(config, worktree, #Testing.find(config, worktree))
		if problem then
			error(`Not published: {problem}`, 0)
		end
		for _, status in Baselines.sync(config, true, names) do
			assert(status.status ~= "stale" and status.status ~= "unknown" and status.status ~= "failed", status.message)
		end
		-- Build everything first, so a build error cannot leave half the places published.
		local contents = {}
		for _, target in targets do
			contents[target.id] = Window.build(config, worktree, target.place)
			print(`Built {target.place.name} ({#contents[target.id] // 1024} KB) for staging place {target.id}`)
		end
		if flag(args, "dry-run") then
			print("Dry run: nothing was published")
			return 0
		end
		for _, target in targets do
			print(`Published {target.place.name} to staging place {target.id}, version {Staging.publish(target, contents[target.id])}`)
		end
		return 0
	end
	return nil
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
	local rojoOk, rojo = pcall(Rojo.version, here)
	if not rojoOk then
		print("WARNING: " .. Util.message(rojo))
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
	end
	local worked = work(command, args)
	if worked then
		if command == "open" or command == "play" or command == "test" or command == "capture" then
			Huddle.news(Window.defaultWorktree(flag(args, "worktree")))
		end
		return worked
	end
	local config = Config.load(nil, flag(args, "config"))
	if command == "setup" then
		return Setup.run(config, flag(args, "mirror"))
	elseif command == "check" then
		return check(config)
	elseif command == "update" then
		closeIdle(config)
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
	elseif command == "windows" then
		for _, state in Window.all(config) do
			if Util.ownedAlive(state.studio) then
				print(`{state.place}: {state.branch} in {state.worktree}, file {Window.fileName(state)}{if Window.isForUser(state) then ", left open for the user" else ""}`)
			end
		end
	elseif command == "clean" then
		Window.clean(config)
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
