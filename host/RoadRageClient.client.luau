--[[ Road Rage V2 host HUD, garage, driving input and chase camera. ]]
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
local Catalog = require(RS:WaitForChild("RoadRage"):WaitForChild("CarCatalog"))
-- Merged economy: CHAOS becomes SHOP (the add-on shop) and cash packs come from the add-on config.
local economy=require(RS.RoadRage:WaitForChild("Config")).Economy;local unified=economy.Unified==true
local GarageView = require(script.Parent:WaitForChild("RoadRage"):WaitForChild("Controllers"):WaitForChild("GarageView"))
-- One look for every screen: the add-on's design system (colors, fonts, glass panels, screen scaling).
local UI = require(script.Parent:WaitForChild("RoadRage"):WaitForChild("Controllers"):WaitForChild("UI"))
local gui=Instance.new('ScreenGui');gui.Name='RoadRageHUD';gui.ResetOnSpawn=false;gui.IgnoreGuiInset=false;gui.Parent=p:WaitForChild('PlayerGui')
-- HUD pieces sit on a canvas laid out in design pixels and scaled to the screen as one piece (UI.canvas).
local root=UI.canvas(gui)
local T=UI.Colors;local ink=T.Panel;local panelColor=T.PanelLight;local steel=T.Steel;local white=T.Text;local muted=T.Muted;local gold=T.Accent;local red=T.Rage;local green=T.Cash
local fonts={[Enum.Font.GothamBlack]=UI.Font,[Enum.Font.GothamBold]=UI.Font,[Enum.Font.GothamMedium]=UI.BodyFont}
local function frame(parent,name,size,pos,c,r)
 local f=Instance.new('Frame');f.Name=name;f.Size=size;f.Position=pos;f.BackgroundColor3=c;f.BorderSizePixel=0;f.Parent=parent
 local corner=Instance.new('UICorner');corner.CornerRadius=UDim.new(0,r or UI.Radius.M);corner.Parent=f;return f
end
local function text(parent,name,txt,size,pos,fontSize,col,weight)
 local t=Instance.new('TextLabel');t.Name=name;t.Text=txt;t.Size=size;t.Position=pos;t.BackgroundTransparency=1;t.TextColor3=col or white;t.Font=fonts[weight or Enum.Font.GothamMedium] or UI.BodyFont;t.TextSize=fontSize;t.TextXAlignment=Enum.TextXAlignment.Left;t.Parent=parent;return t
end
local function button(parent,name,txt,size,pos,col,fn)
 local b=UI.button({Name=name,Text=txt,Size=size,Position=pos,BackgroundColor3=col or steel,TextScaled=false,TextSize=14,Parent=parent})
 b:FindFirstChildOfClass('UICorner').CornerRadius=UDim.new(1,0);b.Activated:Connect(fn);return b
