--!strict
-- Puts this worktree together with other developers' branches, for `--with`. git merges
-- the commits without a checkout, and the result gets a worktree of its own, so nobody's
-- files or branches change.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Config = require("./config")
local Git = require("./git")
local Machine = require("./machine")
local Util = require("./util")

local Combine = {}

local KEEP_SECONDS = 60 * 60

local function combinedDir(config: Config.Config): string
	return Util.join(Machine.project(config.name), "combined")
end

-- The combined worktree for these branches. It may not exist yet.
function Combine.path(config: Config.Config, worktree: string, branches: { string }): string
	local leaf = (worktree:match("([^\\]+)$") or "worktree"):gsub("[^%w%-_.]", "-"):sub(1, 30)
	local key = worktree:lower() .. "\n" .. table.concat(branches, "\n")
	return Util.join(combinedDir(config), `{leaf}-with-{serde.hash("sha256", key):sub(1, 6)}`)
end

-- A commit of everything in the worktree, saved or not. Uses its own copy of the index.
local function snapshot(worktree: string, scratch: string): string
	local head = Git.run(worktree, { "rev-parse", "HEAD" })
	if #Git.freshness(worktree, "HEAD").dirty == 0 then
		return head
	end
	local index = scratch .. ".index"
	fs.copy(Util.full(Git.run(worktree, { "rev-parse", "--git-path", "index" }), worktree), index, true)
	local function git(args: { string }): string
		local result = process.exec("git", args, { cwd = worktree, env = { GIT_INDEX_FILE = index } })
		assert(result.ok, `git {args[1]} failed: {Util.trim(result.stderr)}`)
		return Util.trim(result.stdout)
	end
	local ok, commit = pcall(function()
		git({ "add", "--all" })
		return git({ "commit-tree", git({ "write-tree" }), "-p", head, "-m", "Work in progress" })
	end)
	fs.removeFile(index)
	return if ok then commit else error(commit, 0)
end

-- The pushed branch, or the local one when that has everything pushed and more.
local function resolve(worktree: string, branch: string): string
	local name = branch:gsub("^origin/", "")
	local pushed, remote = Git.try(worktree, { "rev-parse", "--verify", "--quiet", `refs/remotes/origin/{name}` })
	local here, localCommit = Git.try(worktree, { "rev-parse", "--verify", "--quiet", `refs/heads/{name}` })
	if here and (not pushed or Git.isAncestor(worktree, remote, localCommit)) then
		return localCommit
	end
	return if pushed then remote else error(`There is no branch {name} here or on origin. Has it been pushed?`, 0)
end

local function merge(worktree: string, base: string, other: string, name: string): string
	if Git.isAncestor(worktree, other, base) then
		return base
	end
	local result = Util.exec("git", { "-C", worktree, "merge-tree", "--write-tree", "--name-only", "--no-messages", base, other })
	local lines = Util.lines(result.stdout)
	if result.code == 1 and #lines > 0 then
		error(`Cannot combine with {name}, because both sides change the same parts of:\n  {table.concat(lines, "\n  ", 2)}\nMerge {name} into this branch, or agree with its developer who does.`, 0)
	end
	assert(result.ok, `git merge-tree failed: {Util.trim(result.stderr)}`)
	return Git.run(worktree, { "commit-tree", lines[1], "-p", base, "-p", other, "-m", "Combined with " .. name })
end

local function installDependencies(config: Config.Config, path: string, before: string?)
	local setup = config.dependencies.setup
	local needed = false
	for _, required in config.preview.requiredPaths do
		needed = needed or not Util.exists(Util.join(path, required))
	end
	if before and #config.dependencies.manifests > 0 then
		local same = Git.try(path, { "diff", "--quiet", before, "HEAD", "--", table.unpack(config.dependencies.manifests) })
		needed = needed or not same
	end
	if needed and setup then
		local result = Util.execArgv(setup, path)
		assert(result.ok, "dependency setup failed: " .. Util.trim(result.stderr):sub(-400))
	end
end

-- Builds or refreshes the combined worktree, and returns its path.
function Combine.prepare(config: Config.Config, worktree: string, branches: { string }): string
	local path = Combine.path(config, worktree, branches)
	Util.ensureDir(combinedDir(config))
	fs.writeFile(path .. ".used", tostring(os.time()))
	if not Git.fetch(worktree) then
		print("WARNING: git fetch failed; using the branches as last fetched")
	end
	local commit = snapshot(worktree, path)
	local parts = { `this worktree @ {commit:sub(1, 8)}` }
	local others = table.clone(branches)
	table.insert(others, Config.mainRef(config))
	for index, name in others do
		local other = if index > #branches then Git.run(worktree, { "rev-parse", name }) else resolve(worktree, name)
		commit = merge(worktree, commit, other, name)
		table.insert(parts, `{name} @ {other:sub(1, 8)}`)
	end
	local before: string? = nil
	if fs.isDir(path) then
		before = Git.run(path, { "rev-parse", "HEAD" })
		Git.run(path, { "checkout", "--quiet", "--force", "--detach", commit })
	else
		Git.run(worktree, { "worktree", "prune" })
		Git.run(worktree, { "worktree", "add", "--quiet", "--detach", path, commit })
	end
	installDependencies(config, path, before)
	print("Combined " .. table.concat(parts, " + "))
	return path
end

-- Removes combined worktrees that nobody has used for an hour. `open` lists the
-- worktrees that have a Studio window.
function Combine.clean(config: Config.Config, open: { string })
	local directory = combinedDir(config)
	if not fs.isDir(directory) then
		return
	end
	for _, name in fs.readDir(directory) do
		local path = Util.join(directory, name)
		local used = path .. ".used"
		local since = os.time() - (if fs.isFile(used) then tonumber(fs.readFile(used)) or 0 else 0)
		local isOpen = false
		for _, other in open do
			isOpen = isOpen or Util.samePath(other, path)
		end
		if fs.isDir(path) and not isOpen and since > KEEP_SECONDS then
			if Git.try(config.root, { "worktree", "remove", "--force", path }) and fs.isFile(used) then
				fs.removeFile(used)
			end
		end
	end
end

return Combine
