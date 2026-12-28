--!strict
-- `devflow setup`: does every machine step an agent may do, idempotently, and ends
-- with the exact steps only the user can do. Safe to rerun after each user step.
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local Baselines = require("./baselines")
local Config = require("./config")
local Git = require("./git")
local Huddle = require("./huddle")
local Machine = require("./machine")
local Mirrors = require("./mirrors")
local Rojo = require("./rojo")
local Scheduler = require("./scheduler")
local Util = require("./util")

local Setup = {}

-- devflow 0.2 and older patched Studio's Rojo plugin. Nothing needs that patch now.
local function restoreRojoPlugin(directory: string): string?
	local file = Util.join(process.env.LOCALAPPDATA or "", "Roblox", "Plugins", "RojoManagedPlugin.rbxm")
	if not fs.isFile(file) then
		return nil
	end
	local root = roblox.deserializeModel(fs.readFile(file))[1]
	local plugin = root and root:FindFirstChild("Plugin")
	if not plugin or not plugin:FindFirstChild("PreviewConnection") then
		return nil
	end
	Util.run("rojo", { "plugin", "install" }, directory)
	return "replaced devflow's old patched plugin with the standard one"
end

-- Tools pinned by the project's aftman/rokit manifests.
local function pinnedTools(config: Config.Config): { string }
	local tools = {}
	local candidates = { "aftman.toml", "rokit.toml" }
	for _, manifest in config.dependencies.manifests do
		if manifest:match("toml$") then
			table.insert(candidates, manifest)
		end
	end
	for _, relative in candidates do
		local file = Util.join(config.root, relative)
		if fs.isFile(file) then
			local ok, parsed = pcall(serde.decode, "toml" :: "toml", fs.readFile(file))
			if ok and type(parsed.tools) == "table" then
				for _, spec in parsed.tools do
					local name = tostring(spec):match("^([^@]+)@")
					if name and not table.find(tools, name) then
						table.insert(tools, name)
					end
				end
			end
		end
	end
	table.sort(tools)
	return tools
end

