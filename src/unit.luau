--!strict
-- Runs *.unit.luau files without Studio. devflow builds the place with Rojo, loads
-- it here and runs the project's real ModuleScripts, so a test can require them by
-- their path in the game. Only plain data and logic work: there is no physics, no
-- players, no networking and no waiting for events.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox: any = require("@lune/roblox")
local serde = require("@lune/serde")
local task = require("@lune/task")
local Config = require("./config")
local Embedded = require("./embedded")
local Machine = require("./machine")
local Rojo = require("./rojo")
local Util = require("./util")

local Unit = {}

export type Suite = { name: string, file: string, source: string, place: Config.Place }

function Unit.find(config: Config.Config, directory: string, filter: string?): { Suite }
	local suites = {}
	local function visit(folder: string)
		local entries = fs.readDir(folder)
		table.sort(entries)
		for _, entry in entries do
			local path = Util.join(folder, entry)
			local name = entry:match("^(.+)%.unit%.luau$")
			if fs.isDir(path) then
				visit(path)
			elseif name and (not filter or name:lower():find(filter:lower(), 1, true)) then
				local source = fs.readFile(path)
				-- The file runs inside the place, so its place has to be known before it runs.
				local place = source:match("^%-%- place: ([%w_%-]+)") or source:match("\n%-%- place: ([%w_%-]+)")
				table.insert(suites, { name = name, file = path, source = source, place = if place then Config.place(config, place) else config.places[1] })
			end
		end
	end
	if fs.isDir(directory) then
		visit(directory)
	end
	return suites
end

-- An event that never fires.
local function silentEvent(): any
	local connection = { Connected = true }
	function connection:Disconnect()
		self.Connected = false
	end
	local function connect()
		return connection
	end
	return { Connect = connect, Once = connect, ConnectParallel = connect, Wait = function()
		error("nothing fires events in a unit test; use a *.test.luau file for this", 2)
	end }
end

-- Events that modules often connect to while they load.
local EVENTS: { [string]: { string } } = {
	Instance = { "AncestryChanged", "AttributeChanged", "Changed", "ChildAdded", "ChildRemoved", "DescendantAdded", "DescendantRemoving", "Destroying" },
	RunService = { "Heartbeat", "PostSimulation", "PreAnimation", "PreRender", "PreSimulation", "RenderStepped", "Stepped" },
	Players = { "PlayerAdded", "PlayerRemoving" },
	RemoteEvent = { "OnServerEvent", "OnClientEvent" },
	UnreliableRemoteEvent = { "OnServerEvent", "OnClientEvent" },
	BindableEvent = { "Event" },
}

local prepared = false
-- Gives instances the parts of the engine that modules commonly touch as they load.
local function prepare()
	if prepared then
		return
	end
	prepared = true
	for class, events in EVENTS do
		for _, event in events do
			roblox.implementProperty(class, event, silentEvent)
		end
	end
	local function method(class: string, name: string, implementation: (...any) -> ...any)
		roblox.implementMethod(class, name, implementation)
	end
	local function returns(class: string, values: { [string]: any })
		for name, value in values do
			method(class, name, function()
				return value
			end)
		end
	end
	returns("RunService", { IsServer = true, IsClient = false, IsStudio = true, IsRunning = true, IsEdit = false, IsRunMode = false })
	roblox.implementProperty("Players", "LocalPlayer", function()
		return nil
	end)
	method("Players", "GetPlayers", function()
		return {}
	end)
	for _, name in { "GetPropertyChangedSignal", "GetAttributeChangedSignal" } do
		method("Instance", name, silentEvent)
	end
	method("Instance", "WaitForChild", function(self, name)
		return self:FindFirstChild(name) or error(`{self:GetFullName()} has no child named {name}`, 2)
	end)
	method("Workspace", "GetServerTimeNow", function()
		return os.time()
	end)
	method("HttpService", "JSONEncode", function(_, value)
		return serde.encode("json", value)
	end)
	method("HttpService", "JSONDecode", function(_, text)
		return serde.decode("json", text)
	end)
	method("HttpService", "GenerateGUID", function(_, braces)
		local id = Util.newId()
		local guid = `{id:sub(1, 8)}-{id:sub(9, 12)}-{id:sub(13, 16)}-{id:sub(17, 20)}-{id:sub(21, 32)}`
		return if braces == false then guid else `\{{guid}}`
	end)
end

-- Repeatable for one seed, but not the same numbers that Roblox gives for it.
local Random = {}
function Random.new(seed: number?)
	local state = (seed or math.random(1, 2 ^ 30)) % 2147483647
	local random = {}
	function random:NextNumber(low: number?, high: number?): number
		state = (state * 48271 + 11) % 2147483647
		return (low or 0) + state / 2147483647 * ((high or 1) - (low or 0))
	end
	function random:NextInteger(low: number, high: number): number
		return low + math.floor(random:NextNumber() * (high - low + 1))
	end
	function random:Shuffle(list: { any })
		for index = #list, 2, -1 do
			local other = random:NextInteger(1, index)
			list[index], list[other] = list[other], list[index]
		end
	end
	function random:Clone()
		return Random.new(state)
	end
	return random
