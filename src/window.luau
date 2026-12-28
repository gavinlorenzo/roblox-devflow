--!strict
-- Studio windows for task worktrees. devflow puts the worktree's Rojo build into a
-- throwaway copy of the place before Studio opens it, then sends later script edits
-- to the open window. Nothing is saved or published.
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")
local Assemble = require("./assemble")
local Baselines = require("./baselines")
local Config = require("./config")
local Embedded = require("./embedded")
local Git = require("./git")
local Machine = require("./machine")
local Rojo = require("./rojo")
local Session = require("./session")
local Studio = require("./studio")
local StudioApp = require("./studioapp")
local Util = require("./util")

local Window = {}

export type State = {
	place: string,
	worktree: string,
	branch: string,
	sourceSha: string,
	directory: string,
	file: string, -- the place file Studio has open; its name is unique to this window
	current: string, -- what the open window should contain now
	inputs: string, -- fingerprint of everything that only reopening can update
	save: string, -- value of preview.gameSessionAttribute, which keeps this window's saves apart
	studio: Util.ProcessRecord,
}
export type Outcome = "opened" | "reopened" | "updated" | "unchanged"
type Script = { path: { string }, class: string, source: string, hash: string, runContext: string? }
type Assembled = { model: any, scripts: { [string]: Script }, removed: { string }, inputs: string }

local IDLE_SECONDS = 3 * 60 * 60

local function windowsDir(config: Config.Config): string
	local directory = Util.join(Machine.project(config.name), "windows")
	Util.ensureDir(directory)
	return directory
end

local function label(worktree: string, place: string): string
	local leaf = (worktree:match("([^\\]+)$") or "worktree"):gsub("[^%w%-_.]", "-"):sub(1, 40)
	return `{leaf}-{place}-{serde.hash("sha256", worktree:lower()):sub(1, 6)}`
end

local function scriptsOf(model: any): { [string]: Script }
	local scripts = {}
	for _, item in model:GetDescendants() do
		if item:IsA("LuaSourceContainer") then
			local path = {}
			local node = item
			while node.Parent do
				table.insert(path, 1, node.Name)
				node = node.Parent
			end
			local source = (item.Source:gsub("\r\n", "\n"))
			local key = table.concat(path, "/")
			-- Same-named siblings are legal in saved places; number them in tree order.
			local unique, count = key, 2
			while scripts[unique] do
				unique = `{key}\0{count}`
				count += 1
			end
			local ok, context = pcall(function()
				return item.RunContext.Name
			end)
			scripts[unique] = {
				path = path,
				class = item.ClassName,
				source = source,
				hash = serde.hash("sha256", source),
				runContext = if ok and item.ClassName == "Script" then context else nil,
			}
		end
	end
	return scripts
end

-- Changes when a model, a project file or the published copy changes, but not for scripts.
local function fingerprint(projectFile: string, project: any, baseline: string?): string
	local parts = { fs.readFile(projectFile), if baseline then Util.sha256File(baseline) else "" }
	local function visit(path: string)
		if fs.isFile(path) then
			if not path:match("%.luau?$") then
				table.insert(parts, path .. "|" .. serde.hash("sha256", fs.readFile(path)))
			end
		elseif fs.isDir(path) then
			local entries = fs.readDir(path)
			table.sort(entries)
			for _, entry in entries do
				if entry ~= ".git" then
					visit(path .. "\\" .. entry)
				end
			end
		end
	end
	local tree = serde.decode("json", serde.encode("json", project.tree))
	Rojo.absolutize(tree, (projectFile:match("^(.*)\\[^\\]+$")) :: string)
	for _, root in Rojo.fileRoots(tree) do
		visit(root)
	end
	return serde.hash("sha256", table.concat(parts, "\n"))
end