function Setup.run(config: Config.Config, mirrorRoot: string?): number
	local done, agent, user = {}, {}, {}
	local function step(name: string, action: () -> string?)
		local ok, result = pcall(action)
		if ok then
			if result then
				table.insert(done, `{name}: {result}`)
			end
		else
			local message = tostring(result):gsub("^[%w_%.%[%]\"/\\ ]+:%d+: ", "")
			table.insert(agent, `{name}: {message}`)
		end
	end

	step("Roblox Studio", function()
		local found = Util.ps("if (Get-ChildItem -Path (Join-Path $env:LOCALAPPDATA 'Roblox/Versions/*/RobloxStudioBeta.exe') -ErrorAction SilentlyContinue) { 'yes' }")
		if found == "" then
			table.insert(user, "Roblox Studio: install it from https://create.roblox.com, open it once and sign in.")
			return nil
		end
		return "installed"
	end)
	step("Origin", function()
		local origin = Git.origin(config.root)
		assert(Config.acceptsOrigin(config, origin), `origin is {origin or "unset"}; clone one of {table.concat(config.repository.origins, ", ")}`)
		return "ok"
	end)
	step("Project tools", function()
		local tools = pinnedTools(config)
		-- Trusting the project's own pinned tools lets unattended refreshes install them.
		for _, tool in tools do
			Util.exec("rokit", { "trust", tool }, config.root)
		end
		if #tools > 0 then
			Util.run("rokit", { "install" }, config.root)
		end
		local version = Rojo.version(config.root)
		return `trusted and installed {#tools} pinned tools (Rojo {version})`
	end)
	step("Dependencies", function()
		local missing = false
		for _, path in config.preview.requiredPaths do
			if not Util.exists(Util.join(config.root, path)) then
				missing = true
			end
		end
		if not missing then
			return "present"
		end
		local setup = config.dependencies.setup
		assert(setup, "required paths are missing and devflow.json has no dependencies.setup")
		local result = Util.execArgv(setup, config.root)
		assert(result.ok, "dependency setup failed: " .. Util.trim(result.stderr):sub(-400))
		return "installed"
	end)
	step("Rojo plugin", function()
		return restoreRojoPlugin(config.root)
	end)
	step("Messages between agents (huddle)", function()
		return Huddle.setup(config.root)
	end)
	step("Studio MCP server", function()
		if not fs.isFile(Util.join(process.env.LOCALAPPDATA or "", "Roblox", "mcp.bat")) then
			table.insert(user, "Studio MCP server: in Studio open Assistant > ... > Manage MCP Servers and turn on 'Enable Studio as MCP server'. "
				.. "Turn on your AI client under Quick connect too, and restart the client.")
			return nil
		end
		return "installed"
	end)

	local mirrors = Mirrors.find(config)
	local serving = Mirrors.serving(config, mirrors)
	local servesRojo = false
	for _, place in config.places do
		servesRojo = servesRojo or place.servePort ~= nil
	end
	local serveBranch = config.repository.serveBranch
	if not serving and servesRojo and serveBranch then
		local root = mirrorRoot
		if root then
			step("Mirror " .. serveBranch, function()
				local target = Util.full(root)
				Git.fetch(config.root)
				local ok = Git.try(config.root, { "show-ref", "--verify", "--quiet", "refs/heads/" .. serveBranch })
				local args = if ok
					then { "worktree", "add", target, serveBranch }
					else { "worktree", "add", "-b", serveBranch, target, Config.mainRef(config) }
				Git.run(config.root, args)
				if config.dependencies.setup then
					Util.execArgv(config.dependencies.setup, target)
				end
				serving = { path = target, branch = serveBranch }
				return "created " .. target
			end)
		else
			table.insert(agent, `Mirror {serveBranch}: none on this machine. If this machine should serve the `
				.. `long-running Rojo ports, rerun: devflow setup --mirror <directory outside the repository>`)
		end
	end
	if serving then
		local mirror = serving :: Mirrors.Mirror
		step("Mirror Rojo servers", function()
			local messages = Rojo.restart(config, mirror.path)
			return if #messages == 0 then "already serving the mirror" else table.concat(messages, "; ")
		end)
		step("Scheduled update", function()
			local status = Scheduler.status(config, mirror.path)
			if status.kind == "ok" then
				return "installed"
			end
			Scheduler.install(config, mirror.path, 5)
			return if status.kind == "broken" then `reinstalled, because {status.reason}` else `installed '{Scheduler.taskName(config)}'`
		end)
	end

	local needsKey = false
	for _, place in config.places do
		needsKey = needsKey or place.assetSource ~= nil
	end
	if not needsKey then
		table.insert(done, "Preview baselines: none needed (no place sets assetSource)")
	elseif Machine.getKey() then
		step("Preview baselines", function()
			local lines = {}
			for _, status in Baselines.sync(config, true) do
				if status.status == "failed" then
					error(status.message, 0)
				end
				table.insert(lines, status.status)
			end
			return table.concat(lines, ", ")
		end)
	else
		table.insert(user, "Open Cloud key (once per machine): Creator Hub > Open Cloud > API Keys > Create, owned by you, "
			.. "access permission legacy-asset -> manage only, no experience/IP restriction, no expiration. "
			.. "Then run `devflow key set` (an agent may start it: it opens a prompt window for you), then rerun devflow setup.")
	end
	print("devflow setup for " .. config.name)
	for _, line in done do
		print("  done   " .. line)
	end
	if #agent > 0 then
		print("Needs attention (agent):")
		for _, line in agent do
			print("  - " .. line)
		end
	end
	if #user > 0 then
		print("Needs the user:")
		for _, line in user do
			print("  - " .. line)
		end
	end
	return if #agent > 0 then 1 else 0
end

return Setup
