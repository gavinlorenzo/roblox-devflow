-- Remote URL matching, relocated Rojo projects and the Rojo plugin patch.
local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local Config = require("../src/config")
local Rojo = require("../src/rojo")
local Util = require("../src/util")

local config = { repository = { origins = { "git@github.com:Me/Game.git" } } } :: any
for _, url in { "https://github.com/me/game", "https://github.com/me/game.git", "ssh://git@github.com/me/game.git", "https://token@github.com/me/game/" } do
	assert(Config.acceptsOrigin(config, url), "rejected the same repository: " .. url)
end
for _, url in { "https://github.com/other/game", "https://example.com/me/game", "https://github.com/me/game2" } do
	assert(not Config.acceptsOrigin(config, url), "accepted another repository: " .. url)
end
assert(not Config.acceptsOrigin(config, nil), "accepted a missing origin")

local tree = { A = { ["$path"] = "src" }, B = { ["$path"] = { optional = "maybe" } } }
Rojo.absolutize(tree, "C:\\game")
assert(tree.A["$path"] == "C:\\game\\src")
assert((tree.B["$path"] :: any).optional == "C:\\game\\maybe", "optional $path stayed relative")
assert(#Rojo.fileRoots(tree) == 2, "optional $path is not watched")

assert(Util.message("broken\nstack traceback:\n\tline") == "broken")
print("Config: remote URLs, optional paths and error messages pass")

-- Pass folders holding Rojo.rbxm release files as Rojo-<version>.rbxm to check every supported plugin.
local plugins = process.args[1]
if plugins then
	local source = fs.readFile("src/plugin.luau")
	for _, version in Rojo.SUPPORTED do
		local root = roblox.deserializeModel(fs.readFile(`{plugins}/Rojo-{version}.rbxm`))[1] :: any
		local app = root:FindFirstChild("Plugin").App.Source :: string
		local count = 0
		for quote, anchor in source:gmatch("source = replace%(source, (['\"])(.-)%1,%s") do
			local text = anchor:gsub("\\n", "\n"):gsub("\\t", "\t")
			local start, stop = app:find(text, 1, true)
			assert(start and not app:find(text, stop + 1, true), `Rojo {version}: patch anchor missing or repeated: {text}`)
			count += 1
		end
		assert(count == 12, `checked {count} anchors, expected 12`)
		print(`Rojo {version}: {count} patch anchors found, plugin version {Util.trim(root.Version.Value)}`)
	end
end