local function assemble(config: Config.Config, worktree: string, place: Config.Place, directory: string): Assembled
	local projectFile = Util.full(place.project, worktree)
	local project = Util.readJson(projectFile)
	local baseline: string? = Baselines.file(config, place.name)
	if not fs.isFile(baseline :: string) then
		baseline = nil
	end
	local inputs = fingerprint(projectFile, project, baseline)
	local built = roblox.deserializePlace(Rojo.build(worktree, place, directory))
	if not baseline then
		return { model = built, scripts = scriptsOf(built), removed = {}, inputs = inputs }
	end
	local model = roblox.deserializePlace(fs.readFile(baseline))
	local report = Assemble.apply(project, built, model)
	return { model = model, scripts = scriptsOf(model), removed = report.removed, inputs = inputs }
end

local function attributes(config: Config.Config, worktree: string, branch: string, sha: string, save: string): { [string]: any }
	local values: { [string]: any } = { DevflowWorktree = worktree, DevflowBranch = branch, DevflowSourceSha = sha }
	if config.preview.gameSessionAttribute then
		values[config.preview.gameSessionAttribute] = save
	end
	return values
end

local function readState(directory: string): State?
	local file = Util.join(directory, "window.json")
	return if fs.isFile(file) then Util.readJson(file) else nil
end

function Window.all(config: Config.Config): { State }
	local states = {}
	for _, name in fs.readDir(windowsDir(config)) do
		local state = readState(Util.join(windowsDir(config), name))
		if state then
			table.insert(states, state)
		end
	end
	return states
end

-- Throws unless the open window has exactly the scripts that devflow built.
function Window.verify(client: Studio.Client, studio: string, scripts: { [string]: Script })
	local services, seen = {}, {}
	local expected = {}
	for _, entry in scripts do
		if not seen[entry.path[1]] then
			seen[entry.path[1]] = true
			table.insert(services, entry.path[1])
		end
		local line = `{table.concat(entry.path, "/")}\t{entry.class}\t{entry.hash}`
		expected[line] = (expected[line] or 0) + 1
	end
	local code = `local SERVICES = {Util.longString(serde.encode("json", services))}\n`
		.. `local EXPECTED = {Util.longString(serde.encode("json", expected))}\n{Embedded.inventory}`
	local result = Studio.run(client, studio, "Edit", code)
	if result.count > 0 then
		error(`Studio differs from this worktree in {result.count} scripts:\n  {result.first}`, 0)
	end
end

local function launch(config: Config.Config, place: Config.Place, state: State, studioPath: string?): Util.ProcessRecord
	local boot = Util.join(state.directory, "boot.luau")
	local identity = if place.previewPlace then config.preview.universe else nil
	fs.writeFile(boot, (Embedded.boot:gsub("__UNIVERSE__", tostring(identity or 0)):gsub("__PLACE__", tostring(place.previewPlace or 0))))
	return Util.spawnDetached(studioPath or StudioApp.executable(), {
		"--task", "RunScript", "--localPlaceFile", state.file, "--runScriptFile", boot,
		"--outputFile", Util.join(state.directory, "studio.log"), "--quitAfterExecution",
	}, state.directory, Util.join(state.directory, "studio.out"), Util.join(state.directory, "studio.err"), true)
end

local function tidy(state: State)
	for _, file in { state.file, state.file .. ".lock", state.current } do
		if fs.isFile(file) then
			pcall(fs.removeFile, file)
		end
	end
end

