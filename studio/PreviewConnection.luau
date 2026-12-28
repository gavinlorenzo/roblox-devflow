-- Installed as a child of Rojo.Plugin by `devflow plugin install`. Uses Rojo's
-- existing session/reconciler; it does not implement another sync engine.
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local SourceVerifier = require(script.Parent.SourceVerifier)
local Bridge = {}

function Bridge.active()
	local session = workspace:GetAttribute("DevflowSession")
	return RunService:IsStudio() and type(session) == "string" and #session == 32
		and session:match("^[a-f0-9]+$") ~= nil
end

function Bridge.attach(app)
	if not Bridge.active() then return end
	if not RunService:IsEdit() then
		workspace:SetAttribute("DevflowConnection", "PlaySnapshot")
		local verified = workspace:GetAttribute('DevflowVerifiedDigest')
		if not verified then
			workspace:SetAttribute('DevflowSyncState', 'UNVERIFIED PLAY')
			warn('[devflow] Unverified Play snapshot. Stop Play and run preflight in Edit.')
		else
			workspace:SetAttribute('DevflowPlayDigest', verified)
		end
		return
	end
	local connecting = false
	local alive = true
	local observed = {}
	local roots = {}
	local connections = {}
	local gui = Instance.new('ScreenGui')
	gui.Name, gui.ResetOnSpawn, gui.DisplayOrder = 'DevflowSync', false, 100000
	local label = Instance.new('TextLabel')
	label.AnchorPoint, label.Position, label.Size = Vector2.new(1,0), UDim2.new(1,-12,0,12), UDim2.fromOffset(460,62)
	label.BackgroundColor3, label.TextColor3, label.TextSize = Color3.fromRGB(28,28,32), Color3.fromRGB(255,205,65), 15
	label.TextWrapped, label.Font, label.Parent = true, Enum.Font.Code, gui
	gui.Parent = game:GetService('CoreGui')
	local function stale()
		workspace:SetAttribute('DevflowVerifiedDigest', nil)
		workspace:SetAttribute('DevflowSyncState', if RunService:IsEdit() then 'STALE' else 'RESTART REQUIRED')
	end
	local function ownedSource(item)
		for _, root in roots do if item:IsDescendantOf(root) then return true end end
		return observed[item] == true
	end
	local function observe(item, sourceOwned)
		if item:IsA('LuaSourceContainer') and sourceOwned and not observed[item] then
			observed[item] = true
			table.insert(connections, item:GetPropertyChangedSignal('Source'):Connect(stale))
		elseif item.Name == '__DevflowSource' and item:IsA('StringValue') and not observed[item] then
			observed[item] = true
			table.insert(connections, item:GetPropertyChangedSignal('Value'):Connect(stale))
		end
	end
	for _, item in game:GetDescendants() do observe(item) end
	table.insert(connections, game.DescendantAdded:Connect(function(item)
		local owned = ownedSource(item)
		observe(item, owned)
		if owned and item:IsA('LuaSourceContainer') then stale() end
	end))
	table.insert(connections, game.DescendantRemoving:Connect(function(item) if observed[item] then stale() end end))
	task.spawn(function()
		while alive and Bridge.active() do
			if RunService:IsEdit() then
				local ok, valid, detail, manifest, seen = pcall(SourceVerifier.check)
				if ok and valid and alive and RunService:IsEdit() then
					for item in seen do observe(item, true) end
					roots = {}
					for _, path in manifest.Roots do
						local node = game
						for _, name in path do node = node and node:FindFirstChild(name) end
						if node then table.insert(roots,node) end
					end
					workspace:SetAttribute('DevflowExpectedDigest', detail)
					workspace:SetAttribute('DevflowVerifiedDigest', detail)
					workspace:SetAttribute('DevflowSourceSha', manifest.SourceSha)
					workspace:SetAttribute('DevflowSourceDirty', manifest.SourceDirty)
					workspace:SetAttribute('DevflowSyncState', 'SYNCED')
					label.TextColor3 = Color3.fromRGB(105,235,150)
					label.Text = 'SYNCED '..manifest.Branch..'\n'..manifest.SourceSha:sub(1,8)..(if manifest.SourceDirty then ' + edits' else '')..' / '..detail:sub(1,12)
				else
					stale()
					label.TextColor3 = Color3.fromRGB(255,205,65)
					label.Text = 'STALE — SYNC BEFORE PLAY\n'..tostring(if ok then detail else valid)
				end
			else
				label.Text = 'PLAY SNAPSHOT\n'..tostring(workspace:GetAttribute('DevflowPlayDigest') or ''):sub(1,12)
				if not workspace:GetAttribute('DevflowVerifiedDigest') then label.Text ..= ' — RESTART REQUIRED' end
			end
			task.wait(1)
		end
	end)
	local function connect()
		local port = workspace:GetAttribute("DevflowPort")
		if not Bridge.active() or type(port) ~= "number" or port % 1 ~= 0 or port < 1024 or port > 65000
			or connecting then return end
		assert(#game:GetService("Players"):GetPlayers() == 0, "Preview cannot use Team Create")
		connecting = true
		app:endSession()
		app.setHost("localhost")
		app.setPort(tostring(port))
		app:startSession()
		connecting = false
	end
	local portConnection = workspace:GetAttributeChangedSignal("DevflowPort"):Connect(connect)
	app.previewConnection = { Disconnect = function()
		alive = false
		portConnection:Disconnect()
		for _, connection in connections do connection:Disconnect() end
		gui:Destroy()
	end }
	task.defer(connect)
end

function Bridge.confirm(instanceMap, patch, serverInfo)
	if not Bridge.active() then return nil end
	local session = workspace:GetAttribute("DevflowSession")
	local expected = workspace:GetAttribute("DevflowProject")
	if serverInfo.projectName ~= expected or (serverInfo.gameId or 0) ~= game.GameId
		or (serverInfo.placeId or 0) ~= game.PlaceId then
		warn("[devflow] Refusing unexpected Rojo destination/project")
		return "Abort"
	end
	-- Never reconcile a running datamodel: it contains game-created instances
	-- such as Network's RemoteEvents that do not exist in the Rojo source tree.
	if not RunService:IsEdit() then
		return "Abort"
	end
	-- This copy was built from the worktree itself, so it holds no published art to protect.
	if workspace:GetAttribute('DevflowBase') == 'build' then return 'Accept' end
	-- After the initial structural review, ordinary source edits autosync through
	-- Rojo. Removed art/objects still require an explicit exact-token review.
	if workspace:GetAttribute('DevflowReviewedSession') == session then
		local sourceOnly = next(patch.added) == nil
		for _, id in patch.removed do
			local item = if typeof(id) == 'Instance' then id else instanceMap.fromIds[id]
			if not item or not item:IsA('LuaSourceContainer') then sourceOnly = false end
		end
		for _, change in patch.updated do
			local item = instanceMap.fromIds[change.id]
			if not item or (not item:IsA('LuaSourceContainer') and item.Name ~= '__DevflowSource') then sourceOnly = false end
		end
		if sourceOnly then return 'Accept' end
	end
	local review = { Token = HttpService:GenerateGUID(false), Session = session,
		Project = serverInfo.projectName, Added = 0, Updated = #patch.updated, Removed = {},
		UpdatedOutsideSource = {} }
	for _ in patch.added do review.Added += 1 end
	for _, id in patch.removed do
		local item = if typeof(id) == "Instance" then id else instanceMap.fromIds[id]
		table.insert(review.Removed, if item then { Path = item:GetFullName(), Class = item.ClassName } else { Id = tostring(id) })
	end
	for _, change in patch.updated do
		local item = instanceMap.fromIds[change.id]
		if item and not item:IsA("LuaSourceContainer") then
			local properties = {}
			for property in change.changedProperties or {} do table.insert(properties, property) end
			if #properties > 0 or change.changedClassName then
				table.insert(review.UpdatedOutsideSource, { Path = item:GetFullName(), Class = item.ClassName, Properties = properties })
			end
		end
	end
	-- The agent reviews this via the verified studio_id and approves this exact
	-- patch token. There is no global "accept every sync" setting.
	workspace:SetAttribute("DevflowPatch", HttpService:JSONEncode(review))
	workspace:SetAttribute("DevflowConnection", "Review")
	local deadline = os.clock() + 180
	while os.clock() < deadline do
		if workspace:GetAttribute("DevflowApprove") == review.Token then
			workspace:SetAttribute("DevflowReviewedSession", session)
			return "Accept"
		end
		if workspace:GetAttribute("DevflowReject") == review.Token then return "Abort" end
		task.wait(0.2)
	end
	warn("[devflow] Sync review expired; reconnect by changing DevflowPort away and back")
	return "Abort"
end

function Bridge.status(status, details)
	if Bridge.active() then
		workspace:SetAttribute("DevflowConnection", tostring(status))
		workspace:SetAttribute("DevflowDetails", tostring(details or ""))
	end
end

return Bridge
