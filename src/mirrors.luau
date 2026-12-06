--!strict
-- Mirrors are checkouts that only follow the integrated branch (for example the
-- original clone on main, or a dedicated dev/local worktree). They fast-forward
-- automatically when nothing in them is pending; feature work never happens there.
local fs = require("@lune/fs")
local Config = require("./config")
local Git = require("./git")
local Machine = require("./machine")
local Util = require("./util")

local Mirrors = {}

-- `detached`: the original clone found on a detached HEAD instead of the main
-- branch (someone checked out a commit there); updates switch it back.
export type Mirror = { path: string, branch: string, detached: boolean? }
-- `tail`: the appended local section to restore after a fast-forward, if any.
export type Tail = { ok: true, tail: string? } | { ok: false, reason: string }

function Mirrors.find(config: Config.Config): { Mirror }
	local found = {}
	local worktrees = Git.worktrees(config.root)
	for _, branch in config.repository.mirrorBranches do
		local onBranch = false
		for _, worktree in worktrees do
			if worktree.branch == branch then
				onBranch = true
				table.insert(found, { path = worktree.path, branch = branch })
			end
		end
		-- The original clone (git's main worktree) is the main branch's mirror. If
		-- it was left on a detached HEAD and nothing else has the branch checked
		-- out, it is still that mirror: report it and let updates reattach it,
		-- rather than dropping it from every report and update without a word.
		local primary = worktrees[1]
		if not onBranch and branch == config.repository.mainBranch and primary and primary.branch == nil then
			table.insert(found, { path = primary.path, branch = branch, detached = true })
		end
	end
	return found
end

-- Why a detached mirror can't be switched back to its branch, or nil if it can:
-- it must be clean, and both its commit and the local branch must already be
-- part of the main ref, so the switch and fast-forward lose nothing.
function Mirrors.reattachProblem(config: Config.Config, mirror: Mirror, dirty: { string }): string?
	local ref = Config.mainRef(config)
	if #dirty > 0 then
		return "detached HEAD with pending work: " .. table.concat(dirty, "; ")
	end
	if not Git.isAncestor(mirror.path, "HEAD", ref) then
		return `detached HEAD has commits not on {ref}`
	end
	local exists = Git.try(mirror.path, { "rev-parse", "--verify", "--quiet", "refs/heads/" .. mirror.branch })
	if exists and not Git.isAncestor(mirror.path, "refs/heads/" .. mirror.branch, ref) then
		return `local {mirror.branch} has commits not on {ref}`
	end
	return nil
end

local function reattach(config: Config.Config, mirror: Mirror, dirty: { string }): string?
	local problem = Mirrors.reattachProblem(config, mirror, dirty)
	if problem then
		return problem
	end
	local exists = Git.try(mirror.path, { "rev-parse", "--verify", "--quiet", "refs/heads/" .. mirror.branch })
	if exists then
		Git.run(mirror.path, { "switch", "--quiet", mirror.branch })
	else
		Git.run(mirror.path, { "switch", "--quiet", "-c", mirror.branch })
	end
	return nil
end

-- A mirror may carry one appended, local-only section in a single file (by default
-- AGENTS.md). Anything else uncommitted is pending work that blocks the update.
function Mirrors.localTail(config: Config.Config, dir: string, dirty: { string }): Tail
	if #dirty == 0 then
		return { ok = true }
	end
	local file = config.repository.localSectionFile
	if not file or #dirty ~= 1 or dirty[1] ~= " M " .. file then
		return { ok = false, reason = "pending work: " .. table.concat(dirty, "; ") }
	end
	local hunks = {}
	for _, line in Util.lines(Git.run(dir, { "diff", "-U0", "HEAD", "--", file })) do
		if line:sub(1, 2) == "@@" then
			table.insert(hunks, line)
		end
	end
	local lines = Util.rawLines(fs.readFile(Util.join(dir, file)))
	local kept, start, count
	if #hunks == 1 then
		local a, b, c = hunks[1]:match("^@@ %-(%d+),0 %+(%d+),(%d+) @@")
		kept, start, count = tonumber(a), tonumber(b), tonumber(c)
	end
	if not (kept and start and count) or start ~= kept + 1 or kept + count ~= #lines then
		return { ok = false, reason = `{file} has local edits other than an appended section` }
	end
	return { ok = true, tail = table.concat(lines, "", kept + 1, #lines) }
end

local function refreshDependencies(config: Config.Config, dir: string, changed: { string }): string?
	local setup = config.dependencies.setup
	if not setup then
		return nil
	end
	local touched = false
	for _, path in changed do
		for _, manifest in config.dependencies.manifests do
			if path:lower() == manifest:lower() then
				touched = true
			end
		end
	end
	if not touched then
		return nil
	end
	local result = Util.execArgv(setup, dir)
	fs.writeFile(Util.join(Machine.project(config.name), "setup.log"), result.stdout .. "\n" .. result.stderr)
	return if result.ok then "dependencies refreshed" else "DEPENDENCY REFRESH FAILED (see setup.log)"
end

function Mirrors.update(config: Config.Config, mirror: Mirror): string
	if fs.isFile(Machine.holdFile(config.name)) then
		return "held (devflow resume)"
	end
	local ref = Config.mainRef(config)
	local fresh = Git.freshness(mirror.path, ref)
	local prefix = ""
	if mirror.detached and fresh.branch == "" then
		local problem = reattach(config, mirror, fresh.dirty)
		if problem then
			return "skipped: " .. problem
		end
		prefix = `reattached to {mirror.branch}; `
		fresh = Git.freshness(mirror.path, ref)
	end
	if fresh.branch ~= mirror.branch then
		return `skipped: on '{fresh.branch}', expected {mirror.branch}`
	end
	local tail = Mirrors.localTail(config, mirror.path, fresh.dirty)
	if tail.ok == false then
		return "skipped: " .. tail.reason
	end
	if fresh.ahead > 0 then
		return prefix .. `skipped: {mirror.branch} has commits not on {ref}`
	end
	if fresh.behind == 0 then
		return prefix .. "current"
	end
	local old = Git.run(mirror.path, { "rev-parse", "HEAD" })
	local section = tail.tail
	local file = if section then Util.join(mirror.path, config.repository.localSectionFile :: string) else nil
	local original = if file then fs.readFile(file) else nil
	if file and original then
		local leaf = mirror.path:match("([^\\]+)$") or "mirror"
		fs.writeFile(Util.join(Machine.project(config.name), leaf .. "-local-section.backup"), original)
		Git.run(mirror.path, { "checkout", "HEAD", "--", config.repository.localSectionFile :: string })
	end
	local merged, problem = pcall(Git.run, mirror.path, { "merge", "--ff-only", "--quiet", ref })
	if file and original and section then
		if merged then
			local text = fs.readFile(file)
			if text:sub(-1) ~= "\n" then
				text ..= "\r\n"
			end
			fs.writeFile(file, text .. section)
		else
			fs.writeFile(file, original)
		end
	end
	if not merged then
		return prefix .. "failed: fast-forward refused, checkout unchanged (" .. tostring(problem) .. ")"
	end
	local new = Git.run(mirror.path, { "rev-parse", "HEAD" })
	local changed = Util.lines(Git.run(mirror.path, { "diff", "--name-only", old, new }))
	local result = prefix .. `updated {old:sub(1, 7)} -> {new:sub(1, 7)} ({#changed} files)`
	local dependencies = refreshDependencies(config, mirror.path, changed)
	if dependencies then
		result ..= "; " .. dependencies
	end
	for _, path in changed do
		if path:match("%.project%.json$") then
			result ..= "; Rojo project mappings changed: run devflow rojo restart"
			break
		end
	end
	return result
end

function Mirrors.label(mirror: Mirror): string
	return mirror.path:match("([^\\]+)$") or mirror.path
end

-- The mirror whose checkout the servePort Rojo servers serve.
function Mirrors.serving(config: Config.Config, mirrors: { Mirror }): Mirror?
	for _, mirror in mirrors do
		if mirror.branch == config.repository.serveBranch then
			return mirror
		end
	end
	return nil
end

return Mirrors
