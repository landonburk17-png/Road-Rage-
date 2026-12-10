--[[ Road Rage V2 host with the collection garage. Source for ServerScriptService.RoadRage. ]]
local Players=game:GetService('Players')
local RS=game:GetService('ReplicatedStorage')
local Run=game:GetService('RunService')
local Market=game:GetService('MarketplaceService')
local DS; pcall(function() DS=game:GetService('DataStoreService'):GetDataStore('RoadRageV1') end)
local Config=require(RS:WaitForChild('RoadRageConfig'))
local Catalog = require(RS:WaitForChild("RoadRage"):WaitForChild("CarCatalog"))
local CarBody = require(RS.RoadRage:WaitForChild("CarBody"))
local Garage = require(script.Parent:WaitForChild("RoadRageServer"):WaitForChild("Services"):WaitForChild("GarageService"))
local CarRig = require(script.Parent.RoadRageServer.Services:WaitForChild("CarRig"))
-- Merged economy (Config.Economy.Unified in ReplicatedStorage.RoadRage.Config). When on, cash and
-- original-car ownership live in the add-on's wallet (HostBridge), CHAOS moves into the add-on SHOP,
-- and the add-on owns ProcessReceipt. When off, everything below behaves exactly as before.
local HostBridge = require(script.Parent.RoadRageServer:WaitForChild("HostBridge"))
local unified = HostBridge.isEnabled()
-- The add-on owns ProcessReceipt when merged or when its OwnProcessReceipt is set; never both.
local addonOwnsReceipt = unified or require(RS.RoadRage:WaitForChild("Config")).Monetization.OwnProcessReceipt == true
local function specFor(id)
	return Catalog.byId[id] or Config.Cars[id]
end
Garage.start()
local remote=Instance.new('RemoteEvent'); remote.Name='RoadRageEvent'; remote.Parent=RS
local world=workspace:WaitForChild('RageCity')
local cars=Instance.new('Folder'); cars.Name='RageCars'; cars.Parent=workspace
local function part(parent,name,size,cf,color,anchored)
 local p=Instance.new('Part'); p.Name=name;p.Size=size;p.CFrame=cf;p.Color=color;p.Anchored=anchored;p.TopSurface=Enum.SurfaceType.Smooth;p.BottomSurface=Enum.SurfaceType.Smooth;p.Parent=parent;return p
end
local states={};local lastNuke=-1000
local signals={};for _,obj in ipairs(world:GetChildren()) do if obj:IsA('BasePart') and string.sub(obj.Name,1,7)=='Signal_' then table.insert(signals,obj) end end
local signalColors={Red=Color3.fromRGB(233,61,51),Amber=Color3.fromRGB(249,184,52),Green=Color3.fromRGB(68,221,135)}
task.spawn(function() while true do
 local t=os.clock()%20;local phase=t<8 and 'Green' or t<10 and 'Amber' or 'Red';local opposite=t<10 and 'Red' or t<18 and 'Green' or 'Amber'
 for _,lens in ipairs(signals) do local lane,name=string.match(lens.Name,'Signal_(%a+)_(%a+)');if name and signalColors[name] then local on=name==(lane=='NS' and phase or opposite);lens.Material=on and Enum.Material.Neon or Enum.Material.SmoothPlastic;lens.Color=on and signalColors[name] or Color3.fromRGB(47,49,51) end end;task.wait(.35)
end end)
local Debris=game:GetService("Debris")
local Tween=game:GetService("TweenService")
Players.CharacterAutoLoads=false
local function loadCharacter(p) if p.Parent==Players then p:LoadCharacter() end end
local function send(p,msg) remote:FireClient(p,'notice',msg) end
local function sync(p) local s=states[p]; if s then remote:FireClient(p,'state',unified and HostBridge.getCash(p) or s.cash,unified and HostBridge.getOwnedCars(p) or s.owned,s.selected,s.hp,Garage.snapshot(p)) end end
-- Wallet helpers: the add-on wallet when merged, this script's own s.cash/s.owned otherwise.
local function addCash(p,s,amount) if unified then HostBridge.addCash(p,amount) else s.cash+=amount;sync(p) end end
local function spendCash(p,s,amount) if unified then return HostBridge.spendCash(p,amount) end;if s.cash<amount then return false end;s.cash-=amount;return true end
local function ownsLegacy(p,s,id) if unified then return HostBridge.ownsCar(p,id) end;return s.owned[id]==true end
local function unlockLegacy(p,s,id) if unified then HostBridge.unlockCar(p,id) else s.owned[id]=true end end
local function destroyCar(p)
 local s=states[p]; if not s or not s.car then return end
 local car=s.car;s.car=nil;s.hp=0;sync(p)
 local e=Instance.new('Explosion');e.Position=car:GetPivot().Position;e.BlastPressure=0;e.DestroyJointRadiusPercent=0;e.Parent=workspace
 local pos=car:GetPivot().Position
 local fx=part(workspace,'Crash flash',Vector3.new(2,2,2),CFrame.new(pos),Color3.fromRGB(255,165,52),true);fx.Shape=Enum.PartType.Ball;fx.CanCollide=false;fx.CanTouch=false;fx.CanQuery=false;fx.Material=Enum.Material.Neon
 Tween:Create(fx,TweenInfo.new(.55,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),{Size=Vector3.new(24,24,24),Transparency=1}):Play();Debris:AddItem(fx,.6)
 for i=1,8 do local d=part(workspace,'Wreck debris',Vector3.new(1.5,.45,1),CFrame.new(pos+Vector3.new(0,2,0)),i%2==0 and Color3.fromRGB(40,43,48) or specFor(s.selected).color,false);d.CanCollide=false;d.CanTouch=false;d.AssemblyLinearVelocity=Vector3.new(math.random(-30,30),math.random(15,40),math.random(-30,30));Debris:AddItem(d,2) end
 car:Destroy();task.delay(2,function() if states[p]==s and not s.car then loadCharacter(p) end end)
