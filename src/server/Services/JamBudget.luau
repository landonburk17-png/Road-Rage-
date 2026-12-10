--!strict
--[[
	JamBudget: how many NPC cars the server may have, and how they are shared out (TrafficService).

	Landon (2026-12-10): "only have cars where players are; if there are a lot of people you kind of
	stretch it thin but still put cars where they would block the players". So:

	1. One total for the whole server (Config.Traffic.ServerMaxCars): the jam, the loop round the city
	   joins (City.JunctionCars) and every city together. Each of those keeps its own cap, and while
	   their wants add up to more than the total, every one of them is scaled down by the same share
	   (share()): the traffic round each driver gets thinner, and nothing else changes for a quiet
	   server.
	2. The traffic walls come first. TrafficService's wall pass reports how many wall slots it found
	   with no car (setWallShort), and ambient top-ups always leave that much room, in the slot's own
	   budget and in the total (reserve / reserveTotal). A slot that still finds the total full takes
	   the ambient car farthest from every driver (out of sight) instead, and a stretch of road under
	   its share takes one from a stretch over it the same way, so a newcomer's traffic never waits
	   for the old cars to drive away.
	3. The jam's own cap still grows with its drivers (Config.Jam.CarsPerDriver for each driver over
	   BaseDrivers, up to MaxCarsCeiling), since every player's wall borrows about a dozen cars.
	4. More cars cost the server physics time. While the server's physics rate stays under
	   Config.Jam.MinPhysicsFps, the total steps down by BudgetStep every BudgetStepSeconds (from the
	   live count, never under Traffic.ServerMinCars, and only once the last step has landed), and it
	   climbs back the same way once the rate is over RecoverPhysicsFps. Cars over a lowered total are
	   trimmed a couple a pass, the farthest from every driver first (out of sight), and wall slots
	   still swap in a far car meanwhile.

	JamBudget.cap(drivers, base) -> number    the jam's own cap for this pass (TrafficService.manage)
	JamBudget.total(live) -> number           the server's total for this pass (math.huge when off)
	JamBudget.limit() -> number               that total as the last pass left it (spawns between passes)
	JamBudget.share(groups, total) -> number  scales each group's .budget to fit the total; the share kept
	JamBudget.setWallShort(counts)            [budget] = wall slots with no car, from the last wall pass
	JamBudget.reserve(group) / reserveTotal() room the ambient top-ups leave for those slots
	JamBudget.state() -> table                the numbers PlaytestService logs
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))

local JC = Config.Jam
local TC = Config.Traffic

local JamBudget = {}

local perDriver: number = math.max(0, JC.CarsPerDriver or 0)
local baseDrivers: number = math.max(0, JC.BaseDrivers or 0)
local maxCeiling: number = JC.MaxCarsCeiling or JC.MaxCars
local serverMax: number = TC.ServerMaxCars or 0 -- 0 = no total (each budget on its own, as before)
local serverMin: number = math.min(serverMax, TC.ServerMinCars or serverMax)
local minFps: number = JC.MinPhysicsFps or 0
local recoverFps: number = JC.RecoverPhysicsFps or 60
local step: number = math.max(1, JC.BudgetStep or 10)
local stepSeconds: number = math.max(1, JC.BudgetStepSeconds or 5)

local total: number = serverMax -- lowered while the server's physics rate is low
local smoothFps: number? = nil -- the physics rate, smoothed over a few passes
local nextStep = 0 -- os.clock() before which the total doesn't move again
local wallShort: { [string]: number } = {}
local shortTotal = 0
local last = {
	drivers = 0,
	budget = JC.MaxCars, -- the jam's own cap
	total = serverMax, -- the server's total this pass
	share = 1, -- how much of what every stretch of road wanted it gets (1 = all of it)
	short = 0, -- wall slots with no car, last wall pass
	fps = 60,
}

-- The jam's own cap for this pass. `base` is Config.Jam.MaxCars (Config.Traffic.MaxCars with the jam
-- off): the cap is never lower than that.
function JamBudget.cap(drivers: number, base: number): number
	if perDriver <= 0 then
		return base
	end
	local wanted = base + perDriver * math.max(0, drivers - baseDrivers)
	local budget = math.floor(math.clamp(wanted, base, math.max(base, maxCeiling)))
	last.drivers, last.budget = drivers, budget
	return budget
end

-- The server's total for this pass. `live` is how many NPC cars there are now.
function JamBudget.total(live: number): number
	if serverMax <= 0 then
		return math.huge
	end
	local now = os.clock()
	local fps = workspace:GetRealPhysicsFPS()
	smoothFps = if smoothFps then smoothFps * 0.8 + fps * 0.2 else fps
	local rate = smoothFps :: number
	if now >= nextStep then
		if rate < minFps and live <= total and live > serverMin then
			-- From the live count, not the total: a quiet server is far under it, and stepping the total
			-- down there would change nothing for a long while. And only once the last step has landed
			-- (the far cars over it are trimmed out of sight, TrafficService.manage), so it never runs
			-- down to the floor while the cars are still there.
			total = math.max(serverMin, live - step)
			nextStep = now + stepSeconds
		elseif rate >= recoverFps and total < serverMax then
			total = math.min(serverMax, total + step)
			nextStep = now + stepSeconds * 2 -- climb back slower than it steps down
		end
	end
	last.total, last.fps = total, math.floor(rate * 10 + 0.5) / 10
	return total
end

-- The total as the last pass left it (math.huge when there is none): every spawn but a paid convoy's
-- stays under it.
function JamBudget.limit(): number
	return if serverMax <= 0 then math.huge else total
end

-- Stretch it thin: groups = { { budget, wanted } } (the jam, the junctions, each city). What they'd
-- use (each one's wants up to its own budget) is scaled by one share so it fits the total, and each
-- group's budget becomes its part. Returns that share (1 = nothing scaled).
function JamBudget.share(groups: { any }, limit: number): number
	local demand = 0
	for _, group in groups do
		demand += math.min(group.budget, group.wanted)
	end
	local share = 1
	if demand > limit and demand > 0 then
		share = math.max(0, limit) / demand
		for _, group in groups do
			group.budget = math.min(group.budget, group.wanted) * share
		end
	end
	last.share = math.floor(share * 100 + 0.5) / 100
	return share
end

-- [budget name] = wall slots the last wall pass found with no car (TrafficService.updateWalls).
function JamBudget.setWallShort(counts: { [string]: number })
	wallShort = counts
	shortTotal = 0
	for _, count in counts do
		shortTotal += count
	end
	last.short = shortTotal
end

function JamBudget.reserve(group: string): number
	return wallShort[group] or 0
end

function JamBudget.reserveTotal(): number
	return shortTotal
end

function JamBudget.state()
	return table.clone(last)
end

return JamBudget
