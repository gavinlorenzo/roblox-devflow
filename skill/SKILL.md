---
name: roblox-devflow
description: Build, playtest and test a Roblox game from git with devflow, on Windows with a Rojo project. Use when you set up devflow, change or debug a Roblox game's code, playtest a branch in Roblox Studio, write or run in-game tests, build models or maps in Studio that must end up in git, take before-and-after pictures, or publish to a staging game.
---

# devflow

devflow opens a git worktree of a Roblox game in its own Roblox Studio window. The window is a throwaway local copy: devflow never saves it, and it never publishes to the live game. Each worktree and place gets its own window, so several agents can work at the same time.

Change code in the worktree's files, never in Studio. Build models in Studio, then bring them into git with `devflow capture`.

If `devflow` is not found, try `& "$env:USERPROFILE\.rokit\bin\devflow.exe"` in PowerShell. A terminal that was open during the install does not have the new PATH.

## Set up a project

Do these steps yourself. Ask the user only for the steps marked **User**.

1. Install Rokit if `rokit --version` fails. In PowerShell: `Invoke-RestMethod https://raw.githubusercontent.com/rojo-rbx/rokit/main/scripts/install.ps1 | Invoke-Expression`
2. Run `rokit trust gavinlorenzo/roblox-devflow`, then `rokit add --global gavinlorenzo/roblox-devflow devflow`.
3. If the project does not pin Rojo, run `rokit init` when it has no `rokit.toml`, then `rokit add rojo-rbx/rojo`.
4. If the repository has no `devflow.json`, run `devflow init` and read the file it writes.
5. **User:** turn on Studio's MCP server. In Studio, open Assistant, click … > Manage MCP Servers, and turn on "Enable Studio as MCP server". Under Quick connect, turn on their AI client, then restart that client.
6. Run `devflow setup`. Fix every "Needs attention (agent)" item and run it again. It also connects the user's agent tools to huddle. **User**, only for Codex: run `/hooks` and trust the huddle hooks.
7. Make a branch, run `devflow play`, and look at the screenshot.
8. Commit `devflow.json`.

Ask the user whether their map or art is only in the published place and not in git. If it is, windows need a copy of that place:

1. Set `assetSource` for that place in `devflow.json` to the published place's ID.
2. **User:** create an Open Cloud key, as described in https://github.com/gavinlorenzo/roblox-devflow#open-cloud-key. Then run `devflow key set`, which opens a window where the user pastes the key. Never ask for the key in chat.
3. Run `devflow setup` again.

DataStores do not work in a window until the place has a `previewPlace` and `preview.universe`. Use a separate test game that the user owns. Never use the live game's IDs, because Studio writes to that game's real player data.

## Change code

1. Edit files in the worktree.
2. Run `devflow play`. It sends the edits to Studio, checks that Studio has exactly this worktree's scripts, presses Play for 10 seconds, and prints script errors, the log file and a screenshot. Exit code 1 means there were errors.
3. Read the errors, look at the screenshot, fix, and run it again.

Add `--places A,B` to choose places and `--seconds N` to play for longer.

To explore the running game yourself, run `devflow play --keep`. It prints a `studio_id`. Pass that ID to the Roblox Studio MCP tools, such as `screen_capture` and `user_mouse_input`.

`devflow buttons` lists the buttons on screen, and `devflow click Shop` clicks one by its name, text or path.

To read or change what the game's own modules hold, use `devflow run server "return require(game.ReplicatedStorage.Shared.Shop).Stock"` (or `client`). It runs the code, or a `.luau` file, as a game script and prints what it returns. Do not use `execute_luau` for this: it loads a second copy of every module, so it reads the wrong state and can start a second save loader. Other Studio windows may be the user's own work, so leave them alone. The next `devflow play` stops the old playtest first.

## Write tests

Write a test for every behavior you add or fix. Put it in `tests/devflow/<name>.test.luau`. `devflow test` runs each file in its own playtest with a new save, and `devflow test <name>` runs one. A test fails when a step fails or when the game logs a script error.

```luau
return {
	place = "Lobby", -- the default is the first place in devflow.json
	steps = {
		{ name = "start with no coins", server = function(t)
			t.equal(t.player.leaderstats.Coins.Value, 0)
		end },
		{ click = "OpenShop" },
		{ name = "the shop opens", client = function(t)
			t.eventually(function() return t.player.PlayerGui.Shop.Window.Visible end, 5)
		end },
		{ shot = "shop" },
	},
}
```

Each step has exactly one action:

- `server` or `client`: a function that runs on that side of the game
- `press = "E"`, `hold = "W"` with `seconds`, or `type = "text"`: keyboard input
- `click = "Buy"`: click a button by its name, its text or its full path. It waits up to 15 seconds for the button to be on screen, still and not covered. If several buttons match, the error lists their paths
- `moveTo = { x, y, z }` or a path: walk there
- `wait = 2`: wait that many seconds
- `shot = "name"`: save a screenshot

`t` has `player`, `expect(condition, message)`, `equal(actual, expected, message)`, `eventually(check, seconds, message)`, `find("ReplicatedStorage.Path", seconds)`, and `save(name, value)` and `load(name)` to carry a value to a later step.

Each function runs on its own in Studio, so it cannot use local variables that another step changed. Code outside the functions runs before Studio starts, so it cannot use `game`. Wait with `t.eventually` instead of a fixed `wait` when you can. If the game logs an error that is expected, list a pattern for it in `allowErrors = { "pattern" }`.