-- Deletes the files of closed windows, and the place copies of previews made by
-- devflow 0.2 and older. A copy that was saved in Studio is kept.
function Window.clean(config: Config.Config)
	local cleaned = 0
	for _, state in Window.all(config) do
		if not Util.ownedAlive(state.studio) then
			tidy(state)
			cleaned += 1
		end
	end
	local sessions = Util.join(Machine.project(config.name), "sessions")
	local ids: { string } = if fs.isDir(sessions) then fs.readDir(sessions) else {}
	for _, id in ids do
		local file = Util.join(sessions, id, "session.json")
		for _, window in if fs.isFile(file) then Util.readJson(file).Windows else {} do
			if Util.ownedAlive(window.Studio) then
				continue
			end
			if window.Expected and fs.isFile(window.Expected) then
				pcall(fs.removeFile, window.Expected)
			end
			if window.LocalFile and fs.isFile(window.LocalFile) then
				if Util.sha256File(window.LocalFile) == window.OriginalHash then
					pcall(fs.removeFile, window.LocalFile)
				else
					print("Kept, because it was saved in Studio: " .. window.LocalFile)
				end
			end
			cleaned += 1
		end
	end
	print(`Removed the place copies of {cleaned} closed windows`)
end

function Window.fileName(state: State): string
	return (state.file:match("([^\\]+)$")) :: string
end

-- Closes a window that devflow opened. The copy is never saved.
function Window.close(client: Studio.Client?, state: State)
	if Util.ownedAlive(state.studio) then
		pcall(function()
			assert(client)
			local id = Studio.find(client, Window.fileName(state))
			assert(id)
			Session.stop(client, id)
			Studio.run(client, id, "Edit", 'workspace:SetAttribute("DevflowClose", true) return true')
			local deadline = os.clock() + 10
			while Util.ownedAlive(state.studio) and os.clock() < deadline do
				task.wait(0.5)
			end
		end)
		-- A throwaway copy in a process that devflow started, so ending it loses nothing.
		Util.killOwned(state.studio)
	end
	tidy(state)
end

-- Building work in an open window that is not in the worktree yet.
function Window.built(client: Studio.Client, state: State): { string }
	local id = Studio.find(client, Window.fileName(state))
	if not id then
		return {}
	end
	local text: string = Studio.run(client, id, "Edit", 'return workspace:GetAttribute("DevflowBuilt") or ""')
	return if text == "" then {} else text:split("\n")
end

function Window.assertNoBuilding(client: Studio.Client, state: State)
	local built = if Util.ownedAlive(state.studio) then Window.built(client, state) else {}
	if #built > 0 then
		error(`{state.place} has building work that is only in Studio:\n  {table.concat(built, "\n  ")}\n`
			.. "Save it with devflow capture <path> <file.rbxm>, or add --discard to drop it", 0)
	end
end

local function usedFile(directory: string): string
	return Util.join(directory, "used.txt")
end

local function markUsed(directory: string)
	fs.writeFile(usedFile(directory), tostring(os.time()))
end

-- Leaves a window open for the user to test in. It stays until someone closes it, or
-- until the next devflow command that uses it.
function Window.leaveForUser(state: State)
	fs.writeFile(usedFile(state.directory), "user")
end

function Window.isForUser(state: State): boolean
	local file = usedFile(state.directory)
	return fs.isFile(file) and fs.readFile(file) == "user"
end

-- Open windows that nobody needs: their worktree is gone, or no devflow command has
-- used them for three hours and they were not left for the user. `except` is a worktree whose windows are about to be used.
function Window.idle(config: Config.Config, except: string?): { State }
	local idle = {}
	for _, state in Window.all(config) do
		if (except and Util.samePath(state.worktree, except)) or not Util.ownedAlive(state.studio) then
			continue
		end
		local file = usedFile(state.directory)
		if not fs.isFile(file) then
			markUsed(state.directory)
		end
		local used = tonumber(fs.readFile(file))
		if not fs.isDir(state.worktree) or (used and os.time() - used > IDLE_SECONDS) then
			table.insert(idle, state)
		end
	end
	return idle
end

-- Closes a window from Window.idle, unless it has or may have building work.
function Window.closeIdle(client: Studio.Client, state: State)
	local id = Studio.find(client, Window.fileName(state))
	local ok, problem = pcall(function()
		assert(id, "Studio does not answer")
		Window.assertNoBuilding(client, state)
	end)
	if ok then
		Window.close(client, state)
		print(`Closed the unused {state.place} window of {state.worktree}`)
	else
		print(`Left the unused {state.place} window of {state.worktree} open: {Util.message(problem)}`)
	end
