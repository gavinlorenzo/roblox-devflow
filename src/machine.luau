--!strict
-- Per-machine state under %LOCALAPPDATA%\devflow. Never committed anywhere.
local DateTime = require("@lune/datetime")
local fs = require("@lune/fs")
local process = require("@lune/process")
local Util = require("./util")

local Machine = {}

function Machine.root(): string
	local base = process.env.LOCALAPPDATA
	assert(base, "LOCALAPPDATA is not set; devflow supports Windows only")
	local root = Util.join(base, "devflow")
	Util.ensureDir(root)
	return root
end

function Machine.project(name: string): string
	local directory = Util.join(Machine.root(), "projects", name)
	Util.ensureDir(Util.join(Machine.root(), "projects"))
	Util.ensureDir(directory)
	return directory
end

-- One Open Cloud key per Roblox account serves every project on this machine.
function Machine.keyFile(): string
	return Util.join(Machine.root(), "opencloud-key.dat")
end

function Machine.getKey(): string?
	if process.env.DEVFLOW_OPENCLOUD_KEY and process.env.DEVFLOW_OPENCLOUD_KEY ~= "" then
		return process.env.DEVFLOW_OPENCLOUD_KEY
	end
	local file = Machine.keyFile()
	if not fs.isFile(file) then
		return nil
	end
	local key = Util.ps(
		`[Net.NetworkCredential]::new('', (Get-Content -LiteralPath {Util.psQuote(file)} | ConvertTo-SecureString)).Password`
	)
	return if key ~= "" then key else nil
end

-- Prompts in the user's own terminal; the key never passes through arguments or logs.
function Machine.setKey()
	local file = Machine.keyFile()
	local result = process.exec("powershell.exe", {
		"-NoProfile",
		"-ExecutionPolicy",
		"Bypass",
		"-Command",
		"$s = Read-Host 'Open Cloud API key (user-owned, legacy-asset: manage)' -AsSecureString; "
			.. "if ($s.Length -eq 0) { throw 'No key entered' }; "
			.. `ConvertFrom-SecureString $s | Set-Content -LiteralPath {Util.psQuote(file)}`,
	}, { stdio = "inherit" })
	if not result.ok then
		error("Key was not saved", 0)
	end
	print(`Saved, encrypted for this Windows user only: {file}`)
end

function Machine.holdFile(name: string): string
	return Util.join(Machine.project(name), "hold")
end

function Machine.logFile(name: string): string
	return Util.join(Machine.project(name), "sync.log")
end

-- Repeated outcomes (a blocked mirror every five minutes) are logged once.
function Machine.log(name: string, message: string)
	local file = Machine.logFile(name)
	local subject = message:match("^([^:]+):") or message
	local existing = if fs.isFile(file) then fs.readFile(file) else ""
	local lines = Util.lines(existing)
	for index = #lines, math.max(1, #lines - 50), -1 do
		local previous = lines[index]:sub(21)
		if (previous:match("^([^:]+):") or previous) == subject then
			if previous == message then
				return
			end
			break
		end
	end
	local stamp = DateTime.now():formatLocalTime("%Y-%m-%dT%H:%M:%S")
	fs.writeFile(file, existing .. stamp .. " " .. message .. "\r\n")
end

return Machine
