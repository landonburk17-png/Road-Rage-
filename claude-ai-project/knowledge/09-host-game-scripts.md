# Host game scripts (Road_Rage_V2.rbxlx)

The team's own game code, exported from the place file. It runs alongside the add-on; see 01-CLAUDE.md, section 'The host game'. Changes to these scripts must be pasted into Studio by hand.

## StarterPlayer.StarterPlayerScripts.RoadRageClient (LocalScript)

````lua
-- Road Rage V2 | client presentation, input and chase camera
local Players=game:GetService('Players')
local RS=game:GetService('ReplicatedStorage')
local Run=game:GetService('RunService')
local CAS=game:GetService('ContextActionService')
local UIS=game:GetService('UserInputService')
local Tween=game:GetService('TweenService')
local Market=game:GetService('MarketplaceService')
local StarterGui=game:GetService('StarterGui')
local p=Players.LocalPlayer;local remote=RS:WaitForChild('RoadRageEvent');local cfg=require(RS:WaitForChild('RoadRageConfig'))
local vehicles=workspace:WaitForChild('RageCars')
local gui=Instance.new('ScreenGui');gui.Name='RoadRageHUD';gui.ResetOnSpawn=false;gui.IgnoreGuiInset=false;gui.Parent=p:WaitForChild('PlayerGui')
local ink=Color3.fromRGB(18,23,31);local panelColor=Color3.fromRGB(28,35,45);local steel=Color3.fromRGB(45,54,67);local white=Color3.fromRGB(244,247,250);local muted=Color3.fromRGB(160,174,190);local gold=Color3.fromRGB(255,189,67);local red=Color3.fromRGB(233,73,65);local green=Color3.fromRGB(89,211,145)
local function frame(parent,name,size,pos,c,r)
 local f=Instance.new('Frame');f.Name=name;f.Size=size;f.Position=pos;f.BackgroundColor3=c;f.BorderSizePixel=0;f.Parent=parent
 local corner=Instance.new('UICorner');corner.CornerRadius=UDim.new(0,r or 12);corner.Parent=f;return f
end
local function text(parent,name,txt,size,pos,fontSize,col,weight)
 local t=Instance.new('TextLabel');t.Name=name;t.Text=txt;t.Size=size;t.Position=pos;t.BackgroundTransparency=1;t.TextColor3=col or white;t.Font=weight or Enum.Font.GothamMedium;t.TextSize=fontSize;t.TextXAlignment=Enum.TextXAlignment.Left;t.Parent=parent;return t
end
local function button(parent,name,txt,size,pos,col,fn)
 local b=Instance.new('TextButton');b.Name=name;b.Text=txt;b.Size=size;b.Position=pos;b.BackgroundColor3=col or steel;b.TextColor3=white;b.Font=Enum.Font.GothamBold;b.TextSize=13;b.BorderSizePixel=0;b.AutoButtonColor=true;b.Parent=parent
 local c=Instance.new('UICorner');c.CornerRadius=UDim.new(0,8);c.Parent=b;b.Activated:Connect(fn);return b
