--!strict
-- huddle lets the agents of different developers message each other through the game's
-- git remote. devflow installs it, and passes on what is new after its own commands, so
-- that agents get messages whatever tool they run in.
local fs = require("@lune/fs")
local process = require("@lune/process")
local Util = require("./util")

local Huddle = {}

local SPEC = "gavinlorenzo/agent-huddle@0.3.2"

local function rokitFile(...: string): string
	return Util.join(process.env.USERPROFILE or "", ".rokit", ...)
end

function Huddle.setup(root: string): string
	local program, manifest = rokitFile("bin", "huddle.exe"), rokitFile("rokit.toml")
	local id = (SPEC:gsub("@.*$", ""))
	local tools = if fs.isFile(manifest) then fs.readFile(manifest) else ""
	Util.run("rokit", { "trust", id }, root)
	-- Rokit's add leaves a tool that is already there on its old version.
	if not tools:find(id .. "@", 1, true) then
		Util.run("rokit", { "add", "--global", SPEC, "huddle" }, root)
	elseif not tools:find(SPEC, 1, true) then
		Util.run("rokit", { "update", "--global", SPEC }, root)
		-- Update only changes the list. Install, in Rokit's own folder, downloads the global tools.
		Util.run("rokit", { "install" }, rokitFile())
	end
	assert(fs.isFile(program) and fs.readFile(manifest):find(SPEC, 1, true), "Rokit did not install " .. SPEC)
	return table.concat(Util.lines(Util.run(program, { "connect" }, root)), "\n           ")
end

-- Prints messages and arrivals that this agent has not seen. Never stops the real command.
function Huddle.news(worktree: string)
	local program = rokitFile("bin", "huddle.exe")
	if fs.isFile(program) then
		local ok, result = pcall(Util.exec, program, { "news" }, worktree)
		if ok and result.ok and Util.trim(result.stdout) ~= "" then
			print("\n" .. Util.trim(result.stdout))
		end
	end
end

return Huddle
