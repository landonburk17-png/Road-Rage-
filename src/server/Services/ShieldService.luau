--[[
	ShieldService: the 🛡️ Force Field, the only Common power (Config.Powers.Shield; Landon 2026-12-10:
	"a sort of passive mode that protects players who don't wanna die by other players. Basically it
	takes up your current item slot but it makes you invulnerable to things like laser blasts, oil
	spills, car bomb and everything else. But the catch is you have to use it every 5 minutes or it
	goes away, and using it would just be a button press").

	Owning it works like every power (a CarCatalog row, `power = "Shield"`, held as copies), plus the
	⚡ POWERS shop for SC.BoltsPrice 🔩 Bolts ("buy", marked and held like the others). Everyone has it
	in Studio (EveryoneInStudio). Player attributes: `RoadRageShield` (may use it, display only),
	`RoadRageShieldOwned` (really holds a copy) and `RoadRageShieldUntil`: the server time it runs
	out, set ONLY here and cleared by PowerGuard.usingPower. Everything that protects reads that one
	attribute: SabotageService.protectionFor (so every power's player hits and every sabotage refuse
	a shielded car), and every device's ShieldController draws the bubble from it.

	Remote `Shield` (client -> server): ("press"): on for Duration. A press while it is still on is
	refused (Landon 2026-12-10: "You shouldn't be able to reset the force field timer until after it
	has gone away"), so it runs out every Duration and you turn it back on after that.
	Refused for AttackLockout seconds after the player used a power, and while anyone they hit still
	holds a free 😈 shot back at them (PowerGuard.shieldWait), so nobody blasts someone and hides.
	A loop once a second toasts WarnBefore seconds ahead and clears it when it runs out.
	⬆️ Item levels (Config.ItemLevels): when it runs out by itself it can't go on again for its
	Recharge plus StepSeconds per level below the top (0 at level 4, 45 s at level 1). The Player
	attribute `RoadRageShieldReadyAt` (server time) holds that, set only here, for the HUD's countdown.

	Pillars: 5 (fun without voice, and without being a target: the opt-out for players who only want
	to drive and talk), 2 (frenemies: you choose when to drop it and join the chaos).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local ItemLevels = require(Shared:WaitForChild("ItemLevels")) -- ⬆️ the recharge by level (Config.ItemLevels)
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local GarageService = require(script.Parent:WaitForChild("GarageService"))
local DataService = require(script.Parent:WaitForChild("DataService"))
local PowerGuard = require(script.Parent:WaitForChild("PowerGuard"))
local PowerLoadout = require(script.Parent:WaitForChild("PowerLoadout")) -- the one equipped power

local SC = Config.Powers.Shield
local POWER_ID = "ForceField"
local IS_STUDIO = RunService:IsStudio()

local ShieldService = {}

local remote: RemoteEvent
local pressLimit = RateLimiter.new(math.max(1, SC.PressesPerSecond or 2), 1)
local buyLimit = RateLimiter.new(1, 2)
local warned = {} -- [Player] = the RoadRageShieldUntil value they were warned about

local function toast(player: Player, text: string)
	Remotes.event("Effect"):FireClient(player, "Toast", { text = text })
end

local function owns(player: Player): boolean
	if (IS_STUDIO and SC.EveryoneInStudio) or Config.Powers.EveryoneForPlaytest == true then
		return true
	end
	return GarageService.owns(player, POWER_ID)
end

local function refreshOwned(player: Player)
	if typeof(player) == "Instance" and player:IsA("Player") and player.Parent then
		local can = SC.Enabled == true and owns(player)
		player:SetAttribute("RoadRageShield", can)
		player:SetAttribute("RoadRageShieldOwned", GarageService.owns(player, POWER_ID))
		if not can and player:GetAttribute("RoadRageShieldUntil") ~= nil then
			player:SetAttribute("RoadRageShieldUntil", nil) -- traded or sold it away
		end
	end
end

local function onPress(player: Player)
	if not pressLimit:allow(player) or not SC.Enabled or not owns(player) or not PowerLoadout.is(player, "Shield") then
		return
	end
	local left, why = PowerGuard.shieldWait(player)
	if left > 0 then
		local text = if why == "revenge" then "🛡️ Someone you hit can still shoot back: Force Field in %ds" else "🛡️ You just used an item: Force Field in %ds"
		toast(player, string.format(text, math.ceil(left)))
		return
	end
	local readyAt = player:GetAttribute("RoadRageShieldReadyAt")
	if typeof(readyAt) == "number" and readyAt > workspace:GetServerTimeNow() then
		toast(player, string.format("🛡️ Force Field recharging: %ds. Upgrade it in 🎒 ITEMS to wait less.", math.ceil(readyAt - workspace:GetServerTimeNow())))
		return
	end
	local untilTime = player:GetAttribute("RoadRageShieldUntil")
	if PowerGuard.shielded(player) and typeof(untilTime) == "number" then
		-- No topping up: it has to run out before it can go on again.
		local left = math.ceil(untilTime - workspace:GetServerTimeNow())
		toast(player, string.format("🛡️ Force Field already on: %d:%02d left. Turn it on again once it runs out.", left // 60, left % 60))
		return
	end
	player:SetAttribute("RoadRageShieldUntil", workspace:GetServerTimeNow() + SC.Duration)
	PowerLoadout.used(player) -- a tap is a use: the swap wait starts again
	warned[player] = nil
	toast(player, string.format("🛡️ Force Field on for %d minutes.", math.floor(SC.Duration / 60 + 0.5)))
end

-- 🔩 The POWERS shop's purchase, as for the other powers.
local function onBuy(player: Player)
	if not buyLimit:allow(player) then
		return
	end
	local price = SC.BoltsPrice
	if not SC.Enabled or typeof(price) ~= "number" or price ~= price or price <= 0 then
		return
	end
	price = math.floor(price)
	if GarageService.owns(player, POWER_ID) then
		refreshOwned(player)
		toast(player, "🛡️ You already own the Force Field")
		return
	end
	if GarageService.priceFor(player, POWER_ID) == nil then
		toast(player, "🛡️ Can't buy it right now. Is your garage full?")
		return
	end
	if not DataService.spendBolts(player, price) then
		toast(player, "🔩 Not enough Bolts yet")
		return
	end
	GarageService.purchased(player, POWER_ID, "bolts") -- on hold for a while (Config.Powers.BoltsBought)
	if GarageService.owns(player, POWER_ID) then
		DataService.saveAsync(player)
		toast(player, "🛡️ The Force Field is yours! Equip it here to put it on your HUD")
	else
		DataService.addBolts(player, price) -- a refund, so not earnBolts (no VIP x2)
		toast(player, "🛡️ That didn't go through. Your Bolts are back.")
	end
	refreshOwned(player)
end

function ShieldService.init()
	remote = Remotes.event("Shield")
end

function ShieldService.start()
	remote.OnServerEvent:Connect(function(player: Player, action: any)
		if action == "press" then
			onPress(player)
		elseif action == "buy" then
			onBuy(player)
		end
	end)
	Players.PlayerAdded:Connect(refreshOwned)
	for _, player in Players:GetPlayers() do
		refreshOwned(player)
	end
	GarageService.Changed:Connect(refreshOwned)
	Players.PlayerRemoving:Connect(function(player)
		warned[player] = nil
	end)
	task.spawn(function()
		while true do
			task.wait(1)
			local now = workspace:GetServerTimeNow()
			for _, player in Players:GetPlayers() do
				local untilTime = player:GetAttribute("RoadRageShieldUntil")
				if typeof(untilTime) == "number" then
					if untilTime <= now then
						player:SetAttribute("RoadRageShieldUntil", nil)
						warned[player] = nil
						local recharge = ItemLevels.cooldown(player, "Shield", SC.Recharge or 0)
						if recharge > 0 then
							player:SetAttribute("RoadRageShieldReadyAt", untilTime + recharge)
							toast(player, string.format("🛡️ Your Force Field ran out. It recharges for %ds, then tap FIELD.", math.ceil(untilTime + recharge - now)))
						else
							toast(player, "🛡️ Your Force Field ran out. Tap FIELD to turn it back on.")
						end
					elseif untilTime - now <= SC.WarnBefore and warned[player] ~= untilTime then
						warned[player] = untilTime
						toast(player, string.format("🛡️ Force Field ends in %ds", math.ceil(untilTime - now)))
					end
				end
			end
		end
	end)
end

return ShieldService
