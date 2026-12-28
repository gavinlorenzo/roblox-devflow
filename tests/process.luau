-- Real Windows process identity: devflow must never end a process it did not start.
local Util = require("../src/util")
local path = "scratch"
Util.ensureDir(path)
local record = Util.spawnDetached("powershell.exe", { "-NoProfile", "-Command", "Start-Sleep -Seconds 30" },
	Util.full(path), Util.full(path .. "/out.log"), Util.full(path .. "/err.log"))
local ok, problem = pcall(function()
	assert(Util.ownedAlive(record), "a running process was not found")
	local reused = { Id = record.Id, StartedUtc = "different creation time" }
	local both = Util.ownedAliveMany({ reused, record })
	assert(not both[reused] and both[record], "a reused process id was treated as ours")
	Util.killOwned(reused)
	assert(Util.ownedAlive(record), "a process that is not ours was ended")
end)
Util.killOwned(record)
assert(ok, problem)
assert(not Util.ownedAlive(record), "the test process survived")
print("Processes: identity, reused ids and cleanup pass")
