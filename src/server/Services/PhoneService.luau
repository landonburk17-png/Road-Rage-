--[[
	PhoneService: the in-car phone's server side. Step 1 of the brief (docs/PHONE_AND_FIRST_PERSON.md)
	is the Feed, the phone's social media app ("HonkGram"): auto-drafted posts, NPC accounts,
	reactions and notifications, for everyone in this server.

	How a post is born
	  - Auto-drafts (the main source). When something happens to a player, the server offers them a
	    ready-made post (PhoneEvent "draft": "📸 Post this?"). One tap posts it (PhoneAction "post");
	    ignored drafts expire after Config.Phone.DraftSeconds. Moments and their hooks:
	      brakeCheck   TrafficService.BrakeChecked (the NPC is found ahead of the car by its
	                   "Personality" attribute in Workspace.RoadRage.TrafficCars)
	      rageMode     RageService.RageMode (the NPCs around the car are staged flying)
	      sabotaged / sabotager   SabotageService.Landed (the victim and the attacker each get one)
	      splashed / splasher     JamService.Splashed (a water balloon landed)
	      roadside     RoadsideEventService's Event1, Event2... attributes on RoadRageWorld (a UFO,
	                   a cow, a parade...): players near it once it's been going a few seconds
	    Other services can offer a moment too: PhoneService.offer(player, kind, spec).
	  - NPC accounts. The DriverPersonalities cast posts in character on a timer, so the feed is
	    never empty on a quiet server; the Brake Checker brags about who it just checked, a car flung
	    by Rage Mode complains about who flung it, and NPCs react to players' posts.

	What a post is: data, never player text. { kind, actors (who: players by UserId, DisplayName and
	car; NPCs by personality), roles (which actor is "me" / "them" / "npc"), cap (which caption
	template), tags (which hashtags), x (the sabotage item or roadside event id), seed }. Every phone
	writes the caption from PhoneCatalog and stages the still itself, so the Feed carries no
	player-written text and needs no chat permission.

	How a post looks (post.look = { f, s, t, c, w }: format, camera shot, filter, scenery set,
	weather). The server picks it once (pickLook) and every phone draws the same picture from it
	(PhoneCatalog.resolveLook checks it there). Formats come from PhoneCatalog.Looks[kind] (plus an
	NPC account's signature look on its own posts), minus any whose content is missing; the shot
	from the post's stage; the filter from the kind (night vision only at night or under a UFO, none
	on shots that bring their own HUD); the set from where the author's car is (RoadNetwork's
	features and road kinds, read only); the weather as it is right now, stamped because the
	attribute is live. A short global memory (recentLooks) keeps the next few posts from looking
	alike. A draft keeps the look and the time it was made, so the post matches its preview.

	Server rules
	  - Every PhoneAction is type-checked (typeof, NaN, whole numbers, known ids) and rate-limited
	    (RateLimiter + per-action cooldowns). Drafts are the server's: a client can only post a draft
	    id the server offered it, before it expires.
	  - At most Config.Phone.MaxPosts posts are kept; the oldest go first.
	  - Captions are the game narrating what happened (PhoneCatalog), never a player talking.
	  - Anyone tagged in a post can untag themselves ("untag": their actor becomes "someone"), and an
	    author can delete their own post. A post never names someone who tuned its author out
	    (JamService's tune out), and a tuned-out author's posts don't reach that listener's feed.
	  - Roblox blocks work both ways: each phone reports its blocks ("blocks"), and two players with a
	    block between them never see each other's posts or name each other in one.
	  - An NPC account's post names a player only on that player's own phone (everyone else reads
	    "someone"), so NPCs never mock anyone in front of the server. 🤡 can't go on a post that
	    names another player, and NPCs never hand one out.
	  - A player named in a post stays out of other players' posts for Config.Phone.TagGap.
	  - When a player leaves, their posts go with them and they become "someone" in the rest.
	  - Players in the party lobby get no drafts. Nothing here changes driving.
	  - Phone up / down ("up", a boolean, its own RateLimiter: Config.DriverAvatar.UpPerSecond) sets
	    the Player attribute PhoneUp, which every device's DriverAvatarController reads to put a phone
	    in that player's avatar's hand. It's only ever true while the player has a car (their own or
	    the one they ride in) and isn't in the party lobby, and the phone refreshes it while open, so a
	    PhoneUp nobody refreshed for Config.DriverAvatar.UpStaleSeconds is dropped. It's cosmetic:
	    nothing on the server reads it.
	  - Every string in PhoneCatalog is checked at startup (PhoneCatalog.check): emoji newer than
	    Emoji 12.0, symbols Roblox fonts can't draw, and player names in picture text.
]]

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local DriverPersonalities = require(Shared:WaitForChild("DriverPersonalities"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local JamService = require(script.Parent:WaitForChild("JamService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local RageService = require(script.Parent:WaitForChild("RageService"))
local RoadNetwork = require(script.Parent:WaitForChild("RoadNetwork")) -- read only: featureAt, for the scenery set
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))

local PC = Config.Phone
local DA = Config.DriverAvatar

local PhoneService = {}

local rng = Random.new()
local posts = {} -- oldest first; see newPost for the fields
local postsById = {} -- [id] = post
local nextPostId = 0
local nextDraftId = 0
local drafts = {} -- [Player] = { id, at, kind, actors, roles, cap, tags, x, seed, look, expires }
local draftAt = {} -- [Player] = os.clock() of the last draft offered
local kindAt = {} -- [Player] = { [kind] = os.clock() }
local postAt = {} -- [Player] = os.clock() of their last post
local syncAt = {} -- [Player] = os.clock() of their last sync
local blocks = {} -- [Player] = { [UserId] = true }: the Roblox blocks their phone reported
local mentionAt = {} -- [UserId] = os.clock() an NPC post last named them
local tagAt = {} -- [UserId] = os.clock() a player's post last named them (Config.Phone.TagGap)
local dirty = {} -- [post] = true: reaction counts waiting to go out (flushReactions)
local recentCaptions = {} -- [kind .. "/" .. key] = { caption indexes used lately } (no quick repeats)
local recentLooks = {} -- the looks of the last Config.Phone.LookMemory published posts, oldest first
local seenEvents = {} -- [roadside event id] = true...
local seenOrder = {} -- ...oldest first, so the set stays small
local upAt = {} -- [Player] = os.clock() their phone last reported it's up (PhoneUp)

local actionLimit = RateLimiter.new(PC.ActionsPerSecond, 1)
local reactLimit = RateLimiter.new(PC.ReactsPerSecond, 1)
local upLimit = RateLimiter.new(if DA then DA.UpPerSecond else 2, 1)

local PhoneEvent = nil -- RemoteEvent, set in start()

local ACTIONS = { sync = true, post = true, dismiss = true, react = true, untag = true, delete = true, blocks = true, up = true }
local PHONE_UP = "PhoneUp" -- Player attribute (DriverAvatarController reads it)
local MAX_BLOCKS = 100 -- UserIds in one "blocks" report (only players in this server count anyway)
local SEEN_EVENTS_KEPT = 32
local LOOK_TRIES = 8 -- re-rolls before a look part that repeats a recent post is accepted anyway
local Text = PhoneCatalog.Text

--------------------------------------------------------------------------------------------------
-- Small helpers
--------------------------------------------------------------------------------------------------

-- A whole, finite number (post and draft ids).
local function isId(value: any): boolean
	return typeof(value) == "number" and value == value and value % 1 == 0 and value > 0 and value < 2 ^ 53
end

-- A UserId: whole and finite. Studio's test players have negative ones.
local function isUserId(value: any): boolean
	return typeof(value) == "number" and value == value and value % 1 == 0 and value ~= 0 and math.abs(value) < 2 ^ 53
end

local function pickWeighted(list)
	local total = 0
	for _, entry in list do
		total += entry[2]
	end
	local roll = rng:NextNumber() * total
	for _, entry in list do
		roll -= entry[2]
		if roll <= 0 then
			return entry[1]
		end
	end
	return list[1][1]
end

local function randomPersonality(exclude: { [string]: boolean }?): string
	local list = {}
	for _, personality in DriverPersonalities.List do
		if not (exclude and exclude[personality.id]) and PhoneCatalog.Accounts[personality.id] then
			table.insert(list, { personality.id, personality.weight })
		end
	end
	if #list == 0 then
		return DriverPersonalities.List[1].id
	end
	return pickWeighted(list)
end

-- The NPC cars on the road: Workspace.RoadRage.TrafficCars (TrafficService), models with a
-- "Personality" attribute.
local function trafficCars(): { Model }
	local root = workspace:FindFirstChild(Config.Map.RootFolderName) or workspace
	local folder = root:FindFirstChild("TrafficCars")
	local list = {}
	if folder then
		for _, child in folder:GetChildren() do
			if child:IsA("Model") and typeof(child:GetAttribute("Personality")) == "string" then
				table.insert(list, child)
			end
		end
	end
	return list
end

-- A player as a post's actor: who they are and the car they're in (theirs, or the one they ride in).
local function playerActor(player: Player)
	local model = VehicleService.getPresence(player)
	local carId = model and model:GetAttribute("CarId")
	return {
		k = "p",
		u = player.UserId,
		n = player.DisplayName,
		c = if typeof(carId) == "string" then carId else nil,
	}
end

local function npcActor(personalityId: string)
	return { k = "n", p = personalityId }
end

-- Which caption of a moment to use: random, but never one of the last few used for that moment.
local function pickCaption(kind: string, key: string?): number?
	local pool = PhoneCatalog.captionPool(kind, key)
	local count = #pool
	if count == 0 then
		return nil
	end
	local recentKey = kind .. "/" .. (key or "")
	local recent = recentCaptions[recentKey] or {}
	local keep = math.min(PC.CaptionMemory, count - 1)
	local choice = rng:NextInteger(1, count)
	for _ = 1, 8 do
		if not table.find(recent, choice) then
			break
		end
		choice = rng:NextInteger(1, count)
	end
	table.insert(recent, choice)
	while #recent > keep do
		table.remove(recent, 1)
	end
	recentCaptions[recentKey] = recent
	return choice
end

-- One of the moment's own hashtags, plus sometimes a global one.
local function pickTags(kind: string): { number }
	local moment = PhoneCatalog.Moments[kind]
	local own = if moment then #moment.tags else 0
	local global = #PhoneCatalog.GlobalTags
	local tags = {}
	if own > 0 then
		table.insert(tags, rng:NextInteger(1, own))
	end
	if global > 0 and (own == 0 or rng:NextNumber() < 0.5) then
		table.insert(tags, own + rng:NextInteger(1, global))
	end
	return tags
end

--------------------------------------------------------------------------------------------------
-- Looks (post.look: how every phone draws the post)
--------------------------------------------------------------------------------------------------

-- The caption template a caption index stands for (honker and quote need a short one).
local function captionTemplate(kind: string, key: string?, cap: number): string?
	return PhoneCatalog.captionPool(kind, key)[cap]
end

-- The WorldClock phase at server time `at`, worked out the way Phone/Stage does it from the post's
-- `at` (ClockEpoch on RoadRageWorld), so the filter rule and the drawn sky agree. 2 (midday) when
-- the clock isn't there yet.
local function phaseAt(at: number): number
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	local epoch = world and world:GetAttribute("ClockEpoch")
	if typeof(epoch) ~= "number" or epoch ~= epoch then
		return 2
	end
	local _, index = WorldClock.at(at, epoch)
	return index
end

-- The weather right now, as players see it (a test override first, like WorldService), checked
-- against PhoneCatalog.Weathers.
local function currentWeather(): string
	local world = ReplicatedStorage:FindFirstChild("RoadRageWorld")
	if world then
		for _, name in { "WeatherOverride", "Weather" } do
			local value = world:GetAttribute(name)
			if typeof(value) == "string" and table.find(PhoneCatalog.Weathers, value) then
				return value
			end
		end
	end
	return "Clear"
end

-- The scenery set behind a player's moment: from the stretch of road their car is on (a passenger
-- goes by the car they ride in). A bridge is the bridge set, a tunnel or overpass the overpass,
-- downtown streets and ramps downtown; anywhere else (or no track) a weighted pick. Read only:
-- TrafficService.getTrack and RoadNetwork.featureAt.
local function pickSet(player: Player?): string
	if not player then
		return pickWeighted(PhoneCatalog.SetPicks.npc)
	end
	local track = TrafficService.getTrack(player)
	if not track then
		local driver = VehicleService.getRideDriver(player)
		track = driver and TrafficService.getTrack(driver)
	end
	local road = track and track.road
	if road then
		local feature = if typeof(track.s) == "number" and road.features then RoadNetwork.featureAt(road, track.s) else nil
		local set = (feature and PhoneCatalog.SetByFeature[feature]) or PhoneCatalog.SetByRoadKind[road.kind]
		if set and PhoneCatalog.Sets[set] then
			return set
		end
	end
	return pickWeighted(PhoneCatalog.SetPicks.player)
end

-- A weighted pick that re-rolls (up to LOOK_TRIES times, like pickCaption) while `skip` says the
-- choice repeats a recent post. nil for an empty list.
local function pickFresh(list, skip: (string) -> boolean): string?
	if #list == 0 then
		return nil
	end
	local choice = pickWeighted(list)
	for _ = 1, LOOK_TRIES do
		if not skip(choice) then
			break
		end
		choice = pickWeighted(list)
	end
	return choice
end

-- Picks how a post looks: { f = format, s = shot, t = filter, c = set, w = weather }.
--   kind, key    the post's kind and caption key (its NPC personality or roadside event)
--   player       the author of a player's moment (nil for an NPC account's post)
--   capTemplate  the caption template pickCaption chose (honker and quote need a short one)
--   at           the server time the post is made (the phase of day for night vision)
--   event        the roadside event id, if any (a UFO allows night vision)
function PhoneService.pickLook(kind: string, key: string?, player: Player?, capTemplate: string?, at: number, event: string?)
	local weights = PhoneCatalog.lookWeights(kind, key)
	local previous = recentLooks[#recentLooks]

	-- Format: only ones whose content exists; a non-photo format seen in the last few posts is skipped.
	local formats = {}
	for _, entry in weights.f do
		local id = entry[1]
		if id == "photo" or PhoneCatalog.formatAllowed(kind, key, id, capTemplate) then
			table.insert(formats, entry)
		end
	end
	local f = pickFresh(formats, function(id)
		if id == "photo" then
			return false
		end
		for _, look in recentLooks do
			if look.f == id then
				return true
			end
		end
		return false
	end) or "photo"

	-- Shot: from the stage (plus the account's signature); not the previous post's when there's another.
	local shots = {}
	for _, entry in weights.s do
		if PhoneCatalog.Shots[entry[1]] then
			table.insert(shots, entry)
		end
	end
	local s = pickFresh(shots, function(id)
		return #shots > 1 and previous ~= nil and previous.s == id
	end) or "classic"

	-- Filter: none on shots that bring their own HUD; night vision only at night or under a UFO; not
	-- the previous post's filter (other than none).
	local t = "none"
	if PhoneCatalog.Shots[s].filter ~= false then
		local phase = phaseAt(at)
		local filters = {}
		for _, entry in weights.t do
			if PhoneCatalog.filterAllowed(entry[1], phase, event) then
				table.insert(filters, entry)
			end
		end
		t = pickFresh(filters, function(id)
			return id ~= "none" and previous ~= nil and previous.t == id
		end) or "none"
	end

	return { f = f, s = s, t = t, c = pickSet(player), w = currentWeather() }
end

--------------------------------------------------------------------------------------------------
-- Who sees what
--------------------------------------------------------------------------------------------------

local function authorOf(post): Player?
	return if post.authorId then Players:GetPlayerByUserId(post.authorId) else nil
end

-- Is this UserId tagged in the post (as anyone but its author)?
local function isTagged(post, userId: number): boolean
	for index, actor in post.actors do
		if index ~= post.roles.me and actor.k == "p" and actor.u == userId then
			return true
		end
	end
	return false
end

local function hasBlocked(player: Player, userId: number): boolean
	local list = blocks[player]
	return list ~= nil and list[userId] == true
end

-- Roblox blocks work both ways.
local function blockedEither(a: Player, b: Player): boolean
	return hasBlocked(a, b.UserId) or hasBlocked(b, a.UserId)
end

-- `listener` wants nothing from `other`: tuned them out in the jam, or a block either way.
local function shutOut(listener: Player, other: Player): boolean
	return blockedEither(listener, other) or JamService.isTunedOut(listener, other)
end

-- Two players with a block between them never see each other's posts. A tuned-out author's posts
-- don't reach the listener who tuned them out, unless the post is about that listener (so they can
-- still untag themselves).
local function canSee(viewer: Player, post): boolean
	local author = authorOf(post)
	if author and author ~= viewer then
		if blockedEither(viewer, author) then
			return false
		end
		if JamService.isTunedOut(viewer, author) then
			return isTagged(post, viewer.UserId)
		end
	end
	return true
end

-- The post's actors as one phone sees them. A player the viewer has a block with reads "someone",
-- and an NPC account's post names a player only on that player's own phone.
local function viewActors(post, viewer: Player)
	local view = nil
	for index, actor in post.actors do
		if actor.k == "p" and actor.u ~= viewer.UserId then
			local hide = post.authorId == nil
			if not hide then
				local other = Players:GetPlayerByUserId(actor.u)
				hide = other ~= nil and blockedEither(viewer, other)
			end
			if hide then
				view = view or table.clone(post.actors)
				view[index] = { k = "x" }
			end
		end
	end
	return view or post.actors
end

-- What one phone gets for a post: the shared data plus that viewer's own reaction.
local function serialize(post, viewer: Player)
	return {
		id = post.id,
		at = post.at,
		kind = post.kind,
		actors = viewActors(post, viewer),
		roles = post.roles,
		cap = post.cap,
		tags = post.tags,
		x = post.x,
		seed = post.seed,
		look = post.look,
		r = post.r,
		mine = post.reactors[viewer.UserId],
	}
end

-- Always sent, so the 🔔 list is complete; the phone paces the banners (Config.Phone.BannerSeconds).
-- payload = { icon, text, post, from = the UserId of the player behind it (the phone drops ones from
-- someone it blocked), tagged = it's about you (so you can untag) }
local function notify(player: Player, payload)
	if player.Parent then
		PhoneEvent:FireClient(player, "notify", payload)
	end
end

-- A short message on the player's phone. `drop` = their draft is gone, so the phone drops it too.
local function notice(player: Player, text: string, drop: boolean?)
	PhoneEvent:FireClient(player, "notice", { text = text, drop = drop == true })
end

--------------------------------------------------------------------------------------------------
-- Posts
--------------------------------------------------------------------------------------------------

local function removePost(post)
	postsById[post.id] = nil
	dirty[post] = nil
	local index = table.find(posts, post)
	if index then
		table.remove(posts, index)
	end
end

-- Sends a post's changed actors (an untag, a block, someone leaving) to every phone that has it.
local function sendUpdate(post, also: Player?)
	for _, viewer in Players:GetPlayers() do
		if canSee(viewer, post) or viewer == also then
			PhoneEvent:FireClient(viewer, "update", { id = post.id, actors = viewActors(post, viewer) })
		end
	end
end

-- Reaction counts go out in batches (Config.Phone.ReactionFlush), so a burst of taps on one post is
-- one packet per phone, not one per tap.
local function flushReactions()
	while true do
		task.wait(PC.ReactionFlush)
		if next(dirty) then
			local list = dirty
			dirty = {}
			local viewers = Players:GetPlayers()
			for post in list do
				if postsById[post.id] then
					for _, viewer in viewers do
						if canSee(viewer, post) then
							PhoneEvent:FireClient(viewer, "reactions", { id = post.id, r = post.r, mine = post.reactors[viewer.UserId] })
						end
					end
				end
			end
		end
	end
end

-- Reactions from players (NPCs' don't count toward "heating up").
local function playerReactions(post): number
	local total = 0
	for key in post.reactors do
		if typeof(key) == "number" then
			total += 1
		end
	end
	return total
end

local function reactNpc(post, personalityId: string)
	if not postsById[post.id] then
		return -- deleted, or pushed out of the feed
	end
	local key = "npc:" .. personalityId
	if post.reactors[key] then
		return
	end
	local reaction = pickWeighted(PhoneCatalog.NpcReactions)
	post.reactors[key] = reaction
	post.r[reaction] += 1
	dirty[post] = true
	local author = authorOf(post)
	local personality = DriverPersonalities.ById[personalityId]
	local emoji = PhoneCatalog.ReactionById[reaction].emoji
	if author and personality then
		notify(author, {
			icon = personality.emoji,
			text = string.format(Text.npcReacted, personality.emoji .. " " .. personality.displayName, emoji),
			post = post.id,
		})
	end
end

-- NPCs react to a player's post a little later, so a solo player still hears back.
local function scheduleNpcReactions(post)
	local used = {}
	for _ = 1, PC.NpcReactsPerPost do
		if rng:NextNumber() < PC.NpcReactChance then
			local personalityId = randomPersonality(used)
			used[personalityId] = true
			task.delay(rng:NextNumber(PC.NpcReactDelay[1], PC.NpcReactDelay[2]), reactNpc, post, personalityId)
		end
	end
end

-- Adds a post to the feed and sends it to every phone that may see it.
local function publish(post)
	-- A player's post never names someone who left, who tuned its author out or has a block with
	-- them, or who was just named in another post (TagGap: no pile-ons).
	local author = authorOf(post)
	if author then
		local now = os.clock()
		for index, actor in post.actors do
			if index ~= post.roles.me and actor.k == "p" then
				local tagged = Players:GetPlayerByUserId(actor.u)
				if not tagged or shutOut(tagged, author) or now - (tagAt[actor.u] or -math.huge) < PC.TagGap then
					post.actors[index] = { k = "x" }
				else
					tagAt[actor.u] = now
				end
			end
		end
	end

	table.insert(posts, post)
	postsById[post.id] = post
	while #posts > PC.MaxPosts do
		local oldest = table.remove(posts, 1)
		postsById[oldest.id] = nil
	end

	-- The next few posts' looks steer clear of this one (pickLook).
	if post.look then
		table.insert(recentLooks, post.look)
		while #recentLooks > math.max(PC.LookMemory, 1) do
			table.remove(recentLooks, 1)
		end
	end

	for _, viewer in Players:GetPlayers() do
		if canSee(viewer, post) then
			PhoneEvent:FireClient(viewer, "post", serialize(post, viewer))
		end
	end

	-- Tell everyone it's about (but not the author themselves).
	local authorName = PhoneCatalog.actorName(post.actors[post.roles.me])
	for index, actor in post.actors do
		if index ~= post.roles.me and actor.k == "p" then
			local tagged = Players:GetPlayerByUserId(actor.u)
			if tagged and tagged ~= author then
				notify(tagged, {
					icon = "📸",
					text = string.format(Text.taggedYou, authorName),
					post = post.id,
					from = post.authorId,
					tagged = true,
				})
			end
		end
	end

	if author then
		scheduleNpcReactions(post)
	end
end

-- spec = { actors, roles, x?, look? }. `at` is when it happened (a draft's own time), else now.
local function newPost(kind: string, spec, authorId: number?, cap: number, tags: { number }, seed: number, at: number?)
	nextPostId += 1
	local counts = {}
	for _, reaction in PhoneCatalog.Reactions do
		counts[reaction.id] = 0
	end
	return {
		id = nextPostId,
		at = at or workspace:GetServerTimeNow(),
		kind = kind,
		actors = spec.actors,
		roles = spec.roles,
		x = spec.x or {},
		cap = cap,
		tags = tags,
		seed = seed,
		look = spec.look, -- { f, s, t, c, w } (pickLook); nil draws from the seed
		authorId = authorId, -- nil for an NPC account's post
		r = counts, -- reaction counts
		reactors = {}, -- [UserId or "npc:<id>"] = reaction id
		told = {}, -- [UserId] = true once the author heard about their reaction
		hot = false,
	}
end

-- An NPC account posts. `tagged` (a player) fills {them}, for brags and complaints.
local function npcPost(kind: string, personalityId: string, tagged: Player?, at: number?)
	if not PhoneCatalog.Accounts[personalityId] then
		return
	end
	local actors = { npcActor(personalityId) }
	local roles = { me = 1, npc = 1 }
	if tagged then
		if not tagged.Parent then
			return
		end
		local now = os.clock()
		if now - (mentionAt[tagged.UserId] or -math.huge) < PC.NpcMentionGap then
			return -- one NPC post about the same player at a time is plenty
		end
		mentionAt[tagged.UserId] = now
		table.insert(actors, playerActor(tagged))
		roles.them = 2
	end
	local cap = pickCaption(kind, personalityId)
	if not cap then
		return
	end
	local madeAt = at or workspace:GetServerTimeNow()
	local look = PhoneService.pickLook(kind, personalityId, nil, captionTemplate(kind, personalityId, cap), madeAt)
	publish(newPost(kind, { actors = actors, roles = roles, look = look }, nil, cap, pickTags(kind), rng:NextInteger(1, 1e6), madeAt))
end

--------------------------------------------------------------------------------------------------
-- Drafts
--------------------------------------------------------------------------------------------------

-- Could `player` be offered a draft of `kind` right now? Cheap, so the moment handlers ask before
-- they look around for NPCs.
local function canOffer(player: Player, kind: string): boolean
	if not PC.Enabled or not PhoneEvent or not player.Parent or not PhoneCatalog.Moments[kind] then
		return false
	end
	if LobbyService.isInLobby(player) then
		return false
	end
	local now = os.clock()
	if now - (draftAt[player] or -math.huge) < PC.DraftGap then
		return false
	end
	local kinds = kindAt[player]
	return not kinds or now - (kinds[kind] or -math.huge) >= (PC.KindCooldown[kind] or PC.DefaultKindCooldown)
end

-- Offers `player` a ready-made post about something that just happened to them.
-- spec = { actors = { actor }, roles = { me = 1, them = ?, npc = ?, ... }, x = { item?, event? } }
-- Returns true if a draft was offered.
function PhoneService.offer(player: Player, kind: string, spec): boolean
	if not canOffer(player, kind) then
		return false
	end
	local now = os.clock()
	local kinds = kindAt[player] or {}
	-- The draft already reads "someone" for a player who has a block with this one, tuned them out
	-- or was just named in a post (publish checks all of it again when it's posted).
	local actors = table.clone(spec.actors)
	for index, actor in actors do
		if index ~= spec.roles.me and actor.k == "p" then
			local other = Players:GetPlayerByUserId(actor.u)
			if not other or shutOut(other, player) or now - (tagAt[actor.u] or -math.huge) < PC.TagGap then
				actors[index] = { k = "x" }
			end
		end
	end
	local draft = {
		kind = kind,
		actors = actors,
		roles = spec.roles,
		x = spec.x or {},
	}
	local key = PhoneCatalog.captionKey(draft)
	local cap = pickCaption(kind, key)
	if not cap then
		return false
	end
	nextDraftId += 1
	draft.id = nextDraftId
	-- The post keeps the draft's time, so its sky and night-vision rule match the preview.
	draft.at = workspace:GetServerTimeNow()
	draft.cap = cap
	draft.tags = pickTags(kind)
	draft.seed = rng:NextInteger(1, 1e6)
	local event = if typeof(draft.x.event) == "string" then draft.x.event else nil
	draft.look = PhoneService.pickLook(kind, key, player, captionTemplate(kind, key, cap), draft.at, event)
	draft.expires = now + PC.DraftSeconds
	drafts[player] = draft
	draftAt[player] = now
	kinds[kind] = now
	kindAt[player] = kinds
	PhoneEvent:FireClient(player, "draft", {
		id = draft.id,
		at = draft.at,
		kind = kind,
		actors = draft.actors,
		roles = draft.roles,
		cap = draft.cap,
		tags = draft.tags,
		x = draft.x,
		seed = draft.seed,
		look = draft.look,
		seconds = PC.DraftSeconds,
	})
	return true
end

--------------------------------------------------------------------------------------------------
-- PhoneAction handlers (all arguments already type-checked by onAction)
--------------------------------------------------------------------------------------------------

local function onSync(player: Player)
	local now = os.clock()
	if now - (syncAt[player] or -math.huge) < PC.SyncCooldown then
		return
	end
	syncAt[player] = now
	local list = {}
	for index = #posts, 1, -1 do
		local post = posts[index]
		if canSee(player, post) then
			table.insert(list, serialize(post, player))
			if #list >= PC.SyncPosts then
				break
			end
		end
	end
	PhoneEvent:FireClient(player, "sync", { posts = list })
end

local function onPost(player: Player, draftId: number)
	local draft = drafts[player]
	if not draft or draft.id ~= draftId then
		notice(player, Text.gone, true)
		return
	end
	-- A second of grace for the round trip: the countdown on the phone hit zero at the same time.
	if os.clock() > draft.expires + 1 then
		drafts[player] = nil
		notice(player, Text.expired, true)
		return
	end
	local now = os.clock()
	if now - (postAt[player] or -math.huge) < PC.PostCooldown then
		notice(player, Text.tooFast)
		return
	end
	drafts[player] = nil
	postAt[player] = now
	-- Freshen the author's own name and car (they may have swapped cars since the draft).
	local actors = table.clone(draft.actors)
	actors[draft.roles.me or 1] = playerActor(player)
	publish(newPost(draft.kind, { actors = actors, roles = draft.roles, x = draft.x, look = draft.look }, player.UserId, draft.cap, draft.tags, draft.seed, draft.at))
	PhoneEvent:FireClient(player, "posted", { draft = draftId })
end

local function onDismiss(player: Player, draftId: number)
	local draft = drafts[player]
	if draft and draft.id == draftId then
		drafts[player] = nil
	end
end

local function onReact(player: Player, arg)
	if not reactLimit:allow(player) then
		return
	end
	local post = postsById[arg.id]
	if not post or post.authorId == player.UserId or not canSee(player, post) then
		return
	end
	local before = post.reactors[player.UserId]
	local after = if before == arg.r then nil else arg.r -- tapping your reaction again takes it back
	if after and PhoneCatalog.ReactionById[after].notOnOthers and PhoneCatalog.namesOtherPlayer(post) then
		return -- no 🤡 on a post about another player
	end
	if before then
		post.r[before] = math.max(0, post.r[before] - 1)
	end
	if after then
		post.r[after] += 1
	end
	post.reactors[player.UserId] = after
	dirty[post] = true

	local author = authorOf(post)
	if not author or not after then
		return
	end
	-- One notification per person per post, however often they change their mind; none from
	-- someone the author tuned out or has a block with.
	if not post.told[player.UserId] and not shutOut(author, player) then
		post.told[player.UserId] = true
		notify(author, {
			icon = PhoneCatalog.ReactionById[after].emoji,
			text = string.format(Text.reacted, player.DisplayName, PhoneCatalog.ReactionById[after].emoji),
			post = post.id,
			from = player.UserId,
		})
	end
	if not post.hot and playerReactions(post) >= PC.HotAt then
		post.hot = true
		notify(author, { icon = "🔥", text = Text.hot, post = post.id })
	end
end

local function onUntag(player: Player, postId: number)
	local post = postsById[postId]
	if not post then
		return
	end
	local changed = false
	for index, actor in post.actors do
		if index ~= post.roles.me and actor.k == "p" and actor.u == player.UserId then
			post.actors[index] = { k = "x" }
			changed = true
		end
	end
	if not changed then
		return
	end
	sendUpdate(post, player)
	notice(player, Text.untagged)
end

-- Anyone named in a post across a block reads "someone", both ways: the blocker in the blocked
-- player's posts, and the blocked player in the blocker's.
local function untagAcrossBlock(player: Player, userId: number)
	for _, post in posts do
		local target = if post.authorId == userId then player.UserId elseif post.authorId == player.UserId then userId else nil
		if target then
			local changed = false
			for index, actor in post.actors do
				if index ~= post.roles.me and actor.k == "p" and actor.u == target then
					post.actors[index] = { k = "x" }
					changed = true
				end
			end
			if changed then
				sendUpdate(post)
			end
		end
	end
end

-- The phone's Roblox blocks (StarterGui "GetBlockedUserIds" plus PlayerBlocked / PlayerUnblocked),
-- as the whole list each time it changes. Only players in this server matter. A client can only
-- shut itself off from people with this, which untag and tune out already allow.
local function onBlocks(player: Player, list: { number })
	local old = blocks[player] or {}
	local new = {}
	for _, userId in list do
		if userId ~= player.UserId and Players:GetPlayerByUserId(userId) then
			new[userId] = true
		end
	end
	blocks[player] = new
	for userId in new do
		if not old[userId] then
			untagAcrossBlock(player, userId)
		end
	end
end

local function onDelete(player: Player, postId: number)
	local post = postsById[postId]
	if not post or post.authorId ~= player.UserId then
		return
	end
	removePost(post)
	PhoneEvent:FireAllClients("remove", { id = postId })
end

-- Can `player`'s phone show as up on their avatar? Only with a car (their own, or the one they ride
-- in: getPresence) and outside the party lobby.
local function canShowUp(player: Player): boolean
	return player.Parent == Players and not LobbyService.isInLobby(player) and VehicleService.getPresence(player) ~= nil
end

local function setUp(player: Player, on: boolean)
	if on then
		upAt[player] = os.clock()
	else
		upAt[player] = nil
	end
	if (player:GetAttribute(PHONE_UP) == true) ~= on then
		player:SetAttribute(PHONE_UP, if on then true else nil)
	end
end

-- PhoneAction "up": the phone opened (true) or closed (false). Its own limiter, so reaction taps
-- can't crowd it out; a dropped one heals itself (the phone re-sends while the attribute disagrees).
local function onUp(player: Player, on: boolean)
	if not DA or not DA.Enabled then
		return
	end
	setUp(player, on and canShowUp(player))
end

-- Every Config.DriverAvatar.UpCheckSeconds: PhoneUp goes for anyone who went into the lobby, lost
-- their car, or whose phone stopped refreshing it.
local function watchPhoneUp()
	while true do
		task.wait(DA.UpCheckSeconds)
		local now = os.clock()
		for player, at in upAt do
			if not canShowUp(player) or now - at > DA.UpStaleSeconds then
				if player.Parent == Players then
					setUp(player, false)
				else
					upAt[player] = nil
				end
			end
		end
	end
end

-- Every PhoneAction: (action, arg). Unknown actions and malformed arguments are dropped.
local function onAction(player: Player, action: any, arg: any)
	if not PC.Enabled or typeof(action) ~= "string" or not ACTIONS[action] then
		return
	end
	if action == "up" then
		if typeof(arg) == "boolean" and upLimit:allow(player) then
			onUp(player, arg)
		end
		return
	end
	if not actionLimit:allow(player) then
		return
	end
	if action == "sync" then
		onSync(player)
	elseif action == "react" then
		-- arg = { id = post id, r = reaction id }
		if typeof(arg) ~= "table" or not isId(arg.id) or typeof(arg.r) ~= "string" or not PhoneCatalog.ReactionById[arg.r] then
			return
		end
		onReact(player, { id = arg.id, r = arg.r })
	elseif action == "blocks" then
		-- arg = { UserId, ... }
		if typeof(arg) ~= "table" or #arg > MAX_BLOCKS then
			return
		end
		local list = {}
		for index = 1, #arg do
			if not isUserId(arg[index]) then
				return
			end
			table.insert(list, arg[index])
		end
		onBlocks(player, list)
	elseif not isId(arg) then
		return
	elseif action == "post" then
		onPost(player, arg)
	elseif action == "dismiss" then
		onDismiss(player, arg)
	elseif action == "untag" then
		onUntag(player, arg)
	elseif action == "delete" then
		onDelete(player, arg)
	end
end

--------------------------------------------------------------------------------------------------
-- Moments
--------------------------------------------------------------------------------------------------

-- The NPC that brake checked `player`: the nearest NPC car ahead of theirs, in their lane. NPCs
-- that do brake check (BrakeChecker, StudentDriver, LostTourist...) win over a car that just happens
-- to be there. nil if none is found.
local function npcAhead(player: Player): string?
	local _, root = VehicleService.getVehicle(player)
	if not root then
		return nil
	end
	local origin = root.CFrame
	local best, bestScore = nil, math.huge
	for _, model in trafficCars() do
		local offset = origin:PointToObjectSpace(model:GetPivot().Position)
		local ahead = -offset.Z -- cars face -Z
		if ahead > 0 and ahead < PC.BrakeCheckAhead and math.abs(offset.X) < PC.BrakeCheckWidth and math.abs(offset.Y) < PC.BrakeCheckHeight then
			local personality = DriverPersonalities.ById[model:GetAttribute("Personality")]
			if personality then
				local checker = personality.brakeCheckChance ~= nil or personality.honkReaction == "brakeCheck"
				local score = ahead + (if checker then 0 else 1000)
				if score < bestScore then
					best, bestScore = personality.id, score
				end
			end
		end
	end
	return best
end

-- Up to `count` NPC personalities near the player's car, nearest first.
local function npcsNear(player: Player, range: number, count: number): { string }
	local _, root = VehicleService.getVehicle(player)
	local found = {}
	if not root then
		return {}
	end
	for _, model in trafficCars() do
		local distance = (model:GetPivot().Position - root.Position).Magnitude
		local id = model:GetAttribute("Personality")
		if distance < range and DriverPersonalities.ById[id] then
			table.insert(found, { id = id, distance = distance })
		end
	end
	table.sort(found, function(a, b)
		return a.distance < b.distance
	end)
	local list = {}
	for index = 1, math.min(count, #found) do
		table.insert(list, found[index].id)
	end
	return list
end

local function onBrakeChecked(player: Player)
	-- BrakeChecked can fire a few times a second (a honk at a brake checker): don't look around
	-- for the NPC unless a draft can actually go out.
	if not canOffer(player, "brakeCheck") then
		return
	end
	local personalityId = npcAhead(player) or "BrakeChecker"
	PhoneService.offer(player, "brakeCheck", {
		actors = { playerActor(player), npcActor(personalityId) },
		roles = { me = 1, npc = 2 },
	})
	-- ...and the NPC brags about it.
	if rng:NextNumber() < PC.NpcBragChance then
		task.delay(rng:NextNumber(PC.NpcBragDelay[1], PC.NpcBragDelay[2]), npcPost, "npcBrag", personalityId, player)
	end
end

local function onRageMode(player: Player)
	if not canOffer(player, "rageMode") then
		return
	end
	local victims = npcsNear(player, PC.RageVictimRange, 3)
	local flung = victims[1]
	-- The post always shows three cars in the air; any that weren't really there are extras.
	local used = {}
	for _, id in victims do
		used[id] = true
	end
	while #victims < 3 do
		local id = randomPersonality(used)
		used[id] = true
		table.insert(victims, id)
	end
	PhoneService.offer(player, "rageMode", {
		actors = { playerActor(player), npcActor(victims[1]), npcActor(victims[2]), npcActor(victims[3]) },
		roles = { me = 1, npc = 2, v1 = 2, v2 = 3, v3 = 4 },
	})
	if flung and rng:NextNumber() < PC.NpcFlungChance then
		task.delay(rng:NextNumber(PC.NpcFlungDelay[1], PC.NpcFlungDelay[2]), npcPost, "npcFlung", flung, player)
	end
end

local function onSabotageLanded(attacker: Player, victim: Player, itemId: string)
	if attacker == victim or not attacker.Parent or not victim.Parent then
		return
	end
	PhoneService.offer(victim, "sabotaged", {
		actors = { playerActor(victim), playerActor(attacker) },
		roles = { me = 1, them = 2 },
		x = { item = itemId },
	})
	PhoneService.offer(attacker, "sabotager", {
		actors = { playerActor(attacker), playerActor(victim) },
		roles = { me = 1, them = 2 },
		x = { item = itemId },
	})
end

local function onSplashed(thrower: Player, target: Player)
	if thrower == target or not thrower.Parent or not target.Parent then
		return
	end
	PhoneService.offer(target, "splashed", {
		actors = { playerActor(target), playerActor(thrower) },
		roles = { me = 1, them = 2 },
	})
	PhoneService.offer(thrower, "splasher", {
		actors = { playerActor(thrower), playerActor(target) },
		roles = { me = 1, them = 2 },
	})
end

-- A roadside event started (RoadsideEventService wrote its JSON into an EventN attribute). A few
-- seconds in, everyone near its centre is offered a post about it.
local function onRoadsideEvent(text: any)
	if typeof(text) ~= "string" or text == "" then
		return
	end
	local ok, event = pcall(HttpService.JSONDecode, HttpService, text)
	if not ok or typeof(event) ~= "table" or typeof(event.id) ~= "number" or seenEvents[event.id] then
		return
	end
	local name = event.name
	local points, centre, step = event.points, event.centre, event.step
	if typeof(name) ~= "string" or not PhoneCatalog.Events[name] or typeof(points) ~= "table" then
		return
	end
	if typeof(centre) ~= "number" or typeof(step) ~= "number" or step <= 0 or #points < 3 then
		return
	end
	seenEvents[event.id] = true
	table.insert(seenOrder, event.id)
	if #seenOrder > SEEN_EVENTS_KEPT then
		seenEvents[table.remove(seenOrder, 1)] = nil
	end
	-- points is the road's centreline from the start of the stretch, one point every `step` studs.
	local index = math.clamp(math.floor(centre / step), 0, #points // 3 - 1) * 3
	local x, y, z = points[index + 1], points[index + 2], points[index + 3]
	if typeof(x) ~= "number" or typeof(y) ~= "number" or typeof(z) ~= "number" then
		return
	end
	local where = Vector3.new(x, y, z)
	task.delay(PC.EventDraftDelay, function()
		for _, player in Players:GetPlayers() do
			local _, root = VehicleService.getPresence(player)
			if root and (root.Position - where).Magnitude <= PC.EventRange then
				PhoneService.offer(player, "roadside", {
					actors = { playerActor(player) },
					roles = { me = 1 },
					x = { event = name },
				})
			end
		end
	end)
end

local function watchRoadsideEvents()
	local world = ReplicatedStorage:WaitForChild("RoadRageWorld", 60)
	if not world then
		return
	end
	world.AttributeChanged:Connect(function(name: string)
		if string.match(name, "^Event%d+$") then
			onRoadsideEvent(world:GetAttribute(name))
		end
	end)
end

-- NPC accounts post on a timer, picking the personalities that are actually on the road more often.
local function runNpcPoster()
	while true do
		task.wait(rng:NextNumber(PC.NpcPostEvery[1], PC.NpcPostEvery[2]))
		if #Players:GetPlayers() > 0 then
			local weights = {}
			for _, model in trafficCars() do
				local id = model:GetAttribute("Personality")
				if PhoneCatalog.Accounts[id] then
					weights[id] = (weights[id] or 0) + 1
				end
			end
			local list = {}
			for _, personality in DriverPersonalities.List do
				if PhoneCatalog.Accounts[personality.id] then
					-- +1 so a personality that isn't on the road right now still posts now and then.
					table.insert(list, { personality.id, (weights[personality.id] or 0) + 1 })
				end
			end
			if #list > 0 then
				npcPost("npc", pickWeighted(list))
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

-- A player left: their posts go with them, and they read "someone" in everyone else's.
local function onLeave(player: Player)
	drafts[player], draftAt[player], kindAt[player], postAt[player] = nil, nil, nil, nil
	upAt[player] = nil
	syncAt[player], blocks[player] = nil, nil
	local userId = player.UserId
	mentionAt[userId], tagAt[userId] = nil, nil
	for _, list in blocks do
		list[userId] = nil
	end
	for index = #posts, 1, -1 do
		local post = posts[index]
		if post.authorId == userId then
			table.remove(posts, index)
			postsById[post.id] = nil
			dirty[post] = nil
			PhoneEvent:FireAllClients("remove", { id = post.id })
		else
			local changed = false
			for actorIndex, actor in post.actors do
				if actor.k == "p" and actor.u == userId then
					post.actors[actorIndex] = { k = "x" }
					changed = true
				end
			end
			if changed then
				sendUpdate(post)
			end
		end
	end
end

function PhoneService.init()
	for _, text in PhoneCatalog.check() do
		warn("[RoadRage] PhoneCatalog: " .. text)
	end
end

function PhoneService.start()
	if not PC.Enabled then
		return
	end
	PhoneEvent = Remotes.event("PhoneEvent")
	Remotes.event("PhoneAction").OnServerEvent:Connect(onAction)

	TrafficService.BrakeChecked.Event:Connect(onBrakeChecked)
	RageService.RageMode.Event:Connect(onRageMode)
	SabotageService.Landed.Event:Connect(onSabotageLanded)
	JamService.Splashed.Event:Connect(onSplashed)
	task.spawn(watchRoadsideEvents)

	Players.PlayerRemoving:Connect(onLeave)
	task.spawn(flushReactions)
	if DA and DA.Enabled then
		task.spawn(watchPhoneUp)
	end

	-- A few NPC posts from "earlier", so the first phone opened in a new server isn't empty.
	local now = workspace:GetServerTimeNow()
	local used = {}
	for index = PC.NpcSeedPosts, 1, -1 do
		local id = randomPersonality(used)
		used[id] = true
		npcPost("npc", id, nil, now - index * rng:NextNumber(PC.NpcSeedSpacing[1], PC.NpcSeedSpacing[2]))
	end
	runNpcPoster()
end

return PhoneService
