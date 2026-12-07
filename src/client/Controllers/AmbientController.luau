--[[
	AmbientController: things moving around the jam, built and animated on this device only
	(Config.World, "Ambient life"). Nothing here touches the server or the network, and nothing has
	collisions: it's all scenery.

	  - Planes cross the sky now and then, with contrails and blinking lights at night.
	  - A news helicopter circles over the jam near you, rotor spinning, spotlight on at night.
	  - Flocks of birds fly over.
	  - Commuter trains run along the rail line WorldBuilder laid beside the jam (TrainPath), and
	    blow the horn if Config.Sounds.TrainHorn is set. They're faster than you. That's the joke.
	  - Boats go up and down the river (RiverA / RiverB).
	  - People walk the city sidewalks while you're near downtown or uptown (Sidewalks; the boxes
	    DowntownMin/Max and UptownMin/Max).

	Only runs while the camera is over the map (MapMin / MapMax), so the party lobby stays quiet.
	Phones and low graphics settings get about half as much.
]]

local Lighting = game:GetService("Lighting")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Sfx = require(Shared:WaitForChild("Sfx"))

local AmbientController = {}

local W = Config.World
local camera = workspace.CurrentCamera
local rng = Random.new()

local data: Instance? = nil
local folder: Folder? = nil
local share = 1 -- 0.5 on phones / low graphics

local WHITE = Color3.fromRGB(240, 240, 238)
local DARK = Color3.fromRGB(45, 48, 55)

local function newPart(parent: Instance, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, shape: Enum.PartType?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	if shape then
		p.Shape = shape
	end
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.Parent = parent
	return p
end

local function newModel(name: string, parent: Instance?): Model
	local m = Instance.new("Model")
	m.Name = name
	m.Parent = parent
	return m
end

local function night(): boolean
	return Lighting:GetAttribute("RoadRageNight") == true
end

local function overMap(): boolean
	local minV, maxV = data and data:GetAttribute("MapMin"), data and data:GetAttribute("MapMax")
	if typeof(minV) ~= "Vector3" or typeof(maxV) ~= "Vector3" then
		return false
	end
	local p = camera.CFrame.Position
	return p.X > minV.X - 400 and p.X < maxV.X + 400 and p.Z > minV.Z - 400 and p.Z < maxV.Z + 400
end

local function groundY(): number
	local minV = data and data:GetAttribute("MapMin")
	return if typeof(minV) == "Vector3" then minV.Y else 0
end

-- A path of points with cumulative distances, and a sampler.
local function makePath(points: { Vector3 })
	local cum = { 0 }
	for i = 2, #points do
		cum[i] = cum[i - 1] + (points[i] - points[i - 1]).Magnitude
	end
	return { points = points, cum = cum, length = cum[#cum] }
end

local function samplePath(path, s: number): (Vector3, Vector3)
	local points, cum = path.points, path.cum
	s = math.clamp(s, 0, path.length)
	local lo, hi = 1, #points
	while hi - lo > 1 do
		local mid = (lo + hi) // 2
		if cum[mid] <= s then
			lo = mid
		else
			hi = mid
		end
	end
	local a, b = points[lo], points[hi]
	local span = cum[hi] - cum[lo]
	local t = if span > 0 then (s - cum[lo]) / span else 0
	local dir = (b - a)
	return a:Lerp(b, t), if dir.Magnitude > 1e-3 then dir.Unit else Vector3.zAxis
end

local function parsePoints(text: any): { Vector3 }
	local list = {}
	if typeof(text) ~= "string" then
		return list
	end
	for chunk in string.gmatch(text, "[^;]+") do
		local x, y, z = string.match(chunk, "^(%-?[%d%.]+),(%-?[%d%.]+),(%-?[%d%.]+)$")
		if x then
			table.insert(list, Vector3.new(tonumber(x) :: number, tonumber(y) :: number, tonumber(z) :: number))
		end
	end
	return list
end

local function blinkLight(parent: Instance, name: string, cframe: CFrame, color: Color3): Part
	local p = newPart(parent, name, Vector3.new(0.8, 0.8, 0.8), cframe, color, Enum.Material.Neon)
	return p
end

--------------------------------------------------------------------------------------------------
-- Planes
--------------------------------------------------------------------------------------------------

local function buildPlane(): (Model, { BasePart })
	local m = newModel("Plane")
	local body = newPart(m, "Body", Vector3.new(44, 5.5, 5.5), CFrame.Angles(0, math.rad(90), 0), WHITE, Enum.Material.SmoothPlastic, Enum.PartType.Cylinder)
	newPart(m, "Nose", Vector3.new(5.5, 5.5, 5.5), CFrame.new(0, 0, -22), WHITE, nil, Enum.PartType.Ball)
	newPart(m, "Stripe", Vector3.new(5.7, 1, 40), CFrame.new(0, 0.6, 0), Color3.fromRGB(200, 60, 50))
	newPart(m, "Wings", Vector3.new(42, 0.8, 7), CFrame.new(0, -1, 2), WHITE)
	newPart(m, "Fin", Vector3.new(0.8, 8, 6), CFrame.new(0, 5, 19), Color3.fromRGB(200, 60, 50))
	newPart(m, "Tailplane", Vector3.new(14, 0.6, 4), CFrame.new(0, 1, 20), WHITE)
	local lights = {
		blinkLight(m, "NavRed", CFrame.new(-21, -1, 2), Color3.fromRGB(255, 40, 40)),
		blinkLight(m, "NavGreen", CFrame.new(21, -1, 2), Color3.fromRGB(40, 255, 80)),
	}
	-- Contrails from both wing engines.
	-- The body is a cylinder, so its own X axis runs nose to tail (+X = nose) and Z along the wings.
	for _, z in { -10, 10 } do
		local a0 = Instance.new("Attachment")
		a0.Position = Vector3.new(-3, -1.6, z)
		a0.Parent = body
		local a1 = Instance.new("Attachment")
		a1.Position = Vector3.new(-3, -0.6, z)
		a1.Parent = body
		local trail = Instance.new("Trail")
		trail.Attachment0, trail.Attachment1 = a0, a1
		trail.Lifetime = 9
		trail.WidthScale = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 4) })
		trail.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.3), NumberSequenceKeypoint.new(1, 1) })
		trail.Color = ColorSequence.new(WHITE)
		trail.LightInfluence = 1
		trail.FaceCamera = true
		trail.Parent = body
	end
	m.PrimaryPart = body
	-- Cylinder parts lie along X; the body was turned so the plane flies along -Z.
	body.CFrame = CFrame.Angles(0, math.rad(90), 0)
	return m, lights
