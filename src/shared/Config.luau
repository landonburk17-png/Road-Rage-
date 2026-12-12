--!strict
--[[
	Config: every tunable number in one place.
	Rebalance here, not inside service logic.
	Units: distances in studs, speeds in studs/second, times in seconds.
]]

local Config = {}

Config.Debug = false -- prints traffic counts and purchase diagnostics to the Output window
Config.DebugSeamChecks = false -- loop roads: once a second, warn about a car whose lane distance or leader went wrong at the seam

-- Playtest monitor (server PlaytestService). Every SnapshotSeconds it writes one line to the server
-- log (F9 > Server in a live game): players, physics rate and frame time, memory, network, NPC
-- traffic against its budget, DataStore budget, errors. It warns when a number crosses Warn, or when
-- a player's cash, Bolts or cars grow faster than Economy allows in WindowSeconds (a possible exploit
-- to look at; nothing is done to the player). Testers type /bug <what happened> in chat to report a
-- bug with where they were. The record is saved to StoreName every SaveEvery snapshots and when the
-- server closes, so it survives the server. Read it from Studio's command bar (API Services on):
--   require(game.ServerScriptService.RoadRageServer.Services.PlaytestService).report()
-- It also notes, per player, how soon they reached the road, honked, had another driver beside them,
-- sent a quick chat and got matched, and how long they played (in report(key)); returners() lists
-- who played on more than one day.
-- Nothing in it changes the game. Enabled = false before launch.
Config.Playtest = {
	Enabled = true,
	SnapshotSeconds = 30,
	SaveEvery = 10, -- snapshots between saves (5 minutes)
	SaveInStudio = false, -- Studio test servers aren't saved (they'd bury the real ones in the index)
	StoreName = "RoadRage_Playtest_v1",
	KeepSnapshots = 240, -- per server: 2 hours at 30 s (the oldest go first)
	KeepServers = 30, -- servers listed in the index that report() reads
	KeepErrors = 40, -- different error messages kept per server, with a count each
	Warn = {
		PhysicsFps = 45, -- server physics rate under this
		HeartbeatMs = 25, -- server frame time over this
		MemoryMb = 3000,
		SendKbps = 20000, -- everything the server sends, all clients together
		DataStoreBudget = 20, -- requests left in a DataStore budget (GetAsync, UpdateAsync, SetAsync)
		Cooldown = 60, -- seconds before the same warning is repeated
	},
	Economy = {
		WindowSeconds = 600,
		Cash = 5000, -- 💵 gained in the window (a big market sale is legal: look before acting)
		Bolts = 15000, -- 🔩 gained in the window
		Copies = 12, -- car copies gained in the window
	},
	Bug = {
		Cooldown = 20, -- seconds between one player's reports
		MaxPerPlayer = 15, -- reports one player can file per server
		MaxLength = 300, -- characters kept
		MaxPerServer = 150,
	},
}

Config.Map = {
	RootFolderName = "RoadRage", -- Workspace.RoadRage
	RoadsFolderName = "Roads", -- Workspace.RoadRage.Roads.<RoadName>.Lane1..LaneN.<waypoint parts 1..N>
	MainRoadName = "", -- the jam road (joining, matches, standstills). "" = the road with Main = true, else the first one
	DefaultSpeedLimit = 60, -- used when a lane/road has no SpeedLimit attribute
	LaneWidth = 14, -- distance between lane centres; a car within 0.75x this of a lane is "in" it
	-- Where roads join (road attribute Next, or a street ending at another street), NPCs turn along a
	-- curve this many studs from the corner, and merge over at most MergeLength studs.
	TurnRadius = 10,
	MergeLength = 80,
	LoopSnap = 1, -- Loop = true roads: a last waypoint within this many studs of the first is the same point (else the lane is closed with one more segment)
}

