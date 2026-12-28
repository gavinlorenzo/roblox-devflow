-- Remote URL matching, project paths, text helpers and the staging guard.
local luau = require("@lune/luau")
local Config = require("../src/config")
local Rojo = require("../src/rojo")
local Staging = require("../src/staging")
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

for _, text in { "plain", "]]", "a]=]b", "ends with ]", "ends with ]=", "\nleading newline", "" } do
	assert(luau.load("return " .. Util.longString(text))() == text, "long string changed: " .. text)
end
for text, encoded in { [""] = "", f = "Zg==", fo = "Zm8=", foo = "Zm9v", ["foobar\0\255"] = "Zm9vYmFyAP8=" } do
	assert(buffer.tostring(Util.fromBase64(encoded)) == text, "base64 decoded wrongly: " .. encoded)
end
assert(Util.relative("C:\\game\\Lobby", "C:\\game\\Assets\\Shop.rbxm") == "..\\Assets\\Shop.rbxm")
assert(Util.relative("C:\\game", "C:\\game\\Shop.rbxm") == "Shop.rbxm")

local game = { places = { { name = "Lobby", assetSource = 1 }, { name = "Arena", assetSource = 2 } }, staging = { Lobby = 9 } } :: any
assert(Staging.targets(game, { "Lobby" })[1].id == 9)
assert(not pcall(Staging.targets, game, { "Arena" }), "staged a place that has no staging id")
game.staging.Lobby = 2
assert(not pcall(Staging.targets, game, { "Lobby" }), "staging accepted another place's live id")
print("Config: remote URLs, paths, text helpers and the staging guard pass")