end

local function flyPlane()
	local origin = camera.CFrame.Position
	local heading = rng:NextNumber(0, math.pi * 2)
	local dir = Vector3.new(math.sin(heading), 0, math.cos(heading))
	local side = dir:Cross(Vector3.yAxis)
	local altitude = groundY() + rng:NextNumber(380, 560)
	local from = Vector3.new(origin.X, altitude, origin.Z) - dir * 2000 + side * rng:NextNumber(-500, 500)
	local m, lights = buildPlane()
	local offsetModel = m:GetPivot()
	-- Move it to its start before it's parented, or its trails would draw a streak from (0, 0, 0).
	m:PivotTo(CFrame.lookAt(from, from + dir) * offsetModel.Rotation)
	m.Parent = folder
	local speed = rng:NextNumber(130, 170)
	local started = os.clock()
	local duration = 4000 / speed
	local connection
	connection = RunService.Heartbeat:Connect(function()
		local t = os.clock() - started
		if t > duration or not m.Parent then
			connection:Disconnect()
			m:Destroy()
			return
		end
		local position = from + dir * speed * t
		m:PivotTo(CFrame.lookAt(position, position + dir) * offsetModel.Rotation)
		local on = night() and (math.floor(t * 1.5) % 2 == 0)
		for _, light in lights do
			light.Transparency = if on or not night() then 0 else 0.8
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- News helicopter
--------------------------------------------------------------------------------------------------

local function buildHelicopter()
	local m = newModel("NewsHelicopter")
	local cabin = newPart(m, "Cabin", Vector3.new(6, 5.5, 11), CFrame.new(), Color3.fromRGB(30, 90, 170))
	newPart(m, "Glass", Vector3.new(5.6, 3.6, 3), CFrame.new(0, 0.6, -5), Color3.fromRGB(40, 50, 70), Enum.Material.Glass)
	newPart(m, "Boom", Vector3.new(1.4, 1.4, 14), CFrame.new(0, 1, 12), Color3.fromRGB(30, 90, 170))
	newPart(m, "TailFin", Vector3.new(0.5, 4, 2.5), CFrame.new(0.6, 2.6, 18.5), WHITE)
	for _, x in { -2.6, 2.6 } do
		newPart(m, "Skid", Vector3.new(0.5, 0.5, 11), CFrame.new(x, -3.6, 0), DARK)
	end
	local label = newPart(m, "Label", Vector3.new(0.2, 2, 6), CFrame.new(3.05, 0, 1), Color3.fromRGB(30, 90, 170))
	for _, face in { Enum.NormalId.Right, Enum.NormalId.Left } do
		local gui = Instance.new("SurfaceGui")
		gui.Face = face
		gui.LightInfluence = 0
		gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		gui.PixelsPerStud = 30
		local text = Instance.new("TextLabel")
		text.Size = UDim2.fromScale(1, 1)
		text.BackgroundTransparency = 1
		text.Font = Enum.Font.FredokaOne
		text.TextScaled = true
		text.TextColor3 = WHITE
		text.Text = "NEWS 7"
		text.Parent = gui
		gui.Parent = label
	end
	local rotor = newPart(m, "Rotor", Vector3.new(30, 0.25, 1.4), CFrame.new(0, 3.6, 0), DARK)
	local rotor2 = newPart(m, "Rotor2", Vector3.new(1.4, 0.25, 30), CFrame.new(0, 3.6, 0), DARK)
	local tailRotor = newPart(m, "TailRotor", Vector3.new(0.25, 5, 0.8), CFrame.new(1, 2.6, 19), DARK)
	-- Roblox lights reach at most 120 studs and the chopper flies higher than that, so its spotlight
	-- rides on an invisible carrier 50 studs over the road under it (moved with it each frame).
	local carrier = newPart(m, "SpotCarrier", Vector3.new(0.2, 0.2, 0.2), CFrame.new(), DARK)
	carrier.Transparency = 1
	local spot = Instance.new("SpotLight")
	spot.Face = Enum.NormalId.Bottom
	spot.Angle = 50
	spot.Range = 70
	spot.Brightness = 4
	spot.Color = Color3.fromRGB(240, 245, 255)
	spot.Shadows = false
	spot.Enabled = false
	spot.Parent = carrier
	local beacon = blinkLight(m, "Beacon", CFrame.new(0, -2.9, 0), Color3.fromRGB(255, 40, 40))
	m.PrimaryPart = cabin
	return m, rotor, rotor2, tailRotor, spot, beacon, carrier
end

local function runHelicopter()
	-- Built at the origin and left unparented: the Heartbeat below parents it in the same step that
	-- moves it, so it's never drawn at (0, 0, 0).
	local m, rotor, rotor2, tailRotor, spot, beacon, carrier = buildHelicopter()
	local centre = camera.CFrame.Position
	local angle = 0
	local rotorAngle = 0
	RunService.Heartbeat:Connect(function(dt)
		local show = overMap()
		if not show then
			if m.Parent then
				m.Parent = nil
			end
			return
		end
		if not m.Parent then
			m.Parent = folder
		end
		-- Drift the circle's centre after the camera, a little ahead of it, so the chopper hangs over
		-- the stretch of jam you're in without chasing every twitch. After a jump (out of the lobby, a
		-- teleport) it just appears there instead of streaking across the sky.
		local cf = camera.CFrame
		local focus = cf.Position + Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z) * 60
		if (Vector3.new(focus.X, 0, focus.Z) - Vector3.new(centre.X, 0, centre.Z)).Magnitude > 400 then
			centre = focus
		end
		centre = centre:Lerp(focus, math.min(1, dt * 0.15))
		angle += dt * 0.11
		local radius = 110
		-- High enough to clear downtown's towers, the wind farm and the radio mast.
		local position = Vector3.new(centre.X + math.cos(angle) * radius, groundY() + 170, centre.Z + math.sin(angle) * radius)
		local tangent = Vector3.new(-math.sin(angle), 0, math.cos(angle))
		local body = CFrame.lookAt(position, position + tangent) * CFrame.Angles(math.rad(-6), 0, math.rad(9))
		m:PivotTo(body)
		rotorAngle += dt * 28
		local hub = body * CFrame.new(0, 3.6, 0) * CFrame.Angles(0, rotorAngle, 0)
		rotor.CFrame = hub
		rotor2.CFrame = hub
		tailRotor.CFrame = body * CFrame.new(1, 2.6, 19) * CFrame.Angles(rotorAngle * 1.5, 0, 0)
		local isNight = night()
		spot.Enabled = isNight
		carrier.CFrame = CFrame.new(position.X, groundY() + 50, position.Z)
		beacon.Transparency = if math.floor(os.clock() * 1.4) % 2 == 0 then 0 else 0.85
	end)
