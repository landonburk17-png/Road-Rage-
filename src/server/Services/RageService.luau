--[[
	RageService: the rage meter, honking, mic rage and RAGE MODE.

	Since the rage rework (Landon 2026-12-10, numbers and his words in Config.Rage) Rage Mode is
	rare: the meter fills in three ways, slowest first.

	  1. Playing: by itself while you are on the road and really playing, one Rage Mode per
	     Config.Rage.BaseMinutes (25). This is the path everyone has, voice or not (pillar 5).
	  2. Events (RageService.add): honking, a brake check, being honked at, splashed, lasered,
	     oiled... Each caller's number is multiplied by EventScale and all of them together are
	     capped per minute, so they shave a few minutes off, no more.
	  3. Really yelling into the mic ("Yelling" below): much faster, about 5 minutes. The loudness
	     comes from the client, so the server only pays for what looks like yelling (bursts with
	     pauses, not a steady noise) and never more than VoiceCapPerMinute.

	The meter never drains and is kept in the save (profile.rage). At 100 the player can trigger RAGE
	MODE: a long boost that parts the lane, and RampageService blows up and spins out the cars
	around them. It's the release valve for the frustration - and the moment people clip.

	Never record or send audio: the only thing a client ever sends is one loudness number.
]]

local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local CarMods = require(Shared:WaitForChild("CarMods")) -- customized horns (the honk bubble says what was bought)
local Remotes = require(Shared:WaitForChild("Remotes"))
local Sfx = require(Shared:WaitForChild("Sfx")) -- every sound goes through one module and one set of SoundGroups
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService")) -- the meter is kept in the save (Config.Rage.Save)
local GarageService = require(script.Parent:WaitForChild("GarageService")) -- collection challenge counters
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local RC = Config.Rage

local RageService = {}

local warnedErrors: { [string]: boolean } = {} -- each different stuck-rage error is warned once

-- Fires with (player) after every accepted honk. JamService uses it: honking at the player next
-- to you annoys them (a little rage for them).
RageService.Honked = Instance.new("BindableEvent")
-- Fires with (passenger) when a ride-along passenger honks or yells: RideService counts it as
-- playing (passenger pay needs activity the server saw, not a client "still here" ping).
RageService.PassengerActive = Instance.new("BindableEvent")
-- Fires with (player) when a player goes into Rage Mode. PhoneService offers them a post about it.
RageService.RageMode = Instance.new("BindableEvent")

local rage = {} -- [Player] = 0..Max
local ready = {} -- [Player] = true when Rage Mode can be triggered
local ragingUntil = {} -- [Player] = os.clock() time
local clownUntil = {} -- [Player] = os.clock() time (Clown Horn sabotage)
local sharedRage = {} -- [Player passenger] = { start, given } rage given to their driver this minute
local eventWindow = {} -- [Player] = { start, given }: event rage this minute (EventCapPerMinute)
local voiceWindow = {} -- [Player] = { start, given }: mic rage this minute (VoiceCapPerMinute)
local yells = {} -- [Player] = { startedAt, lastAt, pending, lockedUntil }: the yell being heard now
local yellingUntil = {} -- [Player] = os.clock() until which the HUD shows the mic filling the meter
local loaded = {} -- [Player] = true once their saved meter has been read
-- Is this player really playing right now? JamPayService sets it (its anti-AFK test, and not in the
-- party lobby). Without one, everybody on the road counts.
local activeCheck: ((Player) -> boolean)? = nil
-- Is this player held off the road (the party lobby)? Also JamPayService's (JamService.isHeld):
-- no mic rage and no Rage Mode from the garage bay.
local heldCheck: ((Player) -> boolean)? = nil

-- On a road and not in the lobby: where the mic may fill the meter and Rage Mode may start.
local function onTheRoad(player: Player): boolean
	return TrafficService.getTrack(player) ~= nil and not (heldCheck ~= nil and heldCheck(player))
end

