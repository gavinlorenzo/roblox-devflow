---
name: roblox-devflow
description: Test Roblox code from a git worktree in its own Roblox Studio window with devflow, on Windows with a Rojo project. Use when you set up devflow, preview or playtest a branch in Studio, run several Studio previews at once, or need to know whether a checkout or a Studio window has the current code.
---

# devflow

devflow opens a throwaway local copy of a place in Studio, syncs one git worktree into it with Rojo, and checks that Studio has exactly that worktree's scripts before you press Play. It never publishes or saves the copy.

If `devflow` is not found, try `& "$env:USERPROFILE\.rokit\bin\devflow.exe"` in PowerShell. A terminal that was open during the install does not have the new PATH.

## Set up a project

Do these steps yourself. Ask the user only for the steps marked **User**.

1. Install Rokit if `rokit --version` fails. In PowerShell: `Invoke-RestMethod https://raw.githubusercontent.com/rojo-rbx/rokit/main/scripts/install.ps1 | Invoke-Expression`
2. Run `rokit trust gavinlorenzo/roblox-devflow`, then `rokit add --global gavinlorenzo/roblox-devflow`.
3. If the project does not pin Rojo, run `rokit init` when it has no `rokit.toml`, then `rokit add rojo-rbx/rojo`.
4. If the repository has no `devflow.json`, run `devflow init` and read the file it writes.
5. Run `devflow setup`. Fix every "Needs attention (agent)" item and run it again.
6. **User:** turn on the Studio MCP server. In Studio, open Assistant, click … > Manage MCP Servers, and turn on "Enable Studio as MCP server". Under Quick connect, turn on their AI client, then restart that client.
7. Commit `devflow.json`.

Ask the user whether their map or art lives only in the published place and not in git. If it does, previews need a copy of that place:

1. Set `assetSource` for that place in `devflow.json` to the published place's ID.
2. **User:** create an Open Cloud key, as described in https://github.com/gavinlorenzo/roblox-devflow#open-cloud-key. Then run `devflow key set`, which opens a window where the user pastes the key. Never ask for the key in chat.
3. Run `devflow setup` again.

DataStores do not work in a preview until the place has a `previewPlace` and `preview.universe`. Use a separate test game that the user owns. Never use the live game's IDs, because Studio writes to that game's real player data.

## Preview a branch

You need a named branch that contains the latest `origin/main`, and the Roblox Studio MCP tools.

1. From the worktree, run `devflow preview start`. Add `--places A,B` to open only some places. Note the session ID and the window names it prints.
2. Call `list_roblox_studios` and find the window by name. Use its `id` as `studio_id` in every later call. Other open Studio windows may be the user's own work, so leave them alone.
3. If `start` told you to review the patch, read the first sync with `execute_luau` in the Edit datamodel: `return workspace:GetAttribute("DevflowPatch")`. Check `Removed` and `UpdatedOutsideSource` for art or settings that the sync would delete or change. If they look right, set `workspace:SetAttribute("DevflowApprove", "<Token>")`. The review expires after 3 minutes. To get a new one, set the `DevflowPort` attribute to 0 and then back to its old value.
4. Before every Play, run the script that `devflow preview preflight` prints with `execute_luau` in Edit. If it reports an error, wait a few seconds for the sync and run it again. Do not press Play until it succeeds.
5. Use `start_stop_play`, then test with `get_console_output`, `screen_capture` and the input tools.
6. To test an edit, stop Play, save the file in the worktree, wait about 5 seconds, and go back to step 4. Play uses the code from when it started.
7. When you finish, run `devflow preview stop --session <id>`. It closes the windows and deletes the place copies.

Do not call `save_place`, `close_place` or `multi_edit` on a preview window. Change code in the worktree files instead.

## When something goes wrong

- Run `devflow check` first. It reports old checkouts, a broken scheduled update and a missing plugin patch. Exit code 2 means the checkout is behind `origin/main`.
- "does not have this version of the devflow bridge": run `devflow plugin install`, then start the preview again. Studio windows that were already open keep the old plugin.
- "Roblox Studio is out of date": ask the user to save and close their Studio windows, then start again.
- The preview never syncs: read `workspace:GetAttribute("DevflowDetails")` and the logs in the session folder.
- `devflow preview clean` removes the place copies of finished sessions, including ones cut off by a restart.