end
local function stroke(f) local s=Instance.new('UIStroke');s.Color=steel;s.Thickness=1;s.Parent=f end
local header=frame(gui,'Brand',UDim2.fromOffset(218,62),UDim2.fromOffset(18,16),ink);stroke(header)
text(header,'Title','ROAD RAGE',UDim2.fromOffset(190,31),UDim2.fromOffset(14,5),23,gold,Enum.Font.GothamBlack)
text(header,'Subtitle','FREE ROAM  /  V2',UDim2.fromOffset(190,19),UDim2.fromOffset(15,35),11,muted)
local wallet=frame(gui,'Wallet',UDim2.fromOffset(176,62),UDim2.new(1,-194,0,16),ink);stroke(wallet)
text(wallet,'Caption','CASH BALANCE',UDim2.fromOffset(150,18),UDim2.fromOffset(13,7),10,muted)
local cashText=text(wallet,'Value','$0',UDim2.fromOffset(150,30),UDim2.fromOffset(13,24),23,green,Enum.Font.GothamBold)
local dock=frame(gui,'Dock',UDim2.fromOffset(360,54),UDim2.new(.5,-180,1,-72),ink);stroke(dock)
local panel=frame(gui,'Shop',UDim2.fromOffset(308,374),UDim2.new(0,18,.5,-187),ink);stroke(panel);panel.Visible=false
local title=text(panel,'Title','GARAGE',UDim2.new(1,-70,0,35),UDim2.fromOffset(15,8),20,gold,Enum.Font.GothamBlack)
local sub=text(panel,'Hint','',UDim2.new(1,-28,0,28),UDim2.fromOffset(15,40),11,muted);sub.TextWrapped=true
local scroll=Instance.new('ScrollingFrame');scroll.Size=UDim2.new(1,-24,1,-85);scroll.Position=UDim2.fromOffset(12,73);scroll.BackgroundTransparency=1;scroll.BorderSizePixel=0;scroll.ScrollBarThickness=4;scroll.ScrollBarImageColor3=gold;scroll.AutomaticCanvasSize=Enum.AutomaticSize.Y;scroll.CanvasSize=UDim2.new();scroll.Parent=panel
local list=Instance.new('UIListLayout');list.Padding=UDim.new(0,7);list.SortOrder=Enum.SortOrder.LayoutOrder;list.Parent=scroll
local dash=frame(gui,'Dashboard',UDim2.fromOffset(210,116),UDim2.new(1,-228,1,-138),ink);stroke(dash)
local speedText=text(dash,'Speed','000',UDim2.fromOffset(125,49),UDim2.fromOffset(13,4),42,white,Enum.Font.GothamBlack)
text(dash,'Unit','STUD/S',UDim2.fromOffset(64,23),UDim2.fromOffset(132,25),10,muted)
local carText=text(dash,'Car','RUST BUCKET',UDim2.fromOffset(180,22),UDim2.fromOffset(14,53),12,gold,Enum.Font.GothamBold)
local healthText=text(dash,'Health','INTEGRITY 100%',UDim2.fromOffset(180,16),UDim2.fromOffset(14,76),10,muted)
local healthBg=frame(dash,'Health track',UDim2.fromOffset(182,6),UDim2.fromOffset(14,98),steel,3)
local healthBar=frame(healthBg,'Health fill',UDim2.fromScale(1,1),UDim2.new(),green,3)
local hint=text(gui,'Controls','WASD  DRIVE    H  HONK    C  CAMERA',UDim2.fromOffset(330,25),UDim2.new(0,18,1,-43),12,white);hint.TextStrokeTransparency=.5
local toast=frame(gui,'Notice',UDim2.fromOffset(380,55),UDim2.new(.5,-190,0,88),ink);stroke(toast);toast.Visible=false
local toastText=text(toast,'Text','',UDim2.new(1,-24,1,-12),UDim2.fromOffset(12,6),15,white,Enum.Font.GothamBold);toastText.TextWrapped=true;toastText.TextXAlignment=Enum.TextXAlignment.Center
local alert=frame(gui,'Nuke',UDim2.fromOffset(380,106),UDim2.new(.5,-190,.23,0),Color3.fromRGB(100,29,30));alert.Visible=false
local alertTitle=text(alert,'Title','SERVER NUKE INCOMING',UDim2.new(1,-20,0,32),UDim2.fromOffset(10,9),20,white,Enum.Font.GothamBlack);alertTitle.TextXAlignment=Enum.TextXAlignment.Center
local countdown=text(alert,'Countdown','05',UDim2.new(1,-20,0,44),UDim2.fromOffset(10,45),36,gold,Enum.Font.GothamBlack);countdown.TextXAlignment=Enum.TextXAlignment.Center
local respawn=text(gui,'Respawn','RESPAWNING VEHICLE...',UDim2.fromOffset(320,38),UDim2.new(.5,-160,.5,-19),22,white,Enum.Font.GothamBlack);respawn.TextXAlignment=Enum.TextXAlignment.Center;respawn.TextStrokeTransparency=.35;respawn.Visible=false
local cash,owned,selected,hp=0,{},'Starter',100;local mode,target=nil,nil;local noticeId=0;local shake=0;local cameraMode=1
local function flash(t) noticeId+=1;local id=noticeId;toastText.Text=t;toast.Visible=true;task.delay(3,function() if id==noticeId then toast.Visible=false end end) end
local function getCar(q) for _,m in ipairs(vehicles:GetChildren()) do if m:GetAttribute('DriverId')==q.UserId and m.PrimaryPart then return m end end end
local function add(top,detail,action,fn)
 local row=frame(scroll,'Listing',UDim2.new(1,-5,0,61),UDim2.new(),panelColor,8)
 local t=text(row,'Name',top,UDim2.new(1,-85,0,23),UDim2.fromOffset(10,7),14,white,Enum.Font.GothamBold);t.TextTruncate=Enum.TextTruncate.AtEnd
 local d=text(row,'Details',detail,UDim2.new(1,-80,0,20),UDim2.fromOffset(10,31),10,muted);d.TextTruncate=Enum.TextTruncate.AtEnd
 button(row,'Action',action,UDim2.fromOffset(73,35),UDim2.new(1,-79,0,13),steel,fn)
