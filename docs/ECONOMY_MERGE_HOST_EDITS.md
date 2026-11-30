# Economy merge: edits to the original Road_Rage_V2 scripts

**Approved by Landon on 2026-11-30 (plan as written: 1:1 cash, new shop prices, Nuke kept).**
They are the only changes to the team's own scripts. Everything on the add-on side is already in `src/` behind
`Config.Economy.Unified`.

Each edit is "find this exact line, replace it with this". The lines come from the snapshot in
`claude-ai-project/knowledge/09-host-game-scripts.md`. If a line in Studio looks different, stop
and ask before pasting.

Do it in the test place (`build/Road_Rage_V2_Traffic.rbxlx`) first, never straight in the live place.

## 0. Add-on config (in `src/shared/Config.luau`, not a host script)

1. Copy every entry of `ReplicatedStorage.RoadRageConfig.Products` into `Config.Economy.CashPacks`,
   for example `CashPacks = { [1234567890] = 1000 }`.
2. Set `Config.Economy.Unified = true` and `Config.Monetization.OwnProcessReceipt = true`.

## 1. `ServerScriptService.RoadRage` (Script)

**1a. Require the bridge.** Find:

```lua
local Config=require(RS:WaitForChild('RoadRageConfig'))
```

Replace with:

```lua
local Config=require(RS:WaitForChild('RoadRageConfig'))
local HostBridge=require(game:GetService('ServerScriptService'):WaitForChild('RoadRageServer'):WaitForChild('HostBridge'))
```

**1b. The HUD shows the shared wallet.** Find:

```lua
local function sync(p) local s=states[p]; if s then remote:FireClient(p,'state',s.cash,s.owned,s.selected,s.hp) end end
```

Replace with:

```lua
local function sync(p) local s=states[p]; if s then remote:FireClient(p,'state',HostBridge.getCash(p),HostBridge.getOwnedCars(p),s.selected,s.hp) end end
```

**1c. Stop saving to RoadRageV1** (the add-on saves cash and cars now; leaving RoadRageV1 untouched is what makes rollback safe). Find the whole `local function save(p) ... end` line and replace it with:

```lua
local function save(p) end -- cash and cars are saved by the add-on's DataService (HostBridge)
```

**1d. Load from the shared profile.** Find these four lines inside `join`:

```lua
 local s={cash=500,owned={Starter=true},selected='Starter',hp=100,cool={},loaded=false};states[p]=s
 local ok,data=false,nil; if DS and not Run:IsStudio() then ok,data=pcall(function() return DS:GetAsync(tostring(p.UserId)) end) end;s.loaded=ok
 if states[p]~=s then return end
 if ok and type(data)=='table' then s.cash=tonumber(data.cash) or 500;s.owned=type(data.owned)=='table' and data.owned or s.owned;if Config.Cars[data.selected] and s.owned[data.selected] then s.selected=data.selected end end
```

Replace them with:

```lua
 local s={selected='Starter',hp=100,cool={},loaded=false};states[p]=s
 s.loaded=HostBridge.waitForProfile(p)
 if states[p]~=s then return end
 local saved=HostBridge.getSelectedCar(p);if Config.Cars[saved] then s.selected=saved end
```

**1e. Buying a car spends the shared cash.** Find:

```lua
 if action=='buyCar' and type(a)=='string' then local c=Config.Cars[a];if c then if not s.owned[a] and s.cash>=c.price then s.cash-=c.price;s.owned[a]=true end;if s.owned[a] and s.selected~=a then s.selected=a;if s.car then s.car:Destroy();s.car=nil end;loadCharacter(p) end end
```

Replace with:

```lua
 if action=='buyCar' and type(a)=='string' then local c=Config.Cars[a];if c then if not HostBridge.ownsCar(p,a) and HostBridge.spendCash(p,c.price) then HostBridge.unlockCar(p,a) end;if HostBridge.ownsCar(p,a) and s.selected~=a then s.selected=a;HostBridge.setSelectedCar(p,a);if s.car then s.car:Destroy();s.car=nil end;loadCharacter(p) end end
```

**1f. CHAOS abilities now live in the shop.** Find the line starting with:

```lua
 elseif action=='ability' and type(a)=='string' then
```

Replace that whole line with:

```lua
 elseif action=='ability' then send(p,'Chaos abilities moved to the SHOP')
```

