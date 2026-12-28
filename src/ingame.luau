--!strict
-- Runs Luau inside a playtest as an ordinary game script. Code that Studio's MCP
-- server runs directly gets its own copy of every ModuleScript, so it cannot see
-- or change what the game's modules hold. A game script shares them.
local serde = require("@lune/serde")
local Studio = require("./studio")
local Util = require("./util")

local InGame = {}

-- A source file that returns a value. The code can use it by its local name.
export type Chunk = { name: string, file: string, source: string }

local LAUNCH = [[
local server = game:GetService("RunService"):IsServer()
local container = Instance.new(if server then "Script" else "LocalScript")
container.Name = "DevflowStep"
local call = Instance.new("BindableFunction")
call.Name = "Call"
call.Parent = container
container.Source = SOURCE
container.Parent = if server then game:GetService("ServerScriptService") else game:GetService("Players").LocalPlayer:WaitForChild("PlayerScripts")
local deadline = os.clock() + 10
while not container:GetAttribute("Ready") do
	if os.clock() > deadline then
		container:Destroy()
		error("the code did not start; look for a syntax error in the logs")
	end
	task.wait()
end
local reply = call:Invoke()
container:Destroy()
return reply
]]

-- Returns what the code returns, which must be something JSON can hold.
function InGame.run(client: Studio.Client, studio: string, model: "Server" | "Client", chunks: { Chunk }, code: string, seconds: number?): any
	local lines = { 'script:WaitForChild("Call").OnInvoke = function()', "local ok, value = pcall(function()" }
	local ranges: { { first: number, last: number, file: string } } = {}
	local count = #lines
	local function add(source: string, file: string?)
		local length = #source:split("\n")
		if file then
			table.insert(ranges, { first = count + 1, last = count + length, file = file })
		end
		table.insert(lines, source)
		count += length
	end
	for _, chunk in chunks do
		add(`local {chunk.name} = (function()`)
		add(chunk.source, chunk.file)
		add("end)()")
	end
	add(code, "code")
	add("end)")
	add('return game:GetService("HttpService"):JSONEncode({ ok = ok, value = if ok then value else tostring(value) })')
	add('end\nscript:SetAttribute("Ready", true)')

	local launch = LAUNCH:gsub("SOURCE", function()
		return Util.longString(table.concat(lines, "\n"))
	end)
	local reply: any = serde.decode("json", Studio.run(client, studio, model, launch, seconds or 60))
	if reply.ok then
		return reply.value
	end
	error((tostring(reply.value):gsub("[%w%._]*DevflowStep:(%d+)", function(line: string)
		local number = tonumber(line) :: number
		for _, range in ranges do
			if number >= range.first and number <= range.last then
				return `{range.file}:{number - range.first + 1}`
			end
		end
		return "devflow:" .. line
	end)), 0)
end

return InGame