end

--------------------------------------------------------------------------------------------------
-- Birds
--------------------------------------------------------------------------------------------------

local function runBirds(count: number)
	for _ = 1, count do
		-- Unparented until the Heartbeat places it (see runHelicopter).
		local m = newModel("Birds")
		local birds = {}
		for k = 1, rng:NextInteger(5, 9) do
			local left = newPart(m, "Wing", Vector3.new(1.4, 0.15, 0.6), CFrame.new(), DARK)
			local right = newPart(m, "Wing", Vector3.new(1.4, 0.15, 0.6), CFrame.new(), DARK)
			-- V formation offsets.
			local row = math.ceil(k / 2)
			local side = if k % 2 == 0 then 1 else -1
			table.insert(birds, { left = left, right = right, offset = Vector3.new(side * row * 3, rng:NextNumber(-1, 1), row * 3), phase = rng:NextNumber(0, 6) })
		end
		local position, dir, speed = Vector3.zero, Vector3.zAxis, 28
		local function respawn()
			local origin = camera.CFrame.Position
			local heading = rng:NextNumber(0, math.pi * 2)
			dir = Vector3.new(math.sin(heading), 0, math.cos(heading))
			position = Vector3.new(origin.X, groundY() + rng:NextNumber(45, 90), origin.Z) - dir * 500 + dir:Cross(Vector3.yAxis) * rng:NextNumber(-180, 180)
			speed = rng:NextNumber(22, 34)
		end
		respawn()
		local frame = 0
		RunService.Heartbeat:Connect(function(dt)
			frame += 1
			if frame % 2 == 1 then
				return
			end
			-- Not over the party lobby or anywhere off the map.
			if not overMap() then
				if m.Parent then
					m.Parent = nil
				end
				return
			elseif not m.Parent then
				m.Parent = folder
				respawn()
			end
			position += dir * speed * dt * 2
			if (position - camera.CFrame.Position).Magnitude > 650 then
				respawn()
			end
			local base = CFrame.lookAt(position, position + dir)
			local now = os.clock()
			for _, bird in birds do
				local flap = math.sin(now * 9 + bird.phase) * 0.6
				local body = base * CFrame.new(bird.offset)
				bird.left.CFrame = body * CFrame.Angles(0, 0, flap) * CFrame.new(-0.7, 0, 0)
				bird.right.CFrame = body * CFrame.Angles(0, 0, -flap) * CFrame.new(0.7, 0, 0)
			end
		end)
	end