-- The meter is kept in the save (Config.Rage.Save). Written at once whenever it drops, so leaving
-- right after spending it never brings a full meter back.
local function remember(player: Player)
	if RC.Save and loaded[player] then
		local profile = DataService.get(player)
		if profile then
			profile.rage = rage[player] or 0
		end
	end
end

local honkLimit = RateLimiter.new(4, 1)
local voiceLimit = RateLimiter.new(RC.VoiceReportsPerSecond, 1)
local activateLimit = RateLimiter.new(2, 1)
local passengerHonkLimit = RateLimiter.new(Config.Ride.PassengerHonksPerSecond, 1) -- keyed by the driver

local Effect = Remotes.event("Effect")
local Announce = Remotes.event("Announce")

-- Rage that really goes into the meter. Returns how much went in.
local function gain(player: Player, amount: number): number
	if amount ~= amount or amount <= 0 or ready[player] or not player.Parent then
		return 0
	end
	if (ragingUntil[player] or 0) > os.clock() then
		return 0
	end
	local before = rage[player] or 0
	local value = math.min(RC.Max, before + amount)
	rage[player] = value
	if value >= RC.Max then
		ready[player] = true
		Effect:FireClient(player, "RageReady", {})
	end
	return value - before
end

-- How much of `amount` still fits under `cap` this minute, and counts it. One table per player.
local function underCap(windows, player: Player, amount: number, cap: number): number
	local now = os.clock()
	local window = windows[player]
	if not window or now - window.start >= 60 then
		window = { start = now, given = 0 }
		windows[player] = window
	end
	local give = math.clamp(amount, 0, math.max(0, cap - window.given))
	window.given += give
	return give
end

-- An EVENT's rage (a honk, a brake check, a hit...). `amount` is on the old scale every caller was
-- tuned for; it is multiplied by EventScale, and all events together are capped per minute.
function RageService.add(player: Player, amount: number, _reason: string?)
	if typeof(amount) ~= "number" or amount ~= amount or amount <= 0 or ready[player] or not player.Parent then
		return -- (a delayed hit on someone who left must not leave a cap entry behind)
	end
	if (ragingUntil[player] or 0) > os.clock() then
		return
	end
	gain(player, underCap(eventWindow, player, amount * RC.EventScale, RC.EventCapPerMinute))
end

-- A whole meter at once, past every cap: the tutorial's free first Rage Mode. Nothing else calls it.
function RageService.fill(player: Player)
	gain(player, RC.Max)
end

-- JamPayService's "is this player really playing" test (see activeCheck).
-- `held` (optional): true while they are kept off the road (the party lobby).
function RageService.setActiveCheck(check: (Player) -> boolean, held: ((Player) -> boolean)?)
	activeCheck = check
	heldCheck = held
end

-- Spends rage on something (forcing the Siren, a water balloon). Returns false if there isn't
-- enough, during Rage Mode, or while the meter is FULL: a full meter took 25 minutes and is only
-- ever spent on Rage Mode, never by a stray tap of another button.
function RageService.spend(player: Player, amount: number): boolean
	local value = rage[player] or 0
	if amount <= 0 or value < amount or ready[player] or (ragingUntil[player] or 0) > os.clock() then
		return false
	end
	rage[player] = value - amount
	remember(player)
	return true
end

-- Takes rage away as a kindness (a 🍩 snack from the driver next to you). Unlike spend(), it never
-- touches a full meter or Rage Mode: a gift shouldn't cost anyone their Rage Mode.
-- Returns how much rage it actually removed (0 if there was nothing it could take).
function RageService.calm(player: Player, amount: number): number
	if amount <= 0 or ready[player] or (ragingUntil[player] or 0) > os.clock() then
		return 0
	end
	local before = rage[player] or 0
	rage[player] = math.max(0, before - amount)
	remember(player)
	return before - rage[player]
end

function RageService.reset(player: Player)
	rage[player] = 0
	ready[player] = nil
end

function RageService.getState(player: Player)
	return {
		value = rage[player] or 0,
		ready = ready[player] == true,
		raging = (ragingUntil[player] or 0) > os.clock(),
		yelling = (yellingUntil[player] or 0) > os.clock(), -- the mic is filling the meter right now
	}