end
-- Glass panel, its top edge tinted by what the panel is about.
local accents={Brand=gold,Wallet=green,Dashboard=T.Good,Shop=gold}
local function stroke(f) f.BackgroundTransparency=.12;UI.panel(f,accents[f.Name]) end
local header=frame(root,'Brand',UDim2.fromOffset(218,62),UDim2.fromOffset(18,16),ink);stroke(header)
local brandTitle=text(header,'Title','ROAD RAGE',UDim2.fromOffset(190,31),UDim2.fromOffset(14,6),28,gold,Enum.Font.GothamBlack);brandTitle.Font=UI.DisplayFont;UI.textStroke(brandTitle,2,0)
text(header,'Subtitle','FREE ROAM  /  V2',UDim2.fromOffset(190,19),UDim2.fromOffset(15,35),11,muted)
local wallet=frame(root,'Wallet',UDim2.fromOffset(176,62),UDim2.new(1,-194,0,16),ink);stroke(wallet)
text(wallet,'Caption','CASH BALANCE',UDim2.fromOffset(150,18),UDim2.fromOffset(13,7),10,muted)
local cashText=text(wallet,'Value','$0',UDim2.fromOffset(150,30),UDim2.fromOffset(13,24),26,green,Enum.Font.GothamBold)
local dock=frame(root,'Dock',UDim2.fromOffset(360,54),UDim2.new(.5,-180,1,-72),ink,27);stroke(dock)
local panel=frame(root,'Shop',UDim2.fromOffset(308,374),UDim2.new(0,18,.5,-187),ink,UI.Radius.L);stroke(panel);panel.Visible=false
local title=text(panel,'Title','GARAGE',UDim2.new(1,-70,0,35),UDim2.fromOffset(15,8),26,gold,Enum.Font.GothamBlack);title.Font=UI.DisplayFont;UI.textStroke(title,2,0)
local sub=text(panel,'Hint','',UDim2.new(1,-28,0,28),UDim2.fromOffset(15,40),11,muted);sub.TextWrapped=true
local scroll=Instance.new('ScrollingFrame');scroll.Size=UDim2.new(1,-24,1,-85);scroll.Position=UDim2.fromOffset(12,73);scroll.BackgroundTransparency=1;scroll.BorderSizePixel=0;scroll.ScrollBarThickness=4;scroll.ScrollBarImageColor3=gold;scroll.AutomaticCanvasSize=Enum.AutomaticSize.Y;scroll.CanvasSize=UDim2.new();scroll.Parent=panel
local list=Instance.new('UIListLayout');list.Padding=UDim.new(0,7);list.SortOrder=Enum.SortOrder.LayoutOrder;list.Parent=scroll
local dash=frame(root,'Dashboard',UDim2.fromOffset(210,116),UDim2.new(1,-228,1,-138),ink,UI.Radius.L);stroke(dash)
local speedText=text(dash,'Speed','000',UDim2.fromOffset(125,49),UDim2.fromOffset(13,4),46,white,Enum.Font.GothamBlack)
text(dash,'Unit','STUD/S',UDim2.fromOffset(64,23),UDim2.fromOffset(132,25),10,muted)
local carText=text(dash,'Car','RUST BUCKET',UDim2.fromOffset(180,22),UDim2.fromOffset(14,53),12,gold,Enum.Font.GothamBold)
local healthText=text(dash,'Health','INTEGRITY 100%',UDim2.fromOffset(180,16),UDim2.fromOffset(14,76),10,muted)
local healthBg=frame(dash,'Health track',UDim2.fromOffset(182,7),UDim2.fromOffset(14,97),T.Ink,4);healthBg.BackgroundTransparency=.35
local healthBar=frame(healthBg,'Health fill',UDim2.fromScale(1,1),UDim2.new(),green,4);UI.shade(.3).Parent=healthBar
local hint=text(root,'Controls','WASD  DRIVE    H  HONK    C  CAMERA',UDim2.fromOffset(330,25),UDim2.new(0,18,1,-43),12,white);hint.TextStrokeTransparency=.5
local toast=frame(root,'Notice',UDim2.fromOffset(380,55),UDim2.new(.5,-190,0,88),ink,UI.Radius.L);stroke(toast);toast.Visible=false
local toastText=text(toast,'Text','',UDim2.new(1,-24,1,-12),UDim2.fromOffset(12,6),15,white,Enum.Font.GothamBold);toastText.TextWrapped=true;toastText.TextXAlignment=Enum.TextXAlignment.Center
local alert=frame(root,'Nuke',UDim2.fromOffset(380,106),UDim2.new(.5,-190,.23,0),UI.darken(red,.6),UI.Radius.L);alert.Visible=false;UI.pulse(UI.panel(alert,red),0,.8)
local alertTitle=text(alert,'Title','SERVER NUKE INCOMING',UDim2.new(1,-20,0,32),UDim2.fromOffset(10,9),26,white,Enum.Font.GothamBlack);alertTitle.TextXAlignment=Enum.TextXAlignment.Center;alertTitle.Font=UI.DisplayFont;UI.textStroke(alertTitle,2,0)
local countdown=text(alert,'Countdown','05',UDim2.new(1,-20,0,44),UDim2.fromOffset(10,45),40,gold,Enum.Font.GothamBlack);countdown.TextXAlignment=Enum.TextXAlignment.Center;countdown.Font=UI.DisplayFont;UI.textStroke(countdown,2,0)
local respawn=text(root,'Respawn','RESPAWNING VEHICLE...',UDim2.fromOffset(360,40),UDim2.new(.5,-180,.5,-20),28,white,Enum.Font.GothamBlack);respawn.TextXAlignment=Enum.TextXAlignment.Center;respawn.Font=UI.DisplayFont;UI.textStroke(respawn,2.5,0);respawn.Visible=false
hint.TextColor3=muted;UI.textStroke(hint,1.5,.3)
local cash,owned,selected,hp=0,{},'Starter',100;local mode,target=nil,nil;local noticeId=0;local shake=0;local cameraMode=1
-- With the RoadRage add-on running, notices show as its toasts (one place for short messages).
local function flash(t) local relay=p:FindFirstChild('RoadRageToast');if relay then relay:Fire(t);return end;noticeId+=1;local id=noticeId;toastText.Text=t;UI.pop(toast,.9);task.delay(3,function() if id==noticeId then toast.Visible=false end end) end
local function getCar(q) for _,m in ipairs(vehicles:GetChildren()) do if m:GetAttribute('DriverId')==q.UserId and m.PrimaryPart then return m end end end
local function add(top,detail,action,fn,order)
 local row=frame(scroll,'Listing',UDim2.new(1,-5,0,61),UDim2.new(),panelColor,UI.Radius.M);row.BackgroundTransparency=.2
 row.LayoutOrder = order or 0
 local t=text(row,'Name',top,UDim2.new(1,-85,0,23),UDim2.fromOffset(10,7),14,white,Enum.Font.GothamBold);t.TextTruncate=Enum.TextTruncate.AtEnd
 local d=text(row,'Details',detail,UDim2.new(1,-80,0,20),UDim2.fromOffset(10,31),10,muted);d.TextTruncate=Enum.TextTruncate.AtEnd
 button(row,'Action',action,UDim2.fromOffset(73,35),UDim2.new(1,-79,0,13),T.Blue,fn)
 return d