end

-- The open window for a worktree and place, without changing it.
function Window.current(client: Studio.Client, config: Config.Config, worktree: string, place: Config.Place): (State, string)
	local state = readState(Util.join(windowsDir(config), label(worktree, place.name)))
	local id = if state and Util.ownedAlive(state.studio) then Studio.find(client, Window.fileName(state)) else nil
	if not state or not id then
		error(`{place.name} is not open for this worktree; run devflow open --places {place.name}`, 0)
	end
	markUsed(state.directory)
	return state, id
end

type Changes = { written: { any }, removed: { { string } }, attributes: { [string]: any } }

-- The script edits between two builds, or nil when only reopening can apply them.
local function diff(before: { [string]: Script }, after: { [string]: Script }): Changes?
	local changes: Changes = { written = {}, removed = {}, attributes = {} }
	for key, script in after do
		local old = before[key]
		if old and old.hash == script.hash and old.class == script.class and old.runContext == script.runContext then
			continue
		end
		if key:find("\0", 1, true) or after[key .. "\0" .. "2"] or (old and (old.class ~= script.class or old.runContext ~= script.runContext)) then
			return nil
		end
		table.insert(changes.written, { path = script.path, class = script.class, source = script.source, runContext = script.runContext })
	end
	for key, script in before do
		if not after[key] then
			if key:find("\0", 1, true) or before[key .. "\0" .. "2"] then
				return nil
			end
			table.insert(changes.removed, script.path)
		end
	end
	-- Parents first, so a new script never gets a Folder where another new script belongs.
	table.sort(changes.written, function(a, b)
		return #a.path < #b.path
	end)
	return changes
end

local function checkWorktree(config: Config.Config, worktree: string)
	local origin = Git.origin(worktree)
	assert(Config.acceptsOrigin(config, origin), `Unexpected origin {origin}; devflow.json lists the accepted remotes`)
	for _, path in config.preview.requiredPaths do
		assert(Util.exists(Util.join(worktree, path)), `Missing {path}; install the worktree's dependencies first`)
	end
	for _, rule in config.preview.requiredContent do
		local file = Util.join(worktree, rule.file)
		assert(fs.isFile(file) and fs.readFile(file):find(rule.contains, 1, true), `{rule.file} lacks required support ({rule.contains}); update the worktree`)
	end
end

-- The place file that `devflow stage` publishes.
function Window.build(config: Config.Config, worktree: string, place: Config.Place): string
	checkWorktree(config, worktree)
	local directory = Util.join(windowsDir(config), "stage")
	Util.ensureDir(directory)
	local model = assemble(config, worktree, place, directory).model
	return roblox.serializePlace(model)
end

