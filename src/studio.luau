--!strict
-- Client for the MCP server built into Roblox Studio. Studio's own launcher runs
-- it as a child process that speaks JSON-RPC, one message per line.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")
local Util = require("./util")

local Studio = {}

export type DataModel = "Edit" | "Client" | "Server"
export type Client = { child: process.ChildProcess, buffer: string, nextId: number }
type Content = { type: string, text: string?, data: string?, mimeType: string? }

local ENABLE = "In Studio open Assistant > ... > Manage MCP Servers and turn on 'Enable Studio as MCP server', then try again."

function Studio.disconnect(client: Client)
	pcall(function()
		client.child:kill()
	end)
end

local function receive(client: Client, id: number): any
	while true do
		local stop = client.buffer:find("\n", 1, true)
		if stop then
			local line = client.buffer:sub(1, stop - 1)
			client.buffer = client.buffer:sub(stop + 1)
			local ok, message = pcall(serde.decode, "json" :: "json", line)
			if ok and type(message) == "table" and message.id == id then
				return message
			end
		else
			local chunk = client.child.stdout:read()
			if not chunk then
				error("Studio's MCP server closed the connection. " .. ENABLE, 0)
			end
			client.buffer ..= chunk
		end
	end
end

local function request(client: Client, method: string, params: any, seconds: number): any
	local id = client.nextId
	client.nextId += 1
	client.child.stdin:write(serde.encode("json", { jsonrpc = "2.0", id = id, method = method, params = params }) .. "\n")
	-- A window that crashes or closes never answers, and a read cannot be cancelled,
	-- so whichever comes first, the answer or the time limit, wakes this thread.
	local thread = coroutine.running()
	local ok, message: any = nil, nil
	local waiting = false
	task.spawn(function()
		ok, message = pcall(receive, client, id)
		if waiting then
			waiting = false
			task.spawn(thread)
		end
	end)
	if ok == nil then
		waiting = true
		local limit = task.delay(seconds, function()
			if waiting then
				waiting = false
				task.spawn(thread)
			end
		end)
		coroutine.yield()
		pcall(task.cancel, limit)
	end
	if ok == nil then
		Studio.disconnect(client)
		error(`Studio did not answer {params.name or method} within {seconds} seconds`, 0)
	elseif not ok then
		error(message, 0)
	end
	if message.error then
		error(`Studio MCP {method} failed: {message.error.message}`, 0)
	end
	return message.result
end

function Studio.connect(): Client
	local launcher = Util.join(process.env.LOCALAPPDATA or "", "Roblox", "mcp.bat")
	if not fs.isFile(launcher) then
		error("Studio's MCP server is not set up. " .. ENABLE, 0)
	end
	local client: Client = { child = process.create("cmd.exe", { "/d", "/c", launcher }), buffer = "", nextId = 1 }
	request(client, "initialize", {
		protocolVersion = "2025-06-18",
		capabilities = { roots = { listChanged = false } },
		clientInfo = { name = "devflow", version = "1" },
	}, 30)
	client.child.stdin:write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
	return client
end

function Studio.call(client: Client, tool: string, arguments: { [string]: any }): { Content }
	-- An empty Luau table encodes as a JSON array, which the server rejects.
	local params: any = { name = tool }
	if next(arguments) ~= nil then
		params.arguments = arguments
	end
	local result = request(client, "tools/call", params, (arguments.timeout or 120) + 30)
	if result.isError then
		error(`{tool}: {if result.content[1] then result.content[1].text else "failed"}`, 0)
	end
	return result.content
end

function Studio.text(content: { Content }): string
	local parts = {}
	for _, item in content do
		if item.text then
			table.insert(parts, item.text)
		end
	end
	return table.concat(parts, "\n")
end

-- The id of the Studio window that has a local place file open, or nil.
function Studio.find(client: Client, fileName: string): string?
	local listed = serde.decode("json", Studio.text(Studio.call(client, "list_roblox_studios", {})))
	for _, studio in listed.studios do
		if studio.file == fileName then
			return studio.id
		end
	end
	return nil
end

function Studio.await(client: Client, fileName: string, seconds: number, alive: () -> boolean): string
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		local id = Studio.find(client, fileName)
		if id then
			return id
		end
		if not alive() then
			error("Studio closed while it was opening the place", 0)
		end
		task.wait(0.5)
	end
	error(`Studio opened, but its MCP server does not list the window. {ENABLE}`, 0)
end

-- Runs Luau in a window and returns the table that the code returns.
function Studio.run(client: Client, studio: string, model: DataModel, code: string, timeout: number?): any
	local wrapped = "local __ok, __value = pcall(function()\n" .. code
		.. "\nend)\nreturn game:GetService('HttpService'):JSONEncode({ ok = __ok, value = if __ok then __value else tostring(__value) })"
	local text = Studio.text(Studio.call(client, "execute_luau", {
		studio_id = studio,
		datamodel_type = model,
		code = wrapped,
		timeout = timeout or 60,
	}))
	local ok, reply = pcall(serde.decode, "json" :: "json", text)
	if ok and type(reply) == "string" then
		ok, reply = pcall(serde.decode, "json" :: "json", reply)
	end
	if not ok or type(reply) ~= "table" or reply.ok == nil then
		error(`Unexpected reply from Studio: {text:sub(1, 400)}`, 0)
	elseif not reply.ok then
		error(tostring(reply.value), 0)
	end
	return reply.value
end

return Studio
