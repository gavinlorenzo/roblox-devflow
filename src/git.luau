--!strict
local Util = require("./util")

local Git = {}

export type Freshness = { branch: string, ahead: number, behind: number, dirty: { string } }
export type Worktree = { path: string, branch: string? }

function Git.run(dir: string, args: { string }): string
	local full = { "-C", dir }
	for _, argument in args do
		table.insert(full, argument)
	end
	return Util.run("git", full)
end

function Git.try(dir: string, args: { string }): (boolean, string)
	local full = { "-C", dir }
	for _, argument in args do
		table.insert(full, argument)
	end
	local result = Util.exec("git", full)
	return result.ok, (result.stdout:gsub("[\r\n]+$", ""))
end

function Git.toplevel(dir: string): string?
	local ok, top = Git.try(dir, { "rev-parse", "--show-toplevel" })
	return if ok and top ~= "" then Util.full(top) else nil
end

function Git.origin(dir: string): string?
	local ok, url = Git.try(dir, { "remote", "get-url", "origin" })
	return if ok then url else nil
end

function Git.fetch(dir: string): boolean
	return (Git.try(dir, { "fetch", "origin", "--prune", "--quiet" }))
end

function Git.freshness(dir: string, ref: string): Freshness
	local counts = Git.run(dir, { "rev-list", "--left-right", "--count", "HEAD..." .. ref })
	local ahead, behind = counts:match("^(%d+)%s+(%d+)$")
	local _, status = Git.try(dir, { "status", "--porcelain", "--untracked-files=normal" })
	local _, branch = Git.try(dir, { "branch", "--show-current" })
	return { branch = branch, ahead = tonumber(ahead) or 0, behind = tonumber(behind) or 0, dirty = Util.lines(status) }
end

function Git.worktrees(dir: string): { Worktree }
	local list = {}
	local current: Worktree? = nil
	for _, line in Util.lines(Git.run(dir, { "worktree", "list", "--porcelain" })) do
		local path = line:match("^worktree (.+)$")
		if path then
			current = { path = Util.full(path) }
			table.insert(list, current :: Worktree)
		end
		local branch = line:match("^branch refs/heads/(.+)$")
		if branch and current then
			current.branch = branch
		end
	end
	return list
end

function Git.isAncestor(dir: string, ancestor: string, descendant: string): boolean
	return (Git.try(dir, { "merge-base", "--is-ancestor", ancestor, descendant }))
end

return Git
