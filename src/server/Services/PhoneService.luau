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

	Server rules
	  - Every PhoneAction is type-checked (typeof, NaN, whole numbers, known ids) and rate-limited
	    (RateLimiter + per-action cooldowns). Drafts are the server's: a client can only post a draft
	    id the server offered it, before it expires.
	  - At most Config.Phone.MaxPosts posts are kept; the oldest go first.
	  - Anyone tagged in a post can untag themselves ("untag": their actor becomes "someone"), and an
	    author can delete their own post. A post never names someone who tuned its author out
	    (JamService's tune out), and a tuned-out author's posts don't reach that listener's feed.
	  - Players in the party lobby get no drafts. Nothing here changes driving.
	  - Every emoji in PhoneCatalog is checked against Emoji 12.0 at startup (PhoneCatalog.check).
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
local SabotageService = require(script.Parent:WaitForChild("SabotageService"))
local TrafficService = require(script.Parent:WaitForChild("TrafficService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local PC = Config.Phone

local PhoneService = {}

local rng = Random.new()
local posts = {} -- oldest first; see newPost for the fields
local postsById = {} -- [id] = post
local nextPostId = 0
local nextDraftId = 0
local drafts = {} -- [Player] = { id, kind, actors, roles, cap, tags, x, seed, expires }
local draftAt = {} -- [Player] = os.clock() of the last draft offered
local kindAt = {} -- [Player] = { [kind] = os.clock() }
local postAt = {} -- [Player] = os.clock() of their last post
local syncAt = {} -- [Player] = os.clock() of their last sync
local notifyAt = {} -- [Player] = os.clock() of their last notification
local mentionAt = {} -- [UserId] = os.clock() an NPC post last named them
local recentCaptions = {} -- [kind .. "/" .. key] = { caption indexes used lately } (no quick repeats)
local seenEvents = {} -- [roadside event id] = true

local actionLimit = RateLimiter.new(PC.ActionsPerSecond, 1)
local reactLimit = RateLimiter.new(4, 1)

local PhoneEvent = nil -- RemoteEvent, set in start()

local ACTIONS = { sync = true, post = true, dismiss = true, react = true, untag = true, delete = true }
-- How NPC accounts react (weights): mostly laughing, sometimes a heart, rarely a clown.
local NPC_REACTIONS = { { "lol", 5 }, { "love", 3 }, { "clown", 2 }, { "rage", 1 } }

--------------------------------------------------------------------------------------------------
-- Small helpers
--------------------------------------------------------------------------------------------------

-- A whole, finite number (post and draft ids).
local function isId(value: any): boolean
	return typeof(value) == "number" and value == value and value % 1 == 0 and value > 0 and value < 2 ^ 53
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
	local keep = math.min(4, count - 1)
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

-- A tuned-out author's posts don't reach the listener who tuned them out, unless the post is
-- about that listener (so they can still untag themselves).
local function canSee(viewer: Player, post): boolean
	local author = authorOf(post)
	if author and author ~= viewer and JamService.isTunedOut(viewer, author) then
		return isTagged(post, viewer.UserId)
	end
	return true
end

-- What one phone gets for a post: the shared data plus that viewer's own reaction.
local function serialize(post, viewer: Player)
	return {
		id = post.id,
		at = post.at,
		kind = post.kind,
		actors = post.actors,
		roles = post.roles,
		cap = post.cap,
		tags = post.tags,
		x = post.x,
		seed = post.seed,
		r = post.r,
		mine = post.reactors[viewer.UserId],
	}
end

local function notify(player: Player, payload)
	if not player.Parent then
		return
	end
	local now = os.clock()
	if now - (notifyAt[player] or -math.huge) < PC.NotifyGap then
		return -- a flood of reactions: the phone already buzzed a moment ago
	end
	notifyAt[player] = now
	PhoneEvent:FireClient(player, "notify", payload)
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
	local index = table.find(posts, post)
	if index then
		table.remove(posts, index)
	end
end

local function reactNpc(post, personalityId: string)
	if not postsById[post.id] then
		return -- deleted, or pushed out of the feed
	end
	local key = "npc:" .. personalityId
	if post.reactors[key] then
		return
	end
	local reaction = pickWeighted(NPC_REACTIONS)
	post.reactors[key] = reaction
	post.r[reaction] += 1
	for _, viewer in Players:GetPlayers() do
		if canSee(viewer, post) then
			PhoneEvent:FireClient(viewer, "reactions", { id = post.id, r = post.r, mine = post.reactors[viewer.UserId] })
		end
	end
	local author = authorOf(post)
	local personality = DriverPersonalities.ById[personalityId]
	local emoji = PhoneCatalog.ReactionById[reaction].emoji
	if author and personality then
		notify(author, {
			icon = personality.emoji,
			text = string.format("%s %s %s'd your post", personality.emoji, personality.displayName, emoji),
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
	-- Respect tune out: nobody is named in a post by someone they tuned out.
	local author = authorOf(post)
	if author then
		for index, actor in post.actors do
			if index ~= post.roles.me and actor.k == "p" then
				local tagged = Players:GetPlayerByUserId(actor.u)
				if tagged and JamService.isTunedOut(tagged, author) then
					post.actors[index] = { k = "x" }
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
					text = string.format("📸 %s posted about you", authorName),
					post = post.id,
					tagged = true,
				})
			end
		end
	end

	if author then
		scheduleNpcReactions(post)
	end
end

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
	publish(newPost(kind, { actors = actors, roles = roles }, nil, cap, pickTags(kind), rng:NextInteger(1, 1e6), at))
end

--------------------------------------------------------------------------------------------------
-- Drafts
--------------------------------------------------------------------------------------------------

-- Offers `player` a ready-made post about something that just happened to them.
-- spec = { actors = { actor }, roles = { me = 1, them = ?, npc = ?, ... }, x = { item?, event? } }
-- Returns true if a draft was offered.
function PhoneService.offer(player: Player, kind: string, spec): boolean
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
	local kinds = kindAt[player] or {}
	if now - (kinds[kind] or -math.huge) < (PC.KindCooldown[kind] or 30) then
		return false
	end
	local draft = {
		kind = kind,
		actors = spec.actors,
		roles = spec.roles,
		x = spec.x or {},
	}
	local cap = pickCaption(kind, PhoneCatalog.captionKey(draft))
	if not cap then
		return false
	end
	nextDraftId += 1
	draft.id = nextDraftId
	draft.cap = cap
	draft.tags = pickTags(kind)
	draft.seed = rng:NextInteger(1, 1e6)
	draft.expires = now + PC.DraftSeconds
	drafts[player] = draft
	draftAt[player] = now
	kinds[kind] = now
	kindAt[player] = kinds
	PhoneEvent:FireClient(player, "draft", {
		id = draft.id,
		at = workspace:GetServerTimeNow(),
		kind = kind,
		actors = draft.actors,
		roles = draft.roles,
		cap = draft.cap,
		tags = draft.tags,
		x = draft.x,
		seed = draft.seed,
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
		notice(player, "That moment's gone. Catch the next one! 📸", true)
		return
	end
	-- A second of grace for the round trip: the countdown on the phone hit zero at the same time.
	if os.clock() > draft.expires + 1 then
		drafts[player] = nil
		notice(player, "Too slow! That moment expired. 📸", true)
		return
	end
	local now = os.clock()
	if now - (postAt[player] or -math.huge) < PC.PostCooldown then
		notice(player, "Posting too fast. Give it a second.")
		return
	end
	drafts[player] = nil
	postAt[player] = now
	-- Freshen the author's own name and car (they may have swapped cars since the draft).
	local actors = table.clone(draft.actors)
	actors[draft.roles.me or 1] = playerActor(player)
	publish(newPost(draft.kind, { actors = actors, roles = draft.roles, x = draft.x }, player.UserId, draft.cap, draft.tags, draft.seed))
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
	if before then
		post.r[before] = math.max(0, post.r[before] - 1)
	end
	if after then
		post.r[after] += 1
	end
	post.reactors[player.UserId] = after
	for _, viewer in Players:GetPlayers() do
		if canSee(viewer, post) then
			PhoneEvent:FireClient(viewer, "reactions", { id = post.id, r = post.r, mine = post.reactors[viewer.UserId] })
		end
	end

	local author = authorOf(post)
	if not author or not after then
		return
	end
	-- One notification per person per post, however often they change their mind; none from
	-- someone the author tuned out.
	if not post.told[player.UserId] and not JamService.isTunedOut(author, player) then
		post.told[player.UserId] = true
		notify(author, {
			icon = PhoneCatalog.ReactionById[after].emoji,
			text = string.format("%s %s'd your post", player.DisplayName, PhoneCatalog.ReactionById[after].emoji),
			post = post.id,
		})
	end
	local total = 0
	for _, count in post.r do
		total += count
	end
	if not post.hot and total >= PC.HotAt then
		post.hot = true
		task.delay(PC.NotifyGap + 0.1, function()
			if author.Parent and postsById[post.id] then
				notify(author, { icon = "🔥", text = "🔥 Your post is heating up!", post = post.id })
			end
		end)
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
	for _, viewer in Players:GetPlayers() do
		if canSee(viewer, post) or viewer == player then
			PhoneEvent:FireClient(viewer, "update", { id = post.id, actors = post.actors })
		end
	end
	notice(player, "🏷️ Untagged. You're just \"someone\" in that post now.")
end

local function onDelete(player: Player, postId: number)
	local post = postsById[postId]
	if not post or post.authorId ~= player.UserId then
		return
	end
	removePost(post)
	PhoneEvent:FireAllClients("remove", { id = postId })
end

-- Every PhoneAction: (action, arg). Unknown actions and malformed arguments are dropped.
local function onAction(player: Player, action: any, arg: any)
	if not PC.Enabled or typeof(action) ~= "string" or not ACTIONS[action] then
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
		if ahead > 0 and ahead < PC.BrakeCheckAhead and math.abs(offset.X) < PC.BrakeCheckWidth and math.abs(offset.Y) < 12 then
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
	local personalityId = npcAhead(player) or "BrakeChecker"
	PhoneService.offer(player, "brakeCheck", {
		actors = { playerActor(player), npcActor(personalityId) },
		roles = { me = 1, npc = 2 },
	})
	-- ...and the NPC brags about it.
	if rng:NextNumber() < PC.NpcBragChance then
		task.delay(rng:NextNumber(4, 9), npcPost, "npcBrag", personalityId, player)
	end
end

local function onRageMode(player: Player)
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
		task.delay(rng:NextNumber(6, 11), npcPost, "npcFlung", flung, player)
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

function PhoneService.init()
	for _, text in PhoneCatalog.check() do
		warn("[RoadRage] PhoneCatalog: emoji newer than Emoji 12.0 (Roblox draws nothing): " .. text)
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

	Players.PlayerRemoving:Connect(function(player)
		drafts[player], draftAt[player], kindAt[player], postAt[player] = nil, nil, nil, nil
		syncAt[player], notifyAt[player] = nil, nil
	end)

	-- A few NPC posts from "earlier", so the first phone opened in a new server isn't empty.
	local now = workspace:GetServerTimeNow()
	local used = {}
	for index = PC.NpcSeedPosts, 1, -1 do
		local id = randomPersonality(used)
		used[id] = true
		npcPost("npc", id, nil, now - index * rng:NextNumber(50, 90))
	end
	runNpcPoster()
end

return PhoneService
