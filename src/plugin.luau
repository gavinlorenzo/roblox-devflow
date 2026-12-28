--!strict
-- Adds the preview bridge to the installed Rojo plugin. Managed previews get an
-- explicit endpoint, connector-reviewed initial sync and Edit-only reconciliation;
-- ordinary Studio windows keep Rojo's normal behaviour.
local DateTime = require("@lune/datetime")
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local Embedded = require("./embedded")
local Machine = require("./machine")
local Rojo = require("./rojo")
local Util = require("./util")

local Plugin = {}

local SENTINEL = "-- devflow preview bridge v3"

function Plugin.path(): string
	local override = process.env.DEVFLOW_PLUGIN_PATH
	if override and override ~= "" then
		return override
	end
	return Util.join(process.env.LOCALAPPDATA or "", "Roblox", "Plugins", "RojoManagedPlugin.rbxm")
end

local function load(path: string): (any, any)
	local roots = roblox.deserializeModel(fs.readFile(path))
	assert(#roots == 1 and roots[1].Name == "Rojo", "expected the installed Rojo plugin")
	local plugin = roots[1]:FindFirstChild("Plugin")
	assert(plugin and plugin:FindFirstChild("App") and roots[1]:FindFirstChild("Version"), "unexpected Rojo plugin layout")
	return roots, plugin
end

-- Any bridge, this one (SENTINEL) or a project-specific predecessor, forces a clean reinstall.
local function patched(plugin: any): boolean
	local source = (plugin.App :: any).Source :: string
	return source:find("preview bridge", 1, true) ~= nil or plugin:FindFirstChild("PreviewConnection") ~= nil
end

local function replace(source: string, old: string, new: string): string
	local start, stop = source:find(old, 1, true)
	assert(start and not source:find(old, (stop :: number) + 1, true), "Rojo patch anchor absent or ambiguous: " .. old)
	return source:sub(1, start - 1) .. new .. source:sub((stop :: number) + 1)
end

local function pluginVersion(root: any): string
	return Util.trim(tostring(root.Version.Value))
end

function Plugin.install(directory: string?): string
	local version = Rojo.version(directory)
	local path = Plugin.path()
	local backups = Util.join(Machine.root(), "plugin-backups")
	Util.ensureDir(backups)
	if fs.isFile(path) then
		local stamp = DateTime.now():formatUniversalTime("%Y%m%dT%H%M%SZ")
		fs.copy(path, Util.join(backups, `RojoManagedPlugin-{stamp}.rbxm`))
	end
	local roots, plugin
	if fs.isFile(path) then
		roots, plugin = load(path)
	end
	if not plugin or patched(plugin) or pluginVersion(roots[1]) ~= version then
		-- Patch a pristine copy of the matching Rojo plugin, never a patched one.
		Util.run("rojo", { "plugin", "install" }, directory)
		roots, plugin = load(path)
	end
	local found = pluginVersion(roots[1])
	assert(found == version, `installed plugin is Rojo {found}, not {version}`)
	local source = (plugin.App :: any).Source :: string
	source = replace(source, 'local App = Roact.Component:extend("App")',
		SENTINEL .. '\nlocal PreviewConnection = require(Plugin.PreviewConnection)\nlocal App = Roact.Component:extend("App")')
	source = replace(source, "function App:tryAutoReconnect()",
		"function App:tryAutoReconnect()\n\tif PreviewConnection.active() then return Promise.resolve(false) end")
	source = replace(source, "function App:setPriorSyncInfo(host: string, port: string, projectName: string)",
		"function App:setPriorSyncInfo(host: string, port: string, projectName: string)\n\tif PreviewConnection.active() then return end")
	source = replace(source, "function App:willUnmount()",
		"function App:willUnmount()\n\tif self.previewConnection then self.previewConnection:Disconnect() end")
	source = replace(source, "self.autoConnectPlaytestServerListener = Settings:onChanged",
		"PreviewConnection.attach(self)\n\tself.autoConnectPlaytestServerListener = Settings:onChanged")
	source = replace(source, 'twoWaySync = Settings:get("twoWaySync"),',
		'twoWaySync = not PreviewConnection.active() and Settings:get("twoWaySync"),')
	source = replace(source, "serveSession:onStatusChanged(function(status, details)",
		"serveSession:onStatusChanged(function(status, details)\n\t\tPreviewConnection.status(status, details)")
	source = replace(source, "serveSession:setConfirmCallback(function(instanceMap, patch, serverInfo)",
		"serveSession:setConfirmCallback(function(instanceMap, patch, serverInfo)\n\t\tlocal previewDecision = PreviewConnection.confirm(instanceMap, patch, serverInfo)\n\t\tif previewDecision then return previewDecision end")
	source = replace(source, 'and RunService:IsServer()\n\t\tand Settings:get("autoConnectPlaytestServer")',
		'and RunService:IsServer()\n\t\tand (PreviewConnection.active() or Settings:get("autoConnectPlaytestServer"))')
	source = replace(source, 'return RunService:IsEdit() and Settings:get("autoConnectPlaytestServer")',
		'return RunService:IsEdit() and (PreviewConnection.active() or Settings:get("autoConnectPlaytestServer"))')
	-- The game creates RemoteEvents at runtime; a Play-mode reconciliation would
	-- delete them. Managed previews therefore sync Edit only and Play a snapshot.
	source = replace(source, "function App:isAutoConnectPlaytestServerAvailable()",
		"function App:isAutoConnectPlaytestServerAvailable()\n\tif PreviewConnection.active() then return false end")
	source = replace(source, "function App:startSession()",
		"function App:startSession()\n\tif PreviewConnection.active() and not RunService:IsEdit() then return end")
	;(plugin.App :: any).Source = source
	for name, text in { PreviewConnection = Embedded.PreviewConnection, SourceVerifier = Embedded.SourceVerifier } do
		local module = roblox.Instance.new("ModuleScript")
		module.Name = name;
		(module :: any).Source = text
		module.Parent = plugin
	end
	fs.writeFile(path, roblox.serializeModel(roots))
	return `Patched {path} (Rojo {version}). New Studio windows load the bridge; open ones keep their plugin until restarted. Backups: {backups}`
end

-- Studio has one Rojo plugin, so it must also match the version this project pins.
function Plugin.installed(version: string): boolean
	local path = Plugin.path()
	if not fs.isFile(path) then
		return false
	end
	local roots, plugin = load(path)
	return pluginVersion(roots[1]) == version and ((plugin.App :: any).Source :: string):find(SENTINEL, 1, true) ~= nil
end

return Plugin
