--!strict
-- `devflow init`: writes a devflow.json for a repository that has none.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Config = require("./config")
local Git = require("./git")
local Util = require("./util")

local Init = {}

local SKIP = { "node_modules", "packages", "serverpackages", "devpackages", "dist", "build" }

-- Place projects (a tree rooted at DataModel) up to three folders deep.
local function findPlaces(root: string): { Config.Place }
	local places: { Config.Place } = {}
	local names = {}
	local function visit(relative: string, depth: number)
		local directory = if relative == "" then root else Util.join(root, relative)
		local entries = fs.readDir(directory)
		table.sort(entries)
		for _, entry in entries do
			local path = if relative == "" then entry else relative .. "/" .. entry
			if fs.isDir(Util.join(root, path)) then
				if depth < 3 and entry:sub(1, 1) ~= "." and not table.find(SKIP, entry:lower()) then
					visit(path, depth + 1)
				end
			elseif entry:match("%.project%.json$") then
				local ok, project = pcall(Util.readJson, Util.join(root, path))
				if ok and type(project.tree) == "table" and project.tree["$className"] == "DataModel" then
					local folder = relative:match("([^/]+)$")
					local base = if entry == "default.project.json" then folder or project.name else entry:gsub("%.project%.json$", "")
					local name = tostring(base or "Place"):gsub("[^%w%-_]", "-")
					local unique, count = name, 2
					while names[unique:lower()] do
						unique = `{name}-{count}`
						count += 1
					end
					names[unique:lower()] = true
					table.insert(places, { name = unique, project = path })
				end
			end
		end
	end
	visit("", 0)
	return places
end

function Init.run()
	local root = Git.toplevel(process.cwd)
	if not root then
		error("Run devflow init inside a git repository", 0)
	end
	local file = Util.join(root, Config.FILE)
	if fs.isFile(file) then
		error(`{file} already exists`, 0)
	end
	local origin = Git.origin(root)
	if not origin then
		error("This repository has no 'origin' remote. devflow compares your branches with origin, so push the repository to GitHub or another host first", 0)
	end
	local places = findPlaces(root)
	if #places == 0 then
		error("No Rojo place project found: devflow needs a *.project.json whose tree has \"$className\": \"DataModel\". `rojo init` makes one", 0)
	end
	local _, head = Git.try(root, { "symbolic-ref", "--short", "refs/remotes/origin/HEAD" })
	local _, current = Git.try(root, { "branch", "--show-current" })
	local mainBranch = head:match("^origin/(.+)$")
	if not mainBranch then
		mainBranch = if Git.try(root, { "rev-parse", "--verify", "--quiet", "refs/remotes/origin/main" }) or current == "" then "main" else current
	end
	local config: { [string]: any } = {
		name = ((root:match("([^\\]+)$") or "game"):gsub("[^%w%-_]", "-")),
		-- An https remote can carry a token; never write one into a committed file.
		repository = { origins = { (origin:gsub("^(%a+://)[^/@]+@", "%1")) }, mainBranch = mainBranch },
		places = places,
	}
	if fs.isFile(Util.join(root, "wally.toml")) then
		config.dependencies = { manifests = { "wally.toml", "wally.lock" }, setup = { "wally", "install" } }
		for _, place in places do
			if fs.readFile(Util.join(root, place.project)):find('"Packages"', 1, true) then
				config.preview = { requiredPaths = { "Packages" } }
			end
		end
	end
	fs.writeFile(file, serde.encode("json", config, true) .. "\n")
	print(`Wrote {file}`)
	for _, place in places do
		print(`  {place.name}: {place.project}`)
	end
	print("Previews of these places start from what Rojo builds. If your map or art is only in the published place,")
	print("set that place's ID as assetSource (see the README). Next: devflow setup")
end

return Init
