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

-- Opens its own prompt window, so an agent can start it while the key goes from the
-- user straight to DPAPI storage, never through arguments, output or logs.
function Machine.setKey()
	local file = Machine.keyFile()
	local prompt = "$host.UI.RawUI.WindowTitle = 'devflow: Open Cloud key'; "
		.. "Write-Host 'Paste your Open Cloud API key (user-owned; legacy-asset: manage). Input is hidden.'; "
		.. "$s = Read-Host 'Key' -AsSecureString; "
		.. "if ($s.Length -eq 0) { exit 1 }; "
		.. `ConvertFrom-SecureString $s | Set-Content -LiteralPath {Util.psQuote(file)}; exit 0`
	local encoded = Util.ps(
		"[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes(" .. Util.psQuote(prompt) .. "))"
	)
	print("A 'devflow: Open Cloud key' window is open; paste the key there and press Enter.")
	local code = Util.ps(
		"$p = Start-Process powershell.exe -Wait -PassThru -ArgumentList '-NoProfile -ExecutionPolicy Bypass -EncodedCommand "
			.. encoded .. "'; $p.ExitCode"
	)
	if code ~= "0" or not fs.isFile(file) then
		error("Key was not saved (window closed or nothing entered)", 0)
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