end
local function spawnCar(p,char)
 local s=states[p];if not s then return end
 if p:GetAttribute('RideIn') then return end -- riding along in a friend's car (add-on RideService): no car of their own until they hop out
 if s.car then s.car:Destroy() end
 local hum=char:WaitForChild('Humanoid',10);local hrp=char:WaitForChild('HumanoidRootPart',10);if not hum or not hrp or p.Character~=char then return end
 -- Keep an invisible Roblox character for proximity voice, but never show it.
 local function hide(obj)
  if obj:IsA('BasePart') then obj.Transparency=1;obj.CanCollide=false;obj.CanTouch=false;obj.CanQuery=false;obj.CastShadow=false;obj.Massless=true
  elseif obj:IsA('Decal') or obj:IsA('Texture') then obj.Transparency=1
  elseif obj:IsA('ParticleEmitter') or obj:IsA('Trail') or obj:IsA('Beam') then obj.Enabled=false
  elseif obj:IsA('BillboardGui') or obj:IsA('SurfaceGui') then obj.Enabled=false end
 end
 for _,obj in ipairs(char:GetDescendants()) do hide(obj) end
 char.DescendantAdded:Connect(hide);hum.DisplayDistanceType=Enum.HumanoidDisplayDistanceType.None;hum.HealthDisplayType=Enum.HumanoidHealthDisplayType.AlwaysOff
 local spec=specFor(s.selected);local m=Instance.new('Model');m.Name=p.Name..'_Car';m:SetAttribute('DriverId',p.UserId);m:SetAttribute('CarId',s.selected);m.Parent=cars
 -- 20 spawn slots, then 16 more halfway between them on the same rows: with more than 20 players (a Server Nuke respawns
 -- everyone at once) the 21st car used to spawn inside another one and get flung. The first 20 are tried first, as before.
 local slots={};for _,x in ipairs({0,-180,180,-360,360}) do for _,z in ipairs({-90,90,-270,270}) do table.insert(slots,Vector3.new(x+8,3,z)) end end
 for _,x in ipairs({-90,90,-270,270}) do for _,z in ipairs({-90,90,-270,270}) do table.insert(slots,Vector3.new(x+8,3,z)) end end
 local origin=CFrame.new(slots[math.abs(p.UserId)%#slots+1]);for _,pos in ipairs(slots) do local free=true;for _,other in ipairs(cars:GetChildren()) do if other~=m and other.PrimaryPart and (other.PrimaryPart.Position-pos).Magnitude<20 then free=false;break end end;if free then origin=CFrame.new(pos);break end end
 local width=spec.width;local length=spec.length or CarBody.legacyLength(s.selected)
 local root=part(m,'Chassis',Vector3.new(width,1.85,length),origin,spec.color,false);root.Transparency=1;root.RootPriority=127;m.PrimaryPart=root
 root.CustomPhysicalProperties=PhysicalProperties.new(1,.08,0,1,1)
 local function weld(obj) local w=Instance.new('WeldConstraint');w.Part0=root;w.Part1=obj;w.Parent=obj;obj.Massless=true end
 if Catalog.byId[s.selected] then
	CarBody.build(m, spec, root)
 else
	CarBody.buildLegacy(m, s.selected, spec, root)
 end
 local seat=Instance.new('VehicleSeat');seat.Size=Vector3.new(2,.5,2);seat.CFrame=origin*CFrame.new(0,.3,0);seat.Transparency=1;seat.CanCollide=false;seat.Parent=m;weld(seat)
 local tag=Instance.new('BillboardGui');tag.Size=UDim2.fromOffset(130,30);tag.StudsOffset=Vector3.new(0,CarBody.tagHeight(spec),0);tag.MaxDistance=65;tag.AlwaysOnTop=false;tag.Parent=root
 local label=Instance.new('TextLabel');label.Size=UDim2.fromScale(1,1);label.BackgroundTransparency=1;label.Text=p.DisplayName;label.TextColor3=Color3.new(1,1,1);label.TextStrokeTransparency=.35;label.Font=Enum.Font.GothamBold;label.TextSize=14;label.Parent=tag
 local smoke=Instance.new('Smoke');smoke.Enabled=false;smoke.Color=Color3.fromRGB(65,65,68);smoke.Opacity=.28;smoke.Size=2;smoke.RiseVelocity=6;smoke.Parent=root;s.smoke=smoke
 -- Driving physics (ground rays, rounded nose and tail colliders, drive, steering, boosts): ServerScriptService.RoadRageServer.Services.CarRig
 CarRig.attach(m,root)
 Garage.decorate(p,m,root) -- collection plate: car name in its rarity colour and the driver's collection score
 s.car=m;s.seat=seat;s.hp=spec.hp;s.spawned=os.clock();s.lastHit=0;s.lastReward=os.clock();s.input={0,0};s.lastInput=0
 root:SetNetworkOwner(nil);hum.JumpPower=0;hum.JumpHeight=0;hum:SetStateEnabled(Enum.HumanoidStateType.Jumping,false);char:PivotTo(origin*CFrame.new(0,2,0));seat:Sit(hum);task.defer(function() if s.car==m and root.Parent then root:SetNetworkOwner(nil) end end)
 local function onHit(hit)
  if s.car~=m or os.clock()-s.spawned<4 or os.clock()-s.lastHit<.7 then return end
  local other=hit:FindFirstAncestorOfClass('Model');if not other or other.Parent~=cars or other==m or not other.PrimaryPart then return end
  local impact=(root.AssemblyLinearVelocity-other.PrimaryPart.AssemblyLinearVelocity).Magnitude
  if impact>22 then s.lastHit=os.clock();s.hp=math.max(0,s.hp-math.floor(impact*.22));remote:FireClient(p,'impact',impact);sync(p);if s.hp==0 then destroyCar(p) end end
 end
 for _,collider in ipairs(CarRig.colliders(root)) do collider.Touched:Connect(onHit) end
 sync(p)
end
local function save(p) if unified then return end -- merged: the add-on's DataService saves cash and cars; RoadRageV1 stays untouched for rollback
 local s=states[p];if s and s.loaded then pcall(function() DS:UpdateAsync(tostring(p.UserId),function(old) local receipts=old and old.receipts or {};return {cash=s.cash,owned=s.owned,selected=s.legacySelected,receipts=receipts} end) end) end end
local function join(p)
 local joinedAt = os.clock()
 local s={cash=500,owned={Starter=true},selected='Starter',legacySelected='Starter',hp=100,cool={},loaded=false};states[p]=s
 if unified then
	s.loaded=HostBridge.waitForProfile(p,45) -- the wallet load + one-time RoadRageV1 merge can take a while under throttling
	if states[p]~=s or p.Parent~=Players then return end
	if not s.loaded then warn("[RoadRage] Wallet for "..p.Name.." didn't load in time; spawning the starter car this session") end
	local saved=HostBridge.getSelectedCar(p);if Config.Cars[saved] and HostBridge.ownsCar(p,saved) then s.selected=saved end
 else
 local ok,data=false,nil; if DS and not Run:IsStudio() then ok,data=pcall(function() return DS:GetAsync(tostring(p.UserId)) end) end;s.loaded=ok
 if states[p]~=s or p.Parent~=Players then return end
 if ok and type(data)=='table' then s.cash=tonumber(data.cash) or 500;s.owned=type(data.owned)=='table' and data.owned or s.owned;if Config.Cars[data.selected] and s.owned[data.selected] then s.selected=data.selected end end
 end
 s.owned.Starter = true
 s.legacySelected = s.selected
 -- A wallet that didn't load can't keep one-time rewards, so the garage neither pays nor counts them this visit.
 local walletOk = Run:IsStudio() or (s.loaded and (not unified or HostBridge.canSave(p)))
 local equipped = Garage.load(p, joinedAt, walletOk)
 if states[p] ~= s or p.Parent ~= Players then return end
 if equipped and ((Catalog.byId[equipped] and Garage.owns(p, equipped)) or (Config.Cars[equipped] and ownsLegacy(p, s, equipped))) then
	s.selected = equipped
 end
 s.garageReady = true
 p.CharacterAdded:Connect(function(c) spawnCar(p,c) end);if p.Character then task.spawn(spawnCar,p,p.Character) else task.spawn(loadCharacter,p) end
end
Garage.Changed:Connect(function(p) if states[p] and p.Parent==Players then sync(p) end end)
-- Collection rewards (daily streak, spotted cars, finished sets) are paid into whichever wallet is live.
-- Crates sold for cash (Config.Collection.Crates tiers with a cashPrice): the garage asks this wallet.
Garage.setWallet(function(q,amount) local t=states[q];if not t or type(amount)~='number' or amount~=amount or amount<=0 then return false end;if spendCash(q,t,amount) then if unified then HostBridge.saveWallet(q) end;sync(q);return true end;return false end,function(q,amount) local t=states[q];if t and type(amount)=='number' and amount==amount and amount>0 then addCash(q,t,amount) end end)
Garage.Reward:Connect(function(p,amount,msg) local s=states[p];if s and p.Parent==Players then addCash(p,s,amount);if msg then send(p,msg) end end end)
Garage.Notice:Connect(function(p,msg) if p then if p.Parent==Players then send(p,msg) end else remote:FireAllClients('notice',msg) end end)
Players.PlayerAdded:Connect(join);for _,p in ipairs(Players:GetPlayers()) do task.spawn(join,p) end
Players.PlayerRemoving:Connect(function(p) save(p);local s=states[p];if s and s.car then s.car:Destroy() end;states[p]=nil end)
game:BindToClose(function() for p in pairs(states) do save(p) end end)
-- Ride along (add-on RideService): while the add-on sets the Player attribute RideIn (the driver's
-- UserId), the player rides as a passenger in a friend's car, so their own car is put away quietly
-- (no explosion, no respawn). When RideIn is cleared they get a fresh car, which the add-on places
-- beside the driver. RideSupport tells the add-on this script understands RideIn.
local function watchRide(p)
 p:GetAttributeChangedSignal('RideIn'):Connect(function()
  local s=states[p];if not s then return end
  if p:GetAttribute('RideIn') then if s.car then local car=s.car;s.car=nil;car:Destroy();sync(p) end
  else task.delay(1,function() if states[p]==s and p.Parent==Players and not p:GetAttribute('RideIn') and not s.car and s.garageReady then loadCharacter(p) end end) end
 end)
end
Players.PlayerAdded:Connect(watchRide);for _,p in ipairs(Players:GetPlayers()) do watchRide(p) end
remote:SetAttribute('RideSupport',true)
local function ability(p,name,target)
 local s=states[p];local a=Config.Abilities[name];if not s or not a or not s.car then return false,'Unavailable' end
 local now=os.clock();if (s.cool[name] or 0)>now then return false,'Cooling down' end
 if name=='Nuke' then
  if now-lastNuke<90 then return false,'Server nuke cooling down' end
  lastNuke=now;s.cool[name]=now+90;remote:FireAllClients('nuke',5,p.DisplayName)
  task.delay(5,function() for q,t in pairs(states) do if t.car and os.clock()-t.spawned>=4 then destroyCar(q) end end end);return true
 end
 local t=states[target];if not t or target==p or not t.car or now-t.spawned<4 then return false,'Invalid or protected target' end
 if (s.car:GetPivot().Position-t.car:GetPivot().Position).Magnitude>180 then return false,'Target too far away' end
 if (t.protectedUntil or 0)>now then return false,'Target temporarily protected' end
 t.protectedUntil=now+8;s.cool[name]=now+12
 local r=t.car.PrimaryPart
 if name=='Explode' then destroyCar(target)
 elseif name=='Launch' then r:ApplyImpulse(Vector3.new(0,r.AssemblyMass*75,0))
 elseif name=='Brake' then t.braked=now+3
 elseif name=='Spin' then CarRig.spin(r,2,7)
 elseif name=='EMP' then t.braked=now+5 end
 send(target,p.DisplayName..' used '..name..'!');return true
end
remote.OnServerEvent:Connect(function(p,action,a,b,c)
 local s=states[p];if not s then return end
 if action=='input' then if (s.nextInput or 0)>os.clock() then return end;s.nextInput=os.clock()+.025;if type(a)=='number' and type(b)=='number' and a==a and b==b then s.input={math.clamp(a,-1,1),math.clamp(b,-1,1)};s.lastInput=os.clock() end;return end
 if action=='sync' then if (s.syncAt or 0)<=os.clock() then s.syncAt=os.clock()+1;sync(p) end;return end
 if (s.nextAction or 0)>os.clock() then return end;s.nextAction=os.clock()+.25
 if action == "buyCar" and type(a) == "string" and s.garageReady then
	local car = specFor(a)
	if not car then return end
	if Catalog.byId[a] then
		if not Garage.owns(p, a) then
			-- Cash cars and today's dealer lot: the garage names the price, this script takes the cash.
			local price = Garage.priceFor(p, a)
			if not price then send(p, "This car is still locked"); return end
			if not spendCash(p, s, price) then send(p, "Not enough cash"); return end
			-- The car is written to the garage's own save at once; save the wallet too, as the crate shop does, so
			-- a server that stops before the next autosave can't keep both the car and the cash.
			if unified then HostBridge.saveWallet(p) end
			Garage.purchased(p, a)
			if not Garage.owns(p, a) then return end
		end
	elseif not ownsLegacy(p, s, a) then
		if not spendCash(p, s, Catalog.originalPrice(a, car.price) or car.price) then send(p, "Not enough cash"); return end
		unlockLegacy(p, s, a)
	end
	if s.selected ~= a and Garage.equip(p, a) then
		if Config.Cars[a] then s.legacySelected = a; if unified then HostBridge.setSelectedCar(p, a) end end
		s.selected = a
		if s.car then s.car:Destroy(); s.car = nil end
		loadCharacter(p)
	end
 elseif action == "carPass" and type(a) == "string" and s.garageReady then
	local message = Garage.checkPass(p, a)
	if message and p.Parent == Players then send(p, message) end
 elseif action == "garage" and type(a) == "string" and s.garageReady then
	-- Crates (open / buy) and passes: the garage checks and rate-limits every argument itself.
	local message = Garage.request(p, a, b, c)
	if message and p.Parent == Players then send(p, message) end
 elseif action=='ability' and unified then send(p,'Chaos abilities moved to the SHOP')
 elseif action=='ability' and type(a)=='string' then local spec=Config.Abilities[a];if spec and s.cash>=spec.price then local target=type(b)=='number' and Players:GetPlayerByUserId(b) or nil;local ok,msg=ability(p,a,target);if ok then s.cash-=spec.price else send(p,msg) end else send(p,'Not enough cash') end
 elseif action=='horn' and s.car then if (s.horn or 0)<os.clock() then s.horn=os.clock()+2;remote:FireAllClients('horn',p.UserId) end
 elseif action=='reset' then if s.car then destroyCar(p) else send(p,'Respawning...') end end;sync(p)
end)
-- Repeatable Robux product grants cash, which can be spent on any ability.
-- Merged: the add-on's SabotageService owns ProcessReceipt (cash packs come from Config.Economy.CashPacks),
-- so this handler isn't installed. Unmerged: products that aren't cash packs (sabotage items) are
-- forwarded to the add-on, since a game can only have one ProcessReceipt.
if not addonOwnsReceipt then Market.ProcessReceipt=function(info)
 local amount=Config.Products[info.ProductId];if not amount then return require(script.Parent.RoadRageServer.Services.SabotageService).processReceipt(info) end -- required here, not at the top, so it loads after the add-on has booted
 local p=Players:GetPlayerByUserId(info.PlayerId);local s=p and states[p];if not s or not s.loaded then return Enum.ProductPurchaseDecision.NotProcessedYet end
 local granted=false
 local ok=pcall(function() DS:UpdateAsync(tostring(p.UserId),function(old) old=old or {};old.receipts=old.receipts or {};if old.receipts[info.PurchaseId] then granted=false;return old end;granted=true;old.receipts[info.PurchaseId]=true;old.cash=s.cash+amount;old.owned=s.owned;old.selected=s.legacySelected;return old end) end)
 if not ok then return Enum.ProductPurchaseDecision.NotProcessedYet end;if granted then s.cash+=amount;sync(p) end;return Enum.ProductPurchaseDecision.PurchaseGranted
end end
local autosave=0
Run.Heartbeat:Connect(function(dt)
 local now=os.clock();autosave+=dt
 for p,s in pairs(states) do if s.car and s.car.PrimaryPart then
 local r=s.car.PrimaryPart;local hum=p.Character and p.Character:FindFirstChildOfClass('Humanoid')
 if hum and s.seat.Occupant~=hum then s.seat:Sit(hum) end
 local throttle,steer=0,0;if now-s.lastInput<.6 then throttle,steer=table.unpack(s.input) end
 local v=r.AssemblyLinearVelocity;local planar=Vector3.new(v.X,0,v.Z);local spec=specFor(s.selected)
 CarRig.step(r,throttle,steer,spec.speed,(s.braked or 0)>now)
 if s.smoke then s.smoke.Enabled=s.hp<spec.hp*.35 end
 if r.Position.Y< -15 or r.CFrame.UpVector.Y<.15 and math.abs(v.Y)<3 then destroyCar(p)
 elseif now-s.lastReward>=5 then s.lastReward=now;if planar.Magnitude>10 and now-s.lastInput<.6 and (s.input[1]~=0 or s.input[2]~=0) then local pay=Garage.drivePay(p,12);if unified then HostBridge.earnBolts(p,pay) else addCash(p,s,pay) end end end -- real input only: Auto Drive moving the car doesn't pay. Merged: driving pays 🔩 Bolts (cash before the two-currency split)
 end end
 if autosave>60 then autosave=0;for p in pairs(states) do task.spawn(save,p) end end
end)
-- Hooks for the add-on shop's Explode and Nuke (only offered when merged), with 4 s spawn protection.
HostBridge.registerHost({
 destroyCar=function(q) local t=states[q];if not t or not t.car then return false end;destroyCar(q);return true end,
 carAge=function(q) local t=states[q];return t and t.car and os.clock()-t.spawned or 0 end,
 -- Car customization (add-on CustomizeService) pays from this wallet while the economies are separate.
 spendCash=function(q,amount) local t=states[q];if not t or not (t.loaded or Run:IsStudio()) or type(amount)~='number' or amount~=amount or amount<0 then return false end;if spendCash(q,t,amount) then sync(q);return true end;return false end,
 addCash=function(q,amount) local t=states[q];if not t then warn('[RoadRage] Customization refund lost: player left');return end;if type(amount)=='number' and amount==amount and amount>0 then addCash(q,t,amount) end end,
 getCash=function(q) local t=states[q];if not t then return 0 end;return unified and HostBridge.getCash(q) or t.cash end})
-- Merged: commute pay and shop spending change the shared wallet, so refresh this HUD's balance.
if unified then HostBridge.CashChanged:Connect(function(q) if states[q] then sync(q) end end) end
