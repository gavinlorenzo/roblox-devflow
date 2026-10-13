--!strict
-- `devflow setup`: does every machine step an agent may do, idempotently, and ends
-- with the exact steps only the user can do. Safe to rerun after each user step.
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local Baselines = require("./baselines")
local Config = require("./config")
local Git = require("./git")
local Machine = require("./machine")
local Mirrors = require("./mirrors")
local Plugin = require("./plugin")
local Rojo = require("./rojo")
local Scheduler = require("./scheduler")
local Util = require("./util")

local Setup = {}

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
			local ok, parsed = pcall(serde.decode, "toml", fs.readFile(file))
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

	step("Origin", function()
		local origin = Git.origin(config.root)
		assert(origin and table.find(config.repository.origins, origin), `origin is {origin or "unset"}; clone one of {table.concat(config.repository.origins, ", ")}`)
		return "ok"
	end)
	step("Project tools", function()
		local tools = pinnedTools(config)
		-- Trusting the project's own pinned tools lets unattended refreshes install them.
		for _, tool in tools do
			Util.exec("rokit", { "trust", tool }, config.root)
		end
		Util.run("rokit", { "install" }, config.root)
		local version = Rojo.version()
		assert(version == Rojo.REQUIRED_VERSION, `Rojo {version}; devflow needs {Rojo.REQUIRED_VERSION}`)
		return `trusted and installed {#tools} pinned tools (Rojo {version})`
	end)
	step("Dependencies", function()
		local missing = false
		for _, path in config.preview.requiredPaths do
			if not (fs.isDir(Util.join(config.root, path)) or fs.isFile(Util.join(config.root, path))) then
				missing = true
			end
		end
		if not missing then
			return "present"
		end
		local setup = config.dependencies.setup
		assert(setup, "required paths are missing and devflow.json has no dependencies.setup")
		local args = table.clone(setup)
		local program = table.remove(args, 1) :: string
		local result = Util.exec(program, args, config.root)
		assert(result.ok, "dependency setup failed: " .. Util.trim(result.stderr):sub(-400))
		return "installed"
	end)
	step("Rojo preview bridge", function()
		if Plugin.installed() then
			return "installed"
		end
		return Plugin.install()
	end)

	local mirrors = Mirrors.find(config)
	local serving: Mirrors.Mirror? = nil
	for _, mirror in mirrors do
		if mirror.branch == config.repository.serveBranch then
			serving = mirror
		end
	end
	local servesRojo = false
	for _, place in config.places do
		servesRojo = servesRojo or place.servePort ~= nil
	end
	if not serving and servesRojo then
		local root = mirrorRoot
		if root then
			step("Mirror " .. config.repository.serveBranch, function()
				local target = Util.full(root)
				Git.fetch(config.root)
				local ok = Git.try(config.root, { "show-ref", "--verify", "--quiet", "refs/heads/" .. config.repository.serveBranch })
				local args = if ok
					then { "worktree", "add", target, config.repository.serveBranch }
					else { "worktree", "add", "-b", config.repository.serveBranch, target, Config.mainRef(config) }
				Git.run(config.root, args)
				local setup = config.dependencies.setup
				if setup then
					local setupArgs = table.clone(setup)
					local program = table.remove(setupArgs, 1) :: string
					Util.exec(program, setupArgs, target)
				end
				serving = { path = target, branch = config.repository.serveBranch }
				return "created " .. target
			end)
		else
			table.insert(agent, `Mirror {config.repository.serveBranch}: none on this machine. If this machine should serve the `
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
			if Scheduler.state(config) then
				return "installed"
			end
			Scheduler.install(config, mirror.path, 5)
			return `installed '{Scheduler.taskName(config)}'`
		end)
	end

	if Machine.getKey() then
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
	table.insert(user, "Studio MCP connector: if your agent has no Roblox Studio tools (list_roblox_studios), install the "
		.. "Roblox Studio MCP server in Studio and your agent client. Restart open Studio windows after a plugin update.")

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
	print("Needs the user:")
	for _, line in user do
		print("  - " .. line)
	end
	return if #agent > 0 then 1 else 0
end

return Setup