end
local refresh
refresh=function()
 for _,v in ipairs(scroll:GetChildren()) do if v:IsA('Frame') then v:Destroy() end end
 panel.Visible=mode~=nil;if not mode then return end;title.Text=mode
 if mode=='GARAGE' then sub.Text='Unlock rides and switch your vehicle.';for _,key in ipairs({'Starter','Mini','Truck','Sport','Tank'}) do local c=cfg.Cars[key];add(c.label,string.format('%d SPEED   /   %d HP',c.speed,c.hp),selected==key and 'ACTIVE' or owned[key] and 'DRIVE' or '$'..c.price,function() if selected~=key then remote:FireServer('buyCar',key) end end) end
 elseif mode=='CHAOS' then sub.Text='Choose a nearby driver or start a server event.';add(target and target.DisplayName or 'Select a driver','Target within 180 studs','TARGET',function() mode='TARGETS';refresh() end)
 local descriptions={Brake='Stops their engine briefly',Spin='Spins their car around',Launch='Sends them airborne',EMP='Disables their engine',Explode='Destroys their vehicle',Nuke='Server-wide destruction'}
 for _,key in ipairs({'Brake','Spin','Launch','EMP','Explode','Nuke'}) do local a=cfg.Abilities[key];add(key=='Nuke' and 'SERVER NUKE' or key,descriptions[key],'$'..a.price,function() if key~='Nuke' and not target then flash('Select a driver first');return end;remote:FireServer('ability',key,target and target.UserId) end) end
 elseif mode=='TARGETS' then sub.Text='Nearby drivers only. Protected drivers cannot be targeted.';local any=false;local ownCar=getCar(p);for _,q in ipairs(Players:GetPlayers()) do local m=getCar(q);if q~=p and m and ownCar then local dist=(m.PrimaryPart.Position-ownCar.PrimaryPart.Position).Magnitude;if dist<=180 then any=true;add(q.DisplayName,math.floor(dist)..' studs away','SELECT',function() target=q;mode='CHAOS';refresh() end) end end end;if not any then add('No nearby drivers','Drive closer to another car.','BACK',function() mode='CHAOS';refresh() end) end
 elseif mode=='CASH' then sub.Text='Optional cash packs. Purchases are handled by Roblox.';local found=false;for id,amount in pairs(cfg.Products) do found=true;add('$'..amount,'Robux cash pack','BUY',function() Market:PromptProductPurchase(p,id) end) end;if not found then add('Coming soon','Products not configured','CLOSE',function() mode=nil;refresh() end) end end