end

function RageService.setClownHorn(player: Player, duration: number)
	clownUntil[player] = os.clock() + duration
end

-- A horn on the car itself, so everyone near hears it come from that car (shared/Sfx: the
-- "effects" group, which each player turns up or down in SOUND).
local function playSound(parent: Instance, key: string, pitch: number?)
	Sfx.play(key, parent, { pitch = pitch, range = 250, lifetime = 5 })
end

-- A floating "HONK!" so the honk reads even with sound off (and for players without voice).
local function showHonk(root: BasePart, clown: boolean)
	if root:FindFirstChild("RoadRageHonk") then
		return
	end
	local gui = Instance.new("BillboardGui")
	gui.Name = "RoadRageHonk"
	gui.Size = UDim2.fromOffset(130, 40)
	gui.StudsOffset = Vector3.new(0, 7, 0)
	gui.MaxDistance = 160
	gui.LightInfluence = 0
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	-- A customized horn (CarMods, bought in the paint shop) says its own thing; the clown sabotage wins.
	local text, color = CarMods.horn(root.Parent)
	label.Text = if clown then "🤡 HONK HONK" else text or "📯 HONK!"
	label.TextColor3 = if clown then Color3.fromRGB(255, 120, 220) else color or Color3.fromRGB(255, 230, 60)
	label.TextStrokeTransparency = 0.2
	label.Font = Enum.Font.FredokaOne
	label.TextScaled = true
	label.Parent = gui
	gui.Parent = root
	Debris:AddItem(gui, 0.7)
end

-- Ride along: a passenger's honks and yelling go into the DRIVER's meter, at Config.Ride.RageShare
-- and at most RageSharePerMinute per passenger, so a full car can help but can't print Rage Mode.
local function shareRage(passenger: Player, driver: Player, amount: number)
	local now = os.clock()
	local window = sharedRage[passenger]
	if not window or now - window.start >= 60 then
		window = { start = now, given = 0 }
		sharedRage[passenger] = window
	end
	local give = math.min(amount * Config.Ride.RageShare, Config.Ride.RageSharePerMinute - window.given)
	if give > 0 then
		window.given += give
		RageService.add(driver, give, "passenger")
	end
end

-- A passenger honking: the car's own horn, and the car honks as one (the passengers share one
-- limit per car, and the jam's honk chorus counts the car once, as its driver).
local function onPassengerHonk(player: Player, driver: Player)
	RageService.PassengerActive:Fire(player)
	if not passengerHonkLimit:allow(driver) then
		return
	end
	local _, root = VehicleService.getVehicle(driver)
	if not root then
		return
	end
	local clown = (clownUntil[driver] or 0) > os.clock()
	playSound(root, if clown then "ClownHorn" else "Horn", if clown then nil else select(3, CarMods.horn(root.Parent)))
	showHonk(root, clown)
	shareRage(player, driver, RC.FromHonk)
	GarageService.addStat(player, "honks", 1) -- a passenger's honks count for their own challenges
	TrafficService.onHonk(driver)
	RageService.Honked:Fire(driver)
end

local function onHonk(player: Player)
	if not honkLimit:allow(player) then
		return
	end
	local _, root = VehicleService.getVehicle(player)
	if not root then
		local driver = VehicleService.getRideDriver(player)
		if driver then
			onPassengerHonk(player, driver)
		end
		return
	end
	local clown = (clownUntil[player] or 0) > os.clock()
	playSound(root, if clown then "ClownHorn" else "Horn", if clown then nil else select(3, CarMods.horn(root.Parent)))
	showHonk(root, clown)
	RageService.add(player, RC.FromHonk, "honk")
	TrafficService.onHonk(player)
	GarageService.addStat(player, "honks", 1)
	RageService.Honked:Fire(player)
end

--------------------------------------------------------------------------------------------------
-- Yelling (Config.Rage, point 3 of the header)
--------------------------------------------------------------------------------------------------

