--!strict
-- Rojo project trees, and the servers a mirror runs on fixed ports.
local Config = require("./config")
local Machine = require("./machine")
local Util = require("./util")

local Rojo = {}

-- Versions whose Studio plugin the preview bridge patch has been checked against.
Rojo.SUPPORTED = { "7.7.0", "7.7.1", "7.8.0", "7.8.1" }

export type Source = "not running" | "mirror" | "another checkout" | "unverified (relative path)"
-- `pid` is nil when nothing listens on the port.
export type ServerStatus = { place: string, port: number, pid: number?, source: Source, responding: boolean }

-- Rewrites every $path to an absolute path so a generated project can live anywhere.
function Rojo.absolutize(node: any, base: string)
	if type(node) ~= "table" then
		return
	end
	for key, value in node do
		if key == "$path" and type(value) == "string" then
			node[key] = Util.full(value, base)
		elseif key == "$path" and type(value) == "table" and type(value.optional) == "string" then
			value.optional = Util.full(value.optional, base)
		elseif type(key) ~= "string" or key:sub(1, 1) ~= "$" then
			Rojo.absolutize(value, base)
		end
	end
end

-- File-system roots a project maps; the preview watcher polls these.
function Rojo.fileRoots(node: any, into: { string }?): { string }
	local roots = into or {}
	if type(node) ~= "table" then
		return roots
	end
	for key, value in node do
		if key == "$path" and type(value) == "string" then
			table.insert(roots, value)
		elseif key == "$path" and type(value) == "table" and type(value.optional) == "string" then
			table.insert(roots, value.optional)
		elseif type(key) ~= "string" or key:sub(1, 1) ~= "$" then
			Rojo.fileRoots(value, roots)
		end
	end
	return roots
end

-- Folders below a service that opt out of Rojo ownership ($ignoreUnknownInstances);
-- the source verifier does not treat unknown scripts inside them as stale.
function Rojo.optOuts(tree: any, services: { string }): { { string } }
	local found = {}
	local function walk(node: any, path: { string })
		if type(node) ~= "table" then
			return
		end
		if #path > 1 and node["$ignoreUnknownInstances"] == true then
			table.insert(found, table.clone(path))
			return
		end
		for key, value in node do
			if type(key) == "string" and key:sub(1, 1) ~= "$" then
				local child = table.clone(path)
				table.insert(child, key)
				walk(value, child)
			end
		end
	end
	for _, service in services do
		walk(tree[service], { service })
	end
	return found
end

-- The Rojo version that `directory` pins; throws if devflow does not support it.
function Rojo.version(directory: string?): string
	local ok, output = pcall(Util.run, "rojo", { "--version" }, directory)
	if not ok then
		error("Rojo is not available here; add it to the project with: rokit add rojo-rbx/rojo", 0)
	end
	local version = (output :: string):gsub("^Rojo%s+", "")
	if not table.find(Rojo.SUPPORTED, version) then
		error(`Rojo {version} is not supported; pin one of {table.concat(Rojo.SUPPORTED, ", ")} in the project's rokit.toml or aftman.toml`, 0)
	end
	return version
end

function Rojo.serverStatus(config: Config.Config, mirror: string?): { ServerStatus }
	local ports = {}
	local byPort = {}
	for _, place in config.places do
		if place.servePort then
			table.insert(ports, tostring(place.servePort))
			byPort[place.servePort] = place.name
		end
	end
	if #ports == 0 then
		return {}
	end
	local raw = Util.psJson(
		"$out = foreach ($port in @(" .. table.concat(ports, ",") .. ")) { "
			.. "$l = Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue | Select-Object -First 1; "
			.. "if (!$l) { @{ Port = $port; Pid = 0; Command = ''; Responding = $false }; continue }; "
			.. "$c = (Get-CimInstance Win32_Process -Filter \"ProcessId = $($l.OwningProcess)\").CommandLine; "
			.. "$r = try { (Invoke-WebRequest \"http://127.0.0.1:$port/api/rojo\" -UseBasicParsing -TimeoutSec 3).StatusCode -eq 200 } catch { $false }; "
			.. "@{ Port = $port; Pid = $l.OwningProcess; Command = [string]$c; Responding = $r } }; "
			.. "ConvertTo-Json -Compress -Depth 3 -InputObject @($out)"
	)
	local statuses: { ServerStatus } = {}
	for _, entry in raw do
		local command = (entry.Command :: string):gsub("/", "\\"):lower()
		local source: Source = if entry.Pid == 0
			then "not running"
			elseif mirror and command:find(Util.full(mirror):lower(), 1, true) then "mirror"
			elseif command:match('serve%s+"?%a:\\') then "another checkout"
			else "unverified (relative path)"
		table.insert(statuses, {
			place = byPort[entry.Port],
			port = entry.Port,
			pid = if entry.Pid == 0 then nil else entry.Pid,
			source = source,
			responding = entry.Responding,
		})
	end
	return statuses
end

-- Restarts servers that are missing, unresponsive or not serving the mirror, with
-- absolute project paths so their source can always be verified.
function Rojo.restart(config: Config.Config, mirror: string): { string }
	local messages = {}
	local rojo = Util.ps("(Get-Command rojo -ErrorAction Stop).Source")
	local state = Machine.project(config.name)
	for _, status in Rojo.serverStatus(config, mirror) do
		if status.source == "mirror" and status.responding then
			continue
		end
		if status.pid then
			-- Tool-manager shims launch the listener as a child; stop both.
			Util.ps(
				`$p = (Get-CimInstance Win32_Process -Filter "ProcessId = {status.pid}").ParentProcessId; `
					.. `Stop-Process -Id {status.pid} -Force; `
					.. "$parent = Get-CimInstance Win32_Process -Filter \"ProcessId = $p\"; "
					.. "if ($parent -and $parent.Name -eq 'rojo.exe') { Stop-Process -Id $p -Force -ErrorAction SilentlyContinue }"
			)
			Util.wait(0.5)
		end
		local place = Config.place(config, status.place)
		local project = Util.full(place.project, mirror)
		Util.spawnDetached(rojo, { "serve", project, "--port", tostring(status.port) }, mirror,
			Util.join(state, `rojo-{place.name}.log`), Util.join(state, `rojo-{place.name}.err`))
		table.insert(messages, `Restarted {place.name} Rojo on {status.port} from {mirror} (was: {status.source}); reconnect its Studio window`)
	end
	return messages
end

return Rojo