end

type World = { require: (module: any) -> any, environment: { [string]: any }, mock: (path: string, value: any) -> () }

-- A game whose modules have not run yet.
local function newWorld(place: any): World
	local loaded: { [any]: { value: any } } = {}
	local loading: { [any]: boolean } = {}
	local services: { [string]: any } = {}
	local environment: { [string]: any } = {}

	-- Real instances everywhere except GetService and dot access to a mocked service.
	local game = setmetatable({}, {
		__index = function(_, key: string): any
			if key == "GetService" or key == "FindService" then
				return function(_, name: string): any
					return services[name] or place:GetService(name)
				end
			elseif services[key] then
				return services[key]
			elseif key == "GameId" or key == "PlaceId" or key == "CreatorId" or key == "PlaceVersion" then
				return 0
			elseif key == "JobId" or key == "PrivateServerId" then
				return ""
			end
			local value = place[key]
			if type(value) == "function" then
				return function(_, ...)
					return value(place, ...)
				end
			end
			return value
		end,
	})

	local function requireModule(module: any): any
		assert((typeof(module) :: string) == "Instance" and module:IsA("ModuleScript"), "a unit test can only require a ModuleScript of the game")
		local done = loaded[module]
		if done then
			return done.value
		end
		assert(not loading[module], `{module:GetFullName()} requires itself`)
		loading[module] = true
		local scope = table.clone(environment)
		scope.script = module
		local value = luau.load(module.Source, { debugName = module:GetFullName(), environment = scope })()
		loading[module] = nil
		loaded[module] = { value = value }
		return value
	end

	for key, value in
		{
			game = game,
			workspace = place:GetService("Workspace"),
			require = requireModule,
			task = task,
			wait = task.wait,
			spawn = task.spawn,
			delay = task.delay,
			tick = os.time,
			time = os.clock,
			shared = {},
			_G = {},
			Random = Random,
			TweenInfo = { new = function(...)
				return { ... }
			end },
		} :: { [string]: any }
	do
		environment[key] = value
	end
	for _, name in
		{ "Axes", "BrickColor", "CFrame", "Color3", "ColorSequence", "ColorSequenceKeypoint", "Content", "Enum", "Faces", "Font", "Instance",
			"NumberRange", "NumberSequence", "NumberSequenceKeypoint", "PhysicalProperties", "Ray", "Rect", "Region3", "UDim", "UDim2", "Vector2", "Vector3" }
	do
		environment[name] = roblox[name]
	end

	return {
		require = requireModule,
		environment = environment,
		mock = function(path: string, value: any)
			if not path:find(".", 1, true) then
				services[path] = value
				return
			end
			local node: any = place
			for name in path:gsub("^game%.", ""):gmatch("[^.]+") do
				node = node:FindFirstChild(name)
				assert(node, `t.mock: {path} does not exist`)
			end
			loaded[node] = { value = value }
		end,
	}
end

local function readable(problem: any): string
	-- Shows positions as "ReplicatedStorage.Shop:12", without the stack.
	return (Util.message(problem):gsub('%[string "([^"]+)"%]', "%1"))
end

local function evaluate(world: World, name: string, source: string): any
	return luau.load(source, { debugName = name, environment = world.environment })()
end

-- Runs every test of the suites and returns how many passed and failed.
function Unit.run(config: Config.Config, worktree: string, suites: { Suite }): (number, number)
	prepare()
	local places: { [string]: any } = {}
	local passed, failed = 0, 0
	for _, suite in suites do
		local place = places[suite.place.name]
		if not place then
			place = roblox.deserializePlace(Rojo.build(worktree, suite.place, Machine.project(config.name)))
			places[suite.place.name] = place
		end
		local file = suite.name .. ".unit.luau"
		local function fail(name: string, problem: any)
			failed += 1
			print(`FAIL {suite.name}: {name}\n  {readable(problem)}`)
		end
		local ok, tests: any = pcall(evaluate, newWorld(place), file, suite.source)
		if not ok or type(tests) ~= "table" or next(tests) == nil then
			fail("the file", if ok then "it must return a table of test functions by name" else tests)
			continue
		end
		local names: { string } = {}
		for name in tests do
			table.insert(names, name)
		end
		table.sort(names)
		for _, name in names do
			-- Every test gets modules that have not run yet, so tests cannot affect each other.
			local succeeded, problem = pcall(function()
				local world = newWorld(place)
				local t = evaluate(world, "helpers", Embedded.helpers)
				t.mock = world.mock
				evaluate(world, file, suite.source)[name](t)
			end)
			if succeeded then
				passed += 1
			else
				fail(name, problem)
			end
		end
	end
	return passed, failed
end

return Unit