end
button(panel,'Close','X',UDim2.fromOffset(32,30),UDim2.new(1,-42,0,10),steel,function() mode=nil;refresh() end)
for i,name in ipairs({'GARAGE','CHAOS','CASH','RESET'}) do button(dock,name,name,UDim2.fromOffset(82,36),UDim2.fromOffset(8+(i-1)*87,9),name=='CHAOS' and Color3.fromRGB(146,67,40) or steel,function() if name=='RESET' then remote:FireServer('reset') else if mode==name then mode=nil else mode=name end;refresh() end end) end
remote.OnClientEvent:Connect(function(action,a,b,c,d)
 if action=='state' then local changed=selected~=c or next(owned)==nil;cash,owned,selected,hp=a,b,c,d;cashText.Text='$'..tostring(math.floor(cash));local spec=cfg.Cars[selected];local fraction=math.clamp(hp/spec.hp,0,1);carText.Text=string.upper(spec.label);healthText.Text='INTEGRITY  '..math.floor(fraction*100)..'%';healthBar.Size=UDim2.fromScale(fraction,1);healthBar.BackgroundColor3=fraction>.35 and green or red;if mode=='GARAGE' and changed then refresh() end
 elseif action=='notice' then flash(a)
 elseif action=='impact' then shake=math.clamp(a*.025,0,2.5)
 elseif action=='nuke' then alert.Visible=true;task.spawn(function() for t=a,1,-1 do countdown.Text=string.format('%02d',t);task.wait(1) end;alert.Visible=false;shake=2 end)
 elseif action=='horn' then local q=Players:GetPlayerByUserId(a);local m=q and getCar(q);local ownCar=getCar(p);if m and ownCar and q~=p and (m.PrimaryPart.Position-ownCar.PrimaryPart.Position).Magnitude<100 then flash(q.DisplayName..' honked!') end end
end)
local keys={};local function drive(action,state) keys[action]=state==Enum.UserInputState.Begin or state==Enum.UserInputState.Change;return Enum.ContextActionResult.Sink end
for _,entry in ipairs({{'Forward',Enum.KeyCode.W,Enum.KeyCode.Up},{'Back',Enum.KeyCode.S,Enum.KeyCode.Down},{'Left',Enum.KeyCode.A,Enum.KeyCode.Left},{'Right',Enum.KeyCode.D,Enum.KeyCode.Right}}) do CAS:BindActionAtPriority(entry[1],drive,true,3000,entry[2],entry[3]);CAS:SetTitle(entry[1],entry[1]) end
CAS:SetPosition('Forward',UDim2.new(0,70,1,-170));CAS:SetPosition('Back',UDim2.new(0,70,1,-90));CAS:SetPosition('Left',UDim2.new(0,0,1,-90));CAS:SetPosition('Right',UDim2.new(0,140,1,-90))
CAS:BindAction('RageHorn',function(_,state) if state==Enum.UserInputState.Begin then remote:FireServer('horn');flash('HONK!') end;return Enum.ContextActionResult.Sink end,true,Enum.KeyCode.H);CAS:SetTitle('RageHorn','HONK')
CAS:BindAction('RageCamera',function(_,state) if state==Enum.UserInputState.Begin then cameraMode=3-cameraMode end;return Enum.ContextActionResult.Sink end,true,Enum.KeyCode.C);CAS:SetTitle('RageCamera','CAM')
CAS:SetPosition('RageHorn',UDim2.new(1,-95,1,-185));CAS:SetPosition('RageCamera',UDim2.new(1,-160,1,-185))
CAS:BindActionAtPriority('NoJump',function() return Enum.ContextActionResult.Sink end,false,3000,Enum.PlayerActions.CharacterJump)
UIS.WindowFocusReleased:Connect(function() table.clear(keys) end)
local elapsed=0;Run.Heartbeat:Connect(function(dt) elapsed+=dt;if elapsed>=.08 then elapsed=0;remote:FireServer('input',(keys.Forward and 1 or 0)-(keys.Back and 1 or 0),(keys.Right and 1 or 0)-(keys.Left and 1 or 0)) end end)
local lastCar=nil;local cameraCF=nil
Run:BindToRenderStep('RageChaseCamera',Enum.RenderPriority.Camera.Value+1,function(dt)
 local cam=workspace.CurrentCamera;if not cam then return end;cam.CameraType=Enum.CameraType.Scriptable
 local car=getCar(p);respawn.Visible=not car;if not car then speedText.Text='000';lastCar=nil;return end
 local root=car.PrimaryPart;local v=root.AssemblyLinearVelocity;local speed=Vector3.new(v.X,0,v.Z).Magnitude;speedText.Text=string.format('%03d',math.floor(speed+.5))
 local dir=root.CFrame.LookVector;dir=Vector3.new(dir.X,0,dir.Z);dir=dir.Magnitude>.01 and dir.Unit or Vector3.new(0,0,-1)
 local focus=root.Position+Vector3.new(0,2.4,0)+dir*3
 local distance=cameraMode==1 and 15 or 23;local height=cameraMode==1 and 7 or 14
 local eye=root.Position-dir*distance+Vector3.new(0,height,0)
 local params=RaycastParams.new();params.FilterType=Enum.RaycastFilterType.Exclude;params.FilterDescendantsInstances=p.Character and {vehicles,p.Character} or {vehicles};params.IgnoreWater=true
 local hit=workspace:Raycast(focus,eye-focus,params);if hit then eye=hit.Position+hit.Normal*.65 end
 if (eye-focus).Magnitude<1 then eye=focus+Vector3.new(0,3,0) end
 shake*=math.exp(-dt*7);eye+=Vector3.new(math.sin(os.clock()*49),math.cos(os.clock()*57),0)*shake*.18
 local goal=CFrame.lookAt(eye,focus);if lastCar~=car or not cameraCF then cameraCF=goal else cameraCF=cameraCF:Lerp(goal,1-math.exp(-dt*9)) end;lastCar=car;cam.CFrame=cameraCF;cam.Focus=CFrame.new(focus);cam.FieldOfView=cam.FieldOfView+((69+math.min(speed/12,8))-cam.FieldOfView)*math.min(dt*5,1)
end)
local function responsive()
 local cam=workspace.CurrentCamera;if not cam then return end;local small=cam.ViewportSize.X<700
 local function scale(o,n) local s=o:FindFirstChildOfClass('UIScale') or Instance.new('UIScale');s.Scale=n;s.Parent=o end
 scale(header,small and .74 or 1);scale(wallet,small and .74 or 1);scale(panel,small and .85 or 1);scale(dock,small and .83 or 1);scale(dash,small and .75 or 1)
 dock.Position=UDim2.new(.5,small and -149 or -180,1,-72);wallet.Position=UDim2.new(1,small and -148 or -194,0,16);dash.Position=UDim2.new(1,small and -171 or -228,1,-138);hint.Visible=not small and not UIS.TouchEnabled
