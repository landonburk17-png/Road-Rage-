--[[
	HostBridge: the one door between the host game's own scripts (Road_Rage_V2's
	ServerScriptService.RoadRage) and the add-on, used once the economies are merged
	(Config.Economy.Unified).

	Why a bridge: the host script shouldn't reach into DataService or SabotageService internals.
	It requires this module and gets a small, stable API instead:

		local HostBridge = require(game.ServerScriptService.RoadRageServer.HostBridge)
		HostBridge.waitForProfile(player)             -- yields until the save is loaded (or timeout)
		HostBridge.canSave(player)                    -- false for a temporary (never saved) profile
		HostBridge.getCash(player) / addCash / spendCash   -- 💵 cash: cars and crates
		HostBridge.getBolts(player) / addBolts / spendBolts -- 🔩 Bolts: driving pay, customization
		HostBridge.ownsCar / unlockCar / getOwnedCars / getSelectedCar / setSelectedCar
		HostBridge.CashChanged:Connect(function(player, cash) ... end)  -- resync the host HUD
		HostBridge.registerHost({ destroyCar = function(player) ... end })

	ModuleScripts are cached per server, so the host script and the add-on share the same wallet.
	Everything the host passes in is still treated as untrusted-ish input (types and NaN checked),
	because a typo there could otherwise corrupt saves.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DataService = require(script.Parent:WaitForChild("Services"):WaitForChild("DataService"))

local HostBridge = {}

local hooks = {} -- [hookName] = function registered by the host game

HostBridge.CashChanged = DataService.CashChanged

local function validAmount(amount: any): boolean
	return typeof(amount) == "number" and amount == amount and amount >= 0 and amount < 1e9
end

-- True when the merged economy is switched on (Config.Economy.Unified).
function HostBridge.isEnabled(): boolean
	return Config.Economy.Unified == true
end

-- Yields until the player's save is loaded. Returns false on timeout or if they left.
function HostBridge.waitForProfile(player: Player, timeout: number?): boolean
	return DataService.waitFor(player, timeout or 15) ~= nil
end

-- True when the player's wallet came from the store and will be saved (false for the temporary
-- profile DataService hands out after a failed load).
function HostBridge.canSave(player: Player): boolean
	return DataService.isSaveable(player)
end

function HostBridge.getCash(player: Player): number
	local profile = DataService.get(player)
	return if profile then profile.cash else 0
end

function HostBridge.addCash(player: Player, amount: number)
	if validAmount(amount) then
		DataService.addCash(player, math.floor(amount))
	end
end

-- Takes the cash if the player can afford it. Returns false (and takes nothing) otherwise.
function HostBridge.spendCash(player: Player, amount: number): boolean
	if not validAmount(amount) then
		return false
	end
	return DataService.spendCash(player, math.floor(amount))
end

-- 🔩 Bolts, the easy currency (Config.Economy.Bolts): what driving pays and what customization
-- costs. Before a profile is split, or with Bolts off, these are the cash balance.
function HostBridge.getBolts(player: Player): number
	return DataService.getBolts(player)
end

function HostBridge.addBolts(player: Player, amount: number)
	if validAmount(amount) then
		DataService.addBolts(player, math.floor(amount))
	end
end

-- Bolts earned by playing (the host's driving pay): the VIP multiplier applies (DataService.earnBolts).
function HostBridge.earnBolts(player: Player, amount: number)
	if validAmount(amount) then
		DataService.earnBolts(player, math.floor(amount))
	end
end

function HostBridge.spendBolts(player: Player, amount: number): boolean
	if not validAmount(amount) then
		return false
	end
	return DataService.spendBolts(player, math.floor(amount))
end

-- Saves the wallet soon. The host calls it after taking cash for something saved elsewhere (a crate
-- in the garage's store), so a crash can't keep both the crate and the cash.
function HostBridge.saveWallet(player: Player)
	DataService.saveAsync(player)
end

function HostBridge.ownsCar(player: Player, carId: string): boolean
	return typeof(carId) == "string" and DataService.ownsCar(player, carId)
end

function HostBridge.unlockCar(player: Player, carId: string)
	if typeof(carId) == "string" then
		DataService.unlockCar(player, carId)
	end
end

function HostBridge.getOwnedCars(player: Player): { [string]: boolean }
	return DataService.getOwnedCars(player)
end

function HostBridge.getSelectedCar(player: Player): string
	return DataService.getSelectedCar(player)
end

function HostBridge.setSelectedCar(player: Player, carId: string): boolean
	return typeof(carId) == "string" and DataService.setSelectedCar(player, carId)
end

-- The host game hands over functions the shop needs. Call once after they're defined.
--   destroyCar(player) -> boolean   blows up their car (Explode, Nuke); false if they had none
--   carAge(player) -> number        seconds since their car spawned (spawn protection)
--   spendCash(player, amount) -> boolean   takes cash from the host wallet (car customization)
--   addCash(player, amount)          gives it back (a customization that couldn't be saved)
--   getCash(player) -> number        the host wallet's balance
-- The wallet hooks are only used while the economies are separate; merged, the add-on wallet is used.
local KNOWN_HOOKS = { destroyCar = true, carAge = true, spendCash = true, addCash = true, getCash = true }
function HostBridge.registerHost(newHooks: { [string]: any })
	for name, fn in newHooks do
		if KNOWN_HOOKS[name] and typeof(fn) == "function" then
			hooks[name] = fn
		else
			warn("[RoadRage] HostBridge.registerHost ignored " .. tostring(name))
		end
	end
end

function HostBridge.getHook(name: string): ((...any) -> ...any)?
	return hooks[name]
end

-- True once the host game has registered its hooks (the HUD uses it to show Explode/Nuke).
function HostBridge.isLinked(): boolean
	return hooks.destroyCar ~= nil
end

return HostBridge
