# roblox-devflow

devflow lets coding agents build, playtest and test a Roblox game from git. It opens each git worktree in its own Roblox Studio window, and Studio's built-in MCP server does the rest.

```
devflow play       # run this branch, and report script errors with a screenshot
devflow test       # run in-game tests that click, type, walk and check the result
devflow capture    # save something built in Studio into the branch
devflow stage      # publish a tested commit to a staging game
```

- An edit reaches an open Studio window in about 2 seconds. devflow checks every script in Studio against the worktree before each playtest.
- Each worktree has its own windows and test saves, so several agents can work at the same time.
- The windows are throwaway local copies. devflow never saves them, and it has no command that publishes to your live game.

You need Windows, Git, Roblox Studio and a [Rojo](https://rojo.space) 7 project in a repository with an `origin` remote.

## Install

### With a coding agent

Paste this into Claude Code, Codex or another agent that can run commands, from your game's folder:

```
Set up devflow for this game. Read https://raw.githubusercontent.com/gavinlorenzo/roblox-devflow/main/skill/SKILL.md and follow "Set up a project". Do every step you can, and ask me only for the steps marked User.
```

### By hand

1. Install [Rokit](https://github.com/rojo-rbx/rokit), which installs Roblox command-line tools. In PowerShell:

   ```
   Invoke-RestMethod https://raw.githubusercontent.com/rojo-rbx/rokit/main/scripts/install.ps1 | Invoke-Expression
   ```

2. Open a new terminal and install devflow:

   ```
   rokit trust gavinlorenzo/roblox-devflow
   rokit add --global gavinlorenzo/roblox-devflow devflow
   devflow skill install
   ```

   `devflow skill install` teaches Claude Code and Codex how to use devflow. Add `--project` to put the skill in the repository for your whole team.
3. In your game's repository, run:

   ```
   devflow init
   devflow setup
   ```

   `init` finds your Rojo projects and writes `devflow.json`. `setup` installs what is missing and lists anything left to do. You can run it as many times as you like.
4. Turn on Studio's built-in MCP server. In Studio, open Assistant, click **… > Manage MCP Servers**, and turn on **Enable Studio as MCP server**. Turn on your AI client under **Quick connect**, then restart the client. Roblox has [a guide](https://create.roblox.com/docs/studio/mcp).

Then commit `devflow.json`, make a branch, and run `devflow play`.

### If your map is only in the published place

By default, a window contains what Rojo builds from your repository. If your map, art or settings are only in the published place, set [`assetSource`](#devflowjson) to that place's ID. Windows then start from a copy of it, called a baseline, and your code comes from the worktree. devflow needs an [Open Cloud key](#open-cloud-key) to download the copy, and downloads a new one when you publish.

### Update devflow

In PowerShell:

```
rokit update --global devflow
cd ~\.rokit; rokit install   # downloads it
devflow skill install
```

Then run `devflow setup` in your game's repository.

### What devflow changes on your machine

- `devflow setup` trusts the Rokit tools that the project pins and runs the `dependencies.setup` command in `devflow.json`. The scheduled update can run that command again when dependencies change. Only use devflow with repositories you trust.
- `devflow setup` installs [huddle](https://github.com/gavinlorenzo/agent-huddle) and adds its hooks to the settings of Claude Code, Codex, Gemini CLI and Cursor, if you have them. `huddle uninstall` removes them and keeps them off.
- The scheduled task runs every 5 minutes as your Windows user. `devflow setup` adds it only when the machine has a mirror.
- devflow keeps copies of your published places, logs and screenshots under `%LOCALAPPDATA%\devflow`. It keeps the 40 newest runs for each worktree.
- Opening a window updates Roblox Studio if it is out of date and no Studio window is open.

[Uninstall](#uninstall) explains how to undo this.

### Open Cloud key

You only need a key when a place sets `assetSource`. Create it, then run `devflow key set` and paste it into the window that opens. Never paste it into a chat with an agent.

In Creator Hub, go to Open Cloud > **API Keys** (some layouts call it **API Extensions**) > **Create API Key**, and use these settings:

- **Access permissions**: **legacy-asset** > **manage**. To use `devflow stage`, also add **universe** > **publish** for the staging game. The key needs nothing else.
- **Restrict by experience**: off
- **Restrict IP addresses**: off
- **Expiration**: none. Roblox expires keys that go unused for 60 days, and the scheduled update keeps the key in use.
- The key acts as you, so you need edit access to every asset-source place. For a group-owned place, ask the group owner for a role with edit access to the place.

devflow stores the key under `%LOCALAPPDATA%\devflow`, encrypted with DPAPI for your Windows user. For CI or one-off use, set the `DEVFLOW_OPENCLOUD_KEY` environment variable, which overrides the stored key.

Asset delivery (`legacy-asset`) is currently the only way to get a place file with an API key. The `asset` scopes return only metadata.

If downloads stop working for a reason other than the key, you can update a baseline without the API:

1. Open the asset-source place in Studio.
2. Select **File > Save to File As** and save it as `.rbxl`.
3. Run `devflow baselines import <Place> <file.rbxl>`.

devflow records the copy against the current publish, so `check` reports it as stale again after the next publish.

## devflow.json

`devflow init` writes the required fields: `name`, `repository.origins` and `places`. This example uses every common option:

```json
{
  "name": "mygame",
  "repository": {
    "origins": ["git@github.com:me/mygame.git"],
    "mainBranch": "main",
    "mirrorBranches": ["main"]
  },
  "places": [
    { "name": "Lobby", "project": "Lobby/default.project.json",
      "assetSource": 123, "previewPlace": 456 }
  ],
  "preview": {
    "universe": 789,
    "gameSessionAttribute": "MyGamePreviewSession",
    "requiredPaths": ["Packages"],
    "requiredContent": [{ "file": "src/Shared/Env.luau", "contains": "function Env.Namespace(" }]
  },
  "tests": "tests/devflow",
  "cameras": [{ "name": "spawn", "place": "Lobby", "position": [0, 20, 40], "lookAt": [0, 5, 0] }],
  "limits": { "parts": 2000 },
  "staging": { "Lobby": 1011 },
  "dependencies": {
    "manifests": ["wally.toml", "wally.lock"],
    "setup": ["wally", "install"]
  }
}
```

| Field | Meaning |
|---|---|
| `name` | The folder name, and the scheduled task name (`devflow <name>`). |
| `repository.origins` | The repositories that this file is for. devflow refuses to open a worktree from any other origin. SSH and HTTPS URLs of the same repository both match. |
| `mirrorBranches` | Branches whose checkouts are [mirrors](#mirrors). The default is none. |
| `serveBranch` | The mirror that the `servePort` Rojo servers serve. The default is the last mirror branch. |
| `localSectionFile` | The file in which a mirror can carry one appended local-only section. Use `false` for none. |
| `places[].project` | The Rojo project, as a path relative to the repository root. |
| `places[].servePort` | The port of the place's long-running mirror Rojo server. |
| `places[].assetSource` | The place whose published version windows start from. This is usually production. Leave it out to start from what Rojo builds. |
| `places[].previewPlace` | The place id that windows use, inside `preview.universe`. Use a place you own, never production, so that test saves stay away from real players. Without it, DataStores do not work in the window. |
| `preview.gameSessionAttribute` | A Workspace attribute that devflow sets to a new value for each window and each test. Read it in Studio and add it to your DataStore names, so that windows and tests never share saves. |
| `preview.requiredPaths` / `requiredContent` | Files and text that a worktree must have before devflow opens it. |
| `tests` | The folder that holds the tests, `setups.luau` and `helpers.luau`. The default is `tests/devflow`. |
| `cameras` | The views that `devflow shots` takes. Leave out `place` to use a camera in every place. |
| `limits.parts` | The most parts that one captured model can have. |
| `staging` | The staging place for each place that `devflow stage` can publish. |
| `dependencies` | The setup command that devflow reruns in a mirror when one of the `manifests` changes. |

The scheduled task runs `devflow update --config <machine copy>`. `devflow install` and `devflow setup` refresh the machine copy of `devflow.json`. devflow uses the machine copy only while a mirror's commit is older than its `devflow.json`, so a project can adopt devflow before the change reaches main.

## Commands

Run these from a worktree on a named branch. To open a window, the branch must contain the latest `origin/main`. Add `--places Lobby,Arena` to choose places. Your agent knows all of this when it has the [skill](skill/SKILL.md), which also explains how to write tests.

Add `--with ben/crates` to `open`, `play` or `test` to run your worktree together with another developer's branch and the latest main, before anyone merges. Your unsaved changes are included, and nobody's files or branches change. If git cannot combine them, devflow lists the files that conflict.

| Command | What it does |
|---|---|
| `devflow open` | Opens the worktree in Studio, or updates its open window. With `--for-user`, your agent leaves it open for you to test in, and devflow does not close it for being unused. |
| `devflow play` | Updates the window, presses Play for 10 seconds, and reports script errors, logs and a screenshot. Exit code 1 means there were errors. `--seconds` changes the time, and `--keep` leaves the game running. `--setup coins=5000` brings the game to a situation from `setups.luau` first, and `--players 2` starts several players. |
| `devflow run <server\|client> <code>` | Runs Luau, or a `.luau` file, inside the running playtest and prints the result. The code shares the game's own modules. |
| `devflow buttons` / `devflow click <name>` | Lists the buttons on screen in the playtest, or clicks one by its name, text or path. |
| `devflow test [name]` | Runs the tests. `*.test.luau` files play the game, each with a new save unless they are marked `shared`. `*.unit.luau` files test logic without Studio, and `--unit` runs only those. |
| `devflow shots [name]` | Takes a picture from each camera in `devflow.json`. |
| `devflow capture <path> <file.rbxm>` | Saves an object from the window into the worktree, and tells you how to add it to your Rojo project. |
| `devflow close` | Closes the worktree's windows without saving. devflow also closes forgotten windows: those that no devflow command has used for three hours, and those whose worktree is gone. It keeps windows with new objects you have not captured. |
| `devflow windows` | Lists every open devflow window. |
| `devflow stage` | Publishes this commit to staging. It must be pushed, and all tests must have passed on it. `--dry-run` builds the places and publishes nothing. |
| `devflow clean` | Deletes leftover place copies of closed windows. |

Script edits go into the open window. Changes to models or project files make devflow reopen it. If the window holds new objects that you have not captured, devflow stops and lists them instead. It does not notice changes to objects that were already there.

`devflow stage` uses Roblox's place publishing API, which does not update unions, `SurfaceAppearance` or a few other instance types. If you changed those, publish to staging from Studio.

## Several developers

When two or more agents work on the game at the same time, on one computer or several, they can message each other through [huddle](https://github.com/gavinlorenzo/agent-huddle). devflow installs it, and the game's own git remote is the channel, so there is nothing to set up. Anyone who can push to the repository is on it. An agent hears about it only when another agent is online. A message to an idle Claude Code or Codex agent wakes it, and `huddle wake off` turns that off.

In Codex, run `/hooks` and trust huddle's hooks. If your repository is public, huddle stays off until you run `huddle setup`, because anyone could read the messages.

## Mirrors

A mirror is a checkout that only follows main, such as your original clone while all work happens in worktrees. Mirrors are off until you list their branches in `mirrorBranches`.

- A scheduled task fast-forwards each mirror every 5 minutes, unless the mirror has uncommitted work or commits of its own.
- It keeps one local-only section at the end of `AGENTS.md`, and reruns the dependency setup when a manifest changes.
- If you left the original clone on an old commit, the update switches it back to main when nothing would be lost.
- If places set `servePort`, devflow also runs a Rojo server for each from the mirror. `devflow setup --mirror <directory>` creates the mirror for `serveBranch`.

`devflow check` reports whether this checkout is behind `origin/main` (exit code 2), and whether the mirrors, their Rojo servers, the baselines and the scheduled update are working.

## Uninstall

1. Run `devflow close` in each worktree, then `devflow uninstall` and `huddle uninstall`.
2. Delete `%LOCALAPPDATA%\devflow`, which includes your saved key, and remove devflow and huddle from Rokit's global tools.

## Building

```
rokit install
lune run scripts/build.luau --zip    # dist/devflow.exe and the release zip
for t in tests/*.luau; do lune run $t; done
lune setup && luau-lsp analyze --platform=standard src scripts   # strict types (src/.luaurc)
```

To release, tag `vX.Y.Z` and attach `roblox-devflow-X.Y.Z-windows-x86_64.zip`:

`gh release create vX.Y.Z dist/*.zip`

## License

[MIT](LICENSE). The released `devflow.exe` includes the [Lune](https://github.com/lune-org/lune) runtime, which is licensed under MPL-2.0.
