--[[
	CarCabin: measures a car's cabin from its own visible parts (client only, no instances made).

	Shared by FirstPersonController (where the camera sits) and DriverAvatarController (where the
	seated avatars' eyes go), so the first-person eye and the avatar's eyes always agree. Works for
	part-built (CarBody / CarBlueprints) and mesh (CarModels) bodies alike: the windscreen is the
	frontmost wide glass, the driver sits behind it, under the roof above them and above the hood
	line. Every number is in Config.FirstPerson.HeadOffset / PassengerOffset (the first person tuning
	is the one source of truth). Positions are in the chassis frame: -Z is the nose, +X the right.

	API
	  CarCabin.carOf(userId): Model?             a RageCars model with this DriverId and a PrimaryPart
	                                             (the same lookup as the host's getCar)
	  CarCabin.viewCar(player): (Model?, boolean) the player's own car, else the car of the player in
	                                             their RideIn attribute (true = riding as a passenger)
	  CarCabin.isGlass(part): boolean
	  CarCabin.measure(descendants, root) -> geo  every visible part's box, the body's bounds, the
	                                             windscreen (geo.screen) and the paint colour
	  CarCabin.eyeHeight(geo, x, z): (y, hood, roof)  roof = math.huge when nothing is above
	  CarCabin.driverEye(geo): Vector3           also fills geo.front, geo.hood, geo.driverEye and
	                                             geo.driverRoof (call before passengerEye)
	  CarCabin.passengerEye(geo, root, seat?): (Vector3, number)  from the passenger Seat RideService
	                                             welded in, else Config.FirstPerson.PassengerOffset;
	                                             the second value is the roof above it (math.huge if none)
	                                             (first person's passenger camera)
	  CarCabin.seatEye(geo, slot): (Vector3, number)  where a seated avatar's eyes go in passenger
	                                             slot `slot` (RideService's RideSeat: 1 front passenger,
	                                             2 rear left, 3 rear right), and the roof above them. Not
	                                             the Seat's own position: RideService places those only to
	                                             spread the voices, some outside the cabin
	                                             (Config.DriverAvatar.RearSeatPitch / RearRoofMargin)
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))

local CarCabin = {}

local FC = Config.FirstPerson

function CarCabin.carOf(userId: number): Model?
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

-- The player's own car, else the car they ride in (as the host camera picks it).
function CarCabin.viewCar(player: Player): (Model?, boolean)
	local own = CarCabin.carOf(player.UserId)
	if own then
		return own, false
	end
	local ride = player:GetAttribute("RideIn")
	if typeof(ride) == "number" then
		local car = CarCabin.carOf(ride)
		if car then
			return car, true
		end
	end
	return nil, false
end

local function vmin(a: Vector3, b: Vector3): Vector3
	return Vector3.new(math.min(a.X, b.X), math.min(a.Y, b.Y), math.min(a.Z, b.Z))
end

local function vmax(a: Vector3, b: Vector3): Vector3
	return Vector3.new(math.max(a.X, b.X), math.max(a.Y, b.Y), math.max(a.Z, b.Z))
end

-- Glass: made of Glass, see-through, or named like glass (CarBlueprints' "Windscreen", the host
-- cars' "Window cabin", a mesh car's "windshield"), but not the frames and trims around it.
function CarCabin.isGlass(part: BasePart): boolean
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
function CarCabin.measure(descendants: { Instance }, root: BasePart)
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
			table.insert(boxes, { part = part, lo = boxLo, hi = boxHi, centre = centre, rel = rel, size = part.Size, glass = CarCabin.isGlass(part) })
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
	-- front (where the hood ends) and hood (the hood line) are filled in by driverEye.
	return { boxes = boxes, lo = lo, hi = hi, size = size, count = #descendants, paint = paint, screen = screen, front = 0, hood = -math.huge }
end

-- Eye height above the chassis centre at (x, z), the hood line it was kept above, and the roof's
-- bottom right above (math.huge if none). Partway up the windscreen (or a fraction of the body's
-- height without one), HeadRoom under the roof right above the head, but never under the hood line:
-- a glass cabin that starts at the beltline isn't a roof, and the eyes of a low car must still see
-- over its own bonnet.
function CarCabin.eyeHeight(geo, x: number, z: number): (number, number, number)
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
	return math.max(y, lo.Y + HO.MinUp), hood, roof
end

-- The driver's eyes. The driver sits behind the windscreen (so in the cab, whatever is behind it),
-- else near the middle.
function CarCabin.driverEye(geo): Vector3
	local lo, size, screen = geo.lo, geo.size, geo.screen
	local cx, cz = lo.X + size.X / 2, lo.Z + size.Z / 2
	local HO = FC.HeadOffset
	local dx = cx + size.X * HO.Side
	local dz = if screen then math.min(screen.hi.Z + HO.BehindScreen, screen.lo.Z + HO.MaxFromScreenFront) else cz + size.Z * HO.Back
	geo.front = if screen then screen.lo.Z else dz - HO.NoScreenFront
	local dy, hood, roof = CarCabin.eyeHeight(geo, dx, dz)
	geo.hood = hood
	local eye = Vector3.new(dx, dy, dz)
	geo.driverEye, geo.driverRoof = eye, roof
	return eye
end

-- A passenger's eyes: over the Seat they sit in, else Config.FirstPerson.PassengerOffset.
function CarCabin.passengerEye(geo, root: BasePart, seat: BasePart?): (Vector3, number)
	if not geo.driverEye then
		CarCabin.driverEye(geo) -- the hood line (geo.front) comes from the driver's position
	end
	local lo, size = geo.lo, geo.size
	local x, z
	if seat then
		local rel = root.CFrame:PointToObjectSpace(seat.Position)
		x, z = rel.X, rel.Z
	else
		local cx, cz = lo.X + size.X / 2, lo.Z + size.Z / 2
		x, z = cx + size.X * FC.PassengerOffset.Side, cz + size.Z * FC.PassengerOffset.Back
	end
	local y, _, roof = CarCabin.eyeHeight(geo, x, z)
	return Vector3.new(x, y, z), roof
end

-- The roof part above the driver's eyes (the one eyeHeight picked), or nil.
local function driverRoofBox(geo)
	local eye = geo.driverEye
	if not eye or geo.driverRoof == math.huge then
		return nil
	end
	for _, box in geo.boxes do
		if box.lo.Y == geo.driverRoof and eye.X >= box.lo.X and eye.X <= box.hi.X and eye.Z >= box.lo.Z and eye.Z <= box.hi.Z then
			return box
		end
	end
	return nil
end

-- A seated avatar's eyes for passenger slot `slot`, measured from the driver's eyes so every
-- passenger sits inside the cabin: the front passenger mirrors the driver across the car's
-- centreline; the rear seats sit RearSeatPitch of the body's length behind the front row, but never
-- further back than RearRoofMargin inside the end of the roof over the driver (a rear seat past the
-- roof would put the head out above the boot). With no roof found there, the driver's roof height
-- still caps them.
function CarCabin.seatEye(geo, slot: number): (Vector3, number)
	if not geo.driverEye then
		CarCabin.driverEye(geo)
	end
	local DA = Config.DriverAvatar
	local HO = FC.HeadOffset
	local eye = geo.driverEye
	local cx = geo.lo.X + geo.size.X / 2
	local mirrored = cx - (eye.X - cx)
	local x, z = mirrored, eye.Z
	if slot == 2 or slot == 3 then
		x = if slot == 2 then eye.X else mirrored
		z = eye.Z + geo.size.Z * DA.RearSeatPitch
		local roofBox = driverRoofBox(geo)
		if roofBox then
			z = math.max(math.min(z, roofBox.hi.Z - DA.RearRoofMargin), eye.Z)
		end
	end
	local y, _, roof = CarCabin.eyeHeight(geo, x, z)
	if roof == math.huge and geo.driverRoof < math.huge then
		roof = geo.driverRoof
		y = math.max(math.min(y, roof - HO.HeadRoom), geo.lo.Y + HO.MinUp)
	end
	return Vector3.new(x, y, z), roof
end

return CarCabin
