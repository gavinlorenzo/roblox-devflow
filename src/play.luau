--!strict
-- Playtests a window and collects what happened: errors, warnings and a screenshot.
local DateTime = require("@lune/datetime")
local fs = require("@lune/fs")
local Config = require("./config")
local Embedded = require("./embedded")
local Machine = require("./machine")
local Session = require("./session")
local Studio = require("./studio")
local Util = require("./util")

local Play = {}

export type Entry = { side: string, kind: string, text: string, count: number }

local KEEP_RUNS = 40

-- A new folder for one run's evidence. Only each worktree's newest runs are kept.
function Play.runDirectory(config: Config.Config, name: string): string
	local root = Util.join(Machine.project(config.name), "runs", (config.root:match("([^\\/]+)[\\/]*$")) :: string)
	Util.ensureDirs(root)
	local entries = fs.readDir(root)
	table.sort(entries)
	for index = 1, #entries - KEEP_RUNS + 1 do
		pcall(fs.removeDir, Util.join(root, entries[index]))
	end
	local directory = Util.join(root, `{DateTime.now():formatLocalTime("%Y%m%d-%H%M%S")}-{name}-{Util.newId():sub(1, 4)}`)
	Util.ensureDir(directory)
	return directory
end

-- How often each message has been seen, so that a shared playtest reports only new ones.
export type Seen = { [string]: number }

function Play.logs(session: Session.Session, seen: Seen?): { Entry }
	local entries: { Entry } = {}
	local function collect(side: string, studio: string, model: "Server" | "Client")
		for _, entry in Studio.run(session.mcp, studio, model, Embedded.logs) do
			entry.side = side
			if seen then
				local key = side .. entry.kind .. entry.text
				local total = entry.count
				entry.count = total - (seen[key] or 0)
				seen[key] = total
				if entry.count <= 0 then
					continue
				end
			end
			table.insert(entries, entry)
		end
	end
	collect("Server", session.server, "Server")
	for index, id in session.clients do
		collect(if #session.clients == 1 then "Client" else `Client {index}`, id, "Client")
	end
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

-- Clicks a button by its name, text or path, once it is on screen, still and not covered.
function Play.click(mcp: Studio.Client, studio: string, button: string, seconds: number?)
	local target = Studio.run(mcp, studio, "Client", `local WANTED, SECONDS = {Util.longString(button)}, {seconds or 15}\n{Embedded.gui}`)
	Studio.call(mcp, "user_mouse_input", { studio_id = studio, datamodel_type = "Client", actions = {
		{ action = "moveTo", x = target.x, y = target.y },
		{ action = "mouseButtonClick", mouse_button = "left" },
	} })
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
function Play.printLogs(place: string, entries: { Entry }, file: string)
	local errors = Play.errors(entries)
	local warnings = 0
	for _, entry in entries do
		if entry.kind == "Warning" then
			warnings += entry.count
		end
	end
	print(`{place}: {#errors} different errors, {warnings} warnings. Logs: {file}`)
	for _, entry in errors do
		print(`  ERROR ({entry.side}{if entry.count > 1 then `, {entry.count} times` else ""}): {entry.text}`)
	end
end

return Play
