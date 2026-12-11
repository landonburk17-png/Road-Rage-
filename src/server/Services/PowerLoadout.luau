--[[
	PowerLoadout: the ONE ⚡ power a player has equipped (Config.Powers.Slot; Landon 2026-12-10: "the
	player should only be able to have 1 item equipped at once ... you should only be able to use one
	at a time with having to swap out what you have equipped through a menu").

	The server decides. The equipped power is the Player attribute `RoadRagePower` ("Shield",
	"Laser", "Bomb", "Oil", "OilCannon" or nil), set only here, saved in the profile (`powerSlot`) so it comes back
	next session. Every power service refuses a use unless `PowerLoadout.is(player, name)` (the free
	😈 Laser revenge shot is the one exception: it isn't a power you chose, so it works whatever is
	equipped). A power counts as yours when its own service's "may use" attribute is true
	(`RoadRage<Name>`: owns a copy, or Studio's EveryoneInStudio), so this module never needs the
	power services.

	Remote `PowerEquip` (client -> server): ("equip", name), from the POWERS shop's EQUIP button only
	(the HUD has no swap). In the lobby it's free; on the road a swap waits `SwapCooldown` seconds
	after the last one and after you drive out of the lobby (so the choice made there counts). The
	attribute `RoadRagePowerSwapAt` (server time, nil in the lobby) lets the shop count down.
	Swapping away from the Force Field switches it off: it was what that slot held. Using the
	equipped power starts the same wait (`PowerLoadout.used`, Landon 2026-12-10: "make the cooldown
	trigger whenever the item is used"), so nobody fires one power and swaps straight to another.

	When the equipped power stops being yours (sold, traded, scrapped) or you own one and nothing is
	equipped, the saved choice or else the first one you own in `Slot.Order` is equipped by itself.
	Ownership attributes arrive one by one after the garage loads, so a default picked that way is
	only a stand-in (`autoPicked`): the saved choice replaces it as soon as it is yours, unless you
	equipped something by hand first.

	🚨 The BOOST slot (Config.Boosts, Landon 2026-12-10: the F button "boost different items"): one
	boost equipped beside the item, the Player attribute `RoadRageBoost`, saved as `boostSlot`, changed
	with ("boost", name) from the ITEMS menu's BOOSTS tab. A boost may be used when its entry is `Free`
	(the Used Police Siren, free for everyone: Landon picked it on a card) or the player holds the
	attribute `RoadRageBoost<Name>Owned` (for boosts sold later). What F does is JamService's Drive
	Away, which reads RoadRageBoost directly (JamService can't require this module: LobbyService
	requires JamService). Boost swaps have no wait yet: there is only one boost.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))

local SLOT = Config.Powers.Slot
local ATTR = "RoadRagePower"
local SWAP_ATTR = "RoadRagePowerSwapAt"
local LABELS = { Shield = "🛡️ Force Field", Laser = "🔫 Laser Blaster", Bomb = "💣 Bomb", Oil = "🛢️ Oil Slick", OilCannon = "🛢️ Oil Cannon" }
local BOOSTS = Config.Boosts
local BOOST_ATTR = "RoadRageBoost"

local PowerLoadout = {}

local remote: RemoteEvent
local swapLimit = RateLimiter.new(math.max(1, SLOT.SwapsPerSecond or 2), 1)
local swapReadyAt = {} -- [Player] = os.clock() when they may swap again on the road
local autoPicked = {} -- [Player] = true while the equipped power is a default, not their choice
local wasInLobby = {} -- [Player] = boolean, last seen by the lobby watch

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

local function known(name: any): boolean
	return type(name) == "string" and table.find(SLOT.Order, name) ~= nil
end

local function mayUse(player: Player, name: string): boolean
	return known(name) and player:GetAttribute("RoadRage" .. name) == true
end

function PowerLoadout.equipped(player: Player): string?
	local name = player:GetAttribute(ATTR)
	return if known(name) then name else nil
end

-- May `player` use power `name` right now as far as the slot goes (equipped and still theirs)?
function PowerLoadout.is(player: Player, name: string): boolean
	return PowerLoadout.equipped(player) == name and mayUse(player, name)
end

local function set(player: Player, name: string?, byHand: boolean?)
	local old = PowerLoadout.equipped(player)
	if old == name then
		return
	end
	if old == "Shield" and player:GetAttribute("RoadRageShieldUntil") ~= nil then
		local untilTime = player:GetAttribute("RoadRageShieldUntil")
		local on = typeof(untilTime) == "number" and untilTime > workspace:GetServerTimeNow()
		player:SetAttribute("RoadRageShieldUntil", nil)
		if on and byHand then
			toast(player, "🛡️ Force Field off: you equipped another item")
		end
	end
	player:SetAttribute(ATTR, name)
end

-- Keep the slot valid: the equipped power must still be yours; with nothing equipped, take the
-- saved choice, else the first one you own.
local function validate(player: Player)
	if not player.Parent then
		return
	end
	local current = PowerLoadout.equipped(player)
	local profile = DataService.get(player)
	local saved = profile and profile.powerSlot
	if current and mayUse(player, current) and not (autoPicked[player] and saved ~= current) then
		return
	end
	if known(saved) and mayUse(player, saved) then
		autoPicked[player] = nil
		set(player, saved)
		return
	end
	if current and mayUse(player, current) then
		return -- a stand-in default, still waiting for the saved choice to load
	end
	for _, name in SLOT.Order do
		if mayUse(player, name) then
			autoPicked[player] = true
			set(player, name)
			return
		end
	end
	set(player, nil)
end

local function onEquip(player: Player, name: any)
	if not swapLimit:allow(player) or not known(name) then
		return
	end
	if not mayUse(player, name) then
		toast(player, "🎒 You don't own that item yet")
		return
	end
	if PowerLoadout.equipped(player) == name then
		return
	end
	local now = os.clock()
	local inLobby = LobbyService.isInLobby(player)
	local wait = (swapReadyAt[player] or 0) - now
	if not inLobby and wait > 0 then
		toast(player, string.format("🎒 You can swap items again in %ds", math.ceil(wait)))
		return
	end
	autoPicked[player] = nil
	set(player, name, true)
	local profile = DataService.get(player)
	if profile then
		profile.powerSlot = name
	end
	if not inLobby then
		local cooldown = SLOT.SwapCooldown or 0
		swapReadyAt[player] = now + cooldown
		player:SetAttribute(SWAP_ATTR, workspace:GetServerTimeNow() + cooldown)
	end
	toast(player, (LABELS[name] or name) .. " equipped")
end

-- The equipped power was just used (PowerGuard.usingPower, a Force Field tap): the swap wait
-- starts again, so firing one power and swapping straight to the next isn't possible.
function PowerLoadout.used(player: Player)
	if LobbyService.isInLobby(player) then
		return
	end
	local cooldown = SLOT.SwapCooldown or 0
	local now = os.clock()
	if cooldown <= 0 or (swapReadyAt[player] or 0) >= now + cooldown then
		return
	end
	swapReadyAt[player] = now + cooldown
	player:SetAttribute(SWAP_ATTR, workspace:GetServerTimeNow() + cooldown)
end

-- 🚨 The boost slot ------------------------------------------------------------------------------

local function knownBoost(name: any): boolean
	return type(name) == "string" and BOOSTS ~= nil and table.find(BOOSTS.Order, name) ~= nil
end

local function mayUseBoost(player: Player, name: string): boolean
	if not knownBoost(name) then
		return false
	end
	local entry = BOOSTS[name]
	return type(entry) == "table" and (entry.Free == true or player:GetAttribute(BOOST_ATTR .. name .. "Owned") == true)
end

function PowerLoadout.boost(player: Player): string?
	local name = player:GetAttribute(BOOST_ATTR)
	return if knownBoost(name) and mayUseBoost(player, name) then name else nil
end

-- The equipped boost must still be yours; otherwise the saved one, else the first you may use.
local function validateBoost(player: Player)
	if not player.Parent or BOOSTS == nil then
		return
	end
	local current = player:GetAttribute(BOOST_ATTR)
	local profile = DataService.get(player)
	local saved = profile and profile.boostSlot
	if knownBoost(current) and mayUseBoost(player, current) and (saved == nil or saved == current or not mayUseBoost(player, saved)) then
		return
	end
	if knownBoost(saved) and mayUseBoost(player, saved) then
		player:SetAttribute(BOOST_ATTR, saved)
		return
	end
	for _, name in BOOSTS.Order do
		if mayUseBoost(player, name) then
			player:SetAttribute(BOOST_ATTR, name)
			return
		end
	end
	player:SetAttribute(BOOST_ATTR, nil)
end

local function onEquipBoost(player: Player, name: any)
	if not swapLimit:allow(player) or not knownBoost(name) then
		return
	end
	if not mayUseBoost(player, name) then
		toast(player, "🚨 You don't own that boost yet")
		return
	end
	if player:GetAttribute(BOOST_ATTR) == name then
		return
	end
	player:SetAttribute(BOOST_ATTR, name)
	local profile = DataService.get(player)
	if profile then
		profile.boostSlot = name
	end
	local entry = BOOSTS[name]
	toast(player, string.format("%s %s equipped on F", entry.Icon or "🚨", entry.Label or name))
end

local function watch(player: Player)
	validateBoost(player)
	-- A boost you must own (not Free) that leaves your garage comes off F.
	for _, name in BOOSTS and BOOSTS.Order or {} do
		player:GetAttributeChangedSignal(BOOST_ATTR .. name .. "Owned"):Connect(function()
			validateBoost(player)
		end)
	end
	for _, name in SLOT.Order do
		player:GetAttributeChangedSignal("RoadRage" .. name):Connect(function()
			validate(player)
		end)
	end
	validate(player)
	-- The saved choice is only known once the profile has loaded (validate prefers it over a
	-- stand-in default; a power equipped by hand meanwhile stays, and onEquip saved it).
	task.spawn(function()
		local profile = DataService.waitFor(player, 30)
		if profile and player.Parent then
			validate(player)
			validateBoost(player)
		end
	end)
end

function PowerLoadout.init()
	remote = Remotes.event("PowerEquip")
end

function PowerLoadout.start()
	remote.OnServerEvent:Connect(function(player: Player, action: any, name: any)
		if action == "equip" then
			onEquip(player, name)
		elseif action == "boost" then
			onEquipBoost(player, name)
		end
	end)
	Players.PlayerAdded:Connect(watch)
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		swapReadyAt[player], autoPicked[player], wasInLobby[player] = nil, nil, nil
	end)
	-- Swaps are free in the lobby; driving out starts the road's wait, so a power can't be used
	-- and swapped straight away for a second one.
	task.spawn(function()
		while true do
			task.wait(1)
			for _, player in Players:GetPlayers() do
				local now = LobbyService.isInLobby(player)
				if now ~= wasInLobby[player] then
					if now then
						swapReadyAt[player] = nil
						player:SetAttribute(SWAP_ATTR, nil)
					elseif wasInLobby[player] ~= nil then
						local cooldown = SLOT.SwapCooldown or 0
						swapReadyAt[player] = math.max(swapReadyAt[player] or 0, os.clock() + cooldown)
						player:SetAttribute(SWAP_ATTR, workspace:GetServerTimeNow() + (swapReadyAt[player] - os.clock()))
					end
					wasInLobby[player] = now
				end
			end
		end
	end)
end

return PowerLoadout
