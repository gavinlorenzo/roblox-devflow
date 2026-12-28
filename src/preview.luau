--!strict
-- Throwaway local Studio previews of a task worktree. Each place opens a copy of
-- its baseline (asset source) file, connects to its own Rojo server and gets a
-- session id the game can use to keep preview saves separate. Nothing is published.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Baselines = require("./baselines")
local Config = require("./config")
local Embedded = require("./embedded")
local Git = require("./git")
local Machine = require("./machine")
local Manifest = require("./manifest")
local Plugin = require("./plugin")
local Rojo = require("./rojo")
local Util = require("./util")

local Preview = {}

export type Window = {
	Place: string,
	PlaceId: number, -- 0 when the place has no preview identity
	Base: "baseline" | "build", -- what the local copy was made from
	Port: number?,
	ProjectName: string,
	Project: string,
	Control: string,
	Manifest: string,
	Expected: string,
	FileRoots: { string },
	OptOuts: { { string } },
	LocalFile: string?,
	OriginalHash: string?,
	StudioId: string?,
	Rojo: Util.ProcessRecord?,
	RojoLauncher: Util.ProcessRecord?,
	Studio: Util.ProcessRecord?,
}

export type Session = {
	Session: string,
	Project: string,
	Worktree: string,
	Branch: string,
	BaseSha: string,
	SourceSha: string,
	SourceDirty: boolean,
	Services: { string },
	Directory: string,
	Windows: { Window },
	Watcher: Util.ProcessRecord?,
	StaleBaselines: { string },
	Phase: string,
}

local function stopRojo(window: Window)
	-- Retain the launcher as well as the listening process: Rokit and cmd wrappers
	-- otherwise survive a leaf-only kill. Old session records still work.
	Util.killOwned(window.RojoLauncher)
	Util.killOwned(window.Rojo)
end

function Preview.sessionsDir(config: Config.Config): string
	local directory = Util.join(Machine.project(config.name), "sessions")
	Util.ensureDir(directory)
	return directory
end

function Preview.resolve(config: Config.Config, value: string): string
	if fs.isFile(value) then
		return Util.full(value)
	end
	local file = Util.join(Preview.sessionsDir(config), value, "session.json")
	if fs.isFile(file) then
		return file
	end
	error(`No preview session '{value}'; pass its session.json path or id`, 0)
end

local function selfCommand(): (string, { string })
	local override = process.env.DEVFLOW_SELF
	if override and override ~= "" then
		local parts = override:split("|")
		local program = table.remove(parts, 1) :: string
		return program, parts
	end
	return Util.ps("(Get-Command devflow -ErrorAction Stop).Source"), {}
end

local STUDIO_VERSION_URL = "https://clientsettingscdn.roblox.com/v2/client-version/WindowsStudio64"

-- Roblox's current Studio build ("version-<hash>"), or nil when it cannot be read.
local function currentStudioVersion(): string?
	local ok, found = pcall(Util.ps, `(Invoke-RestMethod -TimeoutSec 15 -Uri {Util.psQuote(STUDIO_VERSION_URL)}).clientVersionUpload`)
	return if ok and found:match("^version%-%x+$") then found else nil
end

