--[[
	RageService: the rage meter, honking, mic rage and RAGE MODE.

	Rage fills from honking, yelling into the mic (VoiceRage), being sabotaged, getting
	brake-checked, and crawling in traffic. At 100 the player can trigger RAGE MODE:
	a few seconds of boost where NPC cars around you get launched out of the way.
	It's the release valve for the frustration - and the moment people clip.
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

local honkLimit = RateLimiter.new(4, 1)
local voiceLimit = RateLimiter.new(RC.VoiceReportsPerSecond, 1)
local activateLimit = RateLimiter.new(2, 1)
local passengerHonkLimit = RateLimiter.new(Config.Ride.PassengerHonksPerSecond, 1) -- keyed by the driver

local Effect = Remotes.event("Effect")
local Announce = Remotes.event("Announce")

function RageService.add(player: Player, amount: number, _reason: string?)
	if amount <= 0 or ready[player] then
		return
	end
	if (ragingUntil[player] or 0) > os.clock() then
		return
	end
	local value = math.min(RC.Max, (rage[player] or 0) + amount)
	rage[player] = value
	if value >= RC.Max then
		ready[player] = true
		Effect:FireClient(player, "RageReady", {})
	end
end

-- Spends rage on something (DRIVE AWAY). Returns false if there isn't enough, or during Rage Mode.
-- Spending from a full meter also clears "ready", so Rage Mode has to be earned again.
function RageService.spend(player: Player, amount: number): boolean
	local value = rage[player] or 0
	if amount <= 0 or value < amount or (ragingUntil[player] or 0) > os.clock() then
		return false
	end
	rage[player] = value - amount
	ready[player] = nil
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

-- level = how loud the player is yelling, 0..1, measured on their own device.
local function onVoice(player: Player, level: any)
	if typeof(level) ~= "number" or level ~= level then
		return -- not a number, or NaN
	end
	if not voiceLimit:allow(player) then
		return
	end
	local amount = math.clamp(level, 0, 1) * RC.FromVoicePerReport
	if not VehicleService.getVehicle(player) then
		local driver = VehicleService.getRideDriver(player)
		if driver then
			shareRage(player, driver, amount) -- yelling from the back seat
			if level >= 0.2 then
				RageService.PassengerActive:Fire(player)
			end
		end
		return
	end
	RageService.add(player, amount, "voice")
end

local function onActivate(player: Player)
	if not activateLimit:allow(player) or not ready[player] then
		return
	end
	local model = VehicleService.getVehicle(player)
	if not model then
		return
	end
	ready[player] = nil
	rage[player] = 0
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

	task.spawn(function()
		while os.clock() < untilTime and player.Parent do
			TrafficService.flingNear(player, RC.RageModeFlingRadius)
			task.wait(0.2)
		end
	end)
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
		sharedRage[player] = nil
	end)

	-- Passive rage from crawling in traffic, and slow decay otherwise. In the jam everyone crawls
	-- all the time, so it fills slower there (Config.Jam.StuckRageMultiplier).
	local stuckRate = RC.FromStuckPerSecond * (if TrafficService.isJam() then Config.Jam.StuckRageMultiplier else 1)
	task.spawn(function()
		while true do
			local dt = task.wait(0.5)
			for _, player in Players:GetPlayers() do
				-- One player's error skips them for this tick instead of ending rage for everyone.
				local ok, err = pcall(function()
					local track = TrafficService.getTrack(player)
					if track and math.abs(track.v) < RC.StuckSpeed then
						RageService.add(player, stuckRate * dt, "stuck")
					elseif not ready[player] and (rage[player] or 0) > 0 then
						rage[player] = math.max(0, rage[player] - RC.DecayPerSecond * dt)
					end
				end)
				if not ok then
					local message = "[RoadRage] RageService: stuck rage failed: " .. tostring(err)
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