end
local refresh
local garage = GarageView.new(gui, cfg.Cars, function(action, ...)
	remote:FireServer(action, ...)
end, function()
	mode = nil
	refresh()
end)
refresh=function()
 -- GARAGE opens the collection book (RoadRage.Controllers.GarageView) instead of a list in this panel.
 if mode == "GARAGE" then mode = "CAR PREVIEW" end
 for _,v in ipairs(scroll:GetChildren()) do if v:IsA('Frame') then v:Destroy() end end
 garage.visible(mode == "CAR PREVIEW")
 panel.Visible = mode ~= nil and mode ~= "CAR PREVIEW"
 if not panel.Visible then return end
 title.Text = mode
 if mode=='CHAOS' then sub.Text='Choose a nearby driver or start a server event.';add(target and target.DisplayName or 'Select a driver','Target within 180 studs','TARGET',function() mode='TARGETS';refresh() end)
 local descriptions={Brake='Stops their engine briefly',Spin='Spins their car around',Launch='Sends them airborne',EMP='Disables their engine',Explode='Destroys their vehicle',Nuke='Server-wide destruction'}
 for _,key in ipairs({'Brake','Spin','Launch','EMP','Explode','Nuke'}) do local a=cfg.Abilities[key];add(key=='Nuke' and 'SERVER NUKE' or key,descriptions[key],'$'..a.price,function() if key~='Nuke' and not target then flash('Select a driver first');return end;remote:FireServer('ability',key,target and target.UserId) end) end
 elseif mode=='TARGETS' then sub.Text='Nearby drivers only. Protected drivers cannot be targeted.';local any=false;local ownCar=getCar(p);for _,q in ipairs(Players:GetPlayers()) do local m=getCar(q);if q~=p and m and ownCar then local dist=(m.PrimaryPart.Position-ownCar.PrimaryPart.Position).Magnitude;if dist<=180 then any=true;add(q.DisplayName,math.floor(dist)..' studs away','SELECT',function() target=q;mode='CHAOS';refresh() end) end end end;if not any then add('No nearby drivers','Drive closer to another car.','BACK',function() mode='CHAOS';refresh() end) end
 elseif mode=='CASH' then sub.Text='Optional cash packs. Purchases are handled by Roblox.';local found=false;for id,amount in pairs(unified and economy.CashPacks or cfg.Products) do found=true;add('$'..amount,'Robux cash pack','BUY',function() Market:PromptProductPurchase(p,id) end) end;if not found then add('Coming soon','Products not configured','CLOSE',function() mode=nil;refresh() end) end end
