-- Plugin-only readback; never require gameplay modules to verify their version.
local HttpService = game:GetService('HttpService')
local EncodingService = game:GetService('EncodingService')
local ScriptEditorService = game:GetService('ScriptEditorService')
local Verifier = {}
local function find(path)
    local node = game
    for _, name in path do
        local matches = 0
        local found
        for _, child in node:GetChildren() do
            if child.Name == name then matches += 1; found = child end
        end
        if matches ~= 1 then return nil end
        node = found
    end
    return node
end
local function hex(value)
    return (value:gsub('.', function(char) return string.format('%02x', string.byte(char)) end))
end
function Verifier.check()
    local holder = game:GetService('ServerStorage'):FindFirstChild('__DevflowSource')
    if not holder or not holder:IsA('StringValue') then return false, 'Waiting for source manifest' end
    local encoded = holder.Value
    local ok, expected = pcall(HttpService.JSONDecode, HttpService, encoded)
    if not ok or not expected.Ready then return false, 'Source build pending or failed' end
    if expected.Session ~= workspace:GetAttribute('DevflowSession')
        or expected.Worktree ~= workspace:GetAttribute('DevflowWorktree')
        or expected.Project ~= workspace:GetAttribute('DevflowProject') then
        return false, 'Source manifest belongs to another preview'
    end
    local seen = {}
    for index, entry in expected.Entries do
        local item = find(entry.Path)
        if not item or item.ClassName ~= entry.Class then return false, 'Missing/duplicate script: '..table.concat(entry.Path,'.') end
        local source = ScriptEditorService:GetEditorSource(item):gsub('\r\n','\n')
        local hash = hex(EncodingService:ComputeStringHash(source, Enum.HashAlgorithm.Sha256))
        if hash ~= entry.Hash then return false, 'Stale script: '..table.concat(entry.Path,'.') end
        seen[item] = true
        if index % 100 == 0 then task.wait() end
    end
    for _, path in expected.Roots do
        local root = find(path)
        if root then
            for _, item in root:GetDescendants() do
                if item:IsA('LuaSourceContainer') and not seen[item] then return false, 'Unexpected old script: '..item:GetFullName() end
            end
        end
    end
    -- A manifest can change during a yielding scan; never bless the old scan.
    if holder.Value ~= encoded then return false, 'Source changed during verification' end
    return true, expected.Digest, expected, seen
end
return Verifier
