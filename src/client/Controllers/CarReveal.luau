--[[ The delivery: the full-screen moment a car becomes yours (design: docs/GARAGE.md, "The delivery").

	Every new car gets it, whether it came out of a crate, was bought at the dealership or arrived
	with a game pass. It plays over everything, in four beats:
	  1. arrive   the car stands on a turntable as a dark silhouette, under a cover of shadow
	  2. climb    the light steps up one rarity at a time (grey, green, blue, purple, gold) and stops
	              at the car's own: the longer it climbs, the better the car
	  3. reveal   a flash, the car in full colour, its name
	  4. papers   who it is registered to, its number in your collection, its set, its numbers,
	              then DRIVE IT
	A duplicate out of a crate gets a short version that ends on the cash it was traded in for.

	This is presentation only. The server has already rolled the crate and granted the car before
	any of it plays, a tap skips straight to the reveal, and any error closes it: the delivery must
	never stand between the player and their car. The climb shows the rarity that was rolled; it
	never suggests a chance that wasn't there (the odds are on the crate's DETAILS sheet).

	GarageView owns one of these and feeds it:
	  reveal.play(item)   item = { entry, rarity?, condition?, known?, source, duplicate?, cash?, info?, onDrive?,
	                               onCustomize?, onDone?, onFail? }   (queued when one is already playing)
	  reveal.busy()       true while one is on screen
	  reveal.close()      drop everything; each dropped item's onFail runs if its car was never shown
	                      (else its onDone) ]]
local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local UI = require(script.Parent.UI)
local Catalog = require(RS.RoadRage.CarCatalog)
local Config = require(RS.RoadRage.Config)
local Body = require(RS.RoadRage.CarBody)
local C = UI.Colors
local RC = Config.Collection.Reveal
local CarReveal = {}

local DW, DH = 720, 430 -- the design size; one UIScale fits it to the screen
local CENTRE_Y = 138 -- middle of the car's stage
local SHADOW = Color3.fromRGB(30, 38, 60) -- ViewportFrame tint that turns the car into a silhouette (a shade lighter than the backdrop, or it vanishes)
local PLAIN = Color3.fromRGB(204, 220, 255) -- the host's original cars have no rarity
local RAYS = 12
local CONFETTI = 44

-- Rarity names, lowest rank first: the steps of the climb.
local LADDER = {}
for rarity in Catalog.rarities do
	table.insert(LADDER, rarity)
end
table.sort(LADDER, function(a, b)
	return Catalog.rarities[a].rank < Catalog.rarities[b].rank
end)

local function money(amount: number): string
	local text = tostring(math.floor(amount + 0.5))
	local out = text:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return "$" .. (if out:sub(1, 1) == "," then out:sub(2) else out)
end

local function text(parent, x, y, w, h, size, color, font)
	return UI.new("TextLabel", { Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h),
		BackgroundTransparency = 1, Font = font or UI.Font, TextSize = size, TextColor3 = color,
		Text = "", TextXAlignment = Enum.TextXAlignment.Center, Parent = parent })
end

local function play(id: string?, volume: number, pitch: number?)
	if type(id) ~= "string" or id == "" then
		return
	end
	local sound = Instance.new("Sound")
	sound.SoundId = id
	sound.Volume = volume
	sound.PlaybackSpeed = pitch or 1
	sound.Parent = SoundService
	sound.Ended:Once(function()
		sound:Destroy()
	end)
	sound:Play()
	task.delay(8, function()
		sound:Destroy() -- a sound that never loads never ends
	end)
end