end
responsive();if workspace.CurrentCamera then workspace.CurrentCamera:GetPropertyChangedSignal('ViewportSize'):Connect(responsive) end
remote:FireServer('sync')
````

## ReplicatedStorage.RoadRageConfig (ModuleScript)

````lua
return {
 Cars={
 Starter={label='Rust Bucket',price=0,speed=55,hp=100,width=5,color=Color3.fromRGB(151,93,64)},
 Sport={label='Menace',price=1200,speed=105,hp=75,width=5,color=Color3.fromRGB(235,45,65)},
 Truck={label='Road Bully',price=900,speed=65,hp=180,width=6,color=Color3.fromRGB(37,105,190)},
 Mini={label='Toddler',price=650,speed=80,hp=65,width=3.5,color=Color3.fromRGB(255,100,200)},
 Tank={label='Tank',price=2500,speed=45,hp=350,width=7,color=Color3.fromRGB(91,111,62)}},
 Abilities={Explode={price=180},Launch={price=90},Brake={price=45},Spin={price=65},EMP={price=110},Nuke={price=1500}},
 Products={ -- Replace example comments with your own developer product IDs.
 -- [1234567890]=1000,
 }
}
````

## ServerScriptService.RoadRage (Script)

````lua
-- Road Rage V1 | ServerScriptService/RoadRage
local Players=game:GetService('Players')
local RS=game:GetService('ReplicatedStorage')
local Run=game:GetService('RunService')
local Market=game:GetService('MarketplaceService')
local DS; pcall(function() DS=game:GetService('DataStoreService'):GetDataStore('RoadRageV1') end)
local Config=require(RS:WaitForChild('RoadRageConfig'))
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
local function sync(p) local s=states[p]; if s then remote:FireClient(p,'state',s.cash,s.owned,s.selected,s.hp) end end
local function destroyCar(p)
 local s=states[p]; if not s or not s.car then return end
 local car=s.car;s.car=nil;s.hp=0;sync(p)
 local e=Instance.new('Explosion');e.Position=car:GetPivot().Position;e.BlastPressure=0;e.DestroyJointRadiusPercent=0;e.Parent=workspace
 local pos=car:GetPivot().Position
 local fx=part(workspace,'Crash flash',Vector3.new(2,2,2),CFrame.new(pos),Color3.fromRGB(255,165,52),true);fx.Shape=Enum.PartType.Ball;fx.CanCollide=false;fx.CanTouch=false;fx.CanQuery=false;fx.Material=Enum.Material.Neon
 Tween:Create(fx,TweenInfo.new(.55,Enum.EasingStyle.Quad,Enum.EasingDirection.Out),{Size=Vector3.new(24,24,24),Transparency=1}):Play();Debris:AddItem(fx,.6)
 for i=1,8 do local d=part(workspace,'Wreck debris',Vector3.new(1.5,.45,1),CFrame.new(pos+Vector3.new(0,2,0)),i%2==0 and Color3.fromRGB(40,43,48) or Config.Cars[s.selected].color,false);d.CanCollide=false;d.CanTouch=false;d.AssemblyLinearVelocity=Vector3.new(math.random(-30,30),math.random(15,40),math.random(-30,30));Debris:AddItem(d,2) end
 car:Destroy();task.delay(2,function() if states[p]==s and not s.car then loadCharacter(p) end end)
