--!strict
--[[
	ArcadeGames: the rules of the phone's 🕹️ Arcade games (Config.Arcade), run by BOTH the player's
	phone, to play, and the server, to replay the round and decide the score.

	Why it's built this way: the score pays 🔩 Bolts, so the phone's own score is never trusted.
	A round is (game, seed, taps): the server hands out the seed, the phone plays and sends back
	every tap with the tick it happened on, and ArcadeService runs the very same rules from the same
	seed with those taps. Whatever score THAT gives is the score. So the maths here must come out
	identical on every device:
	  - integers only (positions in "units", speeds in units per tick), never math.sin or division
	    that leaves a fraction behind;
	  - our own random numbers (xorshift32 in bit32), not Random, so the sequence can never differ
	    between a phone, a computer and the server;
	  - a fixed tick (Config.Arcade.TickRate): a game only moves in whole ticks, and a tap belongs
	    to the tick it is applied on.
	Nothing here touches the game world. Visual-only details (a car's colour) are drawn from the
	same random sequence so both sides stay in step, but they never change a score.

	Pure skill, like an arcade cabinet: every layout can be beaten (Fast Lane never blocks every lane
	and never asks for a two-lane jump between rows that block two lanes), the luck only picks the
	layout, and the taps decide everything else. Nothing is staked to play (Roblox bans playable and
	simulated gambling): ArcadeService pays from the score only.

	API
	  ArcadeGames.new(gameId, seed) -> state       a fresh round (nil for an unknown game)
	  ArcadeGames.step(state, action)              one tick; action 0 = no tap, else a game's tap
	  ArcadeGames.replay(gameId, seed, taps, endTick) -> state
	      taps is a flat list { tick1, action1, tick2, action2, ... } with strictly rising ticks;
	      returns the state after endTick ticks or when the round ended, whichever came first.
	  ArcadeGames.checkTaps(gameId, taps, endTick) -> boolean   is the list well formed
	  state.over, state.score, state.tick, state.crashed

	Taps: Fast Lane ("Dash") 1 = left, 2 = right. Car Stacker ("Stack") 1 = drop.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage:WaitForChild("RoadRage"):WaitForChild("Config"))

local AC = Config.Arcade

local ArcadeGames = {}

type State = { [string]: any }

ArcadeGames.TickRate = math.floor(AC.TickRate)

-- Every number a game reads, floored once, so a stray decimal in Config can't make a phone and
-- the server disagree.
local function ints(rules: { [string]: any }): { [string]: any }
	local out = {}
	for key, value in rules do
		out[key] = if type(value) == "number" then math.floor(value) else value
	end
	return out
end

local DASH = ints(AC.Games.Dash)
local STACK = ints(AC.Games.Stack)
DASH.Lanes = math.max(2, DASH.Lanes) -- one lane would leave nowhere to dodge to

-- The taps each game understands (anything else in a tap list makes the round invalid).
local TAPS = { Dash = { [1] = true, [2] = true }, Stack = { [1] = true } }

--------------------------------------------------------------------------------------------------
-- Random numbers: xorshift32. bit32 works on unsigned 32-bit integers on every platform.
--------------------------------------------------------------------------------------------------

local function nextRandom(state: State): number
	local x = state.rng
	x = bit32.bxor(x, bit32.lshift(x, 13))
	x = bit32.bxor(x, bit32.rshift(x, 17))
	x = bit32.bxor(x, bit32.lshift(x, 5))
	state.rng = x
	return x
end

-- 0 .. n - 1
local function roll(state: State, n: number): number
	return nextRandom(state) % n
end

local function seedState(state: State, seed: number)
	local s = bit32.band(math.floor(math.abs(seed)), 0xFFFFFFFF)
	if s == 0 then
		s = 0x9E3779B9 -- xorshift never leaves 0
	end
	state.rng = s
	for _ = 1, 8 do
		nextRandom(state) -- seeds next to each other start far apart
	end
end

--------------------------------------------------------------------------------------------------
-- 🏎️ Fast Lane ("Dash"): three lanes of oncoming traffic, tap left or right to dodge, grab 🔩 for
-- extra points. It speeds up. One hit ends the run. y runs down the screen: 0 is the top edge,
-- DASH.Field the bottom; a row of cars spawns just above the top and moves down.
--------------------------------------------------------------------------------------------------

local function dashSpeed(tick: number): number
	return math.min(DASH.MaxSpeed, DASH.StartSpeed + tick // math.max(1, DASH.SpeedUpTicks))
end

local function dashSpawn(state: State)
	local lanes = DASH.Lanes
	local level = state.speed - DASH.StartSpeed
	local double = roll(state, 1000) < math.min(DASH.DoubleMax, DASH.DoubleBase + level * DASH.DoublePerLevel)
	local blocked = table.create(lanes, false)
	local free = {}
	if double and lanes >= 2 then
		-- One free lane, at most one lane away from a lane the row before left free, so the way
		-- through is never a two-lane jump between two walls.
		local options = {}
		for lane = 1, lanes do
			local ok = state.lastFree == nil
			if not ok then
				for _, open in state.lastFree do
					if math.abs(open - lane) <= 1 then
						ok = true
						break
					end
				end
			end
			if ok then
				table.insert(options, lane)
			end
		end
		local open = options[roll(state, #options) + 1]
		for lane = 1, lanes do
			blocked[lane] = lane ~= open
		end
		free = { open }
	else
		local shut = roll(state, lanes) + 1
		for lane = 1, lanes do
			blocked[lane] = lane == shut
			if lane ~= shut then
				table.insert(free, lane)
			end
		end
	end
	local kinds = table.create(lanes, 0)
	for lane = 1, lanes do
		kinds[lane] = roll(state, 4) -- which car is drawn (visual only)
	end
	local bolt = 0
	if roll(state, 1000) < DASH.BoltChance and #free > 0 then
		bolt = free[roll(state, #free) + 1]
	end
	state.lastFree = free
	state.rowId += 1
	table.insert(state.rows, {
		id = state.rowId,
		y = -DASH.CarLength,
		blocked = blocked,
		kinds = kinds,
		bolt = bolt, -- the lane with a 🔩 in it, or 0
		got = false,
		passed = false,
	})
end

local function dashNew(): State
	return {
		game = "Dash",
		tick = 0,
		score = 0,
		over = false,
		crashed = false,
		lane = (DASH.Lanes + 1) // 2,
		speed = DASH.StartSpeed,
		travelled = 0, -- units since the last row spawned
		rows = {},
		rowId = 0,
		lastFree = nil,
		passedRows = 0,
		bolts = 0,
	}
end

local function dashStep(state: State, action: number)
	if action == 1 and state.lane > 1 then
		state.lane -= 1
	elseif action == 2 and state.lane < DASH.Lanes then
		state.lane += 1
	end
	state.speed = dashSpeed(state.tick)
	local speed = state.speed
	for _, row in state.rows do
		row.y += speed
	end
	state.travelled += speed
	if state.travelled >= DASH.RowGap then
		state.travelled -= DASH.RowGap
		dashSpawn(state)
	end
	local front = DASH.PlayerFront
	local back = front + DASH.CarLength
	local keep = {}
	for _, row in state.rows do
		local top, bottom = row.y, row.y + DASH.CarLength
		if bottom > front and top < back then
			if row.blocked[state.lane] then
				state.crashed = true
				state.over = true
			elseif row.bolt == state.lane and not row.got then
				row.got = true
				state.bolts += 1
				state.score += DASH.BoltPoints
			end
		end
		if not row.passed and top >= back then
			row.passed = true
			state.passedRows += 1
			state.score += 1
		end
		if top < DASH.Field then
			table.insert(keep, row)
		end
	end
	state.rows = keep
	state.tick += 1
	if state.tick >= DASH.MaxTicks then
		state.over = true
	end
end

--------------------------------------------------------------------------------------------------
-- 🏗️ Car Stacker ("Stack"): a car slides back and forth over the stack; tap to drop it. Whatever
-- hangs over the car below is chopped off, so the next car is that much shorter; miss it
-- completely and the run is over. A drop within Perfect units lands square (no chop), and a run
-- of GrowAfter perfects widens the car back out by Grow. It speeds up a little every level.
-- x runs left to right, 0 to STACK.Width.
--------------------------------------------------------------------------------------------------

local function stackNextCar(state: State)
	local w = state.width
	local room = math.max(0, STACK.Width - w)
	state.speed = math.min(STACK.MaxSpeed, STACK.StartSpeed + state.level * STACK.SpeedPerLevel)
	-- Alternate sides, starting somewhere in the outer third of that side (the luck only moves the
	-- start; the speed and the drop are all timing).
	local inset = roll(state, room // 3 + 1)
	if state.level % 2 == 0 then
		state.x, state.dir = inset, 1
	else
		state.x, state.dir = room - inset, -1
	end
	state.color = roll(state, 6) -- visual only
end

local function stackNew(): State
	local state: State = {
		game = "Stack",
		tick = 0,
		score = 0,
		over = false,
		crashed = false,
		level = 0, -- cars stacked
		perfects = 0,
		combo = 0, -- perfects in a row
		width = STACK.BaseWidth,
		x = 0,
		dir = 1,
		speed = STACK.StartSpeed,
		color = 0,
		placed = { { x = (STACK.Width - STACK.BaseWidth) // 2, w = STACK.BaseWidth, color = -1 } }, -- the truck bed
		chopped = nil, -- { x, w } the bit cut off the last drop (the phone animates it falling)
	}
	return state
end

local function stackDrop(state: State)
	local below = state.placed[#state.placed]
	local x, w = state.x, state.width
	local px, pw = below.x, below.w
	if math.abs(x - px) <= STACK.Perfect then
		state.combo += 1
		state.perfects += 1
		state.score += 1 + STACK.PerfectPoints
		local nx, nw = px, pw
		if state.combo >= STACK.GrowAfter then
			nw = math.min(STACK.BaseWidth, pw + STACK.Grow)
			nx = math.clamp(px - (nw - pw) // 2, 0, STACK.Width - nw)
		end
		state.chopped = nil
		table.insert(state.placed, { x = nx, w = nw, color = state.color })
		state.width = nw
	else
		local left = math.max(x, px)
		local right = math.min(x + w, px + pw)
		if right - left <= 0 then
			state.chopped = { x = x, w = w }
			state.crashed = true
			state.over = true
			return
		end
		state.combo = 0
		state.score += 1
		state.chopped = if x < px then { x = x, w = left - x } else { x = right, w = x + w - right }
		table.insert(state.placed, { x = left, w = right - left, color = state.color })
		state.width = right - left
	end
	state.level += 1
	stackNextCar(state)
end

local function stackStep(state: State, action: number)
	if action == 1 then
		stackDrop(state)
	end
	if not state.over then
		-- Slide, bouncing off both edges (reflected, so it stays whole units).
		local room = math.max(0, STACK.Width - state.width)
		local x = state.x + state.dir * state.speed
		if x < 0 then
			x, state.dir = -x, 1
		elseif x > room then
			x, state.dir = 2 * room - x, -1
		end
		state.x = math.clamp(x, 0, room)
	end
	state.tick += 1
	if state.tick >= STACK.MaxTicks then
		state.over = true
	end
end

--------------------------------------------------------------------------------------------------
-- API
--------------------------------------------------------------------------------------------------

type Game = { new: () -> State, step: (State, number) -> (), rules: { [string]: any } }

local GAMES: { [string]: Game } = {
	Dash = { new = dashNew, step = dashStep, rules = DASH },
	Stack = { new = stackNew, step = stackStep, rules = STACK },
}

function ArcadeGames.exists(gameId: any): boolean
	return type(gameId) == "string" and GAMES[gameId] ~= nil
end

function ArcadeGames.rules(gameId: string): { [string]: any }
	return GAMES[gameId].rules
end

function ArcadeGames.new(gameId: string, seed: number): State?
	local game = GAMES[gameId]
	if not game then
		return nil
	end
	local state = game.new()
	seedState(state, seed)
	if gameId == "Stack" then
		stackNextCar(state)
	end
	return state
end

function ArcadeGames.step(state: State, action: number)
	if state.over then
		return
	end
	GAMES[state.game].step(state, action)
end

-- Is the tap list something a phone could have sent? Flat { tick, action, ... }, whole numbers,
-- strictly rising ticks below endTick, only the game's own taps, and not too many.
function ArcadeGames.checkTaps(gameId: string, taps: any, endTick: any): boolean
	local allowed = TAPS[gameId]
	local game = GAMES[gameId]
	if not allowed or not game or type(taps) ~= "table" then
		return false
	end
	if type(endTick) ~= "number" or endTick ~= endTick or endTick % 1 ~= 0 or endTick < 0 or endTick > game.rules.MaxTicks then
		return false
	end
	local n = #taps
	if n % 2 ~= 0 or n > 2 * AC.MaxInputs then
		return false
	end
	local last = -1
	for i = 1, n, 2 do
		local tick, action = taps[i], taps[i + 1]
		if type(tick) ~= "number" or type(action) ~= "number" then
			return false
		end
		if tick ~= tick or tick % 1 ~= 0 or tick <= last or tick >= endTick or not allowed[action] then
			return false
		end
		last = tick
	end
	return true
end

-- The round as the server scores it. Assumes checkTaps passed.
function ArcadeGames.replay(gameId: string, seed: number, taps: { number }, endTick: number): State?
	local state = ArcadeGames.new(gameId, seed)
	if not state then
		return nil
	end
	local step = GAMES[gameId].step
	local index = 1
	while not state.over and state.tick < endTick do
		local action = 0
		if taps[index] == state.tick then
			action = taps[index + 1]
			index += 2
		end
		step(state, action)
	end
	return state
end

-- The Bolts a score is worth in one game, before the daily cap and VIP.
function ArcadeGames.boltsFor(gameId: string, score: number): number
	local rules = GAMES[gameId] and GAMES[gameId].rules
	if not rules or type(score) ~= "number" or score ~= score or score <= 0 then
		return 0
	end
	return math.clamp(math.floor(score * AC.Games[gameId].BoltsPerPoint), 0, rules.MaxBolts)
end

return ArcadeGames
