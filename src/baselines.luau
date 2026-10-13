--!strict
-- Keeps the place copies previews start from equal to each place's asset source
-- (normally production), which supplies approved art, maps and Studio settings.
-- Code never comes from these files: a preview's Rojo sync replaces every mapped script.
local DateTime = require("@lune/datetime")
local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Config = require("./config")
local Machine = require("./machine")
local Util = require("./util")

local Baselines = {}

export type Status = { place: string, status: string, message: string }

function Baselines.directory(config: Config.Config): string
	local override = process.env.DEVFLOW_BASELINES
	local directory = if override and override ~= "" then override else Util.join(Machine.project(config.name), "baselines")
	Util.ensureDir(directory)
	return directory
end

function Baselines.file(config: Config.Config, place: string): string
	return Util.join(Baselines.directory(config), place .. ".rbxl")
end

local function published(placeId: number): number
	local response = net.request({ url = `https://economy.roblox.com/v2/assets/{placeId}/details`, method = "GET" })
	if not response.ok then
		error(`asset details returned {response.statusCode}`, 0)
	end
	return DateTime.fromIsoDate(serde.decode("json", response.body).Updated).unixTimestampMillis
end

local function stamp(millis: number): string
	return DateTime.fromUnixTimestamp(millis / 1000):formatUniversalTime("%Y-%m-%d %H:%M:%SZ")
end

local function download(placeId: number, file: string, key: string)
	local response = net.request({
		url = `https://apis.roblox.com/asset-delivery-api/v1/assetId/{placeId}`,
		method = "GET",
		headers = { ["x-api-key"] = key },
	})
	if not response.ok then
		local hint = if response.statusCode == 401 then " (check the key: devflow key set)"
			elseif response.statusCode == 403 then " (the key's owner needs edit access to this place, and the key needs legacy-asset:manage)"
			else ""
		error(`asset delivery returned {response.statusCode}{hint}: {Util.trim(response.body:sub(1, 300))}`, 0)
	end
	local location = serde.decode("json", response.body).location
	if type(location) ~= "string" then
		error("asset delivery returned no download location", 0)
	end
	local content = net.request({ url = location, method = "GET" })
	if not content.ok then
		error(`place download returned {content.statusCode}`, 0)
	end
	local body = content.body
	if body:sub(1, 8) ~= "<roblox!" and body:sub(1, 8) ~= "<roblox " then
		error("downloaded content is not a place file", 0)
	end
	-- Replace in one move so a preview never copies a half-written file.
	fs.writeFile(file .. ".download", body)
	if fs.isFile(file) then
		fs.copy(file, (file:gsub("%.rbxl$", ".previous.rbxl")), true)
	end
	fs.move(file .. ".download", file, true)
end

-- Reports each place's baseline and, with refresh, downloads any that are behind.
function Baselines.sync(config: Config.Config, refresh: boolean, only: { string }?): { Status }
	local directory = Baselines.directory(config)
	local manifestFile = Util.join(directory, "baselines.json")
	local manifest = if fs.isFile(manifestFile) then Util.readJson(manifestFile) else {}
	local key = if refresh then Machine.getKey() else nil
	local changed = false
	local results = {}
	for _, place in config.places do
		if only and not table.find(only, place.name) then
			continue
		end
		local name = place.name
		local source = place.assetSource
		if not source then
			table.insert(results, { place = name, status = "unmanaged", message = `Baseline {name}: no assetSource configured; copies are managed by hand` })
			continue
		end
		local file = Util.join(directory, name .. ".rbxl")
		local ok, latest = pcall(published, source)
		if not ok then
			table.insert(results, { place = name, status = "unknown", message = `Baseline {name}: publish time unavailable ({latest})` })
			continue
		end
		local entry = manifest[name]
		local current = entry ~= nil
			and entry.SourcePlaceId == source
			and entry.SourceUpdatedMillis >= latest
			and fs.isFile(file)
			and Util.sha256File(file) == entry.Sha256
		if current then
			table.insert(results, { place = name, status = "current", message = `Baseline {name}: matches place {source} published {stamp(latest)}` })
			continue
		end
		if not key then
			local fix = if refresh then "no Open Cloud key on this machine: run devflow key set" else "run devflow baselines --refresh"
			table.insert(results, { place = name, status = "stale", message = `Baseline {name}: STALE, place {source} published {stamp(latest)}; {fix}` })
			continue
		end
		local saved, problem = pcall(download, source, file, key :: string)
		if saved then
			manifest[name] = {
				SourcePlaceId = source,
				SourceUpdatedMillis = latest,
				Sha256 = Util.sha256File(file),
				DownloadedUtc = DateTime.now():toIsoDate(),
			}
			changed = true
			table.insert(results, { place = name, status = "refreshed", message = `Baseline {name}: refreshed from place {source} published {stamp(latest)}` })
		else
			table.insert(results, { place = name, status = "failed", message = `Baseline {name}: refresh failed: {problem}` })
		end
	end
	if changed then
		Util.writeJson(manifestFile, manifest)
	end
	return results
end

return Baselines