Config.Demo = {
	-- Builds a road (DemoMapBuilder) if Workspace.RoadRage.Roads doesn't exist yet.
	BuildIfMissing = true,
	-- Which map from shared/RoadLayout.Maps:
	--   "City"     (default) the long road wraps around a small downtown on all four sides, with 2 exits
	--              and 2 on-ramps, flies back over its own start, crosses a river bridge, then comes
	--              back round through a tunnel and over a second bridge onto its own start. A closed
	--              loop of about 7,320 studs: the jam never ends. See Config.City.
	--   "CityRing" the City loop with every city street four lanes across (two each way) and Uptown's
	--              grid inside the Uptown Loop, a second four-lane ring round it (a jam road like the
	--              loop: same traffic, wall and matching) with downtown-style ramps into and out of
	--              its streets and three connectors to the loop (Landon 2026-12-10: keep the ring
	--              "but you should also be able to go through the city"). Studio's default
	--              (StudioLayout below); "City" is unchanged and is what live servers build.
	--   "CityDeadEnd" the City map before the loop: the road ends through the tunnel (about 6,350
	--              studs). The way back if the loop misbehaves.
	--   "Winding"  curves, a river bridge, a loop that crosses over itself, a tunnel (about 5,900 studs)
	--   "Straight" the original 3,000-stud highway
	Layout = "City", -- live (published) servers
	-- The map Roblox Studio builds instead (Play, Start Server, the editor preview), so testing in
	-- Studio and Rojo syncs of main don't change what the live game runs. Landon 2026-12-10: "make
	-- that the default in my studio" (CityRing). Set it to "City" to make Studio match the live game.
	StudioLayout = "CityRing",
	Origin = Vector3.new(2500, 1, 0), -- where the map sits (Winding and Straight start here; for City it's
	-- layout (0, 0): downtown's south-west corner is 600 studs toward -Z). Move it if it overlaps your map.
	Heading = 0, -- degrees, turns the whole map; 0 = Winding and Straight start toward -Z. The City map
	-- spreads about 1,250 studs toward -X, 600 toward +X, 1,200 toward -Z and 1,050 toward +Z from Origin.
	Lanes = 4,
	Step = 12, -- studs between centreline samples (smaller = smoother curves, more parts)
	Shoulder = 8, -- studs of shoulder on each side of the lanes
	WallHeight = 14, -- invisible side walls. Must stay under the gap to a road passing overhead
	TunnelHeight = 22, -- tunnel ceiling above the road
	PillarSpacing = 48, -- studs between pillar pairs under raised road
	BuildGround = true, -- a grass ground and the river under the demo road
	MinRoadGap = 25, -- the builder warns when two stretches of road are closer than this in height where they cross
}

-- Studio builds Demo.StudioLayout; live servers build Demo.Layout. Every reader of Layout gets the
-- right one from here.
if game:GetService("RunService"):IsStudio() then
	Config.Demo.Layout = Config.Demo.StudioLayout
end

Config.City = {
	-- Downtown (the City map; CityService + TrafficService). The long road is still the jam; downtown
	-- is a small grid inside its loop, close enough that the highway always looks onto it.
	-- The cities are part of the normal traffic loop (Landon 2026-12-05, "Open the city exits"): every
	-- exit is open, so anyone can turn off into downtown or Uptown and come back onto the loop by an
	-- on-ramp, and the city streets carry jam-level traffic (StreetSpacing, the district budgets).
	-- true puts the old boom gates back: an exit opens only when CityService.openExit() is called,
	-- and the patrol puts anyone who gets into a city some other way back in the jam.
	ExitsGated = false,
	GateOpenSeconds = 45, -- an opened gate stays up at least this long, then closes once nobody is under it
	GateMaxHoldSeconds = 15, -- ...or this much later regardless, so parking under the arm can't hold it open
	ReturnMemorySeconds = 120, -- a player found downtown without a pass goes back to their last jam spot from this long ago at most (else the nearest)
	-- On a ramp lane beside the jam without a pass (an exit before its shut gate, an on-ramp's last
	-- stretch, or the shoulder past it) you may roll along with the jam, not drive past it: this many
	-- studs ahead of how far the jam beside you moved since you left it, and you go back level with it.
	SideLaneSlack = 25,
	-- Back in the jam, that allowance holds them until they're within this many studs of it, so a run of
	-- swerves between the ramp lane and the jam is measured against one allowance and gains nothing.
	SideLaneRelease = 4,

	-- Traffic lights: the NS and EW streets take turns.
	GreenSeconds = 16,
	AmberSeconds = 3, -- NPCs that can stop comfortably stop; the ones already too close carry on through
	AllRedSeconds = 1.5,

	-- NPC traffic on streets and ramps (the highway keeps Config.Jam's numbers).
	MaxCars = 90, -- downtown's own budget, on top of the jam's MaxCars, so the jam is never thinned out for it
	-- A district is active while a driver is within this many studs of one of its roads, and the loop
	-- keeps its traffic round a ramp's junction at least this far out (CityFlow; ramps fill to
	-- RampRadius, streets to StreetRadius).
	TrafficRadius = 400,
	-- City streets only fill this close to a driver, so the blocks round you get the whole budget and
	-- are a jam (the buildings hide the edge).
	StreetRadius = 260,
	DespawnMargin = 120, -- studs past that stretch before a city car is taken away (out of sight)
	-- Ramps fill further out than streets (one lane each, and nothing hides their far end), so the
	-- queue up a way into a city reaches round its bends.
	RampRadius = 550,
	-- A city car this close to any driver is never taken away for leaving its window, so nobody
	-- watches cars vanish at one spot up a ramp (CityFlow.keep). Only on spare budget: a full district
	-- takes these cars back, farthest first, for the stretches round drivers and for cars turning off
	-- the loop. 0 = off.
	KeepRadius = 700,
	-- NPCs on the loop round a ramp's junction near a driver, on top of the jam's Jam.MaxCars, so cars
	-- streaming into an exit or off an on-ramp never thin out the jam round the players in it.
	JunctionCars = 60, -- (40 until 2026-12-10, when a merge's stretch grew by JunctionUpstream)
	JunctionReach = 260, -- studs of loop kept full before an exit and after an on-ramp's merge
	-- One flowing jam at the joins (Landon 2026-12-10: city traffic "better connected to the loop").
	-- In Studio a driver beside a join watched the loop next to it pop ~28 cars in and ~14 out every
	-- 20 s, because that stretch wasn't their own window (CityFlow header point 6). These three stop it.
	JunctionUpstream = 250, -- studs of loop kept before an on-ramp's merge; it refills from that end, out of sight
	-- (Both only on a highway that meets a city: other maps keep Traffic.DespawnMargin and their spawning.)
	LoopKeepRadius = 450, -- a loop car out of every window stays while a driver is this close (spare jam budget only). 0 = off
	HiddenSpawnRadius = 220, -- no loop or ramp car appears this close to a driver, except in the jam round drivers on that road. 0 = off
	-- The cities crawl with the loop's stop-and-go wave (Config.Jam CrawlMin..CrawlMax), so the way
	-- in and the streets are a jam too (Landon 2026-12-05). false: city traffic drives at the limit.
	JamTraffic = true,
	-- Odds that an NPC in the jam lane beside an open exit takes it (rolled once per exit), so traffic
	-- visibly turns off the loop into the cities. 0 = no NPC ever leaves the loop.
	ExitChance = 0.45,
	-- Studs past a shut exit gate before NPCs may spawn on that exit. A car starts centred there, so
	-- this must be more than half the longest NPC car (the 36-stud bus: 18) plus the gate Block's
	-- half thickness; TrafficService raises it by itself if a longer car (or template) exists.
	GateSpawnMargin = 25,
	HighwayViewRadius = 180, -- a driver downtown or on a ramp this close to the highway keeps the jam beside them
	-- Average studs between NPC cars. Jam-level since the cities joined the loop: Config.Jam's
	-- SpacingAverage is 26 (a car length and a few studs); a little looser here so the crossings
	-- still clear on a green.
	StreetSpacing = 30, -- on a street
	-- Streets with more than one lane each way (Maps.CityRing) drive like the loop (Landon 2026-12-10:
	-- the city drove "WAY different" from the loop, "I need it to be just like being stuck in the main
	-- loop"): the loop's window along your street (Jam.AheadWindow / BehindWindow, on across the
	-- crossings it runs straight into, and the oncoming side), the wall holds you right up to the stop
	-- line, the loop's spacing, and most cars go straight on (CityFlow header point 7). false: wide
	-- streets fill and box like the old two-lane ones.
	WideStreetJam = true,
	WideStreetRadius = 150, -- (instead of StreetRadius) the cross streets round you; your own street gets the window above
	WideStreetSpacing = 26, -- the loop's (Jam.SpacingAverage)
	WideStreetTurnOdds = { Right = 2, Straight = 6, Left = 1 },
	-- A district whose streets have more than one lane each way gets this many times its MaxCars: the
	-- wider streets hold twice the cars, and on the old budget they looked half empty (Studio
	-- 2026-12-10). 1 = the same budget.
	WideStreetBudget = 1.8,
	RampSpacing = 28, -- the ways in and out: bumper to bumper
	TurnSpeed = 14, -- NPCs slow to this round a corner
	TurnOdds = { Right = 5, Straight = 3, Left = 2 }, -- where NPCs go at each crossing (relative odds; no left turn across oncoming traffic)
	MergeWaitSeconds = 4, -- an NPC waiting to merge takes any gap without margin after this long

	-- Buildings.
	BuildingSeed = 2026, -- same seed = same skyline every time
	BuildingHeight = { 30, 150 }, -- studs, min and max
	SidewalkWidth = 8,
	-- Streets are closed like the loop (DemoMapBuilder.streetRails): railings along both kerbs and a
	-- median, solid to players only, open just where roads meet. false: open kerbs as before.
	StreetRails = true,
	RailPostSpacing = 10, -- studs between railing posts
	MedianGap = 8, -- studs the median stops short of a crossing street's asphalt (room to turn)
	RampShoulder = 4, -- studs of shoulder on each side of a ramp lane

	-- Surface car parks in the city blocks (DemoMapBuilder, downtown and Uptown): one quadrant of
	-- each block, beside one of its towers, becomes a marked car park with cars in it, entered from
	-- the street in front. Scenery only: never a road, and nothing in it is solid but the pad.
	-- Its own Random (BuildingSeed + SeedOffset), so the skyline's towers stay as they were.
	CarParks = {
		Enabled = true,
		PerBlock = 1, -- car parks per block, where a tower without a billboard has a tower beside it
		SeedOffset = 17,
		Fill = { 0.75, 0.9 }, -- share of stalls with a parked car (min, max)
		EntranceWidth = 18, -- studs: the gap in the front kerb, facing the street
	},

	-- Parking garages (WorldPlan specials, built by WorldVenues; ParkadeService feeds NPC cars out of
	-- their doors). Cars only ever come out onto a downtown street lane, never the highway, a ramp or
	-- a gated road, and they drain to the on-ramps like the rest of downtown.
	Garages = {
		Enabled = true, -- false: garages are scenery only and downtown spawns as before
		Interval = { 8, 16 }, -- seconds between cars from one door
		Reserve = 6, -- downtown slots the random top-up leaves for garages
		ExtraCars = 4, -- allowance over City.MaxCars; loadRoads adds it to hardCap
		HighwaySlack = 4, -- no garage car while the highway is this far over Jam.MaxCars
		RecycleOnMerge = true, -- an on-ramp merge at the highway cap retires a far highway car first
		DoorDepth = 24, -- studs inside the OUT door where a car starts (nothing may stand in that bay)
		LaneReach = 40, -- a door further than this from a street lane feeds nothing
		LandingMargin = 6, -- free studs beyond the car at each end of where it joins the lane
		QueueClear = 40, -- no car leaves into a queue this close to its landing
		PlayerClear = 45, -- ...or with a player this close to the door
		ArmSeconds = 4, -- how long the boom arm stays up (ParkadeController)
	},

	-- The cities the ramps and streets belong to (RoadLayout's `district`, the road attribute
	-- District; a road or block without one is "Downtown"). Each district has its own NPC budget (on
	-- top of the jam's; its roads only get traffic while a driver is near one of THEM), its EXIT sign
	-- text and its skyline. Downtown's MaxCars / BuildingHeight are set to City.MaxCars /
	-- City.BuildingHeight just below this table, so code and maps that read those keep working.
	Districts = {
		Downtown = { Sign = "DOWNTOWN", MaxCars = 90, BuildingHeight = { 30, 150 } },
		-- The second city north of the westbound straight (Maps.City only): lower, a little quieter.
		Uptown = { Sign = "UPTOWN", MaxCars = 90, BuildingHeight = { 24, 90 } },
	} :: { [string]: { Sign: string, MaxCars: number, BuildingHeight: { number } } },
}

-- Downtown's district numbers are City.MaxCars and City.BuildingHeight themselves (one place to
-- change them; the literal values above are only placeholders so the table has its full shape).
Config.City.Districts.Downtown.MaxCars = Config.City.MaxCars
Config.City.Districts.Downtown.BuildingHeight = Config.City.BuildingHeight

Config.World = {
	-- The living world around the jam (WorldService + WorldBuilder on the server, WorldController and
	-- AmbientController on each player's device). Content (zones, props, billboard jokes) lives in
	-- shared/WorldCatalog. Every piece has its own switch so a slow device or a hand-built map can
	-- turn parts of it off.
	Enabled = true,

	-- Day and night. One "day" runs through these phases in order, then repeats. ClockTime goes from
	-- `from` to `to` (hours; past 24 wraps round to the next morning) over `minutes` real minutes.
	-- Everyone in the server shares one clock. Emoji must be Emoji 12.0 or older.
	DayNight = true,
	DayCycle = {
		{ name = "MORNING RUSH", emoji = "🌅", from = 5.6, to = 9.5, minutes = 5 },
		{ name = "MIDDAY", emoji = "☀️", from = 9.5, to = 16, minutes = 4 },
		{ name = "EVENING RUSH", emoji = "🌇", from = 16, to = 19.6, minutes = 5 },
		{ name = "NIGHT JAM", emoji = "🌙", from = 19.6, to = 29.6, minutes = 6 },
	},
	StartPhase = 1, -- a new server starts at the beginning of this phase
	PhaseBanner = true, -- a short banner at the top of the screen when the phase changes
	LightsOn = 18.4, -- clock hour the streetlights, windows and car lights come on...
	LightsOff = 6.3, -- ...and go off again
	NightAmbient = Color3.fromRGB(70, 78, 110), -- so night stays readable on phones (OutdoorAmbient)
	DayAmbient = Color3.fromRGB(135, 135, 140),

	-- Weather, picked by the server and shared by everyone. Each spell lasts a random number of
	-- minutes in `SpellMinutes`; the odds are relative.
	Weather = true,
	SpellMinutes = { 3, 7 },
	WeatherOdds = { Clear = 6, Cloudy = 3, Rain = 2, Storm = 1, Fog = 1 },
	WeatherFadeSeconds = 20,
	RainRate = 830, -- rain particles a second on computers (phones and low graphics get a share of it)
	RainTexture = "rbxasset://textures/particles/smoke_main.dds", -- swap for your own streak image for nicer rain
	LightningEvery = { 9, 22 }, -- seconds between flashes in a storm
	-- How each weather looks. cover/density: Clouds; haze/atmosphere: Atmosphere Haze and Density;
	-- brightness: share of the place's own Lighting.Brightness; rain: share of RainRate.
	WeatherLooks = {
		Clear = { cover = 0.45, density = 0.55, haze = 1, atmosphere = 0.28, brightness = 1, rain = 0, cloud = Color3.fromRGB(255, 255, 255) },
		Cloudy = { cover = 0.82, density = 0.75, haze = 1.6, atmosphere = 0.33, brightness = 0.8, rain = 0, cloud = Color3.fromRGB(215, 215, 220) },
		Rain = { cover = 0.93, density = 0.85, haze = 2.4, atmosphere = 0.4, brightness = 0.6, rain = 1, cloud = Color3.fromRGB(150, 152, 160) },
		Storm = { cover = 0.97, density = 0.95, haze = 3, atmosphere = 0.46, brightness = 0.45, rain = 1.4, cloud = Color3.fromRGB(95, 98, 108) },
		Fog = { cover = 0.7, density = 0.6, haze = 6, atmosphere = 0.62, brightness = 0.75, rain = 0, cloud = Color3.fromRGB(225, 225, 228) },
	},
	NightLights = 14, -- streetlights close to you that get a real light at night (phones get half)
	NightCarLights = 6, -- NPC cars close to you whose headlights really light the road at night

	-- Scenery along the jam (WorldBuilder). Built once when the server starts, in small batches.
	Scenery = true,
	Seed = 2027, -- same seed = same world every time
	BandNear = 26, -- studs past the road's edge where scenery starts...
	BandFar = 300, -- ...and how far out the dense roadside band goes
	Step = 13, -- studs between rows of scenery candidates along the road
	FillSpacing = 70, -- studs between candidates for the open land between roads
	FillOdds = 0.35, -- share of those that get something (land far from the road is sparser)
	MaxProps = 1000, -- hard cap on scattered props (was 1500: houses, shops and lots are planned parcels now, not scatter)
	PartBudget = 7000, -- BaseParts in the whole World folder: the scatter stops here, and the build warns above it (was 6500: the plan's busier car parks take about 500 more)
	StreetlightSpacing = 96, -- studs between highway streetlights (they alternate sides)
	BillboardSpacing = 520, -- studs between roadside billboards
	BillboardSeconds = 9, -- how long each billboard joke stays up before it flips
	Landmarks = true, -- one big landmark per zone (WorldCatalog.Zones)
	Train = true, -- a commuter rail line beside the jam, with trains on it (AmbientController)
	TrainLength = 1400, -- studs of track at most
	TrainOffset = 70, -- studs from the road's edge to the track
	ExtendRiver = true, -- runs the demo map's river all the way across the land (it stops at any road at ground level)
	TerrainHills = true, -- grassy hills and far mountains around the edge of the map (Terrain)
	HillCount = 28,
	MountainCount = 9,
	KeepClear = 60, -- terrain and landmarks never go within this many studs of a part that isn't ours (RageCity, the lobby...)

	-- The planned town (shared/WorldPlan: streets, frontages and specials; WorldParcels lays them out,
	-- WorldBuildings / WorldVenues build each parcel from WorldKit parts). Scenery only: none of these
	-- streets is a RoadNetwork road, so nothing drives on them and no player can reach them.
	-- Heights are studs above the ground top; every other length is studs on the ground.
	Plan = {
		Enabled = true, -- false: scatter only (trees where houses and shops used to be)
		Seed = 4051, -- its own generator, so changing the plan never reshuffles the scatter
		MaxParts = 3500, -- streets and parcels together; past it the fill drops lot cars, yard trees, driveway cars, then houses (was 3000: +500 for the busier car parks, so they don't push the plan into dropping houses)
		LeanAt = { 0.9, 0.94, 0.97, 1 }, -- shares of MaxParts where each of those four is dropped (streets and one-off places never are)
		LocalWidth = 24, -- asphalt width by street class (WorldPlan.Classes)
		CollectorWidth = 28,
		RuralWidth = 22,
		SidewalkWidth = 5,
		CollectorSidewalk = 6,
		StreetTop = 0.3, -- asphalt top
		SidewalkTop = 0.55,
		BulbRadius = 20, -- the asphalt circle at a dead end (its kerb ring is 5 wider)
		Verge = 33, -- least studs from an at-grade jam barrier to street asphalt running beside it
		PerpClear = 60, -- no street end or bulb edge closer than this to an at-grade jam barrier
		RiverClear = 18, -- street centrelines keep this far from the river channel
		UnderpassClear = 14, -- headroom a street needs under a raised deck...
		UnderpassSlide = 24, -- ...and how far along the highway it may slide to find a gap between pillars
		HouseLot = 44, -- lot width along the street
		HouseDepth = 56,
		HouseSetback = 16, -- facade behind the lot line
		Vacancy = 0.1, -- share of house lots left empty (a tree or a pocket park)
		CommercialDepth = 100,
		LotGap = 8, -- between commercial lots (houses share fences, so none)
		StallWidth = 10, -- parking stalls (paint only)
		StallDepth = 18,
		AisleWidth = 20,
		-- Parked cars. Landon (2026-12-04): every car park should look busy, so the fill is high and
		-- the budget is sized for every lot's stalls (about 300 cars as planned, 2 parts each). The
		-- plan builds its one-off places first and houses last, so one big lot could eat the shared
		-- budget: LotCarCap stops that, and DrivewayReserve keeps the end of it for driveways.
		CarFill = { 0.7, 0.9 }, -- share of a lot's stalls with a parked car (min, max)
		MaxParkedCars = 440, -- across the whole plan (2 parts each: 880 parts at most)
		LotCarCap = 36, -- most cars any one car park (or the drive-in) may take from that budget
		DrivewayReserve = 50, -- the last this-many of MaxParkedCars only go to house driveways
		StreetLampEvery = 3, -- house lots per street lamp
		EdgeShops = 6, -- storefronts on downtown's outer edge, in total
		WindowGlow = 0.7, -- share of windows lit at night; lower it to 0.5 if the dusk switch hitches on a phone
		PaintPixelsPerStud = 6, -- stall lines and arrows are one SurfaceGui per pad, not parts
		PaintDistance = 450, -- studs: paint isn't drawn from further away
		PaintAsParts = false, -- true: thin parts instead (costs parts; for a device that draws the paint badly)
		SignDistance = 380, -- studs: shop, pylon and street signs aren't drawn from further away
		-- Gated joins (WorldParcels "Gated joins"). Landon (2026-12-04): every road should look like
		-- it connects to the main loop. A street end that points at an at-grade stretch of the jam
		-- gets a short scenery stub up to just outside the jam's barrier, closed by a boom gate. The
		-- barrier is never opened (the build checks it is whole in front of every stub), so a stub
		-- only looks like a slip road. The one exception to Verge / PerpClear, and only for the stub.
		Joins = {
			Enabled = true,
			Reach = 140, -- longest stub, from the bulb's centre (or the street's end) to its tip
			GradeRadius = 50, -- no deck, bridge or tunnel sample of the jam within this of where a stub ends
			BulbCone = 95, -- degrees: a bulb is round, so a stub may leave it almost sideways...
			EndCone = 20, -- ...but a barricade or open end only carries on roughly straight
			Skew = 30, -- degrees: a stub meets the jam within this of square
			Width = 22, -- stub asphalt at most this wide (narrower than the street: an access road)
			EndGap = 1, -- studs between the stub's tip and the barrier's outer face: it never touches the barrier
			GateBack = 3, -- the gate's arm stands this far back from the tip
			MinStub = 10, -- studs of stub that must show past a bulb's kerb ring, or it isn't worth a gate
		},
	},

	-- Graphics (WorldController, each device). Post effects are added to Lighting only when the place
	-- doesn't already have one of that kind, so a hand-tuned place keeps its own.
	PostEffects = true, -- bloom, colour grading and sun rays, graded by the time of day
	DepthOfField = true, -- a soft blur far away (computers only; it hides the low-detail horizon)
	Shadows = true, -- Lighting.GlobalShadows (off on phones with low graphics)
	EnvironmentLighting = true, -- EnvironmentDiffuseScale / SpecularScale: shinier cars and glass
	WetRoads = true, -- roads darken and shine while it rains
	WetReflectance = 0.16, -- how mirror-like wet asphalt is (0.28 looked like water in Studio)
	-- true turns wet asphalt into SmoothPlastic so the sky shows in it. Off since the 2026-12-05 smoke
	-- test: in a storm the jam looked like a blue lake. Asphalt with WetReflectance still gets a wet sheen.
	WetSmooth = false,
	Exhaust = true, -- puffs from the NPC cars close to you
	ExhaustCars = 10, -- how many cars close to you puff (phones get half)
	TerrainGround = true, -- Terrain grass under the whole map and a Terrain water river, instead of flat parts
	-- Colour grading through the day: hour, tint, saturation, contrast, bloom intensity, sun rays.
	-- Values between keys are blended; the list must be in hour order and cover 0..24.
	Grades = {
		{ hour = 0, tint = Color3.fromRGB(185, 200, 255), saturation = -0.05, contrast = 0.12, bloom = 1.1, rays = 0 },
		{ hour = 5.2, tint = Color3.fromRGB(200, 205, 255), saturation = 0, contrast = 0.1, bloom = 1, rays = 0 },
		{ hour = 6.6, tint = Color3.fromRGB(255, 214, 190), saturation = 0.12, contrast = 0.08, bloom = 0.8, rays = 0.12 },
		{ hour = 9, tint = Color3.fromRGB(255, 246, 235), saturation = 0.14, contrast = 0.07, bloom = 0.5, rays = 0.05 },
		{ hour = 13, tint = Color3.fromRGB(255, 255, 255), saturation = 0.12, contrast = 0.06, bloom = 0.45, rays = 0.04 },
		{ hour = 17, tint = Color3.fromRGB(255, 226, 190), saturation = 0.18, contrast = 0.08, bloom = 0.7, rays = 0.12 },
		{ hour = 19, tint = Color3.fromRGB(240, 196, 220), saturation = 0.1, contrast = 0.1, bloom = 0.9, rays = 0.06 },
		{ hour = 20.6, tint = Color3.fromRGB(185, 200, 255), saturation = -0.05, contrast = 0.12, bloom = 1.1, rays = 0 },
		{ hour = 24, tint = Color3.fromRGB(185, 200, 255), saturation = -0.05, contrast = 0.12, bloom = 1.1, rays = 0 },
	},

	-- Ambient life, run on each player's device near them only (AmbientController). Counts are for
	-- computers; phones and low graphics settings get about half.
	Ambient = true,
	PlaneEvery = { 35, 80 }, -- seconds between planes overhead
	Helicopter = true, -- a news helicopter that circles over the jam near you (spotlight at night)
	BirdFlocks = 3,
	TrainEvery = { 30, 60 }, -- seconds between trains
	TrainSpeed = 95,
	Boats = 4,
	Pedestrians = 18, -- people walking on downtown sidewalks while you're close
	AnimateRadius = 1400, -- studs: windmills, the Ferris wheel and signs only move while this close
	-- Lot life (LotLifeController, each device): now and then a parked car backs out of its stall
	-- and drives off a car park near you, and later another pulls in. Local copies only: nothing
	-- goes over the network and nothing leaves the car park (cars fade out at its entrance). Car
	-- parks are the pads tagged RoadRageLot (WorldBuildings.lotKit, DemoMapBuilder's city car parks).
	LotLife = {
		Enabled = true,
		Radius = 700, -- studs from the camera: only car parks this close come alive (at most AnimateRadius)
		Every = { 7, 18 }, -- seconds between one car park's comings and goings
		MaxMoving = 4, -- cars driving at once, over every car park (phones get half)
		MaxExtra = 16, -- cars parked locally in stalls the server left empty, over every car park
		LeaveOdds = 0.55, -- share of moves that are a car leaving (the rest are a car arriving)
		Speed = 9, -- studs a second, driving forward
		ReverseSpeed = 3.5, -- studs a second, backing out of a stall
		CheckSeconds = 1, -- how often the near car parks are looked for (not every frame)
	},

	-- Side-street traffic (StreetTrafficController, each device): local cars drive both ways on the
	-- plan's scenery streets near you (the SideStreets attribute, written once by WorldParcels), turn
	-- round at bulbs and dead ends, and stop at the gated joins before turning back. Landon
	-- (2026-12-04): every road should have cars. Nothing goes over the network, the cars are
	-- anchored and touch nothing, and none of it is a RoadNetwork road or a way off the jam.
	StreetTraffic = {
		Enabled = true,
		Radius = 650, -- studs from the camera: streets this close get cars; cars fade out toward it
		FadeBand = 120, -- cars fade over the last this-many studs inside Radius
		PerHundred = 0.8, -- cars per 100 studs of lane (both directions counted)
		MaxPerStreet = 8, -- most cars on one street piece
		MaxCars = 24, -- over every street near you (phones and low graphics get half)
		Speed = { 16, 24 }, -- studs a second, each car's cruise (residential: slower than the jam's free flow)
		TurnSpeed = 6, -- studs a second round a bulb or a U-turn
		Accel = 6, -- studs/s²
		Brake = 14, -- studs/s², for slowing to a turn, a gate or the car ahead
		Gap = 6, -- studs kept between bumpers when stopped
		GatePause = { 1.5, 4 }, -- seconds a car waits at a closed gate before it turns back
		Lights = true, -- head and tail lights (two small parts per car) that glow at night
		CheckSeconds = 1, -- how often the near streets are looked for (not every frame)
	},

	-- Roadside events (content in WorldCatalog.Events): RoadsideEventService picks one now and then
	-- beside a random player in the jam, and every device near it shows the same thing at the same
	-- moment (RoadsideEventController). Scenery only: nothing in them collides or changes traffic.
	-- Test in Play: set the attribute EventNow (an event name, e.g. "UFO") on
	-- ReplicatedStorage.RoadRageWorld on the server. It starts next to a player, ignoring the clock.
	Events = true,
	EventSlots = 2, -- events that can run at once (each near different players)
	EventFirstDelay = 45, -- seconds after the server starts before the first one
	EventEvery = { 50, 120 }, -- seconds between events, per slot
	EventAhead = { 50, 170 }, -- studs ahead of the chosen player along the jam
	EventReach = 420, -- studs of road on each side of an event's centre that it may use
	EventApart = 880, -- studs of jam between two events running at once (at least 2 x EventReach + 40, so their stretches never share road)
	EventHintRadius = 480, -- players this close get a note saying where to look

	-- The Slow Chase (Landon 2026-12-11): a parody of the famous slow-speed TV chase. A white boxy SUV
	-- crawls down the shoulder at jam speed with a line of police cars behind it, a news chopper over
	-- it and fans with signs cheering beside the road. No real names, people or car brands.
	-- Enabled = false keeps it out of the random picks (EventNow "SlowChase" still runs it in Studio).
	SlowChase = {
		Enabled = true,
		Cops = 8, -- police cars in the line behind the SUV
		SuspectGap = 30, -- studs from the SUV's middle to the first police car's
		CopGap = 21, -- studs between police cars
		ChopperHeight = 70, -- studs over the road
		ChopperLead = 14, -- studs ahead of the SUV
		ChopperOut = 22, -- studs out to the SUV's side of the road
		Fans = 6, -- people with signs beside the road (only where there's ground: none on a bridge)
		FanOut = 4.5, -- studs past the road's edge
		FanSpacing = 14, -- studs between fans
		CheerRange = 70, -- studs ahead of the SUV a fan starts cheering
	},

	-- Hitting the people and animals in roadside events (StreetKnockdown, Landon 2026-12-10): the
	-- stranded driver, the cow and its farmer, the parade's band, the UFO's cow before it's beamed up.
	-- A player car driving into one throws it in a cartoon ragdoll, like the NPC cyclists, then it
	-- vanishes in a puff of smoke. Drawn on each device (events never go over the network), from the
	-- same replicated cars, so everyone near sees the same hit. Kept cartoonish (no injuries) and
	-- hitting one gives NOTHING (no score, cash, rage or challenge count), for the maturity rating.
	Knockdown = {
		Enabled = true,
		HitMargin = 0.6, -- studs added round the car's bounding box
		MinHitSpeed = 6, -- studs/s the car itself must be moving toward it; slower and it ghosts through
		CheckRange = 40, -- studs: cars farther than this from an actor aren't tested
		CarCarry = 0.6, -- share of the car's velocity it takes
		Push = 30, -- studs/s thrown away from the car...
		Up = 55, -- ...and upward (gravity is 196 studs/s², so this is a hop of about 8 studs)
		Spin = 10, -- rad/s of random tumble
		Density = 0.35, -- light, so it flies
		CollideDelay = 0.2, -- seconds before the ragdoll collides (it starts inside the car)
		DownSeconds = 2.5, -- lying in the road seeing stars...
		PoofSeconds = 0.6, -- ...then a puff of smoke and it's gone for the rest of the event
		-- What they shout (a speech bubble, one at random). Cartoon slapstick only. Emoji 12.0 or older.
		DownLines = { "💫 OOF!", "💫 WHOA!", "💫 NOT AGAIN!", "💫 MY HAT!", "💫 HEY!" },
		CowLines = { "💫 MOOOOO!", "💫 MOO?!", "💫 UDDERLY RUDE!" },
	},
}

Config.Vehicle = {
	-- Drivers sit in VehicleSeats. If your cars use a plain Seat for the driver,
	-- set this to true and give that Seat the attribute RoadRageDriverSeat = true.
	AcceptPlainSeats = false,
	-- Hide Roblox's built-in speed/throttle bar that every VehicleSeat draws at the bottom of the
	-- screen (HeadsUpDisplay). Our own HUD shows speed. Services/SeatHudService.
	HideSeatHud = true,
}

Config.CarRig = {
	-- Driving physics for Road_Rage_V2's server-simulated cars (Services/CarRig, called by the host
	-- script every Heartbeat). Accelerations are studs/s²; "gain" numbers are per second.
	RollerRadius = 0.9, -- rounded colliders at the nose and tail: seams and curbs up to about this high roll under them
	GroundProbe = 1, -- studs below the chassis floor that still count as "on the ground" (5 rays)
	MaxGroundSlope = 55, -- degrees: anything steeper isn't ground (an NPC's side, a wall)
	Accel = 2.5, -- speed error * this = acceleration along the car (the host's original gain)
	CoastBrake = 2, -- the same with no throttle: rolls to a stop
	LateralGrip = 6, -- sideways slip * this = sideways acceleration (the tyres; the chassis has no friction)
	MaxAccel = 150,
	ReverseFactor = 0.4, -- reverse top speed as a share of the car's top speed
	HoldSlope = 40, -- degrees: on ground up to this steep, gravity along the slope is cancelled (no rolling back)
	SteerRate = 1.85, -- rad/s at full lock
	FullSteerSpeed = 15, -- studs/s: steering is scaled down below this (no turning on the spot)
	-- Speed-sensitive steering (playtest 2026-12-10: a 0.7 s tap at 55 studs/s after DRIVE AWAY put
	-- the car sideways). Full lock from HighSpeedSteerFrom, easing down to HighSpeedSteerScale of it
	-- at HighSpeedSteerAt and above. Players only: Auto Drive, spins and wipeouts are unchanged.
	HighSpeedSteerFrom = 25, -- studs/s
	HighSpeedSteerAt = 55, -- studs/s
	HighSpeedSteerScale = 0.45,
	YawResponse = 10,
	MaxYawAccel = 40, -- rad/s²
	WipeoutYaw = 9, -- rad/s a car on oil spins at its fastest (CarRig.wipeout)
	GroundTilt = 25, -- on the ground the car follows the slope under its wheels; it is never held level
	GroundTiltDamping = 6,
	AirTilt = 10, -- in the air it turns back upright
	AirTiltDamping = 3,
	MaxTiltAccel = 60, -- rad/s²
	BoostSpeedScale = 0.6, -- a push of N studs/s (Rage Mode, Drive Away, Nitro) raises top speed by N * this
	SpinYaw = 8, -- rad/s during a sabotage spin
	AutopilotHold = 0.25, -- seconds an Auto Drive command stays valid without being refreshed
	UnstickSeconds = 1.2, -- off the ground and stopped this long: put back on the lane
	OnCarsSeconds = 2, -- resting only on other cars (an NPC's roof) this long: the same
	UnstickSpeed = 3, -- studs/s: "stopped"
	UnstickPocket = 20, -- studs of the lane cleared of NPCs (centre to centre) where an unstuck car lands
}

Config.Traffic = {
	SimHz = 30, -- traffic simulation steps per second
	MaxCars = 80, -- cap for ambient traffic
	MaxCarsHard = 110, -- sabotage convoys may go over MaxCars up to this
	-- One total for every NPC car in the server: the jam, the loop round the city joins and every city
	-- together (server JamBudget). Landon 2026-12-10: "only have cars where players are, if there are a
	-- lot of people you kind of stretch it thin but still put cars where they would block the players".
	-- Each budget (Config.Jam, Config.City) keeps its own cap; while they'd add up to more than this,
	-- the traffic round every driver gets the same share of what it wanted, and the traffic walls get
	-- their cars first (ambient top-ups leave room for a wall's empty slots; a slot that still finds no
	-- room takes the ambient car farthest from every driver). A quiet server never reaches it. A low
	-- server physics rate steps it down (Config.Jam MinPhysicsFps...), never under ServerMinCars.
	-- 0 = no total (each budget on its own, as before; then put Jam.MaxCarsCeiling back to 150 too).
	-- Tune both from the playtest log.
	ServerMaxCars = 250,
	ServerMinCars = 160,
	AheadWindow = 450, -- keep traffic alive this far ahead of every driver
	BehindWindow = 120, -- ...and this far behind
	AmbientWindow = 600, -- with nobody on the road, keep traffic on this stretch after the on-ramp (from the lap line on a loop)
	MinSpawnGapToPlayer = 140, -- never pop a car into existence closer than this to a player
	-- Studs past the edge of a driver's traffic window on the loop before a car is taken away. Far
	-- enough that the line where cars vanish isn't in plain view up the road.
	DespawnMargin = 150,
	SpacingAverage = 60, -- average studs between NPC cars in a lane (LOWER = heavier traffic)
	SpawnPerTick = 4,
	ManageInterval = 0.4, -- spawn/despawn pass
	TrackInterval = 0.1, -- how often player cars are projected onto lanes
	DecisionIntervalMin = 1.2, -- NPCs reconsider lane changes every 1.2-2.6 s
	DecisionIntervalMax = 2.6,
	LaneChangeDuration = 1.8,
	HardBrakeDecel = 70,
	CrashDeviation = 14, -- shove an NPC this far off its line and it "crashes" (hazards on, traffic piles up)
	CrashDuration = 6,
	FlingDespawnAfter = 2.5, -- Rage Mode launches NPC cars; they vanish after this
	HonkReactionRange = 70,
	BrakeCheckRange = 40,
	SirenRange = 220,
	PhysicsForceFactor = 6, -- AlignPosition force = car weight x this. Raise to make NPCs harder to shove.
	PhysicsTorquePerMass = 2000,
	PhysicsResponsiveness = 45,
	ShowDriverLabels = true, -- floating "Sunday Driver" style tags over the annoying NPCs
	LabelMaxDistance = 90, -- studs: tags farther than this are hidden (they piled up in the distance at 140)
	LabelStudsWide = 7, -- a tag's width in studs, so it shrinks with distance (never over 180 x 28 px)

	-- What the NPC cars look like. They wear the collection's part-built bodies (shared/TrafficBodies
	-- says which); `Enabled = false` goes back to the old plain boxes.
	Bodies = {
		Enabled = true,
		-- Size next to a player's car (1 = the same size). The jam was tuned with NPCs a little bigger
		-- than players, which also makes the wall of traffic read as a wall.
		Scale = { Compact = 1.25, Sedan = 1.25, Sports = 1.25, Truck = 1.45, Bus = 1.9 },
		TrailerLength = 22, -- studs: the semi's trailer (the whole truck comes to about 32)
		-- "Full": every part of the body (70 to 90 a car). "Road": without the trim nobody sees from
		-- the next lane (about 50). "Lite": the bare shape (about 35), for busy servers on weak phones.
		Detail = "Road",
		-- Bodies that have a real mesh model (shared/CarModels) wear it in traffic too. false: every NPC
		-- is part-built (lighter on weak phones; mesh cars are 25 to 50 mesh parts each).
		Meshes = true,
		Density = 2.4, -- of the hidden collision box, so an NPC is as heavy to shove as the old boxes were
	},
}

Config.Jam = {
	-- The social traffic jam (JamService + JamController). The jam IS the game: traffic crawls
	-- bumper to bumper, you pull up beside other players to talk (proximity voice or quick chat),
	-- and if you don't like who you're stuck next to, you DRIVE AWAY.
	-- Enabled = false brings back the old free-flowing highway (everything below is ignored).
	Enabled = true,

	-- Traffic while the jam is on (these override the matching Config.Traffic values).
	SpacingAverage = 26, -- studs between NPC cars in a lane: about one car length + a few studs
	AheadWindow = 300,
	BehindWindow = 110,
	MinSpawnGapToPlayer = 90,
	SpawnClearRadius = 26, -- a new NPC needs this much room (centre to centre; trucks are 34 long)
	MaxCars = 100,
	-- The jam's budget grows with its drivers (server JamBudget). Every player's traffic wall borrows
	-- about a dozen cars (front, rear, a column in each lane beside them), so MaxCars alone left a full
	-- server with walls round each player and no traffic between them. Budget = MaxCars plus
	-- CarsPerDriver for each driver on the jam over BaseDrivers, at most MaxCarsCeiling, and always
	-- inside the server's total (Config.Traffic.ServerMaxCars), which is what really limits a full
	-- server. While the server's physics rate stays under MinPhysicsFps that total steps down
	-- (BudgetStep cars every BudgetStepSeconds, never under Traffic.ServerMinCars) and it climbs back
	-- once the rate is over RecoverPhysicsFps. CarsPerDriver = 0: always MaxCars, as before.
	-- (A playtest log line's jam cap is this plus City.JunctionCars while a city join is near a driver.)
	CarsPerDriver = 10,
	BaseDrivers = 4,
	MaxCarsCeiling = 220, -- (150 until 2026-12-10: the server's total now holds a full server back; back to 150 if Traffic.ServerMaxCars = 0)
	MinPhysicsFps = 50,
	RecoverPhysicsFps = 57,
	BudgetStep = 10,
	BudgetStepSeconds = 5,

	-- Stop-and-go waves. NPC speed is capped somewhere between CrawlMin and CrawlMax by a wave that
	-- rolls backwards up the road, like a real jam. Each lane is out of phase with its neighbours,
	-- so the other lane always looks faster (pillar 1), and gaps open that you can drive away through.
	CrawlMin = 5, -- never quite stopped: the jam always slow-rolls (only a fender bender stops it dead)
	CrawlMax = 24,
	WaveLength = 420, -- studs from one stop to the next (on a loop it is rounded so a whole number of waves fits)
	WavePeriod = 18, -- seconds for one stop-and-go cycle
	LanePhaseOffset = 0.27, -- 0..1 of a cycle between neighbouring lanes

	-- Neighbours: who you're stuck next to.
	ChatRadius = 45, -- studs. Inside this you're "next to" someone. Keep it under the voice range.
	NeighborMaxHeightGap = 12, -- studs. A car on the overpass above you isn't your neighbour
	MaxNeighborsShown = 3,
	RowTapGuard = 0.5, -- seconds a neighbour row ignores taps after it changes hands (no mis-taps)
	ScanInterval = 0.25,
	PairGrace = 2, -- seconds out of range before a pairing ends
	NewNeighborCooldown = 20, -- don't re-announce the same neighbour within this many seconds

	-- Quick chat (the non-voice way to talk). Lines live in shared/QuickChat.
	QuickChatCooldown = 10, -- seconds per line. Roblox's preset-system guidelines require at least 10.
	QuickChatRetryCooldown = 2, -- after a line that couldn't go out (filter error, car gone): it didn't count as a send
	-- Quick chat follows Roblox chat permissions (TextChatService:CanUserChatAsync / CanUsersChatAsync).
	ChatPermissionCacheSeconds = 300, -- how long an answer is trusted before asking Roblox again
	ChatPermissionRetrySeconds = 30, -- after an error (blocked live, allowed in Studio), ask again this soon
	BubbleRange = 120, -- who sees your quick-chat bubble
	BubbleSeconds = 4,

	-- DRIVE AWAY: the traffic in front of you pulls aside for a few seconds so you can leave.
	-- One free use per EscapeCooldown; otherwise it costs EscapeRageCost rage (rage is a resource).
	-- 4 since the rage rework (2026-12-10: the meter takes 25 minutes now, so 4 is a minute of play;
	-- it was 20). A full meter is never spent: that is Rage Mode's (RageService.spend).
	EscapeCooldown = 35,
	EscapeRageCost = 4,
	EscapeMinInterval = 3,
	EscapeDuration = 4,
	EscapeRange = 110, -- NPCs this far ahead of you in your lane pull aside
	EscapeMinReach = 30, -- ...but only up to the next player (or their traffic wall) in your lane: closer than
	-- this and there's no point, so Drive Away says so and costs nothing
	EscapeSideOffset = 7.5, -- how far they pull aside (studs from their lane centre)
	EscapePartSpeed = 12, -- studs/s sideways
	EscapeBoost = 45, -- extra studs/s pushed into your car
	DroveAwayWindow = 6, -- a pairing that ends this soon after a Drive Away counts as "drove away"
	RageFromNeighborHonk = 1.5, -- rage when a neighbour honks at you

	-- Jam buddies: a small cash drip for sticking next to the same player.
	BuddyInterval = 15,
	BuddyCash = 5,
	BuddyMaxCashPerMinute = 20,
	BuddyMinProgress = 20, -- you must have crept this many studs down the road since the last payout (no AFK farming)
	DitchMinSeconds = 5, -- a pairing must last this long before leaving counts as "drove away from you"

	-- Getting into the jam.
	AutoJoinOnSpawn = true, -- a freshly spawned car is dropped into the jam (next to a player if any)
	AutoJoinDelay = 2.5,
	-- RESET (or any respawn after your first car) puts you straight back in the jam, however long
	-- you'd been off the lanes, and keeps trying until it lands. The party lobby still keeps its own.
	RejoinEveryRespawn = true,
	RespawnJoinDelay = 0.6, -- seconds a respawned car sits on the host's spawn slot before it's put back
	-- Fell or drove off the jam road? After this many seconds you're put back, but only if you were in
	-- the jam within RejoinMemory seconds and are still near the road (RageCity free-roam is left alone; a respawn still rejoins, see RejoinEveryRespawn).
	AutoRejoinAfterOffRoad = 8, -- 0 = off
	RejoinMemory = 20,
	RejoinMaxDistance = 60, -- studs from the nearest lane
	-- Seconds a player's last spot in the jam still counts after they leave its lanes (a RESET, the
	-- verge): no match shuffle or rejoin puts them past a paid obstacle that was ahead of that spot.
	-- At least as long as the longest paid obstacle lasts (a convoy, 30 s).
	LastSpotMemory = 30,
	JoinPocket = 32, -- studs kept free of NPCs (centre to centre) where a joining car lands
	PrefillRadius = 160, -- fill this much jam around a player who joins, so they never land in an empty road
	PrefillSwaps = 10, -- at a car cap, up to this many ambient cars far from everyone make way for the prefill right round the join (it becomes their traffic wall)
	JoinEndMargin = 400, -- never join someone this close to the end of the road (open roads only: a loop has no end)

	-- Courtesy: the traffic makes space for you. Drift toward the next lane and the NPC beside you
	-- there slides over and holds back so you can move around. Paid convoys are excluded.
	-- With the traffic wall on (Config.Wall), courtesy only helps players it isn't boxing in: off the
	-- main road, or while their wall is open (a match coming together, Drive Away, a Siren, a Nitro).
	YieldEnabled = true,
	YieldLateral = 0.25, -- x Map.LaneWidth off your lane centre counts as "heading for the next lane"
	YieldBehind = 18, -- studs behind you (past your bumper) that also hold back
	YieldSeconds = 0.8, -- how long a car keeps yielding after you stop drifting
	YieldMaxSeconds = 5, -- sitting off-centre longer than this stops holding the next lane up
	YieldRearmSeconds = 2, -- ...until you've spent this long back in the middle of your lane
	YieldSideOffset = 4, -- studs the car beside you slides away
	YieldSpeed = 0, -- speed cap for the cars holding back
}

Config.Match = {
	-- Looking to chat (MatchService): chat rooms in bumper-to-bumper traffic. Flip the 🔍 toggle and
	-- the server pairs you with another driver who's also looking, then the TRAFFIC brings you
	-- together: the lane between you parts so one of you can drive up, or the jam shuffles you in
	-- beside them if they're far away. Drive Away is "skip": free once you're side by side, and it puts
	-- you both back in the queue. With the traffic wall on, a match is the one thing that opens your
	-- box (Config.Wall.MatchOpenSeconds), and only while you're really getting closer. Works with or
	-- without voice. Needs Config.Jam.Enabled.
	Enabled = true,
	TickInterval = 0.5, -- matchmaking + merge assist pass
	SeekToggleCooldown = 1,
	MinWait = 2, -- seconds in the queue before you can be paired (also the pause after toggling)

	-- Bringing a pair together.
	DriveUpRange = 220, -- closer than this along the road: the lane parts and you drive up
	MergeTimeout = 25, -- not side by side after this long: the traffic shuffles one of you over
	GiveUpAfter = 60, -- still not together: the match is dropped and both keep looking
	ShuffleDelay = 2.5, -- seconds after "match found" before a shuffle (time to read the banner)
	ShuffleCooldown = 15, -- per player, between shuffles
	CorridorSeconds = 2, -- how long parted cars wait after the last assist tick
	SlotRadius = 14, -- studs each way kept clear beside the driver who's waiting
	HoldRange = 60, -- NPCs this far ahead of a waiting / matched driver are paced
	HoldSpeed = 3, -- ...to this speed while their match catches up
	SyncLanes = true, -- once together, both lanes ahead of the pair roll at the slower lane's speed

	-- Ending a match.
	ApartGrace = 8, -- seconds out of chat range before a match counts as drifted apart
	NoCarGrace = 6, -- seconds without a car (exploded, respawning) before the match is dropped
	SkipCooldown = 6, -- seconds between skips
	QuietEndMin = 1.5, -- a pass (Roblox block) or a tune-out ends the match this many seconds later...
	QuietEndMax = 3.5, -- ...at random, so the other side can't tell it from an ordinary skip
	SkipRequeueDelay = 4, -- the skipper drives off first, then gets a new match
	PartnerRequeueDelay = 2,
	SkipMemory = 240, -- two players who skipped each other aren't paired again for this long
	DriftMemory = 45, -- ...after drifting apart or a match that never came together
	LeaveMemory = 60, -- ...after one of them stopped looking

	-- Picking who to pair. Lower score wins: studs apart along the road, adjusted by these.
	SameMicBonus = 150, -- prefer voice with voice and text with text
	OtherRoadPenalty = 5000, -- someone on another road (or not on a road yet) is the last pick

	MarkerDistance = 700, -- studs from which you can see the 💬 marker over your match's car

	-- Like Neighbors (Landon 2026-12-10): a match puts you straight in with your match. true: the
	-- one who isn't in a room yet (else the one behind) is teleported in beside the other, into their
	-- traffic room (Config.Rooms), ShuffleDelay after MATCH FOUND. false: the old drive-up within
	-- DriveUpRange, and a shuffle only after MergeTimeout.
	TeleportOnMatch = true,
	-- true: anyone looking in the server, at random (voice still prefers voice, SameMicBonus), since
	-- the teleport makes distance meaningless. false: the nearest along the road first.
	RandomPairing = true,
	RandomSpread = 400, -- (RandomPairing) the random part of each pair's score, in the same units as SameMicBonus
	-- Nobody else looking (Landon 2026-12-10): two players who just skipped or LEFT each other are
	-- matched again once both have waited this long in the queue. Never after a pass (a block) or a tune-out.
	RematchWait = 5,
}

-- The party lobby (LobbyService, LobbyController): the start menu. You join into a private garage
-- bay with your car parked on show, gather a party (invites, Roblox Party, game invites), get READY,
-- and the party drives into the jam together. Off = straight into the jam as before.
Config.Lobby = {
	Enabled = true,
	MaxParty = 4, -- players per party (and parking spots per bay)
	-- Where the garage bays are built: far from the roads and RageCity, so nothing in the world reaches
	-- them. Bays sit on a grid; the voice filter (not distance) is what keeps a bay private.
	Origin = Vector3.new(-3000, 1, 3000),
	BaySpacing = 320, -- studs between bays
	BayColumns = 6,
	SlotGap = 15, -- studs between parked cars
	-- true: each bay is an indoor showroom garage (Services/LobbyGarage: ceiling, turntables, neon sign,
	-- tool wall, roll-up door). false: the plain open bay from before 2026-12-10.
	Showroom = true,
	ParkTolerance = 8, -- studs off its spot before a parked car is put back
	ParkTurnTolerance = 15, -- ...or degrees turned away from facing the lobby camera
	Repark = 1, -- seconds between put-backs (a car that keeps slipping isn't teleported every tick)
	-- Invites
	InviteSeconds = 30, -- an invite expires after this
	InviteCooldown = 5, -- seconds before you can invite the same player again
	DeclineCooldown = 60, -- after "No", that inviter can't invite you again for this long
	AutoGroupRobloxParty = true, -- players in the same Roblox Party (Player.PartyId) start in one party
	FollowGameInvites = true, -- a friend who joins through your 📨 game invite lands in your party
	GameInviteWindow = 600, -- seconds after you open the 📨 prompt that a friend's invite join still counts
	-- Driving out
	-- Landon (2026-12-03): to be together you ride in your friend's car; drive your own and you have
	-- to find them in the server. false = own cars join the jam wherever there's room, like anyone.
	-- true = own cars are placed right beside the party.
	OwnCarsTogether = false,
	TrackWait = 4, -- seconds to wait for the first car to be tracked before the rest pull in beside it
	DriveStagger = 0.35, -- seconds between each party member pulling in
	-- Emotes (the non-voice way to talk in the lobby). Emoji 12.0 or older only.
	Emotes = { "👋", "😂", "🔥", "⏰", "😡", "🚗" },
	EmoteSeconds = 2.5,
	-- Camera on the bay (client): offset from the bay centre, and how far it sways
	CameraOffset = Vector3.new(0, 11, 44),
	CameraSway = 4,
}

Config.Wall = {
	-- The traffic wall (TrafficService, "Traffic wall" section). On the main road the jam boxes every
	-- player in: the car in front rolls with the jam (stalls, brake checks and all) and only lets you
	-- go as fast as the jam goes, one car sits right behind, and a solid column of cars holds each
	-- lane beside you. You can't weave, overtake, use the shoulder or wander off on your own.
	-- The wall only opens when something earns it:
	--   * a match: while MatchService is really bringing two "looking to chat" players together
	--   * DRIVE AWAY / skip, Rage Mode (it flings the wall away too), a Siren, a Nitro
	-- Two or more players side by side share a POCKET: the lanes open up a bit around them (a few
	-- lanes wide, PocketLength long), so they can show off their cars, pass snacks and sabotage.
	-- A lane closed ahead (single-lane roadwork, a convoy) opens the wall so you can merge round it. Needs Config.Jam.Enabled.
	-- Enabled = false brings back PR 7's courtesy lane-yielding (Config.Jam.Yield*).
	Enabled = true,
	-- false: players are boxed on city ramps and streets too, so they're trapped in traffic all the
	-- time (Landon 2026-12-05). true: only on the main road, as before.
	MainRoadOnly = false,
	CityEndRelease = 70, -- studs before a city lane's end where wall cars let go (lights and turns first)
	CityFillMargin = 40, -- empty wall slots on city lanes get a car up to this far from the lane's end
	Interval = 0.2, -- seconds between passes that pick which cars form each wall

	-- A lone player's box.
	FrontGap = 4, -- studs, bumper to bumper, to the car in front...
	RearGap = 4, -- ...and to the car behind (plus RearHeadway: a player brakes much harder than an NPC)
	RearHeadway = 0.3, -- seconds of the box's speed added to the rear gap
	FrontLead = 6, -- studs past its slot at which the car in front has eased off to your speed (it waits for you there)
	ColumnGap = 2.5, -- bumper gap between the cars in a side column (too small to squeeze through)
	ColumnOverhang = 8, -- side columns reach this far past the front and rear cars (covers the corners)
	ColumnLean = 2, -- studs the side columns sit toward you, so you can't split lanes between them
	ColumnSqueeze = 4, -- ...and this far while someone else's opening (Drive Away, a match corridor, a siren)
	-- comes past in that lane, so they get by on the far side and you stay boxed in (a pocket's empty lanes too).
	-- The rest of that opening leans the same way and keeps rolling; wide cars lean less, to stay in their lane
	SteerBlock = true, -- the cars in front and behind shift sideways to stay in your way
	BlockMaxShift = 7, -- ...up to this far from their lane centre, staying inside their lane...
	BlockSteerSpeed = 20, -- ...at this many studs/s (fast enough that a hard swerve doesn't beat it)
	LevelSlack = 3, -- studs of overlap that still count as nose to tail, not alongside (car lengths are
	-- bounding boxes, and a car you push on lags its line): the car you lean on stays in the wall
	ShoulderReach = 8, -- ...or out onto the shoulder after you in an edge lane (Config.Demo.Shoulder)
	ShoulderMargin = 0.5, -- studs kept between a wall car and the side barrier
	ShoulderTrackSeconds = 0.5, -- a player who drives onto the shoulder stays tracked in the edge lane,
	-- whatever their wall is doing, so it closes again round them there
	GapReach = 24, -- ...and one between two roads (an exit's gore, a fork, past a ramp's end) stays tracked
	-- in the nearest lane of any road within this many studs (0 = off; the old dead spots on every ramp)

	-- How wall cars hold their spot. Each one has a slot relative to you and drives to stay in it.
	Band = 1.5, -- studs of slack around a slot before the car corrects
	Gain = 1.6, -- studs/s of correction per stud off the slot
	CatchUpSpeed = 22, -- max extra speed a wall car uses to close up (studs/s)
	FallBackSpeed = 30, -- max speed it sheds to drop back
	SpeedTracking = 4, -- how quickly it matches the speed it wants (1/s)
	Accel = 30, -- studs/s² (wall cars react faster than normal drivers)
	GuardGap = 1, -- studs a wall car always keeps to whatever is in front of it...
	GuardGain = 1.5, -- ...closing faster the more room it has (studs/s per stud)...
	GuardHeadway = 0.3, -- ...plus this many seconds of its speed when that's a player
	ForceFactor = 3, -- wall cars push back this many times harder than normal NPCs when rammed
	CaptureRange = 160, -- studs: how far away a car can be picked for a slot
	ColumnKeepBonus = 12, -- studs: a column keeps its cars unless a car this much closer turns up
	ColumnClearance = 6, -- no column where another player, a convoy or roadwork is this close to it
	BlockedLookahead = 150, -- a lane closed this close ahead opens your wall so you can merge out of it
	RoadworkFenceSpacing = 5, -- studs between the cones down both edges of a roadwork lane (gaps narrower
	-- than any car, so nobody slips into the closed lane from the side and drives past the jam in it)...
	RoadworkFenceInset = 2, -- ...set this far in from the lane edges, so the cars beside it clear them

	-- Filling empty slots without starving everything else of cars.
	FillEmptySlots = true, -- no car around to fill a slot? one is spawned FillDistance away and drives up
	FillDistance = 110,
	FillPerPass = 4, -- at most this many such spawns per pass, for the whole server
	RecycleMinDistance = 220, -- at the car cap, the ambient car farthest from every player (this far
	-- at least, so nobody sees it go) is retired to make one. Never with the convoy headroom.

	-- Idle: someone parked or AFK for IdleSeconds keeps only their own lane walled (front and rear),
	-- so the lanes beside them keep moving. They never share a pocket with active players (it would
	-- hold everyone beside them in place), and nobody is auto-joined beside them.
	IdleSpeed = 2, -- studs/s
	IdleSeconds = 6,

	-- Pockets: players side by side.
	TogetherRange = 45, -- studs along the road (and at most TogetherLanes lanes apart) to share a pocket.
	-- Also the most a group may span, end to end, when its pocket forms (anyone further along gets
	-- their own box right beside it).
	JoinSlack = 8, -- someone new joins a pocket that already holds together if it ends up no longer than
	-- it was by more than this (a player dropped in beside a member lands a little behind them)
	TogetherLanes = 3, -- (Never less than Config.Jam.ChatRadius: no wall between two neighbours.)
	ApartRange = 80, -- a pocket only splits once they're this far apart (kept above what its walls allow)
	PocketLength = 64, -- studs of open road around the group (the walls sit just outside this)
	PocketMinLanes = 3, -- lanes wide (the players' lanes plus open lanes beside them, road allowing)
	PocketGap = 4, -- bumper gap from the pocket's edge to the wall cars
	PocketSplit = 0.5, -- cars caught inside a pocket's empty lane: behind this point (share of the half-length
	-- behind its centre) they drop back to the rear wall, ahead of it they move up to the front wall
	FlushRange = 160, -- while a pocket opens, cars this far ahead of it speed up to make room
	FlushSpeed = 18, -- ...by this much (studs/s) above the pocket's speed

	-- Opening the wall.
	OpenGrace = 1.5, -- extra seconds it stays open after a Drive Away / Rage Mode / Siren ends
	BoostOpenExtra = 1, -- a Nitro opens it for the boost's duration plus this
	MaxOpenSeconds = 30, -- no single opening lasts longer than this
	MatchOpenSeconds = 1.5, -- MatchService keeps a merging pair's walls open this long per assist pass...
	MatchProgressStuds = 6, -- ...but only while the pair keeps getting closer by this much...
	MatchProgressGrace = 4, -- ...every this many seconds (1.5 studs/s: no free openings from a stuck match)
	MuteEscapeMemory = 240, -- muting / blocking a pocket-mate gives a free Drive Away, once per pair per this
}

Config.Rooms = {
	-- Traffic rooms (Services/TrafficRooms, Landon 2026-12-10). A lone player keeps the ordinary box
	-- above, where good driving can still nudge you ahead. Two matched players (Config.Match) share a
	-- ROOM instead: a pocket of open road the traffic seals shut. Its walls stop rolling with the jam,
	-- push back far harder, reach further round the corners, and nothing opens them: no Nitro, Siren,
	-- Rage Mode or power. A solo player who catches up with a room from behind (or that the room rolls
	-- up on) is let in, up to MaxPlayers. A queue match teleports you straight into your match's room.
	-- The only way out is 🚪 LEAVE (the Drive Away button): you're dropped far behind the room and you
	-- can't share a room or pocket with anyone still in it for KeepApartSeconds, so the people you
	-- skipped can't catch back up (Landon's decision card, 2026-12-10). Needs Config.Wall.Enabled.
	Enabled = true,
	MaxPlayers = 4, -- same as a party (Config.Lobby.MaxParty); a full room keeps a 5th player in their own box
	JoinReach = 35, -- studs past a room's open road (its front or rear wall) at which a lone player is let in
	JoinLanes = 1, -- ...from the room's own lanes or this many lanes either side of them
	Edge = 12, -- studs of open road kept past the furthest member when someone new stretches the room
	GrowSeconds = 3, -- the room may stretch to fit a newcomer for this long after they join (never by pushing)
	LoseReach = 60, -- a member this far outside the room's walls, off its road or without a car...
	LostGrace = 12, -- ...for this long has left it (a respawn drops you back beside the room within this)
	ForceFactor = 8, -- room wall cars push back this many times harder than normal NPCs (a box: Wall.ForceFactor)
	ExtraOverhang = 10, -- studs the side columns reach past the front and rear walls, on top of Wall.ColumnOverhang
	KeepApartSeconds = 240, -- after a LEAVE, the leaver and everyone still in the room stay in separate boxes this long
	LeaveBehindMin = 900, -- 🚪 LEAVE drops you this far behind the room (lane distance)...
	LeaveBehindMax = 1600, -- ...up to this far (on a short loop, never more than 45% of a lap)
	LeaveClearance = 120, -- ...and at least this far from every other player, in any lane (never into someone's walls)
	LeaveCooldown = 8, -- seconds between LEAVEs: a quick anti-spam timer, like Neighbors' skip (Landon 2026-12-10).
	-- Skips are unlimited for the playtest (Landon's pick); an Infinite Skips pass may come after it.
}

Config.Window = {
	-- Window down / window up (JamService). Window-to-window stuff only works with windows down.
	-- Window up: your voice is muffled for everyone else (a low-pass AudioFilter on your mic),
	-- nobody can pass you snacks, and water balloons bounce off the glass. It's the soft
	-- "not chatting right now" signal, one step before Tune out or Drive Away.
	StartsDown = true, -- the jam is a social space: windows start down
	ToggleCooldown = 0.6,
	BubbleThrottle = 3, -- seconds between "⬆ Window up" / "⬇ Window down" bubbles (the toggle itself isn't throttled)
	MuffleFrequency = 650, -- Hz. Low-pass cutoff while the window is up (lower = more muffled)
	PassRadius = 32, -- studs. Snacks and balloons only reach a car right beside you (left/right)
	TossSeconds = 0.45, -- flight time window to window. Hit or bounce is decided when it lands.

	-- 🍩 Pass a snack: calms the other driver down. Free, and the nice thing to do.
	SnackCooldown = 8, -- per sender
	SnackPairCooldown = 45, -- the same snack to the same person only calms them once per this
	SnackCalm = 0, -- rage removed from the receiver. 0 since the rage rework: on a 25-minute meter a snack would be a way to rob someone

	-- 💦 Water balloon: a prank. Splashes the other driver's windshield for a moment.
	BalloonRageCost = 2, -- rage is a resource: pranks cost some (half a minute of play since the rage rework; the Siren costs 4)
	BalloonCooldown = 8, -- per sender
	BalloonTargetGrace = 12, -- a splashed player can't be splashed again for this long (anti-grief)
	BalloonTargetMaxPerMinute = 3, -- per-target cap, on top of the grace (new-player protection applies too)
	BalloonJoinGrace = 10, -- seconds after being dropped into the jam before anyone can splash you
	BalloonRevengeWindow = 20, -- a splashed player gets one free balloon back at the thrower for this long
	BalloonSplashSeconds = 2.5,
	BalloonRage = 5, -- rage for the splashed player
}

Config.Standstill = {
	-- 🚨 Fender bender ahead: every few minutes the whole jam stops dead. Hazards on, nobody moves,
	-- everyone is stuck next to whoever they're next to. Players can end it early with a HONK
	-- CHORUS (enough different players honking within a few seconds), and when it ends the jam
	-- surges forward for a moment. Needs Config.Jam.Enabled.
	Enabled = true,
	IntervalMin = 150, -- seconds between standstills
	IntervalMax = 260,
	FirstDelay = 90, -- the first one comes at least this long after the server starts
	Duration = 25, -- max length if nobody clears it
	MinPlayersOnRoad = 1, -- players in traffic needed to trigger one
	RetryDelay = 20, -- not enough players on the road: try again after this many seconds
	WaitForTutorial = true, -- never start one while a player on the road has the new-player coach cards up
	TutorialHoldMax = 150, -- ...but never wait on one player's cards longer than this (an idle new player)
	ChorusOpensAfter = 6, -- honks before this don't count (let people take in the moment)
	ChorusWindow = 3, -- seconds: honks from this many different players inside the window clear it
	ChorusMaxHonkers = 3, -- needed = min(this, players in traffic)
	ChorusBonusCash = 15, -- each honker in a winning chorus gets this
	SurgeDuration = 8, -- after a standstill, the jam briefly flows
	SurgeSpeed = 40, -- NPC speed cap during the surge (normal jam max is Config.Jam.CrawlMax)
	StopRamp = 2, -- seconds for traffic to brake to a full stop (a ripple of brake lights, not a wall)
	SurgeBlend = 3, -- the last seconds of the surge ease back into normal stop-and-go
}

Config.Rage = {
	-- 🤬 The rage rework (Landon 2026-12-10): "it should feel more special and rewarding. Like maybe
	-- you get 1 rage mode every 25 minutes of playing. Unless you're actually raging through the
	-- microphone then your rage meter would fill up way faster but only for select people actually
	-- acting like they're getting mad." And: "the actual rage itself should last longer and like blow
	-- up cars and send others spinning out."
	-- Pillars: 3 (rage is a resource: now a rare one) and 4. The 10-second clip: someone screams at
	-- the traffic in real life, the meter jumps, and 12 seconds of exploding cars follow.
	-- Pillar 5: the meter fills for everyone just by playing (BaseMinutes); the mic is only faster.
	Max = 100,
	-- 1) Playing. The meter fills by itself while you are on the road and really playing (the jam
	-- pay anti-AFK test; Auto Drive doesn't count): one Rage Mode per this many minutes.
	BaseMinutes = 25,
	DecayPerSecond = 0, -- the meter never drains (it did, back when it filled in two minutes)
	Save = true, -- the meter is kept in the save, so 25 minutes can be spread over several visits
	-- 2) Things that happen to you ("events": honking, a brake check, being honked at, splashed,
	-- lasered, bombed, oiled, a cyclist's bell). Every number in the game for those was tuned for the
	-- old two-minute meter, so RageService.add multiplies them by EventScale, and all of them
	-- together give at most EventCapPerMinute. A driver who honks a lot and gets picked on reaches
	-- Rage Mode in about 20 minutes instead of 25.
	EventScale = 0.1,
	EventCapPerMinute = 1,
	FromHonk = 2, -- x EventScale: 5 honks a minute reach the cap
	FromSabotaged = 25, -- x EventScale (capped)
	FromBrakeChecked = 12, -- x EventScale (capped)
	-- 3) Really yelling into your mic (client VoiceRageController measures loudness on your own
	-- device and sends only a 0..1 number; RageService "Yelling" decides what it is worth, because
	-- that number can't be trusted). A yell is a burst of loud reports:
	--   * it pays nothing until it has lasted YellMinSeconds (a cough, a door, one loud word);
	--   * it pays for at most YellMaxSeconds (nobody screams longer in one breath);
	--   * noise that never pauses for NoiseSeconds is music, a fan or a vacuum cleaner: it pays
	--     nothing, and nothing more for NoiseLockout seconds after it stops;
	--   * at most VoiceCapPerMinute, whatever the client sends.
	-- Three good screams a minute fill the meter in about 5 minutes instead of 25.
	VoiceReportsPerSecond = 4, -- the client reports every 0.25 s; the server ignores anything faster
	VoiceFullPerSecond = 4, -- rage per second of yelling at full loudness
	VoiceCapPerMinute = 20,
	VoiceMinIntensity = 0.15, -- reports quieter than this (0..1) aren't yelling
	YellGap = 0.7, -- seconds of quiet that end a yell
	YellMinSeconds = 0.5,
	YellMaxSeconds = 6,
	NoiseSeconds = 15,
	NoiseLockout = 30,
	-- The client side of it: what counts as loud on YOUR mic. RmsLevel above VoiceThreshold, and
	-- above VoiceOverUsual x your own usual level (a slow average of the last VoiceUsualSeconds, quiet
	-- included), so talking normally, a hot mic or music playing in the room doesn't count, and
	-- "acting mad" means louder than you usually are. 0 turns the second test off.
	VoiceThreshold = 0.12, -- AudioAnalyzer.RmsLevel that counts as yelling (tune in playtests!)
	VoiceLoud = 0.5, -- RmsLevel that counts as full-volume screaming
	VoiceOverUsual = 1.6,
	VoiceUsualSeconds = 45,
	-- RAGE MODE itself.
	RageModeDuration = 12, -- seconds (5 until the rework)
	RageModeFlingRadius = 35, -- only used with Rampage.Enabled = false (the old launch-everything)
	RageModeBoost = 60, -- extra studs/s pushed into your car during Rage Mode
	-- 💥 What Rage Mode does to the cars around you (Services/RampageService). Every NPC car you
	-- reach blows up, the ones a bit further out spin out of your way, and another player's car
	-- near you spins out (never blown up, and only if every PowerGuard rule allows it: lobby, new
	-- player, just spawned, Force Field, passengers).
	Rampage = {
		Enabled = true, -- false = the old Rage Mode (NPC cars launched into the air, players untouched)
		TickSeconds = 0.2,
		BlowRadius = 14, -- studs: NPC cars this close blow up (the ones you are hitting)
		MaxBlowUps = 40, -- per Rage Mode, so one can't empty the whole jam
		BlowClearAfter = 1.2, -- seconds a blown-up wreck stays before the traffic refills
		SpinRadius = 34, -- NPC cars this close spin out
		NpcTime = 2.6, -- seconds an NPC wipeout lasts
		NpcTurns = { 2, 3 },
		NpcSlide = 7, -- studs it zigzags (under a lane's width)
		NpcHop = 2.2,
		NpcRoll = 26, -- degrees
		NpcWreck = 3, -- seconds it then sits stopped with its hazards on
		-- Other players' cars (CarRig.wipeout, as the Oil Slick's). Kick + Forward stay under the
		-- host's 22 studs/s ram-damage threshold: a spin-out must not take HP off anyone.
		PlayerRadius = 26,
		PlayerTime = 2.4,
		PlayerKick = 16, -- studs/s sideways
		PlayerForward = 4,
		PlayerHop = 6,
		PlayerDrag = 0.6,
		PlayerWobble = 5,
		PlayerGrace = 30, -- a player spun out by anyone's Rage Mode can't be again for this long
		RageForVictim = 10, -- x EventScale: a little rage for being spun out
	},
}

Config.JamPay = {
	-- 💵 Playtime pay (JamPayService), which replaced the commute race's payout: every Interval
	-- seconds in a car you get cash, plus NeighbourBonus if you spent that time next to another
	-- player (Config.Jam.ChatRadius). Only if you actually played in the last ActiveWindow seconds
	-- (drove, honked, yelled, Rage Mode, quick chat...). Auto Drive moving your car doesn't count.
	-- Pays 20 a minute alone and 50 next to another player, on top of the host's drive pay
	-- (Config.Economy.DrivePayScale). Being next to people is the game, so it pays the most.
	Enabled = true,
	Interval = 60,
	Cash = 20,
	NeighbourBonus = 30, -- was 10 until the 2026-12-04 balance pass
	ActiveWindow = 150, -- seconds since your last input that still count as playing
	MoveStuds = 6, -- your car moving this far along the road (by you, not Auto Drive) counts as input
	InputDeadzone = 0.05, -- host drive input smaller than this is a resting stick, not input
	ToastEvery = 5, -- after the first payout, one toast per this many payouts (not every minute)
	-- With Config.Economy.Bolts on, Cash and NeighbourBonus above are paid in 🔩 Bolts. HardCash is real
	-- 💵 cash paid on top per active minute. 0 since 2026-12-04 (Landon): cash is the hard, mostly paid
	-- currency, so playtime pays Bolts only. Free cash comes from the streak, challenges, sets,
	-- duplicates and spotting (about $500 a day for a daily player: Collection.Dealership).
	HardCash = 0,
}

Config.Miles = {
	-- 🏁 Miles driven (MilesService, client MilesBoardView; Landon 2026-12-10: "like Neighbors' playtime
	-- leaderboard, but miles"). The server measures how far each player's own car really moves (never
	-- anything the client says), saves a lifetime and a weekly total, shows "Miles" in the Roblox player
	-- list (sorted first) and keeps global all-time and weekly top boards (OrderedDataStore) that the
	-- lobby's 🏆 TOP DRIVERS button opens.
	-- Pillars: 4 (a number worth posting: "#3 in the world this week") and 5 (no voice needed).
	Enabled = true,
	-- The fun scale: 500 studs = 1 mile. A lap of the City loop (about 7,320 studs) is about 15 miles,
	-- and an hour of stop-and-go jam (about 12 studs/s on average) is about 85 miles.
	StudsPerMile = 500,
	SampleSeconds = 0.5, -- how often each car's position is read
	MaxSpeed = 150, -- studs/s, the most one sample can count (fastest pass car 108, plus Rage Mode / Nitro)
	JumpSpeed = 300, -- a move faster than this between two samples is a teleport or a reset: none of it counts
	TeleportGrace = 2, -- seconds after any server teleport (placeOnLane: shuffles, Airlift, lobby, unsticks) that count nothing
	InputWindow = 2, -- only counts while the driver held gas, brake or steering this recently (host input)
	InputDeadzone = 0.05, -- host drive input smaller than this is a resting stick
	-- Auto Drive moving the car counts this share (0 = not at all, 0.5 = half). 0, like jam pay: the
	-- board is for driving, and nobody should top it by idling.
	AutoDriveShare = 0,
	-- Global boards. Writes are a player's totals, at most once per BoardWriteEvery seconds and when
	-- they leave (an ordered write costs a read and a write: budget 30 + 5 per player a minute, we use
	-- under 1 per player). Reads: both boards every BoardRefresh seconds (budget 5 + 2 per player).
	BoardSize = 10,
	BoardRefresh = 120,
	BoardWriteEvery = 300,
	MinMilesForBoard = 1, -- nobody joins a global board with less than this
	StoreName = "RoadRage_Miles_v1", -- all time; keys "u_<UserId>", values in studs
	WeekStorePrefix = "RoadRage_MilesWeek_v1_", -- + the week number; weeks start Monday 00:00 UTC
	PublishSeconds = 5, -- how often the merged boards (global + this server's live totals) go to clients
	CloseSeconds = 5, -- the most a server shutdown waits for its last board writes
	UiRefreshSeconds = 3, -- how often an open board redraws
	-- UserIds never shown on the global boards (a score from a bug or an exploit). The stores keep
	-- the number; it's only hidden. Clear the key in the DataStore editor to remove it for good.
	Blocked = {} :: { number },
	Leaderstat = true, -- "Miles" in the Roblox player list, made the primary (sorting) stat
	Milestones = { 10, 50, 100, 250, 500, 1000, 2500, 5000, 10000 }, -- lifetime miles that get a toast
}

Config.Sabotage = {
	-- 🧪 The sabotage items are OFF (Landon 2026-12-10: "remove every current sabotage item" before the
	-- first playtest; they come back as owned, infinite-use powers that hit NPC and player cars alike).
	-- With false: the SHOP is gone (its B key, the host menu's SHOP tile, the 🛡️/🎟️ line), BuyItem
	-- refuses every item, nobody is given tokens or Insurance (starting, daily, the calendar's day 1),
	-- the tutorial has no shop card, and the guardrails below (protection, revenge) stay in place for
	-- whatever replaces them. Saved tokens and shields stay in saves, untouched. true = the old shop back.
	ItemsEnabled = false,
	TargetGraceSeconds = 10, -- after a sabotage lands, that player is immune for this long
	TargetMaxPerMinute = 4, -- anti-bullying cap per target
	NewPlayerProtection = 45, -- seconds after joining before anyone can target you
	RevengeWindow = 60, -- a free revenge on your attacker expires after this
	IntentTimeout = 120, -- how long a Robux purchase remembers who you picked
	StartingCash = 300,
	-- 🛡️ Insurance is a paid item since 2026-12-05 (Landon: "make insurance harder to get"). The only
	-- free one is on day 1 of the daily reward calendar (Config.Collection.Streak.Items), so everyone
	-- learns how it works. After that it costs 1,000 🔩 Bolts (its SabotageCatalog cashPrice) or comes
	-- in the Robux bundle below. No other free source: keep these two at 0.
	StartingShields = 0,
	StartingTokens = {} :: { [string]: number }, -- filled in below while ItemsEnabled is on
	DailyShields = 0,
	DailyTokens = {} :: { [string]: number }, -- filled in below while ItemsEnabled is on
	-- Robux bundles: one Developer Product that gives several of an item at once, keyed by catalog id.
	-- productId 0 = not created yet, and the shop hides the button. Create it in Creator Hub
	-- (Monetization > Developer Products), set its price there and paste the id here. RobuxPrice is
	-- only shown until the real price loads. Insurance from a bundle goes straight onto your shield
	-- count; any other item arrives as 🎟️ tokens. Insurance has no single-item Robux product on purpose.
	Bundles = {
		Insurance = { productId = 0, Count = 5, RobuxPrice = 79 },
	} :: { [string]: { productId: number, Count: number, RobuxPrice: number } },
}
if Config.Sabotage.ItemsEnabled then
	-- The free item tokens, only while the old shop is on.
	Config.Sabotage.StartingTokens = { MudSplat = 1, Nitro = 1 }
	Config.Sabotage.DailyTokens = { GrandmaConvoy = 1 }
end

-- ⚡ POWERS (Landon 2026-12-10): owned for good, used over and over on a cooldown instead of bought
-- per use, and they hit NPC cars and player cars alike. They replace the sabotage items
-- (Sabotage.ItemsEnabled). The first is the Laser Blaster (LaserService, client LaserController).
Config.Powers = {
	-- ⚠️ PLAYTEST ONLY: TURN OFF (false) BEFORE LAUNCH. Every player may equip and use every item
	-- on live servers too, like Studio's EveryoneInStudio, so the Dec 11-12 testers try the Laser,
	-- Bomb, Oil Slick and Oil Cannon (the Force Field alone took about 2 hours of Bolts). Nobody is given
	-- a copy: the POWERS shop still shows BUY, and nothing is saved, so switching it off takes
	-- every borrowed power away again.
	EveryoneForPlaytest = true, -- (and ItemLevels.MaxForPlaytest puts every item at max level: turn both off after)
	-- ⚡ One power equipped at a time (PowerLoadout, Landon 2026-12-10: "you should only be able to
	-- use one at a time with having to swap out what you have equipped through a menu"). The server
	-- keeps the equipped one in the Player attribute RoadRagePower and saves it; only it may be used
	-- (the 😈 Laser revenge shot excepted). It changes only from the POWERS shop's EQUIP button.
	Slot = {
		Order = { "Shield", "Laser", "Bomb", "Oil", "OilCannon" }, -- the default when nothing is saved: first one you own
		SwapCooldown = 15, -- seconds before a swap on the road, after the last swap AND after every use of a power (free in the lobby; Landon 2026-12-10)
		SwapsPerSecond = 2, -- remote rate limit
	},
	Laser = {
		Enabled = true,
		-- How to own it: it is a Legendary item in the collection (CarCatalog "LaserBlaster", power =
		-- "Laser"): crates, the dealership's Legendary cash price, trades, the market, trade-ups.
		-- The ⚡ POWERS shop sells it for 🔩 Bolts (Landon 2026-12-10: "make the laser 500,000 bolts").
		-- The one collection item with a Bolts price, on purpose: everything else in the collection is
		-- cash only. nil = the shop sells it for the dealership's cash price instead.
		BoltsPrice = 500000,
		EveryoneInStudio = true, -- Studio play tests: everyone has it, so it can be tried before buying
		Key = Enum.KeyCode.L, -- arms / disarms the blaster on keyboards
		Range = 260, -- studs from your car to the target's centre
		Cooldown = 8, -- seconds between shots, per shooter (infinite uses, no ammo)
		-- Player cars only (anti-grief): someone just blasted can't be blasted again for this long, by
		-- anyone, and every new player and freshly spawned car is safe (SabotageService.isProtected).
		PlayerTargetGrace = 45,
		NpcRespawnDelay = 0.95, -- seconds a blasted NPC wreck flies before it is cleared, about when it comes back down (it no longer collides)
		RageForVictim = 20, -- 🤬 a player whose car is blasted gets this much rage (Rage is a resource)
		-- 😈 A blasted player may shoot back once at whoever blasted them within this many seconds,
		-- even without owning the blaster (the sabotage revenge rule, for powers).
		RevengeWindow = 60,
		HighlightColor = Color3.fromRGB(255, 60, 60), -- the outline on the car under the cursor
		ShotsPerSecond = 2, -- remote rate limit (the cooldown is the real limit)
	},
	-- 🔩 Powers bought with Bolts in the POWERS shop (Landon 2026-12-10: "if they're a high cost in
	-- bolts they should be able to be sold for cash, I just don't want it to crash the economy").
	-- Such a copy (`o = "bolts"`) can be traded and sold on the Cash market like any other, but:
	--   * it arrives on hold for HoldDays (no trading or listing yet), and the shop sells you a power
	--     only while you hold none of it, so one player turns Bolts into cash at most once per power
	--     per HoldDays;
	--   * on the market it may ask at most MaxPriceShare of the car's dealership price (the Laser
	--     $15,000, the Bomb $8,000), so 500,000 Bolts never become more than about $13,500 after the
	--     market's 10% fee, even if the dealership stops selling powers one day.
	BoltsBought = {
		HoldDays = 7,
		MaxPriceShare = 1,
	},
	-- 💣 The Bomb (Landon 2026-12-10: "an epic bomb you throw wherever you click"): BombService, client
	-- BombController. An Epic collection item (CarCatalog "Bomb", power = "Bomb"), owned like the
	-- Laser. Thrown at a spot on the ground, it ticks and flashes red for FuseTime seconds with its
	-- blast ring drawn on the road (time to drive off), then blows up every car within Radius: NPCs
	-- (TrafficService.blowUp) and players (the host's destroyCar, with the PowerGuard rules). Never
	-- your own car. A blasted player gets the Laser's free 😈 revenge shot at the thrower.
	Bomb = {
		Enabled = true,
		EveryoneInStudio = true, -- Studio play tests: everyone has it
		BoltsPrice = 250000, -- the ⚡ POWERS shop's price (the dealership also sells it at the Epic cash price)
		Key = Enum.KeyCode.X, -- arms / disarms the throw on keyboards (X marks the spot)
		Range = 160, -- studs from your car to where it lands
		Radius = 28, -- blast radius in studs (a jam car is about 16 long: the cars around the spot)
		Height = 14, -- only cars within this many studs above or below the bomb (not the bridge overhead)
		FuseTime = 3, -- seconds of ticking and flashing after it lands
		FlightTime = 0.6, -- seconds in the air (the arc each device draws)
		Cooldown = 20, -- seconds between throws, counted from the throw
		MaxNpcCars = 10, -- NPC cars one bomb can take, nearest first
		PlayerTargetGrace = 45, -- a player blown up by any power is safe from player hits this long
		RageForVictim = 20, -- 🤬 rage for a player whose car it blew up
		RingColor = Color3.fromRGB(255, 50, 40), -- the blast ring on the road, and the aim ring
		ThrowsPerSecond = 2, -- remote rate limit (the cooldown is the real limit)
	},
	-- 🛢️ The Oil Slick (Landon 2026-12-10: "an oil slip power, this one will just go behind the player
	-- and it should make NPC and regular cars spin out"): OilService, client OilController. A Rare
	-- collection item (the Force Field is the only Common power) (CarCatalog "OilSlick", power = "Oil"). Press it and a puddle lands on the road
	-- right behind your car; every NPC and player car that drives into it spins out (once per
	-- puddle), except yours. Look behind with 👀 LOOK (Config.FreeLook) to see who slid.
	Oil = {
		Enabled = true,
		EveryoneInStudio = true, -- Studio play tests: everyone has it
		BoltsPrice = 100000, -- the ⚡ POWERS shop's price (the dealership also sells it at the Rare cash price)
		Key = Enum.KeyCode.O, -- drops a puddle on keyboards
		-- studs behind your car's centre: far enough that the whole SlickRadius film lands behind your
		-- own rear bumper (a Studio test saw the 20-stud film reach under the car at 14)
		DropBehind = 25,
		-- Sizes cut about a fifth on 2026-12-10 (Landon: "make the oil spill slightly smaller"; was 9 / 20)
		Radius = 7, -- the deadly middle (the dark pool): a car whose centre comes this close is flung / wiped out
		-- The slick edge (Landon 2026-12-10: "extend the oil spill and make the extended parts
		-- the non-lethal, you just slide around then continue without blowing up"): from Radius out
		-- to SlickRadius a car only slides (Slick, below) and drives on. It can still roll on into
		-- the middle afterwards, and that counts as usual.
		SlickRadius = 16,
		Slick = {
			NpcTime = 1.6, -- seconds an NPC car spins round once, still driving
			NpcSlide = 4, -- studs it fishtails left and right of its lane meanwhile
			NpcRoll = 10, -- degrees it rocks
			PlayerTime = 1.5, -- seconds a player's car has no grip
			PlayerKick = 14, -- studs/s sideways
			PlayerHop = 3, -- studs/s up
			PlayerGrace = 8, -- a player who slid on an edge can't slide on an edge again for this long
		},
		Height = 6, -- only cars within this many studs above or below it (not the bridge overhead)
		Lifetime = 20, -- seconds a puddle stays on the road
		Cooldown = 12, -- seconds between puddles
		MaxLive = 2, -- puddles one player can have on the road at once
		-- 🌀 The wipeout (Landon 2026-12-10: "I want the cars to lose control and like crash around
		-- and potentially blow up if they hit the oil spill spot on ... they should crash around
		-- before blowing up, just make it funny").
		-- A car whose path runs within DirectHit studs of the puddle's centre hit it spot on: it
		-- crashes around like the others, then blows up. 0 = nobody blows up.
		DirectHit = 4,
		-- NPC cars: one that drives onto the oil is flung (Fling, below). One that a flung wreck lands
		-- on does this scripted wipeout along its lane instead (TrafficService.spinOut).
		Npc = {
			Time = 3.2, -- seconds out of control
			Turns = { 2, 3 }, -- whole spins, picked at random between these
			Slide = 7, -- studs it zigzags left and right of its lane (under a lane's width)
			Hop = 2.2, -- studs it bounces off the road
			Roll = 26, -- degrees it rocks from side to side
			Wreck = 4, -- seconds it then sits stopped with its hazards on (traffic piles up behind)
			-- 🚀 The fling (Landon 2026-12-10: "fling them across the road uncontrollably as well as
			-- spinning them ... crash into something else and then blow up"): every NPC car that
			-- drives onto the oil is thrown off its lane as a loose, tumbling wreck.
			Fling = {
				Speed = { 70, 105 }, -- studs/s it leaves at
				Angle = { 40, 75 }, -- degrees off the way it was heading, left or right
				Hop = { 45, 65 }, -- studs/s upward: 5 to 11 studs up, over the cars beside it
				Lift = 5, -- studs it pops straight up as it lets go, so it starts above the roofs beside it
				Spin = 14, -- rad/s round its own axis
				Tumble = 9, -- rad/s end over end and side over side (at random, up to half this each)
				MinAir = 0.35, -- seconds before a touch counts as a crash (it starts between other cars)
				Fuse = 0.6, -- seconds between its first crash and the bang: it bounces once more
				MaxTime = 3.2, -- it blows up by now even if it never hit a thing
				MaxKnock = 3, -- NPC cars it lands on that get knocked into a wipeout of their own
				KnockScale = 0.8, -- how big those wipeouts are (1 = Npc.Time, Turns, Slide in full)
			},
		},
		-- Player cars (CarRig.wipeout): no grip and no engine for Time seconds, a shove sideways and
		-- a hop to start, spinning all the way, so they pinball off whatever is around them.
		Player = {
			Time = 2.8,
			-- Landon 2026-12-10: "fling them across the road". (The host game takes HP off BOTH cars
			-- when two player cars meet faster than 22 studs/s, so a flung car can dent a bystander:
			-- bring Kick + Forward under 22 if that turns out to be a problem.)
			Kick = 38, -- studs/s sideways (left or right at random)
			Forward = 22, -- studs/s on top of the speed they had
			Hop = 9, -- studs/s upward
			Drag = 0.5, -- how fast the slide bleeds off its speed (per second)
			YawWobble = 5, -- how fast the spin surges and eases (rad/s of the pulse)
		},
		PlayerTargetGrace = 25, -- a player who just wiped out on oil can't be wiped out by oil again for this long (anyone's)
		BlowUpGrace = 45, -- a spot-on hit never blows up a player who was blasted in the last this many seconds (they still slide)
		RageForVictim = 10, -- 🤬 rage for a player who slid
		RageForBlownUp = 20, -- 🤬 and for one whose car then blew up
		DropsPerSecond = 2, -- remote rate limit (the cooldown is the real limit)
	},
	-- 🛢️ The Oil Cannon (Landon 2026-12-11: "an oil cannon item. I want it to be shot exactly like the
	-- bomb, but instead of blowing up it just puts an oil spill wherever you shoot"): OilCannonService,
	-- client OilCannonController. An Epic collection item (CarCatalog "OilCannon", power =
	-- "OilCannon"), owned like the others. Aimed and fired like the 💣 Bomb: arm it, a ring the size
	-- of the spill follows the cursor, click or tap within Range and the same lob carries a glob of oil
	-- there. Where it lands it leaves an ordinary 🛢️ Oil Slick puddle (OilService.spill): its sizes,
	-- lifetime, slide, fling and blow-up rules are all Config.Powers.Oil's above, so tuning the Oil
	-- Slick tunes both. It sits between the two: it goes where you aim (the Slick only drops behind
	-- you), but it only spills oil (the Bomb blows up everything round it).
	OilCannon = {
		Enabled = true, -- its puddles are the Oil Slick's, so it also needs Oil.Enabled
		EveryoneInStudio = true, -- Studio play tests: everyone has it
		-- the ⚡ ITEMS menu's price, between the Oil Slick (100,000) and the Bomb (250,000). Its dealership
		-- price is its CarCatalog row's own $6,000 (between Rare and Epic), so a Bolts-bought copy sells
		-- for at most that (BoltsBought): about the Bomb's rate of Bolts to cash.
		BoltsPrice = 175000,
		Key = Enum.KeyCode.J, -- arms / disarms it on keyboards (the free key nearest the others)
		Range = 160, -- studs from your car to where it lands (the Bomb's)
		LandHeight = 14, -- the spot may sit at most Range + this far from your car, up or down (the Bomb's)
		FlightTime = 0.6, -- seconds in the air (the Bomb's)
		Arc = 18, -- studs the lob rises over the straight line at its middle (the Bomb's)
		Cooldown = 16, -- seconds between shots, counted from the shot (between the Oil Slick's 12 and the Bomb's 20)
		MaxLive = 2, -- spills of yours (on the road or in the air) at once; the cooldown and Oil.Lifetime keep it at 2 anyway
		-- A player's car the shot lands right on (its middle within Oil.Radius) wipes out but never
		-- blows up: it had 0.6 s of warning and no way out, where the Bomb gives 3 s to floor it. Lead
		-- your target instead: a car that drives into the middle afterwards blows up as on any Oil
		-- Slick. NPC cars are flung and blow up either way. false = a direct hit on a player blows up.
		SpareLandedOn = true,
		RingColor = Color3.fromRGB(150, 110, 255), -- the aim ring (the puddle's sheen)
		FiresPerSecond = 2, -- remote rate limit (the cooldown is the real limit)
	},
	-- 🛡️ The Force Field (Landon 2026-12-10: "the only common power ... a sort of passive mode that
	-- protects players who don't wanna die by other players ... it takes up your current item slot
	-- but it makes you invulnerable ... you have to use it every 5 minutes or it goes away, and using
	-- it would just be a button press"): ShieldService, client ShieldController. The only Common
	-- power, and cheap, so every player can have the counterplay.
	--   * Press FIELD: on for Duration seconds; press again any time to start the Duration over.
	--     Not pressed in time, it goes away (a toast WarnBefore seconds ahead).
	--   * While it is on you are immune to every power and sabotage (SabotageService.protectionFor
	--     reads the server-set Player attribute RoadRageShieldUntil, so PowerGuard and every power
	--     respect it) and everyone sees a bubble round your car.
	--   * It takes your power slot: using any other power drops it (PowerGuard.usingPower; the
	--     client asks for a second press first), and it can't come back on for AttackLockout seconds
	--     after you used one, nor while someone you hit still holds their free 😈 shot back at you
	--     (Laser.RevengeWindow), so nobody can blast someone and hide (PowerGuard.shieldWait).
	Shield = {
		Enabled = true,
		EveryoneInStudio = true, -- Studio play tests: everyone has it
		BoltsPrice = 5000, -- the ⚡ POWERS shop's price: about an hour of driving (dealership: the Common cash price)
		Key = Enum.KeyCode.N, -- turns it on / keeps it on, on keyboards
		Duration = 300, -- seconds it stays on after a press; it can't be topped up, only turned on again once it runs out (Landon 2026-12-10)
		WarnBefore = 30, -- seconds before it runs out that the toast and the button warn you
		AttackLockout = 15, -- seconds after you used a power before it can come on
		-- Its cooldown for the upgrade levels (Config.ItemLevels): seconds after it RUNS OUT before it
		-- can go on again. 0 at the top level (today's rule: tap again as soon as it runs out), so a
		-- level 1 Field waits 45 s, a gap where you can be hit.
		Recharge = 0,
		BubbleColor = Color3.fromRGB(110, 200, 255),
		PressesPerSecond = 2, -- remote rate limit
	},
}

-- 👀 FREE LOOK (Landon 2026-12-10: "a button that unlocks the camera so they can look behind without
-- having to turn around"): LookController. The 👀 LOOK button (or Key) swings the chase camera round
-- to look back over your car; drag (right mouse button, or a finger on phones) to look anywhere, press
-- again to go back. Only the camera on this device moves: the car and its controls never change.
-- 🚨 BOOSTS: the F slot (Landon 2026-12-10: "make the 'F' button boost different items. Like we
-- could rework the current boost to be a used police siren and lights, that's why people move out of
-- the way and you can boost past them but then it has a cooldown"). Players see "items" and "boosts";
-- the code still says Powers for items. One BOOST is equipped beside your one item (PowerLoadout,
-- Player attribute RoadRageBoost, saved as profile.boostSlot), changed only in the ITEMS menu's
-- BOOSTS tab. What a press does is still JamService's Drive Away (Config.Jam.Escape*: the lane ahead
-- pulls aside, a shove, EscapeCooldown or EscapeRageCost rage; SKIP for a match; 🚪 LEAVE in a
-- traffic room, which never opens). A new boost is an entry here plus what it does in driveAway.
Config.Boosts = {
	Order = { "Siren" }, -- the default when nothing is saved: the first one you may use
	Siren = {
		-- Landon picked "Free for everyone" on a card (2026-12-10): every driver has it equipped from
		-- the start, since F is also how you leave people. Better boosts later replace it in the slot.
		Free = true,
		Label = "Used Police Siren",
		Icon = "🚨",
		Button = "SIREN", -- the HUD button's caption
		Rarity = "Common",
		LightsTime = 4, -- seconds the light bar flashes and the siren wails on your car (every device)
		HearRadius = 180, -- studs; the siren's 3D sound fades out by here
	},
}

-- ⬆️ ITEM LEVELS (Landon 2026-12-11: "an upgrade system to the items, it will effect the cooldown of
-- it. It will cost bolts or cash, and the max level for all will be 4. Right now the current
-- cooldowns are for the max level. Add 15 seconds for every level degraded"). Shared rules in
-- shared/ItemLevels, the server in Services/ItemUpgrades, the UPGRADE panel in PowersShopView.
--   * Every item and boost has a level, 1 to Max, per player (not per copy: trading or selling a
--     copy never moves a level, and buying one back keeps yours), saved as profile.itemLevels and
--     shown to everyone's devices as the server-set Player attribute RoadRageLevel<Name>.
--   * The cooldown at level L is the item's own number (the top level's) + (Max - L) x StepSeconds:
--     Laser Cooldown, Bomb Cooldown, Oil Cooldown, OilCannon Cooldown, the Force Field's Recharge (after it runs out)
--     and the Siren's free recharge (Config.Jam.EscapeCooldown).
--   * Everyone starts at Start (level 1), including the playtest's borrowed items
--     (Powers.EveryoneForPlaytest), so upgrading is felt from the first day; StartAt gives one
--     item a higher starting level (Landon 2026-12-11: "have every force field start at level 3").
--     A start level is a floor: nobody is ever below it, whatever their save says.
--   * An upgrade costs 🔩 Bolts (the earnable path) OR 💵 cash (the shortcut, about 1 cash per 33
--     Bolts, the Laser's own rate: 500,000 Bolts vs its $15,000 dealership price). Prices below are
--     the cost of reaching level 2, 3 and 4, scaled to each item's own price (1%, 2% and 4% of
--     it: Landon 2026-12-11 "make it way cheaper to upgrade them", a tenth of the first prices).
--     No randomness: you always get the level you paid for.
--   * You may upgrade what you may use (an item you own or borrow for the playtest, a free boost).
--   (The one other thing besides cars and crates sold for cash: Landon's ask.)
Config.ItemLevels = {
	Enabled = true, -- false = every item at the top level's cooldown, the UPGRADE panel hidden
	-- ⚠️ PLAYTEST ONLY: TURN OFF (false) AFTER THE PLAYTEST (Landon 2026-12-12: "give everyone max
	-- leveled items for the playtest"). Everyone's items and boosts count as level Max (today's
	-- cooldowns), the UPGRADE buttons are off, and nothing is saved, so saved levels come back as
	-- they were when this is false again. Goes with Powers.EveryoneForPlaytest.
	MaxForPlaytest = true,
	Max = 4,
	Start = 1,
	StartAt = { Shield = 3 } :: { [string]: number }, -- per item, overrides Start (the Field: 15 s recharge, one upgrade to go)
	StepSeconds = 15, -- added to the cooldown per level below Max
	UpgradesPerSecond = 1, -- remote rate limit
	-- [name] = { Bolts = { to 2, to 3, to 4 }, Cash = { to 2, to 3, to 4 } }. nil in a list = not
	-- sold for that currency.
	Prices = {
		Shield = { Bolts = { 100, 200, 400 }, Cash = { 10, 20, 40 } }, -- Common, 5,000 Bolts (starts at level 3, so only "to 4" is used)
		Siren = { Bolts = { 100, 200, 400 }, Cash = { 10, 20, 40 } }, -- free boost: priced like a Common
		Oil = { Bolts = { 1000, 2000, 4000 }, Cash = { 40, 80, 160 } }, -- Rare, 100,000 Bolts
		Bomb = { Bolts = { 2500, 5000, 10000 }, Cash = { 80, 160, 320 } }, -- Epic, 250,000 Bolts
		OilCannon = { Bolts = { 1750, 3500, 7000 }, Cash = { 60, 120, 240 } }, -- Epic, 175,000 Bolts
		Laser = { Bolts = { 5000, 10000, 20000 }, Cash = { 150, 300, 600 } }, -- Legendary, 500,000 Bolts
	} :: { [string]: { Bolts: { number }?, Cash: { number }? } },
}

Config.FreeLook = {
	Enabled = true,
	Key = Enum.KeyCode.Z,
	StartYaw = 180, -- degrees the camera swings round when free look turns on (180 = straight back)
	DragSpeed = 0.35, -- degrees of turn per pixel dragged
	MaxPitch = 35, -- degrees up or down the drag may tilt it
	Blend = 10, -- how fast the camera eases to where you point it (higher = snappier)
}

Config.Monetization = {
	-- MarketplaceService.ProcessReceipt can only have ONE handler per game.
	-- Road_Rage_V2 already sets it (ServerScriptService.RoadRage), so this is false. When you add
	-- Developer Products for sabotage items, forward their receipts from that handler to
	-- SabotageService.processReceipt(receiptInfo).
	OwnProcessReceipt = false,
}

Config.Economy = {
	-- The ONE switch for merging Road_Rage_V2's cash/CHAOS menu with the add-on's cash/SHOP
	-- (plan: "Economy and menu merge plan"). ON since 2026-12-04 (Landon). Setting it back to false
	-- is the rollback: the host goes back to its own RoadRageV1 wallet and CHAOS menu. When true:
	--   * the add-on profile is the only wallet (cash, owned cars, selected car)
	--   * old RoadRageV1 saves are migrated once per player (read-only, so rollback is safe)
	--   * the ported CHAOS items (EMP, Launch, Explode, Nuke) appear in the shop, and the host
	--     dock's CHAOS button is gone (SHOP is the one sabotage menu)
	--   * the add-on's own 💢 wallet line hides (the money pill shows the one $ balance)
	-- The host scripts in host/ already read this switch, and with it on the add-on owns
	-- ProcessReceipt (OwnProcessReceipt can stay false). Fill CashPacks before turning it on.
	Unified = true,
	LegacyStoreName = "RoadRageV1", -- the host game's DataStore, keyed by tostring(UserId)
	LegacyCashRate = 1, -- 1 old $ = this much merged cash
	-- A player with no RoadRageV1 save would have started the old game with $500 next to the add-on's
	-- StartingCash, so a brand-new player gets this once on top and starts with the same total.
	NewPlayerBonus = 500,
	StartingCar = "Starter", -- everyone owns this car (Road_Rage_V2's Rust Bucket)
	-- The host pays $12 for every 5 seconds of real driving (over 10 studs/s with input). In the jam
	-- that was about $95 a minute and drowned out every other reward, so it is scaled here
	-- (GarageService.drivePay, which the host already calls). Rough income after the 2026-12-04
	-- balance pass, from the jam's crawl speeds: about $65 a minute alone, $95 next to another
	-- player (JamPay), about $4,000 / $6,000 an hour. Measure it in a playtest and tune this.
	DrivePayScale = 0.5,
	-- Robux cash packs: [developer product id] = cash granted. Copy these from
	-- ReplicatedStorage.RoadRageConfig.Products when you merge.
	CashPacks = {} :: { [number]: number },
	-- Two currencies (Landon, 2026-12-04). 💵 cash is the HARD currency: cars (dealership) and crates,
	-- bought with Robux (CashPacks) or earned slowly (challenges, the streak, sets, duplicates;
	-- playtime itself pays no cash since JamPay.HardCash = 0). 🔩 Bolts are the EASY currency: everything play used to pay (jam pay, the host's
	-- driving pay, honk chorus, carpool) now pays Bolts, and Bolts buy sabotage items, paint and mods.
	-- Bolts never buy cars or crates. Existing balances move into Bolts 1:1 once (DataService
	-- splitBolts) and cash starts at StarterCash. Enabled = false: one wallet again (the rollback).
	Bolts = {
		Enabled = true,
		Icon = "🔩", -- Emoji 1.0, drawn by Roblox
		Name = "Bolts",
		StarterCash = 1000, -- cash every player starts with: one Common or a few crates
	},
	SpawnProtection = 4, -- seconds a freshly (re)spawned host car can't be exploded or nuked
	MaxStoredReceipts = 50, -- newest cash-pack purchase ids kept in the profile for idempotency
}

Config.Passes = {
	-- 🎫 Game passes and the Starter Pack (PassService; design: docs/MONETIZATION.md). An id of 0 means
	-- not created yet: that pass is simply not offered and changes nothing. Create each one in
	-- Creator Hub (Monetization > Passes / Developer Products) and paste its id here.
	-- The Showroom exclusive cars are passes too, but their ids live on their CarCatalog rows (passId).
	VIP = {
		id = 0,
		BoltsMultiplier = 2, -- 🔩 Bolts earned by playing (jam pay, driving, chorus, buddies, carpool); never refunds
		DailyCrate = "Commuter", -- one free crate per UTC day (an earned tier, never a paid one)
		PlateColor = Color3.fromRGB(255, 205, 70), -- the collection plate over a VIP's car turns gold
	},
	-- Pro Paint: the Customize options marked `pass = "ProPaint"` (chrome and gold finishes, rainbow
	-- underglow) need this pass to BUY. With id 0 they are ordinary options.
	ProPaint = { id = 0 },
	-- Starter Pack: a one-time Developer Product. Cash and Bolts only (nothing random, so it is not a
	-- paid random item). Shown on the CRATES page until the account has bought it.
	StarterPack = { productId = 0, Cash = 2500, Bolts = 5000 },
	-- 🔓 City Pass (Landon 2026-12-10, for the playtest): 100 R$, a supporter pass that unlocks the
	-- cities. Without it every way from the loop into Downtown and Uptown is closed by a pile of
	-- stopped traffic (CityPassService, Config.CityPass). With id 0 the cities stay open to everyone.
	-- Create it in Creator Hub: Monetization > Passes > Create a Pass, price 100, then paste its id here.
	CityPass = { id = 2117994546, PriceRobux = 100 },
	-- Only this pass is offered while it is set (the playtest's one pass): VIP, Pro Paint and the
	-- Starter Pack act as if their id were 0, even once they have one. nil = every pass with an id.
	-- (The Showroom cars' passId rows in CarCatalog aren't covered: leave them empty while this is set.)
	Only = "CityPass",
	-- Studio only: these passes count as not owned until bought in this test session, so the game's
	-- creator (who owns every pass of their own game) sees what players without it see.
	StudioNotOwned = { CityPass = true },
}

Config.CityPass = {
	-- The City Pass lock (CityPassService + client CityPassController). Live only while
	-- Config.Passes.CityPass.id is set. Every road that leaves the main loop for a city (an exit) gets
	-- a pile of stopped cars just past where it leaves the loop's shoulder, with an invisible wall in
	-- front; every road that joins the loop from a city (an on-ramp) gets the wall only. The walls stop
	-- player cars without the pass and nothing else: NPCs and pass owners' cars go through them
	-- (collision groups). The pile is drawn on each device, and only for players without the pass, so
	-- owners see an open road.
	Enabled = true, -- false: no lock even with a pass id (the pass would only be a donation)
	PileLength = 70, -- studs of stopped cars along each exit, past its wall
	RowGap = 15, -- studs between rows of the pile (one car per lane in each row)
	WallHeight = 50, -- studs: tall enough that a Launch can't hop it
	WallThickness = 4,
	-- With the lock on, NPCs on the loop never turn off into a city (they would drive through the
	-- pile), and NPCs on an exit only appear past the pile. City streets keep their own traffic.
	StopNpcExits = true,
	PatrolSeconds = 1, -- how often the server looks for a player in a city without the pass
	SendBackEvery = 3, -- seconds: at most one send-back per player this often
	ReturnMemorySeconds = 120, -- send-backs go to their last loop spot from this long ago at most (else the nearest)
	PromptReach = 80, -- studs along an entry from its wall where the 🔓 UNLOCK button shows for players without it
}

Config.Collection = {
	-- Car collecting (docs/GARAGE.md). Cars come out of crates, or are bought outright at the
	-- dealership for cash, which takes much longer. Daily and weekly challenges, the daily streak and
	-- playtime hand out free crates; better crates are sold for Robux. The cars are in CarCatalog.
	-- false = the six playtime cars only, with none of the crates, challenges or social parts.
	Enabled = true,
	RarityPoints = { Common = 1, Uncommon = 2, Rare = 4, Epic = 8, Legendary = 15 }, -- collection score per car
	AnnounceRank = 4, -- a new car of this rarity rank or above (4 = Epic) is announced to the server
	-- Sets: finishing one pays cash once and raises the cash you earn for driving, for good.
	SetCashReward = 2500, -- 💵 cash (the car currency since the two-currency split): a Rare's worth
	SetDriveBonus = 0.05, -- +5% driving cash per completed set
	MaxDriveBonus = 0.60, -- every crate set counts: 12 x 5% since the Day One set (2026-12-07). Raise it with each new set,
	-- or the book and the set notice promise a bonus the cap swallows.
	--[[ The game owner's full garage (Landon 2026-12-10: "give me every car in the published game").
		When the owner's save loads (live servers too, not only Studio), every car they don't have a
		copy of yet gets one free copy, Factory Fresh. Those copies are BOUND (`b` in the save): they
		can be driven, painted and shown, but never traded, listed on the market, scrapped or put into
		a trade-up, so dev copies can't reach anyone else's garage or turn into cash. Every set is
		marked paid at the same time, so the grant pays no set cash. Game-pass cars are skipped: their
		pass unlocks them. The owner is the place's creator (the user, or the group's owner) plus
		anyone in UserIds. Nothing a client sends can trigger it. Enabled = false stops new grants;
		copies already given stay. ]]
	OwnerGrant = {
		Enabled = true,
		Creator = true, -- the user who owns the game (or the owner of the group that does)
		UserIds = {} :: { number }, -- extra Roblox UserIds to grant, e.g. a co-owner's
		Wear = 0, -- condition of the free copies (0 = the best Factory Fresh)
	},
	--[[ Copies (docs/CAR_ECONOMY.md): the base of the car economy. You can hold several copies of a car,
		and every copy has its own condition (`wear`, 0 = perfect, 1 = wrecked) and may be a Signature
		edition. Two copies of one car are therefore worth different amounts, which is what trade-ups,
		trading and the market are built on.
		A copy's condition and edition are rolled with the crate, so they are part of a paid crate's
		outcome: the odds sheet prints `Conditions[].odds` and `SignatureChance` (Roblox's paid random
		items policy). Both must stay exact numbers a player can read.
		Enabled = false is the rollback: one car of each kind again, a repeat pays DuplicateCash. ]]
	Copies = {
		Enabled = true,
		-- Copies one player can hold, all cars together. A crate can't be opened with a full garage
		-- (scrap or trade up first). It also keeps the save far below DataStore's 4 MB.
		MaxCopies = 250,
		-- Studio only, with Studio's API access off (Game Settings > Security), so nothing in the
		-- session can be saved: the in-memory test garage starts with two or three copies of every
		-- car in mixed conditions, to try the INVENTORY tab. Live servers never use it. false = empty.
		StudioFullGarage = true,
		-- Best first. `max` is the top of the band (a copy's wear is below it); `odds` is the percent
		-- chance a crate copy lands in the band and must add up to 100. Inside a band every wear
		-- value is equally likely. `id` is saved nowhere (the wear number is), so labels may change.
		Conditions = {
			{ id = "FF", label = "Factory Fresh", max = 0.07, odds = 10, color = Color3.fromRGB(110, 230, 160) },
			{ id = "GK", label = "Garage Kept", max = 0.15, odds = 20, color = Color3.fromRGB(150, 210, 255) },
			{ id = "DD", label = "Daily Driver", max = 0.38, odds = 35, color = Color3.fromRGB(204, 220, 255) },
			{ id = "HM", label = "High Mileage", max = 0.45, odds = 20, color = Color3.fromRGB(230, 190, 120) },
			{ id = "BT", label = "Beater", max = 1, odds = 15, color = Color3.fromRGB(200, 130, 110) },
		} :: { { id: string, label: string, max: number, odds: number, color: Color3 } },
		SignatureChance = 10, -- percent of crate copies that are the Signature edition
		SignatureLabel = "Signature",
		SignatureMark = "⭐", -- Emoji 5.1: Roblox draws it
		SignatureColor = Color3.fromRGB(255, 214, 90),
		-- A dealership car is the exact car for a fixed price, so nothing about it is random: always
		-- this wear (a Daily Driver) and never a Signature. The best copies only come out of crates.
		DealerWear = 0.25,
		-- SCRAP: any copy can be turned into cash, Crates.DuplicateCash for its rarity (what a
		-- duplicate used to pay by itself). A Signature pays this many times that.
		SignatureScrap = 2,
		ScrapCooldown = 0.5, -- seconds between a player's scrap requests
	},
	--[[ The trade-up contract (docs/CAR_ECONOMY.md, shared CarTradeUp): hand in `Inputs` copies of one
		rarity, get one random car of the next rarity. Its condition is the average of the inputs, it
		is a Signature only if every input is, and which car it is is weighted by the sets the inputs
		come from. Needs Copies. The result is random and the inputs may have been paid for, so it is
		a paid random item: the contract lists every possible car with its exact percent before it
		can be signed, and an account PolicyService restricts can't sign one that holds a paid-for copy. ]]
	TradeUp = {
		Enabled = true,
		Inputs = 5, -- CSGO takes 10; we have 54 cars and about one free crate a day
		Cooldown = 1.5, -- seconds between a player's contracts
	},
	--[[ Player trading (docs/CAR_ECONOMY.md, shared CarTrading, server GarageTrades): two players in
		the same server swap copies, car for car. Both put copies in, both lock in, CONFIRM opens after
		a countdown, and the swap happens when both have confirmed. Changing an offer unlocks both.
		Cars are paid items (crates and the dealership cost cash, and cash is sold for Robux), so
		trading is only for accounts where PolicyService reports IsPaidItemTradingAllowed, checked for
		BOTH players, and unknown counts as no. No cash moves in a trade and nothing leaves the game.
		Needs Copies. Enabled = false closes the TRADE tab; a swap that was half done is still finished. ]]
	Trading = {
		Enabled = true,
		MaxOffer = 6, -- copies each side can put in one trade (the TRADE tab has room for 6 a side, no more)
		ConfirmSeconds = 5, -- after both lock in, CONFIRM stays shut this long: time to read the other side
		InviteSeconds = 45, -- an invite nobody answered goes away
		InviteCooldown = 5, -- seconds between a player's invites
		DeclineMuteSeconds = 300, -- after DECLINE, that player's invites don't reach you for this long
		Cooldown = 10, -- seconds between a player's finished trades
		DailyLimit = 10, -- finished trades per UTC day, per player
		-- A copy that arrived in a trade can't be traded on for this long. It slows a stolen or scammed
		-- car down, and cars being passed along a chain of accounts.
		RelockDays = 3,
		-- New accounts can't trade: a throwaway account would be a free-crate farm for a main one.
		MinAccountAgeDays = 3, -- Roblox account age
		MinPlayMinutes = 15, -- active playtime in this game. 15 for the first playtest (testers start
		-- fresh, and at 60 nobody could trade in an hour-long test); put it back to 60 before launch
		StudioSkipGuards = true, -- Studio test players are brand new: skip the two limits above there
		LogSize = 50, -- trades kept in each save's history
		-- A history row names another player (by user id), so it doesn't stay for ever.
		LogDays = 90,
		-- The swap is two saves. If a server dies between them, the half-done trade is undone (or
		-- finished) by whichever server loads either save next, once it is this old.
		StaleSeconds = 180,
		-- The one-time cash for finishing a set is only paid for cars you pulled, bought or traded up
		-- yourself. Otherwise one full set lent around a group would pay every one of them.
		SetCashNeedsOwnCars = true,
	},
	--[[ The Cash market (docs/CAR_ECONOMY.md stage 4, shared CarMarket, server GarageMarket): a player
		lists a copy for a fixed cash price, and any player on any server can buy it. The listed copy
		is held in the seller's save until it sells, is cancelled or runs out; a fee leaves the
		economy with every sale; nothing can be cashed out of the game.
		Built on Landon's decision (2026-12-07: "it doesn't violate TOS"); no written answer from
		Roblox is on file. Enabled = false (publish, then restart the servers) closes the MARKET tab:
		every listing comes back to its owner the next time their save is written, and a purchase in
		flight is still finished.
		Cars are paid items, so listing and buying need PolicyService IsPaidItemTradingAllowed, and
		the trading guards apply (Trading.MinAccountAgeDays / MinPlayMinutes / RelockDays).
		Buying is a fixed price for an exact copy (car, condition and edition shown), so nothing
		about it is random. Listings are anonymous and carry no text a player wrote. Needs Copies. ]]
	Market = {
		-- Off for the first 20-player playtest (Dec 2026): it has never run, and it writes to every
		-- server's saves. Trading (two players, one server) is what the test checks. Turn it back on
		-- once a test has shown trades work.
		Enabled = false,
		FeePercent = 10, -- of the price, taken from what the seller is paid; it leaves the economy
		-- The lowest and highest price a copy may be listed for, by rarity. The floor keeps a sale
		-- (after the fee) above what SCRAP pays; the ceiling keeps the market from being a way to
		-- hand a fortune to another account. A Signature may ask SignatureMax times the ceiling.
		PriceMin = { Common = 100, Uncommon = 200, Rare = 400, Epic = 800, Legendary = 1500 } :: { [string]: number },
		PriceMax = { Common = 3000, Uncommon = 6000, Rare = 12000, Epic = 24000, Legendary = 45000 } :: { [string]: number },
		SignatureMax = 2,
		MaxListings = 6, -- copies one player can have on the market at once
		ListingDays = 3, -- a listing nobody bought comes back to its owner after this long
		DailyBuys = 20, -- purchases per UTC day, per player
		Cooldown = 5, -- seconds between a player's market actions (list, cancel, buy): each is a save write
		MaxPending = 2, -- purchases one save may have in flight
		BrowseRows = 12, -- the cheapest listings of a car that the book shows
		-- The index is one MemoryStore sorted map, and Roblox's limits scale with players (read
		-- 2026-12-07): 64 KB + 1.2 KB per user of memory, and 1,000 + 120 per player request units
		-- a minute, where reading a range costs one unit PER LISTING. A listing is about 100 bytes,
		-- so 300 of them are 30 KB, and a server that re-reads 300 every 3 minutes spends 100 units
		-- a minute: less than one player brings. Raise these two together, and only with players.
		BoardSeconds = 180, -- how long a server reuses what it last read of the market
		BoardMax = 300, -- listings in the whole game: a new one is refused while the market is this full
		SalesSeconds = 300, -- how long a server reuses a car's recent sale prices (one DataStore read)
		SalesKept = 12, -- recent sale prices remembered per car
		SalesDays = 7, -- ... and for how long
		LogSize = 20, -- a player's own recent sales and purchases kept in their save
		-- A purchase is two saves (the buyer's and the seller's). If a server dies between them, the
		-- seller's save says what happened; a purchase it knows nothing about is void after this long.
		StaleSeconds = 180,
	},
	-- Daily streak: the first join of each UTC day counts. Missing GraceDays days keeps the streak.
	Streak = {
		GraceDays = 1,
		-- 💵 cash, day 1..7, then it repeats ($2,700 a week). Days 3, 5 and 7 used to add a crate; since
		-- 2026-12-07 (Landon: "daily cash not daily crates") they pay a bit more cash instead.
		Cash = { 150, 200, 300, 300, 400, 400, 950 },
		-- A free crate on these days of the 7-day cycle (shown on the CHALLENGES tab's calendar).
		-- Empty on purpose: the only free crates are the daily and weekly challenge bonuses
		-- (Challenges.*.Bonus) and the tutorial's (Config.Tutorial.Crate). A limited tier here
		-- needs a `retiredGives`.
		Crates = {} :: { [number]: string },
		-- Shop items on these days of the cycle, given with that day's cash (GarageService hands
		-- them to SabotageService, which grants them). Day 1's Insurance is the only free one in
		-- the game (Config.Sabotage), so new players learn it; it comes back each time the week starts over.
		-- Empty while Config.Sabotage.ItemsEnabled is off: day 1 then pays its cash only.
		Items = (if Config.Sabotage.ItemsEnabled then { [1] = { id = "Insurance", count = 1, label = "🛡️ Insurance" } } else {}) :: { [number]: { id: string, count: number, label: string } },
	},
	-- The five original Road_Rage_V2 cars, priced on the dealership's rarity curve (💵 cash). Their host prices
	-- ($650 to $2,500) undercut the whole book: Menace has the top speed of our Legendaries (105) for
	-- $1,200. These win over ReplicatedStorage.RoadRageConfig.Cars[id].price (CarCatalog.originalPrice).
	-- A car missing here keeps its host price. Cars players already own stay theirs.
	OriginalPrices = {
		Starter = 0, -- Rust Bucket: everyone's first car
		Mini = 1000, -- Toddler: Common money (speed 80)
		Truck = 2000, -- Road Bully: Uncommon money (180 HP)
		Tank = 4000, -- Tank: Rare money (350 HP, the toughest car in the game)
		Sport = 8000, -- Menace: Epic money (speed 105, as fast as a Legendary)
	} :: { [string]: number },
	-- The dealership: every crate car can also be bought for 💵 cash, the car currency (two-currency
	-- split, 2026-12-04). Playtime pays no cash (JamPay.HardCash = 0). Landon's target (2026-12-04): a
	-- Common every couple of days, a Legendary about once a month, sooner with crate luck. A daily
	-- player gets about $500 a day from the streak calendar and challenges, so a Common ($1,000) is
	-- 2 days and a Legendary ($15,000) about a month. Cash packs are the fast way.
	-- Retune the streak, challenge cash and these prices together to keep that pace.
	-- A CarCatalog row's own `price` wins over this table.
	Dealership = {
		Price = { Common = 1000, Uncommon = 2000, Rare = 4000, Epic = 8000, Legendary = 15000 },
		DailyDeals = 2, -- cars on sale each UTC day (the same for everyone)
		Discount = 0.25,
	},
	--[[ Crates. A tier is EITHER earned by playing (no productId) OR sold for Robux (productId), never
		both, so "is this a paid random item" has one answer per tier.
		`odds` is the percent chance of each rarity and must add up to 100; every car of a rarity is
		equally likely (CarCatalog.cratePool works out the per-car odds the book shows).
		Roblox's paid random items policy applies to the Robux tiers: the book lists every car with its
		odds before the purchase, and players for whom PolicyService reports
		ArePaidRandomItemsRestricted can neither buy nor open them (GarageService).
		Never sell a crate for cash: cash can be bought with Robux, which would make it a paid random
		item too. To sell a tier: create a Developer Product in Creator Hub and put its id here.
		Since the two-currency split (2026-12-04) crates are SOLD FOR CASH instead (`cashPrice`), and cash
		is the Robux currency, so every tier with a cashPrice is a paid random item: odds in the book
		before the purchase, PolicyService-restricted accounts can't buy. A tier with a cashPrice can
		still be earned free (Rush Hour from the streak and weekly challenges); only buying is refused
		to restricted accounts. Never put a crate price in 🔩 Bolts.

		LIMITED CRATES (car economy stage 5, shared CrateSeasons, docs/CAR_ECONOMY.md):
		  exclusive = true      the tier gives only the cars whose CarCatalog row says `crate = "<tier>"`,
		                        and no other tier gives those cars.
		  retires = "YYYY-MM-DD" from 00:00 UTC that day the tier is retired: never sold and never
		                        handed out again. Crates players still hold can be opened. The cars of
		                        an exclusive tier leave the dealership the same moment, so the only
		                        ways left to get one are a trade and a trade-up inside its set.
		                        Leave it out and the tier never retires. Once a date is here and
		                        players can see it, never move it or remove it: they buy and trade
		                        on that promise. A tier with a Robux productId must also be taken
		                        off sale in Creator Hub that day (GarageService warns).
		  retiredGives = "<tier>" what a streak day or challenge that names this tier hands out
		                        once it has retired, so those rewards don't have to be edited that
		                        day. It must be a tier players already earn and that never retires
		                        (GarageService warns at startup otherwise).
		  paused = true         a temporary off switch (Landon 2026-12-10, "remove the greenlight case
		                        for right now"): the tier's card leaves the CRATES tab, it can't be
		                        bought or opened, a reward that names it gives its `retiredGives`, and
		                        its exclusive cars leave the dealership. Crates players already hold
		                        stay in their save, untouched, and open again once this is removed.
		                        Unlike `retires` it can be turned back on at any time. ]]
	Crates = {
		Order = { "GreenLight", "Commuter", "RushHour", "Turbo", "Gold" }, -- the season's crate is the first card
		Tiers = {
			Commuter = { label = "Commuter Crate", color = Color3.fromRGB(150, 164, 186),
				odds = { Common = 60, Uncommon = 28, Rare = 9, Epic = 2.4, Legendary = 0.6 } },
			RushHour = { label = "Rush Hour Crate", color = Color3.fromRGB(74, 160, 255), cashPrice = 400,
				odds = { Uncommon = 46, Rare = 39, Epic = 12, Legendary = 3 } },
			Turbo = { label = "Turbo Crate", color = Color3.fromRGB(190, 110, 255), cashPrice = 1000,
				odds = { Uncommon = 35, Rare = 42, Epic = 18, Legendary = 5 } },
			-- The top crate (Landon 2026-12-07: "make it worth Robux"): no Rares, Epic or Legendary only.
			Gold = { label = "Gold Crate", color = Color3.fromRGB(255, 190, 60), cashPrice = 2500,
				odds = { Epic = 75, Legendary = 25 } },
			-- Season 1's limited crate: the six Green Light cars and nothing else (25% / 25% / 17% /
			-- 17% / 12% / 4%). Sold for cash; its cars are also at the dealership (it was free on day 7
			-- of the daily rewards until 2026-12-07; `retiredGives` matters again if a reward names it). It has no end date
			-- yet: give it one (`retires`) when the season's end is decided, then add the next
			-- season's tier and cars.
			GreenLight = { label = "Green Light Crate", color = Color3.fromRGB(60, 220, 110), cashPrice = 750,
				exclusive = true, retiredGives = "RushHour",
				paused = true, -- off for now (Landon 2026-12-10); delete this line to bring it back
				odds = { Uncommon = 50, Rare = 34, Epic = 12, Legendary = 4 } },
		} :: { [string]: { label: string, color: Color3, productId: number?, cashPrice: number?, odds: { [string]: number },
			exclusive: boolean?, retires: string?, retiredGives: string?, paused: boolean? } },
		-- What scrapping a copy pays (Config.Collection.Copies), by rarity: a twentieth of its
		-- dealership price. (With Copies off: what a crate pays for a car you already own.)
		-- Kept well under every cash crate's price (GarageService warns at startup otherwise), so buying
		-- crates you can only get duplicates from never makes money.
		DuplicateCash = { Common = 50, Uncommon = 100, Rare = 200, Epic = 400, Legendary = 750 },
		-- Free crates for playing: the first after `First` seconds of total playtime, then one every `Every`.
		-- OFF since 2026-12-07 (Landon): a new player's first crate is the tutorial's
		-- (Config.Tutorial.Crate), and the daily free crate is the bonus for finishing all the daily
		-- challenges (Challenges.Daily.Bonus). With it on, it would hand a new player a second crate
		-- at 3 minutes, right after the tutorial's.
		Playtime = { Enabled = false, Tier = "Commuter", First = 180, Every = 1e9, DailyCap = 1 },
		OpenMax = 10, -- crates opened by one request
		OpenCooldown = 1.5, -- seconds between a player's open requests
		RevealSeconds = 5, -- how long the pull shows over the opener's car, for the cars around them
		RevealDistance = 90, -- studs
		MaxStoredReceipts = 50, -- newest crate purchase ids kept in the save, so a receipt is granted once
		StudioTestPurchases = true, -- in Studio only: a Robux tier without a productId can be "bought" for free, to test the flow
	},
	--[[ Challenges: `Count` of each pool are active per UTC day / week (weeks start Monday), the same
		for everyone. `stat` is one of honks, chats, rages (Rage Mode started), sabotages, spots (cars of other players
		you parked next to), crates (opened) or minutes (played). A reward is `cash` or a free crate
		tier. `id` is saved, so never reuse one for a different challenge.
		`Fixed` ones are on every day / week, before the `Count` picked from the pool.
		Since 2026-12-07 (Landon) each challenge pays cash, and the crate is the period's `Bonus`, paid
		once all of that day's / week's challenges (Fixed + Count) are done: ONE Commuter crate a day, ONE Rush Hour
		crate a week. `%d` in a bonus's text becomes that number. Keep every challenge free to do
		(no "open N crates": the free crate only comes after all of them), keep the pool bigger
		than Count, and keep the daily Fixed ones doable alone. Cash here plus the streak calendar is a daily player's ~$500-650 a day
		(Dealership's note). ]]
	Challenges = {
		Daily = {
			-- 3 a day: the 2 fixed ones (both doable alone, so a solo player can always get the crate)
			-- plus 1 picked from the pool, which needs another player in the server.
			-- "Go into Rage Mode" (d_rage, $40) left with the rage rework (2026-12-10): a Rage Mode takes
			-- about 25 minutes now, and far less for players with a mic, which must not decide who gets
			-- the daily crate. Its $40 went to "Play for 20 minutes", so a day pays the same.
			Count = 1,
			Fixed = {
				{ id = "d_honk", stat = "honks", goal = 25, text = "Honk 25 times", cash = 40 },
				{ id = "d_minutes", stat = "minutes", goal = 20, text = "Play for 20 minutes", cash = 80 },
			},
			Bonus = { id = "d_all", text = "Finish all %d daily challenges", crate = "Commuter" },
			-- "Land 2 sabotages" (d_sabotage) and the weekly "Land 15 sabotages" (w_sabotage) left the pools
			-- with the sabotage items (Config.Sabotage.ItemsEnabled, 2026-12-10). The `sabotages` stat
			-- still counts, for when powers bring challenges like them back.
			Pool = {
				{ id = "d_chat", stat = "chats", goal = 2, text = "Meet 2 chat partners", cash = 60 },
				{ id = "d_spot", stat = "spots", goal = 2, text = "Park next to 2 players' cars", cash = 60 },
			},
		},
		Weekly = {
			-- 3 a week: "Play for 2 hours" plus 2 picked from the pool.
			Count = 2,
			Fixed = {
				{ id = "w_minutes", stat = "minutes", goal = 120, text = "Play for 2 hours", cash = 200 },
			},
			Bonus = { id = "w_all", text = "Finish all %d weekly challenges", crate = "RushHour" },
			Pool = {
				{ id = "w_honk", stat = "honks", goal = 300, text = "Honk 300 times", cash = 200 },
				{ id = "w_chat", stat = "chats", goal = 10, text = "Meet 10 chat partners", cash = 300 },
				-- (w_rage was "8 times", from when a meter filled in two minutes: retired, never reuse the id.)
				{ id = "w_rage2", stat = "rages", goal = 2, text = "Go into Rage Mode 2 times", cash = 250 },
				{ id = "w_spot", stat = "spots", goal = 10, text = "Park next to 10 players' cars", cash = 250 },
			},
		},
	} :: { [string]: { Count: number, Bonus: { id: string, text: string, crate: string }?, Fixed: { { id: string, stat: string, goal: number, text: string, cash: number?, crate: string? } }?, Pool: { { id: string, stat: string, goal: number, text: string, cash: number?, crate: string? } } } },
	-- Parking next to another player's collection car: the first time you see a car it pays cash once,
	-- and every sighting (once per player and car per visit) counts for the "spots" challenges.
	Spot = {
		Range = 45, -- studs, about three lanes
		Seconds = 4, -- how long you have to stay that close
		Interval = 2, -- seconds between checks
		Cash = { Common = 5, Uncommon = 10, Rare = 20, Epic = 50, Legendary = 100 }, -- 💵 once per car
	},
	PlateDistance = 70, -- studs from which the plate over a car can be read
	-- The delivery: the full-screen moment a car becomes yours (client CarReveal). The light climbs one
	-- rarity at a time and stops at the car's own. Presentation only: the server has already granted the car.
	Reveal = {
		Enabled = true, -- false = the small in-book reveal and the "NEW CAR" popup
		IntroSeconds = 0.7, -- the silhouette on its turntable before the climb starts
		StepSeconds = 0.55, -- per rarity step of the climb (a Legendary climbs five)
		HoldSeconds = 0.6, -- extra beat on the last step, before the car is shown
		DuplicateStepSeconds = 0.18, -- a duplicate's climb is quick
		ButtonDelay = 0.9, -- DRIVE IT appears this long after the reveal, so a skip tap can't press it
		ConfettiRank = 4, -- confetti from this rarity rank up (4 = Epic), and for a car that completes a set
	},
	-- Real (mesh) car models (CarModels.luau lists them, Services/CarModelLoader prepares them).
	-- Enabled = false: every car uses its part-built body.
	Models = {
		Enabled = true,
		WaitSeconds = 4, -- a joining player's first car waits at most this long for the models to be ready
		MaxParts = 220, -- a model with more visible parts than this is not used (performance with many cars)
		MaxPartSize = 64, -- studs: bigger parts in a source are stands or baseplates, not car
		LengthSlack = 1.15, -- a model may be this much longer than the car's collision box,
		WidthSlack = 1.1, -- and this much wider, before it is scaled down further
		MinPaintShare = 0.12, -- the guessed bodywork must cover at least this share of the car to be repainted
		ShadowMinSize = 1.1, -- studs: smaller parts cast no shadow
		DefaultLength = 16, -- collision box for a key with no blueprint (not used by today's catalog)
		DefaultWidth = 6.2,
	},
}

-- 🚗 RIDE ALONG (RideService, RideController): ride as a passenger in a friend's car instead of
-- driving your own. Your own car is put away while you ride and comes back beside them when you
-- hop out. The driver drives (passengers can't send drive input); passengers honk, react, quick
-- chat and talk, and their honks and yelling help fill the DRIVER's rage meter (capped). The car
-- is one car in the jam: the driver is the one who gets matched, boxed in and sabotaged.
-- Enabled = false hides it. Needs the host script's RideIn support (RoadRageEvent attribute RideSupport).
-- OFF for the 20-player playtest (Landon 2026-12-10: "remove 2 people in the same car for the
-- playtest"). Off, the server never listens for ride requests or seats a lobby party, the lobby's
-- ride button, invite card, loading tip and phone tile are hidden. true brings it all back.
Config.Ride = {
	Enabled = false,
	-- Seats, driver included. A party is up to 4, so nothing seats more than MaxSeats.
	MaxSeats = 4,
	DefaultSeats = 4,
	-- CarCatalog bodies. A body that isn't listed seats DefaultSeats, so list every two-seater and
	-- single-cab truck when a body is added.
	SeatsByBody = {
		Buggy = 2, Coupe = 2, Muscle = 2, Blown = 2, Hotrod = 2, Rocket = 2, Super = 2, Rig = 2,
		Pickup = 3, Monster = 3, Tow = 3,
		Taxi = 4, Van = 4, Wagon = 4, Offroad = 4, Hatch = 4, Bus = 4, Limo = 4, Derby = 4, IceCream = 4,
		-- the 2026-12-03 expansion
		Bubble = 2, Trike = 2, Roadster = 2, Drift = 2, Widebody = 2, Hyper = 2, Track = 2, Grand = 2, Hover = 2,
		Tractor = 1, Garbage = 3, Mixer = 3, Dump = 3, Plow = 3, Armored = 2,
		Cruiser = 4, Ambulance = 4, FireTruck = 4, Camper = 4, Finner = 4, Kei = 4, Pod = 4, SixWheel = 4, LuxSuv = 4,
	},
	SeatsByCar = { Mini = 2, Sport = 2, Tank = 2, Truck = 3, Starter = 4 }, -- the original cars, by CarId
	-- Who can invite whom (outside the party lobby, where the party itself decides).
	FriendsOnly = true, -- invites only between Roblox friends or members of the same party
	InviteSeconds = 20, -- an invite expires after this
	InviteCooldown = 3, -- seconds between invites from one driver
	RehopCooldown = 20, -- seconds after hopping out before you can ride again
	-- No hop-in / hop-out teleports: someone already in the jam can only hop into a car this close
	-- along the road (lane distance), with no paid obstacle between, and not while sabotage is on them.
	InviteMaxGap = 120,
	SabotageLockSeconds = 30, -- can't hop in within this long of being sabotaged, or while someone holds revenge on you
	MaxInviteList = 8, -- friends listed under "+ PASSENGER"
	-- Car loss: the driver's car gone (exploded, swapped, left) for this long ends every ride in it.
	CarLostGrace = 1.5,
	-- Rewards: passengers don't get JamPay (they aren't in a car of their own), so they get a carpool
	-- drip of the same size (Config.JamPay.Cash per minute) in the add-on wallet. Only while the car moves in the jam with its driver at
	-- the wheel (not Auto Drive), and only for passengers the server saw playing lately (honks,
	-- reactions, yelling). Playtime crates count active time: a passenger counts as active on the same
	-- test (RideService.isPassengerActive, asked by JamPayService's garage activity check).
	PayEvery = 5,
	PayPerTick = 2,
	DriverBonusPerRider = 1,
	MaxCashPerMinute = 20, -- per player, passenger pay and driver bonus together (= Config.JamPay.Cash)
	PayMinSpeed = 10, -- studs/s: same "the car is moving" bar as the host's driving pay
	IdleSeconds = 120,
	-- Passenger honks and yelling go into the driver's rage meter at this share, capped per passenger.
	RageShare = 0.5,
	RageSharePerMinute = 20, -- most rage one passenger can add to the driver per minute
	PassengerHonksPerSecond = 2, -- the whole car's passenger honks share this (one horn)
	-- Reactions: emoji over the car for players near it (no text, so nothing to filter).
	Emotes = { "😂", "😡", "😱", "👍", "🔥", "🎉" }, -- all Emoji 6.0 or older
	EmoteCooldown = 2,
	EmoteSeconds = 2.5,
}

Config.Integration = {
	-- The host game's horn. Honks sent through this RemoteEvent with this action also count as
	-- Road Rage honks (NPC reactions + rage). Set HornRemoteName = "" to turn it off.
	HornRemoteName = "RoadRageEvent",
	HornAction = "horn",
}

Config.AutoDrive = {
	-- 🚗 AUTO DRIVE (AutoDriveService + AutoDriveController): your car crawls along with the jam by
	-- itself (stays in lane, matches the jam, keeps a gap) so you can talk. Any drive input takes the
	-- wheel back. Needs a server-simulated car (Road_Rage_V2's). Enabled = false hides it.
	Enabled = true,
	Key = Enum.KeyCode.Q, -- toggle (keyboard)
	GamepadKey = Enum.KeyCode.ButtonR3,
	MaxMinutes = 10, -- turns itself off after this, and stays off until you've driven yourself (no AFK cash)
	MaxSpeed = 24, -- studs/s, never faster (Config.Jam.CrawlMax)
	CrawlMargin = 2, -- may go this much over the jam's crawl speed where it is, to keep up with the car ahead
	StopGap = 5, -- studs of clear road kept to whatever is ahead (bumper to bumper)
	GapGain = 0.9, -- target speed = (gap - StopGap) * GapGain, so it eases in instead of braking hard
	EndMargin = 40, -- stops this far before the end of a road (open roads only: a loop has no end)
	PlanHz = 10, -- how often steering and speed are re-planned (the constraints are written every step)
	-- Steering (pure pursuit toward a point on the lane centre ahead)
	LookAhead = 10, -- studs
	LookAheadPerSpeed = 0.6, -- extra studs per stud/s of speed
	LookAheadMax = 24,
	SteerGain = 2.2,
	MaxYawRate = 1.85, -- rad/s, the host's own full-lock steering rate
	MinSteerFactor = 0.25, -- CarRig scales steering by speed; we keep a little at a crawl so it can straighten up at 2 studs/s
	WrongWayDegrees = 100, -- facing further off the lane than this: hand the wheel back
	-- Speed control and steering are CarRig's (Config.CarRig): we only hand it a target speed and yaw rate.
	HostStopSeconds = { Brake = 3, EMP = 5 }, -- CHAOS that stops a car, and for how long
	PauseCooldown = 8, -- one Brake / EMP pause per target per this many seconds (the host's protection window)
	HostAbilityRange = 180, -- studs: the host's CHAOS range, so a far-away fake ability packet can't pause anyone
	SpinSettle = 1, -- seconds after a spin before Auto Drive judges which way the car faces
	InputDeadzone = 0.05,
	-- What's ahead: box casts along the lane through these folders (Workspace.RoadRage or Workspace)
	SenseFolders = { "TrafficCars", "RageCars", "SurpriseRoadwork", "FreightTrain" },
	SenseRange = 45,
	SenseSegments = 3,
	SenseWidth = 0.6, -- fraction of a lane width
	SenseHeight = 3,
	-- Wedged: wanted to move but gained less than StuckDistance in StuckSeconds
	StuckSpeed = 3,
	StuckDistance = 3,
	StuckSeconds = 6,
}

Config.Controls = {
	Honk = Enum.KeyCode.H,
	Rage = Enum.KeyCode.R,
	Shop = Enum.KeyCode.B,
	GamepadHonk = Enum.KeyCode.ButtonX,
	GamepadRage = Enum.KeyCode.ButtonY,
	GamepadShop = Enum.KeyCode.DPadUp,
	QuickChat = Enum.KeyCode.G, -- opens the quick-chat panel; then 1-9 / 0 sends a line
	DriveAway = Enum.KeyCode.F,
	GamepadQuickChat = Enum.KeyCode.DPadLeft,
	GamepadDriveAway = Enum.KeyCode.DPadRight,
	Window = Enum.KeyCode.V, -- roll your window up / down
	PassSnack = Enum.KeyCode.Y, -- 🍩 to the nearest driver beside you
	Balloon = Enum.KeyCode.T, -- 💦 at the nearest driver beside you
	GamepadWindow = Enum.KeyCode.DPadDown,
	Seek = Enum.KeyCode.M, -- 🔍 looking to chat on / off (M for match)
	GamepadSeek = Enum.KeyCode.ButtonL3,
}

-- 📱 THE IN-CAR PHONE (PhoneService, PhoneController, content in PhoneCatalog; brief:
-- docs/PHONE_AND_FIRST_PERSON.md). Holding the phone never changes driving, input or the camera.
-- Step 1 is the Feed: the game offers you a ready-made post when something happens to you, NPC
-- drivers post in character, and posts get tap-only reactions. No player-typed text anywhere.
Config.Phone = {
	Enabled = true,
	Key = Enum.KeyCode.P,
	-- D-pad up is already the shop's (Controls.GamepadShop), so the phone gets the left bumper. While
	-- a "📸 Post this?" pops up beside the closed phone, the bumper posts it (one press, like a tap).
	GamepadKey = Enum.KeyCode.ButtonL1,

	-- Posts kept per server (the oldest go first) and sent to a phone that just started.
	MaxPosts = 60,
	SyncPosts = 40,
	PostCooldown = 6, -- seconds between one player's posts
	ActionsPerSecond = 6, -- every PhoneAction, per player (RateLimiter)
	ReactsPerSecond = 4, -- reaction taps, per player (RateLimiter)
	BlockReports = 4, -- "blocks" reports a phone may send per BlockReportSeconds (each new block walks every post)...
	BlockReportSeconds = 10, -- ...and the phone spaces its own reports BlockReportSeconds / BlockReports apart
	ReactionFlush = 0.5, -- seconds: new reaction counts go out to phones at most this often per post
	SyncCooldown = 5, -- seconds between "sync" requests from one phone

	-- Auto-drafts ("📸 Post this?"): one at a time per player, gone if ignored.
	DraftSeconds = 15,
	DraftGap = 10, -- seconds between drafts offered to one player, so the phone doesn't buzz nonstop
	-- Per kind of moment, seconds before the same player is offered that kind again.
	KindCooldown = { brakeCheck = 45, rageMode = 30, sabotaged = 20, sabotager = 40, splashed = 20, splasher = 40, roadside = 90 },
	DefaultKindCooldown = 30, -- for a kind of moment missing from KindCooldown
	CaptionMemory = 4, -- the last few captions of a moment aren't picked again
	BrakeCheckAhead = 45, -- studs ahead of the car to look for the NPC that brake checked you
	BrakeCheckWidth = 9, -- studs either side of the car's centreline
	BrakeCheckHeight = 12, -- studs above or below (an overpass isn't "ahead")
	RageVictimRange = 45, -- studs: NPC cars this close when Rage Mode starts are staged flying in the post
	EventRange = 220, -- studs from a roadside event's centre to be offered a post about it
	EventDraftDelay = 6, -- seconds into the event (so you've seen it first)

	-- NPC accounts (the DriverPersonalities cast). The feed is never empty on a quiet server.
	-- The city's accounts (shared/PhoneCityAccounts: the mayor candidate, Lawyer Larry, Honk Sports,
	-- the small random accounts...). They share the NPC timer below with the drivers' accounts.
	CityAccounts = {
		Enabled = true, -- false: only the drivers' accounts post, as before 2026-12-11
		Share = 0.65, -- of the timer's posts that come from a city account
		SeedPosts = 3, -- posted as the server starts, back-dated between the drivers' seed posts
	},
	NpcSeedPosts = 3, -- posted as the server starts...
	NpcSeedSpacing = { 50, 90 }, -- ...back-dated this many seconds apart
	NpcPostEvery = { 40, 80 }, -- seconds between NPC posts (random in this range)
	NpcBragChance = 0.5, -- after an NPC brake checks you, it posts about it...
	NpcBragDelay = { 4, 9 }, -- ...this many seconds later
	NpcFlungChance = 0.35, -- after your Rage Mode launches an NPC, it complains...
	NpcFlungDelay = { 6, 11 }, -- ...this many seconds later
	NpcMentionGap = 60, -- seconds between NPC posts that name the same player
	-- Seconds a player who was just named in a post stays out of other players' posts (they read
	-- "someone"), so nobody gets piled on by a run of posts about them.
	TagGap = 60,
	NpcReactChance = 0.6, -- chance each player post gets an NPC reaction...
	NpcReactDelay = { 4, 14 }, -- ...this many seconds after it's posted
	NpcReactsPerPost = 2,

	-- Notifications ("Jake 😂'd your post").
	HotAt = 5, -- reactions from players (NPCs don't count) that make a post "heating up 🔥" (told once)
	ActivityKept = 25, -- notifications listed in the phone's 🔔 tab
	BannerSeconds = 3.5, -- a notification banner beside the closed phone (every one also goes to the 🔔 list)
	BannersQueued = 3, -- banners waiting their turn; older ones only go to the 🔔 list
	ToastSeconds = 2.5, -- a short message inside the open phone
	PostRetrySeconds = 4, -- POST becomes tappable again if the server hasn't answered by then
	DeleteConfirmSeconds = 3, -- the second tap on 🗑️ Delete must come within this
	StillsPerFrame = 1, -- ViewportFrame stills built per frame (each is a few hundred parts)

	-- Looks: how each post is drawn (PhoneCatalog.Shots / Filters / Sets / Formats, picked by
	-- PhoneService.pickLook and stored in post.look, so every phone draws the same picture).
	LookMemory = 3, -- the last few published looks: a non-photo format used in them isn't picked again
	CardTextMax = 100, -- characters: honker and quote cards only take captions this short
	TeleFiller = 8, -- extra background cars in a telephoto shot (the "wall of brake lights")
	DroneFiller = 30, -- extra 2-part cars in a drone shot's grid of traffic
	MinStickerPx = 16, -- pixels: the smallest an emoji sticker draws (plus 5% of the still's height)
	FineDetailMinWidth = 120, -- pixels: narrower stills skip scanlines, grain and small HUD text
	TickerSeconds = 9, -- seconds for the news format's ticker to cross the picture once
	-- Compact feed on phones: the still is full width and the caption sits on a shade over its bottom.
	CompactStillRatio = 0.62, -- still height / width
	-- A phone's draft card (pinned in the feed, or the popup while the phone is closed): its still
	-- is shorter so the whole card stays inside the feed's ~146 px and the popup (top at y 44)
	-- ends above the revenge pill at y 214. Card = 80 px + still; 0.4 x 204 px gives a 161 px popup.
	CompactDraftStillRatio = 0.4,
	CompactShade = 0.32, -- fraction of the still's height the caption shade covers (stickers keep out)
	CompactCaptionSize = 12, -- text size of the caption on the shade (outlined, so it holds over a bright picture)

	-- How near the face the phone is held: the open phone (the flat one, and the handset and hand in
	-- first person, which cover the same rectangle) is drawn this many times its design size, from
	-- its own corner of the screen. Landon 2026-12-12: "hold their phone closer to their face so its
	-- more readable". 1 = the old size (250 x 440 design pixels on a computer). PhoneController keeps
	-- it between 1 and 1.5: past that the top runs off a 760-pixel-high screen.
	HoldZoom = 1.3,
	HoldZoomTouch = 1, -- phones and tablets: the phone sits between the wallet and AUTO, with no room to grow

	-- Typed text (2026-12-04, Landon's OK): an optional caption on your own post and flat comments on
	-- posts. Roblox's chat guidelines allow "comments or bulletin boards" outside TextChatService
	-- only while they stay player-editable text, not chat: filtered (TextService, broadcast), at most
	-- one submission per player per minute (server side, one gate shared by captions and comments),
	-- and no replies. Never lower Gap under 60 and never add replies, threads, @mentions or DMs here:
	-- that is chat and belongs on TextChatService (the Texts app, Config.Phone.Texts below).
	Text = {
		Enabled = true,
		Gap = 60, -- seconds between one player's submissions (caption or comment, one shared gate)
		Retry = 5, -- seconds instead, when nothing went out (the filter or a permission check failed)
		CaptionMax = 80, -- characters in a typed caption (about two lines on a phone card)
		CommentMax = 100, -- characters in a comment
		MaxComments = 20, -- comments one post takes; more are refused (never evicted)
		CommentsEach = 1, -- comments one player may leave on one post (deleting one doesn't refund it)
		CommentsShown = 2, -- comment preview lines under a card on computers (phones show 1)
		CaptionEditSeconds = 90, -- after posting, the author may add, change or clear the caption this long
		ComposeSeconds = 45, -- a draft whose caption box was opened lives this long (instead of DraftSeconds)
		TypeIdleSeconds = 15, -- a text box with no keystroke this long lets go (the driving keys come back)
		AnswerWait = 10, -- seconds a phone greys its boxes out after SEND while waiting for the server's answer
		StateCheckSeconds = 10, -- how often the server re-checks each phone's "can type" (a failed check heals)
	},

	-- Texts (Services/TextsService, Controllers/Phone/Texts; docs/PHONE_AND_FIRST_PERSON.md "Texts"):
	-- private messages between two players, as real chat on TextChatService. The server makes one
	-- private TextChannel per pair (SetDirectChatRequester, CanUsersDirectChatAsync first) and Roblox
	-- filters, delivers and draws every message (a TextChannelWindow inside the phone). Nothing here
	-- limits how fast messages go: that's Roblox's chat. These numbers only pace our own requests.
	Texts = {
		Enabled = true,
		MaxContacts = 30, -- people one player keeps in their contact list this session (oldest met go first)
		ContactScanSeconds = 2, -- how often the server notes who is next to whom (JamService neighbours)
		MaxThreads = 8, -- private chats one player has open at once; a new one closes their oldest
		OpensPerMinute = 10, -- "open a chat" requests per player per minute (each may ask Roblox)
		ListsPerTenSeconds = 6, -- contact list requests per player per 10 s
		ListRefreshSeconds = 5, -- the phone asks for the list again this often while it's showing
		CheckSeconds = 3, -- how often the server re-checks every open chat (blocks, tune out, lobby)
		DirectCacheSeconds = 300, -- a CanUsersDirectChatAsync answer is kept this long
		DirectRetrySeconds = 30, -- ...or this long when Roblox's call failed
		ChecksAtOnce = 4, -- background permission checks running at once (for the contact list)
		OpenWait = 10, -- seconds the phone shows "Opening..." before giving up on the server's answer
		HoldKeysInChat = true, -- an open chat takes W A S D and the arrows (Composer's guard) until you go back
	},
}

-- 📷 The phone's Camera app (shared/PhoneSnap, client Phone/Camera, PhoneService "snap"). A snap is
-- never a screenshot: the server writes down where the cars around you are and every phone rebuilds
-- the picture from that (the HonkGram still). The snap becomes a draft with the caption box open;
-- the words you add are the HonkGram typed caption (Config.Phone.Text: filtered, one a minute) and,
-- on a snap, they're drawn over the photo. Distances are studs in your car's frame (-Z the nose,
-- +X right); the stage scales sideways so a lane is 12 studs, like every HonkGram still.
Config.PhoneCamera = {
	Enabled = true,
	SnapGap = 4, -- seconds between one player's snaps (on top of the PhoneAction RateLimiter)
	DraftSeconds = 45, -- a snap waits this long for POST (the caption box makes it Text.ComposeSeconds)
	MaxCars = 6, -- fully built cars in a snap (the nearest in frame); each is ~90 parts on every phone
	MaxFiller = 10, -- further cars in frame, drawn as cheap boxy traffic
	MaxRise = 7, -- studs above or below your car: a car further up or down is on another road
	RoadHalfWidth = 24, -- stage studs either side of the centreline a car may stand (the drawn road)
	-- The drawn road runs from z RoadBehind (behind you) to RoadAhead (in front): cars past its ends
	-- would float on grass, so they're left out (Phone/Scenery's ROAD_LENGTH / ROAD_Z).
	RoadBehind = 135,
	RoadAhead = -600,
	StageLane = 12, -- stage studs between lane centres (Phone/Scenery's road)
	-- The back camera: the driver's eye, and where each aim looks (degrees, + turns left).
	Eye = Vector3.new(-1.1, 3.4, 0.4),
	Aims = { ahead = 0, left = 80, right = -80, behind = 180 } :: { [string]: number },
	AimOrder = { "ahead", "left", "right", "behind" },
	Pitch = -4, -- degrees the back camera looks down
	-- The selfie: held out of the driver's window in front of the car, looking back at it and the jam.
	SelfieFrom = Vector3.new(-5.5, 4.6, -11),
	SelfieTo = Vector3.new(0, 2.2, 1.5),
	-- Zoom: the shot's field of view and how far it looks for cars.
	Zooms = {
		x1 = { label = "1x", fov = 60, range = 110 },
		x2 = { label = "2x", fov = 32, range = 170 },
		x4 = { label = "4x", fov = 16, range = 260 },
	} :: { [string]: { label: string, fov: number, range: number } },
	ZoomOrder = { "x1", "x2", "x4" },
	Aspect = 1.8, -- widest picture a snap is drawn at (computers' cards); the in-frame test uses it
	-- The live viewfinder (client only): rebuilt this often from what this phone sees, with at most
	-- PreviewCars full cars (the posted snap uses MaxCars, measured on the server).
	PreviewSeconds = 0.8,
	PreviewCars = 4,
	-- The words on a snap: drawn over the photo in a band this far down it (0 top, 1 bottom).
	TextBandY = 0.42,
}

-- 🕹️ The phone's Arcade (Landon 2026-12-10; shared/ArcadeGames, Services/ArcadeService, client
-- Phone/Arcade; docs/PHONE_AND_FIRST_PERSON.md "Arcade"): short skill games on the in-car phone
-- that pay 🔩 Bolts from your score, like an arcade cabinet. Never a bet: Roblox's Community
-- Standards ban playable AND simulated gambling (read 2026-12-10), so every play is free, there is
-- no entry fee and no random prize, and only the score pays. The server replays each round from its
-- seed and the player's taps (ArcadeGames) and pays from ITS score, never the phone's. The game rules
-- below are whole numbers ("units" and ticks) because the phone and the server must get exactly the
-- same result; change them only between releases (a round started on old rules is replayed on new).
Config.Arcade = {
	Enabled = true,
	TickRate = 30, -- game ticks per second (a tap belongs to one tick)
	DailyBolts = 2000, -- the most the arcade pays one player per day (resets 00:00 UTC), before VIP's x2
	StartGap = 1.5, -- seconds between one player's rounds (start requests)
	MaxInputs = 900, -- taps one round may carry
	LateSlack = 3, -- seconds a round's ticks may run ahead of the server's clock (network, a slow phone)
	ExpireAfter = 60, -- a round finished later than its longest possible length plus this isn't paid
	Countdown = 3, -- "3, 2, 1" on the phone before a round starts (the server's clock check allows it)
	Order = { "Stack", "Dash" }, -- the games' cards in the app, top first
	Games = {
		-- 🏗️ Car Stacker: a car slides over the stack, tap to drop it; overhang is chopped off.
		Stack = {
			Name = "Car Stacker",
			Emoji = "🏗️",
			Blurb = "Drop each car on the one below. Overhang gets chopped!",
			Hint = "TAP TO DROP",
			Width = 1000, -- units across
			BaseWidth = 420, -- the first car (and the widest a car grows back to)
			StartSpeed = 12, -- units per tick
			SpeedPerLevel = 1,
			MaxSpeed = 36,
			Perfect = 12, -- units: a drop this close to the car below lands square (no chop)
			GrowAfter = 3, -- perfect drops in a row before each further perfect widens the car...
			Grow = 30, -- ...by this many units
			PerfectPoints = 1, -- extra points for a perfect drop (every car stacked is 1)
			MaxTicks = 2700, -- the longest round (90 s)
			BoltsPerPoint = 3, -- 150 at 50 points (about 30 cars with a few perfects)
			MaxBolts = 150, -- the most one round pays
		},
		-- 🏎️ Fast Lane: three lanes of oncoming traffic, tap left or right to dodge, grab 🔩.
		Dash = {
			Name = "Fast Lane",
			Emoji = "🏎️",
			Blurb = "The only lane that moves. Dodge left and right, grab the 🔩.",
			Hint = "TAP LEFT / RIGHT",
			Lanes = 3,
			Field = 1000, -- units from the top of the screen to the bottom
			CarLength = 110,
			PlayerFront = 830, -- y of the front of your car
			StartSpeed = 11, -- units per tick
			MaxSpeed = 30, -- under CarLength, so nothing passes through you between two ticks
			SpeedUpTicks = 120, -- +1 speed this often
			RowGap = 340, -- units between rows of traffic
			-- Chance (per mille) a row blocks two lanes instead of one: DoubleBase, plus DoublePerLevel
			-- for every point of speed gained, at most DoubleMax.
			DoubleBase = 250,
			DoublePerLevel = 30,
			DoubleMax = 800,
			BoltChance = 350, -- per mille: a 🔩 in one of the row's free lanes
			BoltPoints = 3, -- points for a 🔩 (every row passed is 1)
			MaxTicks = 2700, -- the longest round (90 s)
			BoltsPerPoint = 1.5, -- 150 at 100 points (about a minute without a hit)
			MaxBolts = 150,
		},
	},
}

-- First person (FirstPersonController, brief: docs/PHONE_AND_FIRST_PERSON.md section 1). A view and
-- nothing else: handling, speed and input never change. The phone asks for it while it's open, like
-- GTA's phone-while-driving. Distances are studs in the car's frame (-Z is the nose, +X the right).
Config.FirstPerson = {
	Enabled = true,
	WithPhone = true, -- opening the phone moves the camera into the seat (closing it glides back out)
	BlendIn = 0.35, -- seconds from the chase camera into the seat
	BlendOut = 0.3, -- seconds back out
	FieldOfView = 78, -- degrees (vertical), a little wider than the chase camera's 69-77
	FovPerSpeed = 0.04, -- extra degrees per stud/s of speed...
	MaxSpeedFov = 4, -- ...up to this many

	-- Where the driver's eyes are, worked out from each car's own parts (part-built and mesh bodies).
	-- The cab is found from its windscreen (the frontmost wide glass), so a long rear body (Tow, Mixer,
	-- IceCream) never puts the driver behind the cab: the eyes sit behind the windscreen, partway up
	-- the glass, HeadRoom under the roof above them and never below the hood line. Without any glass
	-- (an open buggy, a mesh car whose glass isn't named) they fall back to fractions of the body's box.
	HeadOffset = {
		Side = -0.2, -- fraction of the width (negative = left: the driver's side)
		-- Glass is a part made of Glass, see-through, or named with one of these words (and none of
		-- NotGlassNames: the frames and trims around the glass).
		GlassNames = { "glass", "window", "screen", "shield", "canopy", "cabin", "sunroof" },
		NotGlassNames = { "frame", "post", "rib", "spine", "tail", "line", "split", "lower", "trim", "pillar", "seal", "wiper" },
		ScreenMinWidth = 0.3, -- fraction of the width a glass part needs to count as the windscreen
		BehindScreen = 0.75, -- studs behind the windscreen's rear edge...
		MaxFromScreenFront = 1.9, -- ...but never more than this behind its front (a whole glass cabin)
		ScreenEyeFraction = 0.55, -- how far up the windscreen the eyes are
		MinAboveScreen = 0.25, -- studs above the windscreen's base, at least
		RoofAboveScreen = 0.3, -- a roof's bottom is at least this far above the windscreen's base
		HoodMinWidth = 0.3, -- fraction of the width: narrower parts ahead (scoops, lamps, mirrors) aren't the hood
		HoodSearchAbove = 0.5, -- studs above the eyes: higher parts ahead (a blower, a cab-over) aren't the hood
		MinAboveHood = 0.15, -- studs the eyes stay above the hood line
		HeadRoom = 0.4, -- studs kept between the eyes and the roof above them...
		MinHeadRoom = 0.15, -- ...or at least this, when the hood line pushes them up
		MinUp = 1.2, -- studs above the body's lowest point, whatever the roof says
		-- With no windscreen:
		Up = 0.75, -- fraction of the body's height above its lowest point
		Back = 0.05, -- fraction of the length behind the centre
		CeilingFrom = 0.6, -- only parts whose bottom is above this fraction of the height count as a roof...
		RoofMaxThickness = 0.25, -- ...and only opaque ones at most this fraction of the height thick
		NoScreenFront = 1, -- studs ahead of the eyes where the hood starts
	},
	-- Passengers (Config.Ride) look from the Seat RideService welded in; if it can't be found, from here.
	PassengerOffset = { Side = 0.2, Back = 0.05 },

	-- Head motion. Small on purpose: it's a phone call, not a roller coaster.
	LookAhead = 30, -- studs: the head aims at the road this far ahead along the curve the car is on
	MaxLookYaw = 14, -- degrees the head may turn into a bend
	LookDown = 3, -- degrees the eyes sit below level, so the hood shows
	TurnSmoothing = 6, -- 1/s: how fast the lean, look and wheel follow the car's turning
	OrientationSmoothing = 22, -- 1/s: damps physics jitter in the car's rotation (higher = stiffer)
	Lean = 0.12, -- head roll (radians) per rad/s of yaw rate, into the turn
	MaxLean = 5, -- degrees
	BobAmount = 0.03, -- studs of up-and-down at BobFullSpeed
	SwayAmount = 0.02, -- studs of side-to-side at BobFullSpeed
	BobFrequency = 1.6, -- bobs per second
	BobFullSpeed = 50, -- studs/s

	-- Your own car, hidden locally (LocalTransparencyModifier) where it would block the view: parts
	-- from the windscreen back that reach above eye height minus this fraction of the body's height
	-- (roof, pillars, windscreen, seats), and parts whose centre is more than HideBehind studs behind
	-- the eyes. Everything ahead of the windscreen (hood, fenders, a blower) stays, and so does a
	-- one-piece mesh shell the eyes sit inside (its faces are one-sided: from inside, its roof and
	-- pillars don't draw but its hood does). Hiding fades in between these points of the blend, as
	-- the camera passes the roof.
	HideAboveFraction = 0.06,
	HideBehind = 0.3,
	HideFadeStart = 0.35,
	HideFadeEnd = 0.8,
	RescanSeconds = 0.5, -- how often the car is re-checked for added or removed parts

	-- The cockpit only you see (built under the camera while first person shows). Positions are from
	-- the driver's eyes, so passengers see the same dashboard from their seat.
	Cockpit = {
		DashColor = Color3.fromRGB(28, 31, 40),
		DashDrop = 0.5, -- studs below the eyes (the top of the dash)
		DashDistance = 1.5, -- studs ahead of the eyes (its centre)
		DashDepth = 0.8,
		DashThickness = 0.28,
		DashWidth = 0.86, -- fraction of the body's width
		TrimHeight = 0.05, -- a strip of the car's paint along the dash's edge
		WheelColor = Color3.fromRGB(22, 24, 30),
		WheelRadius = 0.3,
		WheelThickness = 0.07,
		WheelDrop = 0.62, -- studs below the eyes (its centre)
		WheelDistance = 1.05,
		WheelTilt = 25, -- degrees the top leans away from you
		WheelSegments = 6, -- parts in the rim
		Wheelbase = 0.6, -- fraction of the length: turns the car's yaw rate into a steering angle
		SteeringRatio = 10, -- wheel turns per road-wheel turn
		MaxWheelTurn = 140, -- degrees
		MinSteerSpeed = 4, -- studs/s: below this the wheel reads the turn as if at this speed
		SpeedoMax = 100, -- studs/s at the end of the needle's sweep (Rage Mode reaches about 91)
		SpeedoSlow = Color3.fromRGB(56, 224, 138),
		SpeedoFast = Color3.fromRGB(255, 70, 64),
		MirrorAbove = 0.38, -- studs above the eyes, at the car's centreline
		MirrorDistance = 1.15,
		MirrorColor = Color3.fromRGB(20, 22, 28),
		MirrorGlass = Color3.fromRGB(150, 172, 190),
	},

	-- The hand holding the phone: a 3D forearm and hand under the 2D phone, so its thumb and fingers
	-- show at the phone's lower corners and the arm runs off the bottom of the screen. It's the hand
	-- on the phone's side of the screen: the left today (the phone is on the left on computers and
	-- phones), so the right hand stays on the wheel (Landon 2026-12-04).
	Hand = {
		Distance = 1.8, -- studs in front of the camera
		Tilt = 18, -- degrees the hand leans back (the phone is held up toward the face)
		Roll = 6, -- degrees, the top toward the screen's middle
		ForearmLength = 2.6,
		ForearmOut = 0.35, -- how far the forearm leans out to the hand's side (the left arm runs off the bottom-left)
		RaiseDrop = 2.6, -- studs below the phone it starts from (off screen) and lowers to on close
		BlendIn = 0.3, -- seconds to raise it
		BlendOut = 0.2, -- seconds to lower it
		SkinColor = Color3.fromRGB(204, 142, 105), -- when the character has no BodyColors
		SleeveColor = Color3.fromRGB(52, 64, 92), -- when the character wears a Shirt (its colour isn't readable)
	},

	-- The phone in your hand (Controllers/HeldPhone, Landon 2026-12-04): a 3D handset in the left hand
	-- with the phone's own UI on its screen (a SurfaceGui), sized so the screen covers exactly the
	-- rect the flat phone covers, so it reads the same. Only on this device. Distances are studs from
	-- the eyes along the view; sizes marked "w" are fractions of the screen's width.
	PhoneModel = {
		Enabled = true, -- false: the flat 2D phone with the hand under it, as before
		OnTouch = false, -- phones and tablets keep the flat phone (small taps; a SurfaceGui text box
		-- shows floating text on mobile, an open Roblox bug since 2024)
		-- Screens drawn flat over the handset instead (by PhoneController screen id). Texts: Roblox's
		-- TextChannelWindow is said to work in a SurfaceGui (2026-10-21), but moving one there at run
		-- time is unchecked: set Texts = false once a chat works on the handset in Studio.
		FlatScreens = { Texts = true, Arcade = true }, -- Arcade: a timing game wants taps that never cross a re-mount
		MinScreenPixels = 170, -- the phone narrower than this on screen stays flat (a SurfaceGui is softer)
		FlatHoldSeconds = 1, -- after going flat for a passing reason (gamepad, effect, blocked), stay flat this long

		-- Where it's held. Nearer than the windscreen and dash: taps on a SurfaceGui are raycast from
		-- the camera, and the car parts first person hides are still there. A check ray from the eyes
		-- to the screen moves it nearer when something is in the way (the picture doesn't change:
		-- the hand and the phone scale with the distance); blocked even at MinDistance = flat.
		Distance = 0.7,
		MinDistance = 0.55, -- the camera's near plane is 0.1 to 0.5 studs, by platform
		ClearMargin = 0.06, -- studs kept in front of anything a check ray hits
		GrowRate = 2, -- 1/s back out once the way is clear (nearer happens at once)
		CheckSeconds = 0.2,
		Tilt = 8, -- degrees the top leans back toward the face (more makes the screen smaller)
		Roll = 4, -- degrees, the top toward the screen's middle
		PoseRate = 12, -- 1/s: tilt, roll and sway fade out while the flat UI is drawn over the handset
		-- (so its rectangle lines up with the handset) and back in when the UI is on it

		-- The handset.
		Thickness = 0.08, -- w
		Rim = 0.025, -- w of body beyond the UI's own bezel on each side
		CornerRadius = 0.104, -- w, only if the phone frame has no UICorner (its corners are followed)
		GlassInset = 0.028, -- w: the dark glass sits inside the UI's bezel (seen while it lowers)
		BumpSize = 0.3, -- w, the camera bump on the back
		ScreenDepth = 0.1, -- studs: the invisible part the UI is drawn on (thin parts near the camera lose taps)
		BodyColor = Color3.fromRGB(18, 19, 24), -- the drivers you see hold the same phone (Config.DriverAvatar)
		GlassColor = Color3.fromRGB(8, 10, 14),
		BumpColor = Color3.fromRGB(34, 36, 44),
		ScreenColor = Color3.fromRGB(120, 200, 255), -- the screen's glow on your hand
		ScreenLight = 0.6, -- SurfaceLight brightness while the UI is on (0 = none)
		ScreenLightRange = 3,

		-- The SurfaceGui. CanvasSize = the 2D frame's design pixels x CanvasScale (sharper text; a
		-- UIScale undoes it, so the layout is the same). AlwaysOnTop: never hidden by the cockpit or
		-- shaded by world light (every ScreenGui still draws over it, so it goes flat under an Fx
		-- overlay; whether the night grade tints it is unchecked). If taps ever stop landing with it
		-- on, try false with LightInfluence 0 and Brightness about 1.5.
		CanvasScale = 2,
		AlwaysOnTop = true,
		LightInfluence = 0,
		Brightness = 1,

		-- Sway (the phone only, never the camera). Offsets are w.
		SwayPerYaw = 0.08, -- sideways per rad/s of yaw rate, out of the turn
		BumpKick = 0.04, -- w/s of downward kick per stud/s the car is thrown up
		MaxSway = 0.06,
		SwayStiffness = 60, -- 1/s^2
		SwayDamping = 11, -- 1/s (a touch under critical: one small settle)
		SwayRoll = 1, -- radians of roll per w of sideways sway
	},
}

-- Drivers you can see (DriverAvatarController, brief: docs/PHONE_AND_FIRST_PERSON.md). Every
-- device builds its own local copy of each nearby player's avatar and seats it in their car, hands
-- on the wheel; while that player's phone is open (Player attribute PhoneUp, set by PhoneService from
-- the PhoneAction "up") the left hand holds a phone (PhoneHand), the right goes to the top of the
-- wheel and the head tips down to the phone. Nothing here goes over the network but the phone's
-- up/down, and nothing changes on the server or on the real cars.
-- Distances are studs, angles degrees. Fractions of "seated height" are of the avatar's eye height
-- above its hips once scaled, so they fit any avatar size.
Config.DriverAvatar = {
	Enabled = true,
	Range = 220, -- studs from the camera: cars further away get no avatar...
	RangeSlack = 30, -- ...and one already shown goes only past Range + this (no flicker at the edge)
	MaxAvatars = 16, -- nearest first
	ScanSeconds = 0.5, -- how often cars, riders and distances are re-checked
	BuildsPerScan = 2, -- avatar copies built per scan (each is a clone of a whole character)
	RetrySeconds = 3, -- after a copy couldn't be built (no character yet, streamed out), try again after this
	AppearanceWait = 8, -- seconds to wait for a character's appearance before copying it anyway
	-- (such a copy is made again once the appearance loads)
	RestyleDelay = 1, -- seconds after clothing / accessories / body colours change before the copy is made again
	CabinCheckSeconds = 1, -- how often a car is re-measured for added or removed parts
	NearDistance = 80, -- studs: avatars further away than this...
	FarPoseSeconds = 0.2, -- ...update their pose only this often (they still move with the car every frame)

	-- Fitting the avatar into the cabin (Model:ScaleTo). Its eyes go where first person's eyes are
	-- (CarCabin), so the scale is what puts its hips HipAboveBottom studs above the body's lowest
	-- point, then smaller if its head would reach through the roof.
	HipAboveBottom = 1.0,
	MinScale = 0.35,
	MaxScale = 1.0, -- never bigger than the real avatar
	RoofClearance = 0.05, -- studs between the top of the head and the roof
	EyeAboveHeadCentre = 0.12, -- fraction of the head's height
	EyeAheadOfHeadCentre = 0.3, -- fraction of the head's depth
	RescaleTolerance = 0.03, -- a new car only rescales the copy when the fit changes by more than this
	HideHatsThroughRoof = true, -- accessories that would poke through the roof aren't drawn

	-- The seated pose (body-relative: pitch + lifts a limb forward).
	Recline = 8, -- the torso leans back
	HipPitch = 88, -- thighs forward from hanging straight down (Recline is taken off it)
	KneeBend = 82, -- lower legs back down (R15 only: R6 has no knees)
	LegSpread = 6, -- each thigh turns out by this
	ElbowOut = 0.5, -- elbows point down and this much out to the side (arm IK pole)
	ElbowBack = 0.35, -- ...and this much back

	-- Hands on the wheel. The wheel is placed from the copy's own arms, so the hands reach it at any
	-- scale: its centre ahead of and below the shoulders by fractions of the arm's length (shoulder
	-- to hand), its radius a fraction of half the shoulder width (at most 0.4 of the arm), tilted by
	-- Config.FirstPerson.Cockpit.WheelTilt; then it's moved in or out until every grip below is
	-- between GripMinReach and GripReach of the arm's length from its shoulder. Angles on the rim:
	-- 90 = top.
	WheelAheadOfReach = 0.72,
	WheelDropOfReach = 0.38,
	WheelRadiusOfShoulders = 0.8,
	GripReach = 0.92, -- the furthest a hand reaches, as a fraction of the arm (a little bend left in the elbow)
	GripMinReach = 0.5, -- the nearest (a two-bone arm folds this far)
	GripMinReachStraight = 0.9, -- an R6 arm can't bend: the rim stays between this and its full length
	LeftGrip = 150,
	RightGrip = 30,
	-- The hand left on the wheel while the other holds the phone, given for the right hand (just right
	-- of the top); a left hand on the wheel (PhoneHand = "Right") mirrors it to 180 - this.
	PhoneGrip = 85,
	ShowWheel = true, -- a small wheel part in front of other drivers (not when the body has its own)
	WheelColor = Color3.fromRGB(22, 24, 30),
	WheelThickness = 0.23, -- fraction of the wheel's radius
	-- Your own copy in first person holds first person's cockpit wheel instead (Config.FirstPerson.
	-- Cockpit: a fixed distance from the camera). When its arms can't reach that rim, the copy slides
	-- toward it (its head isn't drawn then), at most this far, settling at this rate (1/s).
	FirstPersonMaxShift = 1.2,
	FirstPersonShiftRate = 10,
	SteerPerYawRate = 1.6, -- wheel turn (radians) per rad/s of the car's yaw rate...
	MaxSteer = 70, -- ...up to this
	HeadYawPerSteer = 0.12, -- the head looks into the turn a little
	SteerSmoothing = 6, -- 1/s

	-- The phone in one hand, at chest height under the chin. Positions are fractions of seated height
	-- (eyes above hips) from the eyes; sizes are fractions of the head's height (a Roblox hand is
	-- about as wide as the whole head, so it's no yardstick for a phone).
	-- "Left" or "Right". Left (Landon 2026-12-04): the phone is on the left of the screen, so it's
	-- operated out of the left hand and the right stays on the wheel. Your own copy follows the side
	-- of the screen your phone is on (FirstPerson.phoneSide) once it has been open.
	PhoneHand = "Left",
	PhoneAhead = 0.24,
	PhoneBelow = 0.42,
	PhoneSide = 0.08, -- toward the phone hand's side (left of centre for the left hand)
	PhoneSize = Vector3.new(0.28, 0.5, 0.05),
	PhoneColor = Config.FirstPerson.PhoneModel.BodyColor, -- the same phone as the one in your hand
	ScreenColor = Config.FirstPerson.PhoneModel.ScreenColor, -- Neon, so it glows on their face at night
	HeadDown = 26, -- the head tips toward the phone
	BlendSeconds = 0.25, -- between the wheel and phone poses
	PhoneShowsAt = 0.35, -- blend point where the phone appears in the hand

	-- Passengers (Config.Ride): their copy sits in the cabin slot of their Seat's RideSeat (1 front
	-- passenger, mirroring the driver; 2 / 3 rear left / right), not at the Seat itself (RideService
	-- places Seats only to spread voices). Rear seats sit RearSeatPitch of the body's length behind the
	-- driver's eyes, but at least RearRoofMargin studs inside the end of the roof (CarCabin.seatEye).
	RearSeatPitch = 0.16,
	RearRoofMargin = 0.35,
	-- Hands in the lap: fractions of seated height from between the hips.
	LapAhead = 0.42,
	LapUp = 0.1,
	LapSide = 0.13,

	-- Your own copy. Inside first person its head and head accessories aren't drawn (the camera is
	-- there), and while the phone is open its phone arm (the left) isn't either (first person's own
	-- hand holds the phone): only the other hand (the right) on the cockpit wheel shows.
	HideHeadWithin = 1.6, -- studs from the camera to its eyes

	-- See-through glass: a car with a visible avatar has its glass drawn this transparent on this
	-- device only (LocalTransparencyModifier), so the drivers show. Lights are never changed.
	GlassSeeThrough = 0.45,
	NotGlassNames = { "light", "lamp", "beacon", "siren", "sign" },

	-- Phone up/down (PhoneController -> PhoneAction "up" -> PhoneService -> Player attribute PhoneUp).
	UpResendSeconds = 2, -- the phone re-sends its state when the attribute disagrees for this long
	UpRefreshSeconds = 30, -- and re-sends "up" this often while open...
	UpStaleSeconds = 90, -- ...so the server can drop a PhoneUp nobody refreshed for this long
	UpPerSecond = 2, -- "up" messages per player per second (RateLimiter)
	UpCheckSeconds = 1, -- how often the server clears PhoneUp for players in the lobby or without a car
}

Config.Cyclists = {
	-- NPC bicyclists in the jam (CyclistService). Smug lycra villains who ride the right-hand edge of
	-- a lane, past your mirror, faster than the jam, ringing their bell at you. Swerve into one and
	-- they ragdoll into the street (a comic tumble, no injuries), then vanish in a cartoon puff of
	-- smoke. Hitting one gives nothing: no score, no cash, no rage, by design (keeps the game's maturity
	-- rating low and it's not a reason to hunt them). The bell is what fills your rage meter.
	-- They never take a lane slot, so the traffic wall and jam don't see them.
	Enabled = true,
	MaxCyclists = 8, -- in the whole server at once
	NearRange = 150, -- studs along the jam: a player with no cyclist this close may get one...
	SpawnEvery = { 25, 50 }, -- ...this many seconds (random) after their last one
	SpawnBehind = { 70, 110 }, -- studs behind the player it starts, so it rides up and past them
	OwnLaneChance = 0.6, -- how often it rides the player's own lane (else a lane beside it)
	DespawnRange = 260, -- studs from the nearest player in the jam before it's removed
	MaxLife = 150, -- seconds, then it's removed once it's out of everyone's way
	Speed = { 11, 16 }, -- studs/s riding (the jam crawls slower; open traffic overtakes them)
	Accel = 6, -- studs/s²
	Lateral = 5.3, -- studs right of the lane centre (cars are 6 to 8 wide, so it just clears them)
	Sway = 0.4, -- studs of wobble
	-- It rides round a parked player car instead of into it (so a hit means you swerved into it):
	-- looking LookAhead studs ahead, it moves out onto the lane line, or waits behind ringing its
	-- bell, and only after WaitSeconds crosses to the lane's other edge.
	LookAhead = 12,
	WaitSeconds = 5, -- (after twice this with no way past at all, it rides on through as a ghost)
	AvoidMargin = 1.2, -- studs kept from a player car's bounding box when picking a way past
	SteerSpeed = 4, -- studs/s sideways...
	CrossSpeed = 3, -- ...and its top speed while more than 2 studs off its new line (so it doesn't clip a car's corner)
	StopAhead = 25, -- studs: stops behind roadwork, a train crossing or a paid convoy this close ahead

	-- Bell: rings at each player it rides past (or waits behind), at most once per BellCooldown each.
	BellRange = 16, -- studs (it waits about 14 behind a car it can't get past)
	BellCooldown = 20,
	RageFromBell = 4,
	BellBubbleSeconds = 1.6,
	-- What a knocked-over rider shouts (speech bubble, picked at random). Cartoon slapstick only.
	DownLines = { "💫 MY LEG!", "💫 OOF!", "💫 MY BIKE!", "💫 WHOA!", "💫 NOT AGAIN!" },

	-- Getting hit.
	HitMargin = 0.5, -- studs added round the car's bounding box
	MinHitSpeed = 4, -- studs/s the car itself must be moving toward the rider; slower and the rider just ghosts past
	CarCarry = 0.7, -- share of the car's velocity the rider takes
	Push = 28, -- studs/s thrown away from the car...
	Up = 26, -- ...and upward
	Spin = 9, -- rad/s of random tumble
	RagdollDensity = 0.35, -- light, so a limb never lifts a car
	DownSeconds = 2.5, -- lying in the street seeing stars...
	PoofSeconds = 0.6, -- ...then a puff of smoke swells while rider and bike fade out, and it's gone
	GraceSeconds = 3, -- a new cyclist can't be knocked down for this long after it starts
}

Config.Sounds = {
	-- Every id here is Roblox-licensed audio from the Creator Store (Pro Sound Effects and APM Music,
	-- which Roblox licenses for every experience) and was checked to load in Studio on 2026-12-07.
	-- Swap any of them for audio you own or other Roblox-licensed audio. "" = silent: the game still
	-- shows visual feedback for every sound. How loud each plays is Config.Audio.Volume.
	Horn = "rbxassetid://9113019382", -- a car horn honk (pitched per car by the CUSTOMIZE horn)
	ClownHorn = "rbxassetid://9125994570", -- squeaky toy honk (the Clown Horn sabotage)
	Siren = "rbxassetid://9119160209", -- siren blat, looped while your 🚨 Siren runs
	TrainHorn = "rbxassetid://9120249206",
	Thunder = "rbxassetid://9120016037", -- storms (WorldController)
	Rain = "rbxassetid://9118029218", -- a loop while it rains
	Moo = "rbxassetid://9113626093", -- the cow roadside event (it also says MOO! in a speech bubble)
	RevealRise = "rbxassetid://9126073001", -- the delivery: each step of the rarity climb (played a little higher each time)
	RevealHit = "rbxassetid://9116394545", -- the delivery: the car is shown
	RevealBig = "rbxassetid://9114898840", -- the delivery: an Epic or Legendary is shown (kazoo fanfare)
	Bell = "rbxassetid://9125390319", -- a cyclist's bell (it also shows a 🔔 speech bubble)

	-- Rage (SoundController, from the Effect remote)
	RageReady = "rbxassetid://9117297453", -- the meter is full
	RageMode = "rbxassetid://9116303194", -- Rage Mode starts (a roar)
	-- Sabotage and jam effects on you (SoundController plays the Effect / JamEvent of the same name)
	Sabotaged = "rbxassetid://9119198140", -- slide whistle: someone got you
	Mud = "rbxassetid://9125703162",
	Splash = "rbxassetid://9120497292", -- 💦 a water balloon landed on you
	Toss = "rbxassetid://9126229255", -- something thrown out of a window near you
	Snack = "rbxassetid://9113734494", -- 🍩 crunch
	Spinout = "rbxassetid://9113661328", -- Oil Slick tyre screech
	FlatTire = "rbxassetid://9113263649",
	EMP = "rbxassetid://9114277757",
	Launch = "rbxassetid://9118592471",
	Nitro = "rbxassetid://9126009951",
	Brights = "rbxassetid://9119717523", -- High Beams: the click of the switch
	FlipCam = "rbxassetid://9119197920",
	NukeWarning = "rbxassetid://9119663098", -- klaxon
	Swap = "rbxassetid://9116385087", -- Car Swap, Airlift
	DriveAway = "rbxassetid://9126104015", -- tyre chirp
	Standstill = "rbxassetid://9116625799", -- 🚨 fender bender ahead
	StandstillOver = "rbxassetid://9113138088", -- the honk chorus cleared it
	MatchFound = "rbxassetid://9126073318",
	NewNeighbor = "rbxassetid://9126076030",
	Notify = "rbxassetid://9126073026", -- toasts, invites
	-- Interface
	Click = "rbxassetid://9119717529", -- any button
	Buy = "rbxassetid://9113728049", -- cash register
	Error = "rbxassetid://9113085665", -- a buy that didn't go through
	BombTick = "rbxassetid://9119717529", -- 💣 each tick of a lit bomb (the button click, pitched up; swap for a real tick)
	OilDrop = "rbxassetid://9120497292", -- 🛢️ a puddle hits the road (the water balloon splash)
	OilCannon = "rbxassetid://9118592471", -- 🛢️ the Oil Cannon fires (the Launch sound for now; swap for a real cannon thump)
	-- The 📱 phone coming up (P, the button, a text notification) and going down: a real phone's side
	-- button. These recordings are quiet, so Config.Audio.Volume plays them above 1.
	PhoneOpen = "rbxassetid://9125434359", -- Cell Phone Volume Button Pressing Double Click
	PhoneClose = "rbxassetid://9113749656", -- Cell Phone Pressing Buttons Double Clicks 19
	-- Ambience around your car (SoundController)
	TrafficBed = "rbxassetid://9114804192", -- highway pass-bys, a quiet loop while you're on the road
	CityHorns = { "rbxassetid://9113211434", "rbxassetid://9117090951" }, -- impatient horns from NPC cars near you
	-- Cars (CarSoundController and CyclistService)
	Crash = "rbxassetid://9116546326", -- Metal Crash 2: your car (or one near you) slams into something
	Bump = "rbxassetid://9116673678", -- Metal Impact Heavy Clunking 1: a small knock
	-- A knocked-over cyclist: a cartoon slide whistle (the "MY LEG!" joke is a speech bubble, not a
	-- voice: cartoonish only, no pain sounds, no reward sting) and the bike clattering down.
	CyclistHit = "rbxassetid://1836360707", -- APM "Fast Slide Down"
	BikeCrash = { "rbxassetid://9113439352", "rbxassetid://9113439471" }, -- Bike Skids Metal Impact 5 / 6
}

Config.Audio = {
	-- 🔊 SOUND (SoundController, SettingsService, shared Sfx). Every sound plays in one of four
	-- SoundGroups in SoundService.RoadRageAudio, and each player sets their own volumes in the SOUND
	-- menu tile (saved with their profile). The server only stores the numbers; nothing is recorded.
	Enabled = true,
	MuteKey = Enum.KeyCode.K, -- mute / unmute everything (keyboard)
	-- A new player's settings. 0..1 each; `musicOn` = false turns the radio off.
	Defaults = { master = 0.8, effects = 1, ambience = 0.7, music = 0.45, interface = 0.6, musicOn = true, muted = false },
	SaveDelay = 3, -- seconds after the last slider move before the settings are sent to be saved
	-- How loud each Config.Sounds key plays (Sound.Volume, before the player's group volume). 0.5 if missing.
	Volume = {
		Horn = 0.8, ClownHorn = 0.9, Siren = 0.35, TrainHorn = 0.6, Thunder = 0.7, Rain = 0.5,
		RevealRise = 0.5, RevealHit = 0.7, RevealBig = 0.7, Bell = 0.6, Moo = 0.7,
		RageReady = 0.6, RageMode = 0.8, Sabotaged = 0.6, NukeWarning = 0.6, Standstill = 0.45,
		StandstillOver = 0.7, Click = 0.35, Buy = 0.5, Error = 0.4, Notify = 0.35, PhoneOpen = 1.8, PhoneClose = 1.6,
		TrafficBed = 0.18, CityHorns = 0.35, Crash = 0.8, Bump = 0.5, CyclistHit = 1, BikeCrash = 0.6,
	},
	-- Which group each key plays in ("effects" if missing).
	Group = {
		Thunder = "ambience", Rain = "ambience", TrainHorn = "ambience", Moo = "ambience", Bell = "ambience",
		TrafficBed = "ambience", CityHorns = "ambience",
		Click = "interface", Buy = "interface", Error = "interface", Notify = "interface",
		PhoneOpen = "interface", PhoneClose = "interface",
	},
	-- Ambience while you drive (not in the lobby).
	TrafficBedOnRoadOnly = true,
	CityHornGap = { 7, 18 }, -- seconds between impatient NPC horns...
	CityHornRadius = 140, -- ...from an NPC car this close to you (nothing plays if none is)
	ClickGap = 0.06, -- seconds; a burst of button events plays one click
	-- Server events -> Config.Sounds key, played on this device by SoundController. (The 🚨 Siren
	-- plays its own loop in EffectsController, and horns play on the car itself from the server.)
	On = {
		Effect = {
			RageReady = "RageReady", RageMode = "RageMode", Sabotaged = "Sabotaged",
			Mud = "Mud", Splash = "Splash", Spinout = "Spinout", FlatTire = "FlatTire", EMP = "EMP",
			Launch = "Launch", Nitro = "Nitro", Brights = "Brights", FlipCam = "FlipCam",
			NukeWarning = "NukeWarning", Swap = "Swap", Helicopter = "Swap", DriveAway = "DriveAway",
			BrakeChecked = "Spinout", Toast = "Notify",
		},
		JamEvent = {
			Standstill = "Standstill", StandstillOver = "StandstillOver", MatchFound = "MatchFound",
			MatchTogether = "MatchFound", NewNeighbor = "NewNeighbor", Snack = "Snack", Toss = "Toss",
			Bounced = "Splash", Joined = "Notify", Buddy = "Buy",
		},
		LobbyEvent = { Invite = "Notify" },
		RideEvent = { Invite = "Notify" },
	},
	-- 🚗 Engines (CarSoundController): a looping engine on your car and the nearest players' cars.
	-- Pitch = idlePitch at a standstill up to topPitch at the car's top speed, plus `rev` while the
	-- engine is under load (your throttle; for other cars, how fast they speed up).
	Engine = {
		Enabled = true,
		MaxCars = 4, -- yours plus the 3 closest
		Range = 160, -- studs; farther cars get no engine
		RefreshSeconds = 0.5,
		DefaultTopSpeed = 80, -- studs/s, for a car the catalog doesn't know
		LoadAccel = 12, -- studs/s² of speeding up that counts as full load for someone else's car
		LoadUp = 10, -- per second: how fast the revs rise...
		LoadDown = 4, -- ...and fall back
		IdleShare = 0.45, -- volume at idle as a share of full
		OthersShare = 0.6, -- other players' engines, relative to your own
		LobbyShare = 0.35, -- engines in the party lobby's garage bay, which stays quiet
	},
	-- Which engine a car has: body style first (trucks rumble, sci-fi cars whine), then rarity, so
	-- better cars sound better. Unknown cars (the host's originals) get EngineDefault.
	EngineDefault = "Small",
	-- Set directly by car id: the host's original cars (ReplicatedStorage.RoadRageConfig.Cars).
	EngineById = { Sport = "Sport", Truck = "Diesel", Tank = "Diesel" },
	EngineByRarity = { Common = "Small", Uncommon = "Small", Rare = "Sport", Epic = "V8", Legendary = "Super" },
	EngineByBody = {
		Bus = "Diesel", Rig = "Diesel", Dump = "Diesel", Mixer = "Diesel", Garbage = "Diesel", FireTruck = "Diesel",
		Plow = "Diesel", Tractor = "Diesel", Armored = "Diesel", SixWheel = "Diesel", Tow = "Diesel", Camper = "Diesel",
		Muscle = "V8", Hotrod = "V8", Derby = "V8", Monster = "V8",
		Super = "Super", Hyper = "Super",
		Hover = "Electric", Pod = "Electric", Rocket = "Electric",
	},
	-- Engine loops: id (Roblox-licensed), volume, and the pitch range (PlaybackSpeed). Roblox's licensed
	-- library has one steady engine recording (PSE "1983 Ford Mustang Car 2", 9112977202; the rest are
	-- drive-bys and starts), so the petrol classes share it and differ in pitch, rev and loudness.
	-- Swap in our own uploads per class later. Electric is PSE "Motor Whine Electric 8". Checked to
	-- load 2026-12-07.
	Engines = {
		Small = { id = "rbxassetid://9112977202", volume = 0.3, idlePitch = 0.9, topPitch = 1.7, rev = 0.25 },
		Sport = { id = "rbxassetid://9112977202", volume = 0.4, idlePitch = 0.8, topPitch = 1.6, rev = 0.3 },
		V8 = { id = "rbxassetid://9112977202", volume = 0.5, idlePitch = 0.65, topPitch = 1.35, rev = 0.3 },
		Super = { id = "rbxassetid://9112977202", volume = 0.5, idlePitch = 0.75, topPitch = 1.9, rev = 0.35 },
		Diesel = { id = "rbxassetid://9112977202", volume = 0.5, idlePitch = 0.5, topPitch = 0.95, rev = 0.2 },
		Electric = { id = "rbxassetid://9116980190", volume = 0.3, idlePitch = 0.7, topPitch = 1.8, rev = 0.2 },
	},
	-- 💥 Crashes (CarSoundController): a car that loses MinDrop studs/s of speed within Window seconds,
	-- decelerating harder than MinDecel studs/s² (braking tops out near Config.CarRig.MaxAccel = 150),
	-- hit something. BigDrop and up is a crash, less is a bump.
	-- The deceleration counts from the first moment of the peak speed (replicated velocity arrives in
	-- steps). Only flat speed counts. A car more than TeleportStuds from where its velocity put it was
	-- placed, not crashed, and is left alone for QuietSeconds (as is a car that just spawned).
	Crash = { Window = 0.2, MinDrop = 12, MinDecel = 260, BigDrop = 30, Cooldown = 0.6, TeleportStuds = 6, QuietSeconds = 0.6 },
	-- 📻 Music. Roblox-licensed APM tracks, checked to load 2026-12-07. The lobby plays its own
	-- track; the jam shuffles the radio. Rage Mode turns the radio down so the roar lands.
	Music = {
		Lobby = { "rbxassetid://9046862941" }, -- Sunset Chill (Bed Version)
		Jam = {
			"rbxassetid://1847195711", -- Driving My Car
			"rbxassetid://1840434670", -- Funky (A)
			"rbxassetid://9048510043", -- Neon Sky
			"rbxassetid://9038367768", -- Funky Disco Beats
		},
		TrackVolume = 0.5,
		LobbyVolume = 0.2, -- the garage bay stays quiet (a soft bed while you gather the party)
		FadeSeconds = 2,
		RageDuck = 0.35, -- music volume multiplier during Rage Mode
	},
}

-- Screen scaling for every HUD layer (UI.canvas in src/client/Controllers/UI.luau). Screens are
-- designed at DesignHeight design pixels tall (TouchDesignHeight on phones, whose layout already
-- uses bigger buttons) and scaled to the real screen within MinScale..MaxScale.
Config.UI = {
	DesignHeight = 760,
	TouchDesignHeight = 400,
	MinScale = 0.72,
	MaxScale = 1.3,
}

-- The loading screen (ReplicatedFirst `RoadRage.LoadingScreen`, tips in shared `LoadingTips`). It
-- covers the world being built, the traffic filling in, your car parking in the lobby and the
-- garage's lighting, and goes once those are done. It shows before this module has arrived, so the script keeps its own copy of
-- the time limits until it can read these; whatever happens, it never stays past MaxWait.
Config.Loading = {
	Enabled = true, -- false: the screen goes as soon as the game has loaded
	MaxWait = 45, -- seconds: the screen always goes after this, ready or not
	SkipAfter = 0, -- seconds before SKIP appears (Landon 2026-12-10: from the start; it shows the game as it is)
	MinShow = 2.5, -- seconds it stays at least, so it never just flickers
	TrafficCars = 12, -- NPC cars on the map before the traffic counts as ready...
	TrafficWait = 8, -- ...or seconds waited for them (a quiet test map may have none)
	LobbyWait = 6, -- seconds to wait for the lobby camera once your car is there
	LightsWait = 10, -- seconds at most for the sky and your garage's textures and lights
	SettleTime = 2, -- seconds the camera sits on the garage under the screen, so its lights catch up
	TipSeconds = 5, -- each tip shows this long
	FadeTime = 0.6,
}

Config.Customize = {
	-- 🎨 CUSTOMIZE (CustomizeService, CustomizeController, shared CarMods; design in docs/CUSTOMIZE.md):
	-- paint, finish, stripes, rims, trim, window tint, underglow, horn and three tuning upgrades,
	-- bought PER CAR with cash. A new car starts stock, so the money a player has sunk into one car is
	-- what keeps them in it. Everything is cash (no Robux, nothing random), every option shows its
	-- price, and owned options swap back and forth for free. Enabled = false hides the button and
	-- leaves every car stock.
	Enabled = true,
	ConfirmOver = 5000, -- buys of this much or more take two taps (a slip can't spend $12,000)
	SaveEvery = 60, -- seconds between saves of equipped options (purchases save at once)
	-- Tuning never makes a crate car faster than this (studs/s). The fastest crate car is 105 and the
	-- game-pass cars start at 108, so a pass car stays the fastest car in the game and a tuned car
	-- never beats one. Pass cars still get the acceleration and grip upgrades.
	SpeedCap = 106,

	-- The slots, in the order the panel shows them. `kind`:
	--   paint   colour of the bodywork        finish  material of the bodywork (paint parts)
	--   accent  stripes and second colour     rim     wheel rims        trim  chrome trim
	--   tint    window glass                  glow    neon underglow    horn  the honk
	--   tune    an upgrade bought in order (level 2 needs level 1); equipping a lower level is free
	-- Every option: id (stable after release: it is what the save holds), label, price.
	Slots = {
		{ id = "paint", label = "Paint", icon = "🎨", kind = "paint", options = {
			{ id = "white", label = "Arctic White", price = 600, color = Color3.fromRGB(240, 240, 236) },
			{ id = "black", label = "Midnight Black", price = 600, color = Color3.fromRGB(24, 26, 32) },
			{ id = "silver", label = "Silver", price = 600, color = Color3.fromRGB(176, 184, 194) },
			{ id = "graphite", label = "Graphite", price = 600, color = Color3.fromRGB(72, 78, 88) },
			{ id = "red", label = "Rage Red", price = 900, color = Color3.fromRGB(214, 34, 40) },
			{ id = "orange", label = "Traffic Cone", price = 900, color = Color3.fromRGB(255, 122, 26) },
			{ id = "yellow", label = "Taxi Yellow", price = 900, color = Color3.fromRGB(255, 200, 30) },
			{ id = "lime", label = "Hi-Vis Lime", price = 1200, color = Color3.fromRGB(150, 230, 40) },
			{ id = "green", label = "Racing Green", price = 900, color = Color3.fromRGB(20, 92, 56) },
			{ id = "teal", label = "Lagoon", price = 1200, color = Color3.fromRGB(20, 170, 160) },
			{ id = "blue", label = "Police Blue", price = 900, color = Color3.fromRGB(30, 80, 200) },
			{ id = "sky", label = "Sky Blue", price = 1200, color = Color3.fromRGB(90, 180, 255) },
			{ id = "purple", label = "Grape Soda", price = 1200, color = Color3.fromRGB(120, 50, 200) },
			{ id = "pink", label = "Bubblegum", price = 1500, color = Color3.fromRGB(255, 110, 190) },
			{ id = "maroon", label = "Merlot", price = 1500, color = Color3.fromRGB(110, 20, 36) },
			{ id = "sand", label = "Desert Sand", price = 1500, color = Color3.fromRGB(214, 186, 130) },
			{ id = "olive", label = "Army Surplus", price = 1500, color = Color3.fromRGB(96, 104, 52) },
			{ id = "gold", label = "Champagne", price = 2500, color = Color3.fromRGB(226, 196, 120) },
		} },
		{ id = "finish", label = "Finish", icon = "✨", kind = "finish", options = {
			-- `finish` names an entry of CarBody's finishes (material + reflectance).
			{ id = "gloss", label = "Gloss", price = 500, finish = "Gloss" },
			{ id = "matte", label = "Matte", price = 1500, finish = "Matte" },
			{ id = "metallic", label = "Metallic", price = 2500, finish = "Metallic" },
			{ id = "pearl", label = "Pearl", price = 4000, finish = "Pearl" },
			{ id = "chrome", label = "Mirror Chrome", price = 9000, finish = "Chrome", pass = "ProPaint" },
			{ id = "gold", label = "Solid Gold", price = 14000, finish = "Gold", pass = "ProPaint" },
		} },
		{ id = "accent", label = "Stripes", icon = "🏁", kind = "accent", options = {
			{ id = "white", label = "White", price = 700, color = Color3.fromRGB(244, 241, 230) },
			{ id = "black", label = "Black", price = 700, color = Color3.fromRGB(26, 28, 34) },
			{ id = "red", label = "Red", price = 700, color = Color3.fromRGB(220, 40, 44) },
			{ id = "orange", label = "Orange", price = 700, color = Color3.fromRGB(255, 130, 30) },
			{ id = "yellow", label = "Yellow", price = 700, color = Color3.fromRGB(255, 206, 40) },
			{ id = "blue", label = "Blue", price = 700, color = Color3.fromRGB(40, 110, 230) },
			{ id = "cyan", label = "Cyan", price = 1000, color = Color3.fromRGB(40, 220, 240) },
			{ id = "pink", label = "Hot Pink", price = 1000, color = Color3.fromRGB(255, 70, 170) },
			{ id = "gold", label = "Gold Leaf", price = 2000, color = Color3.fromRGB(230, 184, 70) },
		} },
		{ id = "rims", label = "Rims", icon = "⚙️", kind = "rim", options = {
			{ id = "black", label = "Gloss Black", price = 1000, color = Color3.fromRGB(28, 30, 36), reflectance = 0.15 },
			{ id = "white", label = "White", price = 1000, color = Color3.fromRGB(240, 240, 240), reflectance = 0.1 },
			{ id = "gunmetal", label = "Gunmetal", price = 1200, color = Color3.fromRGB(84, 90, 100), reflectance = 0.3 },
			{ id = "bronze", label = "Bronze", price = 1800, color = Color3.fromRGB(150, 100, 50), reflectance = 0.3 },
			{ id = "red", label = "Candy Red", price = 1800, color = Color3.fromRGB(210, 30, 40), reflectance = 0.25 },
			{ id = "blue", label = "Electric Blue", price = 1800, color = Color3.fromRGB(30, 120, 255), reflectance = 0.25 },
			{ id = "chrome", label = "Mirror Chrome", price = 3000, color = Color3.fromRGB(230, 236, 242), reflectance = 0.6 },
			{ id = "gold", label = "Gold", price = 4500, color = Color3.fromRGB(232, 186, 60), reflectance = 0.45 },
		} },
		{ id = "trim", label = "Trim", icon = "🔩", kind = "trim", options = {
			{ id = "blackout", label = "Blackout", price = 1500, color = Color3.fromRGB(30, 32, 38), reflectance = 0.1 },
			{ id = "body", label = "Body Colour", price = 2000, bodyColor = true, reflectance = 0.1 },
			{ id = "gold", label = "Gold", price = 4000, color = Color3.fromRGB(232, 186, 60), reflectance = 0.45 },
		} },
		{ id = "tint", label = "Windows", icon = "🕶️", kind = "tint", options = {
			{ id = "clear", label = "Clear", price = 500, color = Color3.fromRGB(150, 190, 210), transparency = 0.35 },
			{ id = "dark", label = "Dark Tint", price = 900, color = Color3.fromRGB(14, 18, 24), transparency = 0.05 },
			{ id = "limo", label = "Limo Black", price = 1500, color = Color3.fromRGB(4, 4, 6), transparency = 0 },
			{ id = "blue", label = "Blue Mirror", price = 1500, color = Color3.fromRGB(40, 90, 170), transparency = 0.1, reflectance = 0.4 },
			{ id = "amber", label = "Amber", price = 1500, color = Color3.fromRGB(190, 110, 20), transparency = 0.15 },
		} },
		{ id = "glow", label = "Underglow", icon = "💡", kind = "glow", options = {
			-- Epic and Legendary cars come with one; this recolours it, and gives every other car one.
			{ id = "blue", label = "Blue", price = 4000, color = Color3.fromRGB(40, 120, 255) },
			{ id = "red", label = "Red", price = 4000, color = Color3.fromRGB(255, 40, 50) },
			{ id = "green", label = "Green", price = 4000, color = Color3.fromRGB(40, 255, 110) },
			{ id = "purple", label = "Purple", price = 4000, color = Color3.fromRGB(170, 60, 255) },
			{ id = "pink", label = "Pink", price = 4000, color = Color3.fromRGB(255, 70, 200) },
			{ id = "white", label = "White", price = 4000, color = Color3.fromRGB(235, 245, 255) },
			{ id = "orange", label = "Orange", price = 4000, color = Color3.fromRGB(255, 140, 30) },
			{ id = "rainbow", label = "Rainbow", price = 9000, color = Color3.fromRGB(255, 60, 60), rainbow = true, pass = "ProPaint" },
		} },
		{ id = "horn", label = "Horn", icon = "📯", kind = "horn", options = {
			-- What the honk bubble over the car says (everyone sees it, sound on or off), and the
			-- pitch of Config.Sounds.Horn when one is set. Stock is "📯 HONK!".
			{ id = "beep", label = "Beep Beep", price = 1500, text = "BEEP BEEP!", color = Color3.fromRGB(120, 220, 255), pitch = 1.5 },
			{ id = "truck", label = "Big Rig", price = 2000, text = "🚚 BWAAAMP", color = Color3.fromRGB(255, 160, 60), pitch = 0.6 },
			{ id = "air", label = "Air Horn", price = 2500, text = "📢 BRRRAAP!", color = Color3.fromRGB(255, 90, 80), pitch = 0.85 },
			{ id = "duck", label = "Rubber Duck", price = 3000, text = "🦆 QUACK!", color = Color3.fromRGB(255, 220, 60), pitch = 1.8 },
			{ id = "ahooga", label = "Ahooga", price = 3500, text = "AHOOO-GA!", color = Color3.fromRGB(200, 255, 120), pitch = 0.75 },
			{ id = "tune", label = "Party Tune", price = 5000, text = "🎺 DA-DA-DA-DAAA", color = Color3.fromRGB(255, 120, 230), pitch = 1.2 },
		} },
		{ id = "engine", label = "Engine", icon = "🔥", kind = "tune", options = {
			-- speed: studs/s added to top speed, never past SpeedCap.
			{ id = "1", label = "Stage 1", price = 3000, speed = 2 },
			{ id = "2", label = "Stage 2", price = 7000, speed = 4 },
			{ id = "3", label = "Stage 3", price = 15000, speed = 6 },
		} },
		{ id = "turbo", label = "Turbo", icon = "💨", kind = "tune", options = {
			-- accel: how hard the car pulls toward its top speed (1 = stock).
			{ id = "1", label = "Stage 1", price = 2500, accel = 1.08 },
			{ id = "2", label = "Stage 2", price = 6000, accel = 1.16 },
			{ id = "3", label = "Stage 3", price = 12000, accel = 1.25 },
		} },
		{ id = "tires", label = "Tires", icon = "🌀", kind = "tune", options = {
			-- grip: how fast sideways slide is caught (1 = stock). Steering stays the same.
			{ id = "1", label = "Sport", price = 2000, grip = 1.1 },
			{ id = "2", label = "Track", price = 5000, grip = 1.2 },
			{ id = "3", label = "Slicks", price = 10000, grip = 1.3 },
		} },
	},
}

-- ✨ GRAPHICS (client CarFxController): car lights, tyre effects and camera feel, on each device.
-- Looks only: nothing here changes how a car drives or is sent over the network. Sky, weather,
-- colour grading and wet roads are Config.World; the NPC cars' bodies are Config.Traffic.Bodies.
-- Phones and players on a low graphics setting get half the cars and none of the extras that cost
-- fill rate (beams, splashes, depth of field, headlight shadows).
Config.Graphics = {
	Enabled = true,
	LowQualityLevel = 3, -- a saved graphics level at or under this counts as low (phones always do)
	Cars = 10, -- the closest cars that get lights and tyre effects (yours first)
	Radius = 170, -- studs: cars farther than this get nothing
	UpdateEvery = 0.1, -- seconds between checks of what each of those cars is doing
	ChooseEvery = 0.5, -- seconds between picking which cars those are

	-- Headlights: on at night and in a storm or fog. Players' cars only (NPCs: Config.World.NightCarLights).
	Headlights = true,
	HeadlightRange = 60,
	HeadlightAngle = 70,
	HeadlightBrightness = 9, -- under about 6 the road ahead barely lights up (checked in Studio)
	HeadlightShadows = true, -- your own car's lamps cast shadows (the car ahead throws one down the road)
	-- A soft visible beam ahead of each lamp, players' cars only (on NPCs it drew over the car
	-- ahead). Off: from the chase camera it reads as two grey panels; the lit road is enough.
	Beams = false,
	BeamLength = 22, -- studs
	BeamWidth = 7, -- studs across at the far end
	BeamDrop = 1.1, -- studs the far end sits lower than the lamp (dipped beams)
	BeamTransparency = 0.86, -- at the lamp, where it is strongest (1 = invisible)

	-- Brake lights: brighter tail lights, and a red glow behind the car in the dark.
	BrakeGlow = true,
	BrakeDecel = 9, -- studs/s2 a player's car has to be losing to count as braking
	BrakeGlowRange = 13,
	BrakeGlowBrightness = 1.6,

	-- Tyres.
	TireSmoke = true, -- players' cars: a hard launch or a slide
	SkidSpeed = 13, -- studs/s sideways that counts as a slide
	LaunchAccel = 26, -- studs/s2 gained...
	LaunchBelow = 28, -- ...while still under this speed counts as a launch
	RainSpray = true, -- every car: mist behind the rear wheels on a wet road
	SprayFrom = 8, -- studs/s where the spray starts
	SprayPerSpeed = 1.1, -- particles a second per stud/s over that, per wheel
	SprayMax = 34,
	RainSplashes = true, -- drops hitting the road around you
	SplashRate = 170, -- particles a second

	-- Speed lines past the camera when you are really moving (the jam crawls at 10 to 20).
	SpeedLines = true,
	SpeedLinesFrom = 62, -- studs/s
	SpeedLinesPerSpeed = 3,
	SpeedLinesMax = 110,

	-- The chase camera leans into turns and rumbles a little at speed. Small on purpose.
	CameraFeel = {
		Enabled = true,
		MinDistance = 7, -- studs from the car: closer is first person, which is left alone
		MaxDistance = 40,
		LeanPerTurn = 1.6, -- degrees of roll per radian/s the car is turning
		MaxLean = 1.6, -- degrees
		LeanFullSpeed = 30, -- studs/s where the lean reaches full strength (none at a standstill)
		LeanEase = 4,
		Rumble = 0.05, -- studs, at full strength
		RumbleFrom = 45, -- studs/s where it starts...
		RumbleSpan = 60, -- ...and how much faster it reaches full strength
		-- NPC cars between your car and the chase camera go see-through, on your device only.
		FadeBlockers = true,
		BlockerFade = 0.75, -- 0 = solid, 1 = invisible
		InsideFade = 0.93, -- the car the camera is inside (a van or truck right behind you)
		BlockerPad = 0.6, -- studs added round each car's bounding box
		BlockerSearch = 24, -- studs past the car-to-camera line searched for cars (half a long truck)
	},

	-- The party lobby's garage bay: your car sharp, the wall behind it soft.
	LobbyDepthOfField = true,
	LobbyFocusRadius = 16, -- studs either side of the car that stay sharp
	LobbyFarBlur = 0.5,
}

-- 🎓 NEW-PLAYER TUTORIAL (TutorialService, TutorialController, steps in shared/TutorialSteps).
-- The first time someone reaches the jam, four short coach cards walk them through HONK, RAGE, the
-- SHOP (their free 🔥 Nitro token works alone, so an empty server is fine) and FIND SOMEONE. Until a
-- step reaches them, the buttons it hasn't explained yet stay hidden (the menu bar, AUTO, the phone,
-- CHAT, AWAY and the 👥 panel). Skippable at any time, saved once finished or skipped
-- (profile.tutorial). Only brand-new saves get it (DataService marks them on their first load), so
-- players from before it existed never see it, and neither does a failed load's temporary data.
Config.Tutorial = {
	Enabled = true,
	StartDelay = 4, -- seconds on the road (out of the lobby, at the wheel) before the first card
	-- A "Next" button appears on a card after this many seconds, so nobody gets stuck on a step.
	NextAfter = 20,
	DoneHold = 1.2, -- seconds a finished step's ✅ shows before the next card
	-- The RAGE step fills the meter once per save (the first Rage Mode is on the house, so a new
	-- player sees the game's best moment in their first minute). Only after the server saw them honk.
	GiveRage = true,
	-- Studio only: show it every play session, whatever the save says (for testing). Off by default,
	-- because DataStores are usually off in Studio and every other playtest would get it too. For one
	-- player, set the Player attribute RoadRageTutorialReset = true on the server instead.
	AlwaysInStudio = false,
	-- A free crate for finishing the cards (not for skipping), once per account (Landon 2026-12-07).
	-- It is a new player's first crate: the 3-minute playtime crate is off (Collection.Crates.Playtime).
	-- Must be a tier players earn and that never retires. nil = no crate.
	Crate = "Commuter",
}

return Config
