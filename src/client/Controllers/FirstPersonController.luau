--[[
	FirstPersonController: the driver's-seat camera (brief: docs/PHONE_AND_FIRST_PERSON.md, section 1).

	Opening the phone glides the camera from the host's chase camera into your seat, GTA-style, and
	closing it glides back out. It's a view and nothing else: handling, speed and input never change
	(nothing here reads input or touches the car on the server). The only cost is split attention.

	API (other controllers reach it through the controllers table passed to start):
	  FirstPerson.request(reason: string, on: boolean)
	      Asks for (or lets go of) first person. Reasons are a set: first person shows while any reason
	      holds it. The phone uses "phone". A later V-key / touch-button toggle can reuse this with its
	      own reason ("toggle"), so closing the phone doesn't kick a player out of a view they chose.
	  FirstPerson.isActive(): boolean
	      True while any of the first-person view shows (the blend in or out included).

	How it fits the other cameras
	  - The host's chase camera writes the camera at RenderPriority Camera + 1. This binds at
	    Camera + 2, reads what the host wrote this frame and blends: CFrame, FieldOfView and Focus go
	    from the host's to the seat's as `alpha` runs 0 -> 1 (Config.FirstPerson.BlendIn) and back
	    (BlendOut). At alpha 0 it does nothing at all. The host smooths its FieldOfView from the
	    camera's current value, so the host's own value is put back at Camera - 1 before it runs again.
	  - EffectsController's shakes and flips run after this (Camera + 3), so they land on top. The
	    phone hand is placed last (Camera + 4), from the camera as it renders, so it stays under the
	    2D phone through a shake or a flip.
	  - Never in the party lobby: LobbyController owns the camera there (and the phone is hidden).
	  - No car (respawning): nothing; the glide starts again when the next car arrives.

	Which seat: your own car (workspace.RageCars, DriverId = you), else the car of the player in your
	RideIn attribute, from the passenger Seat RideService welded in (Config.FirstPerson.PassengerOffset
	if it can't be found). The eyes are worked out from the car's own visible parts, so it works for
	part-built (CarBody) and mesh (CarModels) bodies alike: behind the windscreen (the frontmost wide
	glass, so always in the cab), under the roof above it and above the hood line.

	Only on this device, and only while it shows:
	  - Your car's roof, pillars, windscreen and rear are hidden with LocalTransparencyModifier
	    (everything ahead of the windscreen stays, and so does a one-piece mesh shell the eyes sit
	    inside), and so is your own character. Exactly what was changed is put
	    back on the way out. The car on the server is never touched.
	  - A cockpit (dash with a strip of the car's paint, a steering wheel that turns with the car's
	    turning, a speedometer glow, a rear-view mirror) and the forearm and hand holding the phone are
	    parts under the camera, which nobody else can see. The rear-view mirror is decoration: it shows
	    nothing, so first person never reveals anything the chase camera hides.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local FirstPerson = {}

local FC = Config.FirstPerson
local player = Players.LocalPlayer

local controllers = nil
local broken = false -- set if a frame ever errors: the chase camera stays, and we warn once
local reasons = {} -- [string] = true
local alpha = 0 -- 0 = the host's camera, 1 = the seat
local handAlpha = 0 -- the phone hand: 0 = lowered off screen, 1 = up under the phone

-- The car being looked from, and what was measured about it.
local cur = {
	car = nil, -- Model
	root = nil, -- its Chassis (PrimaryPart)
	passenger = false,
	seat = nil, -- the RideService Seat a passenger sits in
	geo = nil, -- measure()
	eye = Vector3.zero, -- camera position in the chassis frame
	driverEye = Vector3.zero, -- the driver's eyes in the chassis frame (the cockpit is laid out from them)
	paint = Color3.new(0.5, 0.5, 0.5),
	nextScan = 0,
	character = nil,
}

-- Head motion state.
local smoothRot = nil -- the car's rotation, damped
local steer = 0 -- steering wheel angle (radians)
local lean = 0
local lookYaw = 0
local bobPhase = 0

local hidden = {} -- [BasePart | Decal] = its LocalTransparencyModifier before we changed it
local hiddenFade = 0

local cockpit = nil -- { folder, parts = { [name] = BasePart }, list = { BasePart }, base = { number }, cframes = { CFrame } }
local hand = nil -- { parts, list, offsets, cframes, width }
local lastRect = nil -- the phone frame's last rect (the hand lowers from there when the phone closes)
local handRaise = nil -- set by this frame's step when the hand shows: placed later, from the final camera
local restoreFov = nil -- the host's own FieldOfView, put back before the host's camera runs next frame

local function ease(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end

local function approach(current: number, target: number, rate: number, dt: number): number
	return current + (target - current) * (1 - math.exp(-rate * dt))
end

--------------------------------------------------------------------------------------------------
-- Where we are
--------------------------------------------------------------------------------------------------

local function inLobby(): boolean
	if not controllers then
		return false
	end
	local lobby = controllers.LobbyController
	if lobby and lobby.isShowing and lobby.isShowing() == true then
		return true
	end
	local hud = controllers.HudController
	local state = hud and hud.state
	return state ~= nil and state.lobby ~= nil and state.lobby.inLobby == true
end

-- The same lookup as the host's getCar: a RageCars model with this DriverId and a PrimaryPart.
local function carOf(userId: number): Model?
	local folder = workspace:FindFirstChild("RageCars")
	if not folder then
		return nil
	end
	for _, model in folder:GetChildren() do
		if model:IsA("Model") and model:GetAttribute("DriverId") == userId and model.PrimaryPart then
			return model
		end
	end
	return nil
end

-- Your own car, else the car you ride in (as the host camera picks it).
local function findCar(): (Model?, boolean)
	local own = carOf(player.UserId)
	if own then
		return own, false
	end
	local ride = player:GetAttribute("RideIn")
	if typeof(ride) == "number" then
		local car = carOf(ride)
		if car then
			return car, true
		end
	end
	return nil, false
end

local function passengerSeat(car: Model): Seat?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	local seat = humanoid and humanoid.SeatPart
	if seat and seat:IsA("Seat") and seat:IsDescendantOf(car) then
		return seat
	end
	return nil
end

--------------------------------------------------------------------------------------------------
-- Measuring a car (in the chassis frame)
--------------------------------------------------------------------------------------------------

local function vmin(a: Vector3, b: Vector3): Vector3
	return Vector3.new(math.min(a.X, b.X), math.min(a.Y, b.Y), math.min(a.Z, b.Z))
end

local function vmax(a: Vector3, b: Vector3): Vector3
	return Vector3.new(math.max(a.X, b.X), math.max(a.Y, b.Y), math.max(a.Z, b.Z))
end

-- Glass: made of Glass, see-through, or named like glass (CarBlueprints' "Windscreen", the host
-- cars' "Window cabin", a mesh car's "windshield"), but not the frames and trims around it.
local function isGlass(part: BasePart): boolean
	if part.Material == Enum.Material.Glass or (part.Transparency > 0.05 and part.Transparency < 0.95) then
		return true
	end
	local HO = FC.HeadOffset
	local name = string.lower(part.Name)
	for _, word in HO.NotGlassNames do
		if string.find(name, word, 1, true) then
			return false
		end
	end
	for _, word in HO.GlassNames do
		if string.find(name, word, 1, true) then
			return true
		end
	end
	return false
end

-- Every visible part's box in the chassis frame, and the body's bounds. Invisible parts (the
-- chassis, CarRig's colliders, seats, the hidden characters) don't count.
local function measure(descendants: { Instance }, root: BasePart)
	local rootCF = root.CFrame
	local boxes = {}
	local lo, hi = nil, nil
	local biggest, paint = 0, nil
	for _, part in descendants do
		if part:IsA("BasePart") and part ~= root and part.Transparency < 1 and not part:IsA("Seat") and not part:IsA("VehicleSeat") then
			local rel = rootCF:ToObjectSpace(part.CFrame)
			local h = part.Size * 0.5
			local r, u, b = rel.RightVector, rel.UpVector, rel.LookVector
			local extent = Vector3.new(
				math.abs(r.X) * h.X + math.abs(u.X) * h.Y + math.abs(b.X) * h.Z,
				math.abs(r.Y) * h.X + math.abs(u.Y) * h.Y + math.abs(b.Y) * h.Z,
				math.abs(r.Z) * h.X + math.abs(u.Z) * h.Y + math.abs(b.Z) * h.Z
			)
			local centre = rel.Position
			local boxLo, boxHi = centre - extent, centre + extent
			-- rel and size: the part's own oriented box, to tell when the eyes are inside a shell.
			table.insert(boxes, { part = part, lo = boxLo, hi = boxHi, centre = centre, rel = rel, size = part.Size, glass = isGlass(part) })
			lo = if lo then vmin(lo, boxLo) else boxLo
			hi = if hi then vmax(hi, boxHi) else boxHi
			-- The car's paint: the colour of its biggest part (the body shell), for the dash trim.
			local volume = part.Size.X * part.Size.Y * part.Size.Z
			if volume > biggest then
				biggest, paint = volume, part.Color
			end
		end
	end
	if not lo or not hi then
		-- Nothing visible yet (the body is still arriving): the chassis box, a typical car's height.
		local size = root.Size
		lo = Vector3.new(-size.X / 2, -size.Y / 2, -size.Z / 2)
		hi = Vector3.new(size.X / 2, lo.Y + 2.8, size.Z / 2)
	end
	local size = hi - lo
	-- The windscreen: the frontmost glass that spans a good part of the width (side windows of
	-- part-built cars are full-width boxes too, but they start further back).
	local screen = nil
	for _, box in boxes do
		if box.glass and box.hi.X - box.lo.X >= size.X * FC.HeadOffset.ScreenMinWidth and (not screen or box.lo.Z < screen.lo.Z) then
			screen = box
		end
	end
	-- front (where the hood ends) and hood (the hood line) are filled in by computeEyes.
	return { boxes = boxes, lo = lo, hi = hi, size = size, count = #descendants, paint = paint, screen = screen, front = 0, hood = -math.huge }
end

-- Eye height above the chassis centre at (x, z), and the hood line it was kept above. Partway up
-- the windscreen (or a fraction of the body's height without one), HeadRoom under the roof right
-- above the head, but never under the hood line: a glass cabin that starts at the beltline isn't a
-- roof, and the eyes of a low car must still see over its own bonnet.
local function eyeHeight(geo, x: number, z: number): (number, number)
	local HO = FC.HeadOffset
	local lo, height, screen = geo.lo, geo.size.Y, geo.screen
	local roofFrom = if screen then screen.lo.Y + HO.RoofAboveScreen else lo.Y + height * HO.CeilingFrom
	local roof = math.huge
	for _, box in geo.boxes do
		local bottom = box.lo.Y
		if box ~= screen and bottom > roofFrom and bottom < roof and x >= box.lo.X and x <= box.hi.X and z >= box.lo.Z and z <= box.hi.Z then
			-- Without a windscreen to measure from, only a thin opaque panel counts as a roof.
			if screen or (not box.glass and box.hi.Y - bottom <= height * HO.RoofMaxThickness) then
				roof = bottom
			end
		end
	end
	local y = if screen then screen.lo.Y + (screen.hi.Y - screen.lo.Y) * HO.ScreenEyeFraction else lo.Y + height * HO.Up
	if roof < math.huge then
		y = math.min(y, roof - HO.HeadRoom)
	end
	-- The hood line: the highest top of the wide, opaque parts ahead of the windscreen.
	local hood = -math.huge
	for _, box in geo.boxes do
		local top = box.hi.Y
		if not box.glass and box.centre.Z < geo.front and box.hi.X - box.lo.X >= geo.size.X * HO.HoodMinWidth and top < y + HO.HoodSearchAbove and top > hood then
			hood = top
		end
	end
	if screen then
		y = math.max(y, screen.lo.Y + HO.MinAboveScreen)
	end
	if hood > -math.huge then
		y = math.max(y, hood + HO.MinAboveHood)
	end
	if roof < math.huge then
		y = math.min(y, roof - HO.MinHeadRoom)
	end
	return math.max(y, lo.Y + HO.MinUp), hood
end

local function computeEyes()
	local geo = cur.geo
	local lo, size, screen = geo.lo, geo.size, geo.screen
	local cx, cz = lo.X + size.X / 2, lo.Z + size.Z / 2
	local HO = FC.HeadOffset
	-- The driver sits behind the windscreen (so in the cab, whatever is behind it), else near the middle.
	local dx = cx + size.X * HO.Side
	local dz = if screen then math.min(screen.hi.Z + HO.BehindScreen, screen.lo.Z + HO.MaxFromScreenFront) else cz + size.Z * HO.Back
	geo.front = if screen then screen.lo.Z else dz - HO.NoScreenFront
	local dy, hood = eyeHeight(geo, dx, dz)
	geo.hood = hood
	cur.driverEye = Vector3.new(dx, dy, dz)
	if cur.passenger then
		local x, z
		if cur.seat then
			local rel = cur.root.CFrame:PointToObjectSpace(cur.seat.Position)
			x, z = rel.X, rel.Z
		else
			x, z = cx + size.X * FC.PassengerOffset.Side, cz + size.Z * FC.PassengerOffset.Back
		end
		cur.eye = Vector3.new(x, (eyeHeight(geo, x, z)), z)
	else
		cur.eye = cur.driverEye
	end
	cur.paint = geo.paint or cur.paint
end

--------------------------------------------------------------------------------------------------
-- Hiding what blocks the view (this device only)
--------------------------------------------------------------------------------------------------

local function setHidden(wanted)
	for part, original in hidden do
		if not wanted[part] then
			part.LocalTransparencyModifier = original
			hidden[part] = nil
		end
	end
	for part in wanted do
		if hidden[part] == nil then
			local original = part.LocalTransparencyModifier
			hidden[part] = original
			part.LocalTransparencyModifier = original + (1 - original) * hiddenFade
		end
	end
end

local function fadeHidden(fade: number)
	if fade == hiddenFade then
		return
	end
	hiddenFade = fade
	for part, original in hidden do
		part.LocalTransparencyModifier = original + (1 - original) * fade
	end
end

local function restoreHidden()
	for part, original in hidden do
		part.LocalTransparencyModifier = original
	end
	table.clear(hidden)
	hiddenFade = 0
end

--------------------------------------------------------------------------------------------------
-- The cockpit (parts under the camera: nobody else sees them)
--------------------------------------------------------------------------------------------------

local function newPart(parent: Instance, name: string, color: Color3, material: Enum.Material?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Massless = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Material = material or Enum.Material.SmoothPlastic
	part.Color = color
	part.Size = Vector3.new(0.1, 0.1, 0.1)
	part.Transparency = 1
	part.Parent = parent
	return part
end

local function sizeCockpit()
	if not cockpit or not cur.geo then
		return
	end
	local K = FC.Cockpit
	local width = cur.geo.size.X * K.DashWidth
	cockpit.parts.Dash.Size = Vector3.new(width, K.DashThickness, K.DashDepth)
	cockpit.parts.Trim.Size = Vector3.new(width, K.TrimHeight, 0.06)
	cockpit.parts.Trim.Color = cur.paint
end

local function buildCockpit(camera: Camera)
	local K = FC.Cockpit
	local folder = Instance.new("Folder")
	folder.Name = "RoadRageCockpit"
	local parts, list, base = {}, {}, {}
	local function add(name: string, color: Color3, size: Vector3, transparency: number, material: Enum.Material?)
		local part = newPart(folder, name, color, material)
		part.Size = size
		parts[name] = part
		table.insert(list, part)
		table.insert(base, transparency)
		return part
	end
	add("Dash", K.DashColor, Vector3.new(4, K.DashThickness, K.DashDepth), 0)
	add("Trim", cur.paint, Vector3.new(4, K.TrimHeight, 0.06), 0)
	add("Speedo", K.SpeedoSlow, Vector3.new(0.36, 0.13, 0.025), 0.15, Enum.Material.Neon)
	add("Needle", Color3.new(1, 1, 1), Vector3.new(0.014, 0.1, 0.01), 0, Enum.Material.Neon)
	local r, n = K.WheelRadius, math.max(K.WheelSegments, 4)
	local segment = 2 * r * math.tan(math.pi / n) + K.WheelThickness
	for i = 1, n do
		add("Rim" .. i, K.WheelColor, Vector3.new(K.WheelThickness, segment, K.WheelThickness), 0)
	end
	add("Spoke", K.WheelColor, Vector3.new(2 * r, 0.06, 0.05), 0)
	local hub = add("Hub", K.WheelColor, Vector3.new(0.08, 0.16, 0.16), 0)
	hub.Shape = Enum.PartType.Cylinder
	add("MirrorFrame", K.MirrorColor, Vector3.new(0.7, 0.2, 0.06), 0)
	local glass = add("MirrorGlass", K.MirrorGlass, Vector3.new(0.64, 0.15, 0.02), 0)
	glass.Reflectance = 0.4
	local cframes = table.create(#list, CFrame.identity)
	cockpit = { folder = folder, parts = parts, list = list, base = base, cframes = cframes, fade = -1, segments = n }
	sizeCockpit()
	folder.Parent = camera
end

local function destroyCockpit()
	if cockpit then
		cockpit.folder:Destroy()
		cockpit = nil
	end
end

-- `frame`: the driver's eyes, oriented with the (damped) car. `speed` in studs/s.
local function placeCockpit(frame: CFrame, speed: number, fade: number)
	local K = FC.Cockpit
	local parts, cframes = cockpit.parts, cockpit.cframes
	local i = 0
	local function put(cf: CFrame)
		i += 1
		cframes[i] = cf
	end
	local centreX = (cur.geo.lo.X + cur.geo.size.X / 2) - cur.driverEye.X -- the car's centreline, from the driver
	local dashBack = -(K.DashDistance - K.DashDepth / 2) -- the dash's edge nearest you
	put(frame * CFrame.new(centreX, -K.DashDrop - K.DashThickness / 2, -K.DashDistance))
	put(frame * CFrame.new(centreX, -K.DashDrop + K.TrimHeight / 2 - 0.01, dashBack + 0.03))
	-- The speedometer stands on the dash, seen through the top of the wheel.
	local speedo = frame * CFrame.new(0, -K.DashDrop + 0.06, dashBack - 0.02) * CFrame.Angles(math.rad(10), 0, 0)
	put(speedo)
	local fraction = math.clamp(speed / K.SpeedoMax, 0, 1)
	put(speedo * CFrame.new(0, -0.05, 0.02) * CFrame.Angles(0, 0, math.rad(70 - 140 * fraction)) * CFrame.new(0, 0.05, 0))
	parts.Speedo.Color = K.SpeedoSlow:Lerp(K.SpeedoFast, fraction)
	-- The wheel: tilted back, turned by `steer` (left turns turn it anticlockwise, as you see it).
	local wheel = frame * CFrame.new(0, -K.WheelDrop, -K.WheelDistance) * CFrame.Angles(-math.rad(K.WheelTilt), 0, 0) * CFrame.Angles(0, 0, steer)
	local n = cockpit.segments
	for s = 1, n do
		put(wheel * CFrame.Angles(0, 0, (s - 0.5) * 2 * math.pi / n) * CFrame.new(K.WheelRadius, 0, 0))
	end
	put(wheel * CFrame.new(0, 0, 0.01))
	put(wheel * CFrame.new(0, 0, 0.02) * CFrame.Angles(0, math.pi / 2, 0))
	-- The mirror on the centreline, turned halfway toward you so it would look out the back.
	local yaw = math.atan2(-centreX, K.MirrorDistance) * 0.5
	local mirror = frame * CFrame.new(centreX, K.MirrorAbove, -K.MirrorDistance) * CFrame.Angles(0, yaw, 0) * CFrame.Angles(math.rad(-6), 0, 0)
	put(mirror)
	put(mirror * CFrame.new(0, 0, 0.035))
	workspace:BulkMoveTo(cockpit.list, cframes, Enum.BulkMoveMode.FireCFrameChanged)
	if fade ~= cockpit.fade then
		cockpit.fade = fade
		for index, part in cockpit.list do
			part.Transparency = 1 - fade * (1 - cockpit.base[index])
		end
	end
end

--------------------------------------------------------------------------------------------------
-- The hand holding the phone (parts under the camera; the phone itself stays the 2D screen)
--------------------------------------------------------------------------------------------------

local function handColors(): (Color3, Color3)
	local H = FC.Hand
	local skin, sleeve = H.SkinColor, H.SleeveColor
	local character = player.Character
	local bodyColors = character and character:FindFirstChildOfClass("BodyColors")
	if bodyColors then
		skin = bodyColors.LeftArmColor3
		if not character:FindFirstChildOfClass("Shirt") then
			sleeve = bodyColors.TorsoColor3
		end
	end
	return skin, sleeve
end

local HAND_PARTS = { "Palm", "Thumb", "Finger1", "Finger2", "Forearm", "Sleeve" }

local function buildHand(camera: Camera)
	local skin, sleeve = handColors()
	local folder = Instance.new("Folder")
	folder.Name = "RoadRagePhoneHand"
	local parts, list = {}, {}
	for _, name in HAND_PARTS do
		local part = newPart(folder, name, if name == "Sleeve" then sleeve else skin)
		part.Transparency = 0
		parts[name] = part
		table.insert(list, part)
	end
	hand = { folder = folder, parts = parts, list = list, offsets = {}, cframes = table.create(#list, CFrame.identity), width = 0, side = 0 }
	folder.Parent = camera
end

local function destroyHand()
	if hand then
		hand.folder:Destroy()
		hand = nil
	end
end

-- Sizes and offsets for a phone `w` studs wide at the hand's distance (only when that changes).
-- The frame: origin at the phone's bottom centre, X right, Y up, +Z toward the camera.
local function layoutHand(w: number, side: number)
	local H = FC.Hand
	local p, o = hand.parts, hand.offsets
	p.Palm.Size = Vector3.new(w * 0.78, w * 0.62, w * 0.16)
	o[1] = CFrame.new(0, w * 0.12, -w * 0.12)
	p.Thumb.Size = Vector3.new(w * 0.13, w * 0.36, w * 0.13)
	o[2] = CFrame.new(-w * 0.5, w * 0.1, -w * 0.02) * CFrame.Angles(0, 0, math.rad(-20))
	p.Finger1.Size = Vector3.new(w * 0.12, w * 0.34, w * 0.12)
	o[3] = CFrame.new(w * 0.5, w * 0.18, -w * 0.04) * CFrame.Angles(0, 0, math.rad(12))
	p.Finger2.Size = Vector3.new(w * 0.12, w * 0.3, w * 0.12)
	o[4] = CFrame.new(w * 0.48, -w * 0.02, -w * 0.04) * CFrame.Angles(0, 0, math.rad(18))
	-- The forearm leaves the wrist down, toward you and out to the phone's side of the screen.
	local thick, length = w * 0.5, H.ForearmLength
	local wrist = Vector3.new(0, -w * 0.18, -w * 0.1)
	local dir = Vector3.new(0.15 * side, -1, 0.45).Unit
	p.Forearm.Size = Vector3.new(thick, thick, length)
	local mid = wrist + dir * (length / 2)
	o[5] = CFrame.lookAt(mid, mid + dir, Vector3.zAxis)
	p.Sleeve.Size = Vector3.new(thick * 1.15, thick * 1.15, length * 0.55)
	local cuff = wrist + dir * (length * 0.725)
	o[6] = CFrame.lookAt(cuff, cuff + dir, Vector3.zAxis)
	hand.width, hand.side = w, side
end

local function placeHand(camera: Camera, rect: Rect, raise: number)
	local H = FC.Hand
	local viewport = camera.ViewportSize
	if viewport.Y <= 0 then
		return
	end
	local w = rect.Width / viewport.Y * 2 * H.Distance * math.tan(math.rad(camera.FieldOfView) / 2)
	local side = if rect.Min.X + rect.Width / 2 < viewport.X / 2 then -1 else 1
	if math.abs(w - hand.width) > hand.width * 0.02 or side ~= hand.side then
		layoutHand(w, side)
	end
	local ray = camera:ViewportPointToRay(rect.Min.X + rect.Width / 2, rect.Max.Y, 0)
	local anchor = ray.Origin + ray.Direction * H.Distance
	local drop = (1 - raise) * H.RaiseDrop
	local frame = CFrame.new(anchor) * camera.CFrame.Rotation * CFrame.new(0, -drop, 0) * CFrame.Angles(-math.rad(H.Tilt), 0, math.rad(H.Roll * side))
	for index, offset in hand.offsets do
		hand.cframes[index] = frame * offset
	end
	workspace:BulkMoveTo(hand.list, hand.cframes, Enum.BulkMoveMode.FireCFrameChanged)
end

--------------------------------------------------------------------------------------------------
-- Every frame
--------------------------------------------------------------------------------------------------

-- Back to the plain chase camera: everything put back, everything built removed.
local function teardown()
	restoreHidden()
	destroyCockpit()
	destroyHand()
	smoothRot = nil
	steer, lean, lookYaw = 0, 0, 0
	handAlpha = 0
	lastRect = nil
	-- Measure and hide again on the very first frame of the next glide in: waiting for the next
	-- scheduled scan would leave the roof in front of the camera as it passes through it.
	cur.nextScan = 0
end

local function rescan(now: number)
	cur.nextScan = now + FC.RescanSeconds
	local car, root = cur.car, cur.root
	local descendants = car:GetDescendants()
	local seat = if cur.passenger then passengerSeat(car) else nil
	if not cur.geo or #descendants ~= cur.geo.count or seat ~= cur.seat then
		cur.geo = measure(descendants, root)
		cur.seat = seat
		computeEyes()
		sizeCockpit()
	end
	local geo = cur.geo
	local wanted = {}
	local eye = cur.eye
	-- Never hide down to the hood line, and never anything ahead of the windscreen (geo.front).
	local top = math.max(eye.Y - FC.HideAboveFraction * geo.size.Y, geo.hood + 0.01)
	local behind = eye.Z + FC.HideBehind
	for _, box in geo.boxes do
		-- A one-piece shell the eyes sit inside (a mesh body from sills to roof, a Van's roof_hood)
		-- stays: from inside, its roof and pillars face away and don't draw, but its hood does.
		local shell = false
		if not box.glass and box.lo.Z < geo.front then
			local p = box.rel:PointToObjectSpace(eye)
			local h = box.size * 0.5
			shell = math.abs(p.X) < h.X and math.abs(p.Y) < h.Y and math.abs(p.Z) < h.Z
		end
		if box.part.Parent and not shell and (box.centre.Z > behind or (box.hi.Y > top and box.centre.Z >= geo.front)) then
			wanted[box.part] = true
			-- A part's LocalTransparencyModifier doesn't hide the decals and textures on it.
			for _, child in box.part:GetChildren() do
				if child:IsA("Decal") then
					wanted[child] = true
				end
			end
		end
	end
	local character = player.Character
	if character then
		for _, part in character:GetDescendants() do
			if part:IsA("BasePart") or part:IsA("Decal") then -- Decal covers Texture (the face too)
				wanted[part] = true
			end
		end
	end
	setHidden(wanted)
end

local function step(dt: number)
	handRaise = nil
	local want = FC.Enabled and not broken and next(reasons) ~= nil
	if not want and alpha <= 0 then
		return -- the chase camera, untouched
	end
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	if inLobby() then
		-- The lobby camera owns the view: snap out, and start fresh when back in traffic.
		if alpha > 0 or cockpit or next(hidden) then
			alpha = 0
			teardown()
		end
		return
	end
	local car, passenger = findCar()
	if not car or not car.PrimaryPart then
		if alpha > 0 or cur.car then
			alpha = 0
			teardown()
			cur.car, cur.root, cur.geo = nil, nil, nil
		end
		return
	end
	if car ~= cur.car or passenger ~= cur.passenger or car.PrimaryPart ~= cur.root then
		-- A new car (respawn, ride started or ended): put the old one back and glide in again.
		teardown()
		alpha = 0
		cur.car, cur.root, cur.passenger = car, car.PrimaryPart, passenger
		cur.geo, cur.seat = nil, nil
		cur.nextScan = 0
	end

	alpha = if want then math.min(1, alpha + dt / math.max(FC.BlendIn, 0.01)) else math.max(0, alpha - dt / math.max(FC.BlendOut, 0.01))
	if alpha <= 0 then
		teardown()
		return
	end

	local now = os.clock()
	if now >= cur.nextScan or player.Character ~= cur.character then
		cur.character = player.Character
		rescan(now)
	end

	local e = ease(alpha)
	local root = cur.root
	local rootCF = root.CFrame

	-- The car's motion: speed, and its yaw rate for the wheel, the lean and the look into bends.
	local velocity = root.AssemblyLinearVelocity
	local forward = velocity:Dot(rootCF.LookVector)
	local speed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	local yawRate = root.AssemblyAngularVelocity:Dot(rootCF.UpVector) -- > 0 turning left
	local K = FC.Cockpit
	local signed = if forward >= 0 then math.max(forward, K.MinSteerSpeed) else math.min(forward, -K.MinSteerSpeed)
	local curvature = yawRate / signed -- 1/studs, > 0 bending left
	local wheelGoal = math.clamp(math.atan(curvature * cur.geo.size.Z * K.Wheelbase) * K.SteeringRatio, -math.rad(K.MaxWheelTurn), math.rad(K.MaxWheelTurn))
	steer = approach(steer, wheelGoal, FC.TurnSmoothing, dt)
	local maxLook = math.rad(FC.MaxLookYaw)
	local lookGoal = if forward > K.MinSteerSpeed then math.clamp(math.atan(curvature * FC.LookAhead / 2), -maxLook, maxLook) else 0
	lookYaw = approach(lookYaw, lookGoal, FC.TurnSmoothing, dt)
	lean = approach(lean, math.clamp(yawRate * FC.Lean, -math.rad(FC.MaxLean), math.rad(FC.MaxLean)), FC.TurnSmoothing, dt)
	local bobScale = math.clamp(speed / FC.BobFullSpeed, 0, 1)
	bobPhase = (bobPhase + dt * FC.BobFrequency * 2 * math.pi * bobScale) % (4 * math.pi)

	-- Damped car rotation, so physics jitter doesn't shake the view (and the cockpit moves with it).
	local rotation = rootCF.Rotation
	smoothRot = if smoothRot then smoothRot:Lerp(rotation, 1 - math.exp(-FC.OrientationSmoothing * dt)) else rotation
	local seatFrame = CFrame.new(rootCF:PointToWorldSpace(cur.eye)) * smoothRot
	local head = seatFrame
		* CFrame.new(math.sin(bobPhase * 0.5) * FC.SwayAmount * bobScale, math.sin(bobPhase) * FC.BobAmount * bobScale, 0)
		* CFrame.Angles(0, lookYaw, 0)
		* CFrame.Angles(-math.rad(FC.LookDown), 0, lean)
	local fov = FC.FieldOfView + math.min(speed * FC.FovPerSpeed, FC.MaxSpeedFov)

	-- Blend from what the host wrote this frame (Camera + 1) to the seat. The host smooths its FOV
	-- from the camera's current value, so ours is taken back out before it runs (restoreFov, at
	-- Camera - 1): otherwise it would start from our blend and the zoom would linger after closing.
	local hostFov = camera.FieldOfView
	camera.CFrame = camera.CFrame:Lerp(head, e)
	camera.FieldOfView = hostFov + (fov - hostFov) * e
	restoreFov = hostFov
	camera.Focus = camera.Focus:Lerp(CFrame.new(head.Position + head.LookVector * FC.LookAhead), e)

	-- Hide the roof and the rest as the camera passes through it.
	local fade = math.clamp((e - FC.HideFadeStart) / math.max(FC.HideFadeEnd - FC.HideFadeStart, 0.01), 0, 1)
	fadeHidden(fade)

	-- Parts under a camera that was replaced would go with it: build them again under the new one.
	if cockpit and cockpit.folder.Parent ~= camera then
		destroyCockpit()
	end
	if hand and hand.folder.Parent ~= camera then
		destroyHand()
	end
	if not cockpit then
		buildCockpit(camera)
	end
	local driverFrame = CFrame.new(rootCF:PointToWorldSpace(cur.driverEye)) * smoothRot
	placeCockpit(driverFrame, speed, fade)

	-- The hand comes up while the phone is open, and goes down with it.
	local phone = controllers and controllers.PhoneController
	local rect = phone and phone.frameRect and phone.frameRect() or nil
	if rect then
		lastRect = rect
	end
	local H = FC.Hand
	handAlpha = if rect then math.min(1, handAlpha + dt / math.max(H.BlendIn, 0.01)) else math.max(0, handAlpha - dt / math.max(H.BlendOut, 0.01))
	if handAlpha > 0 and lastRect then
		if not hand then
			buildHand(camera)
		end
		-- Placed in placeHandLate, after EffectsController's shakes and flips, so it stays with the
		-- 2D phone on screen instead of moving with the world.
		handRaise = ease(handAlpha) * e
	elseif hand then
		destroyHand()
		lastRect = nil
	end
end

--------------------------------------------------------------------------------------------------
-- API
--------------------------------------------------------------------------------------------------

function FirstPerson.request(reason: string, on: boolean)
	if typeof(reason) ~= "string" then
		return
	end
	reasons[reason] = if on then true else nil
end

function FirstPerson.isActive(): boolean
	return alpha > 0
end

-- The hand, from the camera as it will render (after every camera step this frame).
local function placeHandLate(_dt: number)
	local camera = workspace.CurrentCamera
	if handRaise and hand and lastRect and camera and hand.folder.Parent == camera then
		placeHand(camera, lastRect, handRaise)
	end
end

-- Never leave someone stuck in a broken view: back to the chase camera for good, one warning.
local function guarded(fn: (number) -> ())
	return function(dt: number)
		if broken then
			return
		end
		local ok, err = pcall(fn, dt)
		if not ok then
			warn("[RoadRage] First person turned off after an error: " .. tostring(err))
			broken = true
			alpha = 0
			handRaise = nil
			pcall(teardown)
		end
	end
end

function FirstPerson.start(ctx)
	controllers = ctx
	if not FC or not FC.Enabled then
		return
	end
	local CAMERA = Enum.RenderPriority.Camera.Value
	-- Camera - 1: put the host's own FieldOfView back before its chase camera (Camera + 1) smooths
	-- from it. Only after a frame where this changed it.
	RunService:BindToRenderStep("RoadRageFirstPersonFov", CAMERA - 1, function()
		if restoreFov then
			local current = workspace.CurrentCamera
			if current then
				current.FieldOfView = restoreFov
			end
			restoreFov = nil
		end
	end)
	-- Camera + 2: after the host's chase camera (Camera + 1), before EffectsController's shakes (+ 3).
	RunService:BindToRenderStep("RoadRageFirstPerson", CAMERA + 2, guarded(step))
	-- Camera + 4: the phone hand, after the shakes, so it's placed from the camera as it renders.
	RunService:BindToRenderStep("RoadRageFirstPersonHand", CAMERA + 4, guarded(placeHandLate))
end

return FirstPerson
