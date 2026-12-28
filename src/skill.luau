--!strict
-- `devflow skill install`: gives coding agents the devflow instructions.
local fs = require("@lune/fs")
local process = require("@lune/process")
local Embedded = require("./embedded")
local Util = require("./util")

local Skill = {}

-- Claude Code reads .claude/skills; Codex and other agents read .agents/skills.
function Skill.install(projectRoot: string?)
	local home = process.env.USERPROFILE
	assert(home, "USERPROFILE is not set")
	local bases = {}
	if projectRoot then
		bases = { Util.join(projectRoot, ".claude"), Util.join(projectRoot, ".agents") }
	else
		if fs.isDir(Util.join(home, ".claude")) then
			table.insert(bases, Util.join(home, ".claude"))
		end
		if fs.isDir(Util.join(home, ".codex")) or fs.isDir(Util.join(home, ".agents")) then
			table.insert(bases, Util.join(home, ".agents"))
		end
		if #bases == 0 then
			error("No Claude Code or Codex folder found in your user folder; run devflow skill install --project to add the skill to this repository", 0)
		end
	end
	for _, base in bases do
		local directory = base
		Util.ensureDir(directory)
		for _, part in { "skills", "roblox-devflow" } do
			directory = Util.join(directory, part)
			Util.ensureDir(directory)
		end
		local file = Util.join(directory, "SKILL.md")
		fs.writeFile(file, Embedded.skill)
		print("Wrote " .. file)
	end
	print("Start a new agent session to load it.")
end

return Skill
