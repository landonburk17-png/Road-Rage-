--[[
	LobbyService: the party lobby, the game's start menu.

	You join into a private garage bay with your car parked on show. You gather a party there,
	get READY, and the whole party drives into the jam together. Like a hangout
	game's lobby: a little privacy before the traffic swallows you.

	How it works
	  - Everyone is always in a party (a party of one to start). A party in the lobby gets a garage
	    bay (built on first use, far from the roads, Config.Lobby.Origin); its members' cars are
	    parked on its spots and held still (CarRig autopilot at 0 speed, the same door Auto Drive
	    uses, so the server keeps owning the car).
	  - Privacy: while you're in the lobby, only your party can hear your voice and you only hear
	    your party (JamService.addVoiceFilter). Distance does the rest: bays are hundreds of studs
	    apart. There's no typed text in the lobby, only preset emotes, so nothing to filter.
	  - Invites: any member can invite anyone in the server (players you can't chat with per
	    Roblox's rules can't be invited: JamService.canTalk). Invites expire, "No" blocks that
	    inviter for a minute, and a decline is reported to the inviter as a neutral "can't join".
	    Players in the same Roblox Party (Player.PartyId, server only) start in one party, and a
	    friend who joins through your 📨 game invite (launch data "party:<userId>") lands in yours.
	  - DRIVE: the leader starts once every other member in the lobby is READY. The first car
	    joins the jam (JamService.join) or, if a member is already driving, the party pulls in
	    beside them (JamService.placeBeside), one after another. "Drive solo" leaves the party.
	  - JamService.setJoinHold keeps the jam's auto-join (and every placeBeside, such as a match
	    shuffle) away from players in the lobby.

	Pillars: 2 (you arrive with your frenemies), 4 (the clip: a whole crew pulling into traffic
	together), 5 (READY, invites and emotes all work without voice).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local CarCatalog = require(Shared:WaitForChild("CarCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local CarRig = require(script.Parent:WaitForChild("CarRig"))
local JamService = require(script.Parent:WaitForChild("JamService"))
local LobbyGarage = require(script.Parent:WaitForChild("LobbyGarage"))
local MatchService = require(script.Parent:WaitForChild("MatchService")) -- 🔍 FIND SOMEONE
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local LC = Config.Lobby

local LobbyService = {}

type Party = {
	id: number,
	leader: Player,
	members: { Player },
	ready: { [Player]: boolean },
	ride: { [Player]: boolean }, -- members who'd rather ride in the leader's car (setRideHandler)
	bay: number?,
}

local parties: { [number]: Party } = {}
local partyOf: { [Player]: Party } = {}
local inLobby: { [Player]: boolean } = {} -- true while parked in the garage
local robloxParty: { [Player]: string } = {} -- Player.PartyId, read once on join
local invites: { [Player]: { [number]: { party: Party, expires: number } } } = {} -- [target][inviter UserId]
local declinedUntil: { [Player]: { [number]: number } } = {} -- [target][inviter UserId] = os.clock()
local lastInvite: { [Player]: { [number]: number } } = {} -- [inviter][target UserId] = os.clock()
local lastPark: { [Player]: number } = {}
local invitePrompted: { [Player]: number } = {} -- os.clock() they last opened the 📨 game-invite prompt
local driving: { [Party]: boolean } = {} -- a party pulling into the jam right now
local usedBays: { [number]: Party } = {}
local builtBays: { [number]: Model } = {}
local nextPartyId = 0
local bayFolder: Folder? = nil
local voiceDirty = false
local rideHandler: ((Player, { Player }) -> boolean)? = nil

-- Fires (members: {Player}) whenever a party gains or loses a member or changes leader.
LobbyService.PartyChanged = Instance.new("BindableEvent")

local actionLimit = RateLimiter.new(10, 2)
local emoteLimit = RateLimiter.new(3, 2)

local LobbyEvent: RemoteEvent

--------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------

-- A whole-number UserId (Studio's test players are -1, -2...). Rejects NaN, infinities, fractions.
local function isUserId(value: any): boolean
	return typeof(value) == "number" and value == value and value % 1 == 0 and value ~= 0 and math.abs(value) < 2 ^ 53
end

local function notice(player: Player, text: string)
	LobbyEvent:FireClient(player, "Notice", { text = text })
end

local function lobbyMembers(party: Party): { Player }
	local list = {}
	for _, member in party.members do
		if inLobby[member] then
			table.insert(list, member)
		end
	end
	return list
end

-- A party member already in the jam (on the main road), to pull in beside. Leader first.
local function jamAnchor(party: Party): Player?
	local order = { party.leader }
	for _, member in party.members do
		if member ~= party.leader then
			table.insert(order, member)
		end
	end
	for _, member in order do
		local track = TrafficService.getTrack(member)
		if not inLobby[member] and track and TrafficService.isJamRoad(track.road) then
			return member
		end
	end
	return nil
end

-- Voice lists change whenever someone enters or leaves the lobby or a party: one refresh per frame.
local function markVoiceDirty()
	if voiceDirty then
		return
	end
	voiceDirty = true
	task.defer(function()
		voiceDirty = false
		for _, player in Players:GetPlayers() do
			JamService.refreshVoice(player)
		end
	end)
end

local function carLabel(player: Player): string?
	local model = VehicleService.getVehicle(player)
	if not model then
		return nil
	end
	local id = model:GetAttribute("CarId")
	if typeof(id) ~= "string" then
		return nil
	end
	local spec = CarCatalog.byId[id]
	return if spec then spec.label else id
end

--------------------------------------------------------------------------------------------------
-- Garage bays
--------------------------------------------------------------------------------------------------

local function bayCFrame(index: number): CFrame
	local col = (index - 1) % LC.BayColumns
	local row = (index - 1) // LC.BayColumns
	return CFrame.new(LC.Origin + Vector3.new(col * LC.BaySpacing, 0, row * LC.BaySpacing))
end

-- Parking spot `slot` (1..MaxParty) in bay `index`. Every car faces the lobby camera, nose aimed at
-- the spot on the floor under it (the outer cars turn in, like a showroom). Spots fill centre out
-- (LobbyGarage.slotX), so a player alone isn't parked behind the party panel.
local function slotCFrame(index: number, slot: number): CFrame
	local x = LobbyGarage.slotX(slot, LC.MaxParty, LC.SlotGap)
	local position = (bayCFrame(index) * CFrame.new(x, 0, 0)).Position
	local eye = (bayCFrame(index) * CFrame.new(0, 0, LC.CameraOffset.Z)).Position
	return CFrame.lookAt(position, Vector3.new(eye.X, position.Y, eye.Z))
end

-- Degrees between two directions, seen from above.
local function headingOff(a: Vector3, b: Vector3): number
	local fa = Vector3.new(a.X, 0, a.Z)
	local fb = Vector3.new(b.X, 0, b.Z)
	if fa.Magnitude < 1e-3 or fb.Magnitude < 1e-3 then
		return 0
	end
	return math.deg(math.acos(math.clamp(fa.Unit:Dot(fb.Unit), -1, 1)))
end

local function part(parent: Instance, name: string, size: Vector3, cframe: CFrame, color: Color3, material: Enum.Material?): Part
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.Size = size
	p.CFrame = cframe
	p.Color = color
	p.Material = material or Enum.Material.SmoothPlastic
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

-- The plain bay (Config.Lobby.Showroom = false): dark floor with amber parking lines, back and side walls, a lit sign and
-- spotlights on the cars. Built once per bay index and kept (bays are reused).
local function buildBay(index: number)
	if builtBays[index] then
		return
	end
	if not bayFolder then
		local folder = Instance.new("Folder")
		folder.Name = "RoadRageLobby"
		folder.Parent = workspace
		bayFolder = folder
	end
	local model = Instance.new("Model")
	model.Name = "Bay" .. index
	local base = bayCFrame(index)
	if LC.Showroom then
		-- The indoor showroom garage (LobbyGarage); false brings back the plain bay below. The bay is
		-- where every player starts, so a builder error falls back to the plain bay instead of
		-- leaving a party with no floor.
		local ok, err = pcall(LobbyGarage.build, model, base, { index = index, slots = LC.MaxParty, slotGap = LC.SlotGap })
		if ok then
			model.Parent = bayFolder
			builtBays[index] = model
			return
		end
		warn("[RoadRage] LobbyGarage failed, using the plain bay: " .. tostring(err))
		model:ClearAllChildren()
	end
	local width = LC.MaxParty * LC.SlotGap + 20
	local depth = 60
	local floorColor = Color3.fromRGB(52, 58, 74)
	local wallColor = Color3.fromRGB(44, 52, 72)
	local amber = Color3.fromRGB(255, 196, 46)
	part(model, "Floor", Vector3.new(width + 40, 1, depth + 60), base * CFrame.new(0, -0.5, 10), floorColor, Enum.Material.Concrete)
	part(model, "BackWall", Vector3.new(width, 26, 2), base * CFrame.new(0, 13, -depth / 2), wallColor)
	part(model, "LeftWall", Vector3.new(2, 26, depth), base * CFrame.new(-width / 2, 13, 0), wallColor)
	part(model, "RightWall", Vector3.new(2, 26, depth), base * CFrame.new(width / 2, 13, 0), wallColor)
	part(model, "Curb", Vector3.new(width, 1.2, 2), base * CFrame.new(0, 0.6, 12), amber, Enum.Material.Neon).CanCollide = true
	local strip = part(model, "Strip", Vector3.new(width - 4, 0.6, 0.6), base * CFrame.new(0, 22, -depth / 2 + 1.4), amber, Enum.Material.Neon)
	strip.CanCollide = false
	for i = 0, LC.MaxParty do
		local x = (i - LC.MaxParty / 2) * LC.SlotGap
		local line = part(model, "Line", Vector3.new(0.6, 0.05, 18), base * CFrame.new(x, 0.03, -1), amber, Enum.Material.Neon)
		line.CanCollide = false
	end
	for slot = 1, LC.MaxParty do
		local x = (slot - (LC.MaxParty + 1) / 2) * LC.SlotGap
		local lamp = part(model, "Lamp", Vector3.new(4, 0.4, 4), base * CFrame.new(x, 25, 2), Color3.fromRGB(255, 240, 210), Enum.Material.Neon)
		lamp.CanCollide = false
		local light = Instance.new("SpotLight")
		light.Face = Enum.NormalId.Bottom
		-- The lamps hang 25 studs up: a 34-stud range left the floor and cars almost black at night,
		-- and the bay is the first thing a new player sees. Wide and long enough to reach the walls.
		light.Angle = 110
		light.Range = 60
		light.Brightness = 6
		light.Color = Color3.fromRGB(255, 236, 200)
		light.Parent = lamp
	end
	local sign = part(model, "Sign", Vector3.new(36, 6, 0.4), base * CFrame.new(0, 17, -depth / 2 + 1.2), wallColor)
	sign.CanCollide = false
	local gui = Instance.new("SurfaceGui")
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 20
	gui.LightInfluence = 0
	gui.Parent = sign
	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = string.format("GARAGE BAY %02d", index)
	label.TextColor3 = amber
	label.TextScaled = true
	label.Font = Enum.Font.LuckiestGuy
	label.Parent = gui
	for _, p in model:GetDescendants() do
		if p:IsA("BasePart") then
			p.CanTouch = false
		end
	end
	model.Parent = bayFolder
	builtBays[index] = model
end

local function claimBay(party: Party)
	if party.bay then
		return
	end
	local index = 1
	while usedBays[index] do
		index += 1
	end
	usedBays[index] = party
	party.bay = index
	buildBay(index)
end

local function releaseBayIfEmpty(party: Party)
	if party.bay and #lobbyMembers(party) == 0 then
		usedBays[party.bay] = nil
		party.bay = nil
	end
end

-- Where this member's car parks: their place in the party's member list.
local function spotFor(player: Player): CFrame?
	local party = partyOf[player]
	if not party or not party.bay then
		return nil
	end
	local slot = table.find(party.members, player) or 1
	return slotCFrame(party.bay, math.clamp(slot, 1, LC.MaxParty))
end

--------------------------------------------------------------------------------------------------
-- Parties
--------------------------------------------------------------------------------------------------

local function changed(party: Party)
	LobbyService.PartyChanged:Fire(table.clone(party.members))
end

local function newParty(leader: Player): Party
	nextPartyId += 1
	local party: Party = { id = nextPartyId, leader = leader, members = { leader }, ready = {}, ride = {}, bay = nil }
	parties[party.id] = party
	partyOf[leader] = party
	if inLobby[leader] then
		claimBay(party)
	end
	return party
end

local function removeFromParty(player: Player)
	local party = partyOf[player]
	if not party then
		return
	end
	partyOf[player] = nil
	party.ready[player] = nil
	party.ride[player] = nil
	local index = table.find(party.members, player)
	if index then
		table.remove(party.members, index)
	end
	if #party.members == 0 then
		parties[party.id] = nil
		if party.bay then
			usedBays[party.bay] = nil
			party.bay = nil
		end
		return
	end
	if party.leader == player then
		-- Someone still in the lobby leads (they're the ones who need a DRIVE button).
		party.leader = lobbyMembers(party)[1] or party.members[1]
		for _, member in party.members do
			notice(member, "👑 " .. party.leader.DisplayName .. " leads the party now")
		end
	end
	releaseBayIfEmpty(party)
	markVoiceDirty()
	changed(party)
end

local function joinParty(player: Player, party: Party): boolean
	if partyOf[player] == party then
		return true
	end
	local current = partyOf[player]
	if #party.members >= LC.MaxParty or driving[party] or (current and driving[current]) then
		return false -- nobody switches parties while either one is pulling into traffic
	end
	removeFromParty(player)
	table.insert(party.members, player)
	partyOf[player] = party
	party.ready[player] = false
	if inLobby[player] then
		claimBay(party)
	end
	for _, member in party.members do
		if member ~= player then
			notice(member, "🎉 " .. player.DisplayName .. " joined the party")
		end
	end
	markVoiceDirty()
	changed(party)
	return true
end

-- Out of their party and into a fresh party of one (leaving, kicked, driving solo).
local function goSolo(player: Player)
	local party = partyOf[player]
	if party and #party.members == 1 then
		return
	end
	removeFromParty(player)
	newParty(player)
end

--------------------------------------------------------------------------------------------------
-- Parking and leaving
--------------------------------------------------------------------------------------------------

local function park(player: Player, now: number)
	local spot = spotFor(player)
	local model, root, seat = VehicleService.getVehicle(player)
	if not spot or not model or not root then
		return
	end
	-- Held still the way Auto Drive steers: the host's server-side rig keeps owning the car.
	if CarRig.get(root) then
		CarRig.setAutopilot(root, 0, 0, 0)
	end
	local offset = root.Position - spot.Position
	local flat = Vector3.new(offset.X, 0, offset.Z).Magnitude
	-- A car that has turned away from the camera (a nudge, a spin on landing) is put back too.
	local turned = seat ~= nil and headingOff(seat.CFrame.LookVector, spot.LookVector) > LC.ParkTurnTolerance
	if (flat > LC.ParkTolerance or turned or math.abs(offset.Y) > 12) and now - (lastPark[player] or -math.huge) >= LC.Repark then
		lastPark[player] = now
		VehicleService.placeOnLane(player, spot)
	end
end

local function leaveLobby(player: Player)
	if not inLobby[player] then
		return
	end
	inLobby[player] = nil
	local party = partyOf[player]
	if party then
		party.ready[player] = false
		releaseBayIfEmpty(party)
	end
	local _, root = VehicleService.getVehicle(player)
	CarRig.clearAutopilot(root)
	markVoiceDirty()
end

local function waitForTrack(player: Player, seconds: number): boolean
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		if player.Parent ~= Players then
			return false
		end
		if TrafficService.getTrack(player) then
			return true
		end
		task.wait(0.15)
	end
	return TrafficService.getTrack(player) ~= nil
end

-- Back into the garage (a placement that didn't work out): parked again, with a word on why.
local function backToLobby(player: Player, message: string?)
	if player.Parent ~= Players or inLobby[player] then
		return
	end
	inLobby[player] = true
	local party = partyOf[player]
	if party then
		party.ready[player] = false
		claimBay(party)
	end
	markVoiceDirty()
	if message then
		notice(player, message)
	end
end

-- Puts one driver into the jam beside a party car that's already there, retrying while those cars
-- are still being tracked; joins the jam on its own if nobody is there to pull up beside.
local function placeDriver(driver: Player, placed: { Player }): boolean
	leaveLobby(driver) -- released only now: until here they stay parked, held and on the lobby screen
	if not LC.OwnCarsTogether then
		-- Your own car goes wherever the jam has room: to be with your friends, ride in their car,
		-- or find them out there.
		return driver.Parent == Players and JamService.join(driver)
	end
	local deadline = os.clock() + LC.TrackWait
	repeat
		for _, buddy in placed do
			if buddy.Parent == Players and TrafficService.getTrack(buddy) and JamService.placeBeside(driver, buddy) then
				return true
			end
		end
		if #placed == 0 then
			break
		end
		task.wait(0.25)
	until os.clock() >= deadline or driver.Parent ~= Players
	return driver.Parent == Players and JamService.join(driver)
end

-- Pull `drivers` (all in the lobby, all with a car) into the jam: beside a party member who's already
-- driving, otherwise the first driver joins the jam and the rest pull in beside them. Each driver
-- stays parked in the garage until their own turn, and anyone it couldn't place goes back there.
local function driveOut(party: Party, drivers: { Player })
	driving[party] = true
	task.spawn(function()
		local seated: { [Player]: boolean } = {}
		local ok, err = pcall(function()
			local placed = {}
			local anchor = jamAnchor(party)
			local queue = table.clone(drivers)
			if anchor then
				table.insert(placed, anchor)
			else
				local first = table.remove(queue, 1)
				if not first then
					return
				end
				leaveLobby(first)
				if not JamService.join(first) then
					-- The road couldn't take them (it happens while the traffic is still loading):
					-- everyone back to the garage, together, to try again.
					backToLobby(first, "🚧 The road is packed! Try DRIVE again in a moment")
					for _, driver in queue do
						if driver.Parent == Players then
							notice(driver, "🚧 The road is packed! Try DRIVE again in a moment")
						end
					end
					return
				end
				anchor = first
				table.insert(placed, first)
				waitForTrack(first, LC.TrackWait)
			end
			-- Members who chose to ride along go to the seating service, in the anchor's car.
			local riders, own = {}, {}
			for _, driver in queue do
				if rideHandler and party.ride[driver] and anchor and driver.Parent == Players then
					table.insert(riders, driver)
				else
					table.insert(own, driver)
				end
			end
			if #riders > 0 and anchor then
				for _, rider in riders do
					leaveLobby(rider)
				end
				local okRide, result = pcall(rideHandler :: any, anchor, riders)
				if okRide and result == true then
					for _, rider in riders do
						seated[rider] = true
					end
				else
					if not okRide then
						warn("[RoadRage] Ride handler failed: " .. tostring(result))
					end
					for _, rider in riders do
						table.insert(own, rider) -- couldn't seat them: their own cars pull in beside
					end
				end
			end
			for _, driver in own do
				if driver.Parent == Players then
					task.wait(LC.DriveStagger)
					if placeDriver(driver, placed) then
						table.insert(placed, driver)
					end
				end
			end
		end)
		if not ok then
			warn("[RoadRage] Party drive failed: " .. tostring(err))
		end
		-- Nobody is left between the garage and the road: anyone not in traffic (and not riding
		-- along in a party car) goes back to the garage.
		for _, driver in drivers do
			if not seated[driver] and not inLobby[driver] and not waitForTrack(driver, 1.5) then
				backToLobby(driver, "🚧 Couldn't find you a gap. Try DRIVE again")
			end
		end
		driving[party] = nil
	end)
end

--------------------------------------------------------------------------------------------------
-- Actions (client -> server)
--------------------------------------------------------------------------------------------------

local function invite(player: Player, targetId: any)
	if not isUserId(targetId) then
		return
	end
	local target = Players:GetPlayerByUserId(targetId)
	local party = partyOf[player]
	if not target or target == player or not party or partyOf[target] == party then
		return
	end
	if #party.members >= LC.MaxParty then
		notice(player, "Your party is full")
		return
	end
	local now = os.clock()
	local mine = lastInvite[player] or {}
	lastInvite[player] = mine
	if now - (mine[target.UserId] or -math.huge) < LC.InviteCooldown then
		return
	end
	-- Roblox decides who may chat with whom (age groups, parental controls). No chat, no party.
	local talk = JamService.canTalk(player, target)
	if talk == nil then
		notice(player, "Checking... try that invite again in a second")
		return
	end
	local waitingFor = invites[target] and invites[target][player.UserId]
	if waitingFor and waitingFor.expires > now then
		return -- one invite at a time: the card is still up
	end
	mine[target.UserId] = now
	local declined = declinedUntil[target]
	if talk == false or (declined and (declined[player.UserId] or 0) > now) then
		-- Said the same way as any other miss, so nobody learns why.
		notice(player, target.DisplayName .. " can't join right now")
		return
	end
	local pending = invites[target] or {}
	invites[target] = pending
	pending[player.UserId] = { party = party, expires = now + LC.InviteSeconds }
	LobbyEvent:FireClient(target, "Invite", {
		userId = player.UserId,
		name = player.DisplayName,
		size = #party.members,
		seconds = LC.InviteSeconds,
	})
	notice(player, "📨 Invite sent to " .. target.DisplayName)
end

local function answer(player: Player, fromId: any, accepted: boolean)
	if not isUserId(fromId) then
		return
	end
	local pending = invites[player]
	local entry = pending and pending[fromId]
	if not entry then
		return
	end
	pending[fromId] = nil
	local inviter = Players:GetPlayerByUserId(fromId)
	if not accepted then
		local declined = declinedUntil[player] or {}
		declinedUntil[player] = declined
		declined[fromId] = os.clock() + LC.DeclineCooldown
		if inviter then
			notice(inviter, player.DisplayName .. " can't join right now")
		end
		return
	end
	local party = entry.party
	-- Still the inviter's party (they may have left it since), and nobody mid-drive switches.
	if os.clock() > entry.expires or parties[party.id] ~= party or not inviter or partyOf[inviter] ~= party then
		notice(player, "That invite ran out")
		return
	end
	local current = partyOf[player]
	if current and driving[current] then
		notice(player, "You're pulling into traffic. Try again in a moment")
		return
	end
	if not joinParty(player, party) then
		notice(player, "That party is full")
		return
	end
	if inLobby[player] then
		notice(player, "🎉 You joined " .. party.leader.DisplayName .. "'s party")
	elseif party.bay then
		notice(player, if LC.OwnCarsTogether then "🎉 You joined the party. They'll pull in beside you when they drive" else "🎉 You joined the party")
	end
end

local function drive(player: Player, solo: boolean)
	if not inLobby[player] then
		return
	end
	local current = partyOf[player]
	if current and driving[current] then
		return -- already on their way with the party
	end
	if solo then
		goSolo(player)
	end
	local party = partyOf[player]
	if not party or driving[party] then
		return
	end
	if not VehicleService.getVehicle(player) then
		notice(player, "Your car is still on its way 🚗")
		return
	end
	-- The leader drives everyone in the lobby out together. If the leader is already in the jam,
	-- each member drives in when they like and lands beside the party.
	if party.leader ~= player and inLobby[party.leader] then
		notice(player, "👑 " .. party.leader.DisplayName .. " starts the drive. Hit READY!")
		return
	end
	local drivers = { player }
	if party.leader == player then
		drivers = lobbyMembers(party)
		local waiting = 0
		for _, member in drivers do
			if member ~= player and not party.ready[member] then
				waiting += 1
			end
		end
		if waiting > 0 then
			notice(player, "Waiting for " .. waiting .. (if waiting == 1 then " driver" else " drivers") .. " to hit READY")
			return
		end
	end
	for _, member in drivers do
		if not VehicleService.getVehicle(member) then
			notice(player, "Waiting for " .. member.DisplayName .. "'s car 🚗")
			return
		end
	end
	driveOut(party, drivers)
end

local function onAction(player: Player, action: any, arg: any)
	if not LC.Enabled or typeof(action) ~= "string" or not actionLimit:allow(player) then
		return
	end
	local party = partyOf[player]
	if action == "invite" then
		invite(player, arg)
	elseif action == "accept" or action == "decline" then
		answer(player, arg, action == "accept")
	elseif action == "ready" then
		if party and inLobby[player] and typeof(arg) == "boolean" and party.leader ~= player then
			party.ready[player] = arg
		end
	elseif action == "ride" then
		if party and inLobby[player] and typeof(arg) == "boolean" and party.leader ~= player then
			party.ride[player] = arg and rideHandler ~= nil
		end
	elseif action == "kick" then
		if party and party.leader == player and isUserId(arg) and not driving[party] then
			local target = Players:GetPlayerByUserId(arg)
			if target and target ~= player and partyOf[target] == party then
				goSolo(target)
				notice(target, "You're in your own party now")
			end
		end
	elseif action == "leave" then
		if party and #party.members > 1 and not driving[party] then
			goSolo(player)
		end
	elseif action == "emote" then
		if party and inLobby[player] and typeof(arg) == "number" and arg == arg and arg % 1 == 0 then
			local emoji = LC.Emotes[arg]
			if emoji and emoteLimit:allow(player) then
				for _, member in lobbyMembers(party) do
					LobbyEvent:FireClient(member, "Emote", { userId = player.UserId, emoji = emoji })
				end
			end
		end
	elseif action == "prompted" then
		invitePrompted[player] = os.clock() -- they opened the 📨 game-invite prompt (see followInvite)
	elseif action == "drive" or action == "solo" then
		drive(player, action == "solo")
	elseif action == "find" then
		-- 🔍 FIND SOMEONE (like Neighbors' green button, Landon 2026-12-10): looking to chat from this moment
		-- (MatchService pairs nobody while they're still parked here), then out on their own like Drive
		-- solo. Once they're on the road the queue drops them into their match's traffic room.
		if inLobby[player] and not (party and driving[party]) and VehicleService.getVehicle(player) then
			if MatchService.startLooking(player) then
				drive(player, true)
			end
		elseif inLobby[player] then
			notice(player, "Your car is still on its way 🚗")
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Joining the server
--------------------------------------------------------------------------------------------------

-- JamService.canTalk, waiting a few seconds for Roblox's answer instead of guessing.
local function waitForTalk(a: Player, b: Player): boolean
	for _ = 1, 20 do
		local answer = JamService.canTalk(a, b)
		if answer ~= nil then
			return answer
		end
		if a.Parent ~= Players or b.Parent ~= Players then
			return false
		end
		task.wait(0.5)
	end
	return false
end

-- Same Roblox Party (Player.PartyId, readable on the server only) -> same lobby party.
local function groupRobloxParty(player: Player)
	local ok, partyId = pcall(function()
		return (player :: any).PartyId
	end)
	if not ok or typeof(partyId) ~= "string" or partyId == "" then
		return
	end
	robloxParty[player] = partyId
	for _, other in Players:GetPlayers() do
		local party = partyOf[other]
		if other ~= player and robloxParty[other] == partyId and party and #party.members < LC.MaxParty then
			-- Same rule as an invite: only people Roblox lets chat with each other share a party.
			if waitForTalk(player, other) and player.Parent == Players and partyOf[other] == party then
				joinParty(player, party)
			end
			return
		end
	end
end

-- A friend who joined through a game invite ("party:<userId>" launch data) lands in that party.
-- Launch data comes from the joining client (anyone can write a link with it), so it only counts
-- when the inviter opened the game-invite prompt in the last few minutes, and only for a FRIEND.
local function followInvite(player: Player)
	local ok, joinData = pcall(function()
		return player:GetJoinData()
	end)
	local launch = ok and typeof(joinData) == "table" and joinData.LaunchData
	if typeof(launch) ~= "string" then
		return
	end
	local inviterId = tonumber(string.match(launch, "^party:(%-?%d+)$"))
	local inviter = if inviterId and isUserId(inviterId) then Players:GetPlayerByUserId(inviterId) else nil
	local party = inviter and partyOf[inviter]
	if not inviter or not party or partyOf[player] == party then
		return
	end
	if os.clock() - (invitePrompted[inviter] or -math.huge) > LC.GameInviteWindow then
		return
	end
	local isFriend = false
	for _ = 1, 3 do
		local okFriend, result = pcall(function()
			return player:IsFriendsWith(inviter.UserId)
		end)
		if okFriend then
			isFriend = result == true
			break
		end
		task.wait(1)
	end
	if isFriend and waitForTalk(player, inviter) and player.Parent == Players and partyOf[inviter] == party and joinParty(player, party) then
		notice(player, "🎉 You joined " .. party.leader.DisplayName .. "'s party")
	end
end

local function onPlayerAdded(player: Player)
	inLobby[player] = true
	newParty(player)
	markVoiceDirty()
	if LC.AutoGroupRobloxParty then
		task.spawn(groupRobloxParty, player)
	end
	if LC.FollowGameInvites then
		task.spawn(followInvite, player)
	end
end

local function onPlayerRemoving(player: Player)
	removeFromParty(player)
	inLobby[player], robloxParty[player], invites[player] = nil, nil, nil
	declinedUntil[player], lastInvite[player], lastPark[player], invitePrompted[player] = nil, nil, nil, nil
	for _, pending in invites do
		pending[player.UserId] = nil
	end
	markVoiceDirty()
end

--------------------------------------------------------------------------------------------------
-- Public API
--------------------------------------------------------------------------------------------------

function LobbyService.isInLobby(player: Player): boolean
	return inLobby[player] == true
end

-- Party members of `player` (themselves included), for anything that wants to keep a party together.
function LobbyService.getParty(player: Player): { Player }
	local party = partyOf[player]
	return if party then table.clone(party.members) else { player }
end

function LobbyService.getLeader(player: Player): Player
	local party = partyOf[player]
	return if party then party.leader else player
end

-- The ride-along hook: `handler(driver, riders)` seats `riders` (party members who picked "ride")
-- in `driver`'s car once that car is in the jam. Return true if seated; false = their own cars
-- pull in beside instead. Riders are already out of the lobby when it's called.
function LobbyService.setRideHandler(handler: (Player, { Player }) -> boolean)
	rideHandler = handler
end

-- For StateService's State packet (the lobby screen and the party card).
-- Warns each different error once per server: a tick that fails for one player every second
-- would otherwise flood the log. The playtest monitor records [RoadRage] warnings.
local warnedErrors: { [string]: boolean } = {}
local function warnOnce(prefix: string, err: any)
	local message = prefix .. tostring(err)
	if not warnedErrors[message] then
		warnedErrors[message] = true
		warn(message)
	end
end

function LobbyService.getState(player: Player)
	if not LC.Enabled then
		return nil
	end
	local party = partyOf[player]
	if not party then
		return nil
	end
	local members = {}
	for _, member in party.members do
		table.insert(members, {
			userId = member.UserId,
			name = member.DisplayName,
			lobby = inLobby[member] == true,
			ready = party.ready[member] == true,
			ride = party.ride[member] == true,
			car = carLabel(member),
		})
	end
	local state = {
		inLobby = inLobby[player] == true,
		leader = party.leader.UserId,
		max = LC.MaxParty,
		members = members,
		driving = driving[party] == true,
		canRide = rideHandler ~= nil,
	}
	if inLobby[player] then
		local spot = spotFor(player)
		local _, root = VehicleService.getVehicle(player)
		state.bay = if party.bay then bayCFrame(party.bay) else nil
		state.bayNo = party.bay
		state.parked = spot ~= nil and root ~= nil and (root.Position - spot.Position).Magnitude < LC.ParkTolerance + 4
		state.anchorInJam = jamAnchor(party) ~= nil
		local sent = lastInvite[player] or {}
		local now = os.clock()
		local others = {}
		for _, other in Players:GetPlayers() do
			if partyOf[other] ~= party then
				local theirs = invites[other]
				local entry = theirs and theirs[player.UserId]
				table.insert(others, {
					userId = other.UserId,
					name = other.DisplayName,
					lobby = inLobby[other] == true,
					invited = entry ~= nil and entry.expires > now,
					cooling = now - (sent[other.UserId] or -math.huge) < LC.InviteCooldown,
				})
			end
		end
		state.others = others
	end
	return state
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function LobbyService.init()
	LobbyEvent = Remotes.event("LobbyEvent")
end

function LobbyService.start()
	-- Nobody parked in a bay can be sabotaged (a Server Nuke used to blow up lobby cars too).
	-- Required here, not at the top: SabotageService is required by JamService, which we require.
	require(script.Parent:WaitForChild("SabotageService")).setShelter(LobbyService.isInLobby)
	if not LC.Enabled then
		return
	end
	JamService.setJoinHold(function(player: Player): boolean
		return inLobby[player] == true
	end)
	-- In the lobby you hear only your party, and only your party hears you.
	JamService.addVoiceFilter(function(speaker: Player, listener: Player): boolean
		if not inLobby[speaker] and not inLobby[listener] then
			return false
		end
		local party = partyOf[speaker]
		return party == nil or party ~= partyOf[listener]
	end)
	Remotes.event("LobbyAction").OnServerEvent:Connect(onAction)
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	for _, player in Players:GetPlayers() do
		if not partyOf[player] then
			task.spawn(onPlayerAdded, player)
		end
	end

	while true do
		local now = os.clock()
		for player in inLobby do
			if player.Parent ~= Players then
				continue
			end
			-- Only a drive leaves the lobby. A car that turns up anywhere else (a fresh spawn or a
			-- respawn on the host's spawn slots, even one on a lane) is put back on its spot.
			-- In a pcall: one car mid-respawn mustn't stop parking and invites for everyone.
			local ok, err = pcall(park, player, now)
			if not ok then
				warnOnce("[RoadRage] LobbyService: parking failed for a player: ", err)
			end
		end
		-- Expired invites
		for target, pending in invites do
			for fromId, entry in pending do
				if now > entry.expires then
					-- Ignored is a quiet "no": that inviter waits as long as after a decline.
					pending[fromId] = nil
					local declined = declinedUntil[target] or {}
					declinedUntil[target] = declined
					declined[fromId] = now + LC.DeclineCooldown
				end
			end
			if next(pending) == nil then
				invites[target] = nil
			end
		end
		task.wait(0.1)
	end
end

return LobbyService