end
button(panel,'Close','X',UDim2.fromOffset(32,30),UDim2.new(1,-42,0,10),steel,function() mode=nil;refresh() end)
for i,name in ipairs({'GARAGE',unified and 'SHOP' or 'CHAOS','CASH','RESET'}) do button(dock,name,name,UDim2.fromOffset(82,36),UDim2.fromOffset(8+(i-1)*87,9),(name=='CHAOS' or name=='SHOP') and Color3.fromRGB(146,67,40) or steel,function() if name=='RESET' then remote:FireServer('reset') elseif name=='SHOP' then mode=nil;refresh();local open=p:FindFirstChild('RoadRageOpenShop');if open then open:Fire() else flash('Shop is still loading...') end else if mode==name or (name=='GARAGE' and mode=='CAR PREVIEW') then mode=nil else mode=name end;refresh() end end) end
-- The party lobby hides this HUD, so its GARAGE button opens the book through this event.
local openGarage=Instance.new('BindableEvent');openGarage.Name='RoadRageOpenGarage';openGarage.Event:Connect(function() mode='GARAGE';refresh() end);openGarage.Parent=p
-- Server notices (streak, crates, challenges). The party lobby switches this HUD off, and the first
-- ones arrive right at join, so they wait here and show when the HUD is back. The book repeats a
-- notice over its own pages, because the toast is drawn underneath it.
local heldNotices,lastNotice,lastNoticeAt={},nil,0
local function notice(t)
 if type(t)~='string' then return end
 if not gui.Enabled then if #heldNotices<4 then table.insert(heldNotices,t) end;return end
 lastNotice,lastNoticeAt=t,os.clock();flash(t);garage.notice(t)
