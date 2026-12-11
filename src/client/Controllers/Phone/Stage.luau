--[[
	Phone/Stage: draws a Feed post as a staged still in a ViewportFrame. A post is a moment rebuilt
	from game data (who, which cars, what happened), never a screenshot: every phone builds the same
	scene from the same post, so nothing a player captured is ever shown to anyone else
	(docs/PHONE_AND_FIRST_PERSON.md, "Platform rules: Photos").

	The layout of each kind of post (where each actor's car sits, which emoji stickers float over
	whom) is content in PhoneCatalog.Stages, and how this post looks (camera shot, filter, scenery
	set, weather: post.look, checked by PhoneCatalog.resolveLook) is picked by the server. This
	module is the render core that builds it:
	  - a "StageRoot" frame in the holder carrying the sky gradient, the viewport and everything
	    drawn over it (Phone/Overlays: vignette, haze, filter, weather, shot HUD)
	  - the camera for the look's shot (PhoneCatalog.Shots): classic, Dutch, low hero, telephoto,
	    zoom, side, drone, dashcam and the NPC signature shots from inside their own car
	  - the road and scenery set, and the stage's props (Phone/Scenery)
	  - the cars: players' own cars (CarCatalog / the host's originals through CarBody), NPCs as the
	    CarBlueprints body PhoneCatalog.NpcBodies names, untagged players as a plain grey hatchback,
	    background traffic as cheap boxy cars, and everything as 2-part LOD cars on a drone shot.
	    A role the shot hides (the camera is inside that car) isn't built at all.
	  - contact shadows, distance fog on background traffic, the sky and light for the time of day
	    the post was made (WorldClock), so night posts are dark
	  - emoji stickers on white backings, projected from the 3D spot they float over (honouring the
	    camera's FieldOfView and roll), and the comic sound-word burst

	Nothing here uses Random: every choice comes from post.look, post.seed and post.at, so every
	phone draws the same picture. Only phones build these, only for the cards on screen (Phone/Feed
	builds and clears them as you scroll, Config.Phone.StillsPerFrame at a time), because each full
	car is ~90 parts.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local CarBlueprints = require(Shared:WaitForChild("CarBlueprints"))
local CarBody = require(Shared:WaitForChild("CarBody"))
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))
local Overlays = require(script.Parent:WaitForChild("Overlays"))
local Scenery = require(script.Parent:WaitForChild("Scenery"))

local Stage = {}

local PC = Config.Phone
local rgb = Color3.fromRGB
local roll = PhoneCatalog.roll
local GROUND = CarBody.GROUND
local DESIGN_WIDTH = 220 -- sticker sizes in PhoneCatalog are for a still this wide
local NEON = Enum.Material.Neon
local ANON_SPEC = { body = "Hatch", color = rgb(150, 158, 172), accent = rgb(40, 44, 56), finish = "Matte" }
local DEFAULT_SPEC = { body = "Hatch", color = rgb(70, 130, 220), accent = rgb(30, 34, 46), finish = "Gloss" }
local POLAROID_INSET = { x = 0.05, y = 0.05, w = 0.9, h = 0.72 }
local DASHBOARD_SPOT = Vector2.new(0.8, 0.78) -- stickers over a role the camera sits in
local BRAKE_BRIGHT = rgb(255, 50, 40)
local LOOK_KEYS = { "f", "s", "t", "c", "w" }

-- Sky and light per WorldClock phase (1 morning rush, 2 midday, 3 evening rush, 4 night jam). The
-- light comes in low from the side at the rush hours, so cars get a lit side and a shaded side.
local SKIES = {
	{ top = rgb(255, 170, 120), bottom = rgb(255, 226, 180), ambient = rgb(120, 105, 100), light = rgb(255, 205, 150), dir = Vector3.new(-1, -0.35, 0.25) },
	{ top = rgb(80, 155, 255), bottom = rgb(195, 228, 255), ambient = rgb(110, 118, 135), light = rgb(255, 248, 230), dir = Vector3.new(-0.5, -1, -0.3) },
	{ top = rgb(200, 80, 70), bottom = rgb(255, 165, 95), ambient = rgb(115, 90, 95), light = rgb(255, 170, 110), dir = Vector3.new(1, -0.35, 0.25) },
	{ top = rgb(8, 12, 32), bottom = rgb(30, 36, 78), ambient = rgb(40, 45, 70), light = rgb(120, 140, 220), dir = Vector3.new(-0.3, -1, -0.2) },
}

local part = Scenery.part
Stage.part = Scenery.part

--------------------------------------------------------------------------------------------------
-- Looping tweens (the REC blink, the news ticker): cancelled when the still is cleared
--------------------------------------------------------------------------------------------------

local tracked = setmetatable({}, { __mode = "k" }) -- [holder] = { Tween }

-- Registers a looping tween that belongs to `holder`'s still, so Stage.clear(holder) cancels it.
function Stage.track(holder: Instance, tween: Tween)
	local list = tracked[holder]
	if not list then
		list = {}
		tracked[holder] = list
	end
	table.insert(list, tween)
end

-- Cancels holder's tracked tweens (only those animating something inside `within`, if given).
local function cancelTracked(holder: Instance, within: { Instance }?)
	local list = tracked[holder]
	if not list then
		return
	end
	local keep = {}
	for _, tween in list do
		local target = tween.Instance
		local inside = within == nil
		if within and target then
			for _, root in within do
				if target == root or target:IsDescendantOf(root) then
					inside = true
					break
				end
			end
		end
		if inside then
			tween:Cancel()
			tween:Destroy()
		else
			table.insert(keep, tween)
		end
	end
	tracked[holder] = if #keep > 0 then keep else nil
