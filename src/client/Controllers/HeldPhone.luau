--[[
	HeldPhone: the phone in your left hand in first person, with the phone's own UI on its screen
	(Landon 2026-12-04: "make the player hold up the phone in their hand while in the car, in their
	left hand, like the phone is modeled in their hand with the current phone's UI").
	Brief: docs/PHONE_AND_FIRST_PERSON.md, "The phone in your hand". Numbers: Config.FirstPerson.PhoneModel.

	A helper of FirstPersonController (not a controller of its own: it isn't in Main.client's ORDER).
	First person already raises a 3D hand under the 2D phone; this adds a 3D handset in that hand and
	moves the phone's existing UI (the very Frame PhoneController builds, never a copy) onto the
	handset's screen through a SurfaceGui, so every tap, scroll and text box keeps working.

	Why it's built like this
	  - Same picture as the flat phone. The handset sits on a plane square to the view at `Distance`
	    studs and is sized so its screen covers exactly the rect the 2D phone covers on screen
	    (PhoneController.frameRect, which measures an invisible stand-in while the UI is moved). Text
	    stays as readable as today, and CanvasSize matches the 2D frame's design pixels (times
	    CanvasScale for sharpness, undone by a UIScale) so the layout doesn't change by a pixel.
	  - Scale doesn't change the picture: a phone twice as near and half as big looks the same. So the
	    distance is free, and it's chosen for input. SurfaceGui taps are raycast from the camera, and
	    your own car's parts are still there when first person hides them (LocalTransparencyModifier),
	    so the phone is held nearer than the windscreen and dash, and moved nearer still when a check
	    ray finds anything in the way (never nearer than MinDistance: the near plane is 0.1-0.5 studs
	    by platform). The hand comes along at the same scale (FirstPersonController.layoutHand).
	  - The SurfaceGui lives in PlayerGui with Adornee = the screen part: a SurfaceGui gets input only
	    from PlayerGui, and a ViewportFrame (every HonkGram still, the Camera viewfinder) renders in one
	    only there. ResetOnSpawn is off, or a respawn would destroy the phone UI inside it.
	    AlwaysOnTop: the cockpit can't hide it and world lighting doesn't shade it. It is still a 3D
	    layer, though: every ScreenGui draws over it (so it goes flat under EffectsController's
	    overlay, below), and whether Lighting's post effects (the night ColorCorrection grade,
	    Brights' bloom) tint it is unchecked: look in Studio at night. The screen part is an invisible 0.1-stud slab (thin parts near the camera
	    drop SurfaceGui taps), and the visible glass and body are separate parts that take no queries.
	  - Parts live under the camera, like first person's cockpit: local only, and not under your
	    character (first person hides every part of that). Nothing here goes over the network.
	  - Placed at Camera + 4 with the hand, after EffectsController's shakes, so it stays put on
	    screen while the world shakes; a small sway of its own follows the car's turning and bumps
	    and never moves the camera.

	The flat 2D phone stays (the UI moves back into its ScreenGui) whenever the 3D screen would be
	worse. For the whole device: PhoneModel.Enabled = false, VR, touch screens unless OnTouch (small
	tap targets, and a SurfaceGui TextBox shows floating text on mobile), or after an error here (one
	[RoadRage] warning). Then nothing is built and first person's hand is exactly as before. For the
	moment, with the handset still in the hand (square to the view, its tilt, roll and sway faded out
so its outline matches) and the flat UI drawn over it in the same place:
	a gamepad (selection doesn't move into SurfaceGuis), a screen in FlatScreens (Texts: Roblox's
	TextChannelWindow), anything in EffectsController's RoadRageFx overlay over the phone (Mud,
	Splash, Brights, flashes: a ScreenGui would draw over the handset; the flat phone draws over it),
	a phone smaller than MinScreenPixels, and a check ray blocked even at MinDistance. The UI never
	moves while one of its text boxes has focus (that would drop the typing), except for an effect,
	and then the box gets its focus back. Going flat, the handset turns square at once behind it.
	The reason is on the SurfaceGui's FlatBecause attribute (and the blocking part on BlockedBy), for
	checking in Studio. Third person is untouched: this only runs while first person's hand shows.

	API (FirstPersonController only)
	  HeldPhone.start(controllers)
	  HeldPhone.update(camera, holding, rect, settled)   every frame from first person's step
	      holding: the hand is up (or lowering); rect: PhoneController.frameRect() (nil = closed);
	      settled: first person's glide has finished (the way is only checked from the seat)
	  HeldPhone.place(camera, rect, raise, side, yawRate, upSpeed, dt): (CFrame?, number, number)
	      at Camera + 4: places the handset and returns the hand's frame (the phone's bottom centre,
	      +Z toward the camera), the phone's width in studs and the hand's scale; nil = no handset
	      (first person places its hand as before)
	  HeldPhone.release()                                put the UI back, remove the handset
	  HeldPhone.isMounted(): boolean                     the UI is on the 3D screen now
]]

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local UI = require(script.Parent:WaitForChild("UI"))