-- Mic rage for `target`'s meter, under their own per-minute cap (a driver and their yelling
-- passengers share the driver's cap, so a full car can't out-yell it). Only on the road: party
-- voice chat in the lobby fills nothing.
local function voiceGain(target: Player, amount: number)
	if not onTheRoad(target) then
		return
	end
	if gain(target, underCap(voiceWindow, target, amount, RC.VoiceCapPerMinute)) > 0 then
		yellingUntil[target] = os.clock() + 1
	end
end

-- One loudness report (0..1). Returns the rage it is worth: 0 for anything that isn't shaped like a
-- yell. The client's number is never trusted for more than "it was loud just now": how long, how
-- often and how much it pays are all decided here, from the server's own clock.
local function hearYell(player: Player, intensity: number): number
	local now = os.clock()
	local y = yells[player]
	if not y then
		y = { startedAt = now, lastAt = -math.huge, pending = 0, lockedUntil = 0 }
		yells[player] = y
	end
	local dt = 1 / RC.VoiceReportsPerSecond
	if now - y.lastAt > RC.YellGap then
		y.startedAt, y.pending = now, 0 -- a new yell
	else
		dt = math.min(now - y.lastAt, dt * 1.2) -- reports sent faster earn no more; a lost one isn't made up
	end
	y.lastAt = now
	local lasted = now - y.startedAt
	if lasted > RC.NoiseSeconds then
		-- It never paused: music, a fan, a mic held to a speaker. Nothing now, and nothing for a
		-- while after it stops (each report pushes the end back).
		y.lockedUntil = now + RC.NoiseLockout
		return 0
	end
	if now < y.lockedUntil or lasted > RC.YellMaxSeconds then
		return 0
	end
	local amount = intensity * RC.VoiceFullPerSecond * dt
	if lasted < RC.YellMinSeconds then
		y.pending += amount -- too short to be a yell yet: paid once it lasts
		return 0
	end
	amount += y.pending
	y.pending = 0
	return amount
end

-- level = how loud the player is yelling, 0..1, measured on their own device.
local function onVoice(player: Player, level: any)
	if typeof(level) ~= "number" or level ~= level then
		return -- not a number, or NaN
	end
	if not voiceLimit:allow(player) then
		return
	end
	local intensity = math.clamp(level, 0, 1)
	if intensity < RC.VoiceMinIntensity then
		return
	end
	local amount = hearYell(player, intensity)
	if not VehicleService.getVehicle(player) then
		local driver = VehicleService.getRideDriver(player)
		if driver then
			-- Yelling from the back seat goes into the driver's meter at Config.Ride.RageShare.
			if amount > 0 then
				voiceGain(driver, amount * Config.Ride.RageShare)
			end
			RageService.PassengerActive:Fire(player)
		end
		return
	end
	if amount > 0 then
		voiceGain(player, amount)
	end
end

local function onActivate(player: Player)
	if not activateLimit:allow(player) or not ready[player] then
		return
	end
	local model = VehicleService.getVehicle(player)
	if not model then
		return
	end
	if not onTheRoad(player) then
		-- A saved full meter comes back in the garage bay: it is for the road.
		Effect:FireClient(player, "Toast", { text = "🤬 Save it for the traffic! Rage Mode starts on the road." })
		return
	end
	ready[player] = nil
	rage[player] = 0
	remember(player) -- at once: leaving mid-rage must not bring the full meter back
	GarageService.addStat(player, "rages", 1) -- counts for the collection's "Go into Rage Mode" challenges
	local untilTime = os.clock() + RC.RageModeDuration
	ragingUntil[player] = untilTime
	local serverPhysics = VehicleService.applyServerPhysics(player, "push", {
		boost = RC.RageModeBoost,
		duration = RC.RageModeDuration,
	})
	Effect:FireClient(player, "RageMode", {
		duration = RC.RageModeDuration,
		boost = RC.RageModeBoost,
		serverPhysics = serverPhysics,
	})
	Announce:FireAllClients({ kind = "rage", text = "🤬 " .. player.DisplayName .. " is in RAGE MODE!" })
	RageService.RageMode:Fire(player)

	local glow = Instance.new("Highlight")
	glow.FillColor = Color3.fromRGB(255, 40, 20)
	glow.OutlineColor = Color3.fromRGB(255, 200, 0)
	glow.FillTransparency = 0.5
	glow.Parent = model
	Debris:AddItem(glow, RC.RageModeDuration)

	-- In the jam, Rage Mode is the ultimate way out: the lane ahead parts as well.
	if TrafficService.isJam() then
		TrafficService.openEscape(player, RC.RageModeDuration)
	end

	-- What happens to the cars around them is RampageService's (it listens to RageMode above):
	-- blown up and spun out. With Config.Rage.Rampage off, the old launch-everything.
	if not RC.Rampage.Enabled then
		task.spawn(function()
			while os.clock() < untilTime and player.Parent do
				TrafficService.flingNear(player, RC.RageModeFlingRadius)
				task.wait(0.2)
			end
		end)
	end