end

--------------------------------------------------------------------------------------------------
-- Commuter trains
--------------------------------------------------------------------------------------------------

local function buildTrain(cars: number): { Model }
	local list = {}
	for k = 1, cars do
		local m = newModel("TrainCar")
		local body = newPart(m, "Body", Vector3.new(8, 8.5, 25), CFrame.new(0, 4.25, 0), Color3.fromRGB(215, 218, 222), Enum.Material.Metal)
		newPart(m, "Stripe", Vector3.new(8.2, 1.2, 25.2), CFrame.new(0, 3, 0), Color3.fromRGB(40, 110, 200))
		local windows = newPart(m, "Windows", Vector3.new(8.15, 2.4, 22), CFrame.new(0, 6, 0), Color3.fromRGB(40, 50, 65), Enum.Material.Glass)
		newPart(m, "Roof", Vector3.new(7.4, 0.8, 24), CFrame.new(0, 8.9, 0), Color3.fromRGB(150, 152, 158), Enum.Material.Metal)
		if k == 1 then
			newPart(m, "Front", Vector3.new(7.8, 6, 0.4), CFrame.new(0, 5, -12.6), Color3.fromRGB(240, 200, 40))
			local lamp = newPart(m, "Headlight", Vector3.new(2, 1, 0.3), CFrame.new(0, 2.5, -12.8), Color3.fromRGB(255, 245, 210), Enum.Material.Neon)
			local light = Instance.new("SpotLight")
			light.Face = Enum.NormalId.Front
			light.Range = 60
			light.Angle = 50
			light.Brightness = 3
			light.Name = "Beam"
			light.Enabled = false -- the Heartbeat turns it on at night
			light.Parent = lamp
		end
		m.PrimaryPart = body
		m:SetAttribute("WindowsDay", windows.Color)
		table.insert(list, m)
	end
	return list
