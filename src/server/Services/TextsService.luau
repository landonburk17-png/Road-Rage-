--[[
	TextsService: the phone's Texts app on the server. Private messages between two players, as real
	chat on TextChatService (docs/PHONE_AND_FIRST_PERSON.md, "Texts"; Config.Phone.Texts).

	Why it looks like this
	  - Roblox's chat guidelines count "phones and messaging UIs" and "direct messages" as chat, which
	    must run on TextChatService, and conversation outside it can get a game taken down. So no
	    message ever goes through our remotes, our filter or our memory: the server only makes and
	    owns the private TextChannel, and Roblox delivers, filters (per recipient), blocks and draws
	    every message. Nothing here can read, log or store what anyone typed.
	  - Platform-integrated chat (opt-in now, on for every game from February 2027, required from May
	    2027) hides message text from game code and stops custom UIs drawing it. The phone therefore
	    shows each chat in a TextChannelWindow (Roblox renders it, input bar included), never in our
	    own bubbles. If a device can't make one, the chat still shows in Roblox's chat window.
	  - Replies under HonkGram comments: the guidelines say "Don't let comments support a reply
	    feature. Replies are a conversation and must meet the chat requirements". A public channel per
	    comment thread would be group chat between strangers that we can't mark as direct chat, and
	    it would be live-only next to a feed that keeps its comments. So comments stay flat, and a
	    comment's "↩️ Text" opens a private chat with its writer here (textsOpen with the post id).

	One chat = one TextChannel per pair, named RRText_<lowId>_<highId> (unique: two channels with
	the same name break the chat window), under TextChatService.RoadRageTexts. Before it opens:
	  - the pair must have met this session: next to each other in the jam (JamService neighbours,
	    which already count a passenger as sitting where their ride is), the same car (ride along),
	    the same party, or one commented on a post and the other pressed "↩️ Text" on it. Passengers
	    have no car of their own (getVehicle is nil on purpose); presence is all Texts needs.
	  - neither may be in the party lobby unless they're in the same party (the lobby's voice rule:
	    only your party hears you there; LobbyService.isInLobby / getParty);
	  - the requester hasn't blocked or tuned out the other (PhoneService.shutsOut);
	  - Roblox says yes: CanUserChatAsync for both (JamService's cache) and
	    CanUsersDirectChatAsync(requester, { other }) (cached here, Config.Phone.Texts.DirectCacheSeconds).
	    On a failed web call: allowed in Studio, refused live (JamService's rule). Then the channel is
	    marked SetDirectChatRequester(requester) BEFORE anyone is added, as the guidelines require,
	    so Roblox delivers only between users who may direct-chat with the requester.
	  - AddUserAsync for each; a nil source means that user has chat off, and the chat doesn't open.

	While it's open (every Config.Phone.Texts.CheckSeconds, and per message through
	ShouldDeliverCallback where the engine supports it): a player who blocks or tunes out the other,
	or goes into the lobby away from them, is taken out of the channel. Only that player's phone
	hears about it ("left"): a tune out is never announced to the muted player, who keeps their
	window, and Roblox's own block already stops delivery. After a block or tune out they come back
	only when one of them opens the chat again and both ways are clear; after the lobby they come
	back on their own once they're out of it (and get "joined" again) while the other is still in. A player who leaves closes their chats for both
	sides; a player over Config.Phone.Texts.MaxThreads closes their oldest.

	Messages (PhoneAction through PhoneService.registerAction, its RateLimiter first, then ours):
	  "textsList"   (no arg)                    -> PhoneEvent "texts" { k = "list", me, list }
	  "textsOpen"   UserId or { u, post }        -> "texts" { k = "open", u, n, ch } or { k = "refused", u, text }
	PhoneEvent "texts" also carries { k = "joined", u, n, ch } (someone opened a chat with you),
	{ k = "left", u } (you were taken out) and { k = "closed", u } (the channel is gone).
	me / list[i].s: "ok", "no" (Roblox says no or chat is off), "wait" (Roblox hasn't answered
	yet), "garage" (lobby rule), and me = "off" when Texts or TextChatService is off.
	Names only ever travel here; never typed words.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TextChatService = game:GetService("TextChatService")

local Shared = ReplicatedStorage:WaitForChild("RoadRage")
local Config = require(Shared:WaitForChild("Config"))
local PhoneCatalog = require(Shared:WaitForChild("PhoneCatalog"))
local Remotes = require(Shared:WaitForChild("Remotes"))
local RateLimiter = require(script.Parent.Parent:WaitForChild("Util"):WaitForChild("RateLimiter"))
local JamService = require(script.Parent:WaitForChild("JamService"))
local LobbyService = require(script.Parent:WaitForChild("LobbyService"))
local PhoneService = require(script.Parent:WaitForChild("PhoneService"))
local VehicleService = require(script.Parent:WaitForChild("VehicleService"))

local TS = Config.Phone.Texts
local Text = PhoneCatalog.Text
local IS_STUDIO = RunService:IsStudio()
local FOLDER_NAME = "RoadRageTexts"
local CHANNEL_PREFIX = "RRText_"
local ADD_WAIT = 8 -- seconds a second request waits for another one already adding the same player

local TextsService = {}

local met = {} -- [Player] = { [UserId] = os.clock() they last met }
local threads = {} -- [key] = { key, channel, a, b, members = { [Player] = TextSource }, adding, lobbyOut, openedAt, closed }
local threadsOf = {} -- [Player] = { [key] = true }
local direct = {} -- [requester Player] = { [UserId] = { ok, untilTime } } CanUsersDirectChatAsync answers
local checking = {} -- ["requesterId:otherId"] = true while a background check runs
local checks = 0
local opening = {} -- [Player] = the UserId their "textsOpen" is opening while it yields (one at a time)
local folder: Folder? = nil
local warned = {} -- [reason] = true: each [RoadRage] warning once
local PhoneEvent = nil -- RemoteEvent, set in start()

local openLimit = RateLimiter.new(TS.OpensPerMinute, 60)
local listLimit = RateLimiter.new(TS.ListsPerTenSeconds, 10)

--------------------------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------------------------

local function warnOnce(reason: string, text: string)
	if not warned[reason] then
		warned[reason] = true
		warn("[RoadRage] Texts: " .. text)
	end
end

-- A UserId: whole and finite. Studio's test players have negative ones.
local function isUserId(value: any): boolean
	return typeof(value) == "number" and value == value and value % 1 == 0 and value ~= 0 and math.abs(value) < 2 ^ 53
end

-- Is this game on TextChatService (not the legacy chat)? Custom TextChannels need it.
local function chatOn(): boolean
	local ok, version = pcall(function()
		return TextChatService.ChatVersion
	end)
	return ok and version == Enum.ChatVersion.TextChatService
end

local function pairKey(a: Player, b: Player): string
	local low, high = math.min(a.UserId, b.UserId), math.max(a.UserId, b.UserId)
	return low .. "_" .. high
end

local function here(player: Player): boolean
	return player.Parent == Players
end

-- The party lobby: only your party can reach you there (LobbyService's voice rule, for text).
local function lobbyOk(a: Player, b: Player): boolean
	if not LobbyService.isInLobby(a) and not LobbyService.isInLobby(b) then
		return true
	end
	return table.find(LobbyService.getParty(a), b) ~= nil
end

local function otherOf(thread, member: Player): Player
	return if thread.a == member then thread.b else thread.a
end

local function send(player: Player, data)
	if PhoneEvent and here(player) then
		PhoneEvent:FireClient(player, "texts", data)
	end
end

local function getFolder(): Folder
	if folder and folder.Parent then
		return folder
	end
	local made = Instance.new("Folder")
	made.Name = FOLDER_NAME
	made.Parent = TextChatService
	folder = made
	return made
end

--------------------------------------------------------------------------------------------------
-- Roblox's direct-chat permission (CanUsersDirectChatAsync), cached per requester and other
--------------------------------------------------------------------------------------------------

-- Yields. Server only: "may these users direct-chat with the requester?" (age checks, age groups,
-- privacy settings, blocks). Roblox applies the same rule again inside the channel.
local function askDirect(requester: Player, other: Player): boolean
	local byOther = direct[requester]
	local known = byOther and byOther[other.UserId]
	if known and os.clock() < known.untilTime then
		return known.ok
	end
	local ok, result = pcall(function()
		return TextChatService:CanUsersDirectChatAsync(requester.UserId, { other.UserId })
	end)
	local allowed, ttl
	if ok then
		allowed = typeof(result) == "table" and table.find(result, other.UserId) ~= nil
		ttl = TS.DirectCacheSeconds
	else
		allowed = IS_STUDIO -- Studio's test players can't be asked; live, a failed call says no
		ttl = TS.DirectRetrySeconds
	end
	if here(requester) and here(other) then
		byOther = direct[requester] or {}
		direct[requester] = byOther
		byOther[other.UserId] = { ok = allowed, untilTime = os.clock() + ttl }
	end
	return allowed
end

-- Never yields: the cached answer, or nil while one is asked for in the background (a few at a time).
local function cachedDirect(requester: Player, other: Player): boolean?
	local byOther = direct[requester]
	local known = byOther and byOther[other.UserId]
	local fresh = known ~= nil and os.clock() < known.untilTime
	if not fresh then
		local key = requester.UserId .. ":" .. other.UserId
		if not checking[key] and checks < TS.ChecksAtOnce then
			checking[key] = true
			checks += 1
			task.spawn(function()
				askDirect(requester, other) -- never throws: the web call is in pcall
				checking[key] = nil
				checks -= 1
			end)
		end
	end
	return if known then known.ok else nil -- a stale answer stands while the fresh one comes
end

--------------------------------------------------------------------------------------------------
-- Contacts: who met whom this session
--------------------------------------------------------------------------------------------------

local function note(player: Player, other: Player, now: number)
	local list = met[player]
	if not list then
		list = {}
		met[player] = list
	end
	list[other.UserId] = now
	local count, oldest, oldestAt = 0, nil, math.huge
	for userId, at in list do
		count += 1
		if at < oldestAt then
			oldest, oldestAt = userId, at
		end
	end
	if count > TS.MaxContacts and oldest then
		list[oldest] = nil
	end
end

local function meet(a: Player, b: Player)
	if a == b or not here(a) or not here(b) then
		return
	end
	local now = os.clock()
	note(a, b, now)
	note(b, a, now)
end

local function hasMet(player: Player, other: Player): boolean
	local list = met[player]
	return list ~= nil and list[other.UserId] ~= nil
end

-- Every ContactScanSeconds: jam neighbours, the people in your car, your party.
local function scanContacts()
	while true do
		task.wait(TS.ContactScanSeconds)
		local cars = {} -- [driver] = { riders }
		for _, player in Players:GetPlayers() do
			if not LobbyService.isInLobby(player) then
				for _, entry in JamService.getNeighbors(player) do
					meet(player, entry.player)
				end
				local driver = VehicleService.getRideDriver(player)
				if driver and driver ~= player then
					meet(player, driver)
					cars[driver] = cars[driver] or {}
					table.insert(cars[driver], player)
				end
			end
			for _, member in LobbyService.getParty(player) do
				meet(player, member)
			end
		end
		for _, riders in cars do
			for i = 1, #riders do
				for j = i + 1, #riders do
					meet(riders[i], riders[j])
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Channels
--------------------------------------------------------------------------------------------------

local function closeThread(thread)
	if thread.closed then
		return
	end
	thread.closed = true
	threads[thread.key] = nil
	for _, member in { thread.a, thread.b } do
		local mine = threadsOf[member]
		if mine then
			mine[thread.key] = nil
		end
		if thread.members[member] then
			send(member, { k = "closed", u = otherOf(thread, member).UserId })
		end
	end
	table.clear(thread.members)
	thread.channel:Destroy()
end

-- Takes one player out of a chat (their TextSource goes). Only their phone hears about it.
local function removeMember(thread, member: Player)
	local source = thread.members[member]
	if not source then
		return
	end
	thread.members[member] = nil
	local mine = threadsOf[member]
	if mine then
		mine[thread.key] = nil
	end
	pcall(source.Destroy, source)
	send(member, { k = "left", u = otherOf(thread, member).UserId })
	if next(thread.members) == nil and next(thread.adding) == nil then
		closeThread(thread)
	end
end

-- May `listener` get messages `sender` writes in our chats? (Roblox's own checks run on top.)
local function deliverable(sender: Player, listener: Player): boolean
	return not PhoneService.shutsOut(listener, sender) and lobbyOk(sender, listener)
end

local function createThread(requester: Player, other: Player)
	local key = pairKey(requester, other)
	local channel = Instance.new("TextChannel")
	channel.Name = CHANNEL_PREFIX .. key
	-- Every direct chat is marked with its requester before anyone joins (Roblox's chat guidelines):
	-- that applies the right privacy settings to the whole channel.
	local marked = pcall(function()
		channel:SetDirectChatRequester(requester)
	end)
	if not marked then
		channel:Destroy()
		warnOnce("requester", "TextChannel:SetDirectChatRequester failed; no private chat opens without it")
		return nil
	end
	-- Per message, where the engine allows it: a block, tune out or the lobby stops delivery at once
	-- (the CheckSeconds watcher takes the player out of the channel too, which works everywhere).
	-- It reads only who sent it and who it's for, never the text.
	pcall(function()
		channel.ShouldDeliverCallback = function(message: TextChatMessage, target: TextSource): boolean
			local from = message.TextSource
			local sender = from and Players:GetPlayerByUserId(from.UserId)
			local listener = target and Players:GetPlayerByUserId(target.UserId)
			if not sender or not listener or sender == listener then
				return true
			end
			return deliverable(sender, listener)
		end
	end)
	channel.Parent = getFolder()
	local thread = {
		key = key,
		channel = channel,
		a = requester,
		b = other,
		members = {},
		adding = {},
		lobbyOut = {}, -- [Player] = true: taken out for the party lobby, rejoined when they leave it
		openedAt = os.clock(),
		closed = false,
	}
	threads[key] = thread
	return thread
end

-- Adds `member` to the chat if they aren't in it. Yields (AddUserAsync). false = they couldn't be
-- added (chat off for them, or it failed); a source made after the chat closed is thrown away.
local function ensureMember(thread, member: Player): boolean
	if thread.members[member] then
		return true
	end
	if thread.adding[member] then
		local deadline = os.clock() + ADD_WAIT
		while thread.adding[member] and os.clock() < deadline do
			task.wait(0.1)
		end
		return thread.members[member] ~= nil
	end
	thread.adding[member] = true
	local ok, source = pcall(function()
		return thread.channel:AddUserAsync(member.UserId)
	end)
	thread.adding[member] = nil
	local added = ok and typeof(source) == "Instance"
	if thread.closed or not here(member) then
		if added then
			pcall(source.Destroy, source)
		end
		return false
	end
	if not added then
		return false
	end
	thread.members[member] = source
	thread.lobbyOut[member] = nil
	threadsOf[member] = threadsOf[member] or {}
	threadsOf[member][thread.key] = true
	return true
end

-- Does this chat count toward `player`'s MaxThreads? Not once the other side is out for good (a
-- block or tune out leaves the muted player alone in it, unannounced): otherwise a player muted by
-- a few people could never be texted again. Out for the lobby still counts: they come back.
local function counts(thread, player: Player): boolean
	local other = otherOf(thread, player)
	return thread.members[other] ~= nil or thread.lobbyOut[other] == true or thread.adding[other] == true
end

local function threadCount(player: Player): number
	local count = 0
	for key in threadsOf[player] or {} do
		local thread = threads[key]
		if thread and counts(thread, player) then
			count += 1
		end
	end
	return count
end

local function oldestThread(player: Player)
	local oldest = nil
	for key in threadsOf[player] or {} do
		local thread = threads[key]
		if thread and counts(thread, player) and (not oldest or thread.openedAt < oldest.openedAt) then
			oldest = thread
		end
	end
	return oldest
end

-- Why `player` can't open a chat with `other` right now (a PhoneCatalog.Text string), or nil.
-- Never says whether the other side shut the player out: that stays Roblox's silent block.
local function refusal(player: Player, other: Player): string?
	if not here(other) then
		return Text.textsGone
	end
	if PhoneService.shutsOut(player, other) then
		return Text.textsShutOut
	end
	if not lobbyOk(player, other) then
		return Text.textsGarage
	end
	return nil
end

-- Opens (or rejoins) the chat. Yields. Returns a refusal string, or nil when it's open.
local function openThread(player: Player, other: Player): string?
	local why = refusal(player, other)
	if why then
		return why
	end
	if not JamService.canChat(player) then
		return Text.textsChatOff
	end
	if not JamService.canChat(other) or not askDirect(player, other) then
		return Text.textsCant
	end
	-- Those yielded: check everything that could have changed meanwhile.
	if not here(player) then
		return nil
	end
	why = refusal(player, other)
	if why then
		return why
	end

	local key = pairKey(player, other)
	local thread = threads[key]
	if not thread then
		if threadCount(other) >= TS.MaxThreads then
			return Text.textsCant -- never close a third player's chat for someone else
		end
		if threadCount(player) >= TS.MaxThreads then
			local oldest = oldestThread(player)
			if oldest then
				closeThread(oldest)
			end
		end
		thread = createThread(player, other)
		if not thread then
			return Text.textsCant
		end
	end
	thread.openedAt = os.clock()
	if not ensureMember(thread, player) then
		if next(thread.members) == nil and next(thread.adding) == nil then
			closeThread(thread)
		end
		return Text.textsCant
	end
	-- The other side comes in (back) only if nothing stands between them either way.
	local otherIn = thread.members[other] ~= nil
	if not otherIn and deliverable(player, other) and deliverable(other, player) then
		otherIn = ensureMember(thread, other)
		if not otherIn and not thread.closed then
			-- Roblox wouldn't add them (chat off, or the call failed): don't leave the player writing
			-- to nobody. Saying so gives nothing away, because a block or tune out never gets here.
			closeThread(thread)
			return Text.textsCant
		end
	end
	if thread.closed then
		return Text.textsClosed
	end
	send(player, { k = "open", u = other.UserId, n = other.DisplayName, ch = thread.channel.Name })
	if otherIn then
		meet(player, other) -- both contact lists keep each other while they talk
		send(other, { k = "joined", u = player.UserId, n = player.DisplayName, ch = thread.channel.Name })
	end
	return nil
end

-- Every CheckSeconds: takes out anyone who blocked or tuned out the other or went into the lobby
-- away from them, and closes chats whose players left.
local function watchThreads()
	while true do
		task.wait(TS.CheckSeconds)
		for _, thread in threads do
			local a, b = thread.a, thread.b
			if not here(a) or not here(b) then
				closeThread(thread)
			else
				for _, member in { a, b } do
					local other = otherOf(thread, member)
					if thread.closed then
						break
					end
					if thread.members[member] then
						local shut = PhoneService.shutsOut(member, other)
						local lobbyOut = LobbyService.isInLobby(member) and not lobbyOk(member, other)
						if shut or lobbyOut then
							-- Out for the lobby only: they come back on their own once they leave it
							-- (below), so the other side's texts don't vanish after a trip to the garage.
							thread.lobbyOut[member] = if shut then nil else true
							removeMember(thread, member)
						end
					elseif
						thread.lobbyOut[member]
						and not thread.adding[member]
						and thread.members[other]
						and lobbyOk(member, other)
						and deliverable(member, other)
						and deliverable(other, member)
					then
						thread.lobbyOut[member] = nil
						task.spawn(function()
							-- Yields (AddUserAsync); ensureMember throws nothing (pcall inside).
							if ensureMember(thread, member) and not thread.closed then
								meet(member, other)
								send(member, { k = "joined", u = other.UserId, n = other.DisplayName, ch = thread.channel.Name })
							end
						end)
					end
				end
			end
		end
	end
end

--------------------------------------------------------------------------------------------------
-- Phone intents
--------------------------------------------------------------------------------------------------

-- What this player's phone may show about chat: "off", "ok", "no" or "wait". Never yields.
local function myState(player: Player): string
	if not TS.Enabled or not chatOn() then
		return "off"
	end
	local can = JamService.cachedChat(player)
	return if can == nil then "wait" elseif can then "ok" else "no"
end

local function statusFor(player: Player, other: Player): string
	if not lobbyOk(player, other) then
		return "garage"
	end
	local theirs = JamService.cachedChat(other)
	local pair = cachedDirect(player, other)
	if theirs == false or pair == false then
		return "no"
	end
	return if theirs and pair then "ok" else "wait"
end

local function sendList(player: Player)
	local me = myState(player)
	local rows = {}
	for userId, at in met[player] or {} do
		local other = Players:GetPlayerByUserId(userId)
		-- Someone you blocked or tuned out isn't listed. Someone who did it to you still is, the
		-- same as everyone else: a tune out is never announced to the muted player.
		if other and other ~= player and not PhoneService.shutsOut(player, other) then
			local key = pairKey(player, other)
			local thread = threads[key]
			table.insert(rows, {
				u = userId,
				n = other.DisplayName,
				s = if me == "ok" then statusFor(player, other) elseif me == "wait" then "wait" else "no",
				ch = if thread and thread.members[player] then thread.channel.Name else nil,
				at = at,
			})
		end
	end
	-- Every chat they're in is listed even if its partner dropped out of `met` (MaxContacts), or the
	-- phone would have no row to open it from and its unread count would never clear.
	for key in threadsOf[player] or {} do
		local thread = threads[key]
		local other = thread and otherOf(thread, player)
		if other and here(other) and not (met[player] and met[player][other.UserId]) and not PhoneService.shutsOut(player, other) then
			table.insert(rows, {
				u = other.UserId,
				n = other.DisplayName,
				s = if me == "ok" then statusFor(player, other) elseif me == "wait" then "wait" else "no",
				ch = thread.channel.Name,
				at = thread.openedAt,
			})
		end
	end
	table.sort(rows, function(x, y)
		return x.at > y.at -- most recently met first
	end)
	for _, row in rows do
		row.at = nil
	end
	send(player, { k = "list", me = me, list = rows })
end

local function onOpen(player: Player, arg: any)
	-- arg = UserId, or { u = UserId, post = post id } from a comment's "↩️ Text".
	local userId, postId = arg, nil
	if typeof(arg) == "table" then
		userId, postId = arg.u, arg.post
	end
	if not isUserId(userId) or userId == player.UserId then
		return
	end
	local function refuse(text: string)
		send(player, { k = "refused", u = userId, text = text })
	end
	if opening[player] == userId then
		return -- the same chat is already opening: its answer covers this tap too
	elseif opening[player] then
		-- One open at a time. Still answered: the phone now waits on this one ("Opening..."), and
		-- a silent drop would leave it hanging until OpenWait and then say it failed.
		refuse(Text.textsTooFast)
		return
	end
	if not openLimit:allow(player) then
		refuse(Text.textsTooFast)
		return
	end
	if myState(player) == "off" then
		refuse(Text.textsNoChat)
		return
	end
	local other = Players:GetPlayerByUserId(userId)
	if not other then
		refuse(Text.textsGone)
		return
	end
	-- "↩️ Text" on a comment counts as meeting its writer, if the comment is really theirs.
	if postId ~= nil and PhoneService.hasCommentBy(postId, userId, player) then
		meet(player, other)
	end
	if not hasMet(player, other) then
		refuse(Text.textsCant)
		return
	end
	opening[player] = userId
	local ok, why = pcall(openThread, player, other)
	opening[player] = nil
	if not ok then
		warnOnce("open", "opening a chat failed: " .. tostring(why))
		refuse(Text.textsCant)
	elseif why then
		refuse(why)
	end
end

local function onLeave(player: Player)
	for key in threadsOf[player] or {} do
		local thread = threads[key]
		if thread then
			closeThread(thread)
		end
	end
	threadsOf[player], met[player], direct[player], opening[player] = nil, nil, nil, nil
	local userId = player.UserId
	for _, list in met do
		list[userId] = nil
	end
	for _, byOther in direct do
		byOther[userId] = nil
	end
end

--------------------------------------------------------------------------------------------------
-- Lifecycle
--------------------------------------------------------------------------------------------------

function TextsService.start()
	if not Config.Phone.Enabled or not TS.Enabled then
		return
	end
	if not chatOn() then
		warnOnce("version", "TextChatService.ChatVersion isn't TextChatService, so the Texts app stays off")
	end
	PhoneEvent = Remotes.event("PhoneEvent")
	PhoneService.registerAction("textsList", function(player: Player, _arg: any)
		if listLimit:allow(player) then
			sendList(player)
		end
	end)
	PhoneService.registerAction("textsOpen", onOpen)
	Players.PlayerRemoving:Connect(onLeave)
	task.spawn(watchThreads)
	scanContacts()
end

return TextsService