-- `tools` = { build = (entry, parent) -> Model, aim = (camera, entry, angle, lift) }: the book's own
-- helpers, so the car here is built and framed exactly like its card.
function CarReveal.new(layer: LayerCollector, tools)
	local reveal = {}
	local queue = {}
	local now = nil -- the delivery on screen: { item, t, phase, step, ... }
	local model, table_ = nil, nil
	local angle = 0
	local connection = nil

	-- A button, so it swallows every tap meant for what is behind it. Oversized: the layer may or
	-- may not ignore the top bar's inset.
	local root = UI.new("TextButton", { Name = "CarDelivery", Text = "", AutoButtonColor = false, Selectable = false,
		Position = UDim2.new(0, -40, 0, -120), Size = UDim2.new(1, 80, 1, 240), BackgroundColor3 = C.Ink,
		BackgroundTransparency = 0.06, BorderSizePixel = 0, Visible = false, ZIndex = 60, Parent = layer })
	local stage = UI.new("Frame", { Name = "Stage", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
		Size = UDim2.fromOffset(DW, DH), BackgroundTransparency = 1, Parent = root })
	local scale = UI.new("UIScale", { Parent = stage })

	-- Light rays behind the car, in the colour the climb has reached.
	local rays = {}
	for i = 1, RAYS do
		local ray = UI.new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(DW / 2, CENTRE_Y),
			Size = UDim2.fromOffset(10, 620), BackgroundColor3 = C.Muted, BorderSizePixel = 0, Rotation = (i - 1) * (180 / RAYS),
			Parent = stage })
		UI.new("UIGradient", { Rotation = 90, Parent = ray, Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(0.5, 0.45), NumberSequenceKeypoint.new(1, 1) }) })
		rays[i] = ray
	end

	-- A soft light behind the car, so the silhouette has something to stand against.
	local backlight = UI.new("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(DW / 2, CENTRE_Y),
		Size = UDim2.fromOffset(430, 190), BackgroundColor3 = C.Muted, BackgroundTransparency = 0.8, BorderSizePixel = 0,
		Parent = stage }, { UI.corner(95) })
	local source = text(stage, 0, 4, DW, 22, 15, C.Muted)
	local view = UI.new("ViewportFrame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(DW / 2, CENTRE_Y),
		Size = UDim2.fromOffset(460, 214), BackgroundTransparency = 1, Ambient = Color3.fromRGB(183, 194, 218),
		LightColor = Color3.fromRGB(255, 245, 224), LightDirection = Vector3.new(-1, -1, -0.6), Parent = stage })
	local camera = Instance.new("Camera")
	camera.FieldOfView = 30
	camera.Parent = view
	view.CurrentCamera = camera
	local viewScale = UI.new("UIScale", { Parent = view })

	-- The climb: one pip per rarity.
	local pips = {}
	local pipRow = UI.new("Frame", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromOffset(DW / 2, 250),
		Size = UDim2.fromOffset(#LADDER * 34 - 10, 10), BackgroundTransparency = 1, Parent = stage })
	for i = 1, #LADDER do
		pips[i] = UI.new("Frame", { Position = UDim2.fromOffset((i - 1) * 34, 0), Size = UDim2.fromOffset(24, 10),
			BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = pipRow }, { UI.corner(5) })
	end

	local name = text(stage, 20, 262, DW - 40, 44, 40, C.Text, UI.DisplayFont)
	name.AnchorPoint = Vector2.new(0.5, 0.5) -- so its pop grows from the middle
	name.Position = UDim2.fromOffset(DW / 2, 284)
	name.TextScaled = true
	UI.new("UITextSizeConstraint", { MaxTextSize = 40, MinTextSize = 16, Parent = name })
	local nameScale = UI.new("UIScale", { Parent = name })
	local line = text(stage, 20, 306, DW - 40, 20, 14, C.Muted)

	-- The papers: four cells.
	local papers = UI.new("Frame", { Position = UDim2.fromOffset(20, 332), Size = UDim2.fromOffset(DW - 40, 46),
		BackgroundTransparency = 1, Parent = stage })
	local cells = {}
	for i = 1, 4 do
		local cell = UI.new("Frame", { Position = UDim2.fromOffset((i - 1) * 172, 0), Size = UDim2.fromOffset(164, 46),
			BackgroundColor3 = C.Panel, BorderSizePixel = 0, Parent = papers }, { UI.corner(8) })
		local head = text(cell, 6, 4, 152, 13, 10, C.Muted, UI.BodyFont)
		local value = text(cell, 6, 18, 152, 22, 15, C.Text)
		value.TextTruncate = Enum.TextTruncate.AtEnd
		cells[i] = { box = cell, head = head, value = value }
	end
	local setBar = UI.new("Frame", { Position = UDim2.fromOffset(12, 40), Size = UDim2.fromOffset(140, 3),
		BackgroundColor3 = C.PanelLight, BorderSizePixel = 0, Parent = cells[3].box })
	local setFill = UI.new("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = C.Cash, BorderSizePixel = 0, Parent = setBar })

	local buttons = UI.new("Frame", { Position = UDim2.fromOffset(0, 386), Size = UDim2.fromOffset(DW, 40),
		BackgroundTransparency = 1, Visible = false, Parent = stage })
	local function makeButton(caption, color)
		return UI.new("TextButton", { Text = caption, Size = UDim2.fromOffset(170, 40), BackgroundColor3 = color,
			BorderSizePixel = 0, Font = UI.Font, TextSize = 16, TextColor3 = C.Text, AutoButtonColor = true,
			Parent = buttons }, { UI.corner(10) })
	end
	local drive = makeButton("DRIVE IT", C.Blue)
	local customize = makeButton("CUSTOMIZE", C.Purple)
	local done = makeButton("CONTINUE", C.PanelLight)
	local hint = text(stage, 0, 398, DW, 16, 11, C.Muted, UI.BodyFont)

	local flash = UI.new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1),
		BackgroundTransparency = 1, BorderSizePixel = 0, Parent = root })
	local confetti = {}
	for i = 1, CONFETTI do
		confetti[i] = { frame = UI.new("Frame", { Size = UDim2.fromOffset(8, 12), BorderSizePixel = 0, Visible = false,
			Parent = stage }), x = 0, y = 0, vx = 0, vy = 0, spin = 0 }
	end

	local function colorOf(rarity: string?): Color3
		local row = rarity and Catalog.rarities[rarity]
		return if row then row.color else PLAIN
	end
	local function paintRays(color: Color3)
		for _, ray in rays do
			ray.BackgroundColor3 = color
		end
		backlight.BackgroundColor3 = color
	end
	local function clearCar()
		if model then
			model:Destroy()
			model = nil
		end
		if table_ then
			table_:Destroy()
			table_ = nil
		end
	end
	local function hide()
		root.Visible = false
		now = nil
		clearCar()
		for _, bit in confetti do
			bit.frame.Visible = false
		end
		if connection then
			connection:Disconnect()
			connection = nil
		end
	end

	local function throwConfetti(color: Color3)
		local palette = { color, C.Text, C.Accent, C.Cash, C.Good }
		for i, bit in confetti do
			bit.x, bit.y = DW / 2 + (math.random() - 0.5) * 120, CENTRE_Y
			bit.vx, bit.vy = (math.random() - 0.5) * 900, -200 - math.random() * 520
			bit.spin = (math.random() - 0.5) * 720
			bit.frame.Position = UDim2.fromOffset(bit.x, bit.y)
			bit.frame.Rotation = 0
			bit.frame.BackgroundColor3 = palette[i % #palette + 1]
			bit.frame.Visible = true
		end
		now.confetti = true
	end

	-- Beat 3 and 4, also where a tap lands.
	local function land()
		local item = now.item
		local color = colorOf(now.rarity)
		now.phase = "landed"
		item.landed = true
		now.landedAt = os.clock()
		view.ImageColor3 = Color3.new(1, 1, 1)
		paintRays(color)
		for i, pip in pips do
			pip.BackgroundColor3 = if i <= now.rank then colorOf(LADDER[i]) else C.PanelLight
		end
		flash.BackgroundTransparency = if item.duplicate then 0.6 else 0.05
		UI.tween(flash, 0.5, { BackgroundTransparency = 1 })
		name.Text = string.upper(item.entry.spec.label or item.entry.id)
		name.TextColor3 = color
		local set = Catalog.setById[item.entry.spec.set]
		line.Text = (if now.rarity then string.upper(now.rarity) else "ORIGINAL") .. (if set then "   ·   " .. string.upper(set.label) else "")
		-- A crate copy's condition (and Signature edition) rides on the same line.
		if type(item.condition) == "string" and item.condition ~= "" then
			line.Text ..= "   ·   " .. string.upper(item.condition)
		end
		line.TextColor3 = color
		hint.Text = ""
		local info = item.info or {}
		if item.duplicate then
			cells[1].head.Text, cells[1].value.Text = "ALREADY IN YOUR GARAGE", "DUPLICATE"
			cells[2].head.Text, cells[2].value.Text = "TRADED IN FOR", "+" .. money(0)
			cells[2].value.TextColor3 = C.Cash
		else
			cells[1].head.Text, cells[1].value.Text = "REGISTERED TO", Players.LocalPlayer.DisplayName
			cells[2].head.Text = "YOUR COLLECTION"
			cells[2].value.Text = if info.number then string.format("No. %d of %d", info.number, info.total or info.number) else "NEW"
			cells[2].value.TextColor3 = C.Text
		end
		cells[3].head.Text = if info.setLabel then string.upper(info.setLabel) else "SET"
		cells[3].value.Text = if info.setTotal then string.format("%d / %d", info.setHave or 0, info.setTotal) else "-"
		cells[3].value.TextColor3 = if info.setDone then C.Cash else C.Text
		setFill.Size = UDim2.fromScale(if info.setTotal and info.setTotal > 0 then math.clamp((info.setHave or 0) / info.setTotal, 0, 1) else 0, 1)
		cells[4].head.Text = "TOP SPEED  ·  TOUGHNESS"
		cells[4].value.Text = string.format("%s  ·  %s", tostring(item.entry.spec.speed or "-"), tostring(item.entry.spec.hp or "-"))
		if not item.duplicate and (now.rank >= RC.ConfettiRank or info.setDone) then
			throwConfetti(color)
		end
		play(if now.rank >= RC.ConfettiRank and not item.duplicate then Config.Sounds.RevealBig else Config.Sounds.RevealHit, 0.7)
	end

	local function begin(item)
		clearCar()
		local rarity = item.rarity or item.entry.spec.rarity
		local row = rarity and Catalog.rarities[rarity]
		now = { item = item, rarity = if row then rarity else nil, rank = if row then row.rank else 1,
			t = 0, phase = "arrive", step = 0, nextAt = RC.IntroSeconds }
		model = tools.build(item.entry, view)
		local across = math.max(Body.lengthOf(item.entry.id, item.entry.spec), 8) * 1.25
		table_ = Instance.new("Part")
		table_.Shape = Enum.PartType.Cylinder
		table_.Anchored = true
		table_.Size = Vector3.new(0.3, across, across)
		table_.CFrame = CFrame.new(0, Body.GROUND - 0.15, 0) * CFrame.Angles(0, 0, math.rad(90))
		table_.Color = Color3.fromRGB(26, 30, 42)
		table_.Material = Enum.Material.SmoothPlastic
		table_.Parent = view
		angle = 0.5
		view.ImageColor3 = SHADOW
		viewScale.Scale, nameScale.Scale = 1, 1
		paintRays(C.PanelLight)
		for _, pip in pips do
			pip.BackgroundColor3 = C.PanelLight
		end
		source.Text = string.upper(item.source or "NEW CAR")
		source.TextColor3 = item.sourceColor or C.Muted
		name.Text, line.Text = "", ""
		hint.Text = "Tap to skip"
		papers.Visible, buttons.Visible = false, false
		flash.BackgroundTransparency = 1
		pipRow.Visible = row ~= nil
		root.Visible = true
		if not connection then
			connection = RunService.RenderStepped:Connect(function(dt)
				if not pcall(reveal._step, dt) then
					reveal.close()
				end
			end)
		end
	end

	local function finish(action: string?)
		-- The buttons only exist once the car is shown: a second press in the same frame would
		-- otherwise land on the next delivery and end it unseen.
		if not now or now.phase ~= "landed" then return end
		local item = now.item
		hide()
		if item then
			-- Callbacks last, and guarded: a broken hook must not leave the screen covered.
			if action == "drive" and item.onDrive then pcall(item.onDrive) end
			if action == "customize" and item.onCustomize then pcall(item.onCustomize) end
			if item.onDone then pcall(item.onDone) end
		end
		local nextItem = table.remove(queue, 1)
		if nextItem and not pcall(begin, nextItem) then
			reveal.close()
		end
	end

	function reveal._step(dt: number)
		if not now then return end
		local size = layer.AbsoluteSize -- the layer, not the camera: it knows about the top bar's inset
		if size.X > 1 and size.Y > 1 then
			scale.Scale = math.clamp(math.min((size.X - 24) / DW, (size.Y - 22) / DH), 0.35, 1.5)
		end
		now.t += dt
		local landed = now.phase == "landed"
		angle += dt * (if landed then 0.7 else 2.2)
		tools.aim(camera, now.item.entry, angle, 0.26)
		local turn = now.t * (if landed then 14 else 40)
		for i, ray in rays do
			ray.Rotation = (i - 1) * (180 / RAYS) + turn
		end
		if not landed then
			-- Each step of the climb pulses the car and lights one more pip.
			viewScale.Scale = 1 + 0.07 * math.max(0, 1 - (now.t - (now.pulseAt or -1)) / 0.25)
			if now.t >= now.nextAt then
				if now.step < now.rank then
					now.step += 1
					now.pulseAt = now.t
					local color = colorOf(LADDER[now.step])
					paintRays(color)
					if pips[now.step] then pips[now.step].BackgroundColor3 = color end
					play(Config.Sounds.RevealRise, 0.5, 0.9 + now.step * 0.12)
					-- `known`: the player already knows the rarity (a trade-up contract names it before it
					-- is signed), so the climb runs straight through and never hints at one more step.
					local quick = now.item.duplicate or now.item.known
					local stepTime = if quick then RC.DuplicateStepSeconds else RC.StepSeconds
					-- The last light holds a beat longer: will it climb again?
					now.nextAt = now.t + stepTime + (if now.step == now.rank and not quick then RC.HoldSeconds else 0)
				else
					land()
				end
			end
			return
		end
		local since = os.clock() - now.landedAt
		viewScale.Scale = 1 + 0.16 * math.max(0, 1 - since / 0.3)
		nameScale.Scale = 1 + 0.5 * math.max(0, 1 - since / 0.22)
		if now.item.duplicate then
			cells[2].value.Text = "+" .. money((now.item.cash or 0) * math.clamp(since / 0.8, 0, 1))
		end
		if not papers.Visible and since >= 0.35 then
			papers.Visible = true
			cells[3].box.Visible = not now.item.duplicate or (now.item.info ~= nil and now.item.info.setTotal ~= nil)
		end
		if not buttons.Visible and since >= RC.ButtonDelay then
			-- Late on purpose: a tap meant to skip must not land on DRIVE IT.
			local item = now.item
			drive.Visible = not item.duplicate and item.onDrive ~= nil
			customize.Visible = not item.duplicate and item.onCustomize ~= nil
			done.Text = if #queue > 0 then "NEXT CAR" else "CONTINUE"
			local shown = {}
			for _, b in { drive, customize, done } do
				if b.Visible then table.insert(shown, b) end
			end
			local x = (DW - (#shown * 170 + (#shown - 1) * 12)) / 2
			for _, b in shown do
				b.Position = UDim2.fromOffset(x, 0)
				x += 182
			end
			buttons.Visible = true
		end
		if now.confetti then
			local alive = false
			for _, bit in confetti do
				if bit.frame.Visible then
					bit.vy += 900 * dt
					bit.x += bit.vx * dt
					bit.y += bit.vy * dt
					bit.frame.Position = UDim2.fromOffset(bit.x, bit.y)
					bit.frame.Rotation += bit.spin * dt
					if bit.y > DH + 60 then bit.frame.Visible = false else alive = true end
				end
			end
			now.confetti = alive
		end
	end

	root.Activated:Connect(function()
		if now and now.phase ~= "landed" and not pcall(land) then
			reveal.close()
		end
	end)
	drive.Activated:Connect(function() finish("drive") end)
	customize.Activated:Connect(function() finish("customize") end)
	done.Activated:Connect(function() finish(nil) end)

	function reveal.play(item)
		if type(item) ~= "table" or type(item.entry) ~= "table" or type(item.entry.spec) ~= "table" then
			return false
		end
		if now then
			table.insert(queue, item)
			return true
		end
		if not pcall(begin, item) then
			reveal.close()
			return false
		end
		return true
	end
	function reveal.busy(): boolean
		return now ~= nil
	end
	-- Drops the one on screen and everything waiting. Their onDone still runs (whoever queued a
	-- delivery may be waiting on it to show something else), DRIVE and CUSTOMIZE do not.
	function reveal.close()
		local waiting = queue
		queue = {}
		if now then table.insert(waiting, 1, now.item) end
		hide()
		for _, item in waiting do
			-- One that never showed its car tells its owner, so the plain reveal can stand in.
			local callback = if not item.landed and item.onFail then item.onFail else item.onDone
			if callback then pcall(callback) end
		end
	end

	return reveal
end

return CarReveal