end
gui:GetPropertyChangedSignal('Enabled'):Connect(function()
 if not gui.Enabled then
  -- One that was cut off by the lobby opening is shown again afterwards.
  if lastNotice and os.clock()-lastNoticeAt<3 and #heldNotices<4 then table.insert(heldNotices,lastNotice) end
  lastNotice=nil;return
 end
 local list=heldNotices;heldNotices={}
 for i,t in ipairs(list) do task.delay(.5+(i-1)*3.2,notice,t) end
end)
remote.OnClientEvent:Connect(function(action,a,b,c,d,progress)
 if action=='state' then garage.state(a,b,c,progress);cash,owned,selected,hp=a,b,c,d;cashText.Text='$'..tostring(math.floor(cash));local spec=Catalog.byId[selected] or cfg.Cars[selected];local fraction=math.clamp(hp/spec.hp,0,1);carText.Text=string.upper(spec.label);healthText.Text='INTEGRITY  '..math.floor(fraction*100)..'%';healthBar.Size=UDim2.fromScale(fraction,1);healthBar.BackgroundColor3=fraction>.35 and green or red
 elseif action=='notice' then notice(a)
 elseif action=='impact' then shake=math.clamp(a*.025,0,2.5)
 elseif action=='nuke' then alert.Visible=true;task.spawn(function() for t=a,1,-1 do countdown.Text=string.format('%02d',t);task.wait(1) end;alert.Visible=false;shake=2 end)
 elseif action=='horn' then local q=Players:GetPlayerByUserId(a);local m=q and getCar(q);local ownCar=getCar(p);if m and ownCar and q~=p and (m.PrimaryPart.Position-ownCar.PrimaryPart.Position).Magnitude<100 then flash(q.DisplayName..' honked!') end end
end)
local keys={};local function drive(action,state) keys[action]=state==Enum.UserInputState.Begin or state==Enum.UserInputState.Change;return Enum.ContextActionResult.Sink end
for _,entry in ipairs({{'Forward',Enum.KeyCode.W,Enum.KeyCode.Up},{'Back',Enum.KeyCode.S,Enum.KeyCode.Down},{'Left',Enum.KeyCode.A,Enum.KeyCode.Left},{'Right',Enum.KeyCode.D,Enum.KeyCode.Right}}) do CAS:BindActionAtPriority(entry[1],drive,not UI.isTouch,3000,entry[2],entry[3]);CAS:SetTitle(entry[1],entry[1]) end
CAS:SetPosition('Forward',UDim2.new(0,70,1,-170));CAS:SetPosition('Back',UDim2.new(0,70,1,-90));CAS:SetPosition('Left',UDim2.new(0,0,1,-90));CAS:SetPosition('Right',UDim2.new(0,140,1,-90))
CAS:BindAction('RageHorn',function(_,state) if state==Enum.UserInputState.Begin then remote:FireServer('horn');flash('HONK!') end;return Enum.ContextActionResult.Sink end,false,Enum.KeyCode.H);CAS:SetTitle('RageHorn','HONK')
CAS:BindAction('RageCamera',function(_,state) if state==Enum.UserInputState.Begin then cameraMode=3-cameraMode end;return Enum.ContextActionResult.Sink end,false,Enum.KeyCode.C);CAS:SetTitle('RageCamera','CAM')
CAS:SetPosition('RageHorn',UDim2.new(1,-95,1,-185));CAS:SetPosition('RageCamera',UDim2.new(1,-160,1,-185))
CAS:BindActionAtPriority('NoJump',function() return Enum.ContextActionResult.Sink end,false,3000,Enum.PlayerActions.CharacterJump)
UIS.WindowFocusReleased:Connect(function() table.clear(keys) end)
local elapsed=0;Run.Heartbeat:Connect(function(dt) elapsed+=dt;if elapsed>=.08 then elapsed=0;remote:FireServer('input',(keys.Forward and 1 or 0)-(keys.Back and 1 or 0),(keys.Right and 1 or 0)-(keys.Left and 1 or 0)) end end)
local lastCar=nil;local cameraCF=nil
Run:BindToRenderStep('RageChaseCamera',Enum.RenderPriority.Camera.Value+1,function(dt)
 local cam=workspace.CurrentCamera;if not cam then return end;cam.CameraType=Enum.CameraType.Scriptable
 -- Riding along in a friend's car (add-on RideService sets RideIn): the camera follows their car.
 local ride=p:GetAttribute('RideIn');local host=type(ride)=='number' and Players:GetPlayerByUserId(ride) or nil;local car=getCar(p) or (host and getCar(host));respawn.Visible=not car;if not car then speedText.Text='000';lastCar=nil;return end
 local root=car.PrimaryPart;local v=root.AssemblyLinearVelocity;local speed=Vector3.new(v.X,0,v.Z).Magnitude;speedText.Text=string.format('%03d',math.floor(speed+.5))
 local dir=root.CFrame.LookVector;dir=Vector3.new(dir.X,0,dir.Z);dir=dir.Magnitude>.01 and dir.Unit or Vector3.new(0,0,-1)
 local focus=root.Position+Vector3.new(0,2.4,0)+dir*3
 local distance=cameraMode==1 and 15 or 23;local height=cameraMode==1 and 7 or 14
 local eye=root.Position-dir*distance+Vector3.new(0,height,0)
 -- The camera passes through cars (players' and NPC traffic): the traffic wall's rear car sits inside the boom.
 local ignore={vehicles};local addon=workspace:FindFirstChild('RoadRage');local traffic=(addon or workspace):FindFirstChild('TrafficCars');if traffic then table.insert(ignore,traffic) end;if p.Character then table.insert(ignore,p.Character) end
 local params=RaycastParams.new();params.FilterType=Enum.RaycastFilterType.Exclude;params.FilterDescendantsInstances=ignore;params.IgnoreWater=true
 local hit=workspace:Raycast(focus,eye-focus,params);if hit then eye=hit.Position+hit.Normal*.65 end
 if (eye-focus).Magnitude<1 then eye=focus+Vector3.new(0,3,0) end
 shake*=math.exp(-dt*7);eye+=Vector3.new(math.sin(os.clock()*49),math.cos(os.clock()*57),0)*shake*.18
 local goal=CFrame.lookAt(eye,focus);if lastCar~=car or not cameraCF then cameraCF=goal else cameraCF=cameraCF:Lerp(goal,1-math.exp(-dt*9)) end;lastCar=car;cam.CFrame=cameraCF;cam.Focus=CFrame.new(focus);cam.FieldOfView=cam.FieldOfView+((69+math.min(speed/12,8))-cam.FieldOfView)*math.min(dt*5,1)
end)
-- Simple layout (UI.Hud, shared with the RoadRage add-on's HUD): the dock becomes the menu bar on
-- the left, the dashboard a speed pill at the bottom, and the add-on's money pill shows this cash,
-- so the brand, the wallet and the controls hint step aside. Phones get big gas, brake and steering
-- buttons instead of ContextActionService's small ones. HONK and CAM never get CAS touch buttons: the
-- add-on's round HONK blows this horn and CAM is a menu tile on any touch screen.
local L=UI.Hud;local tile=L.menu.tile;local addon=require(RS.RoadRage:WaitForChild("Config"))
header.Visible=false;wallet.Visible=false;hint.Visible=false
-- The add-on's money pill shows this balance: a local attribute, it never leaves this client.
local function shareCash() p:SetAttribute('RoadRageHostCash',cash) end
cashText:GetPropertyChangedSignal('Text'):Connect(shareCash);shareCash()
-- Phones: two columns, so the menu stays clear of the steering buttons in the bottom-left corner.
local columns=L.menu.columns
dock.AnchorPoint=L.menu.anchor;dock.Position=L.menu.position;dock.Size=UDim2.fromOffset(columns*tile+(columns-1)*6+12,0);dock.AutomaticSize=Enum.AutomaticSize.Y
dock:FindFirstChildOfClass('UICorner').CornerRadius=UDim.new(0,UI.Radius.L);UI.padding(6).Parent=dock
UI.new('UIGridLayout',{CellSize=UDim2.fromOffset(tile,tile),CellPadding=UDim2.fromOffset(6,6),SortOrder=Enum.SortOrder.LayoutOrder,Parent=dock})
local function openShop() mode=nil;refresh();local open=p:FindFirstChild('RoadRageOpenShop');if open then open:Fire() else flash('Shop is still loading...') end end
if not unified then button(dock,'SHOP','SHOP',UDim2.fromOffset(tile,tile),UDim2.new(),T.Purple,openShop) end
if UIS.TouchEnabled then button(dock,'CAM','CAM',UDim2.fromOffset(tile,tile),UDim2.new(),steel,function() cameraMode=3-cameraMode end) end
local menu={{'GARAGE','🚗',steel},{'SHOP','💢',T.Purple,addon.Controls.Shop.Name},{'CHAOS','💥',T.Orange},{'CASH','💵',UI.darken(green,.4)},{'RESET','🔄',steel},{'CAM','📷',steel}}
for order,item in ipairs(menu) do local b=dock:FindFirstChild(item[1]);if b then UI.dressTile(b,tile,item[2],item[1],item[4]);b.LayoutOrder=order;b.BackgroundColor3=item[3] end end
-- Merged economy with no Robux cash packs set up yet: CASH would only say "Coming soon", so it goes.
if unified and next(economy.CashPacks or {})==nil then local b=dock:FindFirstChild('CASH');if b then b:Destroy() end end
-- Collapsible: a tab on the bar's edge slides it off the left of the screen and back. Computers start
-- open and phones tucked away (UI.Hud.menu.startOpen); the choice holds until you leave the game,
-- because this ScreenGui survives respawns.
local hs=L.menu.handle;local dockWidth=dock.Size.X.Offset;local menuBase=L.menu.position;local menuOpen=L.menu.startOpen
local handle=UI.button({Name='MenuToggle',Text='',AnchorPoint=L.menu.anchor,Size=UDim2.fromOffset(hs.X,hs.Y),BackgroundColor3=T.PanelLight,TextScaled=false,TextSize=16,Font=UI.Font,Parent=root})
local function placeMenu(open,instant)
 local dockGoal=UDim2.new(menuBase.X.Scale,open and menuBase.X.Offset or -(dockWidth+12),menuBase.Y.Scale,menuBase.Y.Offset)
 local handleGoal=UDim2.new(menuBase.X.Scale,open and menuBase.X.Offset+dockWidth+6 or L.margin,menuBase.Y.Scale,menuBase.Y.Offset)
 if instant then dock.Position=dockGoal;handle.Position=handleGoal else UI.tween(dock,UI.Motion.Base,{Position=dockGoal});UI.tween(handle,UI.Motion.Base,{Position=handleGoal}) end
 handle.Text=open and '◀' or '▶'
end
handle.Activated:Connect(function() menuOpen=not menuOpen;if not menuOpen and panel.Visible then mode=nil;refresh() end;placeMenu(menuOpen) end)
placeMenu(menuOpen,true)
panel.Position=UDim2.new(0,L.margin+dockWidth+6+hs.X+8,.5,-187)
toast.Position=UDim2.new(.5,-190,0,L.notice)
local sp=L.speed.size;local small=UI.isTouch
dash.AnchorPoint=L.speed.anchor;dash.Position=L.speed.position;dash.Size=UDim2.fromOffset(sp.X,sp.Y);dash:FindFirstChildOfClass('UICorner').CornerRadius=UDim.new(1,0)
local right=small and 80 or 98;local barWidth=sp.X-right-18
speedText.Position=UDim2.fromOffset(small and 14 or 18,0);speedText.Size=UDim2.new(0,right-20,1,0);speedText.TextSize=small and 28 or 36;speedText.Font=UI.NumberFont
local unit=dash:FindFirstChild('Unit');if unit then unit.Position=UDim2.fromOffset(right,small and 6 or 8);unit.Size=UDim2.fromOffset(barWidth,small and 10 or 12);unit.TextSize=small and 9 or 10 end
carText.Position=UDim2.fromOffset(right,small and 15 or 19);carText.Size=UDim2.fromOffset(barWidth,small and 15 or 18);carText.TextSize=small and 12 or 14;carText.TextTruncate=Enum.TextTruncate.AtEnd
healthText.Visible=false;healthBg.Position=UDim2.fromOffset(right,small and 33 or 40);healthBg.Size=UDim2.fromOffset(barWidth,5)
if UI.isTouch then
 -- Hold to drive: each button keeps its key down until that same touch ends, wherever the finger goes.
 local function pedal(slot,name,icon,action,color)
  local a=UI.tile({name=name,icon=icon,caption=name,color=color,size=slot.size.X,anchor=slot.anchor,position=slot.position,parent=root})
  local b=a.button;b.Size=UDim2.fromOffset(slot.size.X,slot.size.Y);b.AutoButtonColor=false;b.BackgroundTransparency=.15
  local held=nil
  b.InputBegan:Connect(function(input)
   if input.UserInputType~=Enum.UserInputType.Touch and input.UserInputType~=Enum.UserInputType.MouseButton1 then return end
   held=input;keys[action]=true;b.BackgroundTransparency=0
   local c;c=input:GetPropertyChangedSignal('UserInputState'):Connect(function()
    if input.UserInputState==Enum.UserInputState.End or input.UserInputState==Enum.UserInputState.Cancel then c:Disconnect();if held==input then held=nil;keys[action]=false;b.BackgroundTransparency=.15 end end
   end)
  end)
 end
 pedal(L.gas,'GAS','▲','Forward',UI.darken(green,.35));pedal(L.brake,'BRAKE','▼','Back',UI.darken(red,.3))
 pedal(L.left,'LEFT','◀','Left',steel);pedal(L.right,'RIGHT','▶','Right',steel)
end
remote:FireServer('sync')
