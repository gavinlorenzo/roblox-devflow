--!strict
-- One running playtest of a devflow window: a server and one or more players.
-- With one player they are all in the window itself. With more, Studio opens a
-- window for the server and one for each player, and each has its own MCP id.
local serde = require("@lune/serde")
local task = require("@lune/task")
local Studio = require("./studio")
local Util = require("./util")

local Session = {}

export type Session = { mcp: Studio.Client, window: string, server: string, clients: { string } }

local START_SECONDS = 90
local MAX_PLAYERS = 8
-- Set in the window before a playtest with several players, and copied into its windows.
local MARK = "DevflowPlaytest"

local function others(mcp: Studio.Client): { string }
	local ids = {}
	for _, studio in serde.decode("json", Studio.text(Studio.call(mcp, "list_roblox_studios", {}))).studios do
		-- Playtest windows have no place file.
		if not studio.file then
			table.insert(ids, studio.id)
		end
	end
	return ids
end

local function try(mcp: Studio.Client, studio: string, model: Studio.DataModel, code: string): any
	local ok, value = pcall(Studio.run, mcp, studio, model, code, 5)
	return if ok then value else nil
end

local function startAlone(mcp: Studio.Client, window: string): Session
	Studio.call(mcp, "start_stop_play", { studio_id = window, is_start = true })
	local deadline = os.clock() + START_SECONDS
	while
		not (
			try(mcp, window, "Server", 'return #game:GetService("Players"):GetPlayers() > 0')
			and try(mcp, window, "Client", 'return game:IsLoaded() and game:GetService("Players").LocalPlayer ~= nil')
		)
	do
		assert(os.clock() < deadline, `the player did not join within {START_SECONDS} seconds of pressing Play`)
		task.wait(0.5)
	end
	return { mcp = mcp, window = window, server = window, clients = { window } }
end

local function startTogether(mcp: Studio.Client, window: string, players: number): Session
	local mark = Util.newId()
	Studio.run(mcp, window, "Edit", `workspace:SetAttribute("{MARK}", "{mark}")\
		workspace:SetAttribute("{MARK}Problem", nil)\
		task.spawn(function()\
			local ok, problem = pcall(function() return game:GetService("StudioTestService"):ExecuteMultiplayerTestAsync({players}, "devflow") end)\
			workspace:SetAttribute("{MARK}", nil)\
			if not ok then workspace:SetAttribute("{MARK}Problem", tostring(problem)) end\
		end)\
		return true`)
	local server: string? = nil
	local clients: { [string]: string } = {}
	local count = 0
	local known: { [string]: boolean } = {}
	local deadline = os.clock() + START_SECONDS
	while not server or count < players do
		for _, id in others(mcp) do
			if known[id] then
				continue
			end
			if try(mcp, id, "Server", `return workspace:GetAttribute("{MARK}") == "{mark}" and #game:GetService("Players"):GetPlayers() == {players}`) then
				server = id
				known[id] = true
			else
				local name = try(mcp, id, "Client", `return game:IsLoaded() and workspace:GetAttribute("{MARK}") == "{mark}" and game:GetService("Players").LocalPlayer.Name`)
				if name then
					clients[name] = id
					known[id] = true
					count += 1
				end
			end
		end
		local problem = Studio.run(mcp, window, "Edit", `return workspace:GetAttribute("{MARK}Problem") or false`)
		assert(not problem, `Studio could not start {players} players: {problem}`)
		assert(os.clock() < deadline, `only {count} of {players} players joined within {START_SECONDS} seconds`)
		task.wait(0.5)
	end
	-- Studio names them Player1, Player2 and so on.
	local ordered = {}
	for index = 1, players do
		table.insert(ordered, clients[`Player{index}`] or error(`Studio did not name a player Player{index}`, 0))
	end
	return { mcp = mcp, window = window, server = server :: string, clients = ordered }
end

-- Presses Play and waits until every player is in the game.
function Session.start(mcp: Studio.Client, window: string, players: number): Session
	assert(players >= 1 and players <= MAX_PLAYERS and players % 1 == 0, `players must be a whole number from 1 to {MAX_PLAYERS}`)
	return if players == 1 then startAlone(mcp, window) else startTogether(mcp, window, players)
end

-- Stops whatever playtest the window is running, whoever started it.
function Session.stop(mcp: Studio.Client, window: string)
	local mark = try(mcp, window, "Edit", `return workspace:GetAttribute("{MARK}") or false`)
	if mark then
		for _, id in others(mcp) do
			-- The player windows close with the server, and Studio never answers for a closing window.
			if try(mcp, id, "Server", `local ours = workspace:GetAttribute("{MARK}") == "{mark}" if ours then game:GetService("StudioTestService"):EndTest("done") end return ours`) then
				break
			end
		end
		local deadline = os.clock() + 15
		while try(mcp, window, "Edit", `return workspace:GetAttribute("{MARK}") or false`) and os.clock() < deadline do
			task.wait(0.2)
		end
	end
	if not Studio.text(Studio.call(mcp, "get_studio_state", { studio_id = window })):find("Mode: Edit", 1, true) then
		Studio.call(mcp, "start_stop_play", { studio_id = window, is_start = false })
	end
end

return Session