end
local function spawnCar(p,char)
 local s=states[p];if not s then return end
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
 local spec=Config.Cars[s.selected];local m=Instance.new('Model');m.Name=p.Name..'_Car';m:SetAttribute('DriverId',p.UserId);m.Parent=cars
 local slots={};for _,x in ipairs({0,-180,180,-360,360}) do for _,z in ipairs({-90,90,-270,270}) do table.insert(slots,Vector3.new(x+8,3,z)) end end
 local origin=CFrame.new(slots[math.abs(p.UserId)%#slots+1]);for _,pos in ipairs(slots) do local free=true;for _,other in ipairs(cars:GetChildren()) do if other~=m and other.PrimaryPart and (other.PrimaryPart.Position-pos).Magnitude<20 then free=false;break end end;if free then origin=CFrame.new(pos);break end end
 local width=spec.width;local length=s.selected=='Mini' and 5.7 or s.selected=='Truck' and 9.6 or s.selected=='Tank' and 9 or 8.3
 local root=part(m,'Chassis',Vector3.new(width,1.85,length),origin,spec.color,false);root.Transparency=1;root.RootPriority=127;m.PrimaryPart=root
 root.CustomPhysicalProperties=PhysicalProperties.new(1,.08,0,1,1)
 local function weld(obj) local w=Instance.new('WeldConstraint');w.Part0=root;w.Part1=obj;w.Parent=obj;obj.Massless=true end
 local function detail(name,size,offset,color,rot,material) local q=part(m,name,size,origin*CFrame.new(offset)*(rot or CFrame.identity),color,false);q.CanCollide=false;q.CanTouch=false;q.CanQuery=false;q.Material=material or Enum.Material.SmoothPlastic;weld(q);return q end
 local black=Color3.fromRGB(26,30,37);local glass=Color3.fromRGB(44,76,92);local metal=Color3.fromRGB(154,165,177);local paint=spec.color
 local function d(n,x,y,z,sx,sy,sz,col,rot,mat) return detail(n,Vector3.new(sx,sy,sz),Vector3.new(x,y,z),col,rot,mat) end
 d('Lower body',0,.06,0,width,.95,length,paint);d('Beltline',0,.57,0,width*.98,.36,length*.97,paint);d('Front hood',0,.83,-length*.28,width*.94,.4,length*.39,paint)
 local tall=s.selected=='Truck' and 1.6 or s.selected=='Tank' and 1.25 or s.selected=='Sport' and .75 or 1.13
 local cabinZ=s.selected=='Truck' and -.5 or .25;local cabinLen=length*(s.selected=='Truck' and .32 or .39)
 d('Window cabin',0,.85+tall*.5,cabinZ,width*.75,tall,cabinLen,glass)
 d('Roof',0,.91+tall,cabinZ,width*.79,.19,cabinLen*.93,paint)
 for _,side in ipairs({-1,1}) do
  d('Side sill',side*width*.49,-.33,0,.16,.27,length*.86,black)
  d('A pillar',side*width*.36,.85+tall*.5,cabinZ-cabinLen*.47,.15,tall,.15,paint)
  d('B pillar',side*width*.38,.85+tall*.5,cabinZ,.13,tall,.13,paint)
  d('C pillar',side*width*.36,.85+tall*.5,cabinZ+cabinLen*.47,.18,tall,.18,paint)
  d('Mirror',side*width*.54,1,cabinZ-cabinLen*.33,.5,.23,.36,black)
  d('Handle',side*width*.506,.54,cabinZ+.25,.09,.12,.4,metal)
  for _,endZ in ipairs({-1,1}) do
   local wheel=d('Tire',side*width*.5,-.03,endZ*length*.32,.83,1.8,1.8,black);wheel.Shape=Enum.PartType.Cylinder
   local hub=d('Alloy rim',side*(width*.5+.43),-.03,endZ*length*.32,.12,1.08,1.08,metal);hub.Shape=Enum.PartType.Cylinder
   local cap=d('Hub cap',side*(width*.5+.5),-.03,endZ*length*.32,.1,.4,.4,black);cap.Shape=Enum.PartType.Cylinder
  end
  d('LED headlight',side*width*.33,.57,-length*.505,width*.25,.24,.14,Color3.fromRGB(255,244,204),nil,Enum.Material.Neon)
  d('Tail light',side*width*.33,.58,length*.505,width*.23,.25,.13,Color3.fromRGB(245,48,47),nil,Enum.Material.Neon)
 end
 d('Front bumper',0,-.22,-length*.505,width*.96,.34,.27,black);d('Rear bumper',0,-.22,length*.505,width*.96,.34,.27,black);d('Grille',0,.4,-length*.514,width*.32,.38,.15,black)
 if s.selected=='Sport' then d('Spoiler',0,1.23,length*.4,width*.94,.13,.85,black);for _,side in ipairs({-1,1}) do d('Spoiler mount',side*width*.3,.96,length*.4,.16,.5,.3,black) end end
 if s.selected=='Truck' then d('Bed liner',0,.83,length*.29,width*.74,.1,length*.35,black);for _,side in ipairs({-1,1}) do d('Bed rail',side*width*.43,1,length*.29,.3,.55,length*.38,paint) end end
 if s.selected=='Tank' then d('Turret',0,2.4,0,width*.55,.5,2.7,paint);d('Barrel',0,2.4,-2,.5,.5,3,black) end
 local seat=Instance.new('VehicleSeat');seat.Size=Vector3.new(2,.5,2);seat.CFrame=origin*CFrame.new(0,.3,0);seat.Transparency=1;seat.CanCollide=false;seat.Parent=m;weld(seat)
 local tag=Instance.new('BillboardGui');tag.Size=UDim2.fromOffset(130,30);tag.StudsOffset=Vector3.new(0,3.8,0);tag.MaxDistance=65;tag.AlwaysOnTop=false;tag.Parent=root
 local label=Instance.new('TextLabel');label.Size=UDim2.fromScale(1,1);label.BackgroundTransparency=1;label.Text=p.DisplayName;label.TextColor3=Color3.new(1,1,1);label.TextStrokeTransparency=.35;label.Font=Enum.Font.GothamBold;label.TextSize=14;label.Parent=tag
 local smoke=Instance.new('Smoke');smoke.Enabled=false;smoke.Color=Color3.fromRGB(65,65,68);smoke.Opacity=.28;smoke.Size=2;smoke.RiseVelocity=6;smoke.Parent=root;s.smoke=smoke
 local att=Instance.new('Attachment');att.Parent=root
 local force=Instance.new('VectorForce');force.Attachment0=att;force.RelativeTo=Enum.ActuatorRelativeTo.World;force.ApplyAtCenterOfMass=true;force.Parent=root
 local turn=Instance.new('AngularVelocity');turn.Attachment0=att;turn.RelativeTo=Enum.ActuatorRelativeTo.World;turn.MaxTorque=100000;turn.Parent=root
 -- Arcade chassis uses a low center of mass and planar drive; resets if overturned.
 s.car=m;s.seat=seat;s.force=force;s.turn=turn;s.hp=spec.hp;s.spawned=os.clock();s.lastHit=0;s.lastReward=os.clock();s.input={0,0};s.lastInput=0
 root:SetNetworkOwner(nil);hum.JumpPower=0;hum.JumpHeight=0;hum:SetStateEnabled(Enum.HumanoidStateType.Jumping,false);char:PivotTo(origin*CFrame.new(0,2,0));seat:Sit(hum);task.defer(function() if s.car==m and root.Parent then root:SetNetworkOwner(nil) end end)
 root.Touched:Connect(function(hit)
  if s.car~=m or os.clock()-s.spawned<4 or os.clock()-s.lastHit<.7 then return end
  local other=hit:FindFirstAncestorOfClass('Model');if not other or other.Parent~=cars or other==m or not other.PrimaryPart then return end
  local impact=(root.AssemblyLinearVelocity-other.PrimaryPart.AssemblyLinearVelocity).Magnitude
  if impact>22 then s.lastHit=os.clock();s.hp=math.max(0,s.hp-math.floor(impact*.22));remote:FireClient(p,'impact',impact);sync(p);if s.hp==0 then destroyCar(p) end end
 end)
 sync(p)
end
local function save(p) local s=states[p];if s and s.loaded then pcall(function() DS:UpdateAsync(tostring(p.UserId),function(old) local receipts=old and old.receipts or {};return {cash=s.cash,owned=s.owned,selected=s.selected,receipts=receipts} end) end) end end
local function join(p)
 local s={cash=500,owned={Starter=true},selected='Starter',hp=100,cool={},loaded=false};states[p]=s
 local ok,data=false,nil; if DS and not Run:IsStudio() then ok,data=pcall(function() return DS:GetAsync(tostring(p.UserId)) end) end;s.loaded=ok
 if states[p]~=s then return end
 if ok and type(data)=='table' then s.cash=tonumber(data.cash) or 500;s.owned=type(data.owned)=='table' and data.owned or s.owned;if Config.Cars[data.selected] and s.owned[data.selected] then s.selected=data.selected end end
 p.CharacterAdded:Connect(function(c) spawnCar(p,c) end);if p.Character then task.spawn(spawnCar,p,p.Character) else task.spawn(loadCharacter,p) end
end
Players.PlayerAdded:Connect(join);for _,p in ipairs(Players:GetPlayers()) do task.spawn(join,p) end
Players.PlayerRemoving:Connect(function(p) save(p);local s=states[p];if s and s.car then s.car:Destroy() end;states[p]=nil end)
game:BindToClose(function() for p in pairs(states) do save(p) end end)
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
 elseif name=='Spin' then t.spin=now+2
 elseif name=='EMP' then t.braked=now+5 end
 send(target,p.DisplayName..' used '..name..'!');return true
end
remote.OnServerEvent:Connect(function(p,action,a,b)
 local s=states[p];if not s then return end
 if action=='input' then if (s.nextInput or 0)>os.clock() then return end;s.nextInput=os.clock()+.025;if type(a)=='number' and type(b)=='number' and a==a and b==b then s.input={math.clamp(a,-1,1),math.clamp(b,-1,1)};s.lastInput=os.clock() end;return end
 if action=='sync' then sync(p);return end
 if (s.nextAction or 0)>os.clock() then return end;s.nextAction=os.clock()+.25
 if action=='buyCar' and type(a)=='string' then local c=Config.Cars[a];if c then if not s.owned[a] and s.cash>=c.price then s.cash-=c.price;s.owned[a]=true end;if s.owned[a] and s.selected~=a then s.selected=a;if s.car then s.car:Destroy();s.car=nil end;loadCharacter(p) end end
 elseif action=='ability' and type(a)=='string' then local spec=Config.Abilities[a];if spec and s.cash>=spec.price then local target=type(b)=='number' and Players:GetPlayerByUserId(b) or nil;local ok,msg=ability(p,a,target);if ok then s.cash-=spec.price else send(p,msg) end else send(p,'Not enough cash') end
 elseif action=='horn' and s.car then if (s.horn or 0)<os.clock() then s.horn=os.clock()+2;remote:FireAllClients('horn',p.UserId) end
 elseif action=='reset' then if s.car then destroyCar(p) else send(p,'Respawning...') end end;sync(p)
end)
-- Repeatable Robux product grants cash, which can be spent on any ability.
Market.ProcessReceipt=function(info)
 local p=Players:GetPlayerByUserId(info.PlayerId);local s=p and states[p];local amount=Config.Products[info.ProductId];if not s or not s.loaded or not amount then return Enum.ProductPurchaseDecision.NotProcessedYet end
 local granted=false
 local ok=pcall(function() DS:UpdateAsync(tostring(p.UserId),function(old) old=old or {};old.receipts=old.receipts or {};if old.receipts[info.PurchaseId] then granted=false;return old end;granted=true;old.receipts[info.PurchaseId]=true;old.cash=s.cash+amount;old.owned=s.owned;old.selected=s.selected;return old end) end)
 if not ok then return Enum.ProductPurchaseDecision.NotProcessedYet end;if granted then s.cash+=amount;sync(p) end;return Enum.ProductPurchaseDecision.PurchaseGranted
end
local autosave=0
Run.Heartbeat:Connect(function(dt)
 local now=os.clock();autosave+=dt
 for p,s in pairs(states) do if s.car and s.car.PrimaryPart then
 local r=s.car.PrimaryPart;local hum=p.Character and p.Character:FindFirstChildOfClass('Humanoid')
 if hum and s.seat.Occupant~=hum then s.seat:Sit(hum) end
 local throttle,steer=0,0;if now-s.lastInput<.6 then throttle,steer=table.unpack(s.input) end
 local v=r.AssemblyLinearVelocity;local forward=r.CFrame.LookVector;local planar=Vector3.new(v.X,0,v.Z);local spec=Config.Cars[s.selected]
 local flat=Vector3.new(forward.X,0,forward.Z);flat=flat.Magnitude>.01 and flat.Unit or Vector3.new(0,0,-1)
 local speed=throttle<0 and spec.speed*.4 or spec.speed;local desired=flat*throttle*speed;if (s.braked or 0)>now then desired=Vector3.zero end
 local groundParams=RaycastParams.new();groundParams.FilterType=Enum.RaycastFilterType.Exclude;groundParams.FilterDescendantsInstances={cars};local grounded=workspace:Raycast(r.Position,Vector3.new(0,-2.4,0),groundParams)~=nil
 local delta=desired-planar;local accel=throttle==0 and 2 or 2.5
 s.force.Force=grounded and delta*r.AssemblyMass*accel or Vector3.zero
 local correction=r.CFrame.UpVector:Cross(Vector3.yAxis)*5
 local yaw=(s.spin or 0)>now and 7 or -steer*1.85*math.clamp(planar.Magnitude/15,0,1)*(throttle<0 and -1 or 1)
 s.turn.AngularVelocity=Vector3.new(correction.X,yaw,correction.Z)
 if s.smoke then s.smoke.Enabled=s.hp<spec.hp*.35 end
 if r.Position.Y< -15 or r.CFrame.UpVector.Y<.15 and math.abs(v.Y)<3 then destroyCar(p)
 elseif now-s.lastReward>=5 then s.lastReward=now;if planar.Magnitude>10 then s.cash+=12;sync(p) end end
 end end
 if autosave>60 then autosave=0;for p in pairs(states) do task.spawn(save,p) end end
end)
````