-- Opens the place for this worktree, or brings its open window up to date, and
-- checks the result. The returned id addresses the window in Studio's MCP tools.
function Window.ensure(client: Studio.Client, config: Config.Config, worktree: string, place: Config.Place, options: { studio: string?, discard: boolean, combined: string? }): (State, string, Outcome)
	assert(not place.previewPlace or config.preview.universe, `devflow.json sets previewPlace for {place.name}, so it also needs preview.universe`)
	checkWorktree(config, worktree)
	local name = label(worktree, place.name)
	local directory = Util.join(windowsDir(config), name)
	Util.ensureDir(directory)
	markUsed(directory)
	local previous = readState(directory)
	local running = previous ~= nil and Util.ownedAlive(previous.studio)
	local branch = options.combined or select(2, Git.try(worktree, { "branch", "--show-current" }))
	assert(branch ~= "", "This worktree is not on a branch; create one first")
	if not running then
		Git.fetch(worktree)
		local ref = Config.mainRef(config)
		assert(Git.isAncestor(worktree, ref, "HEAD"), `This branch does not contain the latest {ref}; merge it first`)
		for _, status in Baselines.sync(config, true, { place.name }) do
			if status.status == "stale" or status.status == "unknown" or status.status == "failed" then
				print("WARNING: " .. status.message)
			end
		end
		assert(not place.assetSource or fs.isFile(Baselines.file(config, place.name)), `No copy of {place.name}'s published place; run devflow key set, then devflow baselines --refresh`)
	end
	local assembled = assemble(config, worktree, place, directory)
	local sha = Git.run(worktree, { "rev-parse", "HEAD" })

	if running and previous and previous.inputs == assembled.inputs and fs.isFile(previous.current) then
		local id = Studio.await(client, Window.fileName(previous), 20, function()
			return Util.ownedAlive(previous.studio)
		end)
		Session.stop(client, id)
		local changes = diff(scriptsOf(roblox.deserializePlace(fs.readFile(previous.current))), assembled.scripts)
		if changes then
			local edited = #changes.written + #changes.removed > 0
			local ok = pcall(function()
				if edited or previous.sourceSha ~= sha or previous.branch ~= branch then
					changes.attributes = attributes(config, worktree, branch, sha, previous.save)
					-- An empty Luau table encodes as an object, which decodes as an empty table too.
					Studio.run(client, id, "Edit", `local CHANGES = {Util.longString(serde.encode("json", changes))}\n{Embedded.update}`)
				end
				Window.verify(client, id, assembled.scripts)
			end)
			if ok then
				fs.writeFile(previous.current, roblox.serializePlace(assembled.model))
				previous.sourceSha, previous.branch = sha, branch
				Util.writeJson(Util.join(directory, "window.json"), previous)
				return previous, id, if edited then "updated" else "unchanged"
			end
			-- Someone changed scripts in the window; reopening restores the worktree's version.
		end
	end

	if previous then
		if not options.discard then
			Window.assertNoBuilding(client, previous)
		end
		Window.close(client, previous)
	end
	for _, item in assembled.removed do
		print(`Note: the project's rules remove {item} from the published copy`)
	end
	local model = assembled.model
	local save = Util.newId()
	for key, value in attributes(config, worktree, branch, sha, save) do
		model:GetService("Workspace"):SetAttribute(key, value)
	end
	-- Studio may still hold the last copy for a moment, and each window needs its own name.
	local file = Util.join(directory, `{name}-{Util.newId():sub(1, 4)}.rbxl`)
	local current = Util.join(directory, "current.rbxl")
	local contents = roblox.serializePlace(model)
	fs.writeFile(file, contents)
	fs.writeFile(current, contents)
	local state: State = {
		place = place.name,
		worktree = worktree,
		branch = branch,
		sourceSha = sha,
		directory = directory,
		file = file,
		current = current,
		inputs = assembled.inputs,
		save = save,
		studio = { Id = 0, StartedUtc = "" },
	}
	state.studio = launch(config, place, state, options.studio)
	Util.writeJson(Util.join(directory, "window.json"), state)
	local function alive(): boolean
		return Util.ownedAlive(state.studio)
	end
	local id = Studio.await(client, Window.fileName(state), 90, alive)
	local deadline = os.clock() + 60
	while true do
		local ok, ready = pcall(function()
			return Studio.run(client, id, "Edit", 'return workspace:GetAttribute("DevflowReady") == true')
		end)
		if ok and ready then
			break
		end
		assert(os.clock() < deadline and alive(), `{place.name} did not finish opening; see {Util.join(directory, "studio.log")}`)
		task.wait(0.5)
	end
	Window.verify(client, id, assembled.scripts)
	return state, id, if running then "reopened" else "opened"
end

function Window.defaultWorktree(argument: string?): string
	local worktree = Git.toplevel(argument or process.cwd)
	assert(worktree, "Run this from a git worktree, or pass --worktree")
	return worktree
end

return Window
