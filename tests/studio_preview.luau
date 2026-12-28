-- The running game owns RemoteEvents and other instances absent from Rojo.
-- A reviewed Edit copy still must never accept a Play-mode reconciliation.
local fs = require('@lune/fs')
local luau = require('@lune/luau')
local serde = require('@lune/serde')
local source = fs.readFile('studio/PreviewConnection.luau')
local session = string.rep('a', 32)
local attributes = {
 DevflowSession = session,
 DevflowProject = 'mygame-Arena-' .. session,
 DevflowReviewedSession = session,
 DevflowApprove = 'patch-token',
 DevflowVerifiedDigest = 'digest',
}
local edit, studio = false, true
local bridge = luau.load(source, { environment = setmetatable({
 script = { Parent = { SourceVerifier = {} } }, require = function() return {} end,
 game = { PlaceId = 456, GameId = 789, GetService = function(_, name)
  if name == 'RunService' then return {IsEdit=function() return edit end, IsStudio=function() return studio end,Stop=function() attributes.Stopped=true end} end
  assert(name == 'HttpService')
  return {GenerateGUID=function() return 'patch-token' end, JSONEncode=function(_,value) return serde.encode('json',value) end}
 end },
 workspace = {GetAttribute=function(_,name) return attributes[name] end, SetAttribute=function(_,name,value) attributes[name]=value end},
 warn = function() end,
 }, {__index=getfenv()}) })()
local server = {projectName=attributes.DevflowProject, gameId=789, placeId=456}
local patch = {added={},updated={},removed={}}
assert(bridge.confirm({},patch,server)=='Abort', 'Reviewed Play copy accepted destructive reconciliation')
bridge.attach({})
assert(attributes.DevflowConnection=='PlaySnapshot', 'Play copy misreported a live sync')
attributes.DevflowVerifiedDigest=nil
bridge.attach({})
assert(attributes.DevflowSyncState=='UNVERIFIED PLAY', 'Unverified Play was not flagged')
edit=true
assert(bridge.confirm({},patch,server)=='Accept', 'Edit patch token did not approve sync')
assert(attributes.DevflowReviewedSession==session)
local unexpected=table.clone(server); unexpected.projectName='Another project'
assert(bridge.confirm({},patch,unexpected)=='Abort', 'Unexpected project accepted')
edit=true
attributes.DevflowReviewedSession=nil
attributes.DevflowBase='build'
assert(bridge.confirm({},{added={{}},updated={},removed={}},server)=='Accept', 'A preview built from the worktree asked for a review')
edit=false
assert(bridge.confirm({},patch,server)=='Abort', 'A built preview accepted a sync during Play')
studio=false
assert(bridge.confirm({},patch,server)==nil, 'Published/ordinary plugin behavior overridden')
print('Studio preview: Play snapshot, Edit approval, destination and Studio guards pass')
