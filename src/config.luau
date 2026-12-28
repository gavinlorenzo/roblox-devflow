--!strict
-- Loads devflow.json from the nearest enclosing checkout and fills defaults.
local fs = require("@lune/fs")
local process = require("@lune/process")
local Util = require("./util")

export type Place = {
	name: string,
	project: string, -- Rojo project file, relative to the checkout root
	servePort: number?, -- port the mirror serves this place on
	assetSource: number?, -- place whose published art and settings windows start from
	previewPlace: number?, -- place id that windows use
}

export type Config = {
	name: string,
	root: string, -- checkout containing devflow.json
	repository: {
		origins: { string },
		mainBranch: string,
		mirrorBranches: { string },
		serveBranch: string?, -- mirror whose checkout the servePort Rojo servers serve
		localSectionFile: string?,
	},
	places: { Place },
	preview: {
		universe: number?,
		gameSessionAttribute: string?,
		requiredPaths: { string },
		requiredContent: { { file: string, contains: string } },
	},
	tests: string, -- folder of *.test.luau files
	cameras: { { name: string, place: string?, position: { number }, lookAt: { number } } },
	limits: { parts: number? },
	staging: { [string]: number }, -- place name to the staging place that devflow may publish to
	dependencies: { manifests: { string }, setup: { string }? },
}

local Config = {}

Config.FILE = "devflow.json"

-- "host/owner/repo" for any spelling of a remote URL (SSH, HTTPS, with or without .git).
local function repositoryKey(url: string): string
	local key = url:lower():gsub("^%a[%w+.-]*://", ""):gsub("^[^/@]+@", ""):gsub("%.git/?$", ""):gsub("/$", "")
	return (key:gsub("^([^/:]+):", "%1/"))
end

local function fail(message: string): never
	error(`{Config.FILE}: {message}`, 0)
end

function Config.find(start: string?): string?
	local directory = Util.full(start or process.cwd)
	while true do
		if fs.isFile(Util.join(directory, Config.FILE)) then
			return directory
		end
		local parent = directory:match("^(.*)\\[^\\]+$")
		if not parent then
			return nil
		end
		directory = parent
	end
end

-- `fallback` is a machine copy of the config, used only when the checkout has none
-- (a mirror still on a commit from before the project adopted devflow).
function Config.load(start: string?, fallback: string?): Config
	local root = Config.find(start)
	local file = root and Util.join(root, Config.FILE)
	if not root and fallback and fs.isFile(fallback) then
		local result = process.exec("git", { "rev-parse", "--show-toplevel" }, { cwd = start or process.cwd })
		if result.ok then
			root = Util.full(Util.trim(result.stdout))
			file = fallback
		end
	end
	if not root or not file then
		error(`No {Config.FILE} found in {start or process.cwd} or its parents; run devflow from a project checkout, or run devflow init to create the file`, 0)
	end
	local raw = Util.readJson(file)
	if type(raw.name) ~= "string" or not raw.name:match("^[%w%-_]+$") then
		fail("name must be letters, digits, '-' or '_'")
	end
	local repository = raw.repository or {}
	if type(repository.origins) ~= "table" or #repository.origins == 0 then
		fail("repository.origins must list the remote URLs this project accepts")
	end
	local places = {}
	for index, place in raw.places or {} do
		if type(place.name) ~= "string" or type(place.project) ~= "string" then
			fail(`places[{index}] needs a name and a Rojo project path`)
		end
		if not place.name:match("^[%w%-_]+$") then
			fail(`places[{index}].name must be letters, digits, '-' or '_'`)
		end
		if not fs.isFile(Util.join(root, place.project)) then
			fail(`places[{index}].project {place.project} does not exist`)
		end
		table.insert(places, place)
	end
	if #places == 0 then
		fail("places must list at least one place")
	end
	local mirrorBranches = repository.mirrorBranches or {}
	if repository.serveBranch and not table.find(mirrorBranches, repository.serveBranch) then
		fail("repository.serveBranch must be one of mirrorBranches")
	end
	for index, camera in raw.cameras or {} do
		if type(camera.name) ~= "string" or not camera.name:match("^[%w%-_]+$") or type(camera.position) ~= "table" or type(camera.lookAt) ~= "table" then
			fail(`cameras[{index}] needs a name, a position and a lookAt`)
		end
	end
	local preview = raw.preview or {}
	local dependencies = raw.dependencies or {}
	return {
		name = raw.name,
		root = root,
		repository = {
			origins = repository.origins,
			mainBranch = repository.mainBranch or "main",
			mirrorBranches = mirrorBranches,
			serveBranch = repository.serveBranch or mirrorBranches[#mirrorBranches],
			localSectionFile = if repository.localSectionFile == false then nil else repository.localSectionFile or "AGENTS.md",
		},
		places = places,
		preview = {
			universe = preview.universe,
			gameSessionAttribute = preview.gameSessionAttribute,
			requiredPaths = preview.requiredPaths or {},
			requiredContent = preview.requiredContent or {},
		},
		tests = raw.tests or "tests/devflow",
		cameras = raw.cameras or {},
		limits = raw.limits or {},
		staging = raw.staging or {},
		dependencies = { manifests = dependencies.manifests or {}, setup = dependencies.setup },
	}
end

function Config.place(config: Config, name: string): Place
	for _, place in config.places do
		if place.name:lower() == name:lower() then
			return place
		end
	end
	local names = {}
	for _, place in config.places do
		table.insert(names, place.name)
	end
	error(`Unknown place '{name}'; this project has {table.concat(names, ", ")}`, 0)
end

-- Whether a checkout's origin is one of the repositories devflow.json accepts.
function Config.acceptsOrigin(config: Config, origin: string?): boolean
	if not origin then
		return false
	end
	for _, accepted in config.repository.origins do
		if repositoryKey(accepted) == repositoryKey(origin) then
			return true
		end
	end
	return false
end

-- Remote-tracking ref for the integrated branch.
function Config.mainRef(config: Config): string
	return "origin/" .. config.repository.mainBranch
end

return Config