local HeldPhone = {}

local FC = Config.FirstPerson
local PM = FC and FC.PhoneModel
local player = Players.LocalPlayer

local phoneApi = nil -- PhoneController
local broken = false -- set after an error: the flat phone for the rest of the session
local model = nil -- { folder, parts, list, offsets, cframes, width, height, side }
local gui = nil -- the SurfaceGui (made once, kept in PlayerGui)
local holder = nil -- the Frame in it that the phone's UI is parented to
local mounted = false
local flatUntil = 0 -- after going flat for a passing reason, stay flat at least until then
local goal = PM and PM.Distance or 0.7 -- the distance the way is clear to (last check)
local distance = goal -- the distance used now (nearer at once, back out slowly)
local blocked = false -- the way is blocked even at MinDistance
local nextCheck = 0
local sway = { x = 0, y = 0, vx = 0, vy = 0, up = nil }
-- How much of its own pose (tilt, roll, sway) the handset shows: 1 with the UI on it (or lowering
-- after closing), 0 while the flat UI is drawn over it, so the flat phone's rectangle lines up with
-- the handset behind it instead of a tilted, rolled body poking out at its corners.
local pose = 1
local poseGoal = 1

local FX_GUI = "RoadRageFx" -- EffectsController's full-screen overlay (whyFlat "effect")

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.IgnoreWater = true

--------------------------------------------------------------------------------------------------
-- The handset (parts under the camera)
--------------------------------------------------------------------------------------------------

local function newPart(parent: Instance, name: string, color: Color3, transparency: number): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Anchored = true
	part.CanCollide = false -- also what lets CanQuery count on the screen part
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Massless = true
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth
	part.Material = Enum.Material.SmoothPlastic
	part.Color = color
	part.Transparency = transparency
	part.Size = Vector3.new(0.1, 0.1, 0.1)
	part.Parent = parent
	return part
end

local BODY = { "Wide", "Tall", "Corner1", "Corner2", "Corner3", "Corner4" }

