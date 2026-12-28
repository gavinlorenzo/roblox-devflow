--!strict
-- Process, file and path helpers shared by every command. Windows only.
local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

local Util = {}

export type ExecResult = process.ExecResult
export type ProcessRecord = { Id: number, StartedUtc: string }

-- PowerShell expression for the ProcessRecord of the process in $p.
Util.PS_RECORD = "@{ Id = $p.Id; StartedUtc = $p.StartTime.ToUniversalTime().ToString('o') }"

function Util.exec(program: string, args: { string }, cwd: string?): ExecResult
	return process.exec(program, args, { cwd = cwd })
end

-- Runs a configured argv (program first), such as dependencies.setup.
function Util.execArgv(argv: { string }, cwd: string): ExecResult
	return Util.exec(argv[1], { table.unpack(argv, 2) }, cwd)
end

-- Runs a program and returns its stdout without the trailing newline; throws on failure.
function Util.run(program: string, args: { string }, cwd: string?): string
	local result = Util.exec(program, args, cwd)
	if not result.ok then
		error(`{program} {table.concat(args, " ")} failed ({result.code}): {Util.trim(result.stderr)}`, 0)
	end
	return (result.stdout:gsub("[\r\n]+$", ""))
end

function Util.trim(text: string): string
	return (text:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- An error's message without the Lune stack traceback, for reports and logs.
function Util.message(problem: any): string
	local text = tostring(problem)
	local stop = text:find("\nstack traceback:", 1, true)
	return Util.trim(if stop then text:sub(1, stop - 1) else text)
end

-- Non-empty lines without carriage returns. Leading spaces are kept (git porcelain).
function Util.lines(text: string): { string }
	local lines = {}
	for line in text:gmatch("[^\n]+") do
		line = line:gsub("\r$", "")
		if line ~= "" then
			table.insert(lines, line)
		end
	end
	return lines
end

-- Splits text into lines that keep their terminators, so a tail can be re-appended exactly.
function Util.rawLines(text: string): { string }
	local lines = {}
	local position = 1
	while position <= #text do
		local stop = text:find("\n", position, true)
		if not stop then
			table.insert(lines, text:sub(position))
			break
		end
		table.insert(lines, text:sub(position, stop))
		position = stop + 1
	end
	return lines
end

-- A Luau long string literal that evaluates to exactly `text`.
function Util.longString(text: string): string
	local level = 0
	while text:find("]" .. string.rep("=", level) .. "]", 1, true) or text:sub(-1 - level) == "]" .. string.rep("=", level) do
		level += 1
	end
	local eq = string.rep("=", level)
	return `[{eq}[\n{text}]{eq}]`
end

function Util.psQuote(value: string): string
	return "'" .. value:gsub("'", "''") .. "'"
end

-- Runs a Windows PowerShell script and returns its trimmed stdout; throws on failure.
function Util.ps(script: string): string
	local result = Util.exec("powershell.exe", {
		"-NoProfile",
		"-NonInteractive",
		"-ExecutionPolicy",
		"Bypass",
		"-Command",
		-- Terminating errors still exit 1; the explicit exit stops a silently
		-- ignored error in the final statement from failing the whole script.
		"$ErrorActionPreference = 'Stop'; [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); " .. script .. "\nexit 0",
	})
	if not result.ok then
		error(`PowerShell failed: {Util.trim(result.stderr)}`, 0)
	end
	return Util.trim(result.stdout)
end

function Util.psJson(script: string): any
	local output = Util.ps(script)
	if output == "" then
		return nil
	end
	return serde.decode("json", output)
end

function Util.readJson(path: string): any
	return serde.decode("json", fs.readFile(path))
end

-- Writes through a temporary file so readers never see a partial document.
function Util.writeAtomic(path: string, contents: string)
	fs.writeFile(path .. ".pending", contents)
	fs.move(path .. ".pending", path, true)
end

function Util.writeJson(path: string, value: any)
	Util.writeAtomic(path, serde.encode("json", value, true))
end

function Util.exists(path: string): boolean
	return fs.isFile(path) or fs.isDir(path)
end

function Util.isAbsolute(path: string): boolean
	return path:match("^%a:[\\/]") ~= nil or path:match("^[\\/][\\/]") ~= nil
end

-- Absolute path with backslashes and resolved "." / ".." segments.
function Util.full(path: string, base: string?): string
	if not Util.isAbsolute(path) then
		path = (base or process.cwd) .. "\\" .. path
	end
	path = path:gsub("/", "\\")
	local drive, rest = path:match("^(%a:)(.*)$")
	local prefix = if drive then drive:upper() else "\\"
	local parts = {}
	for part in (rest or path):gmatch("[^\\]+") do
		if part == ".." then
			table.remove(parts)
		elseif part ~= "." then
			table.insert(parts, part)
		end
	end
	return prefix .. "\\" .. table.concat(parts, "\\")
end

function Util.join(...: string): string
	return table.concat({ ... }, "\\")
end

function Util.samePath(a: string, b: string): boolean
	return Util.full(a):lower() == Util.full(b):lower()
end

function Util.ensureDir(path: string)
	if not fs.isDir(path) then
		fs.writeDir(path)
	end
end

function Util.ensureDirs(path: string)
	if not fs.isDir(path) then
		local parent = path:match("^(.*)\\[^\\]+$")
		if parent then
			Util.ensureDirs(parent)
		end
		fs.writeDir(path)
	end
end

-- `path` relative to `base`, using ".." where needed. Both are absolute.
function Util.relative(base: string, path: string): string
	local from, to = Util.full(base):split("\\"), Util.full(path):split("\\")
	local shared = 0
	while from[shared + 1] and to[shared + 1] and from[shared + 1]:lower() == to[shared + 1]:lower() do
		shared += 1
	end
	return string.rep("..\\", #from - shared) .. table.concat(to, "\\", shared + 1)
end

function Util.fromBase64(text: string): buffer
	local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
	local values = {}
	for index = 1, 64 do
		values[alphabet:byte(index)] = index - 1
	end
	text = text:gsub("[^%w+/]", "")
	local size = #text * 3 // 4
	local result = buffer.create(size)
	local offset, bits, count = 0, 0, 0
	for index = 1, #text do
		bits = bits * 64 + values[text:byte(index)]
		count += 6
		if count >= 8 then
			count -= 8
			local divisor = 2 ^ count
			if offset < size then
				buffer.writeu8(result, offset, bits // divisor)
			end
			offset += 1
			bits %= divisor
		end
	end
	return result
end

function Util.sha256File(path: string): string
	return serde.hash("sha256", fs.readFile(path))
end

function Util.newId(): string
	-- 32 lowercase hex characters, the session format game code accepts.
	local seed = `{os.time()}-{os.clock()}-{math.random()}-{math.random()}-{process.cwd}`
	return serde.hash("sha256", seed):sub(1, 32)
end

function Util.wait(seconds: number)
	task.wait(seconds)
end

local function quoteArgument(value: string): string
	-- cmd.exe treats & ( ) ^ < > | as syntax unless the argument is quoted.
	if value == "" or value:find('[%s"&()^<>|]') then
		assert(not value:find('"'), "double quotes are not supported in process arguments")
		return '"' .. value .. '"'
	end
	return value
end

-- Starts a process that outlives this command. WMI creates it outside this
-- process tree with no inherited handles, so devflow's own output pipe closes
-- when devflow exits. Hidden processes run under cmd to redirect their output.
function Util.spawnDetached(file: string, args: { string }, cwd: string, stdoutLog: string, stderrLog: string, visible: boolean?): ProcessRecord
	local parts = { quoteArgument(file) }
	for _, argument in args do
		table.insert(parts, quoteArgument(argument))
	end
	local command = table.concat(parts, " ")
	if not visible then
		command = `cmd.exe /d /s /c "{command} > {quoteArgument(stdoutLog)} 2> {quoteArgument(stderrLog)}"`
	end
	return Util.psJson(
		"$startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]"
			.. (if visible then "1" else "0") .. " }; "
			.. "$r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = "
			.. Util.psQuote(command) .. "; CurrentDirectory = " .. Util.psQuote(cwd) .. "; ProcessStartupInformation = $startup }; "
			.. "if ($r.ReturnValue -ne 0) { throw \"Win32_Process.Create failed: $($r.ReturnValue)\" }; "
			.. "$p = Get-Process -Id $r.ProcessId; "
			.. Util.PS_RECORD .. " | ConvertTo-Json -Compress"
	)
end

-- Check a group in one PowerShell invocation. A reused PID belongs to someone else.
function Util.ownedAliveMany(records: { ProcessRecord }): { [ProcessRecord]: boolean }
	local ids, seen = {}, {}
	for _, record in records do
		if not seen[record.Id] then
			seen[record.Id] = true
			table.insert(ids, tostring(record.Id))
		end
	end
	local alive = {}
	if #ids == 0 then
		return alive
	end
	local current = Util.psJson(
		"ConvertTo-Json -Compress -InputObject @(Get-Process -Id " .. table.concat(ids, ",") .. " -ErrorAction SilentlyContinue | Where-Object { !$_.HasExited } | ForEach-Object { $p = $_; "
			.. Util.PS_RECORD .. " })"
	)
	local started = {}
	for _, record in current or {} do
		started[record.Id] = record.StartedUtc
	end
	for _, record in records do
		alive[record] = started[record.Id] == record.StartedUtc
	end
	return alive
end

-- An exited process and a reused PID are both no longer ours; never kill either.
function Util.ownedAlive(record: ProcessRecord?): boolean
	return record ~= nil and Util.ownedAliveMany({ record })[record]
end

function Util.killOwned(record: ProcessRecord?)
	if record and Util.ownedAlive(record) then
		-- Tree kill: hidden processes run under a cmd wrapper and tool shims.
		local result = Util.exec("taskkill.exe", { "/T", "/F", "/PID", tostring(record.Id) })
		assert(result.ok or not Util.ownedAlive(record), `Could not stop owned PID {record.Id}: {result.stderr}`)
	end
end

return Util
