--!strict
--[[
	JamBudget: how many NPC cars the jam (TrafficService's "highway" budget) may have right now.

	Every player's traffic wall borrows about a dozen cars: the car in front, the car behind and a
	column in each lane beside them. A fixed budget tuned for a few drivers left a full server with a
	wall round each player and empty road everywhere else, and the walls themselves went short. So the
	budget grows with the drivers on the jam roads (Config.Jam.CarsPerDriver for each driver over
	BaseDrivers), up to MaxCarsCeiling.

	More cars cost the server physics time. While the server's physics rate stays under MinPhysicsFps,
	the ceiling steps down by BudgetStep every BudgetStepSeconds (never under MaxCars), and it climbs
	back the same way once the rate is over RecoverPhysicsFps. Cars over a lowered budget aren't taken
	away: no new ones come until the jam is back under it.

	JamBudget.cap(drivers, base) -> number   the budget for this pass (TrafficService.manage)
	JamBudget.state() -> table               the numbers PlaytestService logs
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))

local JC = Config.Jam

local JamBudget = {}

local perDriver: number = math.max(0, JC.CarsPerDriver or 0)
local baseDrivers: number = math.max(0, JC.BaseDrivers or 0)
local maxCeiling: number = JC.MaxCarsCeiling or JC.MaxCars
local minFps: number = JC.MinPhysicsFps or 0
local recoverFps: number = JC.RecoverPhysicsFps or 60
local step: number = math.max(1, JC.BudgetStep or 10)
local stepSeconds: number = math.max(1, JC.BudgetStepSeconds or 5)

local ceiling: number = maxCeiling -- lowered while the server's physics rate is low
local smoothFps: number? = nil -- the physics rate, smoothed over a few passes
local nextStep = 0 -- os.clock() before which the ceiling doesn't move again
local last = { drivers = 0, budget = JC.MaxCars, ceiling = maxCeiling, fps = 60 }

-- The budget for this pass. `base` is the jam's own MaxCars (Config.Jam.MaxCars, or
-- Config.Traffic.MaxCars with the jam off): the budget is never lower than that.
function JamBudget.cap(drivers: number, base: number): number
	if perDriver <= 0 then
		return base
	end
	local now = os.clock()
	local fps = workspace:GetRealPhysicsFPS()
	smoothFps = if smoothFps then smoothFps * 0.8 + fps * 0.2 else fps
	local rate = smoothFps :: number
	if now >= nextStep then
		if rate < minFps and math.min(ceiling, last.budget) > base then
			-- From the live budget, not the ceiling: with few drivers the ceiling is far above it.
			ceiling = math.max(base, math.min(ceiling, last.budget) - step)
			nextStep = now + stepSeconds
		elseif rate >= recoverFps and ceiling < maxCeiling then
			ceiling = math.min(maxCeiling, ceiling + step)
			nextStep = now + stepSeconds * 2 -- climb back slower than it steps down
		end
	end
	local wanted = base + perDriver * math.max(0, drivers - baseDrivers)
	local budget = math.floor(math.clamp(wanted, base, math.max(base, ceiling)))
	last.drivers, last.budget, last.ceiling, last.fps = drivers, budget, ceiling, math.floor(rate * 10 + 0.5) / 10
	return budget
end

function JamBudget.state()
	return table.clone(last)
end

return JamBudget