end

local function runTrains()
	local points = parsePoints(data and data:GetAttribute("TrainPath"))
	if #points < 2 then
		return
	end
	local path = makePath(points)
	local carGap = 26.5
	task.spawn(function()
		while true do
			task.wait(rng:NextNumber(W.TrainEvery[1], W.TrainEvery[2]))
			local near = false
			local origin = camera.CFrame.Position
			for i = 1, #points, 5 do
				if (points[i] - origin).Magnitude < 1500 then
					near = true
					break
				end
			end
			if near and overMap() then
				local cars = buildTrain(rng:NextInteger(4, 6))
				local trainFolder = newModel("Train", folder)
				-- Cars stay unparented until the Heartbeat places them on the track (they're built at
				-- the origin, which is in view of the jam).
				for _, car in cars do
					if night() then
						local windows = car:FindFirstChild("Windows")
						if windows and windows:IsA("BasePart") then
							windows.Material = Enum.Material.Neon
							windows.Color = Color3.fromRGB(255, 230, 170)
						end
					end
				end
				local reverse = rng:NextNumber() < 0.5
				local started = os.clock()
				local honked = false
				local connection
				connection = RunService.Heartbeat:Connect(function()
					local head = (os.clock() - started) * W.TrainSpeed - 20
					if head - #cars * carGap > path.length + 20 or not trainFolder.Parent then
						connection:Disconnect()
						trainFolder:Destroy()
						return
					end
					for k, car in cars do
						local s = head - (k - 1) * carGap
						local visible = s >= 0 and s <= path.length
						local along = if reverse then path.length - s else s
						if visible then
							local position, dir = samplePath(path, along)
							if reverse then
								dir = -dir
							end
							-- The pivot is the body's centre, 4.25 studs above the rail top.
							car:PivotTo(CFrame.lookAt(position, position + dir) * CFrame.new(0, 4.25, 0))
							if car.Parent ~= trainFolder then
								car.Parent = trainFolder
							end
						elseif car.Parent then
							car.Parent = nil
						end
					end
					local headlight = cars[1]:FindFirstChild("Headlight", true)
					local beam = headlight and headlight:FindFirstChild("Beam")
					if beam then
						(beam :: SpotLight).Enabled = night()
					end
					if not honked and Config.Sounds.TrainHorn ~= "" and head > 0 then
						honked = true
						local sound = Instance.new("Sound")
						sound.SoundId = Config.Sounds.TrainHorn
						sound.Volume = 0.6
						sound.RollOffMaxDistance = 600
						sound.SoundGroup = Sfx.group("ambience") -- the player's SOUND settings
						sound.Parent = cars[1].PrimaryPart
						sound:Play()
					end
				end)
			end
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Boats
--------------------------------------------------------------------------------------------------

local function runBoats(count: number)
	local a, b = data and data:GetAttribute("RiverA"), data and data:GetAttribute("RiverB")
	local width = data and data:GetAttribute("RiverWidth")
	if typeof(a) ~= "Vector3" or typeof(b) ~= "Vector3" or typeof(width) ~= "number" then
		return
	end
	local along = Vector3.new(b.X - a.X, 0, b.Z - a.Z)
	if along.Magnitude < 50 then
		return
	end
	local length = along.Magnitude
	along = along.Unit
	local across = along:Cross(Vector3.yAxis)
	local boats = {}
	for _ = 1, count do
		-- Built unparented: it is placed on the river on the first frame, then parented, so the
		-- wake trail does not streak from the world origin to the river.
		local m = newModel("Boat")
		local hullColor = if rng:NextNumber() < 0.5 then WHITE else Color3.fromRGB(190, 60, 50)
		local hull = newPart(m, "Hull", Vector3.new(6, 2.4, 16), CFrame.new(), hullColor)
		newPart(m, "Bow", Vector3.new(4.2, 2.4, 4.2), CFrame.new(0, 0, -8) * CFrame.Angles(0, math.rad(45), 0), hullColor)
		newPart(m, "Cabin", Vector3.new(4.2, 3, 6), CFrame.new(0, 2.6, 2), WHITE)
		newPart(m, "Glass", Vector3.new(4.3, 1.2, 5), CFrame.new(0, 3, 1.6), Color3.fromRGB(40, 50, 65), Enum.Material.Glass)
		local a0 = Instance.new("Attachment")
		a0.Position = Vector3.new(-2.6, -1, 8)
		a0.Parent = hull
		local a1 = Instance.new("Attachment")
		a1.Position = Vector3.new(2.6, -1, 8)
		a1.Parent = hull
		local wake = Instance.new("Trail")
		wake.Attachment0, wake.Attachment1 = a0, a1
		wake.Lifetime = 3
		wake.Color = ColorSequence.new(WHITE)
		wake.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.3), NumberSequenceKeypoint.new(1, 1) })
		wake.WidthScale = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 2.5) })
		wake.Parent = hull
		m.PrimaryPart = hull
		table.insert(boats, {
			model = m,
			wake = wake,
			s = rng:NextNumber(0, length),
			dir = if rng:NextNumber() < 0.5 then 1 else -1,
			lane = rng:NextNumber(-0.25, 0.25) * width,
			speed = rng:NextNumber(7, 13),
			phase = rng:NextNumber(0, 6),
		})
	end
	local frame = 0
	RunService.Heartbeat:Connect(function(dt)
		frame += 1
		if frame % 2 == 1 then
			return
		end
		local waterY = data and data:GetAttribute("RiverY")
		local y = if typeof(waterY) == "number" then waterY else a.Y
		local origin = camera.CFrame.Position
		local mid = (a + b) / 2
		if (Vector3.new(mid.X, origin.Y, mid.Z) - origin).Magnitude > length / 2 + 1500 then
			return
		end
		local now = os.clock()
		for _, boat in boats do
			boat.s += boat.dir * boat.speed * dt * 2
			if boat.s > length - 20 or boat.s < 20 then
				boat.dir = -boat.dir
				boat.s = math.clamp(boat.s, 20, length - 20)
			end
			local position = a + along * boat.s + across * boat.lane
			position = Vector3.new(position.X, y + 0.9 + math.sin(now * 1.6 + boat.phase) * 0.25, position.Z)
			local forward = along * boat.dir
			boat.model:PivotTo(CFrame.lookAt(position, position + forward) * CFrame.Angles(math.sin(now * 1.3 + boat.phase) * 0.03, 0, math.sin(now + boat.phase) * 0.04))
			if boat.model.Parent ~= folder then
				boat.model.Parent = folder
				boat.wake:Clear()
			end
		end
	end)
