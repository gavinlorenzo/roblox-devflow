--!strict
-- Runs the project's *.test.luau files, each in its own playtest. devflow reads a
-- file once to learn its steps, and sends the file to Studio to run each step there.
-- setups.luau in the same folder holds named steps that bring the game to a situation,
-- and helpers.luau returns a function that adds the project's own helpers to t.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local task = require("@lune/task")
local Config = require("./config")
local Embedded = require("./embedded")
local Git = require("./git")
local InGame = require("./ingame")
local Machine = require("./machine")
local Play = require("./play")
local Session = require("./session")
local Studio = require("./studio")
local Util = require("./util")

local Testing = {}

export type Test = { name: string, file: string, source: string, place: string, allowErrors: { string }, setup: { string }, players: number, shared: boolean, steps: { any } }
export type Setups = { helpers: string, source: string, steps: { [string]: { any } } }
type Run = { session: Session.Session, directory: string }
-- Where a step's function is, as an expression in the code that devflow sends.
type Origin = { chunks: { InGame.Chunk }, steps: string, argument: string, player: number }

local SETUPS = "setups.luau"
local HELPERS = "helpers.luau"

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

local function evaluate(file: string, source: string): any
	local ok, value = pcall(function()
		return luau.load(source, { debugName = file })()
	end)
	if not ok then
		error(`{file} could not be read: {Util.message(value)}. Code outside the steps runs before Studio, so it cannot use game or require`, 0)
	end
	return value
end

local function checkSteps(steps: any, where: string)
	if type(steps) ~= "table" or #steps == 0 then
		error(`{where} must have steps`, 0)
	end
	for index, step in steps do
		if not actionOf(step) then
			error(`{where}: step {index} needs exactly one of {table.concat(ACTIONS, ", ")}`, 0)
		end
	end
end

type Setup = { name: string, value: string | number | nil, player: number }

-- "coins=5000" gives the setup "coins" the number 5000. "player2:coins=5000" does it for the second player.
local function parseSetup(text: string): Setup
	local player, rest = text:match("^player(%d):(.+)$")
	local whole = (rest or text) :: string
	local name, value = whole:match("^([^=]+)=(.*)$")
	return { name = (name or whole) :: string, value = value and (tonumber(value) or value), player = tonumber(player) or 1 }
end

local function checkSetups(names: { string }, setups: Setups, where: string)
	for _, text in names do
		local setup = parseSetup(text).name
		if not setups.steps[setup] then
			local known = {}
			for name in setups.steps do
				table.insert(known, name)
			end
			table.sort(known)
			error(`{where}: no setup named {setup} in {SETUPS}. It has: {if #known > 0 then table.concat(known, ", ") else "none"}`, 0)
		end
	end
end

local function load(file: string, config: Config.Config, setups: Setups): Test
	local source = fs.readFile(file)
	local name = (file:match("([^\\]+)%.test%.luau$")) :: string
	local spec = evaluate(file, source)
	if type(spec) ~= "table" then
		error(`{file} must return a table with steps`, 0)
	end
	checkSteps(spec.steps, file)
	checkSetups(spec.setup or {}, setups, file)
	local place = spec.place or config.places[1].name
	Config.place(config, place)
	return { name = name, file = file, source = source, place = place, allowErrors = spec.allowErrors or {}, setup = spec.setup or {}, players = spec.players or 1, shared = spec.shared == true, steps = spec.steps }
end

function Testing.directory(config: Config.Config, worktree: string): string
	return Util.full(config.tests, worktree)
end

function Testing.setups(config: Config.Config, worktree: string): Setups
	local helpersFile = Util.join(Testing.directory(config, worktree), HELPERS)
	local helpers = if fs.isFile(helpersFile) then fs.readFile(helpersFile) else "return function() end"
	local file = Util.join(Testing.directory(config, worktree), SETUPS)
	if not fs.isFile(file) then
		return { helpers = helpers, source = "return {}", steps = {} }
	end
	local source = fs.readFile(file)
	local steps = evaluate(file, source)
	for name, list in steps do
		checkSteps(list, `{file}: {name}`)
	end
	return { helpers = helpers, source = source, steps = steps }
