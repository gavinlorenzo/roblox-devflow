--!strict
-- Playtests a window and collects what happened: errors, warnings and a screenshot.
local DateTime = require("@lune/datetime")
local fs = require("@lune/fs")
local task = require("@lune/task")
local Embedded = require("./embedded")
local Machine = require("./machine")
local Studio = require("./studio")
local Util = require("./util")

local Play = {}

export type Entry = { side: "Server" | "Client", kind: string, text: string, count: number }

local KEEP_RUNS = 20

-- A new folder for one run's evidence. Only the newest runs are kept.
function Play.runDirectory(project: string, name: string): string
	local root = Util.join(Machine.project(project), "runs")
	Util.ensureDir(root)
	local entries = fs.readDir(root)
	table.sort(entries)
	for index = 1, #entries - KEEP_RUNS + 1 do
		pcall(fs.removeDir, Util.join(root, entries[index]))
	end
	local directory = Util.join(root, `{DateTime.now():formatLocalTime("%Y%m%d-%H%M%S")}-{name}-{Util.newId():sub(1, 4)}`)
	Util.ensureDir(directory)
	return directory
end

-- Starts Play and waits until the player is in the game on both sides.
function Play.start(client: Studio.Client, studio: string)
	Studio.call(client, "start_stop_play", { studio_id = studio, is_start = true })
	local deadline = os.clock() + 60
	while true do
		local ok, ready = pcall(function()
			return Studio.run(client, studio, "Server", 'return #game:GetService("Players"):GetPlayers() > 0')
				and Studio.run(client, studio, "Client", 'return game:IsLoaded() and game:GetService("Players").LocalPlayer ~= nil')
		end)
		if ok and ready then
			return
		end
		assert(os.clock() < deadline, "the player did not join within 60 seconds of pressing Play")
		task.wait(0.5)
	end
end

function Play.stop(client: Studio.Client, studio: string)
	Studio.call(client, "start_stop_play", { studio_id = studio, is_start = false })
end

function Play.logs(client: Studio.Client, studio: string): { Entry }
	local entries: { Entry } = {}
	local function collect(side: "Server" | "Client")
		for _, entry in Studio.run(client, studio, side, Embedded.logs) do
			entry.side = side
			table.insert(entries, entry)
		end
	end
	collect("Server")
	collect("Client")
	return entries
end

function Play.errors(entries: { Entry }): { Entry }
	local errors = {}
	for _, entry in entries do
		if entry.kind == "Error" then
			table.insert(errors, entry)
		end
	end
	return errors
end

-- Saves a picture and returns its path. Without a camera it shows the current view.
function Play.screenshot(client: Studio.Client, studio: string, model: "Edit" | "Client", file: string, camera: { position: { number }, lookAt: { number } }?): string
	local content = Studio.call(client, "screen_capture", {
		studio_id = studio,
		datamodel_type = model,
		capture_id = "devflow",
		camera_position = camera and camera.position,
		look_at_position = camera and camera.lookAt,
	})
	for _, item in content do
		if item.data then
			local path = file .. (if item.mimeType == "image/png" then ".png" else ".jpg")
			fs.writeFile(path, Util.fromBase64(item.data))
			return path
		end
	end
	error("Studio returned no picture: " .. Studio.text(content), 0)
end

function Play.writeLogs(directory: string, entries: { Entry }): string
	local lines = {}
	for _, entry in entries do
		table.insert(lines, `[{entry.side} {entry.kind}]{if entry.count > 1 then ` x{entry.count}` else ""} {entry.text}`)
	end
	local file = Util.join(directory, "logs.txt")
	fs.writeFile(file, table.concat(lines, "\n") .. "\n")
	return file
end

-- Prints errors in full and warnings as a count, because warnings are often noise.
function Play.printLogs(entries: { Entry }, file: string)
	local errors = Play.errors(entries)
	local warnings = 0
	for _, entry in entries do
		if entry.kind == "Warning" then
			warnings += entry.count
		end
	end
	for _, entry in errors do
		print(`  ERROR ({entry.side}{if entry.count > 1 then `, {entry.count} times` else ""}): {entry.text}`)
	end
	print(`  {#errors} different errors, {warnings} warnings. Logs: {file}`)
end

return Play