-- An out-of-date Studio refuses to open places ("this version of Studio is out of
-- date"), so a preview launched on it never connects. Update first: the Roblox
-- installer downloads the current build beside the old one and then opens a blank
-- Studio, which is closed again. Open Studio windows are never touched; with any
-- running, the update is left to the owner.
local function updateStudio(current: string, installed: string)
	local versions = Util.ps("Join-Path $env:LOCALAPPDATA 'Roblox/Versions'")
	local target = Util.join(versions, current, "RobloxStudioBeta.exe")
	local running = Util.ps("@(Get-Process RobloxStudioBeta -ErrorAction SilentlyContinue).Count")
	if running ~= "0" then
		error(
			`Roblox Studio is out of date ({installed} installed, {current} current), and a Studio it opens cannot load places. `
				.. `{running} Studio window(s) are open, so devflow will not update it: save and close them, then run this again `
				.. `(or open Studio once, let it update, and close it).`,
			0
		)
	end
	local installer = Util.ps(
		"$i = (Get-ItemProperty -LiteralPath 'HKCU:\\Software\\ROBLOX Corporation\\Environments\\roblox-studio' -ErrorAction SilentlyContinue).'(default)'; "
			.. "if (-not $i -or -not (Test-Path -LiteralPath $i)) { $i = Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Roblox/Versions') -Recurse -Filter RobloxStudioInstaller.exe | "
			.. "Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName }; $i"
	)
	assert(installer ~= "", "Roblox Studio is out of date and its installer was not found; open Studio once to update it")
	print(`Updating Roblox Studio ({installed} -> {current})...`)
	-- No Studio ran before this, so every Studio process afterwards is the installer's.
	Util.ps(
		`$p = Start-Process -FilePath {Util.psQuote(installer)} -PassThru; `
			.. `$deadline = (Get-Date).AddMinutes(10); `
			.. `while (-not (Test-Path -LiteralPath {Util.psQuote(target)}) -and (Get-Date) -lt $deadline) \{ Start-Sleep -Seconds 2 }; `
			.. `$quiet = 0; while ($quiet -lt 3 -and (Get-Date) -lt $deadline) \{ Start-Sleep -Seconds 2; if (Get-Process RobloxStudioBeta -ErrorAction SilentlyContinue) \{ break }; if ($p.HasExited) \{ $quiet++ } }; `
			.. `Start-Sleep -Seconds 3; Get-Process RobloxStudioBeta, RobloxStudioInstaller -ErrorAction SilentlyContinue | Stop-Process -Force`
	)
	assert(fs.isFile(target), `Roblox Studio update did not finish ({target} missing); open Studio once to update it`)
end

local function studioExecutable(): string
	local current = currentStudioVersion()
	local installed = Util.ps(
		"(Get-ItemProperty -LiteralPath 'HKCU:\\Software\\ROBLOX Corporation\\Environments\\roblox-studio' -ErrorAction SilentlyContinue).version"
	)
	if current then
		local exact = Util.join(Util.ps("Join-Path $env:LOCALAPPDATA 'Roblox/Versions'"), current, "RobloxStudioBeta.exe")
		if not fs.isFile(exact) then
			updateStudio(current, if installed ~= "" then installed else "an older build")
		end
		return exact
	end
	print("WARNING: could not read Roblox's current Studio version; launching the newest installed build")
	local found = Util.ps(
		"Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Roblox/Versions') -Directory | "
			.. "ForEach-Object { Join-Path $_.FullName 'RobloxStudioBeta.exe' } | Where-Object { Test-Path -LiteralPath $_ } | "
			.. "Get-Item | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName"
	)
	assert(found ~= "", "Roblox Studio not found; pass --studio <path to RobloxStudioBeta.exe>")
	return found
end

local function listeningPorts(): { [number]: boolean }
	local ports = {}
	local raw = Util.ps("(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue).LocalPort -join ','")
	for port in raw:gmatch("%d+") do
		ports[tonumber(port) :: number] = true
	end
	return ports
end

-- Waits for the spawned Rojo server and confirms it, or its child, owns the port.
local function awaitRojo(spawned: Util.ProcessRecord, port: number): Util.ProcessRecord?
	return Util.psJson(
		`$deadline = (Get-Date).AddSeconds(15); $root = {spawned.Id}; `
			.. "function IsOurs([int]$id) { for ($i = 0; $i -lt 5; $i++) { if ($id -eq $root) { return $true }; "
			.. "$p = Get-CimInstance Win32_Process -Filter \"ProcessId = $id\"; if (!$p) { return $false }; $id = [int]$p.ParentProcessId }; return $false }; "
			.. "while ((Get-Date) -lt $deadline -and (Get-Process -Id $root -ErrorAction SilentlyContinue)) { "
			.. `try \{ if ((Invoke-WebRequest 'http://127.0.0.1:{port}/api/rojo' -UseBasicParsing -TimeoutSec 1).StatusCode -eq 200) \{ `
			.. `$owner = @(Get-NetTCPConnection -State Listen -LocalPort {port} -ErrorAction SilentlyContinue | ForEach-Object OwningProcess | Where-Object \{ IsOurs $_ \}); `
			.. "if ($owner.Count -eq 1) { $p = Get-Process -Id $owner[0]; "
			.. Util.PS_RECORD .. " | ConvertTo-Json -Compress; break } } } catch { }; "
			.. "Start-Sleep -Milliseconds 200 }"
	)
end

local function fillTemplate(template: string, values: { [string]: string }): string
	return (template:gsub("__([%u_]+)__", function(key)
		local value = values[key]
		assert(value ~= nil, "boot template value missing: " .. key)
		return value
	end))
end

-- Rebuilds every window's expected-script manifest from the worktree's current files.
function Preview.refresh(session: Session)
	local branch = select(2, Git.try(session.Worktree, { "branch", "--show-current" }))
	if branch ~= session.Branch then
		for _, window in session.Windows do
			Manifest.invalidate(window.Manifest)
		end
		error("Worktree branch changed; start a new preview", 0)
	end
	local sourceSha = Git.run(session.Worktree, { "rev-parse", "HEAD" })
	local _, status = Git.try(session.Worktree, { "status", "--porcelain", "--untracked-files=normal" })
	for _, window in session.Windows do
		-- Invalidate first: a failed build must never leave a green manifest behind.
		Manifest.invalidate(window.Manifest)
		local result = Util.exec("rojo", { "build", window.Project, "-o", window.Expected }, session.Worktree)
		fs.writeFile(window.Expected .. ".log", result.stdout .. result.stderr)
		if not result.ok then
			error(`Rojo build failed for {window.Place}; see {window.Expected}.log`, 0)
		end
		Manifest.write(window.Manifest, Manifest.build(window.Expected, {
			Session = session.Session,
			Worktree = session.Worktree,
			Project = window.ProjectName,
			Branch = session.Branch,
			BaseSha = session.BaseSha,
			SourceSha = sourceSha,
			SourceDirty = #Util.lines(status) > 0,
			AssetHash = window.OriginalHash,
		}, session.Services, window.OptOuts))
	end
end

-- Deletes a finished session's place copies, which are most of its size, and any
-- project file in the worktree. Logs stay. A copy that was saved in Studio is kept.
local function tidy(session: Session)
	for _, window in session.Windows do
		local files = { window.Expected }
		if window.LocalFile and fs.isFile(window.LocalFile) and Util.sha256File(window.LocalFile) == window.OriginalHash then
			table.insert(files, window.LocalFile)
			table.insert(files, window.LocalFile .. ".lock")
		end
		if window.Project:match("\\devflow%-[^\\]+$") then
			table.insert(files, window.Project)
		end
		for _, file in files do
			if fs.isFile(file) then
				pcall(fs.removeFile, file)
			end
		end
	end
end

-- Tidies every session with no running process, including ones cut off by a restart.
function Preview.clean(config: Config.Config)
	local root = Preview.sessionsDir(config)
	local tidied, running, kept = 0, 0, {}
	for _, id in fs.readDir(root) do
		local file = Util.join(root, id, "session.json")
		if not fs.isFile(file) then
			continue
		end
		local session: Session = Util.readJson(file)
		local records = {}
		if session.Watcher then
			table.insert(records, session.Watcher)
		end
		for _, window in session.Windows do
			for _, record in { window.Studio, window.Rojo, window.RojoLauncher } :: { any } do
				table.insert(records, record)
			end
		end
		local live = false
		for _, alive in Util.ownedAliveMany(records) do
			live = live or alive
		end
		if live then
			running += 1
			continue
		end
		tidy(session)
		if session.Phase ~= "stopped" and session.Phase ~= "launch-failed" then
			session.Phase = "stopped"
			Util.writeJson(file, session)
		end
		tidied += 1
		for _, window in session.Windows do
			if window.LocalFile and fs.isFile(window.LocalFile) then
				table.insert(kept, window.LocalFile)
			end
		end
	end
	print(`Removed the place copies of {tidied} finished sessions; {running} still running. Logs are in {root}`)
	for _, file in kept do
		print("Kept, because it was saved in Studio or is still open: " .. file)
	end
end

function Preview.start(config: Config.Config, worktreeArg: string?, placeNames: { string }, studioArg: string?, firstPort: number)
	local worktree = Git.toplevel(worktreeArg or process.cwd)
	assert(worktree, "Run from, or pass --worktree, a task worktree")
	local origin = Git.origin(worktree)
	assert(Config.acceptsOrigin(config, origin), `Unexpected origin {origin}; devflow.json lists the accepted remotes`)
	local ref = Config.mainRef(config)
	-- A remote-tracking ref can be days old; always compare with the shared branch.
	if not Git.fetch(worktree) then
		print(`WARNING: git fetch failed; checking against the last fetched {ref}`)
	end
	local baseSha = Git.run(worktree, { "rev-parse", ref })
	assert(Git.isAncestor(worktree, baseSha, "HEAD"), `Worktree does not contain {ref} ({baseSha:sub(1, 7)}); merge it into the task branch first`)
	local branch = select(2, Git.try(worktree, { "branch", "--show-current" }))
	assert(branch ~= "", "Previews need a named task branch")
	if Util.samePath(worktree, config.root) == false then
		config = Config.load(worktree)
	end
	for _, path in config.preview.requiredPaths do
		assert(Util.exists(Util.join(worktree, path)), `Missing {path}; install the worktree's dependencies first`)
	end
	for _, rule in config.preview.requiredContent do
		local file = Util.join(worktree, rule.file)
		assert(fs.isFile(file) and fs.readFile(file):find(rule.contains, 1, true), `{rule.file} lacks required preview support ({rule.contains}); update the worktree`)
	end
	local places = {}
	for _, name in placeNames do
		local place = Config.place(config, name)
		assert(not place.previewPlace or config.preview.universe, `devflow.json sets previewPlace for {place.name}, so it also needs preview.universe`)
		table.insert(places, place)
	end
	local stale = {}
	local names = {}
	for _, place in places do
		table.insert(names, place.name)
	end
	for _, status in Baselines.sync(config, true, names) do
		if status.status == "stale" or status.status == "unknown" or status.status == "failed" then
			print("WARNING: " .. status.message)
			table.insert(stale, status.place)
		end
	end
	for _, place in places do
		assert(not place.assetSource or fs.isFile(Baselines.file(config, place.name)), `No baseline for {place.name}; run devflow key set, then devflow baselines --refresh`)
	end
	local studio = studioArg or studioExecutable()
	assert(Plugin.installed(Rojo.version(worktree)), "Studio's Rojo plugin does not have this version of the devflow bridge; run devflow plugin install, then start again")
	local id = Util.newId()
	local directory = Util.join(Preview.sessionsDir(config), id)
	Util.ensureDir(directory)
	local sessionFile = Util.join(directory, "session.json")
	local session: Session = {
		Session = id,
		Project = config.name,
		Worktree = worktree,
		Branch = branch,
		BaseSha = baseSha,
		SourceSha = Git.run(worktree, { "rev-parse", "HEAD" }),
		SourceDirty = #Git.freshness(worktree, ref).dirty > 0,
		Services = config.preview.verifyServices,
		Directory = directory,
		Windows = {},
		StaleBaselines = stale,
		Phase = "starting",
	}
	Util.writeJson(sessionFile, session)
	local verifierFile = Util.join(directory, "SourceVerifier.luau")
	fs.writeFile(verifierFile, Embedded.SourceVerifier)
	local ok, problem = pcall(function()
		-- Studio titles windows by file name: lead with the worktree so previews are tellable apart.
		local leaf = worktree:match("([^\\/]+)[\\/]*$") or config.name
		local label = leaf:gsub("[^%w%-_.]", "-"):sub(1, 40)
		local used = listeningPorts()
		local port = firstPort
		for _, place in places do
			local projectFile = Util.join(worktree, place.project)
			local project = serde.decode("json", fs.readFile(projectFile))
			Rojo.absolutize(project.tree, (Util.full(projectFile):match("^(.*)\\[^\\]+$")) :: string)
			local projectName = `{label}-{place.name}-{id:sub(1, 8)}`
			project.name = projectName
			project.gameId = if place.previewPlace then config.preview.universe else nil
			project.placeId = place.previewPlace
			project.servePort = nil
			-- These name the real places; Rojo would refuse to sync to the preview.
			project.servePlaceIds = nil
			project.blockedPlaceIds = nil
			project.tree.ServerStorage = project.tree.ServerStorage or { ["$className"] = "ServerStorage" }
			local control = Util.join(directory, place.name .. "-close.model.json")
			fs.writeFile(control, serde.encode("json", { ClassName = "BoolValue", Properties = { Value = false } }))
			local manifestFile = Util.join(directory, place.name .. "-source.model.json")
			Manifest.invalidate(manifestFile)
			project.tree.ServerStorage.__DevflowClose = { ["$path"] = control }
			project.tree.ServerStorage.__DevflowSource = { ["$path"] = manifestFile }
			project.tree.ServerStorage.__DevflowVerify = { ["$path"] = verifierFile }
			local generated = Util.join(directory, place.name .. ".project.json")
			if project.globIgnorePaths or project.syncRules then
				-- Rojo matches these patterns relative to the project file's folder.
				generated = Util.full(`{projectFile}\\..\\devflow-{place.name}-{id:sub(1, 8)}.project.json`)
				Git.exclude(worktree, "devflow-*.project.json")
			end
			fs.writeFile(generated, serde.encode("json", project, true))
			local roots = Rojo.fileRoots(project.tree)
			local filtered = {}
			for _, root in roots do
				if not root:lower():find(directory:lower(), 1, true) then
					table.insert(filtered, root)
				end
			end
			local window: Window = {
				Place = place.name,
				PlaceId = place.previewPlace or 0,
				Base = if fs.isFile(Baselines.file(config, place.name)) then "baseline" else "build",
				ProjectName = projectName,
				Project = generated,
				Control = control,
				Manifest = manifestFile,
				Expected = Util.join(directory, place.name .. "-expected.rbxl"),
				FileRoots = filtered,
				OptOuts = Rojo.optOuts(project.tree, config.preview.verifyServices),
			}
			table.insert(session.Windows, window)
			-- Another program can take a free port between the check and Rojo's bind;
			-- verify ownership and retry on a different port.
			for attempt = 1, 4 do
				while used[port] do
					port += 1
				end
				local spawned = Util.spawnDetached("rojo", { "serve", generated, "--address", "127.0.0.1", "--port", tostring(port) },
					worktree, Util.join(directory, `{place.name}-rojo-{attempt}.log`), Util.join(directory, `{place.name}-rojo-{attempt}.err`))
				window.Rojo = spawned
				window.RojoLauncher = spawned
				local owner = awaitRojo(spawned, port)
				used[port] = true
				if owner then
					window.Rojo = owner
					window.Port = port
					break
				end
				Util.killOwned(spawned)
			end
			assert(window.Port, `{place.name} Rojo failed to start; see logs in {directory}`)
			Util.writeJson(sessionFile, session)
			local localFile = Util.join(directory, projectName .. ".rbxl")
			if window.Base == "baseline" then
				fs.copy(Baselines.file(config, place.name), localFile)
			else
				Util.run("rojo", { "build", generated, "-o", localFile }, worktree)
			end
			window.LocalFile = localFile
			window.OriginalHash = Util.sha256File(localFile)
			Util.writeJson(sessionFile, session)
		end
		Preview.refresh(session)
		for _, window in session.Windows do
			local boot = Util.join(directory, window.Place .. "-boot.luau")
			fs.writeFile(boot, fillTemplate(Embedded.boot, {
				UNIVERSE = tostring(config.preview.universe or 0),
				PLACE = tostring(window.PlaceId),
				SESSION = id,
				SOURCE_SHA = session.SourceSha,
				SOURCE_DIRTY = tostring(session.SourceDirty),
				WORKTREE = worktree,
				BRANCH = branch,
				BASE_SHA = baseSha,
				PROJECT = window.ProjectName,
				BASE = window.Base,
				PORT = tostring(window.Port),
				GAME_ATTRIBUTE = config.preview.gameSessionAttribute or "",
			}))
			window.Studio = Util.spawnDetached(studio, {
				"--task", "RunScript", "--localPlaceFile", window.LocalFile :: string, "--runScriptFile", boot,
				"--outputFile", Util.join(directory, window.Place .. "-studio.log"), "--quitAfterExecution",
			}, directory, Util.join(directory, window.Place .. "-studio.out"), Util.join(directory, window.Place .. "-studio.err"), true)
			Util.writeJson(sessionFile, session)
			Util.wait(2)
			assert(Util.ownedAlive(window.Studio), `{window.Place} Studio exited during launch; see logs in {directory}`)
		end
		session.Phase = "awaiting-connector-sync-review"
		local program, prefix = selfCommand()
		local args = table.clone(prefix)
		for _, value in { "preview", "watch", "--session", sessionFile } do
			table.insert(args, value)
		end
		session.Watcher = Util.spawnDetached(program, args, worktree, Util.join(directory, "watch.log"), Util.join(directory, "watch.err"))
		Util.writeJson(sessionFile, session)
	end)
	if not ok then
		-- No Play was started. Roll back only processes this launch created.
		for _, window in session.Windows do
			pcall(Util.killOwned, window.Studio)
			pcall(stopRojo, window)
		end
		pcall(Util.killOwned, session.Watcher)
		tidy(session)
		session.Phase = "launch-failed"
		Util.writeJson(sessionFile, session)
		error(problem, 0)
	end
	print(`Session file: {sessionFile}`)
	for _, window in session.Windows do
		print(`{window.Place}: {window.ProjectName}.rbxl -> 127.0.0.1:{window.Port}`)
	end
	for _, window in session.Windows do
		if window.Base == "baseline" then
			print(`Next for {window.Place}: find its window with the Studio MCP server, review workspace.DevflowPatch, then set workspace.DevflowApprove to its Token.`)
		else
			print(`Next for {window.Place}: wait for the green SYNCED label. The copy was built from this worktree, so there is nothing to approve.`)
		end
	end
	print("Before every Play, run the script from `devflow preview preflight` in Edit. Edits sync in Edit mode; Play runs a frozen snapshot.")
end

-- Poll at a bounded cadence; closed Studios retire their own server trees after
-- a ten-second grace period. Other windows in a multi-place preview keep syncing.
function Preview.watch(sessionFile: string)
	local session: Session = Util.readJson(sessionFile)
	local closed, missing = {}, {}
	local function fingerprint(windows: { Window }): string
		local parts = {}
		local visited = {}
		local function visit(path: string)
			local key = path:gsub("/", "\\"):lower()
			if visited[key] then
				return
			end
			visited[key] = true
			if fs.isFile(path) then
				table.insert(parts, path .. "|" .. tostring(fs.metadata(path).modifiedAt.unixTimestampMillis))
			elseif fs.isDir(path) then
				local entries = fs.readDir(path)
				table.sort(entries)
				table.insert(parts, path .. "/")
				for _, entry in entries do
					if entry ~= ".git" then
						visit(path .. "\\" .. entry)
					end
				end
			end
		end
		for _, window in windows do
			visit(window.Project)
			for _, root in window.FileRoots do
				visit(root)
			end
		end
		return serde.hash("sha256", table.concat(parts, "\n"))
	end
	local last: string? = nil
	local lastProblem: string? = nil
	while true do
		local records = {}
		for _, window in session.Windows do
			if not closed[window] then
				if window.Studio then table.insert(records, window.Studio) end
				if window.Rojo then table.insert(records, window.Rojo) end
			end
		end
		local alive = Util.ownedAliveMany(records)
		local active, remaining = {}, 0
		for _, window in session.Windows do
			if not closed[window] then
				local studioAlive = window.Studio and alive[window.Studio] == true
				local rojoAlive = window.Rojo and alive[window.Rojo] == true
				missing[window] = if studioAlive then 0 else (missing[window] or 0) + 1
				if not rojoAlive or missing[window] >= 3 then
					stopRojo(window)
					Manifest.invalidate(window.Manifest)
					closed[window] = true
				else
					remaining += 1
					if studioAlive then table.insert(active, window) end
				end
			end
		end
		if remaining == 0 then
			-- Status may have attached connector IDs since launch; preserve them.
			local latest: Session = Util.readJson(sessionFile)
			local studios = {}
			for _, window in latest.Windows do
				if window.Studio then table.insert(studios, window.Studio) end
			end
			local stillAlive = Util.ownedAliveMany(studios)
			latest.Phase = "stopped"
			for _, running in stillAlive do
				if running then latest.Phase = "watcher-stopped" end
			end
			if latest.Phase == "stopped" then tidy(latest) end
			Util.writeJson(sessionFile, latest)
			return
		end
		if #active > 0 then
			local ok, problem = pcall(function()
				local current = fingerprint(active)
				if last == nil then
					last = current
				elseif current ~= last then
					local liveSession = table.clone(session)
					liveSession.Windows = active
					Preview.refresh(liveSession)
					last = current -- failed builds are retried, never accepted as current
				end
			end)
			if not ok then
				for _, window in active do Manifest.invalidate(window.Manifest) end
				local message = Util.message(problem)
				if message ~= lastProblem then
					print("WARNING: " .. message)
				end
				lastProblem = message
			else
				lastProblem = nil
			end
		end
		Util.wait(5)
	end
end

function Preview.status(config: Config.Config, sessionFile: string, studioIds: { [string]: string }, snapshots: { [string]: string })
	local session: Session = Util.readJson(sessionFile)
	local changed = false
	for _, window in session.Windows do
		if studioIds[window.Place] then
			window.StudioId = studioIds[window.Place]
			changed = true
		end
	end
	if changed then
		Util.writeJson(sessionFile, session)
	end
	print(`Session {session.Session} ({session.Phase}) {session.Branch} @ {session.SourceSha:sub(1, 8)} in {session.Worktree}`)
	local watcher = Util.ownedAlive(session.Watcher)
	for _, window in session.Windows do
		local manifest = Manifest.read(window.Manifest)
		local restart = if snapshots[window.Place] then tostring(not manifest.Ready or snapshots[window.Place] ~= manifest.Digest) else "-"
		local unchanged = if window.LocalFile and fs.isFile(window.LocalFile) then tostring(Util.sha256File(window.LocalFile) == window.OriginalHash) else "-"
		print(`{window.Place}: port {window.Port} studio {tostring(Util.ownedAlive(window.Studio))} rojo {tostring(Util.ownedAlive(window.Rojo))} `
			.. `watcher {tostring(watcher)} build-ready {tostring(manifest.Ready == true)} digest {tostring(manifest.Digest or "-"):sub(1, 12)} `
			.. `restart-required {restart} file-unsaved {unchanged} studio-id {window.StudioId or "-"}`)
	end
	Git.fetch(session.Worktree)
	local behind = Git.freshness(session.Worktree, Config.mainRef(config)).behind
	if behind > 0 then
		print(`WARNING: worktree is {behind} commits behind {Config.mainRef(config)}. Merge it into the task branch; Edit autosyncs, then rerun preflight before Play.`)
	end
	if #session.StaleBaselines > 0 then
		print(`WARNING: session started from baselines older than their asset source: {table.concat(session.StaleBaselines, ", ")}`)
	end
end

function Preview.stop(sessionFile: string)
	local session: Session = Util.readJson(sessionFile)
	for _, window in session.Windows do
		fs.writeFile(window.Control, serde.encode("json", { ClassName = "BoolValue", Properties = { Value = true } }))
	end
	Util.killOwned(session.Watcher)
	local deadline = os.clock() + 15
	local alive = true
	while alive and os.clock() < deadline do
		alive = false
		for _, window in session.Windows do
			if Util.ownedAlive(window.Studio) then
				alive = true
			end
		end
		if alive then
			Util.wait(0.5)
		end
	end
	if alive then
		-- The close signal travels through Rojo, so a window that never synced cannot get it.
		-- These are throwaway copies in Studio processes this session started; end only those.
		for _, window in session.Windows do
			Util.killOwned(window.Studio)
		end
	end
	for _, window in session.Windows do
		stopRojo(window)
		if window.LocalFile and fs.isFile(window.LocalFile) and Util.sha256File(window.LocalFile) ~= window.OriginalHash then
			error(`Preview file was saved: {window.LocalFile}. The baseline itself was not changed.`, 0)
		end
	end
	tidy(session)
	session.Phase = "stopped"
	Util.writeJson(sessionFile, session)
	print("Session stopped without saving. Logs kept in " .. session.Directory)
end

return Preview
