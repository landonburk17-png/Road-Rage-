--[[ NpcCarBody: builds one NPC traffic car in one of the collection's part-built bodies.

	TrafficService used to give every NPC a plain box. Now shared/TrafficBodies picks a real body for
	it (a hatchback, a taxi-shaped sedan, a coupe, a school bus, a semi...) and this module builds it
	with CarBody.build, sized by Config.Traffic.Bodies, plus what a body alone lacks: indicators, and
	the semi's trailer. TrafficService rigs the result exactly as before.

	NpcCarBody.build(personality, paint, rng) -> model, root, length, heightAboveRoad, top
	  (the same first four as TrafficService's box builder; `top` is the highest point over the root,
	  for the driver label). Returns nil when the blueprint is missing, so the caller falls back.

	Bodies with a real mesh model ready (shared/CarModels: today the sedan, SUV, coupe, pickup and van,
	and any body whose model is placed in ServerStorage) wear the mesh when
	Config.Traffic.Bodies.Meshes is on; the rest are part-built. A mesh's props (parts named "_Prop_",
	such as the taxi's roof sign and the muscle car's stripes) are left off, as TrafficBodies.Skip leaves
	the same things off a part-built body, and the car is measured without them (PlainHeight).

	The names the clients animate are kept: "BrakeLight", "BlinkerL" / "BlinkerR" (TrafficVisualsController)
	and "Headlight" (WorldController's night lights), plus a hidden "Tailpipe" for the exhaust.

	The root ("Body") is an invisible box round the lower body and "Cabin" another round the upper
	half: they are what players bump into and what raycasts see. Every visible part is massless and
	collides with nothing, so 50 parts cost the physics no more than the old 14.

	Kept out of TrafficService on purpose: that file is close to Luau's limit of 200 locals. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local CarBlueprints = require(Shared:WaitForChild("CarBlueprints"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local TrafficBodies = require(Shared:WaitForChild("TrafficBodies"))

local NpcCarBody = {}

local B = Config.Traffic.Bodies

local AMBER_DIM = Color3.fromRGB(120, 70, 0) -- indicators and brake lights when off: the same colours
local RED_DIM = Color3.fromRGB(110, 15, 15) -- as TrafficService's box cars, which the clients expect
local TRAILER_WHITE = Color3.fromRGB(232, 232, 228)
local TRAILER_DARK = Color3.fromRGB(29, 33, 46)
local TRAILER_STEEL = Color3.fromRGB(200, 206, 214)
local MESH_CORNER = 0.45 -- blueprint studs a mesh body's rounded corners sit back from its nose and tail: where its indicators go
local TRAILER_START = 1.95 -- blueprint studs behind the Rig's centre where the trailer's front wall stands (just behind the sleeper)

local function addPart(model: Model, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, solid: boolean?): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.Color = color
	part.Material = material or Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.CanCollide = solid == true
	part.CanQuery = solid == true
	part.CanTouch = false
	part.Massless = true
	part.Parent = model
	return part
end

-- Welds an extra part (lights, the trailer) to the root, like CarBody does for its own parts.
local function weldTo(root: BasePart, part: BasePart)
	local weld = Instance.new("WeldConstraint")
	weld.Part0 = root
	weld.Part1 = part
	weld.Parent = part
end

function NpcCarBody.build(personality, paint: Color3, rng: Random)
	local styleName, kind = TrafficBodies.pick(personality.id, personality.body, function(n)
		return rng:NextInteger(1, n)
	end)
	local blueprint = CarBlueprints[styleName]
	if not blueprint then
		return nil
	end
	local scale = B.Scale[personality.body] or B.Scale.Sedan
	local spec = { body = styleName, color = paint, accent = paint, finish = "Gloss" }
	-- Some bodies have a real mesh model ready (CarModels); it has its own size, a little off the blueprint's.
	local mesh = if B.Meshes then CarBody.template(spec) else nil
	local function measure(attribute: string, fallback: number): number
		local value = mesh and mesh:GetAttribute(attribute)
		return if typeof(value) == "number" then value else fallback
	end
	local length = measure("Length", blueprint.length)
	local W = measure("Width", blueprint.width) * scale
	local trailer = if kind.trailer then B.TrailerLength else 0
	local hitch = TRAILER_START * scale
	-- Along the car, from the blueprint's own centre (-Z is the nose): where it starts and ends.
	local front = -length / 2 * scale
	local back = if trailer > 0 then hitch + trailer else -front
	local L = back - front
	local centre = (front + back) / 2 -- the root sits here, so the lane simulation steers the middle of the whole vehicle
	local ground = CarBody.GROUND * scale -- the road, from the root's centre
	local roof = measure("PlainHeight", measure("Height", blueprint.height + CarBody.GROUND)) * scale -- the roof, not the taxi sign
	local boxHeight = 1.5 * scale
	local function at(x: number, y: number, z: number): CFrame
		return CFrame.new(x, y, z - centre)
	end

	local model = Instance.new("Model")
	model.Name = "NPC_" .. personality.id
	model:SetAttribute("BodyStyle", styleName)
	local body = addPart(model, "Body", Vector3.new(W, boxHeight, L), CFrame.new(), paint, nil, true)
	body.Transparency = 1
	body.Massless = false
	body.CustomPhysicalProperties = PhysicalProperties.new(B.Density, 0.3, 0.2)
	local function extra(name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, solid: boolean?): Part
		local part = addPart(model, name, size, cframe, color, material, solid)
		part.CastShadow = math.max(size.X, size.Y, size.Z) > 2
		weldTo(body, part)
		return part
	end
	local cabinLength = if trailer > 0 then hitch - front else L * kind.cabin
	local cabinZ = if trailer > 0 then (front + hitch) / 2 else L * 0.04
	extra("Cabin", Vector3.new(W * 0.88, roof - boxHeight / 2, cabinLength), at(0, (roof + boxHeight / 2) / 2, cabinZ), paint, nil, true).Transparency = 1

	local detail = B.Detail
	local headlamp: Vector3? = nil
	local tailLamp: Vector3? = nil
	CarBody.build(model, spec, body, {
		scale = scale,
		mesh = mesh ~= nil,
		props = false,
		offset = CFrame.new(0, 0, -centre),
		keep = function(row)
			if trailer > 0 and row[3] == "tail" then
				return false -- hidden under the trailer, which has its own
			end
			if detail == "Full" then
				return true
			end
			return not (TrafficBodies.Skip[row[1]] or (detail == "Lite" and TrafficBodies.Lite[row[1]]))
		end,
		each = function(piece, row, flip)
			if not row then
				-- A part of the mesh model: its lamps are single Neon meshes across the nose and the tail.
				-- A model named by role (the artist brief's BrakeLight_Bar, Headlight...) says so in its
				-- Role; Roblox's vehicles only by name.
				if piece.Material == Enum.Material.Neon then
					local name = string.lower(piece.Name)
					local role = piece:GetAttribute("Role")
					local z = piece.Position.Z
					if z > 0 and (role == "tail" or string.find(name, "red") or string.find(name, "tail")) then
						piece.Name = "BrakeLight"
						piece.Color = RED_DIM
						piece.Material = Enum.Material.SmoothPlastic
						tailLamp = Vector3.new(0, piece.Position.Y, z + piece.Size.Z / 2 - MESH_CORNER * scale)
					elseif z < 0 and (role == "light" or string.find(name, "white") or string.find(name, "head")) then
						headlamp = Vector3.new(0, piece.Position.Y, z - piece.Size.Z / 2 + MESH_CORNER * scale)
					end
				end
			elseif row[3] == "tail" then
				-- Clients light these when the car brakes, and at night.
				piece.Name = "BrakeLight"
				piece.Color = RED_DIM
				piece.Material = Enum.Material.SmoothPlastic
				if flip == 1 then
					tailLamp = piece.Position
				end
			elseif row[1] == "Headlamp" and flip == 1 then
				headlamp = piece.Position
			end
		end,
	})

	local top = roof
	local tailZ = back - centre
	local tailY = if tailLamp then tailLamp.Y else 0.2 * scale
	if trailer > 0 then
		-- The semi's trailer. Lengths across and up are in blueprint studs (x scale); its length is in studs.
		local u = scale
		local z0, z1 = hitch, hitch + trailer
		local mid = (z0 + z1) / 2
		local wide = blueprint.width * 0.98 * u
		top = 5.2 * u
		local box = extra("Trailer", Vector3.new(wide, 4 * u, trailer), at(0, 3.2 * u, mid), TRAILER_WHITE, nil, true)
		box.Reflectance = 0.05
		extra("TrailerStripe", Vector3.new(wide + 0.06 * u, 0.55 * u, trailer * 0.92), at(0, 2.3 * u, mid), paint)
		extra("TrailerRail", Vector3.new(wide + 0.04 * u, 0.22 * u, trailer), at(0, 1.15 * u, mid), TRAILER_DARK)
		extra("TrailerSill", Vector3.new(wide, 0.34 * u, 0.14 * u), at(0, 1.3 * u, z1 + 0.04), TRAILER_STEEL, Enum.Material.Metal)
		extra("Underride", Vector3.new(wide * 0.85, 0.22 * u, 0.22 * u), at(0, 0.15 * u, z1 - 0.15 * u), TRAILER_DARK)
		for _, side in { -1, 1 } do
			extra("UnderrideLeg", Vector3.new(0.2 * u, 1 * u, 0.2 * u), at(side * 1.6 * u, 0.65 * u, z1 - 0.15 * u), TRAILER_DARK)
			extra("LandingGear", Vector3.new(0.25 * u, 1.15 * u, 0.25 * u), at(side * 1.7 * u, 0.6 * u, z0 + 3.2 * u), TRAILER_DARK)
			for _, axle in { 2.2, 4.2 } do
				local tire = extra("Tire", Vector3.new(1.3 * u, 1.9 * u, 1.9 * u), at(side * (wide / 2 - 0.7 * u), 0.02 * u, z1 - axle * u), Color3.fromRGB(21, 23, 28))
				tire.Shape = Enum.PartType.Cylinder
				if detail ~= "Lite" then
					local rim = extra("Rim", Vector3.new(0.1 * u, 1 * u, 1 * u), at(side * (wide / 2 - 0.02 * u), 0.02 * u, z1 - axle * u), TRAILER_STEEL)
					rim.Shape = Enum.PartType.Cylinder
					rim.Reflectance = 0.3
				end
			end
			if detail ~= "Lite" then
				local rod = extra("LockRod", Vector3.new(0.09 * u, 3.7 * u, 0.09 * u), at(side * 0.7 * u, 3.25 * u, z1 + 0.05), TRAILER_STEEL)
				rod.Reflectance = 0.3
			end
			extra("BrakeLight", Vector3.new(0.7 * u, 0.3 * u, 0.1 * u), at(side * 2.05 * u, 1.3 * u, z1 + 0.09), RED_DIM)
		end
		extra("DoorSeam", Vector3.new(0.06 * u, 3.7 * u, 0.06 * u), at(0, 3.25 * u, z1 + 0.03), TRAILER_DARK)
		tailY = 1.3 * u
		tailZ = z1 + 0.09 - centre
	elseif tailLamp then
		tailZ = tailLamp.Z
	end

	-- Indicators at the four corners, just outboard of the lamps (the blueprints have none of their own).
	local frontZ = if headlamp then headlamp.Z else front - centre
	local frontY = if headlamp then headlamp.Y else 0.2 * scale
	local cornerX = W / 2 - 0.3 * scale
	local blinkerSize = Vector3.new(0.42, 0.2, 0.18) * scale
	for _, side in { -1, 1 } do
		local blinkerName = if side < 0 then "BlinkerL" else "BlinkerR"
		for _, blinker in {
			extra(blinkerName, blinkerSize, CFrame.new(side * cornerX, frontY, frontZ - 0.02 * scale), AMBER_DIM),
			extra(blinkerName, blinkerSize, CFrame.new(side * cornerX, tailY, tailZ + 0.02 * scale), AMBER_DIM),
		} do
			if mesh then
				-- A box lens would look stuck on a mesh body, so these only show while they flash
				-- (TrafficVisualsController reads HideOff).
				blinker:SetAttribute("HideOff", true)
				blinker.Transparency = 1
			end
		end
	end
	-- Where the clients hang the night headlight and the exhaust: hidden, facing straight ahead
	-- (the lamps themselves are cylinders turned sideways, so their faces point the wrong way).
	extra("Headlight", Vector3.new(0.4, 0.4, 0.4), CFrame.new(0, frontY, front - centre - 0.2), paint).Transparency = 1
	extra("Tailpipe", Vector3.new(0.3, 0.3, 0.3), CFrame.new(-W * 0.3, ground + 0.4 * scale, back - centre + 0.1), paint).Transparency = 1

	return model, body, L, -ground, top
end


return NpcCarBody