end

function Testing.find(config: Config.Config, worktree: string, filter: string?): { Test }
	local setups = Testing.setups(config, worktree)
	local tests = {}
	local function visit(directory: string)
		local entries = fs.readDir(directory)
		table.sort(entries)
		for _, entry in entries do
			local path = Util.join(directory, entry)
			if fs.isDir(path) then
				visit(path)
			elseif entry:match("%.test%.luau$") and (not filter or entry:lower():find(filter:lower(), 1, true)) then
				table.insert(tests, load(path, config, setups))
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

local function perform(run: Run, step: any, index: number, origin: Origin)
	local session = run.session
	local action = actionOf(step) :: string
	local value = step[action]
	local player = step.player or origin.player
	local studio = session.clients[player] or error(`there is no player {player}; set players in the test`, 0)
	local function input(tool: string, actions: { any })
		Studio.call(session.mcp, tool, { studio_id = studio, datamodel_type = "Client", actions = actions })
	end
	if action == "server" or action == "client" then
		InGame.run(
			session.mcp,
			if action == "server" then session.server else studio,
			if action == "server" then "Server" else "Client",
			origin.chunks,
			`t.player = {if action == "server" then `t.players[{player}]` else "t.player"}\nextend(t)\n{origin.steps}[{index}].{action}(t{origin.argument})`,
			step.timeout
		)
	elseif action == "press" then
		input("user_keyboard_input", { { action = "keyPress", key_code = value } })
	elseif action == "hold" then
		input("user_keyboard_input", {
			{ action = "keyDown", key_code = value },
			{ action = "wait", wait_time_ms = (step.seconds or 1) * 1000 },
			{ action = "keyUp", key_code = value },
		})
	elseif action == "type" then
		input("user_keyboard_input", { { action = "textInput", text = value } })
	elseif action == "click" then
		Play.click(session.mcp, studio, value, step.timeout)
	elseif action == "moveTo" then
		local target: { [string]: any } = { studio_id = studio, datamodel_type = "Client" }
		if type(value) == "string" then
			target.instance_path = value
		else
			target.x = value[1]
			target.y = value[2]
			target.z = value[3]
		end
		Studio.call(session.mcp, "character_navigation", target)
	elseif action == "wait" then
		task.wait(value)
	elseif action == "shot" then
		Play.screenshot(session.mcp, studio, "Client", Util.join(run.directory, value))
	end
end

local function chunk(name: string, file: string, source: string): InGame.Chunk
	return { name = name, file = file, source = source }
end

local function performAll(run: Run, steps: { any }, origin: Origin, prefix: string)
	for index, step in steps do
		local passed, reason = pcall(function(): any
			perform(run, step, index, origin)
			return nil
		end)
		if not passed then
			error(`{prefix}{describe(step, index)}: {Util.message(reason)}`, 0)
		end
	end
end

-- Brings a running playtest to the situation that the named setups describe, in order.
function Testing.applySetups(session: Session.Session, directory: string, setups: Setups, names: { string })
	checkSetups(names, setups, "--setup")
	for _, text in names do
		local setup = parseSetup(text)
		local value = setup.value
		performAll({ session = session, directory = directory }, setups.steps[setup.name], {
			chunks = { chunk("t", "devflow", Embedded.helpers), chunk("extend", HELPERS, setups.helpers), chunk("setups", SETUPS, setups.source) },
			steps = `setups[{string.format("%q", setup.name)}]`,
			argument = if value == nil then "" elseif type(value) == "number" then `, {value}` else ", " .. Util.longString(value),
			player = setup.player,
		}, `setup {text}, `)
	end
end

