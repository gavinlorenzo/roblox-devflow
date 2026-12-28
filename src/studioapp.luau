--!strict
-- Finds the installed Roblox Studio and updates it when it is out of date.
local fs = require("@lune/fs")
local Util = require("./util")

local StudioApp = {}

local STUDIO_VERSION_URL = "https://clientsettingscdn.roblox.com/v2/client-version/WindowsStudio64"

-- Roblox's current Studio build ("version-<hash>"), or nil when it cannot be read.
local function currentStudioVersion(): string?
	local ok, found = pcall(Util.ps, `(Invoke-RestMethod -TimeoutSec 15 -Uri {Util.psQuote(STUDIO_VERSION_URL)}).clientVersionUpload`)
	return if ok and found:match("^version%-%x+$") then found else nil
end

-- An out-of-date Studio refuses to open places ("this version of Studio is out of
-- date"), so a window launched on it never opens the place. Update first: the Roblox
-- installer downloads the current build beside the old one and then opens a blank
-- Studio, which is closed again. Open Studio windows are never touched; with any
-- running, the update is left to the owner.
local function updateStudio(current: string, installed: string)
	local versions = Util.ps("Join-Path $env:LOCALAPPDATA 'Roblox/Versions'")
	local target = Util.join(versions, current, "RobloxStudioBeta.exe")
	local running = Util.ps("@(Get-Process RobloxStudioBeta -ErrorAction SilentlyContinue).Count")
	if running ~= "0" then
		error(
			`Roblox Studio is out of date ({installed} installed, {current} current), and a Studio it opens cannot load places. `
				.. `{running} Studio window(s) are open, so devflow will not update it: save and close them, then run this again `
				.. `(or open Studio once, let it update, and close it).`,
			0
		)
	end
	local installer = Util.ps(
		"$i = (Get-ItemProperty -LiteralPath 'HKCU:\\Software\\ROBLOX Corporation\\Environments\\roblox-studio' -ErrorAction SilentlyContinue).'(default)'; "
			.. "if (-not $i -or -not (Test-Path -LiteralPath $i)) { $i = Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Roblox/Versions') -Recurse -Filter RobloxStudioInstaller.exe | "
			.. "Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName }; $i"
	)
	assert(installer ~= "", "Roblox Studio is out of date and its installer was not found; open Studio once to update it")
	print(`Updating Roblox Studio ({installed} -> {current})...`)
	-- No Studio ran before this, so every Studio process afterwards is the installer's.
	Util.ps(
		`$p = Start-Process -FilePath {Util.psQuote(installer)} -PassThru; `
			.. `$deadline = (Get-Date).AddMinutes(10); `
			.. `while (-not (Test-Path -LiteralPath {Util.psQuote(target)}) -and (Get-Date) -lt $deadline) \{ Start-Sleep -Seconds 2 }; `
			.. `$quiet = 0; while ($quiet -lt 3 -and (Get-Date) -lt $deadline) \{ Start-Sleep -Seconds 2; if (Get-Process RobloxStudioBeta -ErrorAction SilentlyContinue) \{ break }; if ($p.HasExited) \{ $quiet++ } }; `
			.. `Start-Sleep -Seconds 3; Get-Process RobloxStudioBeta, RobloxStudioInstaller -ErrorAction SilentlyContinue | Stop-Process -Force`
	)
	assert(fs.isFile(target), `Roblox Studio update did not finish ({target} missing); open Studio once to update it`)
end

function StudioApp.executable(): string
	local current = currentStudioVersion()
	local installed = Util.ps(
		"(Get-ItemProperty -LiteralPath 'HKCU:\\Software\\ROBLOX Corporation\\Environments\\roblox-studio' -ErrorAction SilentlyContinue).version"
	)
	if current then
		local exact = Util.join(Util.ps("Join-Path $env:LOCALAPPDATA 'Roblox/Versions'"), current, "RobloxStudioBeta.exe")
		if not fs.isFile(exact) then
			updateStudio(current, if installed ~= "" then installed else "an older build")
		end
		return exact
	end
	print("WARNING: could not read Roblox's current Studio version; launching the newest installed build")
	local found = Util.ps(
		"Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Roblox/Versions') -Directory | "
			.. "ForEach-Object { Join-Path $_.FullName 'RobloxStudioBeta.exe' } | Where-Object { Test-Path -LiteralPath $_ } | "
			.. "Get-Item | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName"
	)
	assert(found ~= "", "Roblox Studio not found; pass --studio <path to RobloxStudioBeta.exe>")
	return found
end

return StudioApp