end

--------------------------------------------------------------------------------------------------
-- Pedestrians
--------------------------------------------------------------------------------------------------

local SHIRTS = {
	Color3.fromRGB(220, 70, 60),
	Color3.fromRGB(60, 120, 210),
	Color3.fromRGB(240, 190, 60),
	Color3.fromRGB(80, 170, 100),
	Color3.fromRGB(230, 230, 230),
	Color3.fromRGB(150, 90, 190),
	Color3.fromRGB(40, 40, 45),
}
local SKIN = {
	Color3.fromRGB(255, 220, 180),
	Color3.fromRGB(230, 180, 140),
	Color3.fromRGB(180, 130, 90),
	Color3.fromRGB(120, 80, 55),
}

local function runPedestrians(count: number)
	local segments = {}
	local text = data and data:GetAttribute("Sidewalks")
	if typeof(text) ~= "string" then
		return
	end
	for chunk in string.gmatch(text, "[^;]+") do
		local n = {}
		for value in string.gmatch(chunk, "[^,]+") do
			table.insert(n, tonumber(value))
		end
		if #n == 6 then
			table.insert(segments, { Vector3.new(n[1], n[2], n[3]), Vector3.new(n[4], n[5], n[6]) })
		end
	end
	if #segments == 0 then
		return
	end
	-- Every city's box, with the walks that belong to it. Sidewalks holds both cities' walks, and the
	-- cities are 1,000+ studs apart, so only one is ever in view: the whole crowd walks in that one
	-- (it moves over when the camera reaches the other), instead of most of it walking out of sight.
	local cities = {}
	for _, prefix in { "Downtown", "Uptown" } do
		local minV, maxV = data and data:GetAttribute(prefix .. "Min"), data and data:GetAttribute(prefix .. "Max")
		if typeof(minV) == "Vector3" and typeof(maxV) == "Vector3" then
			table.insert(cities, { min = minV, max = maxV, segments = {} })
		end
	end
	if #cities == 0 then
		return -- no city box: the crowd would never be shown
	end
	-- Each walk goes to the city whose box is nearest its middle (0 when inside it).
	for _, segment in segments do
		local middle = (segment[1] + segment[2]) / 2
		local best, bestDistance = nil, math.huge
		for _, city in cities do
			local dx = math.max(city.min.X - middle.X, 0, middle.X - city.max.X)
			local dz = math.max(city.min.Z - middle.Z, 0, middle.Z - city.max.Z)
			local distance = dx * dx + dz * dz
			if distance < bestDistance then
				best, bestDistance = city, distance
			end
		end
		table.insert(best.segments, segment)
	end
	for i = #cities, 1, -1 do
		if #cities[i].segments == 0 then
			table.remove(cities, i)
		end
	end
	if #cities == 0 then
		return
	end
	local current = cities[1]
	local people = {}
	local crowd = newModel("Pedestrians")
	for _ = 1, count do
		local m = newModel("Person", crowd)
		local shirt = SHIRTS[rng:NextInteger(1, #SHIRTS)]
		local pants = Color3.fromRGB(rng:NextInteger(30, 90), rng:NextInteger(30, 70), rng:NextInteger(50, 110))
		local torso = newPart(m, "Torso", Vector3.new(1.8, 2, 1), CFrame.new(), shirt)
		local head = newPart(m, "Head", Vector3.new(1.2, 1.2, 1.2), CFrame.new(), SKIN[rng:NextInteger(1, #SKIN)], nil, Enum.PartType.Ball)
		local left = newPart(m, "Leg", Vector3.new(0.75, 2, 0.8), CFrame.new(), pants)
		local right = newPart(m, "Leg", Vector3.new(0.75, 2, 0.8), CFrame.new(), pants)
		local segment = current.segments[rng:NextInteger(1, #current.segments)]
		table.insert(people, {
			torso = torso,
			head = head,
			left = left,
			right = right,
			segment = segment,
			t = rng:NextNumber(0, 1),
			dir = if rng:NextNumber() < 0.5 then 1 else -1,
			speed = rng:NextNumber(3.5, 6),
			side = rng:NextNumber(-2, 2),
			phase = rng:NextNumber(0, 6),
		})
	end
	local frame = 0
	RunService.Heartbeat:Connect(function(dt)
		frame += 1
		if frame % 2 == 1 then
			return
		end
		-- Only while the camera is near a city.
		local origin = camera.CFrame.Position
		local near = nil
		for _, city in cities do
			local downMin, downMax = city.min, city.max
			if origin.X > downMin.X - 350 and origin.X < downMax.X + 350 and origin.Z > downMin.Z - 350 and origin.Z < downMax.Z + 350 then
				near = city
				break
			end
		end
		if not near then
			if crowd.Parent then
				crowd.Parent = nil
			end
			return
		end
		if near ~= current then
			-- Arrived at the other city: everyone starts somewhere on its walks (nobody was watching).
			current = near
			for _, person in people do
				person.segment = current.segments[rng:NextInteger(1, #current.segments)]
				person.t = rng:NextNumber(0, 1)
			end
		end
		if not crowd.Parent then
			crowd.Parent = folder
		end
		local now = os.clock()
		for _, person in people do
			local a, b = person.segment[1], person.segment[2]
			local length = math.max((b - a).Magnitude, 1)
			person.t += person.dir * person.speed * dt * 2 / length
			if person.t > 1 or person.t < 0 then
				-- At the corner: turn round, or pick another sidewalk that starts near here.
				local here = if person.t > 1 then b else a
				local options = {}
				for _, other in current.segments do
					if (other[1] - here).Magnitude < 40 then
						table.insert(options, { other, 0, 1 })
					elseif (other[2] - here).Magnitude < 40 then
						table.insert(options, { other, 1, -1 })
					end
				end
				if #options > 0 and rng:NextNumber() < 0.8 then
					local choice = options[rng:NextInteger(1, #options)]
					person.segment, person.t, person.dir = choice[1], choice[2], choice[3]
				else
					person.dir = -person.dir
					person.t = math.clamp(person.t, 0, 1)
				end
				a, b = person.segment[1], person.segment[2]
			end
			local forward = (b - a).Unit * person.dir
			local side = forward:Cross(Vector3.yAxis)
			local foot = a:Lerp(b, person.t) + side * person.side
			local swing = math.sin(now * person.speed * 1.6 + person.phase) * 0.5
			local base = CFrame.lookAt(foot, foot + forward)
			person.left.CFrame = base * CFrame.new(-0.42, 2, 0) * CFrame.Angles(swing, 0, 0) * CFrame.new(0, -1, 0)
			person.right.CFrame = base * CFrame.new(0.42, 2, 0) * CFrame.Angles(-swing, 0, 0) * CFrame.new(0, -1, 0)
			person.torso.CFrame = base * CFrame.new(0, 3 + math.abs(swing) * 0.1, 0)
			person.head.CFrame = base * CFrame.new(0, 4.65, 0)
		end
	end)
end

--------------------------------------------------------------------------------------------------

function AmbientController.start()
	if not W.Enabled or not W.Ambient then
		return
	end
	task.spawn(function()
		data = ReplicatedStorage:WaitForChild("RoadRageWorld", 60)
		if not data or data:GetAttribute("Enabled") == false then
			return
		end
		-- The sidewalks, river and rail line are written while the world builds.
		while data:GetAttribute("Built") ~= true do
			task.wait(1)
		end
		share = if UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled then 0.5 else 1
		pcall(function()
			local level = UserSettings().GameSettings.SavedQualityLevel
			if level ~= Enum.SavedQualitySetting.Automatic and level.Value <= 3 then
				share = 0.5
			end
		end)
		local f = Instance.new("Folder")
		f.Name = "RoadRageAmbient"
		f.Parent = workspace
		folder = f

		if W.Helicopter then
			runHelicopter()
		end
		runBirds(math.max(1, math.floor(W.BirdFlocks * share + 0.5)))
		runBoats(math.max(1, math.floor(W.Boats * share + 0.5)))
		runPedestrians(math.floor(W.Pedestrians * share))
		if W.Train then
			runTrains()
		end
		task.spawn(function()
			while true do
				task.wait(rng:NextNumber(W.PlaneEvery[1], W.PlaneEvery[2]))
				if overMap() then
					flyPlane()
				end
			end
		end)
	end)
end

return AmbientController
