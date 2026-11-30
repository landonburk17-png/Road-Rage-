--[[ Showroom behind the host's GARAGE button. One 3D preview at a time, using the actual
	body builder. Catalog rules describe the controls; only host state marks a car owned. ]]
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UI = require(script.Parent.UI)
local Catalog = require(RS.RoadRage.CarCatalog)
local Body = require(RS.RoadRage.CarBody)
local C = UI.Colors
local GarageView = {}

local function timeLabel(seconds)
	return string.format("%d:%02d", math.floor(seconds / 60), math.floor(seconds % 60))
end

function GarageView.new(gui, legacy, request, onClose)
	local entries = {}
	local function add(id, spec, collection)
		table.insert(entries, { id = id, spec = spec, collection = collection })
	end
	for _, car in Catalog.order do add(car.id, car, true) end
	for _, id in {"Starter", "Mini", "Truck", "Sport", "Tank"} do
		if legacy[id] then add(id, legacy[id], false) end
	end
	local layer = UI.new("ScreenGui", { Name = "RoadRageGarage", ResetOnSpawn = false,
		DisplayOrder = gui.DisplayOrder + 20, Parent = gui.Parent })
	local panel = UI.new("Frame", { Name = "CollectionGarage", Size = UDim2.fromOffset(540, 360),
		AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		BackgroundColor3 = C.Ink, Visible = false, Active = true, Parent = layer }, { UI.corner(16) })
	UI.panel(panel, C.Good)
	local scale = UI.new("UIScale", { Parent = panel })
	local function label(x, y, w, h, fontSize, color, font)
		return UI.label({ Size = UDim2.fromOffset(w,h), Position = UDim2.fromOffset(x,y),
			TextXAlignment = Enum.TextXAlignment.Left, TextScaled = false, TextSize = fontSize,
			Text = "", Font = font or UI.Font, TextColor3 = color, Parent = panel })
	end
	local function button(name, caption, x, y, w, h, color, callback)
		local b = UI.button({ Name = name, Text = caption, TextSize = 15, TextScaled = false,
			Size = UDim2.fromOffset(w,h), Position = UDim2.fromOffset(x,y),
			BackgroundColor3 = color, Parent = panel })
		b.Activated:Connect(callback)
		return b
	end
	label(18,9,180,27,18,C.Text).Text = "GARAGE"
	local counter = label(174,9,300,27,13,C.Muted,UI.BodyFont)
	button("Back","BACK",456,7,70,31,C.PanelLight,onClose)
	local viewport = UI.new("ViewportFrame", { Position = UDim2.fromOffset(14,44),
		Size = UDim2.fromOffset(512,170), BackgroundColor3 = C.Panel, BorderSizePixel = 0,
		Ambient = Color3.fromRGB(183,194,218), LightColor = Color3.fromRGB(255,245,224),
		LightDirection = Vector3.new(-1,-1,-0.6), Parent = panel }, { UI.corner(10) })
	local camera = Instance.new("Camera")
	camera.FieldOfView = 34
	camera.Parent = viewport
	viewport.CurrentCamera = camera
	local name = label(18,222,325,34,25,C.Text)
	local stats = label(348,224,176,30,13,C.Muted)
	stats.TextXAlignment = Enum.TextXAlignment.Right
	local status = label(18,259,506,23,14,C.Muted,UI.BodyFont)
	local track = UI.new("Frame", { Position = UDim2.fromOffset(18,286), Size = UDim2.fromOffset(504,5),
		BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = panel }, { UI.corner(3) })
	local fill = UI.new("Frame", { Size = UDim2.fromScale(0,1), BackgroundColor3 = C.Good,
		BorderSizePixel = 0, Parent = track }, { UI.corner(3) })
	local index, model, angle = 1, nil, 0
	local rows = {}
	local state, selected, oldOwned, cash, received = nil, nil, {}, 0, 0
	local primary, pass
	local function owned(entry)
		if entry.collection then return state and state.owned[entry.id] == true end
		return oldOwned[entry.id] == true
	end
	local function rowStatus(e)
		if selected == e.id and owned(e) then return "Equipped" end
		if owned(e) then return "Owned" end
		local car = e.spec
		if not e.collection then return string.format("$%d", car.price) end
		local passOn = car.passId and car.passId > 0
		if car.minutes then
			return string.format("%d min playtime", car.minutes) .. (if passOn then " or game pass" else "")
		end
		return if passOn then "Game pass" else "Currently unavailable"
	end
	local function update()
		local e = entries[index]
		local car = e.spec
		local has = owned(e)
		local active = selected == e.id
		local seconds = if state then state.seconds + math.floor(os.clock() - received) else 0
		local goal = if e.collection and car.minutes then car.minutes * 60 else nil
		local passOn = e.collection and car.passId ~= nil and car.passId > 0
		track.Visible = goal ~= nil and not has and state ~= nil
		fill.Size = UDim2.fromScale(if goal and goal > 0 then math.clamp(seconds/goal,0,1) else 1,1)
		if not state then
			status.Text = "Loading your garage…"
		elseif has then
			status.Text = if active then "Your current ride" else "In your collection"
		elseif goal then
			status.Text = string.format("Playtime  %s / %s", timeLabel(math.min(seconds,goal)), timeLabel(goal))
		elseif e.collection then
			status.Text = if passOn then "Available with a game pass" else "Currently unavailable"
		else
			status.Text = string.format("Garage cash  $%d / $%d", cash, car.price)
		end
		if state and state.temporary then status.Text ..= "   ·   Garage progress is session-only" end
		primary.Visible = has == true or not e.collection
		primary.Text = if active then "EQUIPPED" elseif has or e.collection then "DRIVE" else "$" .. tostring(car.price)
		primary.BackgroundColor3 = if active then C.PanelLight else C.Blue
		pass.Visible = state ~= nil and not has and passOn == true
	end
	local function display()
		if model then model:Destroy() end
		local e = entries[index]
		model = Instance.new("Model")
		if e.collection then Body.build(model, e.spec) else Body.buildLegacy(model, e.id, e.spec) end
		model.Parent = viewport
		name.Text = e.spec.label
		stats.Text = string.format("%d SPEED   /   %d HP",e.spec.speed,e.spec.hp)
		counter.Text = string.format("%02d / %02d   ·   %s",index,#entries,if e.collection then "COLLECTION" else "ORIGINALS")
		angle = 0.65
		update()
	end
	button("Previous","‹",18,305,48,40,C.PanelLight,function()
		index = (index-2) % #entries + 1
		display()
	end)
	button("Next","›",76,305,48,40,C.PanelLight,function()
		index = index % #entries + 1
		display()
	end)
	primary = button("Drive","DRIVE",344,305,178,40,C.Blue,function()
		local e = entries[index]
		if state and selected ~= e.id and (owned(e) or not e.collection) then request("buyCar",e.id) end
	end)
	pass = button("Pass","VIEW ROBUX PASS",344,305,178,40,C.Purple,function()
		local e = entries[index]
		if state and not owned(e) then request("carPass",e.id) end
	end)
	local render
	local view = {}
	function view.clearList()
		table.clear(rows)
	end
	function view.populateList(add, inspect)
		view.clearList()
		for position, entry in entries do
			local details = add(entry.spec.label, rowStatus(entry), "VIEW", function()
				inspect(position)
			end, position)
			rows[position] = details
		end
		return #entries
	end
	function view.state(legacyCash, legacyOwned, equipped, progress)
		cash, oldOwned, selected, state, received = legacyCash, legacyOwned, equipped, progress, os.clock()
		for position, details in rows do
			details.Text = rowStatus(entries[position])
		end
		if panel.Visible then update() end
	end
	function view.visible(visible, position)
		if panel.Visible == visible then return end
		panel.Visible = visible
		if render then render:Disconnect(); render = nil end
		if not visible then
			if model then model:Destroy(); model = nil end
			return
		end
		index = position or index
		display()
		local lastTick = -1
		render = RunService.RenderStepped:Connect(function(dt)
			local cam = workspace.CurrentCamera
			if cam then
				scale.Scale = math.clamp(math.min((cam.ViewportSize.X-24)/540,(cam.ViewportSize.Y-58)/360),0.35,1.12)
			end
			angle += dt * 0.19
			local focus = Vector3.new(0,0.85,0)
			local distance = (entries[index].spec.length or Body.legacyLength(entries[index].id)) * 1.26
			camera.CFrame = CFrame.lookAt(focus + Vector3.new(math.sin(angle)*distance, distance*0.42,-math.cos(angle)*distance),focus)
			local tick = math.floor(os.clock())
			if tick ~= lastTick then
				lastTick = tick
				update()
			end
		end)
	end
	return view
end

return GarageView
