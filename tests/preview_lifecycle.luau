-- Exercise watcher shutdown without launching Studio or touching real sessions.
local fs = require("@lune/fs")
local luau = require("@lune/luau")
local source = fs.readFile("src/preview.luau")

local function scenario(count, studioUntil, rojoUntil, failBuild)
	local now, reads, builds, failed = 0, 0, 0, false
	local killed, invalidated = {}, {}
	local windows = {}
	for i = 1, count do
		windows[i] = {
			Project = "project" .. i,
			FileRoots = { "shared", "shared" },
			Manifest = "manifest" .. i,
			Studio = { Id = i, StartedUtc = "original" },
			Rojo = { Id = 10 + i, StartedUtc = "original" },
			RojoLauncher = { Id = 20 + i, StartedUtc = "original" },
		}
	end
	local session = { Windows = windows, Phase = "awaiting-connector-sync-review", StudioId = "preserve" }
	local util = {
		message = tostring,
		readJson = function() return table.clone(session) end,
		writeJson = function(_, value) session = value end,
		wait = function(seconds)
			assert(seconds == 5, "unbounded scan cadence returned")
			now += seconds
			assert(now <= 40, "watcher did not exit")
		end,
		ownedAliveMany = function(records)
			local result = {}
			for _, record in records do
				local untilTime = if record.Id <= count then studioUntil[record.Id] else rojoUntil[record.Id - 10]
				result[record] = now < untilTime and killed[record.Id] == nil
			end
			return result
		end,
		killOwned = function(record)
			if record then
				assert(record.Id > count, "cleanup attempted to terminate Studio")
				killed[record.Id] = now
			end
		end,
	}
	local fakeFs = {
		isFile = function(path) return path ~= "shared" end,
		isDir = function(path) return path == "shared" end,
		readDir = function()
			reads += 1
			return { ".git", "source.luau" }
		end,
		metadata = function() return { modifiedAt = { unixTimestampMillis = if now >= 5 then 2 else 1 } } end,
	}
	local manifest = { invalidate = function(path) invalidated[path] = true end }
	local preview = luau.load(source, { environment = setmetatable({
		require = function(name)
			if name == "@lune/fs" then return fakeFs end
			if name == "@lune/serde" then return { hash = function(_, value) return value end } end
			if name == "./util" then return util end
			if name == "./manifest" then return manifest end
			return {}
		end,
	}, { __index = getfenv() }) })()
	preview.refresh = function(live)
		builds += 1
		for _, window in live.Windows do
			assert(not killed[window.Rojo.Id], "closed window was rebuilt")
		end
		if failBuild and not failed then
			failed = true
			error("temporary build failure")
		end
	end
	preview.watch("session.json")
	assert(session.StudioId == "preserve", "latest session metadata was lost")
	return { phase = session.Phase, now = now, killed = killed, reads = reads, builds = builds, invalidated = invalidated }
end

local partial = scenario(2, { 5, 20 }, { 100, 100 }, false)
assert(partial.phase == "stopped")
assert(partial.killed[11] == 15 and partial.killed[21] == 15, "first window did not retire after grace")
assert(partial.killed[12] == 30 and partial.killed[22] == 30, "other window was stopped early")
assert(partial.reads == 4, "shared roots were scanned more than once per interval")

local abandoned = scenario(1, { 0 }, { 100 }, false)
assert(abandoned.now == 10 and abandoned.phase == "stopped", "abandoned preview remained alive")
assert(abandoned.reads == 0, "closed Studio source was scanned")

local disconnected = scenario(1, { 100 }, { 0 }, false)
assert(disconnected.phase == "watcher-stopped", "live Studio was falsely reported closed")
assert(disconnected.invalidated.manifest1, "disconnected preview retained a ready manifest")

local retry = scenario(1, { 20 }, { 100 }, true)
assert(retry.builds == 2, "failed source build was not retried")
print("Preview lifecycle: grace period, partial closure, launcher cleanup, deduplication and build retry pass")

-- Verify real Windows process identity, including singleton JSON and PID reuse.
local Util = require("../src/util")
local path = "scratch/lifecycle-process-test"
Util.ensureDir(path)
local record = Util.spawnDetached("powershell.exe", { "-NoProfile", "-Command", "Start-Sleep -Seconds 30" },
	Util.full(path), Util.full(path .. "/out.log"), Util.full(path .. "/err.log"))
local ok, problem = pcall(function()
	assert(Util.ownedAliveMany({ record })[record], "singleton process query failed")
	local reused = { Id = record.Id, StartedUtc = "different creation time" }
	assert(not Util.ownedAlive(reused), "reused PID was treated as owned")
	assert(not Util.ownedAliveMany({ reused })[reused], "batch query accepted reused PID")
	local mixed = Util.ownedAliveMany({ reused, record })
	assert(not mixed[reused] and mixed[record], "PID collision overwrote a different process identity")
	Util.killOwned(reused)
	assert(Util.ownedAlive(record), "unrelated PID identity was terminated")
end)
Util.killOwned(record)
assert(ok, problem)
assert(not Util.ownedAlive(record), "test process tree survived cleanup")
print("Windows ownership: singleton batch, reused PID refusal and process-tree cleanup pass")
