--[[
	LobbyGarage: builds one party garage bay as a real indoor showroom garage (Config.Lobby.Showroom).

	The bay is the first thing every player sees, so it should look like a place, not a box with a
	sign: a closed room with a ceiling (rain and the sky stay outside), a polished floor, a lit
	turntable under each parking spot, brick walls over diamond-plate, steel columns with hazard
	sleeves, ceiling trusses and a duct, a neon ROAD RAGE sign, a wall of red tool cabinets under a
	pegboard, lockers, a coffee machine, a roll-up door with a traffic light that's stuck on red, tyres,
	drums and cones. The jokes on the walls (a clock stuck at 8:58, "days without a fender bender: 0")
	are the game's premise: you're late, and traffic is the villain.

	LobbyService parks car `slot` at x = LobbyGarage.slotX(slot), z = 0 (spot 1 beside the middle, the
	outer spots last), facing +Z (toward the lobby camera at Config.Lobby.CameraOffset). The room is sized round
	that, encloses the camera, and keeps an invisible kerb in front of the cars, as the old bay did.

	Only anchored parts; no scripts. The only motion is client-side: the traffic light's red lamp is
	tagged RoadRageBlink, which WorldController blinks on each device. Pure builder: it requires
	nothing, so it can be required from Studio's command bar to preview a bay.
]]

local CollectionService = game:GetService("CollectionService")

local LobbyGarage = {}

-- Palette
local BRICK = Color3.fromRGB(86, 64, 58)
local STEEL = Color3.fromRGB(52, 56, 64)
local STEEL_LIGHT = Color3.fromRGB(150, 156, 166)
local FLOOR = Color3.fromRGB(34, 36, 42)
local PAD = Color3.fromRGB(50, 54, 64)
local ORANGE = Color3.fromRGB(255, 122, 26)
local HAZARD = Color3.fromRGB(255, 196, 30)
local BLACK = Color3.fromRGB(22, 22, 26)
local RED = Color3.fromRGB(196, 30, 36)
local WARM = Color3.fromRGB(255, 240, 214)
local WHITE = Color3.fromRGB(236, 238, 242)

type Opts = {
	index: number,
	slots: number,
	slotGap: number,
}

-- Where parking spot `slot` (1..slots) sits across the bay, centre out: spot 1 (the leader, or a
-- player alone) is beside the middle, where the lobby's side panels don't cover the car, then the
-- other middle spot, then the outer ones. LobbyService parks cars with this too.
function LobbyGarage.slotX(slot: number, slots: number, gap: number): number
	local spots = {}
	for k = 1, slots do
		table.insert(spots, (k - (slots + 1) / 2) * gap)
	end
	table.sort(spots, function(a, b)
		if math.abs(a) ~= math.abs(b) then
			return math.abs(a) < math.abs(b)
		end
		return a < b
	end)
	return spots[math.clamp(slot, 1, slots)]
end

