--!strict
-- Runs the project's *.test.luau files, each in its own playtest. devflow reads a
-- file once to learn its steps, and sends the file to Studio to run each step there.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local task = require("@lune/task")
local Config = require("./config")
local Embedded = require("./embedded")
local Git = require("./git")
local Machine = require("./machine")
local Play = require("./play")
local Studio = require("./studio")
local Util = require("./util")

local Testing = {}

export type Test = { name: string, file: string, source: string, place: string, allowErrors: { string }, steps: { any } }
type Run = { client: Studio.Client, studio: string, directory: string }

local ACTIONS = { "server", "client", "press", "hold", "type", "click", "moveTo", "wait", "shot" }

local function actionOf(step: any): string?
	local found = nil
	for _, action in ACTIONS do
		if type(step) == "table" and step[action] ~= nil then
			if found then
				return nil
			end
			found = action
		end
	end
	return found
end

local function load(file: string, config: Config.Config): Test
	local source = fs.readFile(file)
	local name = (file:match("([^\\]+)%.test%.luau$")) :: string
	local ok, spec = pcall(function()
		return luau.load(source, { debugName = name })()
	end)
	if not ok then
		error(`{file} could not be read: {Util.message(spec)}. Code outside the steps runs before Studio, so it cannot use game or require`, 0)
	end
	if type(spec) ~= "table" or type(spec.steps) ~= "table" or #spec.steps == 0 then
		error(`{file} must return a table with steps`, 0)
	end
	for index, step in spec.steps do
		if not actionOf(step) then
			error(`{file}: step {index} needs exactly one of {table.concat(ACTIONS, ", ")}`, 0)
		end
	end
	local place = spec.place or config.places[1].name
	Config.place(config, place)
	return { name = name, file = file, source = source, place = place, allowErrors = spec.allowErrors or {}, steps = spec.steps }
end

function Testing.directory(config: Config.Config, worktree: string): string
	return Util.full(config.tests, worktree)
end

function Testing.find(config: Config.Config, worktree: string, filter: string?): { Test }
	local tests = {}
	local function visit(directory: string)
		local entries = fs.readDir(directory)
		table.sort(entries)
		for _, entry in entries do
			local path = Util.join(directory, entry)
			if fs.isDir(path) then
				visit(path)
			elseif entry:match("%.test%.luau$") and (not filter or entry:lower():find(filter:lower(), 1, true)) then
				table.insert(tests, load(path, config))
			end
		end
	end
	if fs.isDir(Testing.directory(config, worktree)) then
		visit(Testing.directory(config, worktree))
	end
	return tests
end

local function describe(step: any, index: number): string
	local action = actionOf(step) :: string
	local value = step[action]
	return step.name or `step {index} ({action}{if type(value) == "string" or type(value) == "number" then " " .. tostring(value) else ""})`
end

local function input(run: Run, tool: string, actions: { any })
	Studio.call(run.client, tool, { studio_id = run.studio, datamodel_type = "Client", actions = actions })
end

local function perform(run: Run, test: Test, index: number)
	local step = test.steps[index]
	local action = actionOf(step) :: string
	local value = step[action]
	if action == "server" or action == "client" then
		local before = `{Embedded.helpers}\nlocal test = (function()\n`
		local code = `{before}{test.source}\nend)()\ntest.steps[{index}].{action}(t)\nreturn true`
		local ok, problem = pcall(function(): any
			Studio.run(run.client, run.studio, if action == "server" then "Server" else "Client", code, step.timeout or 60)
			return nil
		end)
		if not ok then
			-- Studio counts lines from the start of everything it was sent, plus one that Studio.run adds.
			local offset = #before:split("\n")
			error((Util.message(problem):gsub("AssistantCommand:(%d+)", function(line)
				return `{test.name}.test.luau:{(tonumber(line) :: number) - offset}`
			end)), 0)
		end
	elseif action == "press" then
		input(run, "user_keyboard_input", { { action = "keyPress", key_code = value } })
	elseif action == "hold" then
		input(run, "user_keyboard_input", {
			{ action = "keyDown", key_code = value },
			{ action = "wait", wait_time_ms = (step.seconds or 1) * 1000 },
			{ action = "keyUp", key_code = value },
		})
	elseif action == "type" then
		input(run, "user_keyboard_input", { { action = "textInput", text = value } })
	elseif action == "click" then
		input(run, "user_mouse_input", {
			{ action = "moveTo", instance_path = value },
			{ action = "mouseButtonClick", mouse_button = "left" },
		})
	elseif action == "moveTo" then
		local target: { [string]: any } = { studio_id = run.studio, datamodel_type = "Client" }
		if type(value) == "string" then
			target.instance_path = value
		else
			target.x = value[1]
			target.y = value[2]
			target.z = value[3]
		end
		Studio.call(run.client, "character_navigation", target)
	elseif action == "wait" then
		task.wait(value)
	elseif action == "shot" then
		Play.screenshot(run.client, run.studio, "Client", Util.join(run.directory, value))
	end
end

-- Plays one test and returns why it failed, or nil when it passed.
function Testing.run(client: Studio.Client, config: Config.Config, studio: string, test: Test): string?
	local run: Run = { client = client, studio = studio, directory = Play.runDirectory(config.name, test.name) }
	local failure: string? = nil
	local started = os.clock()
	local ok, problem = pcall(function()
		local attribute = config.preview.gameSessionAttribute
		if attribute then
			-- A new save for every test, so earlier runs cannot change the result.
			Studio.run(client, studio, "Edit", `workspace:SetAttribute("{attribute}", "{Util.newId()}") return true`)
		end
		Play.start(client, studio)
		for index, step in test.steps do
			local passed, reason = pcall(function(): any
				perform(run, test, index)
				return nil
			end)
			if not passed then
				failure = `{describe(step, index)}: {Util.message(reason)}`
				break
			end
		end
	end)
	if not ok then
		failure = Util.message(problem)
	end
	pcall(function()
		if failure then
			Play.screenshot(client, studio, "Client", Util.join(run.directory, "failure"))
		end
	end)
	local collected, entries = pcall(Play.logs, client, studio)
	pcall(Play.stop, client, studio)
	if collected then
		Play.writeLogs(run.directory, entries)
		for _, entry in Play.errors(entries) do
			local allowed = false
			for _, pattern in test.allowErrors do
				allowed = allowed or entry.text:find(pattern) ~= nil
			end
			if not allowed and not failure then
				failure = `script error ({entry.side}): {entry.text}`
			end
		end
	elseif not failure then
		failure = "could not read the logs: " .. Util.message(entries)
	end
	print(`{if failure then "FAIL" else "PASS"} {test.name} ({string.format("%.0f", os.clock() - started)} s)`)
	if failure then
		print(`  {failure}`)
	end
	print(`  {run.directory}`)
	return failure
end

local function recordFile(config: Config.Config): string
	return Util.join(Machine.project(config.name), "tested.json")
end

-- Remembers that every test passed on a commit, for `devflow stage`.
function Testing.recordPass(config: Config.Config, worktree: string)
	if #Git.freshness(worktree, "HEAD").dirty == 0 then
		Util.writeJson(recordFile(config), { sha = Git.run(worktree, { "rev-parse", "HEAD" }) })
	end
end

function Testing.passed(config: Config.Config, sha: string): boolean
	local file = recordFile(config)
	return fs.isFile(file) and Util.readJson(file).sha == sha
end

return Testing
