--!strict
-- Brings building work from a Studio window back into the worktree, and takes
-- pictures from the project's fixed cameras to compare before and after.
local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local Config = require("./config")
local Embedded = require("./embedded")
local Play = require("./play")
local Studio = require("./studio")
local Util = require("./util")

local Building = {}

-- Studio's MCP server cuts replies at 100,000 characters.
local SLICE = 90000

-- Saves one instance from the window as a model file and returns its part count.
function Building.capture(client: Studio.Client, studio: string, path: string, file: string, maxParts: number?): number
	local size = Studio.run(client, studio, "Edit", `local PATH = {Util.longString(path)}\nlocal SLICE_SIZE = {SLICE}\n{Embedded.capture}`)
	local slices = {}
	for index = 1, size do
		table.insert(slices, Studio.run(client, studio, "Edit", `return game:GetService("CoreGui").DevflowCapture["{index}"].Value`))
	end
	Studio.run(client, studio, "Edit", 'game:GetService("CoreGui").DevflowCapture:Destroy() return true')
	local bytes = Util.fromBase64(table.concat(slices))
	local instances = roblox.deserializeModel(buffer.tostring(bytes))
	assert(#instances == 1, "Studio returned an unreadable model")
	local parts = if instances[1]:IsA("BasePart") then 1 else 0
	for _, item in instances[1]:GetDescendants() do
		if item:IsA("BasePart") then
			parts += 1
		end
	end
	if maxParts and parts > maxParts then
		error(`{path} has {parts} parts, over this project's limit of {maxParts} (limits.parts in devflow.json). Nothing was written`, 0)
	end
	Util.ensureDirs((file:match("^(.*)\\[^\\]+$")) :: string)
	fs.writeFile(file, bytes)
	return parts
end

function Building.markCaptured(client: Studio.Client, studio: string, path: string)
	Studio.run(client, studio, "Edit", `workspace:SetAttribute("DevflowCaptured", {Util.longString((path:gsub("^game%.", "")))}) return true`)
end

-- Whether the Rojo project puts anything at this path.
function Building.isMapped(worktree: string, place: Config.Place, path: string, directory: string): boolean
	local file = Util.join(directory, "mapping.rbxl")
	Util.run("rojo", { "build", Util.full(place.project, worktree), "-o", file }, worktree)
	local node: any = roblox.deserializePlace(fs.readFile(file))
	fs.removeFile(file)
	for name in path:gsub("^game%.", ""):gmatch("[^.]+") do
		node = node and node:FindFirstChild(name)
	end
	return node ~= nil
end

-- The project.json lines that would map the captured file.
function Building.mapping(place: Config.Place, worktree: string, path: string, file: string): string
	local parts = path:gsub("^game%.", ""):split(".")
	local projectFolder = (Util.full(place.project, worktree):match("^(.*)\\[^\\]+$")) :: string
	local relative = Util.relative(projectFolder, file):gsub("\\", "/")
	return `under {table.concat(parts, " > ", 1, #parts - 1)}, add {serde.encode("json", { [parts[#parts]] = { ["$path"] = relative } })}`
end

function Building.shots(client: Studio.Client, config: Config.Config, studio: string, place: string, directory: string): number
	local count = 0
	for _, camera in config.cameras do
		if camera.place == nil or camera.place:lower() == place:lower() then
			print("  " .. Play.screenshot(client, studio, "Edit", Util.join(directory, camera.name), camera))
			count += 1
		end
	end
	return count
end

return Building