-- Builds the bay into `model` round `base` (the bay centre on the floor, cars facing +Z).
function LobbyGarage.build(model: Model, base: CFrame, opts: Opts)
	local slots = opts.slots
	local gap = opts.slotGap
	local halfW = math.max(46, slots * gap / 2 + 16)
	local back = -32 -- back wall's inner face
	local front = 58 -- behind the camera
	local height = 28
	local depth = front - back
	local midZ = (front + back) / 2

	local function at(x: number, y: number, z: number): CFrame
		return base * CFrame.new(x, y, z)
	end

	-- Every part: anchored, never touched. Small props pass `solid = false`: no collisions and no
	-- shadow, which keeps a few hundred parts cheap.
	local function part(name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?, solid: boolean?): Part
		local p = Instance.new("Part")
		p.Name = name
		p.Anchored = true
		p.CanTouch = false
		p.Size = size
		p.CFrame = cframe
		p.Color = color
		p.Material = material or Enum.Material.SmoothPlastic
		p.TopSurface = Enum.SurfaceType.Smooth
		p.BottomSurface = Enum.SurfaceType.Smooth
		if solid == false then
			p.CanCollide = false
			p.CastShadow = false
		end
		p.Parent = model
		return p
	end

	-- A cylinder standing up (its axis along the bay's Y) centred at `cframe`.
	local function drum(name: string, diameter: number, tall: number, cframe: CFrame, color: Color3, material: Enum.Material?, solid: boolean?): Part
		local p = part(name, Vector3.new(tall, diameter, diameter), cframe * CFrame.Angles(0, 0, math.pi / 2), color, material, solid)
		p.Shape = Enum.PartType.Cylinder
		return p
	end

	local function neon(name: string, size: Vector3, cframe: CFrame, color: Color3): Part
		return part(name, size, cframe, color, Enum.Material.Neon, false)
	end

	-- A SurfaceGui on `face` of `host` that ignores the room's lighting (so it reads as lit).
	local function screen(host: BasePart, face: Enum.NormalId, glow: number?): SurfaceGui
		local gui = Instance.new("SurfaceGui")
		gui.Face = face
		gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
		gui.PixelsPerStud = 24
		gui.LightInfluence = 0
		gui.Brightness = glow or 1
		gui.Parent = host
		return gui
	end

	local function text(parent: Instance, value: string, color: Color3, font: Enum.Font, y: number, h: number): TextLabel
		local label = Instance.new("TextLabel")
		label.BackgroundTransparency = 1
		label.Position = UDim2.fromScale(0, y)
		label.Size = UDim2.fromScale(1, h)
		label.Text = value
		label.TextColor3 = color
		label.TextScaled = true
		label.Font = font
		label.Parent = parent
		return label
	end

	local function light(className: string, host: BasePart, color: Color3, brightness: number, range: number, angle: number?): Light
		local l = Instance.new(className) :: Light
		l.Color = color
		l.Brightness = brightness
		;(l :: any).Range = range
		if angle then
			(l :: any).Angle = angle
			;(l :: any).Face = Enum.NormalId.Bottom
		end
		l.Parent = host
		return l
	end

	------------------------------------------------------------------------------------------
	-- Shell: floor, walls, ceiling
	------------------------------------------------------------------------------------------

	local floor = part("Floor", Vector3.new(halfW * 2 + 4, 1, depth + 4), at(0, -0.5, midZ), FLOOR)
	floor.Reflectance = 0.12
	part("BackWall", Vector3.new(halfW * 2 + 4, height, 2), at(0, height / 2, back - 1), BRICK, Enum.Material.Brick)
	part("FrontWall", Vector3.new(halfW * 2 + 4, height, 2), at(0, height / 2, front + 1), BRICK, Enum.Material.Brick)
	part("LeftWall", Vector3.new(2, height, depth), at(-halfW - 1, height / 2, midZ), BRICK, Enum.Material.Brick)
	part("RightWall", Vector3.new(2, height, depth), at(halfW + 1, height / 2, midZ), BRICK, Enum.Material.Brick)
	part("Ceiling", Vector3.new(halfW * 2 + 4, 1, depth + 4), at(0, height + 0.5, midZ), Color3.fromRGB(30, 32, 38), Enum.Material.Concrete)

	-- Diamond-plate wainscot with an orange neon line along its top, round the three walls the camera sees.
	local plate = Color3.fromRGB(112, 118, 130)
	part("Wainscot", Vector3.new(halfW * 2, 5, 0.3), at(0, 2.5, back + 0.15), plate, Enum.Material.DiamondPlate, false)
	part("Wainscot", Vector3.new(0.3, 5, depth), at(-halfW + 0.15, 2.5, midZ), plate, Enum.Material.DiamondPlate, false)
	part("Wainscot", Vector3.new(0.3, 5, depth), at(halfW - 0.15, 2.5, midZ), plate, Enum.Material.DiamondPlate, false)
	neon("Accent", Vector3.new(halfW * 2, 0.25, 0.25), at(0, 5.1, back + 0.35), ORANGE)
	neon("Accent", Vector3.new(0.25, 0.25, depth), at(-halfW + 0.35, 5.1, midZ), ORANGE)
	neon("Accent", Vector3.new(0.25, 0.25, depth), at(halfW - 0.35, 5.1, midZ), ORANGE)

	-- Steel columns, half in the wall, with yellow-and-black sleeves at bumper height.
	local function column(x: number, z: number)
		part("Column", Vector3.new(2, height, 2), at(x, height / 2, z), STEEL, Enum.Material.Metal)
		part("Sleeve", Vector3.new(2.3, 4, 2.3), at(x, 2, z), HAZARD, Enum.Material.SmoothPlastic, false)
		for _, y in { 1.2, 2.8 } do
			part("Band", Vector3.new(2.4, 0.5, 2.4), at(x, y, z), BLACK, Enum.Material.SmoothPlastic, false)
		end
	end
	for _, x in { -halfW + 1, -28, 28, halfW - 1 } do
		column(x, back + 1)
	end
	for _, z in { -6, 20, 46 } do
		column(-halfW + 1, z)
		column(halfW - 1, z)
	end

	-- Trusses across the ceiling and a silver duct down one side.
	for z = back + 8, front, 16 do
		part("Truss", Vector3.new(halfW * 2, 1.4, 0.8), at(0, height - 0.7, z), Color3.fromRGB(62, 66, 74), Enum.Material.Metal, false)
	end
	local duct = part("Duct", Vector3.new(depth, 3, 3), at(-halfW + 9, height - 3.2, midZ) * CFrame.Angles(0, math.pi / 2, 0), STEEL_LIGHT, Enum.Material.Foil, false)
	duct.Shape = Enum.PartType.Cylinder

	------------------------------------------------------------------------------------------
	-- Showroom floor: a pad, a lit turntable and a painted number under each car, a hazard line
	------------------------------------------------------------------------------------------

	local padWidth = slots * gap + 8
	local pad = part("ShowPad", Vector3.new(padWidth, 0.08, 20), at(0, 0.04, 0), PAD, Enum.Material.SmoothPlastic, false)
	pad.Reflectance = 0.1
	for _, z in { -10, 10 } do
		part("PadEdge", Vector3.new(padWidth, 0.1, 0.35), at(0, 0.05, z), WHITE, Enum.Material.SmoothPlastic, false)
	end
	for _, x in { -padWidth / 2, padWidth / 2 } do
		part("PadEdge", Vector3.new(0.35, 0.1, 20), at(x, 0.05, 0), WHITE, Enum.Material.SmoothPlastic, false)
	end
	for slot = 1, slots do
		local x = LobbyGarage.slotX(slot, slots, gap)
		local ring = drum("TurntableRing", gap - 1.4, 0.1, at(x, 0.08, 0), ORANGE, Enum.Material.Neon, false)
		light("PointLight", ring, ORANGE, 0.8, 9)
		local disc = drum("Turntable", gap - 2.2, 0.14, at(x, 0.1, 0), Color3.fromRGB(64, 68, 80), Enum.Material.Metal, false)
		disc.Reflectance = 0.1
		-- Floor text: a Top-face SurfaceGui reads upright from the camera only on a part turned this way.
		local number = part("SlotNumber", Vector3.new(2.2, 0.05, 3.6), at(x, 0.06, 8.4) * CFrame.Angles(0, -math.pi / 2, 0), PAD, Enum.Material.SmoothPlastic, false)
		number.Transparency = 1
		local gui = screen(number, Enum.NormalId.Top, 0.6)
		text(gui, string.format("%02d", slot), WHITE, Enum.Font.GothamBlack, 0, 1).TextTransparency = 0.35
	end

	-- Yellow-and-black hazard line where the kerb used to glow, and the invisible kerb itself.
	local lineLength = halfW * 2 - 8
	local stripe = 3
	local count = math.floor(lineLength / stripe)
	for i = 0, count - 1 do
		local x = -count * stripe / 2 + (i + 0.5) * stripe
		part("Hazard", Vector3.new(stripe, 0.06, 1.4), at(x, 0.03, 12), if i % 2 == 0 then HAZARD else BLACK, Enum.Material.SmoothPlastic, false)
	end
	local curb = part("Curb", Vector3.new(lineLength, 1.2, 2), at(0, 0.6, 12), BLACK)
	curb.Transparency = 1
	curb.CastShadow = false

	-- The bay's number painted big on the floor between the cars and the camera.
	local paint = part("FloorPaint", Vector3.new(9, 0.05, 30), at(0, 0.03, 24) * CFrame.Angles(0, -math.pi / 2, 0), FLOOR, Enum.Material.SmoothPlastic, false)
	paint.Transparency = 1
	local paintGui = screen(paint, Enum.NormalId.Top, 0.4)
	paintGui.LightInfluence = 1
	text(paintGui, string.format("BAY %02d", opts.index), Color3.fromRGB(255, 196, 46), Enum.Font.LuckiestGuy, 0, 1).TextTransparency = 0.55

	------------------------------------------------------------------------------------------
	-- Lights: a long fixture over each car and two over the aisle
	------------------------------------------------------------------------------------------

	for slot = 1, slots do
		local x = (slot - (slots + 1) / 2) * gap
		part("Fixture", Vector3.new(3, 0.5, 18), at(x, height - 2.4, 0), Color3.fromRGB(40, 42, 48), Enum.Material.Metal, false)
		local tube = neon("Tube", Vector3.new(2.2, 0.15, 17), at(x, height - 2.7, 0), WARM)
		local spot = light("SpotLight", tube, WARM, 2.6, 40, 120) :: SpotLight
		spot.Shadows = true
		for _, z in { -7, 7 } do
			part("Hanger", Vector3.new(0.15, 1.9, 0.15), at(x, height - 1.2, z), BLACK, Enum.Material.Metal, false)
		end
	end
	for _, x in { -20, 20 } do
		part("Fixture", Vector3.new(18, 0.5, 3), at(x, height - 2.4, 26), Color3.fromRGB(40, 42, 48), Enum.Material.Metal, false)
		local tube = neon("Tube", Vector3.new(17, 0.15, 2.2), at(x, height - 2.7, 26), WARM)
		light("SurfaceLight", tube, WARM, 1.2, 26, 100)
	end

	------------------------------------------------------------------------------------------
	-- Back wall: the neon sign, the late clock, the safety board, tool cabinets and a pegboard
	------------------------------------------------------------------------------------------

	local signW, signH, signY = 40, 9, 16.5
	local sign = part("Sign", Vector3.new(signW, signH, 0.6), at(0, signY, back + 0.5), Color3.fromRGB(22, 24, 30), Enum.Material.Metal, false)
	local signGui = screen(sign, Enum.NormalId.Back, 2)
	local title = text(signGui, "ROAD RAGE", ORANGE, Enum.Font.LuckiestGuy, 0.06, 0.62)
	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(120, 20, 10)
	stroke.Thickness = 3
	stroke.Parent = title
	text(signGui, string.format("GARAGE  BAY %02d", opts.index), WHITE, Enum.Font.GothamBlack, 0.7, 0.2)
	local z = back + 0.85
	neon("SignFrame", Vector3.new(signW + 0.7, 0.35, 0.35), at(0, signY + signH / 2 + 0.2, z), ORANGE)
	neon("SignFrame", Vector3.new(signW + 0.7, 0.35, 0.35), at(0, signY - signH / 2 - 0.2, z), ORANGE)
	neon("SignFrame", Vector3.new(0.35, signH + 0.7, 0.35), at(-signW / 2 - 0.2, signY, z), ORANGE)
	neon("SignFrame", Vector3.new(0.35, signH + 0.7, 0.35), at(signW / 2 + 0.2, signY, z), ORANGE)
	light("PointLight", sign, ORANGE, 1.4, 22)

	-- A wall clock stuck at 8:58: two minutes to clock in, and you're in a garage.
	local clockX = -(28 + halfW) / 2
	local rim = part("ClockRim", Vector3.new(0.5, 6.6, 6.6), at(clockX, 17, back + 0.3) * CFrame.Angles(0, math.pi / 2, 0), BLACK, Enum.Material.Metal, false)
	rim.Shape = Enum.PartType.Cylinder
	local face = part("ClockFace", Vector3.new(6, 6, 0.1), at(clockX, 17, back + 0.6), WHITE, Enum.Material.SmoothPlastic, false)
	face.Transparency = 1
	local clockGui = screen(face, Enum.NormalId.Back, 1)
	clockGui.LightInfluence = 1
	local dial = Instance.new("Frame")
	dial.Size = UDim2.fromScale(1, 1)
	dial.BackgroundColor3 = WHITE
	dial.Parent = clockGui
	local round = Instance.new("UICorner")
	round.CornerRadius = UDim.new(0.5, 0)
	round.Parent = dial
	local function hand(angle: number, length: number, width: number, color: Color3)
		local turn = Instance.new("Frame")
		turn.BackgroundTransparency = 1
		turn.Size = UDim2.fromScale(1, 1)
		turn.Rotation = angle
		turn.Parent = dial
		local bar = Instance.new("Frame")
		bar.AnchorPoint = Vector2.new(0.5, 1)
		bar.Position = UDim2.fromScale(0.5, 0.5)
		bar.Size = UDim2.fromScale(width, length)
		bar.BackgroundColor3 = color
		bar.BorderSizePixel = 0
		bar.Parent = turn
	end
	for hour = 0, 11 do
		local turn = Instance.new("Frame")
		turn.BackgroundTransparency = 1
		turn.Size = UDim2.fromScale(1, 1)
		turn.Rotation = hour * 30
		turn.Parent = dial
		local tick = Instance.new("Frame")
		tick.AnchorPoint = Vector2.new(0.5, 0)
		tick.Position = UDim2.fromScale(0.5, 0.05)
		tick.Size = UDim2.fromScale(if hour % 3 == 0 then 0.05 else 0.025, 0.1)
		tick.BackgroundColor3 = BLACK
		tick.BorderSizePixel = 0
		tick.Parent = turn
	end
	hand((8 + 58 / 60) * 30, 0.26, 0.05, BLACK)
	hand(58 * 6, 0.4, 0.03, BLACK)
	hand(30 * 6, 0.42, 0.012, RED) -- the seconds hand, frozen like the traffic
	local late = part("LateSign", Vector3.new(7, 1.3, 0.2), at(clockX, 12.6, back + 0.4), RED, Enum.Material.SmoothPlastic, false)
	text(screen(late, Enum.NormalId.Back, 1.2), "YOU'RE LATE", WHITE, Enum.Font.GothamBlack, 0.1, 0.8)

	-- Safety board: days without a fender bender, zero.
	local boardX = (28 + halfW) / 2
	local board = part("SafetyBoard", Vector3.new(9, 7, 0.3), at(boardX, 16, back + 0.4), WHITE, Enum.Material.SmoothPlastic, false)
	local boardGui = screen(board, Enum.NormalId.Back, 1)
	boardGui.LightInfluence = 1
	local header = Instance.new("Frame")
	header.Size = UDim2.fromScale(1, 0.24)
	header.BackgroundColor3 = Color3.fromRGB(28, 120, 60)
	header.BorderSizePixel = 0
	header.Parent = boardGui
	text(header, "SAFETY FIRST", WHITE, Enum.Font.GothamBlack, 0.12, 0.76)
	text(boardGui, "DAYS WITHOUT A", BLACK, Enum.Font.GothamBold, 0.28, 0.1)
	text(boardGui, "FENDER BENDER", BLACK, Enum.Font.GothamBold, 0.38, 0.1)
	text(boardGui, "0", RED, Enum.Font.GothamBlack, 0.5, 0.46)

	-- A run of red rolling tool cabinets under a steel worktop.
	local units = 6
	local unitW = 8
	local runW = units * unitW
	local cabZ = back + 1.6
	part("CabinetKick", Vector3.new(runW - 0.4, 0.4, 2.6), at(0, 0.2, cabZ), BLACK, Enum.Material.SmoothPlastic, false)
	for i = 1, units do
		local x = -runW / 2 + (i - 0.5) * unitW
		local body = part("Cabinet", Vector3.new(unitW - 0.2, 3.2, 2.8), at(x, 2, cabZ), RED, Enum.Material.SmoothPlastic)
		body.Reflectance = 0.06
		for row = 1, 3 do
			part("Handle", Vector3.new(unitW - 2.2, 0.18, 0.2), at(x, 0.9 + row * 0.9, cabZ + 1.45), STEEL_LIGHT, Enum.Material.Metal, false)
		end
	end
	part("Worktop", Vector3.new(runW + 0.4, 0.3, 3.2), at(0, 3.75, cabZ), Color3.fromRGB(176, 182, 190), Enum.Material.Metal)
	-- On the worktop: a toolbox, a jerry can and a work lamp.
	part("Toolbox", Vector3.new(3, 1.2, 1.4), at(-15, 4.5, cabZ), RED, Enum.Material.SmoothPlastic, false)
	part("ToolboxLid", Vector3.new(3.1, 0.2, 1.5), at(-15, 5.15, cabZ), Color3.fromRGB(150, 22, 28), Enum.Material.SmoothPlastic, false)
	part("JerryCan", Vector3.new(1.4, 2, 0.8), at(9, 4.9, cabZ), Color3.fromRGB(40, 130, 60), Enum.Material.SmoothPlastic, false)
	part("LampBase", Vector3.new(1, 0.3, 1), at(18, 4.05, cabZ), BLACK, Enum.Material.Metal, false)
	part("LampArm", Vector3.new(0.2, 2.4, 0.2), at(18, 5.3, cabZ), BLACK, Enum.Material.Metal, false)
	local bulb = neon("LampBulb", Vector3.new(0.9, 0.4, 0.9), at(18, 6.6, cabZ + 0.3), WARM)
	light("SpotLight", bulb, WARM, 1.5, 12, 90)

	-- A pegboard of tools above the cabinets.
	local pegW = runW - 4
	part("Pegboard", Vector3.new(pegW, 4.4, 0.2), at(0, 7.6, back + 0.4), Color3.fromRGB(176, 140, 96), Enum.Material.Wood, false)
	local toolZ = back + 0.6
	for i = 1, 8 do -- wrenches, smallest to biggest
		local x = -pegW / 2 + 2 + (i - 1) * 1.1
		local long = 1.6 + i * 0.18
		part("Wrench", Vector3.new(0.22, long, 0.12), at(x, 7.4, toolZ), STEEL_LIGHT, Enum.Material.Metal, false)
		part("WrenchHead", Vector3.new(0.55, 0.4, 0.12), at(x, 7.4 + long / 2, toolZ), STEEL_LIGHT, Enum.Material.Metal, false)
	end
	for i = 1, 5 do -- screwdrivers with red handles
		local x = -6 + (i - 1) * 1.2
		part("Shaft", Vector3.new(0.12, 1.6, 0.12), at(x, 7.1, toolZ), STEEL_LIGHT, Enum.Material.Metal, false)
		part("Grip", Vector3.new(0.4, 1.1, 0.4), at(x, 8.4, toolZ), RED, Enum.Material.SmoothPlastic, false)
	end
	for i = 1, 2 do -- hammers
		local x = 4 + (i - 1) * 2.4
		part("HammerHandle", Vector3.new(0.3, 2.6, 0.15), at(x, 7.3, toolZ), Color3.fromRGB(150, 104, 60), Enum.Material.Wood, false)
		part("HammerHead", Vector3.new(1.5, 0.5, 0.3), at(x, 8.7, toolZ), BLACK, Enum.Material.Metal, false)
	end
	for i = 1, 3 do -- coiled hoses / tape rolls
		local roll = part("Roll", Vector3.new(0.4, 1.4, 1.4), at(12 + (i - 1) * 2.2, 7.8, toolZ) * CFrame.Angles(0, math.pi / 2, 0), if i == 2 then HAZARD else BLACK, Enum.Material.SmoothPlastic, false)
		roll.Shape = Enum.PartType.Cylinder
	end

	------------------------------------------------------------------------------------------
	-- Left wall: tyres, lockers, a coffee machine, a fire extinguisher
	------------------------------------------------------------------------------------------

	local rubber = Color3.fromRGB(26, 26, 28)
	for _, stack in { { x = -halfW + 4, z = back + 4, n = 4 }, { x = -halfW + 8, z = back + 3, n = 3 }, { x = -halfW + 4, z = back + 8.5, n = 2 } } do
		for i = 1, stack.n do
			drum("Tyre", 3.6, 1.25, at(stack.x, (i - 0.5) * 1.3, stack.z), rubber, Enum.Material.Rubber, i == 1)
		end
		drum("TyreHole", 2, 0.05, at(stack.x, stack.n * 1.3 + 0.01, stack.z), Color3.fromRGB(10, 10, 12), Enum.Material.SmoothPlastic, false)
	end

	local lockerX = -halfW + 1.5
	for i = 1, 5 do
		local lz = -18 + (i - 1) * 2.7
		part("Locker", Vector3.new(2.4, 9, 2.6), at(lockerX, 4.5, lz), Color3.fromRGB(64, 92, 128), Enum.Material.Metal)
		for v = 0, 2 do
			part("Vent", Vector3.new(0.05, 0.15, 1.6), at(lockerX + 1.22, 7.8 - v * 0.4, lz), BLACK, Enum.Material.SmoothPlastic, false)
		end
		part("LockerHandle", Vector3.new(0.1, 0.9, 0.2), at(lockerX + 1.25, 4.6, lz + 0.9), STEEL_LIGHT, Enum.Material.Metal, false)
	end

	local vendX = -halfW + 2
	local vendZ = 2
	part("CoffeeMachine", Vector3.new(3.6, 9, 5), at(vendX, 4.5, vendZ), Color3.fromRGB(30, 30, 34), Enum.Material.Metal)
	local vendFront = part("CoffeeFront", Vector3.new(0.1, 5, 4), at(vendX + 1.85, 5.6, vendZ), Color3.fromRGB(120, 60, 24), Enum.Material.Neon, false)
	local vendGui = screen(vendFront, Enum.NormalId.Right, 1.2)
	text(vendGui, "☕", WHITE, Enum.Font.GothamBlack, 0.08, 0.4)
	text(vendGui, "COFFEE", WHITE, Enum.Font.LuckiestGuy, 0.5, 0.22)
	text(vendGui, "late? drink faster", WHITE, Enum.Font.GothamBold, 0.74, 0.14)
	light("PointLight", vendFront, Color3.fromRGB(255, 170, 90), 1, 12)
	part("CoffeeSlot", Vector3.new(0.1, 1.2, 1.6), at(vendX + 1.85, 1.6, vendZ), BLACK, Enum.Material.SmoothPlastic, false)

	drum("Extinguisher", 0.8, 2.4, at(-halfW + 0.9, 3.4, 9), RED, Enum.Material.SmoothPlastic, false)
	part("ExtinguisherTop", Vector3.new(0.4, 0.5, 0.4), at(-halfW + 0.9, 4.8, 9), BLACK, Enum.Material.Metal, false)

	------------------------------------------------------------------------------------------
	-- Right wall: the roll-up door, its stuck traffic light, drums and cones
	------------------------------------------------------------------------------------------

	local doorZ, doorW, doorH = -12, 20, 16
	local doorX = halfW - 0.3
	part("RollUpDoor", Vector3.new(0.4, doorH, doorW), at(doorX, doorH / 2, doorZ), Color3.fromRGB(150, 156, 166), Enum.Material.Metal)
	for y = 1, doorH - 1, 1.5 do -- the door's slats (Roblox has no corrugated material)
		part("DoorSlat", Vector3.new(0.2, 0.25, doorW), at(doorX - 0.25, y, doorZ), Color3.fromRGB(118, 124, 134), Enum.Material.Metal, false)
	end
	part("DoorHousing", Vector3.new(2, 2, doorW + 2.4), at(halfW - 1, doorH + 1, doorZ), STEEL, Enum.Material.Metal, false)
	for _, side in { -1, 1 } do
		local pz = doorZ + side * (doorW / 2 + 0.6)
		part("DoorPost", Vector3.new(1.2, doorH, 1.2), at(halfW - 0.6, doorH / 2, pz), HAZARD, Enum.Material.SmoothPlastic, false)
		for b = 1, 5 do
			part("DoorBand", Vector3.new(1.3, 0.8, 1.3), at(halfW - 0.6, b * 3 - 1, pz), BLACK, Enum.Material.SmoothPlastic, false)
		end
	end
	for i = 0, 6 do -- hazard stripes on the floor in front of the door
		part("DoorHazard", Vector3.new(1.4, 0.06, doorW / 7), at(halfW - 2.5, 0.03, doorZ - doorW / 2 + (i + 0.5) * doorW / 7), if i % 2 == 0 then HAZARD else BLACK, Enum.Material.SmoothPlastic, false)
	end
	local exit = part("ExitSign", Vector3.new(0.6, 1.4, 4.4), at(halfW - 0.6, doorH + 3.2, doorZ), Color3.fromRGB(20, 120, 50), Enum.Material.Neon, false)
	text(screen(exit, Enum.NormalId.Left, 1.5), "EXIT", WHITE, Enum.Font.GothamBlack, 0.1, 0.8)
	local jam = part("JamSign", Vector3.new(0.3, 2, 11), at(halfW - 0.5, doorH + 6, doorZ), Color3.fromRGB(22, 24, 30), Enum.Material.Metal, false)
	text(screen(jam, Enum.NormalId.Left, 1.5), "TO THE JAM ▶", HAZARD, Enum.Font.LuckiestGuy, 0.1, 0.8)

	-- A traffic light beside the door, stuck on red (WorldController blinks the red lamp).
	local lightZ = doorZ + doorW / 2 + 3
	part("SignalHead", Vector3.new(1.4, 4.4, 1.6), at(halfW - 0.8, 11, lightZ), BLACK, Enum.Material.SmoothPlastic, false)
	local lamps = { { y = 12.3, color = Color3.fromRGB(255, 40, 40) }, { y = 11, color = Color3.fromRGB(90, 66, 10) }, { y = 9.7, color = Color3.fromRGB(16, 70, 30) } }
	for i, lamp in lamps do
		local ball = part("SignalLamp", Vector3.new(1, 1, 1), at(halfW - 1.55, lamp.y, lightZ), lamp.color, if i == 1 then Enum.Material.Neon else Enum.Material.SmoothPlastic, false)
		ball.Shape = Enum.PartType.Ball
		if i == 1 then
			CollectionService:AddTag(ball, "RoadRageBlink")
		end
		part("Visor", Vector3.new(0.7, 0.12, 1.1), at(halfW - 1.85, lamp.y + 0.6, lightZ), BLACK, Enum.Material.SmoothPlastic, false)
	end

	-- Oil drums in the back corner.
	local drumColors = { Color3.fromRGB(30, 70, 150), RED, Color3.fromRGB(40, 40, 44), Color3.fromRGB(30, 70, 150) }
	local drumSpots = { { -4.5, 3.5 }, { -2, 3 }, { -4.5, 6.4 }, { -1.6, 6.2 } }
	for i, spot in drumSpots do
		local dx, dz = halfW + spot[1] - 1, back + spot[2]
		drum("OilDrum", 2.6, 3.8, at(dx, 1.9, dz), drumColors[i], Enum.Material.Metal, i <= 2)
		drum("DrumRim", 2.7, 0.2, at(dx, 3.8, dz), Color3.fromRGB(20, 20, 22), Enum.Material.Metal, false)
	end

	-- Traffic cones: the villain, on its day off.
	local function cone(cf: CFrame)
		part("ConeBase", Vector3.new(2, 0.25, 2), cf * CFrame.new(0, 0.125, 0), ORANGE, Enum.Material.SmoothPlastic, false)
		local sizes = { 1.6, 1.3, 1.0, 0.7, 0.45 }
		for i, d in sizes do
			drum("Cone", d, 0.62, cf * CFrame.new(0, 0.25 + (i - 0.5) * 0.62, 0), if i == 3 then WHITE else ORANGE, Enum.Material.SmoothPlastic, false)
		end
	end
	cone(at(halfW - 5, 0, 4))
	cone(at(halfW - 8, 0, 6) * CFrame.Angles(0, 0.6, 0))
	cone(at(halfW - 4.5, 0, 8.5))
	-- One knocked over.
	cone(at(halfW - 9, 0.8, 10) * CFrame.Angles(0, 0.4, math.pi / 2))

	for _, p in model:GetDescendants() do
		if p:IsA("BasePart") then
			p.CanTouch = false
		end
	end
end

return LobbyGarage