local function buildModel(camera: Camera)
	local folder = Instance.new("Folder")
	folder.Name = "RoadRageHeldPhone"
	local parts, list = {}, {}
	local function add(name: string, color: Color3, transparency: number): Part
		local part = newPart(folder, name, color, transparency)
		parts[name] = part
		table.insert(list, part)
		return part
	end
	-- The screen the UI is drawn on: invisible, and the only part here that takes queries (taps).
	local screen = add("Screen", PM.GlassColor, 1)
	screen.CanQuery = true
	-- What shows when the UI isn't on it (the phone lowering after closing, or the flat fallback).
	local glass = add("Glass", PM.GlassColor, 0)
	glass.Reflectance = 0.08
	for _, name in BODY do
		local part = add(name, PM.BodyColor, 0)
		if string.sub(name, 1, 6) == "Corner" then
			part.Shape = Enum.PartType.Cylinder
		end
	end
	add("Bump", PM.BumpColor, 0)
	local light = Instance.new("SurfaceLight")
	light.Face = Enum.NormalId.Back -- toward the camera: the screen's glow on the hand
	light.Brightness = PM.ScreenLight
	light.Range = PM.ScreenLightRange
	light.Color = PM.ScreenColor
	light.Angle = 90
	light.Shadows = false
	light.Enabled = false
	light.Parent = glass
	model = {
		folder = folder,
		parts = parts,
		list = list,
		light = light,
		offsets = table.create(#list, CFrame.identity),
		cframes = table.create(#list, CFrame.identity),
		width = 0,
		height = 0,
	}
	folder.Parent = camera
end

local function destroyModel()
	if model then
		model.folder:Destroy()
		model = nil
	end
end

-- The UI's corner radius as a fraction of the phone's width (the body's corners follow it).
local function cornerFraction(): number
	local frame = phoneApi and phoneApi.frame and phoneApi.frame()
	local corner = frame and frame:FindFirstChildOfClass("UICorner")
	if corner and frame.Size.X.Offset > 0 then
		return corner.CornerRadius.Offset / frame.Size.X.Offset
	end
	return PM.CornerRadius
end

-- Sizes and offsets for a screen `w` x `h` studs. The frame: origin at the screen's centre, X right,
-- Y up, +Z toward the camera; the screen's face (where the UI is) is the plane z = 0.
local function layoutModel(w: number, h: number)
	local p, o = model.parts, model.offsets
	local depth = PM.ScreenDepth
	p.Screen.Size = Vector3.new(w, h, depth)
	o[1] = CFrame.new(0, 0, -depth / 2)
	-- The glass: inside the UI's own bezel, just behind the face.
	local inset = PM.GlassInset * w
	local g = w * 0.01
	p.Glass.Size = Vector3.new(w - 2 * inset, h - 2 * inset, g)
	o[2] = CFrame.new(0, 0, -(w * 0.004 + g / 2))
	-- The body: a rounded slab a rim wider than the UI (two crossed blocks and four round corners).
	local rim = PM.Rim * w
	local t = PM.Thickness * w
	local ax, ay = w / 2 + rim, h / 2 + rim
	local r = math.min(cornerFraction() * w + rim, ax, ay)
	local z = -(w * 0.006 + t / 2)
	p.Wide.Size = Vector3.new(2 * ax, 2 * (ay - r), t)
	o[3] = CFrame.new(0, 0, z)
	p.Tall.Size = Vector3.new(2 * (ax - r), 2 * ay, t)
	o[4] = CFrame.new(0, 0, z)
	local i = 4
	for _, corner in { Vector2.new(-1, -1), Vector2.new(1, -1), Vector2.new(-1, 1), Vector2.new(1, 1) } do
		i += 1
		local part = p["Corner" .. (i - 4)]
		part.Size = Vector3.new(t, 2 * r, 2 * r) -- a cylinder's axis is its X: turned to face you
		o[i] = CFrame.new(corner.X * (ax - r), corner.Y * (ay - r), z) * CFrame.Angles(0, math.pi / 2, 0)
	end
	-- The camera bump on the back, top corner (nobody sees it from the front; it's there as the
	-- phone comes up).
	local bump = PM.BumpSize * w
	local bd = w * 0.03
	p.Bump.Size = Vector3.new(bump, bump, bd)
	o[i + 1] = CFrame.new(ax - r * 0.5 - bump / 2, ay - r * 0.5 - bump / 2, z - t / 2 - bd / 2)
	model.width, model.height = w, h
end

--------------------------------------------------------------------------------------------------
-- The SurfaceGui and moving the UI
--------------------------------------------------------------------------------------------------

local function ensureGui(): boolean
	if gui and gui.Parent then
		return true
	end
	local frame = phoneApi and phoneApi.frame and phoneApi.frame()
	if not frame then
		return false
	end
	local size = Vector2.new(frame.Size.X.Offset, frame.Size.Y.Offset)
	if size.X <= 0 or size.Y <= 0 then
		return false
	end
	local k = math.max(PM.CanvasScale, 1)
	gui = Instance.new("SurfaceGui")
	gui.Name = "RoadRageHeldPhone"
	gui.ResetOnSpawn = false -- a respawn must never destroy the phone's UI while it's in here
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling -- as the phone's own ScreenGui
	gui.Face = Enum.NormalId.Back -- the screen part's face toward the camera
	gui.SizingMode = Enum.SurfaceGuiSizingMode.FixedSize
	gui.CanvasSize = size * k
	gui.AlwaysOnTop = PM.AlwaysOnTop
	gui.LightInfluence = PM.LightInfluence
	gui.Brightness = PM.Brightness
	gui.ClipsDescendants = true
	gui.Enabled = false
	-- Never WaitForChild here: this runs inside a render step. PhoneController already built its
	-- ScreenGui in PlayerGui, so it's there whenever the phone is.
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		gui:Destroy()
		gui = nil
		return false
	end
	holder = Instance.new("Frame")
	holder.Name = "Canvas"
	holder.BackgroundTransparency = 1
	holder.BorderSizePixel = 0
	holder.Size = UDim2.fromOffset(size.X, size.Y) -- the 2D frame's design pixels...
	local scale = Instance.new("UIScale")
	scale.Scale = k -- ...drawn k times bigger, for sharper text
	scale.Parent = holder
	holder.Parent = gui
	gui.Parent = playerGui
	return true
end

local function setMounted(on: boolean)
	if on == mounted then
		return
	end
	if on then
		if not (model and ensureGui()) then
			return
		end
		gui.Adornee = model.parts.Screen
		mounted = phoneApi.mount(holder) == true
		gui.Enabled = mounted
	else
		mounted = false
		if phoneApi and phoneApi.mount then
			phoneApi.mount(nil)
		end
		if gui then
			gui.Enabled = false
		end
	end
	if model then
		model.light.Enabled = mounted and PM.ScreenLight > 0
	end
end

local function typingInPhone(): boolean
	local box = UserInputService:GetFocusedTextBox()
	local frame = phoneApi.frame and phoneApi.frame()
	return box ~= nil and frame ~= nil and box:IsDescendantOf(frame)
end

local function isGamepad(inputType: Enum.UserInputType): boolean
	return string.sub(inputType.Name, 1, 7) == "Gamepad"
end

-- Something of EffectsController's (Mud, Splash, Brights, flashes, the Rage Mode tint...) is drawn
-- where the phone is. Every ScreenGui draws above a SurfaceGui, AlwaysOnTop or not, so on the
-- handset the phone would sit under the dirt; the flat phone (DisplayOrder 6) draws above it (5).
local function effectOver(rect: Rect): boolean
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	local fx = playerGui and playerGui:FindFirstChild(FX_GUI)
	if not (fx and fx:IsA("ScreenGui") and fx.Enabled) then
		return false
	end
	for _, child in fx:GetChildren() do
		if child:IsA("GuiObject") and child.Visible then
			-- Both in screen pixels from the top (the overlay ignores the inset; frameRect adds it).
			local min, size = child.AbsolutePosition, child.AbsoluteSize
			if min.X < rect.Max.X and min.X + size.X > rect.Min.X and min.Y < rect.Max.Y and min.Y + size.Y > rect.Min.Y then
				return true
			end
		end
	end
	return false
end

-- Why the UI should be drawn flat right now (nil = it can go on the 3D screen).
local function whyFlat(rect: Rect): string?
	local frame = phoneApi.frame and phoneApi.frame()
	if not frame then
		return "no phone"
	end
	if (phoneApi.openedWithGamepad and phoneApi.openedWithGamepad()) or isGamepad(UserInputService:GetLastInputType()) then
		return "gamepad"
	end
	local selected = GuiService.SelectedObject
	if selected and selected:IsDescendantOf(frame) then
		return "gamepad"
	end
	local screen = phoneApi.screen and phoneApi.screen()
	if screen and PM.FlatScreens[screen] then
		return "screen"
	end
	if effectOver(rect) then
		return "effect"
	end
	if rect.Width < PM.MinScreenPixels then
		return "small"
	end
	if blocked then
		return "blocked"
	end
	return nil
end

--------------------------------------------------------------------------------------------------
-- Keeping taps reachable: rays from the camera to the screen, as SurfaceGui input is raycast
--------------------------------------------------------------------------------------------------

local CHECK_POINTS = { Vector2.zero, Vector2.new(-1, -1), Vector2.new(1, -1), Vector2.new(-1, 1), Vector2.new(1, 1) }

local function checkWay(camera: Camera, rect: Rect)
	local viewport = camera.ViewportSize
	if viewport.Y <= 0 then
		return
	end
	local far = PM.Distance
	local spp = 2 * far * math.tan(math.rad(camera.FieldOfView) / 2) / viewport.Y
	local cx = (rect.Min.X + rect.Width / 2 - viewport.X / 2) * spp
	local cy = (viewport.Y / 2 - (rect.Min.Y + rect.Height / 2)) * spp
	local hw, hh = rect.Width * spp * 0.42, rect.Height * spp * 0.42
	local camCF = camera.CFrame
	local origin = camCF.Position
	rayParams.FilterDescendantsInstances = { model.folder }
	local nearest, hitBy = 1, nil
	for _, corner in CHECK_POINTS do
		local target = camCF:PointToWorldSpace(Vector3.new(cx + corner.X * hw, cy + corner.Y * hh, -far))
		local result = workspace:Raycast(origin, target - origin, rayParams)
		if result then
			-- Depth scales along the ray, so a hit at fraction t is at depth far * t.
			local t = (result.Position - origin).Magnitude / (target - origin).Magnitude
			if t < nearest then
				nearest, hitBy = t, result.Instance
			end
		end
	end
	local clear = far * nearest - PM.ClearMargin
	blocked = clear < PM.MinDistance
	goal = math.clamp(clear, PM.MinDistance, far)
	if gui then
		gui:SetAttribute("BlockedBy", if hitBy then hitBy:GetFullName() else nil)
	end
end

--------------------------------------------------------------------------------------------------
-- Sway (the phone only: the camera never moves for it)
--------------------------------------------------------------------------------------------------

local function stepSway(yawRate: number, upSpeed: number, dt: number)
	dt = math.clamp(dt, 0, 1 / 20)
	local up = if sway.up then sway.up + (upSpeed - sway.up) * (1 - math.exp(-20 * dt)) else upSpeed
	local kick = if sway.up then up - sway.up else 0
	sway.up = up
	-- Out of a turn (turning left swings it right), and down for a moment when the car is thrown up.
	local target = math.clamp(yawRate * PM.SwayPerYaw, -PM.MaxSway, PM.MaxSway)
	sway.vy -= kick * PM.BumpKick
	sway.vx += (PM.SwayStiffness * (target - sway.x) - PM.SwayDamping * sway.vx) * dt
	sway.vy += (PM.SwayStiffness * -sway.y - PM.SwayDamping * sway.vy) * dt
	sway.x = math.clamp(sway.x + sway.vx * dt, -PM.MaxSway, PM.MaxSway)
	sway.y = math.clamp(sway.y + sway.vy * dt, -PM.MaxSway, PM.MaxSway)
end

--------------------------------------------------------------------------------------------------
-- Every frame
--------------------------------------------------------------------------------------------------

-- The whole device can use the 3D phone (else nothing is built: first person's hand as before).
local function deviceAllows(): boolean
	return PM ~= nil
		and PM.Enabled == true
		and not broken
		and phoneApi ~= nil
		and phoneApi.mount ~= nil
		and not UserInputService.VREnabled
		and (not UI.isTouch or PM.OnTouch == true)
end

local function fail(err: any)
	if broken then
		return
	end
	broken = true
	warn("[RoadRage] The phone in your hand turned off after an error (the flat phone stays): " .. tostring(err))
	pcall(setMounted, false)
	mounted = false
	-- If that failed halfway, still never leave the phone's UI stranded in the SurfaceGui (its
	-- adornee is about to go): back to its flat spot, and the SurfaceGui off.
	pcall(function()
		phoneApi.mount(nil)
	end)
	if gui then
		pcall(function()
			gui.Enabled = false
		end)
	end
	pcall(destroyModel)
	model = nil
end

local function update(camera: Camera?, holding: boolean, rect: Rect?, settled: boolean)
	if not holding or not camera or not deviceAllows() then
		setMounted(false)
		destroyModel()
		return
	end
	if model and model.folder.Parent ~= camera then
		setMounted(false) -- the camera was replaced: its parts went with it
		destroyModel()
	end
	if not model then
		buildModel(camera)
		sway.x, sway.y, sway.vx, sway.vy, sway.up = 0, 0, 0, 0, nil
		distance = goal
		pose = poseGoal
	end
	ensureGui() -- made before it's first needed, so its FlatBecause / BlockedBy show from the start
	if not rect then
		setMounted(false) -- closed: the phone lowers with a dark screen (in the pose it had)
		return
	end
	local now = os.clock()
	if settled and now >= nextCheck then
		nextCheck = now + PM.CheckSeconds
		checkWay(camera, rect)
	end
	local reason = whyFlat(rect)
	if reason and reason ~= "screen" then
		flatUntil = now + PM.FlatHoldSeconds
	end
	local want = reason == nil and now >= flatUntil
	local wasMounted = mounted
	-- Never while a text box in the phone has focus: moving it would drop the typing. Except under
	-- an effect, which would hide the phone: then it goes flat and the box gets its focus back.
	if want ~= mounted then
		if not typingInPhone() then
			setMounted(want)
		elseif reason == "effect" then
			local box = UserInputService:GetFocusedTextBox() :: TextBox
			local cursor = box.CursorPosition
			setMounted(false)
			if box.Parent and not box:IsFocused() then
				box:CaptureFocus()
				box.CursorPosition = cursor
			end
		end
	end
	-- Going flat, the handset turns square at once (not eased) so it lines up behind the flat UI the
	-- same frame instead of its rolled corners poking out round it. Back on, it eases its pose in.
	if wasMounted and not mounted then
		pose = 0
	end
	poseGoal = if mounted then 1 else 0
	if gui and gui:GetAttribute("FlatBecause") ~= reason then
		gui:SetAttribute("FlatBecause", reason)
	end
end

local function place(camera: Camera, rect: Rect, raise: number, side: number, yawRate: number, upSpeed: number, dt: number)
	if not model or model.folder.Parent ~= camera then
		return nil, 0, 1
	end
	local viewport = camera.ViewportSize
	if viewport.Y <= 0 then
		return nil, 0, 1
	end
	-- Nearer at once (taps must reach it), back out gently.
	if goal < distance then
		distance = goal
	else
		distance += (goal - distance) * (1 - math.exp(-PM.GrowRate * math.clamp(dt, 0, 0.1)))
	end
	local d = distance
	-- A plane square to the view at depth d: one pixel is spp studs on it, so the screen covers the
	-- 2D phone's rect exactly.
	local spp = 2 * d * math.tan(math.rad(camera.FieldOfView) / 2) / viewport.Y
	local w, h = rect.Width * spp, rect.Height * spp
	if math.abs(w - model.width) > model.width * 0.003 or math.abs(h - model.height) > model.height * 0.003 then
		layoutModel(w, h)
	end
	local cx = (rect.Min.X + rect.Width / 2 - viewport.X / 2) * spp
	local cy = (viewport.Y / 2 - (rect.Min.Y + rect.Height / 2)) * spp
	stepSway(yawRate, upSpeed, dt)
	pose += (poseGoal - pose) * (1 - math.exp(-PM.PoseRate * math.clamp(dt, 0, 0.1)))
	local sx, sy = sway.x * pose, sway.y * pose
	local scale = d / FC.Hand.Distance -- the hand was laid out for Hand.Distance
	local drop = (1 - raise) * FC.Hand.RaiseDrop * scale
	local camCF = camera.CFrame
	local frame = CFrame.new(camCF:PointToWorldSpace(Vector3.new(cx, cy, -d)))
		* camCF.Rotation
		* CFrame.new(sx * w, sy * w - drop, 0)
		-- Leaned back toward the face, its top a little toward the screen's middle (square to the
		-- view while the flat UI is drawn over it).
		* CFrame.Angles(-math.rad(PM.Tilt) * pose, 0, (math.rad(PM.Roll * side) - sx * PM.SwayRoll) * pose)
	for index, offset in model.offsets do
		model.cframes[index] = frame * offset
	end
	workspace:BulkMoveTo(model.list, model.cframes, Enum.BulkMoveMode.FireCFrameChanged)
	return frame * CFrame.new(0, -h / 2, 0), w, scale
end

--------------------------------------------------------------------------------------------------
-- API
--------------------------------------------------------------------------------------------------

function HeldPhone.start(controllers)
	phoneApi = controllers and controllers.PhoneController
end

function HeldPhone.update(camera: Camera?, holding: boolean, rect: Rect?, settled: boolean)
	if broken then
		return
	end
	local ok, err = pcall(update, camera, holding, rect, settled)
	if not ok then
		fail(err)
	end
end

function HeldPhone.place(camera: Camera, rect: Rect, raise: number, side: number, yawRate: number, upSpeed: number, dt: number): (CFrame?, number, number)
	if broken or not model then
		return nil, 0, 1
	end
	local ok, frame, w, scale = pcall(place, camera, rect, raise, side, yawRate, upSpeed, dt)
	if not ok then
		fail(frame)
		return nil, 0, 1
	end
	return frame, w, scale
end

function HeldPhone.release()
	local ok, err = pcall(function()
		setMounted(false)
		destroyModel()
	end)
	if not ok then
		fail(err)
	end
end

function HeldPhone.isMounted(): boolean
	return mounted
end

return HeldPhone
