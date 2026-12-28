--!strict
-- Publishes a commit to the project's staging game. devflow has no command that
-- publishes to production: it refuses any place that devflow.json uses as a source.
local net = require("@lune/net")
local serde = require("@lune/serde")
local task = require("@lune/task")
local Config = require("./config")
local Git = require("./git")
local Machine = require("./machine")
local Testing = require("./testing")
local Util = require("./util")

local Staging = {}

export type Target = { place: Config.Place, id: number }

function Staging.targets(config: Config.Config, names: { string }): { Target }
	local targets = {}
	for _, name in names do
		local place = Config.place(config, name)
		local id = config.staging[place.name]
		if not id then
			error(`devflow.json has no staging place for {place.name}; add it under "staging"`, 0)
		end
		for _, other in config.places do
			if other.assetSource == id then
				error(`The staging place for {place.name} ({id}) is also {other.name}'s assetSource, which is the live game. devflow never publishes there`, 0)
			end
		end
		table.insert(targets, { place = place, id = id })
	end
	return targets
end

-- Why this worktree must not be published yet, or nil.
function Staging.problem(config: Config.Config, worktree: string, tests: number): string?
	local sha = Git.run(worktree, { "rev-parse", "HEAD" })
	if #Git.freshness(worktree, "HEAD").dirty > 0 then
		return "the worktree has uncommitted changes"
	end
	local _, remotes = Git.try(worktree, { "branch", "--remotes", "--contains", sha })
	if remotes == "" then
		return "this commit is not pushed yet"
	end
	if tests > 0 and not Testing.passed(config, sha) then
		return "devflow test has not passed on this commit"
	end
	return nil
end

local function request(method: "GET" | "PATCH", url: string, key: string, headers: { [string]: string }, body: string?): any
	headers["x-api-key"] = key
	for attempt = 1, 4 do
		local response = net.request({ url = url, method = method, headers = headers, body = body })
		if response.ok then
			return serde.decode("json", response.body)
		end
		if attempt == 4 or (response.statusCode ~= 429 and response.statusCode < 500 and response.statusCode ~= 409) then
			local hint = if response.statusCode == 401 or response.statusCode == 403
				then ". The key needs universe:publish for the staging game"
				elseif response.statusCode == 409 then ". The place may be open in Team Create"
				else ""
			error(`Roblox returned {response.statusCode}{hint}: {Util.trim(response.body:sub(1, 300))}`, 0)
		end
		task.wait(attempt * 3)
	end
	error("unreachable")
end

-- Publishes a place file and returns the new version number.
function Staging.publish(target: Target, contents: string): string
	local key = Machine.getKey()
	assert(key, "No Open Cloud key on this machine; run devflow key set")
	local boundary = "devflow" .. Util.newId()
	local body = table.concat({
		`--{boundary}`, 'Content-Disposition: form-data; name="request"', "",
		serde.encode("json", { assetId = target.id, assetType = "Place", published = true }),
		`--{boundary}`, 'Content-Disposition: form-data; name="fileContent"; filename="place.rbxl"',
		"Content-Type: application/octet-stream", "", contents, `--{boundary}--`, "",
	}, "\r\n")
	local operation = request("PATCH", `https://apis.roblox.com/assets/v1/assets/{target.id}`, key,
		{ ["Content-Type"] = `multipart/form-data; boundary={boundary}` }, body)
	local deadline = os.clock() + 120
	while not operation.done do
		assert(os.clock() < deadline, `Roblox is still processing {target.place.name}; check its version history`)
		task.wait(2)
		operation = request("GET", `https://apis.roblox.com/assets/v1/{operation.path}`, key, {})
	end
	if operation.error then
		error(`Roblox rejected {target.place.name}: {operation.error.message}`, 0)
	end
	return tostring(operation.response.revisionId)
end

return Staging
