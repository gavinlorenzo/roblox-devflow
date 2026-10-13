-- Actual plugin verifier: stale UI, missing/extra/duplicate modules and pending editor text.
local fs = require('@lune/fs')
local luau = require('@lune/luau')
local roblox = require('@lune/roblox')
local serde = require('@lune/serde')
local model = roblox.Instance.new('DataModel')
local storage = roblox.Instance.new('ServerStorage'); storage.Parent=model
local root=roblox.Instance.new('Folder'); root.Name='UI'; root.Parent=storage
local item=roblox.Instance.new('ModuleScript'); item.Name='Shop'; item.Source='return "current UI"\n'; item.Parent=root
local holder=roblox.Instance.new('StringValue'); holder.Name='__DevflowSource'; holder.Parent=storage
local attrs={DevflowSession='session',DevflowWorktree='worktree',DevflowProject='project'}
local expected={Ready=true,Session='session',Worktree='worktree',Project='project',Digest='digest',Entries={{Path={'ServerStorage','UI','Shop'},Class='ModuleScript',Hash=serde.hash('sha256',item.Source)}},Roots={{'ServerStorage','UI'}}}
holder.Value=serde.encode('json',expected)
local editorText
local reads=0
local verifier=luau.load(fs.readFile('studio/SourceVerifier.luau'), {environment=setmetatable({
 game={GetChildren=function() return model:GetChildren() end,GetService=function(_,service)
  if service=='ServerStorage' then return storage end
  if service=='HttpService' then return {JSONDecode=function(_,value) return serde.decode('json',value) end} end
  if service=='ScriptEditorService' then return {GetEditorSource=function(_,script) reads+=1; return editorText or script.Source end} end
  if service=='EncodingService' then return {ComputeStringHash=function(_,value) return (serde.hash('sha256',value):gsub('..',function(byte) return string.char(tonumber(byte,16)) end)) end} end
 end},
 Enum={HashAlgorithm={Sha256='sha256'}}, workspace={GetAttribute=function(_,name) return attrs[name] end},
}, {__index=getfenv()})})()
local checks=0
local function check(ok,label) checks+=1; assert(ok,label) end
check(verifier.check()==true,'current UI verified')
editorText='return "old UI"'; check(verifier.check()==false,'pending editor text supersedes stored Source'); editorText=nil
item.Source='return "old UI"'; check(verifier.check()==false,'old UI rejected'); item.Source='return "current UI"\n'
item.Parent=nil; check(verifier.check()==false,'missing script rejected'); item.Parent=root
local other=item:Clone(); other.Name='RetiredUI'; other.Parent=root
check(verifier.check()==false,'retired UI script rejected'); other.Name='Shop'
check(verifier.check()==false,'duplicate current UI rejected'); other:Destroy()
attrs.DevflowWorktree='other'; check(verifier.check()==false,'wrong checkout rejected'); attrs.DevflowWorktree='worktree'
holder.Value='{"Ready":false}'; check(verifier.check()==false,'failed/pending source build rejected')
holder.Value=serde.encode('json',expected); check(verifier.check()==true and reads>0,'recovery verified')
print(`studio_source: {checks} checks passed`)