To use the same check in several tests, add it to `t` in `tests/devflow/helpers.luau`, which returns `function(t) function t.shopIsOpen() ... end end`.

Each test starts its own playtest, which takes about 5 seconds. Mark a test `shared = true` when it works whatever another test did before it, and devflow runs all shared tests of a place in one playtest. Tests of different places run at the same time.

Steps run as ordinary game scripts, so `require` returns the modules that the running game uses.

### Jump to a situation

Do not play through the game to reach the thing you want to test. Put the way to get there in `tests/devflow/setups.luau`, as named lists of steps:

```luau
return {
	coins = {
		{ server = function(t, amount)
			require(game.ServerStorage.PlayerData).Get(t.player).Coins = amount
		end },
	},
}
```

A test uses it with `setup = { "coins=5000" }`, and it runs before the steps. You can use the same setup by hand: `devflow play --keep --setup coins=5000`. Setups run in the order you list them, and the text after `=` is passed to each function. Read the existing setups before you write a new one.

### Test with several players

Set `players = 2` in a test. Every player gets a real client. Steps act as player 1 unless they have `player = 2`, and `t.players` holds all of them on the server. Use `"player2:coins=5000"` to apply a setup to another player.

`devflow play --keep --players 2` opens the same thing by hand and prints an ID for the server and for each player. Pass one to `run`, `click` or `buttons` with `--studio-id`.

### Test logic without Studio

Put rules, prices, rewards and other pure logic in `tests/devflow/<name>.unit.luau`. These run in about a second with `devflow test --unit`, so use them for the many cases, and use playtests for what needs the running game.

```luau
-- place: Lobby
return {
	["a crate never costs less than the floor"] = function(t)
		local Shop = require(game.ReplicatedStorage.Shared.Shop)
		t.expect(Shop.PriceOf("Bronze") >= Shop.MIN_PRICE)
	end,
}
```

The first comment chooses the place. `require` runs the project's real modules, and every test gets modules that have not run yet. There are no players, events, physics or data stores. When a module needs one, replace it before you require the module: `t.mock("DataStoreService", {...})` for a service, or `t.mock("ReplicatedStorage.Shared.Network", {...})` for a module.

## Build models and maps

1. Run `devflow open`. It prints the `studio_id`.
2. Build in the Edit datamodel with the Studio MCP tools, such as `execute_luau`, `generate_mesh` or `insert_asset`. Put each thing you build in one Model with its own name.
3. Look at it with `screen_capture`. For fixed views, add `cameras` to `devflow.json` and run `devflow shots before` and `devflow shots after`.
4. Run `devflow capture Workspace.Shop Assets/Shop.rbxm`. If your Rojo project does not include the file yet, devflow prints the line to add to the project file. Add it and run the same command again.
5. Run `devflow play` to see it in the game, then commit the file.

devflow refuses to close or reopen a window that has new objects you have not captured. It does not notice when you only move or change existing objects, so capture those before you continue. Use `--discard` only for work that nobody needs.

## Check your work with someone else's branch

When another developer or agent works on something that touches yours, run `devflow play --with their-branch`, or `devflow test --with their-branch`. devflow combines your worktree, including uncommitted changes, with their branch and the latest main in a separate folder, and opens that. Nobody's files or branches change. They must push first, unless their worktree is on this computer. Separate several branches with commas. Add the same `--with` to `run`, `click`, `buttons` and `close` to use that window.

If the branches conflict, devflow lists the files. Agree with the other agent who merges.

When another agent is online in the same game, huddle tells you who it is and how to message it. Use huddle only then. Before you edit a model or map file while others are online, run `huddle claim "<file>"`, because git cannot merge those files.

## Publish to staging

`devflow stage` publishes this commit to the places under `staging` in `devflow.json`. It requires a clean worktree, a pushed commit, and a full `devflow test` that passed on that commit. Try `devflow stage --dry-run` first, and publish only when the user asks for it. devflow has no command for the live game.

## Finish

Decide whether the user will want to try your work in Studio.

- **They will**, because you changed something they can see or play, or they asked to test it: run `devflow open --for-user --places Lobby` as your last devflow command, for the places they need. It leaves the window open with your latest code. Tell the user which window it is and what to try. Do not make them ask you to reopen Studio.
- **They will not**, or the work is finished and accepted: run `devflow close`. Also run it before you remove a worktree. Each window uses several GB of memory.

Run `devflow windows` before you finish, and close any others that you opened and nobody needs. Leave the windows of other agents and the user alone.

devflow closes forgotten windows itself: those that no devflow command has used for three hours, and those whose worktree is gone. A window left with `--for-user` stays open until you use or close it. Windows with new objects you have not captured also stay open, but devflow cannot see edits to existing objects, so capture those first.

If the project keeps its own release or preview instructions, follow those where they differ.

## When something goes wrong

- Run `devflow check`. It reports old checkouts and broken parts. Exit code 2 means the checkout is behind `origin/main`.
- "Studio's MCP server closed the connection": the user needs to do setup step 5.
- "Roblox Studio is out of date": ask the user to save and close their Studio windows, then try again.
- "Studio differs from this worktree": something changed the scripts while devflow was checking them. Run the command again.
- A window will not open: read `studio.log` in `%LOCALAPPDATA%\devflow\projects\<name>\windows`.
