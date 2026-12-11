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

	What a post is: game data, plus optional typed text kept apart from it. { kind, actors (who:
	players by UserId, DisplayName and car; NPCs by personality), roles (which actor is "me" /
	"them" / "npc"), cap (which caption template), tags (which hashtags), x (the sabotage item or
	roadside event id), seed }. Every phone writes the game caption from PhoneCatalog and stages the
	still itself, so that part needs no chat permission. Beside it, and never mixed into it:
	  text      { n = author's DisplayName, s = filtered string } or nil: the author's own caption
	  comments  { { i = comment id, u = UserId, n = DisplayName, s = filtered string, at } }, oldest
	            first, at most Config.Phone.Text.MaxComments (more are refused, never evicted)
	  commented [UserId] = comments that player left here (Config.Phone.Text.CommentsEach)
	  postedAt  os.clock() when it went up (the caption's edit window; post.at is the draft's time)

	Typed text (captions and comments, Landon's OK on 2026-12-04). Roblox's chat guidelines allow
	"comments or bulletin boards" outside TextChatService only as player-editable text, never as a
	substitute for chat, so every rule below keeps it that way:
	  - Flat only: no replies, threads, quotes, @mentions or text addressed to one player (that's a
	    DM: the Texts app, TextsService, on TextChatService; a comment's "↩️ Text" opens one there).
	    NPCs never answer comments.
	  - One submission per player per Config.Phone.Text.Gap (60 s), shared by captions and comments,
	    enforced here (textReadyAt) and spent before anything yields, like quick chat. A send that
	    didn't go out (filter or permission failure) costs only Text.Retry. Clearing a caption or
	    removing a comment is free. On top of that, the PhoneAction RateLimiter.
	  - Only writers Roblox lets chat (TextChatService:CanUserChatAsync, JamService's cache) can
	    submit, and a viewer gets a piece of text only if Roblox lets that pair chat
	    (CanUsersChatAsync(writer, viewer), cached; an unknown pair gets it a moment later through
	    "said", and so does a pair whose cached "no" turns to yes: recheckHeld), they can see the
	    post, and neither shut the other out (blocks, tune out). Players who can't type get
	    "textState" { can = false } and keep reactions.
	  - Filtered on the server only (Util/TextFilter: FilterStringAsync + GetNonChatStringForBroadcast,
	    because the whole server sees the feed), one call per submission, never retried. Only the filtered string is
	    kept or sent, to anyone, the author included; a failure publishes nothing. Text lives in
	    memory with its post (MaxPosts) and leaves with its writer.
	  - The author can remove any comment on their post, a commenter their own, and so can anyone
	    the post names or named before untagging (canModerate); anyone can hide one on their own
	    phone or block its writer (the Feed). Untagging clears the author's caption and closes it
	    for good (captionLocked: it might name you). Notifications name the commenter, never carry
	    the words, and go only to an author Roblox lets see the comment (the same pair check).
	  - Every refusal answers with "textState" (refuse), so a phone that greyed its boxes out on
	    SEND never waits out a minute the server didn't spend. watchTextState resends it when a
	    player's chat permission changes (a failed check at join heals by itself).
	  - "blocks" has its own RateLimiter (Config.Phone.BlockReports), and a block takes a pair's
	    comments off both phones once per session (textHidden), in one "saids" packet each.
	  Messages. PhoneAction: "post" { id, text } (a draft with a caption: the post goes up at once,
	  the caption follows once filtered), "compose" draftId (the caption box opened: the draft lives
	  Text.ComposeSeconds, once), "caption" { id, text } (the author, within CaptionEditSeconds;
	  "" clears), "comment" { id, text }, "uncomment" { id, cid }, "comments" id (everything this
	  phone may see on one post). PhoneEvent: "said" { id, t = { u, n, s }?, cn, c = { { i, u, n, s } },
	  ce = edit seconds left (author only; 0 once closed), cm = may remove any comment, nc = why
	  this phone can't comment }, "saids" { list = { said, ... } }, "textState" { can, wait },
	  "textNote" { text }, "draftTime" { id, seconds }. Posts in "post" / "sync" carry t, cn, the
	  last CommentsShown comments as c, ce, cm and nc.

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
	  - The game caption is the game narrating what happened (PhoneCatalog), never a player talking;
	    a player's own words only ever travel as post.text / post.comments (above).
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
local TextFilter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("TextFilter"))
local WorldClock = require(Shared:WaitForChild("WorldClock"))
local PhoneSnap = require(Shared:WaitForChild("PhoneSnap"))
local PhoneCamera = require(script.Parent:WaitForChild("PhoneCamera")) -- the 📷 Camera's snaps

local PC = Config.Phone
local DA = Config.DriverAvatar
local TX = PC.Text
local CAM = Config.PhoneCamera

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
local textReadyAt = {} -- [Player] = os.clock() their next caption or comment may go (Config.Phone.Text.Gap)
local nextCommentId = 0
local pairWaits = {} -- ["writerId:viewerId"] = { [post] = true }: text held back until Roblox answers for the pair
local pairHeld = {} -- ["writerId:viewerId"] = { writer, viewer, posts = { [post] = true } }: text hidden by a cached "no" (watchTextState sends it if the answer turns to yes)
local canSent = {} -- [Player] = the "can" their phone was last sent in "textState" (watchTextState resends on a change)
local textHidden = {} -- [Player] = { [UserId] = true }: blocks whose comments were already taken off both phones
local snapAt = {} -- [Player] = os.clock() of their last 📷 snap (Config.PhoneCamera.SnapGap)

local actionLimit = RateLimiter.new(PC.ActionsPerSecond, 1)
local reactLimit = RateLimiter.new(PC.ReactsPerSecond, 1)
-- "blocks" has its own, slow bucket: each new block walks every post (a phone only reports when the
-- player blocks or unblocks someone on Roblox, so this never drops a real one).
local blocksLimit = RateLimiter.new(PC.BlockReports, PC.BlockReportSeconds)
local upLimit = RateLimiter.new(if DA then DA.UpPerSecond else 2, 1)

local PhoneEvent = nil -- RemoteEvent, set in start()

local ACTIONS = {
	sync = true, post = true, dismiss = true, react = true, untag = true, delete = true, blocks = true, up = true,
	compose = true, caption = true, comment = true, uncomment = true, comments = true, -- typed text
	snap = true, -- the 📷 Camera
}
-- Actions other services own (TextsService: "textsList", "textsOpen"), through registerAction.
local extraActions = {} -- [action] = handler(player, arg)
local PHONE_UP = "PhoneUp" -- Player attribute (DriverAvatarController reads it)
local MAX_BLOCKS = 100 -- UserIds in one "blocks" report (only players in this server count anyway)
local SEEN_EVENTS_KEPT = 32
local LOOK_TRIES = 8 -- re-rolls before a look part that repeats a recent post is accepted anyway
-- Bytes a typed text may arrive with before it's dropped unread (4 per character at most, plus
-- slack for spaces that get collapsed; TextFilter.clean checks the characters themselves).
local TEXT_BYTES = 4 * math.max(TX.CaptionMax, TX.CommentMax) + 32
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

-- May this UserId take comments off the post? Its author, anyone it names, and anyone it named
-- before they untagged themselves (a comment can name you as easily as a caption can).
local function canModerate(post, userId: number): boolean
	return post.authorId == userId or isTagged(post, userId) or post.untagged[userId] == true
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

--------------------------------------------------------------------------------------------------
-- Typed text: who sees which caption and comments
--------------------------------------------------------------------------------------------------

local sendSaid -- defined below (a held-back pair sends its text once Roblox answers)

-- Asks Roblox (once per pair at a time) whether `viewer` may see what `writer` typed, then sends
-- the posts that were waiting on it. Never yields the caller.
local function whenPairKnown(writer: Player, viewer: Player, post)
	local key = writer.UserId .. ":" .. viewer.UserId
	local waiting = pairWaits[key]
	if waiting then
		waiting[post] = true
		return
	end
	waiting = { [post] = true }
	pairWaits[key] = waiting
	-- Deferred, not spawned: this is called while a "post" / "sync" packet is being built, and if
	-- Roblox answers without yielding (a cached error, Studio's test ids) a spawned "said" would
	-- reach the phone before the post it belongs to, and be dropped there.
	task.defer(function()
		local ok = JamService.canChatWith(writer, viewer) -- never throws (pcall inside, cached)
		pairWaits[key] = nil
		if ok and writer.Parent and viewer.Parent then
			for waitingPost in waiting do
				sendSaid(waitingPost, viewer)
			end
		end
	end)
end

-- May `viewer` see text typed by `writerId` on `post` right now? Your own text always; otherwise the
-- writer must be in the server, neither of you shut the other out, and Roblox must let the pair
-- chat. Never yields: an unknown pair is false for now and sent later (whenPairKnown).
local function textAllowed(writerId: number, viewer: Player, post): boolean
	if writerId == viewer.UserId then
		return true
	end
	local writer = Players:GetPlayerByUserId(writerId)
	if not writer or shutOut(viewer, writer) or shutOut(writer, viewer) then
		return false
	end
	local known = JamService.cachedChatWith(writer, viewer)
	if known == nil then
		whenPairKnown(writer, viewer, post)
		return false
	end
	if not known then
		-- A "no" may be a passing web error (cached ChatPermissionRetrySeconds, then asked again):
		-- remember what it hid, so recheckHeld sends it if the fresh answer is yes.
		local key = writer.UserId .. ":" .. viewer.UserId
		local held = pairHeld[key]
		if not held then
			held = { writer = writer, viewer = viewer, posts = {} }
			pairHeld[key] = held
		end
		held.posts[post] = true
	end
	return known
end

-- From watchTextState: re-reads each held-back pair's answer (cachedChatWith asks Roblox again in the
-- background once it is stale) and sends the hidden text once it turns to yes. Never yields.
local function recheckHeld()
	for key, held in pairHeld do
		local writer, viewer = held.writer, held.viewer
		if writer.Parent ~= Players or viewer.Parent ~= Players then
			pairHeld[key] = nil
			continue
		end
		for post in held.posts do
			if postsById[post.id] ~= post then
				held.posts[post] = nil -- gone: nothing to send
			end
		end
		if not next(held.posts) then
			pairHeld[key] = nil
		elseif JamService.cachedChatWith(writer, viewer) == true then
			pairHeld[key] = nil
			for post in held.posts do
				sendSaid(post, viewer)
			end
		end
	end
end

-- The author's typed caption as `viewer` may see it, or nil.
local function textView(post, viewer: Player)
	local said = post.text
	if not said or not post.authorId or not textAllowed(post.authorId, viewer, post) then
		return nil
	end
	return { u = post.authorId, n = said.n, s = said.s }
end

-- The comments `viewer` may see: how many, and the last `limit` of them (all when nil).
local function commentsView(post, viewer: Player, limit: number?): (number, { any })
	local list = {}
	for _, comment in post.comments do
		if textAllowed(comment.u, viewer, post) then
			table.insert(list, { i = comment.i, u = comment.u, n = comment.n, s = comment.s })
		end
	end
	local count = #list
	if limit and count > limit then
		list = table.move(list, count - limit + 1, count, 1, {})
	end
	return count, list
end

-- Seconds left to add or change the caption, for the author only (nil for everyone else). 0 once
-- someone untagged themselves: the caption is closed for good, so it can't name them again.
local function editLeft(post, viewer: Player): number?
	if post.authorId ~= viewer.UserId or not post.postedAt then
		return nil
	end
	if post.captionLocked then
		return 0
	end
	return math.max(0, TX.CaptionEditSeconds - (os.clock() - post.postedAt))
end

-- Why `player` can't comment on `post` right now (a PhoneCatalog.Text line), or nil if they can.
-- Sent to each phone (nc) so the sheet says so instead of offering a box the server would refuse.
local function commentRefusal(post, player: Player): string?
	local author = authorOf(post)
	if author and author ~= player and (shutOut(author, player) or shutOut(player, author)) then
		return Text.cantComment -- someone who muted or blocked you can't be commented at
	end
	if #post.comments >= TX.MaxComments then
		return Text.commentsFull
	end
	if (post.commented[player.UserId] or 0) >= TX.CommentsEach then
		return Text.commentedAlready
	end
	return nil
end

-- The whole typed side of one post for one phone: { id, t, cn, c, ce, cm, nc }, or nil when this
-- phone doesn't have the post.
local function saidPacket(post, viewer: Player)
	if not viewer.Parent or postsById[post.id] ~= post or not canSee(viewer, post) then
		return nil
	end
	local count, list = commentsView(post, viewer, nil)
	return {
		id = post.id,
		t = textView(post, viewer),
		cn = count,
		c = list,
		ce = editLeft(post, viewer),
		cm = if canModerate(post, viewer.UserId) then true else nil, -- may remove anyone's comment here
		nc = commentRefusal(post, viewer), -- why the comment box isn't offered
	}
end

-- PhoneEvent "said": one post's typed side for one phone.
sendSaid = function(post, viewer: Player)
	if not PhoneEvent then
		return
	end
	local packet = saidPacket(post, viewer)
	if packet then
		PhoneEvent:FireClient(viewer, "said", packet)
	end
end

local function broadcastSaid(post)
	for _, viewer in Players:GetPlayers() do
		sendSaid(post, viewer)
	end
end

-- What one phone gets for a post: the shared data plus that viewer's own reaction.
local function serialize(post, viewer: Player)
	local count, shown = commentsView(post, viewer, TX.CommentsShown)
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
		t = textView(post, viewer), -- the author's typed caption { u, n, s }, filtered
		cn = count, -- comments this viewer may see...
		c = shown, -- ...and the last few of them { { i, u, n, s } }
		ce = editLeft(post, viewer),
		cm = if canModerate(post, viewer.UserId) then true else nil,
		nc = commentRefusal(post, viewer),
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

-- A short message about typed text. Its own event, so it never touches a draft that's posting.
local function textNote(player: Player, text: string)
	if player.Parent then
		PhoneEvent:FireClient(player, "textNote", { text = text })
	end
end

-- Whether this phone may show the text boxes, and how long until its next caption or comment:
-- PhoneEvent "textState" { can = true / false / nil (Roblox hasn't answered yet), wait = seconds }.
-- The phone's countdown is only a hint: the gate is textReadyAt, here.
local function sendTextState(player: Player)
	if not PhoneEvent or not player.Parent then
		return
	end
	local can = if TX.Enabled then JamService.cachedChat(player) else false
	canSent[player] = can
	PhoneEvent:FireClient(player, "textState", { can = can, wait = math.max(0, (textReadyAt[player] or 0) - os.clock()) })
end

-- A caption or comment refused before it reached the gate: say why, and send the real gate too,
-- because the phone greys its boxes out from SEND until a "textState" answers.
local function refuse(player: Player, text: string?)
	if text then
		textNote(player, text)
	end
	sendTextState(player)
end

-- Every Config.Phone.Text.StateCheckSeconds: a phone whose "can" changed since it was last told
-- (Roblox answered after an error, or a parent changed a setting) hears it, so one failed
-- CanUserChatAsync at join doesn't switch typing off for the whole session. cachedChat also asks
-- Roblox again in the background once the cached answer is stale. Text a pair's cached "no" hid is
-- re-checked here too (recheckHeld), so one failed CanUsersChatAsync doesn't hide it for good.
local function watchTextState()
	while true do
		task.wait(TX.StateCheckSeconds)
		for player, sent in canSent do
			if player.Parent ~= Players then
				canSent[player] = nil
			elseif TX.Enabled and JamService.cachedChat(player) ~= sent then
				sendTextState(player)
			end
		end
		recheckHeld()
	end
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
		postedAt = os.clock(), -- the caption's edit window starts here
		text = nil, -- { n, s }: the author's typed caption, filtered (setCaption)
		comments = {}, -- { { i, u, n, s, at } }, filtered, oldest first (onComment)
		commented = {}, -- [UserId] = comments that player left on this post
		textEpoch = 0, -- bumped when the caption is taken down (untag, cleared): a caption still in the filter is dropped
		captionLocked = false, -- true once someone untagged themselves: no caption can go up again
		untagged = {}, -- [UserId] = true: untagged themselves here (they can still remove comments)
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
	-- A city entry that stands for many small accounts (PhoneCityAccounts' Anyone and Fans): the
	-- actor says which handle posted. Paired entries keep each line with its own handle.
	local account = PhoneCatalog.Accounts[personalityId]
	if account.handles and #account.handles > 0 then
		local line = cap - (#PhoneCatalog.captionPool(kind, personalityId) - #account.lines)
		actors[1].h = if account.paired then math.clamp(line, 1, #account.handles) else rng:NextInteger(1, #account.handles)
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
	-- Someone typing a caption on their draft keeps it, and so does a snap they took: a new moment
	-- doesn't replace it.
	local current = drafts[player]
	if current and (current.composing or current.own) and now <= current.expires + 1 then
		return false
	end
	local kinds = kindAt[player]
	return not kinds or now - (kinds[kind] or -math.huge) >= (PC.KindCooldown[kind] or PC.DefaultKindCooldown)
end

-- Offers `player` a ready-made post about something that just happened to them.
-- spec = { actors = { actor }, roles = { me = 1, them = ?, npc = ?, ... }, x = { item?, event? },
-- look = { f?, s?, t? } (fields laid over the picked look) }
-- `own`: the player asked for it (a 📷 snap): no draft gap or kind cooldown, it replaces whatever
-- draft was waiting, it lives Config.PhoneCamera.DraftSeconds, and auto-drafts leave it alone.
-- Returns true if a draft was offered.
function PhoneService.offer(player: Player, kind: string, spec, own: boolean?): boolean
	if own then
		if not PC.Enabled or not PhoneEvent or not player.Parent or not PhoneCatalog.Moments[kind] or LobbyService.isInLobby(player) then
			return false
		end
	elseif not canOffer(player, kind) then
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
	if type(spec.look) == "table" then
		for field, value in spec.look do
			draft.look[field] = value
		end
	end
	local seconds = if own then CAM.DraftSeconds else PC.DraftSeconds
	draft.expires = now + seconds
	draft.own = own == true
	drafts[player] = draft
	if not own then
		draftAt[player] = now
		kinds[kind] = now
		kindAt[player] = kinds
	end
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
		seconds = seconds,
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
	sendTextState(player)
	if TX.Enabled and JamService.cachedChat(player) == nil then
		task.spawn(function()
			JamService.canChat(player) -- yields once, then cached
			sendTextState(player)
		end)
	end
end

--------------------------------------------------------------------------------------------------
-- Typed text: captions and comments
--------------------------------------------------------------------------------------------------

-- The one pipeline every caption and comment goes through. `text` is already TextFilter.clean'ed
-- and not empty. Spends the shared gate before anything yields (so a second submission can't slip
-- in while Roblox answers), checks the writer may chat, filters once, then re-checks that this
-- submission is still the current one and that `valid()` still holds before `apply(filtered)`.
-- On a failure nothing is published and only the short Retry wait is spent.
local function runText(player: Player, text: string, valid: () -> boolean, apply: (string) -> (), failText: string?)
	if not TX.Enabled then
		sendTextState(player)
		return
	end
	if LobbyService.isInLobby(player) then
		refuse(player) -- the phone is hidden there; this only puts its gate guess right
		return
	end
	local now = os.clock()
	local readyAt = textReadyAt[player] or 0
	if now < readyAt then
		-- A draft's caption (failText set) says it was posted without it, so it's added from the post.
		textNote(player, failText or string.format(Text.textWait, math.ceil(readyAt - now)))
		sendTextState(player)
		return
	end
	local spent = now + TX.Gap
	textReadyAt[player] = spent
	local function failed(message: string)
		if player.Parent and textReadyAt[player] == spent then
			textReadyAt[player] = os.clock() + TX.Retry
			textNote(player, message)
			sendTextState(player)
		end
	end
	if not JamService.canChat(player) then
		failed(Text.typingOff)
		return
	end
	if not player.Parent or textReadyAt[player] ~= spent then
		return
	end
	local filtered = TextFilter.broadcast(text, player.UserId)
	if not player.Parent or textReadyAt[player] ~= spent then
		return -- left, or a newer submission was handled meanwhile: drop this one
	end
	if not filtered then
		failed(failText or Text.textFailed)
		return
	end
	if not valid() then
		failed(Text.textGone)
		return
	end
	-- The minute runs from when the text actually shows, even if Roblox took a moment.
	textReadyAt[player] = os.clock() + TX.Gap
	apply(filtered)
	sendTextState(player)
end

-- Sets the author's typed caption on their post (already checked: theirs, inside the edit window).
local function setCaption(player: Player, post, text: string, fromDraft: boolean)
	local epoch = post.textEpoch
	runText(player, text, function()
		-- Not if someone untagged themselves (or the author cleared it) while Roblox was filtering:
		-- the caption could name the person who just asked to be left out.
		return postsById[post.id] == post and post.authorId == player.UserId and post.textEpoch == epoch and not post.captionLocked
	end, function(filtered: string)
		post.text = { n = player.DisplayName, s = filtered }
		broadcastSaid(post)
		textNote(player, Text.captionAdded)
	end, if fromDraft then Text.captionFailed else nil)
end

-- PhoneAction "compose" (draft id): the caption box on the draft was opened, so the draft lives
-- Config.Phone.Text.ComposeSeconds instead (once per draft) and no new moment replaces it.
local function onCompose(player: Player, draftId: number)
	local draft = drafts[player]
	if not TX.Enabled or not draft or draft.id ~= draftId or draft.composing then
		return
	end
	local now = os.clock()
	if now > draft.expires + 1 or JamService.cachedChat(player) == false then
		return
	end
	draft.composing = true
	draft.expires = math.max(draft.expires, now + TX.ComposeSeconds)
	PhoneEvent:FireClient(player, "draftTime", { id = draft.id, seconds = draft.expires - now })
end

-- PhoneAction "caption" { id, text }: the author adds, replaces or clears ("") the caption on their
-- own post, within Config.Phone.Text.CaptionEditSeconds of posting.
local function onCaption(player: Player, postId: number, raw: string)
	local post = postsById[postId]
	if not post or post.authorId ~= player.UserId then
		refuse(player, Text.textGone)
		return
	end
	if post.captionLocked then
		refuse(player, Text.captionLocked)
		return
	end
	if os.clock() - post.postedAt > TX.CaptionEditSeconds then
		refuse(player, Text.captionLate)
		return
	end
	local text, reason = TextFilter.clean(raw, TX.CaptionMax)
	if not text then
		refuse(player, if reason == "long" then Text.textLong else nil)
		return
	end
	if text == "" then
		-- Taking your own words down is free (no gate, nothing to filter).
		post.textEpoch += 1
		if post.text then
			post.text = nil
			broadcastSaid(post)
			textNote(player, Text.captionCleared)
		end
		sendTextState(player)
		return
	end
	setCaption(player, post, text, false)
end

-- PhoneAction "comment" { id, text }: a flat comment on a post. No replies: a comment is on the
-- post, never on another comment or addressed to a player.
local function onComment(player: Player, postId: number, raw: string)
	local post = postsById[postId]
	if not post or not canSee(player, post) then
		refuse(player, Text.textGone)
		return
	end
	local author = authorOf(post)
	local userId = player.UserId
	local why = commentRefusal(post, player)
	if why then
		refuse(player, why)
		sendSaid(post, player) -- the sheet then says why instead of offering the box
		return
	end
	local text, reason = TextFilter.clean(raw, TX.CommentMax)
	if not text or text == "" then
		refuse(player, if reason == "long" then Text.textLong else Text.textEmpty)
		return
	end
	runText(player, text, function()
		return postsById[post.id] == post and canSee(player, post) and commentRefusal(post, player) == nil
	end, function(filtered: string)
		nextCommentId += 1
		table.insert(post.comments, { i = nextCommentId, u = userId, n = player.DisplayName, s = filtered, at = workspace:GetServerTimeNow() })
		post.commented[userId] = (post.commented[userId] or 0) + 1
		broadcastSaid(post)
		textNote(player, Text.commentPosted)
		-- The author hears who commented, never what (banners show beside the closed phone), and only
		-- if they can see the comment: Roblox must let the pair chat, like the text itself.
		if author and author ~= player and not shutOut(author, player) then
			local function tell()
				if author.Parent and player.Parent and postsById[post.id] == post and not shutOut(author, player) then
					notify(author, {
						icon = "💬",
						text = string.format(Text.commented, player.DisplayName),
						post = post.id,
						from = userId,
					})
				end
			end
			local known = JamService.cachedChatWith(player, author)
			if known == true then
				tell()
			elseif known == nil then
				task.spawn(function()
					if JamService.canChatWith(player, author) then -- never throws (pcall inside, cached)
						tell()
					end
				end)
			end
		end
	end)
end

-- PhoneAction "uncomment" { id, cid }: the commenter takes their comment down, or the post's author
-- (or anyone the post names or named: canModerate) removes it. Free.
local function onUncomment(player: Player, postId: number, commentId: number)
	local post = postsById[postId]
	if not post then
		return
	end
	for index, comment in post.comments do
		if comment.i == commentId then
			if comment.u == player.UserId or canModerate(post, player.UserId) then
				table.remove(post.comments, index)
				broadcastSaid(post)
				textNote(player, Text.commentRemoved)
			end
			return
		end
	end
end

-- PhoneAction "comments" (post id): the phone opened a post's comments; it gets all it may see.
local function onComments(player: Player, postId: number)
	local post = postsById[postId]
	if post then
		sendSaid(post, player)
	end
end

local function onPost(player: Player, draftId: number, raw: string?)
	local draft = drafts[player]
	-- A refused post with a caption never reached the gate: the phone's boxes wait on a textState.
	if not draft or draft.id ~= draftId then
		notice(player, Text.gone, true)
		if raw ~= nil then
			refuse(player)
		end
		return
	end
	-- A second of grace for the round trip: the countdown on the phone hit zero at the same time.
	if os.clock() > draft.expires + 1 then
		drafts[player] = nil
		notice(player, Text.expired, true)
		if raw ~= nil then
			refuse(player)
		end
		return
	end
	local now = os.clock()
	if now - (postAt[player] or -math.huge) < PC.PostCooldown then
		notice(player, Text.tooFast)
		if raw ~= nil then
			refuse(player)
		end
		return
	end
	drafts[player] = nil
	postAt[player] = now
	-- Freshen the author's own name and car (they may have swapped cars since the draft).
	local actors = table.clone(draft.actors)
	actors[draft.roles.me or 1] = playerActor(player)
	local post = newPost(draft.kind, { actors = actors, roles = draft.roles, x = draft.x, look = draft.look }, player.UserId, draft.cap, draft.tags, draft.seed, draft.at)
	publish(post)
	PhoneEvent:FireClient(player, "posted", { draft = draftId })
	-- The typed caption follows: the post never waits on the filter, and a failure only drops it.
	if raw ~= nil then
		local text, reason = TextFilter.clean(raw, TX.CaptionMax)
		if text and text ~= "" then
			setCaption(player, post, text, true)
		else
			refuse(player, if reason == "long" then Text.textLong else nil)
		end
	end
end

-- PhoneAction "snap" { m, a, z, f }: the 📷 Camera's shutter. The server measures the moment itself
-- (PhoneCamera) and offers it as the player's own draft, with the zoom's shot and the filter they
-- picked (night vision only at night, like every post). Their words go on as the draft's typed
-- caption (onPost / onCompose), through the same filter and one-a-minute gate as every caption.
local function onSnap(player: Player, choice)
	if not CAM.Enabled then
		return
	end
	local now = os.clock()
	-- Half a second of slack: the phone counts the gap from the tap, this from arrival.
	if now - (snapAt[player] or -math.huge) < CAM.SnapGap - 0.5 then
		notice(player, PhoneSnap.Text.wait)
		return
	end
	snapAt[player] = now
	local spec, reason = PhoneCamera.capture(player, choice, playerActor, npcActor)
	if not spec then
		notice(player, PhoneSnap.Text[reason] or PhoneSnap.Text.failed)
		return
	end
	local filter = if PhoneCatalog.filterAllowed(choice.f, phaseAt(workspace:GetServerTimeNow())) then choice.f else "none"
	spec.look = { f = "photo", s = PhoneSnap.shotFor(choice.z), t = filter }
	if not PhoneService.offer(player, PhoneSnap.KIND, spec, true) then
		notice(player, PhoneSnap.Text.failed)
	end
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
	-- The author's typed caption may name the person who untagged, so it goes, and the caption is
	-- closed for good (captionLocked) so a new one can't name them straight back. One still in the
	-- filter is dropped too (setCaption checks textEpoch and the lock). They keep the right to take
	-- comments off the post (canModerate: post.untagged), since a comment can name them as well.
	post.textEpoch += 1
	post.captionLocked = true
	post.untagged[player.UserId] = true
	post.text = nil
	broadcastSaid(post) -- the caption, the author's closed edit window, the untagged player's 🗑️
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

-- A new block: the comments either of the two left anywhere disappear from the other's phone (the
-- phone hides them at once too; this keeps the server's copy of its view right). Once per pair per
-- session (textHidden): the phone hides a blocked player's words itself, so blocking the same
-- player again needs nothing from here, and flipping a block list can't make the server resend
-- every post. Each phone gets one "saids" packet with all the posts that changed, not one per post.
local function hideTextAcrossBlock(player: Player, userId: number)
	local done = textHidden[player]
	if not done then
		done = {}
		textHidden[player] = done
	end
	if done[userId] then
		return
	end
	done[userId] = true
	local other = Players:GetPlayerByUserId(userId)
	local mine, theirs = {}, {}
	for _, post in posts do
		for _, comment in post.comments do
			if comment.u == userId or comment.u == player.UserId then
				local forMe = saidPacket(post, player)
				if forMe then
					table.insert(mine, forMe)
				end
				local forThem = other and saidPacket(post, other)
				if forThem then
					table.insert(theirs, forThem)
				end
				break
			end
		end
	end
	if #mine > 0 then
		PhoneEvent:FireClient(player, "saids", { list = mine })
	end
	if other and #theirs > 0 then
		PhoneEvent:FireClient(other, "saids", { list = theirs })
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
			hideTextAcrossBlock(player, userId)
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
	if not PC.Enabled or typeof(action) ~= "string" or not (ACTIONS[action] or extraActions[action]) then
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
	local extra = extraActions[action]
	if extra and not ACTIONS[action] then
		extra(player, arg) -- the owner validates its own argument and adds its own limits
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
		if typeof(arg) ~= "table" or #arg > MAX_BLOCKS or not blocksLimit:allow(player) then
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
	elseif action == "post" and typeof(arg) == "table" then
		-- arg = { id = draft id, text = an optional typed caption }
		if not isId(arg.id) or (arg.text ~= nil and (typeof(arg.text) ~= "string" or #arg.text > TEXT_BYTES)) then
			return
		end
		onPost(player, arg.id, arg.text)
	elseif action == "caption" or action == "comment" then
		-- arg = { id = post id, text = what they typed }; TextFilter.clean checks the text itself.
		if typeof(arg) ~= "table" or not isId(arg.id) or typeof(arg.text) ~= "string" or #arg.text > TEXT_BYTES then
			return
		end
		if action == "caption" then
			onCaption(player, arg.id, arg.text)
		else
			onComment(player, arg.id, arg.text)
		end
	elseif action == "uncomment" then
		-- arg = { id = post id, cid = comment id }
		if typeof(arg) ~= "table" or not isId(arg.id) or not isId(arg.cid) then
			return
		end
		onUncomment(player, arg.id, arg.cid)
	elseif action == "snap" then
		-- arg = { m = mode, a = aim, z = zoom, f = filter }: ids only, never a position.
		if typeof(arg) ~= "table" then
			return
		end
		local choice = PhoneSnap.validChoice(arg.m, arg.a, arg.z, arg.f)
		if choice then
			onSnap(player, choice)
		end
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
	elseif action == "compose" then
		onCompose(player, arg)
	elseif action == "comments" then
		onComments(player, arg)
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

-- One of the city's accounts (PhoneCityAccounts), by its weight. nil when there are none.
local function randomCityAccount(): string?
	local list = {}
	for _, id in PhoneCatalog.CityAccountIds do
		table.insert(list, { id, PhoneCatalog.Accounts[id].weight or 1 })
	end
	return if #list > 0 then pickWeighted(list) else nil
end

-- NPC accounts post on a timer, picking the personalities that are actually on the road more often.
-- Config.Phone.CityAccounts.Share of those posts come from the city's accounts instead.
local function runNpcPoster()
	while true do
		task.wait(rng:NextNumber(PC.NpcPostEvery[1], PC.NpcPostEvery[2]))
		local city = PC.CityAccounts
		local cityId = if city and city.Enabled and rng:NextNumber() < city.Share then randomCityAccount() else nil
		if cityId then
			if #Players:GetPlayers() > 0 then
				npcPost("npc", cityId)
			end
		elseif #Players:GetPlayers() > 0 then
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
	textReadyAt[player], canSent[player], textHidden[player] = nil, nil, nil
	snapAt[player] = nil
	local userId = player.UserId
	mentionAt[userId], tagAt[userId] = nil, nil
	for _, list in blocks do
		list[userId] = nil
	end
	for _, list in textHidden do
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
			-- Their comments go with them too.
			local removed = false
			for commentIndex = #post.comments, 1, -1 do
				if post.comments[commentIndex].u == userId then
					table.remove(post.comments, commentIndex)
					removed = true
				end
			end
			if removed then
				broadcastSaid(post)
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Public (for TextsService)
--------------------------------------------------------------------------------------------------

-- Lets another service own a PhoneAction intent (TextsService: "textsList", "textsOpen"). The
-- handler runs after PhoneAction's type check of the action name and its RateLimiter, and must still
-- validate its own argument. Built-in actions can't be taken over.
function PhoneService.registerAction(action: string, handler: (Player, any) -> ())
	if not ACTIONS[action] then
		extraActions[action] = handler
	end
end

-- Does `listener` want nothing from `other`: blocked them on Roblox (their phone's report) or tuned
-- them out in the jam? One way only, so a caller can act on the side that did it and never tell the
-- other (a tune out is never announced to the muted player).
function PhoneService.shutsOut(listener: Player, other: Player): boolean
	return hasBlocked(listener, other.UserId) or JamService.isTunedOut(listener, other)
end

-- Did `userId` leave a comment on this post (still there) that `viewer` can see? A comment's
-- "↩️ Text" opens a private chat with its writer, so TextsService checks the comment is real, and
-- that it was really on the requester's phone (the post is visible to them and there's no block
-- either way), before counting the two as met. Never yields.
function PhoneService.hasCommentBy(postId: any, userId: number, viewer: Player): boolean
	local post = if isId(postId) then postsById[postId] else nil
	if not post or not canSee(viewer, post) then
		return false
	end
	local writer = Players:GetPlayerByUserId(userId)
	if not writer or shutOut(viewer, writer) or shutOut(writer, viewer) then
		return false
	end
	for _, comment in post.comments do
		if comment.u == userId then
			return true
		end
	end
	return false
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
	task.spawn(watchTextState)
	if DA and DA.Enabled then
		task.spawn(watchPhoneUp)
	end

	-- A few NPC posts from "earlier", so the first phone opened in a new server isn't empty.
	local now = workspace:GetServerTimeNow()
	if PC.CityAccounts and PC.CityAccounts.Enabled then
		-- The city's seed posts are the older ones, so the feed stays in time order.
		for index = PC.CityAccounts.SeedPosts, 1, -1 do
			local id = randomCityAccount()
			if id then
				npcPost("npc", id, nil, now - (index + PC.NpcSeedPosts) * rng:NextNumber(PC.NpcSeedSpacing[1], PC.NpcSeedSpacing[2]))
			end
		end
	end
	local used = {}
	for index = PC.NpcSeedPosts, 1, -1 do
		local id = randomPersonality(used)
		used[id] = true
		npcPost("npc", id, nil, now - index * rng:NextNumber(PC.NpcSeedSpacing[1], PC.NpcSeedSpacing[2]))
	end
	runNpcPoster()
end

return PhoneService