end

-- True while `player` is in Rage Mode (RampageService's loop runs for as long).
function RageService.isRaging(player: Player): boolean
	return (ragingUntil[player] or 0) > os.clock()
end

function RageService.start()
	Remotes.event("Honk").OnServerEvent:Connect(onHonk)
	Remotes.event("VoiceRage").OnServerEvent:Connect(onVoice)
	Remotes.event("ActivateRage").OnServerEvent:Connect(onActivate)

	-- Honks through the host game's own horn remote count too (Config.Integration).
	local hornRemoteName = Config.Integration.HornRemoteName
	if hornRemoteName ~= "" then
		task.spawn(function()
			local hostRemote = ReplicatedStorage:WaitForChild(hornRemoteName, 30)
			if hostRemote and hostRemote:IsA("RemoteEvent") then
				hostRemote.OnServerEvent:Connect(function(player, action)
					if action == Config.Integration.HornAction then
						onHonk(player)
					end
				end)
			end
		end)
	end

	TrafficService.BrakeChecked.Event:Connect(function(player: Player)
		RageService.add(player, RC.FromBrakeChecked, "brakeCheck")
		Effect:FireClient(player, "BrakeChecked", {})
	end)

	Players.PlayerRemoving:Connect(function(player)
		rage[player], ready[player], ragingUntil[player], clownUntil[player] = nil, nil, nil, nil
		sharedRage[player], eventWindow[player], voiceWindow[player] = nil, nil, nil
		yells[player], yellingUntil[player], loaded[player] = nil, nil, nil
	end)

	-- The meter fills by itself while you play (Config.Rage.BaseMinutes), and is kept in the save.
	local baseRate = RC.Max / (math.max(1, RC.BaseMinutes) * 60)
	task.spawn(function()
		while true do
			local dt = task.wait(0.5)
			for _, player in Players:GetPlayers() do
				-- One player's error skips them for this tick instead of ending rage for everyone.
				local ok, err = pcall(function()
					local profile = if RC.Save then DataService.get(player) else nil
					if profile and not loaded[player] then
						-- Their meter from last time (a full one comes back ready). Whatever this visit
						-- already added (the tutorial's free meter can land first) is kept.
						loaded[player] = true
						local saved = profile.rage
						if typeof(saved) == "number" and saved == saved and saved > (rage[player] or 0) then
							rage[player] = 0
							gain(player, math.clamp(saved, 0, RC.Max))
						end
					end
					-- On the road and really playing (a passenger has no track; neither has anyone in
					-- the lobby, and the check refuses the lobby and Auto Drive idling as well).
					if TrafficService.getTrack(player) and (activeCheck == nil or activeCheck(player)) then
						gain(player, baseRate * dt)
					elseif RC.DecayPerSecond > 0 and not ready[player] and (rage[player] or 0) > 0 then
						rage[player] = math.max(0, rage[player] - RC.DecayPerSecond * dt)
					end
					if profile and loaded[player] then
						profile.rage = rage[player] or 0
					end
				end)
				if not ok then
					local message = "[RoadRage] RageService: the rage tick failed: " .. tostring(err)
					if not warnedErrors[message] then
						warnedErrors[message] = true
						warn(message)
					end
				end
			end
		end
	end)
end

return RageService