(The old `local function ability` can stay. Nothing calls it any more.)

**1g. Remove the old ProcessReceipt.** Delete these 7 lines (the add-on's handler grants cash packs now):

```lua
-- Repeatable Robux product grants cash, which can be spent on any ability.
Market.ProcessReceipt=function(info)
 ...
end
```

**1h. Driving pay goes into the shared wallet.** Find:

```lua
 elseif now-s.lastReward>=5 then s.lastReward=now;if planar.Magnitude>10 then s.cash+=12;sync(p) end end
```

Replace with:

```lua
 elseif now-s.lastReward>=5 then s.lastReward=now;if planar.Magnitude>10 then HostBridge.addCash(p,12) end end
```

**1i. Hook up the shop and the HUD.** Add these two lines at the very end of the script:

```lua
HostBridge.registerHost({ -- lets the shop's Explode and Nuke blow up cars, with 4 s spawn protection
 destroyCar=function(q) local t=states[q];if not t or not t.car then return false end;destroyCar(q);return true end,
 carAge=function(q) local t=states[q];return t and t.car and os.clock()-t.spawned or 0 end})
HostBridge.CashChanged:Connect(function(p) sync(p) end) -- commute pay and shop spending update the wallet
```

## 2. `StarterPlayer.StarterPlayerScripts.RoadRageClient` (LocalScript)

**2a. Cash packs come from the add-on config.** Find:

```lua
local p=Players.LocalPlayer;local remote=RS:WaitForChild('RoadRageEvent');local cfg=require(RS:WaitForChild('RoadRageConfig'))
```

Replace with:

```lua
local p=Players.LocalPlayer;local remote=RS:WaitForChild('RoadRageEvent');local cfg=require(RS:WaitForChild('RoadRageConfig'))
local cashPacks=require(RS:WaitForChild('RoadRage'):WaitForChild('Config')).Economy.CashPacks
```

Then, in the `mode=='CASH'` line, change `pairs(cfg.Products)` to `pairs(cashPacks)`.

**2b. CHAOS becomes SHOP.** Find:

```lua
for i,name in ipairs({'GARAGE','CHAOS','CASH','RESET'}) do button(dock,name,name,UDim2.fromOffset(82,36),UDim2.fromOffset(8+(i-1)*87,9),name=='CHAOS' and Color3.fromRGB(146,67,40) or steel,function() if name=='RESET' then remote:FireServer('reset') else if mode==name then mode=nil else mode=name end;refresh() end end) end
```

Replace with:

```lua
for i,name in ipairs({'GARAGE','SHOP','CASH','RESET'}) do button(dock,name,name,UDim2.fromOffset(82,36),UDim2.fromOffset(8+(i-1)*87,9),name=='SHOP' and Color3.fromRGB(146,67,40) or steel,function() if name=='RESET' then remote:FireServer('reset') elseif name=='SHOP' then mode=nil;refresh();local open=p:FindFirstChild('RoadRageOpenShop');if open then open:Fire() else flash('Shop is still loading...') end else if mode==name then mode=nil else mode=name end;refresh() end end) end
```

## 3. `ReplicatedStorage.RoadRageConfig` (ModuleScript)

No edit needed. `Abilities` and `Products` are no longer read once the steps above are in.

## Switching on safely

- Flip `Unified` with a soft shutdown (Creator Hub: restart servers for the update) so no old-version server keeps paying out RoadRageV1 cash next to the merged wallet.
- Rolling back to `Unified = false` gives players their pre-merge RoadRageV1 balance again while the merged wallet keeps it too. That duplication is the price of a safe, read-only migration. Turning it back on doesn't double-count, because `migratedV1` stays set.

## What to test in Studio after pasting

- Join with an account that has an old save: cash = old cash + add-on cash, owned cars are kept. Rejoin: the cash doesn't double.
- Buy a car in GARAGE: the top-right wallet drops and the car stays owned after a rejoin.
- Finish a commute: the payout shows in the top-right wallet.
- The dock's SHOP button opens the sabotage shop, and EMP, Launch, Explode and Server Nuke are listed.
- Explode a second test player within 180 studs: their car blows up and respawns. Try again with them insured: it's blocked and reflected.
- Server Nuke: 5-second countdown, insured and newly joined players survive.
- A test cash pack (Studio purchases are free) adds cash once.
- Output has no `[RoadRage]` warnings.