end

local OWN_CHILDREN = { StageRoot = true, StageBack = true, StageView = true, Sticker = true }

-- Takes out only what Stage.build itself put in `holder` (a Format frame stays).
local function removeOwn(holder: Instance)
	local own = {}
	for _, child in holder:GetChildren() do
		if OWN_CHILDREN[child.Name] then
			table.insert(own, child)
		end
	end
	if #own > 0 then
		cancelTracked(holder, own)
		for _, child in own do
			child:Destroy()
		end
	end
	local legacySky = holder:FindFirstChild("Sky")
	if legacySky and legacySky:IsA("UIGradient") then
		legacySky:Destroy()
	end
end

-- Clears everything a still put in `holder`: every tween tracked for it, the StageRoot (and the
-- instant camera's StageBack), the post format's "Format" frame and the old StageView / Sticker
-- children.
function Stage.clear(holder: Instance)
	cancelTracked(holder, nil)
	for _, child in holder:GetChildren() do
		if OWN_CHILDREN[child.Name] or child.Name == "Format" then
			child:Destroy()
		end
	end
	local legacySky = holder:FindFirstChild("Sky")
	if legacySky and legacySky:IsA("UIGradient") then
		legacySky:Destroy()
	end
end

--------------------------------------------------------------------------------------------------
-- Cars
--------------------------------------------------------------------------------------------------

-- The host game's original cars (not in CarCatalog), from its RoadRageConfig, if this place has it.
-- Only a found table is kept: if the module isn't there yet, the next still asks again.
local hostCars = nil
local function hostCarSpec(id: string)
	if hostCars == nil then
		local module = ReplicatedStorage:FindFirstChild("RoadRageConfig")
		if module and module:IsA("ModuleScript") then
			local ok, config = pcall(require, module)
			if ok and type(config) == "table" and type(config.Cars) == "table" then
				hostCars = config.Cars
			end
		end
	end
	local spec = hostCars and hostCars[id]
	if type(spec) == "table" and typeof(spec.color) == "Color3" and type(spec.width) == "number" then
		return spec
	end
	return nil
end

-- What a post's actor looks like as a car: (spec, legacy id or nil).
local function specFor(actor, seed: number, slot: number)
	if type(actor) ~= "table" then
		return ANON_SPEC, nil
	end
	if actor.k == "p" then
		local carId = actor.c
		if type(carId) == "string" then
			local spec = CarCatalog.byId[carId]
			if spec then
				return spec, nil
			end
			local legacy = hostCarSpec(carId)
			if legacy then
				return legacy, carId
			end
		end
		return DEFAULT_SPEC, nil
	elseif actor.k == "n" then
		local personality = PhoneCatalog.npcFace(actor) -- a driver, or a city account
		if personality then
			local paint = personality.color or PhoneCatalog.Paint[(seed + slot) % #PhoneCatalog.Paint + 1]
			return {
				body = PhoneCatalog.NpcBodies[personality.body] or "Wagon",
				color = paint,
				accent = rgb(32, 34, 44),
				finish = "Gloss",
			}, nil
		end
	end
	return ANON_SPEC, nil
end

local function carCFrame(car): CFrame
	return CFrame.new(car.x, car.y, car.z) * CFrame.Angles(math.rad(car.pitch or 0), math.rad(car.yaw or 0), math.rad(car.roll or 0))
end

-- Rage Mode's underglow, around the origin of a car model.
local function addGlow(model: Model, glow: Color3, width: number, length: number)
	part(model, Vector3.new(width * 1.05, 0.12, length * 0.95), CFrame.new(0, GROUND + 0.12, 0), glow, NEON, 0.1)
	part(model, Vector3.new(width * 2.2, 0.1, length * 1.6), CFrame.new(0, GROUND + 0.08, 0), glow, NEON, 0.7)
end

-- A full car (CarBody), built around the origin and moved to its stage spot. Returns the model and
-- its width and length.
local function buildCar(parent: Instance, actor, seed: number, slot: number, car): (Model, number, number)
	local spec, legacyId = specFor(actor, seed, slot)
	local model = Instance.new("Model")
	model.Name = "Car"
	local ok, err = pcall(function()
		if legacyId then
			CarBody.buildLegacy(model, legacyId, spec)
		else
			CarBody.build(model, spec)
		end
	end)
	if not ok then
		warn("[RoadRage] Phone couldn't draw a car: " .. tostring(err))
	end
	local blueprint = CarBlueprints[spec.body]
	local length = if legacyId then CarBody.legacyLength(legacyId) else (blueprint and blueprint.length or 8.5)
	local width = (blueprint and blueprint.width) or spec.width or 5
	if car.brake then
		-- Brake lights blazing (the blueprint's tail lights are small at this size).
		for _, side in { -1, 1 } do
			part(model, Vector3.new(width * 0.26, 0.5, 0.25), CFrame.new(side * width * 0.32, 0.55, length / 2 + 0.15), rgb(255, 40, 40), NEON)
		end
		part(model, Vector3.new(width * 1.1, 1.6, 0.1), CFrame.new(0, 0.55, length / 2 + 0.6), rgb(255, 40, 40), NEON, 0.75)
	end
	if car.glow then
		addGlow(model, car.glow, width, length)
	end
	model.WorldPivot = CFrame.identity -- built around the origin, nose to -Z
	model:PivotTo(carCFrame(car))
	model.Parent = parent
	return model, width, length
end

-- A stage car as a 2-part LOD car (drone shots), in its paint.
local function buildLodCar(parent: Instance, actor, seed: number, slot: number, car): (Model, number, number)
	local spec = specFor(actor, seed, slot)
	local color = if typeof(spec.color) == "Color3" then spec.color else ANON_SPEC.color
	local model = Scenery.lod(parent, CFrame.identity, color)
	if car.glow then
		addGlow(model, car.glow, Scenery.LOD_SIZE.X, Scenery.LOD_SIZE.Z)
	end
	model.WorldPivot = CFrame.identity
	model:PivotTo(carCFrame(car))
	return model, Scenery.LOD_SIZE.X, Scenery.LOD_SIZE.Z
end

-- A cheap boxy car of background traffic, facing -Z.
local function buildFiller(parent: Instance, at: Vector3, color: Color3, brake: Color3)
	local model = Instance.new("Model")
	model.Name = "Traffic"
	local base = CFrame.new(at)
	part(model, Vector3.new(5.2, 1.5, 9.4), base * CFrame.new(0, GROUND + 1.05, 0), color)
	part(model, Vector3.new(4.6, 1.3, 4.6), base * CFrame.new(0, GROUND + 2.45, 0.5), rgb(32, 40, 52), Enum.Material.Glass)
	part(model, Vector3.new(4.7, 0.2, 4.4), base * CFrame.new(0, GROUND + 3.15, 0.5), color)
	for _, side in { -1, 1 } do
		part(model, Vector3.new(1.1, 0.4, 0.15), base * CFrame.new(side * 1.8, GROUND + 1.3, 4.72), brake, NEON)
	end
	model.Parent = parent
end

-- A soft dark patch under a car standing on the road (ViewportFrames draw no shadows).
local function contactShadow(parent: Instance, x: number, z: number, yaw: number?, width: number, length: number)
	part(parent, Vector3.new(width * 1.15, 0.05, length * 1.08),
		CFrame.new(x, GROUND + 0.04, z) * CFrame.Angles(0, math.rad(yaw or 0), 0), Color3.new(0, 0, 0), nil, 0.5).Name = "Shadow"
end

--------------------------------------------------------------------------------------------------
-- Geometry
--------------------------------------------------------------------------------------------------

-- Does the segment a -> b pass through the oriented box (cframe, size)?
local AXES = { "X", "Y", "Z" }
local function boxHits(cframe: CFrame, size: Vector3, a: Vector3, b: Vector3): boolean
	local la = cframe:PointToObjectSpace(a)
	local lb = cframe:PointToObjectSpace(b)
	local half = size / 2
	local t0, t1 = 0, 1
	for _, axis in AXES do
		local s = (la :: any)[axis]
		local d = (lb :: any)[axis] - s
		local h = (half :: any)[axis]
		if math.abs(d) < 1e-6 then
			if math.abs(s) > h then
				return false
			end
		else
			local u1, u2 = (-h - s) / d, (h - s) / d
			if u1 > u2 then
				u1, u2 = u2, u1
			end
			t0 = math.max(t0, u1)
			t1 = math.min(t1, u2)
			if t0 > t1 then
				return false
			end
		end
	end
	return true
end

-- Does the segment a -> b pass through part `p`?
local function segmentHits(p: BasePart, a: Vector3, b: Vector3): boolean
	return boxHits(p.CFrame, p.Size, a, b)
end

-- The eight corners of a unit box (scaled by half its size).
local CORNERS = {}
for _, x in { -1, 1 } do
	for _, y in { -1, 1 } do
		for _, z in { -1, 1 } do
			table.insert(CORNERS, Vector3.new(x, y, z))
		end
	end
end

-- The box a car of any kind fills, around its stage spot (x, y, z): roughly a full car or a filler.
local CAR_BOX = Vector3.new(5.2, 3.3, 9.4)
local function carBox(cframe: CFrame): CFrame
	return cframe * CFrame.new(0, GROUND + CAR_BOX.Y / 2, 0)
end

-- The look this still is drawn with: the post's (checked by resolveLook), with opts.look's fields
-- and opts.shot laid over it.
local function lookFor(post, opts)
	local look = PhoneCatalog.resolveLook(post)
	if type(opts.look) == "table" then
		for _, key in LOOK_KEYS do
			local value = opts.look[key]
			if type(value) == "string" then
				look[key] = value
			end
		end
	end
	if type(opts.shot) == "string" then
		look.s = opts.shot
	end
	if not PhoneCatalog.Shots[look.s] then
		look.s = "classic"
	end
	if not PhoneCatalog.Filters[look.t] or PhoneCatalog.Shots[look.s].filter == false then
		look.t = "none"
	end
	if not PhoneCatalog.Sets[look.c] then
		look.c = "open"
	end
	if not table.find(PhoneCatalog.Weathers, look.w) then
		look.w = "Clear"
	end
	if not PhoneCatalog.Formats[look.f] then
		look.f = "photo"
	end
	return look
end

local function insetFor(opts, look)
	local inset = opts.inset
	if type(inset) == "table" and type(inset.x) == "number" and type(inset.y) == "number"
		and type(inset.w) == "number" and type(inset.h) == "number" and inset.w > 0 and inset.h > 0 then
		return { x = inset.x, y = inset.y, w = math.min(inset.w, 1), h = math.min(inset.h, 1) }
	end
	if look.t == "polaroid" and opts.overlays ~= false then
		return table.clone(POLAROID_INSET)
	end
	return nil
end

local function multiply(a: Color3, b: Color3): Color3
	return Color3.new(a.R * b.R, a.G * b.G, a.B * b.B)
end

--------------------------------------------------------------------------------------------------
-- Building a still
--------------------------------------------------------------------------------------------------

--[[
	Builds the still for `post` into `holder`, a Frame of `width` x `height` design pixels (its size
	on the phone's canvas). Replaces only what an earlier Stage.build put in this holder (call
	Stage.clear or Formats.clear to take everything out).

	opts (all optional):
	  look        a look table ({ f, s, t, c, w }); its string fields win over resolveLook(post)
	  shot        a shot id that wins over the look's (the split format's REALITY panel)
	  stickers    false: no emoji stickers
	  burst       false: no sound-word burst
	  overlays    false: no Phone/Overlays layer (and no automatic instant-camera inset)
	  inset       { x, y, w, h } in the holder's scale: where StageRoot sits (default: the whole
	              holder, or the instant camera's (0.05, 0.05, 0.9, 0.72) with filter "polaroid")
	  safeBottom  fraction of the holder's height covered at the bottom (the compact caption shade):
	              stickers, the burst and HUD text keep above it (turned into a fraction of
	              StageRoot when the root is inset)
	  compact     the phone's small feed: Overlays draws fewer HUD texts and streaks
	  pill        Overlays' filter label pill (default: only when look.f == "photo")

	Returns info:
	  root        the "StageRoot" Frame (sky gradient, viewport, overlays, stickers)
	  w, h        StageRoot's size in design pixels
	  camera      the viewport's Camera; aspect = w / h
	  project     fn(Vector3) -> Vector2? in StageRoot's scale coordinates, nil behind the camera
	  screen      { [role] = Vector2 } where each built car's roof lands
	  subject     Vector2? where the shot's subject lands
	  horizonY    number? the horizon's height in StageRoot's scale (nil on a top-down shot)
	  look        the look drawn (shot override and forced filter applied)
	  phase, night, hours (clock hours or nil), sky = { top, bottom, ambient, light }
	  roll        degrees of Dutch tilt (0 if none)
	  inset       the inset used, or nil
	  hidden      the role the camera sits in (not built), or nil
	  stageId, stage, track (fn(Tween): Stage.track for this holder)
]]
function Stage.build(holder: Frame, post, width: number, height: number, opts)
	opts = if type(opts) == "table" then opts else {}
	removeOwn(holder)

	local look = lookFor(post, opts)
	local shot = PhoneCatalog.Shots[look.s]
	local stageId, stage = PhoneCatalog.stageFor(post)
	local seed = if type(post.seed) == "number" and post.seed == post.seed then math.floor(post.seed) else 1
	-- opts.safeBottom is a fraction of the holder (the Feed's shade covers the holder's bottom);
	-- once the root is inset (the instant camera) it is turned into a fraction of the root below.
	local safeHolder = math.clamp(tonumber(opts.safeBottom) or 0, 0, 0.6)
	local safeBottom = safeHolder
	local bottom = 1 - safeBottom

	-- Time of day when it was posted.
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	local epoch = world and world:GetAttribute("ClockEpoch")
	local phase, hours = 2, nil
	if typeof(epoch) == "number" and type(post.at) == "number" then
		local clock, index = WorldClock.at(post.at, epoch)
		phase = math.clamp(index, 1, #SKIES)
		hours = clock
	end
	local night = phase == 4
	local base = SKIES[phase]
	local skyTop, skyBottom = base.top, base.bottom
	if not night then
		local top, low = Overlays.weatherSky(look.w)
		if top and low then
			skyTop, skyBottom = top, low
		end
	end
	local fogColor = skyBottom -- what far traffic fades into (before the filter's tint)
	local filter = PhoneCatalog.Filters[look.t]
	if filter and filter.tint then
		-- The viewport is tinted by ImageColor3; tint the sky gradient to match.
		skyTop, skyBottom = multiply(skyTop, filter.tint), multiply(skyBottom, filter.tint)
	end
	local sky = { top = skyTop, bottom = skyBottom, ambient = base.ambient, light = base.light }

	-- The root frame, inset for the instant camera's white border.
	local inset = insetFor(opts, look)
	local rootW = width * (if inset then inset.w else 1)
	local rootH = height * (if inset then inset.h else 1)
	local aspect = rootW / math.max(rootH, 1)
	if inset then
		safeBottom = math.clamp((inset.y + inset.h - (1 - safeHolder)) / inset.h, 0, 0.6)
		bottom = 1 - safeBottom
	end
	local root = Instance.new("Frame")
	root.Name = "StageRoot"
	root.BorderSizePixel = 0
	root.BackgroundColor3 = Color3.new(1, 1, 1)
	root.BackgroundTransparency = 0
	root.ClipsDescendants = true
	root.Position = if inset then UDim2.fromScale(inset.x, inset.y) else UDim2.fromScale(0, 0)
	root.Size = if inset then UDim2.fromScale(inset.w, inset.h) else UDim2.fromScale(1, 1)
	root.ZIndex = holder.ZIndex + 1
	local gradient = Instance.new("UIGradient")
	gradient.Name = "Sky"
	gradient.Rotation = 90
	gradient.Color = ColorSequence.new(skyTop, skyBottom)
	gradient.Parent = root
	if not inset then
		local holderCorner = holder:FindFirstChildOfClass("UICorner")
		if holderCorner then
			holderCorner:Clone().Parent = root
		end
	end
	local z = root.ZIndex

	local viewport = Instance.new("ViewportFrame")
	viewport.Name = "View"
	viewport.Size = UDim2.fromScale(1, 1)
	viewport.BackgroundTransparency = 1
	viewport.Ambient = if look.t == "nightvision" then rgb(200, 200, 200) else base.ambient
	viewport.LightColor = base.light
	viewport.LightDirection = base.dir
	viewport.ImageColor3 = Overlays.tint(look)
	viewport.ZIndex = z

	-- The camera for the shot.
	local function carSpot(role: string): Vector3?
		for _, car in stage.cars do
			if car.role == role then
				return Vector3.new(car.x, car.y, car.z)
			end
		end
		return nil
	end
	local firstCar = stage.cars[1]
	local subjectRole = stage.subject or "me"
	local S = stage.subjectAt or carSpot(subjectRole)
		or (if firstCar then Vector3.new(firstCar.x, firstCar.y, firstCar.z) else Vector3.zero)
	local povRole = stage.pov or "me"
	local P = carSpot(povRole) or S
	local actors = if type(post.actors) == "table" then post.actors else {}
	local roles = if type(post.roles) == "table" then post.roles else {}
	local extra = if type(post.x) == "table" then post.x else {}
	local eventName = if type(extra.event) == "string" and Scenery.PROPS[extra.event] then extra.event else nil

	-- Points on the subject a shot has to see: its middle, its nose and its tail.
	local subjectPoints = { S + Vector3.new(0, 1.6, 0), S + Vector3.new(0, 1.2, -3), S + Vector3.new(0, 1.2, 3) }
	local function hidesSubject(cframe: CFrame, size: Vector3, eye: Vector3): boolean
		for _, point in subjectPoints do
			if boxHits(cframe, size, eye, point) then
				return true
			end
		end
		return false
	end

	local function shotCamera(which): (Vector3, Vector3)
		local from, to
		if which.base == "classic" then
			from = stage.from or PhoneCatalog.DEFAULT_FROM
			to = stage.to or PhoneCatalog.DEFAULT_TO
		else
			local point = if which.base == "pov" then P else S
			from = point + (which.from or Vector3.new(15, 9, 19))
			to = point + (which.to or Vector3.zero)
		end
		if which.lift then
			to += Vector3.new(0, stage.lift or 0, 0)
		end
		-- A tall roadside event (the UFO, the balloons): shots framed on it rise with it.
		local aim = if stage.subjectAt and eventName and which.base == "subject" and not which.up
			then Scenery.PROP_AIM[eventName] or 0 else 0
		if aim > 0 then
			from += Vector3.new(0, aim, 0)
			to += Vector3.new(0, aim, 0)
		end
		return from, to
	end
	local function hiddenFor(which): string?
		if which.hide == "subject" and not stage.subjectAt then
			return subjectRole
		elseif which.hide == "pov" then
			return povRole
		end
		return nil
	end
	-- How many of the subject's points another stage car hides from `eye`.
	local function carsBlocking(eye: Vector3, hiddenRole: string?): number
		local count = 0
		for _, car in stage.cars do
			if car.role ~= subjectRole and car.role ~= hiddenRole then
				local box = carBox(carCFrame(car))
				for _, point in subjectPoints do
					if boxHits(box, CAR_BOX, eye, point) then
						count += 1
					end
				end
			end
		end
		return count
	end

	local from, to = shotCamera(shot)
	local hidden = hiddenFor(shot)
	if shot.base == "subject" and not shot.hide and not shot.up and not stage.subjectAt then
		-- Another stage car between the camera and the subject (the attacker in the next lane on a
		-- side shot): shoot from the other side if that one is clear, else fall back to the classic
		-- shot, which every stage frames to show everyone.
		local blocking = carsBlocking(from, hidden)
		if blocking > 0 then
			local mirror = Vector3.new(-1, 1, 1)
			local mirroredFrom, mirroredTo = S + (from - S) * mirror, S + (to - S) * mirror
			if carsBlocking(mirroredFrom, hidden) == 0 then
				from, to = mirroredFrom, mirroredTo
			else
				look.s = "classic"
				shot = PhoneCatalog.Shots.classic
				from, to = shotCamera(shot)
				hidden = nil
			end
		end
	end
	local cameraCFrame = CFrame.lookAt(from, to, shot.up or Vector3.yAxis)
	local level = cameraCFrame -- before the Dutch tilt (for the horizon)
	local rollDegrees = 0
	if shot.roll then
		rollDegrees = if roll(seed, 2, 2) == 1 then shot.roll else -shot.roll
		cameraCFrame *= CFrame.Angles(0, 0, math.rad(rollDegrees))
	end
	local camera = Instance.new("Camera")
	camera.FieldOfView = shot.fov or 40
	camera.CFrame = cameraCFrame
	camera.Parent = viewport
	viewport.CurrentCamera = camera
	local cameraPos = cameraCFrame.Position
	local tanHalf = math.tan(math.rad(camera.FieldOfView) / 2)

	local function projectWith(cf: CFrame, point: Vector3): Vector2?
		local p = cf:PointToObjectSpace(point)
		if p.Z > -0.1 then
			return nil
		end
		return Vector2.new(0.5 + (p.X / -p.Z) / (2 * tanHalf * aspect), 0.5 - (p.Y / -p.Z) / (2 * tanHalf))
	end
	local function project(point: Vector3): Vector2?
		return projectWith(cameraCFrame, point)
	end
	local function inFrame(point: Vector3): boolean
		local spot = project(point)
		return spot ~= nil and spot.X >= 0 and spot.X <= 1 and spot.Y >= 0 and spot.Y <= 1
	end

	local lod = shot.lod == true

	-- Scene: road and set, props, cars, traffic.
	local scene = Instance.new("Model")
	scene.Name = "Scene"
	local anchors = Scenery.buildSet(scene, look.c, night, seed)
	local set = scene:FindFirstChild("Set")

	local spots = {} -- [role] = Vector3 stage spot (hidden roles too), for props
	local taken = {} -- every car's spot on the road, so extra traffic doesn't overlap one
	local occluders = {} -- { cframe, size } of every car built, for the gantry sign's text
	for _, car in stage.cars do
		local spot = Vector3.new(car.x, car.y, car.z)
		spots[car.role] = spot
		table.insert(taken, spot)
		if car.role ~= hidden then
			table.insert(occluders, { carBox(carCFrame(car)), CAR_BOX })
		end
	end
	-- Background traffic the camera would look through to reach the subject (the car right behind
	-- it on a telephoto shot) isn't built: the picture is about the subject.
	local filler = {}
	for _, at in stage.filler do
		if not hidesSubject(carBox(CFrame.new(at)), CAR_BOX, cameraPos) then
			table.insert(filler, at)
			table.insert(taken, at)
			table.insert(occluders, { carBox(CFrame.new(at)), CAR_BOX })
		end
	end

	local props = {}
	for _, entry in stage.props or {} do
		local name = entry.name or entry[1]
		if name == "event" then
			name = eventName
		end
		if name then
			table.insert(props, { name, name = name, over = entry.over, at = entry.at })
		end
	end
	local propResult = Scenery.buildProps(scene, props, spots, seed, night)

	local placed = {} -- [role] = Vector3 roof position of each built car, for the stickers
	for slot, car in stage.cars do
		if car.role ~= hidden then
			local actor = actors[roles[car.role] or 0]
			local model, carWidth, carLength
			if lod then
				model, carWidth, carLength = buildLodCar(scene, actor, seed, slot, car)
			else
				model, carWidth, carLength = buildCar(scene, actor, seed, slot, car)
			end
			local _, size = model:GetBoundingBox()
			placed[car.role] = Vector3.new(car.x, car.y + math.min(size.Y, 6) * 0.5, car.z)
			if car.y == 0 then
				contactShadow(scene, car.x, car.z, car.yaw, carWidth, carLength)
			end
		end
	end

	-- Background traffic, fading toward the sky with distance past the subject.
	local fogStart, fogMax = 50, 0.6
	if look.w == "Fog" then
		fogStart, fogMax = 25, 0.85
	end
	local focus = math.max(0, (S - cameraPos).Magnitude - 30)
	local function fogged(color: Color3, at: Vector3): Color3
		local d = (at - cameraPos).Magnitude - focus
		return color:Lerp(fogColor, math.clamp((d - fogStart) / 150, 0, fogMax))
	end
	local paint = PhoneCatalog.Paint
	local brake = if night or shot.extraFiller == "tele" then BRAKE_BRIGHT else rgb(150, 30, 30)
	for index, at in filler do
		local color = fogged(paint[(seed + index * 3) % #paint + 1], at)
		if lod then
			Scenery.lod(scene, CFrame.new(at), color)
		else
			buildFiller(scene, at, color, brake)
			contactShadow(scene, at.X, at.Z, 0, 5.2, 9.4)
		end
	end

	local function free(x: number, zPos: number): boolean
		for _, spot in taken do
			if math.abs(spot.X - x) < 4 and math.abs(spot.Z - zPos) < 10 then
				return false
			end
		end
		return true
	end
	local function extraCar(at: Vector3, index: number, brakeLights: boolean)
		-- The seed steps by a prime per car: neighbouring salts roll nearly the same number, so
		-- roll(seed, 60 + index, n) would paint the whole telephoto wall one colour.
		local color = fogged(paint[roll(seed + index * 7919, 60, #paint)], at)
		local model = Scenery.lod(scene, CFrame.new(at), color)
		if brakeLights then
			for _, side in { -1, 1 } do
				part(model, Vector3.new(1.3, 0.5, 0.15), CFrame.new(at) * CFrame.new(side * 1.8, GROUND + 1.5, 4.75), BRAKE_BRIGHT, NEON)
			end
		end
		table.insert(taken, at)
		table.insert(occluders, { carBox(CFrame.new(at)), CAR_BOX })
	end
	if shot.extraFiller == "tele" then
		-- The "wall of brake lights": lane 0 ahead of the subject, lanes -12 / 12 behind it.
		local candidates = {}
		for k = 0, 8 do
			table.insert(candidates, Vector3.new(0, 0, S.Z - 12 - k * 11))
			if k <= 6 then
				table.insert(candidates, Vector3.new(if k % 2 == 0 then -12 else 12, 0, S.Z + 12 + k * 13))
			end
		end
		local count = 0
		for index, at in candidates do
			if count >= PC.TeleFiller then
				break
			end
			local jittered = at + Vector3.new(0, 0, roll(seed + index * 104729, 50, 5) - 3)
			if free(jittered.X, jittered.Z) and not hidesSubject(carBox(CFrame.new(jittered)), CAR_BOX, cameraPos) then
				count += 1
				extraCar(jittered, index, true)
			end
		end
	elseif shot.extraFiller == "drone" then
		-- A grid of traffic around the subject, with a few seeded gaps.
		local count, index = 0, 0
		for zPos = S.Z - 60, S.Z + 60, 11 do
			for _, x in { -12, 0, 12 } do
				index += 1
				if count < PC.DroneFiller and roll(seed + index * 15485863, 100, 5) ~= 1 and free(x, zPos) then
					count += 1
					extraCar(Vector3.new(x, 0, zPos), index, false)
				end
			end
		end
	end

	-- Take out scenery the camera would look through to reach a car or the subject.
	if set then
		local targets = { S + Vector3.new(0, 2, 0) }
		for _, top in placed do
			table.insert(targets, top)
		end
		for _, child in set:GetChildren() do
			if child.Name == "Blocker" and child:IsA("BasePart") then
				for _, target in targets do
					if segmentHits(child, cameraPos, target) then
						child:Destroy()
						break
					end
				end
			end
		end
	end

	scene.Parent = viewport
	viewport.Parent = root
	root.Parent = holder

	-- Where things land on the picture.
	local screen = {}
	for role, top in placed do
		screen[role] = project(top)
	end
	local subjectScreen = project(S + Vector3.new(0, 2, 0))
	local horizonY = nil
	if not shot.up then
		local lookVector = level.LookVector
		local flat = Vector3.new(lookVector.X, 0, lookVector.Z)
		if flat.Magnitude > 0.2 then
			local far = level.Position + flat.Unit * 700
			local spot = projectWith(level, Vector3.new(far.X, GROUND, far.Z))
			horizonY = spot and spot.Y
		end
	end

	local info = {
		root = root,
		w = rootW,
		h = rootH,
		camera = camera,
		aspect = aspect,
		project = project,
		screen = screen,
		subject = subjectScreen,
		horizonY = horizonY,
		look = look,
		phase = phase,
		night = night,
		hours = hours,
		sky = sky,
		roll = rollDegrees,
		inset = inset,
		hidden = hidden,
		stageId = stageId,
		stage = stage,
		track = function(tween: Tween)
			Stage.track(holder, tween)
		end,
	}

	local function label(parent: Instance, props: { [string]: any }): TextLabel
		local t = Instance.new("TextLabel")
		t.BackgroundTransparency = 1
		t.TextScaled = true
		for key, value in props do
			(t :: any)[key] = value
		end
		t.Parent = parent
		return t
	end
	local function corner(parent: Instance, scale: number)
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(scale, 0)
		c.Parent = parent
	end

	-- Does a car stand in front of the screen rectangle (minX, minY)-(maxX, maxY), nearer the camera
	-- than `distance`? A 2D label there would be drawn over it.
	local function carInFront(minX: number, minY: number, maxX: number, maxY: number, distance: number): boolean
		for _, entry in occluders do
			local cframe, size = entry[1], entry[2]
			if (cframe.Position - cameraPos).Magnitude < distance then
				local lowX, lowY, highX, highY = math.huge, math.huge, -math.huge, -math.huge
				local seen = true
				for _, corner in CORNERS do
					local spot = project((cframe * CFrame.new(corner * size / 2)).Position)
					if not spot then
						seen = false
						break
					end
					lowX, lowY = math.min(lowX, spot.X), math.min(lowY, spot.Y)
					highX, highY = math.max(highX, spot.X), math.max(highY, spot.Y)
				end
				if seen and lowX < maxX and highX > minX and lowY < maxY and highY > minY then
					return true
				end
			end
		end
		return false
	end

	-- The gantry sign's text (SurfaceGuis don't draw in a ViewportFrame). It is an opaque 2D label
	-- over the viewport, so it's left out when a car (a Rage Mode flyer) is in front of the sign.
	local sign = anchors.sign
	local signTexts = PhoneCatalog.SignTexts
	if sign and #signTexts > 0 then
		local cf, size = sign.cframe, sign.size
		local face = size.Z / 2 + 0.05
		local centre = project((cf * CFrame.new(0, 0, face)).Position)
		local left = project((cf * CFrame.new(-size.X / 2, 0, face)).Position)
		local right = project((cf * CFrame.new(size.X / 2, 0, face)).Position)
		local top = project((cf * CFrame.new(0, size.Y / 2, face)).Position)
		local low = project((cf * CFrame.new(0, -size.Y / 2, face)).Position)
		if centre and left and right and top and low
			and centre.X > 0 and centre.X < 1 and centre.Y > 0 and centre.Y < bottom then
			local across = Vector2.new((right.X - left.X) * rootW, (right.Y - left.Y) * rootH)
			local tall = Vector2.new((low.X - top.X) * rootW, (low.Y - top.Y) * rootH).Magnitude
			local signDistance = ((cf * CFrame.new(0, 0, face)).Position - cameraPos).Magnitude
			local covered = carInFront(
				math.min(left.X, right.X, top.X, low.X), math.min(left.Y, right.Y, top.Y, low.Y),
				math.max(left.X, right.X, top.X, low.X), math.max(left.Y, right.Y, top.Y, low.Y),
				signDistance
			)
			if across.Magnitude >= 30 and not covered then
				local board = label(root, {
					Name = "Sign",
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.fromScale(centre.X, centre.Y),
					Size = UDim2.fromOffset(across.Magnitude * 0.96, tall * 0.92),
					Rotation = math.deg(math.atan2(across.Y, across.X)),
					BackgroundTransparency = 0,
					BackgroundColor3 = rgb(20, 110, 60),
					BorderSizePixel = 0,
					Font = Enum.Font.BuilderSansExtraBold,
					Text = signTexts[roll(seed, 9, #signTexts)],
					TextColor3 = Color3.new(1, 1, 1),
					TextWrapped = true,
					ZIndex = z + 1,
				})
				local edge = Instance.new("UIStroke")
				edge.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
				edge.Color = Color3.new(1, 1, 1)
				edge.Thickness = 1
				edge.Parent = board
			end
		end
	end

	-- 2D marks a prop asked for (the breakdown's smoke puffs).
	for index, mark in propResult.marks do
		local spot = project(mark.at)
		if mark.kind == "puff" and spot and spot.X > 0 and spot.X < 1 and spot.Y > 0 and spot.Y < 1 then
			local size = math.floor(rootH * (0.08 + index * 0.025))
			local puff = Instance.new("Frame")
			puff.Name = "Puff"
			puff.AnchorPoint = Vector2.new(0.5, 0.5)
			puff.Position = UDim2.fromScale(spot.X, spot.Y)
			puff.Size = UDim2.fromOffset(size, size)
			puff.BackgroundColor3 = rgb(170, 170, 176)
			puff.BackgroundTransparency = 0.25
			puff.BorderSizePixel = 0
			puff.ZIndex = z + 1
			corner(puff, 1)
			puff.Parent = root
		end
	end

	if opts.overlays ~= false then
		local overlayOpts = table.clone(opts)
		overlayOpts.safeBottom = safeBottom -- of the root
		overlayOpts.safeHolder = safeHolder -- of the holder (the instant camera's handwritten line)
		Overlays.decorate(holder, info, post, width, height, overlayOpts)
	end

	-- Stickers: emoji on white backings, over a car (or a fixed spot), drawn over the 3D. One whose
	-- spot is off the picture is dropped, except over the car the camera sits in (the dashboard).
	if opts.stickers ~= false then
		local fields = PhoneCatalog.fields(post)
		local scale = rootW / DESIGN_WIDTH
		local smallest = PC.MinStickerPx + 0.05 * rootH
		for _, sticker in stage.stickers do
			local spot = nil
			if sticker.over and sticker.over == hidden then
				spot = DASHBOARD_SPOT
			else
				local over = if sticker.over then placed[sticker.over] else sticker.at
				if over then
					spot = project(over + Vector3.new(0, sticker.up or 0, 0))
				end
			end
			if spot and spot.X >= 0 and spot.X <= 1 and spot.Y >= 0 and spot.Y <= 1 then
				local px = (sticker.size or 28) * scale
				local eventFocus = eventName and propResult.focus[eventName]
				if sticker.text == "{eventEmoji}" and eventFocus and inFrame(eventFocus) then
					px = 20 * scale -- the event's 3D prop is in the picture: the emoji is just a badge
				end
				px = math.max(px, smallest)
				local box = px * 1.2
				local hx, hy = box / 2 / math.max(rootW, 1), box / 2 / math.max(rootH, 1)
				local backing = Instance.new("Frame")
				backing.Name = "Sticker"
				backing.AnchorPoint = Vector2.new(0.5, 0.5)
				backing.Position = UDim2.fromScale(math.clamp(spot.X, hx, math.max(hx, 1 - hx)), math.clamp(spot.Y, hy, math.max(hy, bottom - hy)))
				backing.Size = UDim2.fromOffset(box, box)
				backing.BackgroundColor3 = Color3.new(1, 1, 1)
				backing.BackgroundTransparency = 0.15
				backing.BorderSizePixel = 0
				backing.Rotation = sticker.rot or 0
				backing.ZIndex = z + 6
				corner(backing, 1)
				label(backing, {
					Name = "Emoji",
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.fromScale(0.5, 0.5),
					Size = UDim2.fromScale(0.84, 0.84),
					Text = PhoneCatalog.fill(sticker.text, fields),
					Font = Enum.Font.BuilderSansExtraBold,
					ZIndex = z + 7,
				})
				backing.Parent = root
			end
		end
	end

	-- The comic sound-word burst ("SCREECH!"), on shots without a HUD.
	local sounds = stage.sound
	if opts.burst ~= false and shot.burst ~= false and not shot.hud and not lod and look.s ~= "dashcam"
		and sounds and #sounds > 0 and roll(seed, 8, 3) ~= 1 then
		local anchor = subjectScreen or Vector2.new(0.5, 0.5)
		local size = math.floor(0.3 * rootH)
		local burst = Instance.new("Frame")
		burst.Name = "Burst"
		burst.AnchorPoint = Vector2.new(0.5, 0.5)
		burst.Position = UDim2.fromScale(math.clamp(anchor.X - 0.18, 0.15, 0.85), math.clamp(anchor.Y - 0.2, 0.15, math.max(0.15, math.min(0.85, bottom - 0.15))))
		burst.Size = UDim2.fromOffset(size * 1.6, size)
		burst.BackgroundTransparency = 1
		burst.Rotation = seed % 21 - 10
		burst.ZIndex = z + 8
		for index, spec in { { rgb(255, 130, 0), 45 }, { rgb(255, 214, 0), 0 } } do
			local square = Instance.new("Frame")
			square.Name = "Square"
			square.AnchorPoint = Vector2.new(0.5, 0.5)
			square.Position = UDim2.fromScale(0.5, 0.5)
			square.Size = UDim2.fromOffset(size, size)
			square.BackgroundColor3 = spec[1]
			square.Rotation = spec[2]
			square.BorderSizePixel = 0
			square.ZIndex = z + 8 + index
			corner(square, 0.15)
			square.Parent = burst
		end
		local word = label(burst, {
			Name = "Word",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(1, 0.55),
			Font = Enum.Font.LuckiestGuy,
			Text = sounds[roll(seed, 7, #sounds)],
			TextColor3 = Color3.new(1, 1, 1),
			ZIndex = z + 11,
		})
		local outline = Instance.new("UIStroke")
		outline.Color = Color3.new(0, 0, 0)
		outline.Thickness = math.max(1, rootW / 120)
		outline.LineJoinMode = Enum.LineJoinMode.Round
		outline.Parent = word
		burst.Parent = root
	end

	return info
end

return Stage