-- Runs one test in a playtest that has started. Returns why it failed, or nil when it passed.
local function runOne(session: Session.Session, directory: string, setups: Setups, test: Test, seen: Play.Seen): string?
	local failure: string? = nil
	local ok, problem = pcall(function()
		Testing.applySetups(session, directory, setups, test.setup)
		performAll({ session = session, directory = directory }, test.steps, {
			chunks = { chunk("t", "devflow", Embedded.helpers), chunk("extend", HELPERS, setups.helpers), chunk("test", test.name .. ".test.luau", test.source) },
			steps = "test.steps",
			argument = "",
			player = 1,
		}, "")
	end)
	if not ok then
		failure = Util.message(problem)
		for index, id in session.clients do
			pcall(function()
				Play.screenshot(session.mcp, id, "Client", Util.join(directory, if index == 1 then "failure" else `failure-player{index}`))
			end)
		end
	end
	local collected, entries = pcall(Play.logs, session, seen)
	if not collected then
		return failure or "could not read the logs: " .. Util.message(entries)
	end
	Play.writeLogs(directory, entries)
	for _, entry in Play.errors(entries) do
		-- Studio's own data store limits, which many tests in a row can reach.
		local allowed = entry.text:find("TooManyRequests", 1, true) ~= nil
		for _, pattern in test.allowErrors do
			allowed = allowed or entry.text:find(pattern) ~= nil
		end
		if not allowed and not failure then
			failure = `script error ({entry.side}): {entry.text}`
		end
	end
	return failure
end

-- Runs the tests of one place in its window and returns how many failed. Tests marked
-- `shared` follow each other in one playtest. Every other test gets its own, with a new save.
function Testing.run(mcp: Studio.Client, config: Config.Config, window: string, setups: Setups, tests: { Test }): number
	local ordered = table.clone(tests)
	table.sort(ordered, function(a, b)
		if a.shared ~= b.shared then
			return a.shared
		elseif a.players ~= b.players then
			return a.players < b.players
		end
		return a.name < b.name
	end)
	local attribute = config.preview.gameSessionAttribute
	local save = attribute and Studio.run(mcp, window, "Edit", `return workspace:GetAttribute("{attribute}")`)
	local session: Session.Session? = nil
	local seen: Play.Seen = {}
	local before: { string } = {}
	local failed = 0

	local function stop()
		if session then
			pcall(Session.stop, mcp, window)
			session = nil
			seen = {}
			before = {}
		end
	end

	for _, test in ordered do
		local started = os.clock()
		local directory = Play.runDirectory(config, test.name)
		if session and not (test.shared and #session.clients == test.players) then
			stop()
		end
		local ok, failure = pcall(function(): string?
			if not session then
				if attribute then
					Studio.run(mcp, window, "Edit", `workspace:SetAttribute("{attribute}", "{Util.newId()}") return true`)
				end
				session = Session.start(mcp, window, test.players)
			end
			return runOne(session :: Session.Session, directory, setups, test, seen)
		end)
		local reason = if ok then failure else Util.message(failure)
		local lines = { `{if reason then "FAIL" else "PASS"} {test.name} ({string.format("%.0f", os.clock() - started)} s)` }
		if reason then
			failed += 1
			table.insert(lines, "  " .. reason)
			if #before > 0 then
				table.insert(lines, `  It shared a playtest with {table.concat(before, ", ")}. Remove shared = true if it needs a fresh one`)
			end
		end
		table.insert(lines, "  " .. directory)
		print(table.concat(lines, "\n"))
		table.insert(before, test.name)
		if reason or not test.shared then
			-- A failed test can leave anything behind, so the next one starts fresh.
			if not ok then
				pcall(Session.stop, mcp, window)
			end
			stop()
		end
	end
	stop()
	if attribute then
		Studio.run(mcp, window, "Edit", `workspace:SetAttribute("{attribute}", {if save then `"{save}"` else "nil"}) return true`)
	end
	return failed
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
