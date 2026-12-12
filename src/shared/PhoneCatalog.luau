--!strict
--[[
	PhoneCatalog: the in-car phone's content. The apps on the home screen, the Feed's reactions, every
	caption the game writes, the NPC accounts and how each kind of post is staged. Numbers live in
	Config.Phone; code lives in PhoneService (server) and PhoneController + Controllers/Phone (client).

	The Feed's rule: posts write themselves. Something happens to you (brake-checked, splashed,
	sabotaged, Rage Mode, a UFO beside the jam) and the server offers you a ready-made post. The
	game caption is ALWAYS written by the game from the templates below, never typed by a player, so
	every player can see it without a chat permission (docs/PHONE_AND_FIRST_PERSON.md, "The Feed").
	Since 2026-12-04 a player may add their own typed line beside it (an optional caption on their
	own post) and leave flat comments on posts. Those are not in this catalog and never go through
	`render`, Formats or picture text: PhoneService filters them on the server (Util/TextFilter),
	holds them on the post (post.text, post.comments) and sends each phone only what that viewer may
	see; the Feed draws them apart from the game's caption, under the writer's name. The strings in
	Text below are game notices about them and never carry a player's typed words.
	Comments stay flat: "↩️ Text" on a comment opens a private chat with its writer in the Texts app,
	which is real chat on TextChatService (TextsService), never a reply under the comment. The Texts
	strings below are notices only: Roblox draws every message itself.

	A post travels as data, not text: { kind, actors, roles, cap, tags, x } (see PhoneService). Both
	sides build the same caption from it with `render`, so when someone untags themselves the server
	only swaps their actor for "someone" and every phone redraws the caption.

	Placeholders in captions and stickers:
	  {me}        the post's author (a player, or an NPC account)
	  {them}      the other player in the moment (the attacker, the thrower, the victim...)
	  {npc}       the NPC driver in the moment ("Brake Checker"), {npcEmoji} its emoji
	  {item}      the sabotage item's name, {itemEmoji} its emoji (SabotageCatalog)
	  {event}     the roadside event ("a UFO"), {eventEmoji} its emoji

	Writing captions: many variations per moment, so the jokes don't repeat. A player's post is the
	GAME narrating what happened, in the third person, like a kill feed ("{npc} brake checked {me}"):
	never the player talking. So no I / me / my, no speaking to a named player, no greetings, no
	questions to people, nothing romantic, nothing about money spent, no made-up quotes from a real
	player, no "revenge target" or keeping a file on someone. Frenemy teasing, never mean, never a
	ranking of a named player (the brief's safety rule). NPC accounts do talk in the first person
	(they're characters), and when an NPC post names a player, the joke is on the NPC. "a {item}"
	reads wrong ("a Explode"), so items go without an article. Emoji only up to Emoji 12.0 (2019): newer ones draw as nothing in Roblox. `check()` runs
	on the server at startup and warns about any that slip in; tools/luau-check flags them too.

	Looks (how a post is drawn): the server picks one per post (PhoneService.pickLook) and stores it
	as post.look = { f = format, s = shot, t = filter, c = set, w = weather }. Every phone draws it
	with `resolveLook`, which checks each field against the tables below and falls back on the
	post's seed (`roll`, never Random), so old posts without a look still draw, the same on every
	phone. Picture text (memes, headlines, the news ticker, the gantry sign, sound words) is shown
	to everyone, so it NEVER uses {me} or {them}: the joke is on NPCs, the traffic and the app.
	Names only reach the honker and quote cards through the post's own caption (`render`), which
	is already masked per viewer. Text drawn in a picture uses only ASCII, emoji, "·" and "—":
	Roblox fonts have no curly quotes, bullets or symbols like ● ✕ ▸ ™. `check()` enforces both.
]]

local Config = require(script.Parent:WaitForChild("Config"))
local DriverPersonalities = require(script.Parent:WaitForChild("DriverPersonalities"))
local SabotageCatalog = require(script.Parent:WaitForChild("SabotageCatalog"))
local PhoneSnap = require(script.Parent:WaitForChild("PhoneSnap")) -- the 📷 Camera's snaps
local PhoneCityAccounts = require(script.Parent:WaitForChild("PhoneCityAccounts")) -- the city's accounts and their posts

local rgb = Color3.fromRGB

export type App = { id: string, name: string, emoji: string, color: Color3, ready: boolean, blurb: string }
export type Reaction = {
	id: string,
	emoji: string,
	notOnOthers: boolean?, -- not allowed on a post that names another player (see namesOtherPlayer)
}
export type StageCar = {
	role: string, -- which actor: "me", "them", "npc", or "v1".."v3" (Rage Mode's flying NPCs)
	x: number, y: number, z: number, -- studs; the stage's cars face -Z
	yaw: number?, pitch: number?, roll: number?, -- degrees
	brake: boolean?, -- brake lights blazing
	glow: Color3?, -- an underglow (Rage Mode red)
}
export type Sticker = { text: string, over: string?, at: Vector3?, up: number?, size: number?, rot: number? }
-- A weighted pick: { id, weight }, e.g. { "tele", 2 }. Read with PhoneCatalog.pickWeighted.
export type Weighted = { any }
-- A 3D prop in a still (Phone/Scenery's PROPS). [1] and .name are the same prop name; "event"
-- means the post's roadside event (PROPS[post.x.event]). It stands over a role's car, or at a spot.
export type Prop = { [number]: string, name: string, over: string?, at: Vector3? }
export type Stage = {
	cars: { StageCar },
	filler: { Vector3 }, -- cheap background cars (x, 0, z)
	stickers: { Sticker },
	from: Vector3?, -- camera position, else DEFAULT_FROM
	to: Vector3?, -- camera target, else DEFAULT_TO
	shots: { Weighted }, -- camera shots this stage can use (ids in Shots)
	subject: string?, -- the role shots frame (S), default "me"
	subjectAt: Vector3?, -- or a fixed spot (the roadside event), which wins over `subject`
	pov: string?, -- the role whose eyes the dashcam uses (P), default "me"
	lift: number?, -- studs added to a `lift` shot's target height (looking up at flying cars)
	sound: { string }?, -- comic sound words for the burst ("SCREECH!")
	props: { Prop }?,
}
-- Meme text: [1]/.top, [2]/.bottom, [3]/.short (the one line a compact still has room for).
export type Meme = { [number]: string, top: string, bottom: string, short: string }
-- The EXPECTATION half of a split post: [1]/.label (small text) and [2]/.emoji (drawn big).
export type Expect = { [number]: string, label: string, emoji: string }
export type Moment = {
	id: string,
	emoji: string,
	label: string, -- the draft's headline ("Brake checked!")
	stage: string,
	captions: { string },
	variants: { [string]: { string } }?, -- extra captions keyed by NPC personality or roadside event
	accountLines: string?, -- also use this list from the NPC account's entry in Accounts
	tags: { string },
	-- Picture text for the formats (never {me} / {them}):
	memes: { Meme }?, -- the meme format
	headlines: { string }?, -- the news format
	headlineVariants: { [string]: { string } }?, -- more headlines keyed like `variants`
	expect: { Expect }?, -- the split format
}
export type Account = {
	handle: string,
	lines: { string }, -- posted on a timer, in character
	brags: { string }?, -- after it brake checks a player
	flung: { string }?, -- after a player's Rage Mode launched it
	memes: { Meme }?, -- the meme format on this account's own posts (first person is fine: it's a character)
	expect: { Expect }?, -- the split format on this account's own posts
	quoteFont: Enum.Font?, -- the quote format's font (default Merriweather)
	-- City accounts only (PhoneCityAccounts): accounts with no DriverPersonalities entry, so the
	-- account itself says who it is. See PhoneCatalog.npcFace.
	name: string?, -- display name ("Lawyer Larry")
	emoji: string?, -- its avatar
	body: string?, -- the class of car its still shows (a key of NpcBodies)
	weight: number?, -- how often it posts next to the other city accounts
	handles: { string }?, -- many small accounts in one entry: the actor's `h` says which one posted
	paired: boolean?, -- with handles: line i is always posted by handles[i]
}
-- A camera shot (see "Looks" below for the coordinates).
export type Shot = {
	base: string, -- "classic" | "subject" | "pov"
	from: Vector3?, -- camera position, as an offset from the base point (not used by "classic")
	to: Vector3?, -- camera target, as an offset from the base point (not used by "classic")
	fov: number, -- Camera.FieldOfView, degrees
	roll: number?, -- degrees of Dutch tilt; the sign comes from roll(seed, 2, 2) (1 = left, 2 = right)
	lift: boolean?, -- add the stage's `lift` to the target's height
	up: Vector3?, -- CFrame.lookAt's up vector, default Vector3.yAxis
	hide: string?, -- "subject" | "pov": that role's car isn't built (the camera is inside it)
	hud: string?, -- the overlay the shot forces (Phone/Overlays)
	filter: boolean?, -- false forces filter "none"
	lod: boolean?, -- every car drawn as a 2-part LOD car (Scenery.lod) in its paint
	extraFiller: string?, -- "tele" | "drone": extra background traffic for that shot
	burst: boolean?, -- false: no sound-word burst
	signature: boolean?, -- only an NPC account's signature look (NpcLooks) uses it
}
export type Look = { f: string, s: string, t: string, c: string, w: string }

local PhoneCatalog = {}

--------------------------------------------------------------------------------------------------
-- Apps (home screen order). The Feed and the Camera are built; the rest say "coming soon".
--------------------------------------------------------------------------------------------------

PhoneCatalog.Apps = {
	{ id = "Feed", name = "HonkGram", emoji = "📰", color = rgb(255, 92, 120), ready = true, blurb = "What the jam is posting" },
	{ id = "Camera", name = "Camera", emoji = "📷", color = rgb(58, 70, 92), ready = true, blurb = "Snap the jam, flip to selfie" },
	{ id = "Map", name = "Map", emoji = "🗺️", color = rgb(56, 170, 110), ready = false, blurb = "Where you are, who's near, open exits" },
	{ id = "Radio", name = "Radio", emoji = "📻", color = rgb(142, 86, 255), ready = false, blurb = "Something to crawl along to" },
	{ id = "Garage", name = "Garage", emoji = "🏆", color = rgb(255, 176, 46), ready = false, blurb = "Your collection at a glance" },
	{ id = "Rate", name = "Rate", emoji = "⭐", color = rgb(255, 122, 30), ready = false, blurb = "Rate the driver you sat next to" },
	{ id = "Ride", name = "Ride", emoji = "🚗", color = rgb(46, 112, 255), ready = false, blurb = "Invite a friend into your car" },
	{ id = "Texts", name = "Texts", emoji = "💬", color = rgb(64, 200, 255), ready = true, blurb = "Message drivers you've met" },
	{ id = "Arcade", name = "Arcade", emoji = "🕹️", color = rgb(255, 70, 160), ready = true, blurb = "Skill games that pay Bolts" },
	{ id = "Calls", name = "Calls", emoji = "📞", color = rgb(56, 224, 138), ready = false, blurb = "Call a friend across the map" },
} :: { App }

--------------------------------------------------------------------------------------------------
-- Reactions: taps only, so they work for every player (no typed comments).
--------------------------------------------------------------------------------------------------

-- 🤡 is fine on your own brake check or Rage Mode, but never a way to pile on another player, so it
-- isn't offered on posts that name one (sabotage, water balloons, NPC brags and complaints).
PhoneCatalog.Reactions = {
	{ id = "love", emoji = "❤️" },
	{ id = "lol", emoji = "😂" },
	{ id = "rage", emoji = "😡" }, -- was 💢, which is dark red and vanished on the dark chips
	{ id = "clown", emoji = "🤡", notOnOthers = true },
} :: { Reaction }

PhoneCatalog.ReactionById = {} :: { [string]: Reaction }
for _, reaction in PhoneCatalog.Reactions do
	PhoneCatalog.ReactionById[reaction.id] = reaction
end

-- How NPC accounts react to players' posts (weights). Never 🤡.
PhoneCatalog.NpcReactions = { { "lol", 5 }, { "love", 3 }, { "rage", 1 } } :: { { any } }

-- Who an untagged (or unknown) actor turns into.
PhoneCatalog.Someone = "someone"

-- Notices and notifications PhoneService sends (%s = a name, then a reaction's emoji).
PhoneCatalog.Text = {
	gone = "That moment's gone. Catch the next one! 📸",
	expired = "Too slow! That moment expired. 📸",
	tooFast = "Posting too fast. Give it a second.",
	untagged = "🏷️ Untagged. You're just \"someone\" in that post now.",
	taggedYou = "📸 %s posted a moment with you in it",
	reacted = "%s %s'd your post",
	npcReacted = "%s (NPC) %s'd your post",
	hot = "🔥 Your post is heating up!",

	-- Typed text (captions and comments). Never put a player's typed words in these: notifications
	-- and banners carry names only, so typed text stays behind the per-pair chat check.
	commented = "💬 %s commented on your post",
	textWait = "⏱️ One caption or comment a minute. Next in %ds",
	typingOff = "✏️ Typing is off for your account. Reactions still work 😂",
	textFailed = "✏️ That didn't go through Roblox's filter. Try again in a moment",
	captionFailed = "✏️ Posted without your caption: it didn't go through. Add it again from your post",
	captionAdded = "✏️ Caption added",
	captionCleared = "✏️ Caption removed",
	captionLate = "✏️ Too late to change that caption",
	captionLocked = "✏️ Someone untagged themselves, so this post's caption is closed",
	commentPosted = "💬 Comment posted",
	commentRemoved = "💬 Comment removed",
	commentsFull = "💬 That post has all the comments it can take",
	commentedAlready = "💬 You already commented on that post",
	cantComment = "💬 You can't comment on that post",
	textGone = "✏️ That post is gone",
	textEmpty = "✏️ Type something first",
	textLong = "✏️ That's too long",

	-- Texts (private chats on TextChatService). Names only: Roblox draws the messages, never us.
	-- A refusal never says WHO shut whom out (a tune out is never announced to the muted player).
	textsTitle = "💬 Texts",
	textsEmpty = "No contacts yet. Drivers you sit next to in the jam, your party and your ride show up here.",
	textsChatOff = "💬 Chat is off for your account, so Texts can't open. Honks, emotes and HonkGram reactions still work 😂",
	textsNoChat = "💬 Texts need Roblox's chat (TextChatService) in this game. Honks and emotes still work",
	textsCant = "💬 You can't text them right now. Honks and emotes still work",
	textsShutOut = "💬 You blocked or tuned out this driver",
	textsGone = "💬 They left the server",
	textsGarage = "💬 One of you is in the garage lobby: only your party can text there",
	textsTooFast = "💬 Slow down a little, then try again",
	textsOpening = "💬 Opening...",
	textsTimeout = "💬 That didn't open. Try again in a moment",
	textsClosed = "💬 Chat closed",
	textsFromYou = "💬 %s texted you",
	textsInChat = "💬 Your chat with %s shows in Roblox's chat window (the chat button, top left). While this screen is open, the chat bar there sends to them only",
	textsKeys = "⌨️ Driving keys pause while a chat is open. ‹ Back to drive",
	textsReport = "🚩 Report: open the Roblox menu and pick Report",
	textsStatusOpen = "chat open",
	textsStatusTap = "tap to text",
	textsStatusWait = "checking...",
	textsStatusNo = "can't text",
	textsStatusGarage = "in the garage",
	textsComment = "↩️ Text",
	textsBlock = "🚫 Block",
}

--------------------------------------------------------------------------------------------------
-- Roadside events (WorldCatalog.Events names) as the Feed talks about them.
--------------------------------------------------------------------------------------------------

PhoneCatalog.Events = {
	Breakdown = { label = "a breakdown", emoji = "🔧" },
	PoliceChase = { label = "a police chase", emoji = "🚓" },
	SlowChase = { label = "the slow chase", emoji = "📺" },
	Cow = { label = "a cow", emoji = "🐄" },
	Parade = { label = "a parade", emoji = "🎉" },
	UFO = { label = "a UFO", emoji = "🛸" },
	Balloons = { label = "hot-air balloons", emoji = "🎈" },
} :: { [string]: { label: string, emoji: string } }

--------------------------------------------------------------------------------------------------
-- NPC bodies: DriverPersonalities' body names drawn with a CarBlueprints body in the post's still.
--------------------------------------------------------------------------------------------------

PhoneCatalog.NpcBodies = {
	Compact = "Hatch",
	Sedan = "Wagon",
	Sports = "Super",
	Truck = "Rig",
	Bus = "Bus",
} :: { [string]: string }

-- Paint for NPCs whose personality has no fixed colour, picked by the post's seed.
PhoneCatalog.Paint = {
	rgb(196, 40, 28), rgb(13, 105, 172), rgb(242, 243, 243), rgb(27, 42, 53),
	rgb(75, 151, 75), rgb(245, 205, 48), rgb(99, 95, 98), rgb(218, 133, 65),
} :: { Color3 }

-- Every post can also carry one of these.
PhoneCatalog.GlobalTags = {
	"#RushHourRage", "#StuckInTraffic", "#JamLife", "#CommuteDiaries", "#TrafficIsTheVillain",
	"#MondayMood", "#OnMyWay", "#NotMovingAtAll", "#HonkIfYouAgree",
} :: { string }

--------------------------------------------------------------------------------------------------
-- Moments: what happened, how it's staged and the captions the game writes for it.
--------------------------------------------------------------------------------------------------

local Moments: { [string]: Moment } = {}
PhoneCatalog.Moments = Moments

-- Brake checked by an NPC (TrafficService.BrakeChecked). Author: the player who got checked.
Moments.brakeCheck = {
	id = "brakeCheck",
	emoji = "🛑",
	label = "Brake checked!",
	stage = "brakeCheck",
	captions = {
		"{npcEmoji} {npc} brake checked {me}. In a JAM. Where nobody is moving.",
		"{me} was doing 4 mph. {npc} took that personally. {npcEmoji}",
		"{npc} slammed the brakes so hard {me}'s airbag filed a complaint.",
		"Brake checked by {npc}. {me}'s coffee now lives on the ceiling. ☕",
		"{me} left one car length. {npc} saw it as a challenge. {npcEmoji}",
		"{npc} braked for absolutely nothing. Commitment to the bit: 10/10.",
		"Today's forecast for {me}: 100% chance of {npc} brake lights. 🛑",
		"{npc} hit the brakes like there was a spider on the dashboard. {me} was right behind.",
		"{me}'s reflexes vs {npc}: 1-0. {me}'s heart rate vs {npc}: 0-1.",
		"Nobody: ... Absolutely nobody: ... {npc}: 🛑🛑🛑",
		"Brake lights so bright {me} can still see them with both eyes closed. {npcEmoji}",
		"{npc} waved {me} on. Then {npc} did not let {me} on.",
		"Every day {me} chooses peace. Every day {npc} chooses brakes.",
		"Breaking news: {npc} discovers the brake pedal. {me} discovers fear. 📰",
		"Insurance claim #4021: {npc} vs {me}'s nerves. {npcEmoji}",
		"{me}: 0 mph. {npc}: somehow less than 0 mph. 🛑",
	},
	variants = {
		StudentDriver = {
			"The 🔰 STUDENT DRIVER panicked and stopped dead in front of {me}. Honestly, same.",
			"{me} got brake checked by a student driver. The instructor glared back like it was {me}'s fault. 🔰",
			"Lesson 1: the brake. The student driver has mastered lesson 1. {me} was there for the exam. 🔰",
		},
		LostTourist = {
			"The Lost Tourist stopped to read a sign. On the highway. With {me} right behind. 🗺️",
			"The Lost Tourist slammed on the brakes to ask {me} for directions. Nobody here knows where anything is. 🗺️",
			"Hazards on, brakes on, map upside down. The Lost Tourist is having a day. So is {me}. 🗺️",
		},
		BrakeChecker = {
			"The Brake Checker has one hobby and today {me} was it. 😈",
			"The Brake Checker struck again. Experts believe that car has no gas pedal at all. 😈",
		},
	},
	tags = { "#BrakeCheckSzn", "#WhyAreYouLikeThis", "#BrakeLightsOfDoom", "#TailgatingIsAMyth", "#CoffeeOnTheCeiling" },
}

-- Rage Mode (RageService.RageMode). Author: the player who raged.
Moments.rageMode = {
	id = "rageMode",
	emoji = "🤬",
	label = "RAGE MODE!",
	stage = "rage",
	captions = {
		"Rage Mode: activated. Traffic: deactivated. 🤬",
		"{me} asked the traffic nicely. Then {me} asked with RAGE MODE.",
		"{me} vs the jam. The jam lost. 🤬🚗💨",
		"Not the proudest moment of {me}'s commute. Definitely the best one.",
		"Those cars were in {me}'s way. Were. 😤",
		"Deep breaths, they said. {me} took one. Then {me} hit RAGE.",
		"The jam wouldn't move, so {me} moved the jam. 💥",
		"The rage meter said 100. {me} did not argue.",
		"Somewhere a {npc} is explaining {me} to their insurance company.",
		"{me} would like to apologise to everyone in the fast lane. ({me} would not like to apologise.) 🤬",
		"A yoga teacher told {me} to let it all out. {me} did. On the highway.",
		"{me} is a very calm person. The meter is just broken. Probably.",
		"Day 1 of anger management for {me}: going great, cars are flying.",
		"Traffic tried {me}. Traffic found out. 💥",
		"Five seconds of RAGE MODE. Cheaper than therapy. 💥",
		"Local commuter {me} reaches 100% rage. Three cars report sudden flight. 🤬",
	},
	tags = { "#RageMode", "#RoadRage", "#NoChill", "#LetItOut", "#AngerManagementSpeedrun", "#ItWasFull" },
}

-- A sabotage landed on you (SabotageService.Landed). Author: the victim; {them} is the attacker.
Moments.sabotaged = {
	id = "sabotaged",
	emoji = "😤",
	label = "You got sabotaged!",
	stage = "sabotagedMe",
	captions = {
		"{itemEmoji} {them} hit {me} with {item}. The whole jam saw it.",
		"{me} was just trying to get to work. {them} had other plans. {itemEmoji}",
		"Mystery solved: it was {them}. With {item}. {itemEmoji}",
		"{item} from {them}, on a weekday. Bold. {itemEmoji}",
		"{me} vs {them}: round 1 goes to {them} and {item}. 🔔",
		"Breaking news: {me} hit by {item}. Suspect: {them}. Motive: unknown. 📰",
		"{them} used {item}. {me} felt that one. {itemEmoji}",
		"Plot twist in {me}'s commute: {them}, armed with {item}. {itemEmoji}",
		"Friendship status between {me} and {them}: complicated. {itemEmoji}",
		"{me} got hit by {item}. Sender: {them}. Mood: 😤",
		"Traffic was already bad. Then {them} added {item}. {itemEmoji}",
		"Commute report for {me}: heavy traffic, scattered {item}, a strong chance of {them}. {itemEmoji}",
		"{them} chose chaos today. Specifically {item}. {itemEmoji}",
	},
	tags = { "#Frenemies", "#Sabotaged", "#WatchYourMirrors", "#PlotTwist", "#ThatEscalatedQuickly" },
}

-- You landed a sabotage on someone (SabotageService.Landed). Author: the attacker; {them} the victim.
Moments.sabotager = {
	id = "sabotager",
	emoji = "😈",
	label = "Direct hit!",
	stage = "sabotagedThem",
	captions = {
		"{me} used {item} on {them}. Frenemies forever. {itemEmoji}",
		"{them} looked too comfortable. {me} fixed that. {itemEmoji}",
		"Breaking news: {them} hit by {item}. The suspect, {me}, is smiling. 😇",
		"{me} promised to be nice today. That lasted until {item}. {itemEmoji}",
		"{me} and {them}: the best of frenemies. This is how they show it. {itemEmoji}",
		"{item} landed on {them}. {me} claims it was an accident. 😇",
		"No thoughts, just {item}. {me} vs {them}. {itemEmoji}",
		"{me} hit {them} with {item}. Nothing personal. Probably. 😇",
		"{them} was having a calm commute. Then {me} found the {item} button. {itemEmoji}",
		"Direct hit: {me} ➡️ {them}. {item}. The jam goes wild. 🎉",
		"{me} wasn't going to use {item} on {them}. Then {me} did. {itemEmoji}",
	},
	tags = { "#Frenemies", "#NothingPersonal", "#SabotageSzn", "#DirectHit", "#OopsAllChaos" },
}

-- A water balloon hit you through your open window (JamService.Splashed). Author: the target.
Moments.splashed = {
	id = "splashed",
	emoji = "💦",
	label = "SPLASHED!",
	stage = "splashMe",
	captions = {
		"{them} water-ballooned {me} through the window. It was a good day until then. 💦",
		"Lesson learned: roll the window UP when {them} is around. 💦",
		"Free car wash for {me}, courtesy of {them}. Inside the car. 💦",
		"Window down, vibes up. Then {them} happened. 💦",
		"{me} now has a donut, a wet seat and a new frenemy: {them}. 🍩💦",
		"Soaked by {them}. {me}'s seats will never be the same.",
		"Hydration is important, but {them} took it too far. 💦",
		"{them} spent a perfectly good balloon on {me}. 💦",
		"{me}'s hair took 40 minutes this morning. {them} took 4 seconds. 💦",
		"The forecast said dry. The forecast didn't know about {them}. 🌧️",
		"Splash report: {me} 100% wet, {them} 100% pleased. 💦",
		"{them} owes {me} one towel. 💦",
	},
	tags = { "#WindowDown", "#SplashZone", "#SoakedInTraffic", "#WaterBalloonWars", "#RollItUp" },
}

-- You hit someone with a water balloon (JamService.Splashed). Author: the thrower.
Moments.splasher = {
	id = "splasher",
	emoji = "🎯",
	label = "Direct hit!",
	stage = "splashThem",
	captions = {
		"Direct hit on {them}. Three points to {me}. 🏀",
		"{me} helped {them} cool off. 💦",
		"Water balloon from {me} to {them}: right on target. 💪",
		"{me} hit {them} from a moving car. Okay, a car doing 2 mph. Still counts. 🎯",
		"One balloon, one open window, one very wet {them}. 💦",
		"Splash first, explain never. {me} strikes again. 💦",
		"{me}'s aim: unmatched. {them}'s seats: soaked. 🎯",
		"Breaking news: {them} drenched in traffic. Witnesses point at {me}. 📰",
		"The water balloon war has begun. {me} threw first. 💦",
		"{me} + one water balloon + {them} = 💦",
	},
	tags = { "#WindowDown", "#SplashZone", "#WaterBalloonWars", "#BullseyeInTheJam", "#NiceArm" },
}

-- Something happened beside the jam (RoadsideEventService). Author: a player near it.
Moments.roadside = {
	id = "roadside",
	emoji = "👀",
	label = "Caught it on camera!",
	stage = "roadside",
	captions = {
		"Traffic so slow {me} watched {event} from start to finish. {eventEmoji}",
		"{event} on the shoulder. Still a better commute than yesterday. {eventEmoji}",
		"{me}, stuck in traffic, staring at {event} like it's a movie. 🍿",
		"{event}?! On a COMMUTE?! {eventEmoji}",
		"Nobody would believe {me} about {event}. So here's the proof. 📸",
		"The jam: 0 mph. {event}: the most exciting thing all week. {eventEmoji}",
	},
	variants = {
		Breakdown = {
			"Somebody's day is going worse than {me}'s. Stay strong, tow truck. 🔧",
			"A breakdown on the shoulder. At least THAT car has an excuse for not moving.",
		},
		PoliceChase = {
			"A police chase is going faster than the entire highway. Must be nice to MOVE. 🚓",
			"A police chase went by. The only cars on the road doing the speed limit. 🚨",
		},
		SlowChase = {
			"A white SUV, a line of police cars and a news chopper just crawled past {me}. Same speed as the jam. 📺",
			"{me} is officially part of a slow chase. Nobody is catching anybody today. 🚓",
			"The slowest chase in history and {me} had a front-row seat. 📺",
		},
		Cow = {
			"There is a cow on the highway and it is moving faster than {me}. 🐄",
			"The cow got the shoulder. {me} got the jam. Who's the real animal here? 🐄",
			"A cow just walked past {me}'s car. It didn't even honk. More manners than most drivers. 🐄",
		},
		Parade = {
			"A parade on the shoulder. Finally, somebody's celebrating this traffic. 🎉",
			"The parade is moving faster than the jam. {me} is thinking of joining it. 🎉",
		},
		UFO = {
			"UFO over the highway. {me} would happily be abducted if it means leaving this lane. 🛸",
			"Even the aliens are stuck in this jam. 👽",
			"The UFO hovered over the jam for a minute and flew off. Even aliens don't want this traffic. 🛸",
		},
		Balloons = {
			"Hot-air balloons over the jam. Beautiful. Traffic still hasn't moved an inch. 🎈",
			"Those balloons are going nowhere slowly. Relatable. 🎈",
		},
	},
	tags = { "#OnlyInTheJam", "#RoadsideAttraction", "#CaughtOnCamera", "#YouHadToBeThere" },
}

-- NPC accounts posting in character on a timer (lines come from Accounts[personality].lines).
Moments.npc = {
	id = "npc",
	emoji = "🚗",
	label = "",
	stage = "npcSolo",
	captions = {},
	accountLines = "lines",
	tags = { "#NPCLife", "#JustDriving", "#ScenicRoute", "#LiveLaughLane" },
}

-- An NPC bragging about the player it just brake checked. {them} is that player, named only on
-- their own phone (everyone else reads "someone"). The joke is always on the NPC.
Moments.npcBrag = {
	id = "npcBrag",
	emoji = "😈",
	label = "",
	stage = "npcBrag",
	captions = {
		"Brake checked {them} today. Felt powerful for one second. Then remembered I'm stuck in the same jam. {npcEmoji}",
		"Gave {them} a front-row seat to my brake lights. Free of charge. 🛑",
		"Brake checked {them}. My brake pads would like a word with me. {npcEmoji}",
	},
	accountLines = "brags",
	tags = { "#BrakeCheckSzn", "#StillGotIt", "#BackOff" },
}

-- An NPC complaining about the player whose Rage Mode launched it. {them} is that player, named
-- only on their own phone. The joke is always on the NPC.
Moments.npcFlung = {
	id = "npcFlung",
	emoji = "😵",
	label = "",
	stage = "npcFlung",
	captions = {
		"I was just sitting there and {them}'s Rage Mode launched me into next week. 😵",
		"One minute in traffic, the next in the sky. Rage Mode is no joke. 😵",
		"{them} in Rage Mode is a weather event. 🌪️",
		"Note to self: never park next to {them} when the rage meter is full. 😵",
		"I have seen the clouds up close. Ten out of ten, would not fly again. ☁️",
	},
	accountLines = "flung",
	tags = { "#RageModeVictim", "#Airborne", "#WasJustSittingThere" },
}

--------------------------------------------------------------------------------------------------
-- NPC accounts: one per DriverPersonalities id. In character, never about a real player unless
-- the moment tags one (brags, flung), and those can be untagged.
--------------------------------------------------------------------------------------------------

PhoneCatalog.Accounts = {
	Commuter = {
		handle = "just_a_commuter",
		lines = {
			"Another day, another three hours in this lane. ☕",
			"Left at 6am. It's somehow 6am again.",
			"My car has seen more of this highway than my family has seen of me.",
			"Podcast episode 47. Same lane. Same bumper sticker in front of me.",
			"If you see a grey sedan, no you didn't. There are 400 of us.",
			"Moved six feet in ten minutes. Personal best. 🏆",
			"Honked once. Felt nothing. Honked again. Felt something.",
			"Told my boss I'm stuck in traffic. Sent this as proof. 📸",
		},
		flung = { "I'm a commuter. I commute. I did NOT sign up for flying. Thanks {them}." },
	},
	SundayDriver = {
		handle = "sunday_funday_driver",
		lines = {
			"Lovely day for a drive! 🌞",
			"The fast lane is so peaceful today. Nobody in front of me at all! 🌸",
			"My blinker has been on since Tuesday. I'm sure it's fine.",
			"Why is everyone honking? Must be a wedding! 💐",
			"Doing 25 in the fast lane. Safety first, everyone! 😊",
			"Someone flashed their lights at me. How friendly! 👋",
			"Stopped to let a butterfly cross. Everyone behind me was so patient. 🦋",
			"Long line of cars behind me again. I must be very popular! 🌞",
		},
		flung = { "Oh my! {them} sent me flying! What a thrill! I haven't flown since 1974. 😊" },
	},
	BrakeChecker = {
		handle = "brakes_n_breakfast",
		lines = {
			"Tailgaters, I have a gift for you. It's my brake lights. 😈",
			"Tested my brakes 14 times this morning. All working.",
			"Brake lights are just my way of saying hi. 👋",
			"Nobody tailgates me twice. 😎",
			"My car has two pedals and I only respect one. 🛑",
			"Saw a gap. Closed it. Brake checked the guy behind. Productive morning.",
			"Who needs a gas pedal when you have this much confidence?",
		},
		brags = {
			"Brake checked {them}. Then sat in the same traffic as {them} for 20 minutes. Worth it? Unclear. 😈",
			"Stopped dead in front of {them}. Then the car behind ME stopped dead too. Karma is fast today. 😬",
			"Brake checked {them}. Still haven't found the gas pedal. Day 400. 😎",
		},
	},
	Texter = {
		handle = "cant_talk_driving",
		lines = {
			"omw",
			"sorry cant talk driving 📱",
			"wait which lane am i in lol",
			"posting this at a red light (it's green)",
			"do u guys ever just drift into the next lane by accident 😅",
			"brb traffic",
			"someone honked at me?? anyway as i was saying",
			"lol who keeps honking",
		},
		flung = { "lol {them} just launched me. didnt even look up from my phone 📱" },
	},
	MergeMonster = {
		handle = "merge_monster",
		lines = {
			"There's no such thing as too small a gap. 🦈",
			"Blinkers are for people who ask permission.",
			"Merged across four lanes in two seconds. Personal best.",
			"Your car length is my car length.",
			"Zipper merge? I AM the zipper. 🦈",
			"If you left a gap, that's an invitation.",
			"Every lane is my lane if you believe in yourself. 🦈",
		},
		flung = { "{them} merged me into the SKY. Respect, honestly. 🦈" },
	},
	ZipperJerk = {
		handle = "not_today_merger",
		lines = {
			"You can merge when you've earned it. 🙅",
			"Saw a blinker. Sped up. Classic.",
			"The lane ends in 500 feet. Your problem, not mine.",
			"Bumper to bumper with the car ahead. Nobody's getting in. Nobody. 🙅",
			"Let someone merge once. Never again.",
			"My front bumper and their back bumper are basically one car now.",
		},
		flung = { "{them} didn't merge in front of me. {them} merged me into orbit. 🙅" },
	},
	Truck = {
		handle = "big_rig_rick",
		lines = {
			"Taking up two lanes for your safety. 🚛",
			"Passed a car going uphill. Took nine minutes. Worth it.",
			"18 wheels, 0 hurry. 🚛",
			"Honk if you love trucks. Actually please don't.",
			"Merging. Please take my word for it.",
			"Turning right. Also slightly left. Give me room. 🚛",
		},
		flung = { "Do you know how hard it is to launch a semi truck? {them} made it look easy. 🚛" },
	},
	StudentDriver = {
		handle = "learning_lexi",
		lines = {
			"Day 3 of driving lessons! The instructor stopped talking an hour ago. 🔰",
			"Is the brake the left one or the... never mind, found it!",
			"My instructor says I'm doing great (he is crying). 🔰",
			"Merged!!! (into the shoulder)",
			"Mirror, signal, panic. 🔰",
			"Why is everyone so mad?? I'm going the speed limit of a school zone!",
			"Parallel parking next week. Pray for the cones. 🔰",
		},
		brags = {
			"Panicked and stopped dead in front of {them}. My instructor is breathing into a paper bag. 🔰",
			"Did an emergency stop with {them} right behind me! The instructor gave a thumbs up?? I think?? 🔰",
		},
		flung = { "Is flying part of the driving test?? {them} launched me and I wasn't ready!! 🔰" },
	},
	Bus = {
		handle = "route_66_bus",
		lines = {
			"Next stop: wherever I feel like stopping. 🚌",
			"Stopping every 30 feet. It's called customer service.",
			"Sorry about the lane. It's my lane now.",
			"The bus is late because of traffic. The traffic is late because of the bus. 🚌",
			"Pulling out without looking. That's the bus way.",
			"Passengers on board: 3. Cars stuck behind me: 300. 🚌",
		},
		flung = { "Thanks to {them}, my passengers got the scenic route. Very scenic. Very high. 🚌" },
	},
	Rubbernecker = {
		handle = "just_looking_lol",
		lines = {
			"What's everyone looking at? Oh, it's me. I'm looking. 👀",
			"Slowed down to see the accident. There was no accident. Still worth it.",
			"Your car is very interesting from the next lane. 👀",
			"Slowed to 2 mph to read a bumper sticker. Worth it. 👀",
			"Whole lane behind me crawling at my speed. Teamwork.",
			"Saw a cow. Stopped for ten minutes. No regrets. 🐄",
		},
		flung = { "I was rubbernecking when {them} hit Rage Mode. Best view I've ever had. From the sky. 👀" },
	},
	LostTourist = {
		handle = "where_is_exit_7",
		lines = {
			"Is THIS the exit?? 🗺️",
			"GPS says turn left. There is no left. There is only traffic.",
			"Third time passing this billboard. Lovely billboard.",
			"Stopped to ask for directions. Everyone honked. Friendly town!",
			"Hazards on means 'I'm thinking', right?",
			"We came here for the beach. There is no beach. There is a highway. 🗺️",
		},
		brags = {
			"Stopped to read a sign. {them} got a free reading too. Still lost. 🗺️",
			"Hit the brakes to check the map. {them} checked their brakes too! Teamwork. Still lost. 🗺️",
		},
		flung = { "{them} sent me flying and now I REALLY don't know where I am. 🗺️" },
	},
} :: { [string]: Account }

-- The city's accounts (shared/PhoneCityAccounts): characters who aren't drivers in the jam, the
-- small random accounts and the basketball fans, plus more lines and the writers' handles for the
-- cast above. They are ordinary Accounts entries whose key is not a DriverPersonalities id, and an
-- NPC actor names one the same way ({ k = "n", p = id, h = which of its `handles` }).
PhoneCatalog.CityAccountIds = {} :: { string }
for id, city in PhoneCityAccounts.Accounts do
	if not PhoneCatalog.Accounts[id] and not DriverPersonalities.ById[id] then
		PhoneCatalog.Accounts[id] = {
			handle = city.handle or "",
			name = city.name,
			emoji = city.emoji,
			body = city.body,
			weight = city.weight,
			lines = city.lines,
			handles = city.handles,
			paired = city.paired,
		}
		table.insert(PhoneCatalog.CityAccountIds, id)
	end
end
table.sort(PhoneCatalog.CityAccountIds)
for id, lines in PhoneCityAccounts.More do
	local account = PhoneCatalog.Accounts[id]
	if account then
		table.move(lines, 1, #lines, #account.lines + 1, account.lines)
	end
end
for id, handle in PhoneCityAccounts.Handles do
	local account = PhoneCatalog.Accounts[id]
	if account then
		account.handle = handle
	end
end

--------------------------------------------------------------------------------------------------
-- Stages: how each kind of post is staged in its ViewportFrame (Controllers/Phone/Stage).
-- Cars face -Z; +X is right. Lanes are 12 studs apart on the stage.
--------------------------------------------------------------------------------------------------

PhoneCatalog.DEFAULT_FROM = Vector3.new(15, 9, 19)
PhoneCatalog.DEFAULT_TO = Vector3.new(0, 1.5, -5)

-- A prop entry: the name is both [1] (positional) and .name, so either reading works.
local function prop(name: string, over: string?, at: Vector3?): Prop
	return { name, name = name, over = over, at = at }
end

-- Each stage also lists the camera shots it can use (`shots`, weighted ids in Shots), the comic
-- sound words of its burst (`sound`) and its 3D props (`props`, built by Phone/Scenery).
PhoneCatalog.Stages = {
	brakeCheck = {
		cars = {
			{ role = "npc", x = 0, y = 0, z = -11, brake = true },
			{ role = "me", x = 0, y = 0, z = 0, pitch = -4 },
		},
		filler = { Vector3.new(-12, 0, -4), Vector3.new(-12, 0, 9), Vector3.new(12, 0, -14), Vector3.new(0, 0, 12) },
		stickers = {
			{ text = "{npcEmoji}", over = "npc", up = 5, size = 34, rot = -10 },
			{ text = "😱", over = "me", up = 5, size = 28, rot = 8 },
		},
		shots = { { "classic", 2 }, { "dutch", 1 }, { "lowHero", 2 }, { "tele", 2 }, { "dashcam", 3 } },
		pov = "me",
		sound = { "SCREECH!", "ERRK!", "SKRRRT!" },
		props = { prop("skid", "npc") },
	},
	rage = {
		cars = {
			{ role = "me", x = 0, y = 0, z = 0, glow = rgb(255, 40, 20) },
			{ role = "v1", x = -11, y = 5, z = -9, yaw = 30, pitch = 25, roll = 70 },
			{ role = "v2", x = 10, y = 8, z = -13, yaw = -40, pitch = -15, roll = -120 },
			{ role = "v3", x = 1, y = 13, z = -24, yaw = 70, pitch = 40, roll = 180 },
		},
		filler = { Vector3.new(-12, 0, 12), Vector3.new(12, 0, 10) },
		stickers = {
			{ text = "🤬", over = "me", up = 5, size = 34, rot = -6 },
			{ text = "💥", over = "v1", up = 2, size = 26, rot = 12 },
			{ text = "💥", over = "v2", up = 2, size = 22, rot = -14 },
		},
		from = Vector3.new(19, 11, 24),
		to = Vector3.new(0, 4, -8),
		shots = { { "classic", 2 }, { "dutch", 2 }, { "lowHero", 3 }, { "drone", 2 } },
		lift = 5,
		sound = { "KABOOM!", "WHAM!", "KA-POW!" },
		props = { prop("shockwave", "me") },
	},
	sabotagedMe = {
		cars = {
			{ role = "me", x = 0, y = 0, z = 0 },
			{ role = "them", x = 12, y = 0, z = -4 },
		},
		filler = { Vector3.new(0, 0, -13), Vector3.new(-12, 0, -6), Vector3.new(12, 0, 9), Vector3.new(-12, 0, 10) },
		stickers = {
			{ text = "{itemEmoji}", over = "me", up = 5, size = 36, rot = -8 },
			{ text = "😈", over = "them", up = 5, size = 26, rot = 10 },
		},
		shots = { { "classic", 2 }, { "dutch", 1 }, { "lowHero", 1 }, { "side", 2 }, { "drone", 1 } },
		sound = { "BONK!", "ZAP!", "WHAM!" },
	},
	sabotagedThem = {
		cars = {
			{ role = "me", x = 0, y = 0, z = 0 },
			{ role = "them", x = 12, y = 0, z = -4 },
		},
		filler = { Vector3.new(0, 0, -13), Vector3.new(-12, 0, -6), Vector3.new(12, 0, 9), Vector3.new(-12, 0, 10) },
		stickers = {
			{ text = "{itemEmoji}", over = "them", up = 5, size = 36, rot = 8 },
			{ text = "😇", over = "me", up = 5, size = 26, rot = -10 },
		},
		shots = { { "classic", 2 }, { "dutch", 1 }, { "lowHero", 1 }, { "side", 2 }, { "drone", 1 } },
		subject = "them",
		sound = { "BONK!", "ZAP!", "BULLSEYE!" },
	},
	splashMe = {
		cars = {
			{ role = "me", x = 0, y = 0, z = 0 },
			{ role = "them", x = 12, y = 0, z = -2 },
		},
		filler = { Vector3.new(0, 0, -12), Vector3.new(12, 0, -14), Vector3.new(-12, 0, 2), Vector3.new(0, 0, 12) },
		stickers = {
			{ text = "💦", over = "me", up = 4, size = 38, rot = -12 },
			{ text = "😂", over = "them", up = 5, size = 24, rot = 10 },
		},
		shots = { { "classic", 2 }, { "dutch", 1 }, { "lowHero", 2 }, { "side", 1 } },
		sound = { "SPLOOSH!", "SPLASH!", "SPLAT!" },
		props = { prop("splash", "me") },
	},
	splashThem = {
		cars = {
			{ role = "me", x = 0, y = 0, z = 0 },
			{ role = "them", x = 12, y = 0, z = -2 },
		},
		filler = { Vector3.new(0, 0, -12), Vector3.new(12, 0, -14), Vector3.new(-12, 0, 2), Vector3.new(0, 0, 12) },
		stickers = {
			{ text = "💦", over = "them", up = 4, size = 38, rot = 12 },
			{ text = "🎯", over = "me", up = 5, size = 24, rot = -10 },
		},
		shots = { { "classic", 2 }, { "dutch", 1 }, { "lowHero", 2 }, { "side", 1 } },
		subject = "them",
		sound = { "SPLOOSH!", "SPLASH!", "SWISH!" },
		props = { prop("splash", "them") },
	},
	roadside = {
		cars = {
			{ role = "me", x = 0, y = 0, z = 0 },
		},
		filler = { Vector3.new(0, 0, -12), Vector3.new(-12, 0, -5), Vector3.new(-12, 0, 8), Vector3.new(0, 0, 12), Vector3.new(12, 0, 2) },
		stickers = {
			{ text = "{eventEmoji}", at = Vector3.new(24, 6, -14), size = 46, rot = -6 },
			{ text = "😳", over = "me", up = 5, size = 24, rot = 8 },
		},
		-- The classic shot (also what the news format and the split format's REALITY panel use)
		-- frames both the player's car and the event, and the UFO's disc.
		from = Vector3.new(-10, 14, 30),
		to = Vector3.new(12, 2, -10),
		shots = { { "classic", 1 }, { "zoom", 3 }, { "side", 2 }, { "drone", 1 } },
		subjectAt = Vector3.new(24, 0, -14),
		sound = { "WHOA!", "NO WAY!" },
		props = { prop("event", nil, Vector3.new(24, 0, -14)) },
	},
	npcSolo = {
		cars = {
			{ role = "me", x = 0, y = 0, z = -4 },
		},
		filler = {
			Vector3.new(0, 0, 8), Vector3.new(-12, 0, 2), Vector3.new(12, 0, 4), Vector3.new(-12, 0, 14), Vector3.new(12, 0, -12),
			Vector3.new(0, 0, -17), -- the car ahead, so the truck's cab shot has something to look at
		},
		stickers = {
			{ text = "{npcEmoji}", over = "me", up = 5, size = 32, rot = -8 },
		},
		shots = { { "classic", 2 }, { "lowHero", 2 }, { "tele", 1 }, { "side", 1 }, { "drone", 1 } },
		sound = { "HONK!", "BEEP BEEP!" },
	},
	npcBrag = {
		cars = {
			{ role = "me", x = 0, y = 0, z = -11, brake = true },
			{ role = "them", x = 0, y = 0, z = 0, pitch = -4 },
		},
		filler = { Vector3.new(-12, 0, -4), Vector3.new(12, 0, 6), Vector3.new(12, 0, -14) },
		stickers = {
			{ text = "{npcEmoji}", over = "me", up = 5, size = 34, rot = -10 },
			{ text = "😱", over = "them", up = 5, size = 26, rot = 8 },
		},
		-- No telephoto: from behind, the player's car hides the NPC (Stage falls back to classic if a
		-- forced telephoto, the split format's, can't see the subject).
		shots = { { "classic", 2 }, { "dashcam", 3 } },
		pov = "them",
		sound = { "HONK HONK", "SCREECH!" },
		props = { prop("skid", "me") },
	},
	npcFlung = {
		cars = {
			{ role = "me", x = 4, y = 9, z = -8, yaw = 25, pitch = 30, roll = 150 },
			{ role = "them", x = 0, y = 0, z = 0, glow = rgb(255, 40, 20) },
		},
		filler = { Vector3.new(-12, 0, -4), Vector3.new(12, 0, 8) },
		stickers = {
			{ text = "😵", over = "me", up = 3, size = 30, rot = 14 },
			{ text = "🤬", over = "them", up = 5, size = 26, rot = -8 },
		},
		from = Vector3.new(18, 10, 22),
		to = Vector3.new(0, 4, -6),
		shots = { { "classic", 2 }, { "lowHero", 2 }, { "drone", 1 } },
		-- Shots frame the raging car on the ground and look up at the flying NPC.
		subject = "them",
		lift = 4,
		sound = { "WHOOSH!", "YEET!", "BOING!" },
	},
} :: { [string]: Stage }

--------------------------------------------------------------------------------------------------
-- Picture text: memes, news headlines and split-post expectations. Shown INSIDE the picture to
-- every viewer, so never {me} or {them}; {npc}, {item} and {event} (and their emoji) are fine.
-- The game narrates in the third person, and the jokes are on NPCs, the traffic and the app.
-- Memes and headlines are upper-cased after filling, so write them in capitals.
--------------------------------------------------------------------------------------------------

-- A meme: top line, bottom line, and the short line a small still shows on its own.
local function meme(top: string, bottom: string, short: string): Meme
	return { top, bottom, short, top = top, bottom = bottom, short = short }
end

-- An expectation (the split format's left half): a small label and a big emoji.
local function expect(label: string, emoji: string): Expect
	return { label, emoji, label = label, emoji = emoji }
end

Moments.brakeCheck.memes = {
	meme("NOBODY:", "{npc}: 🛑🛑🛑", "{npc}: 🛑🛑🛑"),
	meme("ONE CAR LENGTH OF SPACE", "{npc} SAW IT AS A CHALLENGE", "CHALLENGE ACCEPTED 🛑"),
	meme("TRAFFIC MOVING AT 4 MPH", "{npc} BRAKES ANYWAY", "4 MPH. BRAKES ANYWAY."),
	meme("THE COFFEE WAS IN THE CUP", "THE COFFEE IS NOW ON THE CEILING ☕", "COFFEE: ON THE CEILING ☕"),
	meme("BRAKE LIGHTS SO BRIGHT", "THEY'RE VISIBLE FROM SPACE", "VISIBLE FROM SPACE 🛑"),
	meme("WHEN THE JAM MOVES ONE INCH", "AND {npc} SAYS ABSOLUTELY NOT", "ABSOLUTELY NOT 🛑"),
	meme("THE AIRBAG:", "I WOULD LIKE TO FILE A COMPLAINT", "THE AIRBAG FILED A COMPLAINT"),
	meme("{npc}'S CAR HAS TWO PEDALS", "IT RESPECTS ONE", "ONLY THE BRAKE 🛑"),
}
Moments.brakeCheck.headlines = {
	"{npc} BRAKES FOR NO REASON, CITES 'VIBES' {npcEmoji}",
	"COFFEE RELOCATES TO CEILING AFTER SUDDEN STOP ☕",
	"{npc} DISCOVERS BRAKE PEDAL, USES IT EVERYWHERE",
	"TRAFFIC DOING 4 MPH COMES TO DRAMATIC HALT",
	"LOCAL AIRBAG FILES FORMAL COMPLAINT",
	"EXPERTS: BRAKE CHECKING IN A JAM ACHIEVES NOTHING",
	"BRAKE LIGHTS NOW VISIBLE FROM SPACE 🛑",
}
Moments.brakeCheck.headlineVariants = {
	StudentDriver = {
		"STUDENT DRIVER ACES EMERGENCY STOP, INSTRUCTOR IN TEARS 🔰",
		"LESSON 1: THE BRAKE. STUDENT DRIVER: NAILED IT 🔰",
	},
	BrakeChecker = {
		"BRAKE CHECKER STRIKES AGAIN, STILL NO GAS PEDAL FOUND 😈",
		"BRAKE CHECKER'S BRAKE PADS ASK FOR A DAY OFF",
	},
	LostTourist = {
		"TOURIST STOPS ON HIGHWAY TO READ A SIGN 🗺️",
		"LOST TOURIST BRAKES TO TURN MAP RIGHT WAY UP 🗺️",
	},
}
Moments.brakeCheck.expect = {
	expect("Open road, windows down", "🛣️"),
	expect("A relaxing drive", "😎"),
	expect("Cruise control all the way", "🚗"),
	expect("Making great time", "⏱️"),
}

Moments.rageMode.memes = {
	meme("TRAFFIC: WON'T MOVE", "RAGE MODE: MOVES IT ANYWAY", "TRAFFIC: MOVED 💥"),
	meme("TAKE A DEEP BREATH, THEY SAID", "SURE. THEN RAGE MODE. 💥", "DEEP BREATHS? NO. 💥"),
	meme("THE RAGE METER SAID 100", "NOBODY ARGUED", "THE METER SAID 100 🤬"),
	meme("THOSE CARS WERE IN THE WAY", "WERE.", "THEY WERE IN THE WAY. WERE."),
	meme("ANGER MANAGEMENT, DAY 1", "CARS ARE FLYING. GOING GREAT.", "ANGER MANAGEMENT: GOING GREAT"),
	meme("CHEAPER THAN THERAPY", "LOUDER, TOO 💥", "CHEAPER THAN THERAPY 💥"),
	meme("PHYSICS:", "SURE, WHY NOT", "PHYSICS: SURE, WHY NOT"),
	meme("THE JAM WOULDN'T MOVE", "SO THE JAM GOT MOVED", "THE JAM GOT MOVED 💥"),
}
Moments.rageMode.headlines = {
	"LOCAL COMMUTER REACHES 100% RAGE: THREE CARS REPORT SUDDEN FLIGHT",
	"CARS SEEN FLYING OVER JAM, PHYSICS DECLINES TO COMMENT",
	"JAM MOVES FOR FIRST TIME IN WEEKS. BRIEFLY. UPWARD.",
	"NPC DRIVERS DEMAND SEATBELTS RATED FOR THE SKY",
	"YOGA TEACHER REGRETS SAYING 'LET IT ALL OUT'",
	"FLYING CAR FINALLY INVENTED, BY ACCIDENT 💥",
	"ANGER MANAGEMENT CLASS CANCELLED: INSTRUCTOR AIRBORNE",
}

Moments.sabotaged.memes = {
	meme("JUST TRYING TO GET TO WORK", "{item} HAD OTHER PLANS {itemEmoji}", "{item} HAD OTHER PLANS {itemEmoji}"),
	meme("TRAFFIC WAS ALREADY BAD", "THEN CAME {item} {itemEmoji}", "THEN CAME {item} {itemEmoji}"),
	meme("TODAY'S FORECAST:", "SCATTERED {item} {itemEmoji}", "FORECAST: SCATTERED {item}"),
	meme("WATCH YOUR MIRRORS", "TOO LATE {itemEmoji}", "TOO LATE {itemEmoji}"),
	meme("A CALM COMMUTE", "WAS NOT ON THE MENU TODAY", "CALM COMMUTE: CANCELLED"),
	meme("FRENEMIES:", "THE FRIEND PART IS OPTIONAL {itemEmoji}", "FRENEMIES {itemEmoji}"),
	meme("EVERYTHING IS FINE", "{itemEmoji} THIS IS FINE {itemEmoji}", "THIS IS FINE {itemEmoji}"),
}
Moments.sabotaged.headlines = {
	"COMMUTER HIT BY {item} {itemEmoji}",
	"{item} STRIKES IN THE JAM, SUSPECT STILL IN TRAFFIC",
	"FRENEMY ACTIVITY REPORTED ON THE HIGHWAY",
	"FORECAST: SCATTERED {item} {itemEmoji}",
	"CALM COMMUTE INTERRUPTED BY {item}",
	"WITNESSES SAY {item} CAME OUT OF NOWHERE {itemEmoji}",
}

Moments.sabotager.memes = {
	meme("PROMISED TO BE NICE TODAY", "THEN FOUND THE {item} BUTTON", "THE {item} BUTTON {itemEmoji}"),
	meme("NOTHING PERSONAL", "PROBABLY 😇", "NOTHING PERSONAL. PROBABLY."),
	meme("DIRECT HIT", "THE JAM GOES WILD 🎉", "DIRECT HIT {itemEmoji}"),
	meme("IT WAS AN ACCIDENT", "(IT WAS NOT AN ACCIDENT) 😇", "TOTALLY AN ACCIDENT 😇"),
	meme("NO THOUGHTS", "JUST {item} {itemEmoji}", "NO THOUGHTS. JUST {item}."),
	meme("THEY LOOKED TOO COMFORTABLE", "FIXED IT {itemEmoji}", "FIXED IT {itemEmoji}"),
	meme("CHAOS:", "DELIVERED {itemEmoji}", "CHAOS: DELIVERED {itemEmoji}"),
}
Moments.sabotager.headlines = {
	"{item} LANDS PERFECTLY, JAM GOES WILD {itemEmoji}",
	"SUSPECT SMILES, DENIES ALL KNOWLEDGE OF {item} 😇",
	"'NOTHING PERSONAL,' SAYS SOURCE NEAR THE {item} BUTTON",
	"DIRECT HIT REPORTED. FRIENDSHIP STATUS: COMPLICATED",
	"{item} SIGHTINGS UP 400% IN THIS LANE ALONE",
	"ACCIDENT? EXPERTS SAY ABSOLUTELY NOT {itemEmoji}",
}

Moments.splashed.memes = {
	meme("WINDOW DOWN, VIBES UP", "WINDOW DOWN, SEATS WET 💦", "SEATS: WET 💦"),
	meme("FREE CAR WASH", "INSIDE THE CAR 💦", "FREE CAR WASH (INSIDE) 💦"),
	meme("THE FORECAST SAID DRY", "THE FORECAST WAS WRONG 🌧️", "THE FORECAST WAS WRONG 🌧️"),
	meme("HAIR: 40 MINUTES", "WATER BALLOON: 4 SECONDS 💦", "40 MINUTES. 4 SECONDS. 💦"),
	meme("HYDRATION IS IMPORTANT", "NOT LIKE THIS 💦", "NOT LIKE THIS 💦"),
	meme("LESSON LEARNED:", "ROLL THE WINDOW UP", "ROLL IT UP 💦"),
	meme("THE DONUT SURVIVED", "NOTHING ELSE DID 🍩💦", "THE DONUT SURVIVED 🍩"),
}
Moments.splashed.headlines = {
	"SURPRISE INDOOR RAINFALL HITS ONE CAR 💦",
	"WINDOW LEFT DOWN, METEOROLOGISTS STUNNED",
	"WATER BALLOON SEASON OPENS EARLY THIS YEAR",
	"CAR SEATS NOW 100% WET, OFFICIALS CONFIRM",
	"FORECAST CALLED FOR DRY. FORECAST WAS WRONG. 🌧️",
	"TOWEL SHORTAGE DECLARED IN LANE 2",
}

Moments.splasher.memes = {
	meme("ONE BALLOON", "ONE OPEN WINDOW 🎯", "ONE BALLOON. ONE WINDOW. 🎯"),
	meme("THROWN FROM A MOVING CAR", "(2 MPH STILL COUNTS) 🎯", "2 MPH STILL COUNTS 🎯"),
	meme("SPLASH FIRST", "EXPLAIN NEVER 💦", "SPLASH FIRST. EXPLAIN NEVER."),
	meme("THE AIM:", "UNMATCHED 🎯", "AIM: UNMATCHED 🎯"),
	meme("THREE POINTS", "NOTHING BUT WINDOW 🏀", "NOTHING BUT WINDOW 🏀"),
	meme("THE WATER BALLOON WAR", "HAS BEGUN 💦", "THE WAR HAS BEGUN 💦"),
	meme("THEY LOOKED A LITTLE WARM", "NOT ANYMORE 💦", "COOLED RIGHT OFF 💦"),
}

Moments.roadside.headlines = {
	"{event} SPOTTED BESIDE THE JAM {eventEmoji}",
	"DRIVERS SLOW DOWN TO STARE AT {event}. JAM SOMEHOW SLOWER.",
	"{event} MOVING FASTER THAN THE ENTIRE HIGHWAY",
	"MOST EXCITING THING ALL WEEK: {event} {eventEmoji}",
	"RUBBERNECKERS REPORT BEST DAY EVER 👀",
	"{event} ON THE SHOULDER, TRAFFIC UNMOVED",
}
Moments.roadside.headlineVariants = {
	Cow = {
		"COW OVERTAKES 400 CARS, DOESN'T EVEN HONK 🐄",
		"COW GETS THE SHOULDER LANE, COMMUTERS FURIOUS 🐄",
	},
	UFO = {
		"UFO VISITS THE JAM, LEAVES IMMEDIATELY 🛸",
		"ALIENS STUCK IN TRAFFIC, ASK FOR DIRECTIONS 👽",
	},
	PoliceChase = {
		"POLICE CHASE: ONLY CARS DOING THE SPEED LIMIT 🚓",
		"HIGH-SPEED CHASE PASSES LOW-SPEED JAM 🚓",
	},
	SlowChase = {
		"LIVE: SLOW CHASE ENTERS HOUR THREE 📺",
		"WHITE SUV LEADS POLICE ON CHASE AT 5 MPH 🚓",
		"CHASE STUCK IN SAME JAM AS EVERYONE ELSE 📺",
	},
	Breakdown = {
		"BROKEN-DOWN CAR NO SLOWER THAN THE REST OF THE JAM 🔧",
		"TOW TRUCK STUCK IN THE SAME TRAFFIC AS EVERYONE 🔧",
	},
	Parade = {
		"PARADE OUTPACES RUSH HOUR 🎉",
		"FINALLY, SOMEONE CELEBRATES THIS TRAFFIC 🎉",
	},
	Balloons = {
		"HOT-AIR BALLOONS ALSO GOING NOWHERE 🎈",
		"BALLOONS DRIFT PAST JAM AT RECORD SPEED OF 2 MPH 🎈",
	},
}
Moments.roadside.expect = {
	expect("A quiet drive home", "🌅"),
	expect("Scenic views", "🏞️"),
	expect("Nothing unusual at all", "😌"),
}

Moments.npcFlung.headlines = {
	"{npc} LAUNCHED INTO THE SKY, CALLS IT 'A LOT' {npcEmoji}",
	"NPC DRIVER SEES CLOUDS UP CLOSE, ONE STAR ☁️",
	"SKY TRAFFIC NOW WORSE THAN ROAD TRAFFIC",
	"INSURANCE COMPANY BAFFLED BY 'FLYING' CLAIM",
	"{npc} LANDS, IMMEDIATELY STUCK IN TRAFFIC AGAIN",
	"WITNESSES: CAR 'JUST SORT OF LEFT'",
}
Moments.npcFlung.headlineVariants = {
	Truck = { "SEMI TRUCK ACHIEVES FLIGHT. 18 WHEELS, NONE ON THE GROUND 🚛" },
	Bus = { "BUS PASSENGERS ENJOY UNSCHEDULED SCENIC ROUTE 🚌" },
	SundayDriver = { "SUNDAY DRIVER CALLS FLIGHT 'A LOVELY THRILL' 😊" },
	Texter = { "TEXTING DRIVER LAUNCHED, DOESN'T LOOK UP FROM PHONE 📱" },
	LostTourist = { "TOURIST NOW EVEN MORE LOST, ALSO AIRBORNE 🗺️" },
	StudentDriver = { "STUDENT DRIVER ASKS IF FLYING IS ON THE TEST 🔰" },
	MergeMonster = { "MERGE MONSTER MERGES INTO THE SKY 🦈" },
}

-- NPC accounts' own picture text (their timer posts). They're characters, so first person is fine.
PhoneCatalog.Accounts.SundayDriver.memes = {
	meme("25 MPH IN THE FAST LANE", "SAFETY FIRST! 😊", "SAFETY FIRST! 😊"),
	meme("EVERYONE IS HONKING", "MUST BE A WEDDING! 💐", "MUST BE A WEDDING! 💐"),
	meme("BLINKER ON SINCE TUESDAY", "IT'S FINE 🌸", "BLINKER: ON SINCE TUESDAY"),
	meme("400 CARS BEHIND ME", "I'M SO POPULAR! 🌞", "SO POPULAR! 🌞"),
	meme("SOMEONE FLASHED THEIR LIGHTS", "HOW FRIENDLY! 👋", "HOW FRIENDLY! 👋"),
	meme("STOPPED FOR A BUTTERFLY", "WORTH IT 🦋", "WORTH IT 🦋"),
}
PhoneCatalog.Accounts.Commuter.memes = {
	meme("LEFT AT 6 AM", "IT IS SOMEHOW STILL 6 AM", "STILL 6 AM ☕"),
	meme("PODCAST EPISODE 47", "SAME BUMPER STICKER", "EPISODE 47. SAME BUMPER."),
	meme("MOVED SIX FEET", "PERSONAL BEST 🏆", "PERSONAL BEST 🏆"),
	meme("MONDAY:", "ALSO TUESDAY, WEDNESDAY AND THURSDAY", "EVERY DAY IS MONDAY"),
	meme("COFFEE: GONE", "COMMUTE: NOT GONE ☕", "COFFEE GONE. COMMUTE NOT. ☕"),
	meme("HOW IT STARTED: 20 MINUTES", "HOW IT'S GOING: 3 HOURS", "20 MINUTES? 3 HOURS."),
}
PhoneCatalog.Accounts.Commuter.expect = {
	expect("20 minute commute", "⏱️"),
	expect("Home in time for dinner", "🍝"),
	expect("Light traffic", "🚗"),
}
PhoneCatalog.Accounts.StudentDriver.expect = {
	expect("Smooth first lesson", "🔰"),
	expect("Perfect parallel park", "🅿️"),
	expect("Instructor smiling", "😊"),
}
PhoneCatalog.Accounts.StudentDriver.quoteFont = Enum.Font.IndieFlower

--------------------------------------------------------------------------------------------------
-- Looks: camera shots, filters, sets, weather and formats (Phone/Stage, Scenery, Overlays,
-- Formats draw them; PhoneService.pickLook picks them). post.look = { f, s, t, c, w }.
--------------------------------------------------------------------------------------------------

-- Camera shots. Stage coordinates: cars face -Z, +X is right, lanes are 12 studs apart, the road
-- surface is CarBody.GROUND. A shot's `from` and `to` are offsets from its base point:
--   "classic"  no offsets: stage.from / stage.to, else DEFAULT_FROM / DEFAULT_TO (today's shot)
--   "subject"  S = stage.subjectAt, else the car of stage.subject (default "me")
--   "pov"      P = the car of stage.pov (default "me"), for the dashcam
-- (the base point is the car's stage x, y, z). The camera is
-- CFrame.lookAt(base + from, base + to, up or Vector3.yAxis) * CFrame.Angles(0, 0, rad(roll)),
-- with `lift` adding stage.lift to the target's Y. Signature shots (reverse, cab, window) come only
-- from an NPC account's NpcLooks and frame that NPC from inside its own car.
local V = Vector3.new
PhoneCatalog.Shots = {
	classic = { base = "classic", fov = 40 },
	dutch = { base = "classic", fov = 34, roll = 12 },
	lowHero = { base = "subject", from = V(6, 1.1, 13), to = V(0, 2.4, -6), lift = true, fov = 55 },
	-- The "wall of brake lights": Config.Phone.TeleFiller extra cars, every tail light blazing.
	tele = { base = "subject", from = V(-5, 6, 150), to = V(0, 2, -6), fov = 8, extraFiller = "tele" },
	zoom = { base = "subject", from = V(-28, 6, 150), to = V(0, 0, 0), fov = 7, extraFiller = "tele", hud = "zoom", burst = false },
	side = { base = "subject", from = V(42, 3.2, -3), to = V(0, 2, -3), fov = 24 },
	-- Straight down with +X as screen-up, so the road runs across the wide still.
	drone = {
		base = "subject", from = V(0, 120, 0), to = V(0, 0, 0), up = Vector3.xAxis, fov = 32,
		lod = true, extraFiller = "drone", hud = "copter", filter = false, burst = false,
	},
	dashcam = { base = "pov", from = V(-1.1, 3.3, 1.2), to = V(0, 2.2, -24), fov = 62, hide = "pov", hud = "dashcam", filter = false, burst = false },
	reverse = {
		base = "subject", from = V(0, 2.8, 5.5), to = V(0, 1.6, 24), fov = 75,
		hide = "subject", hud = "reverseCam", filter = false, burst = false, signature = true,
	},
	cab = {
		base = "subject", from = V(-1.6, 9.5, -3), to = V(0, 0, -28), fov = 55,
		hide = "subject", hud = "cabDoor", filter = false, burst = false, signature = true,
	},
	window = {
		base = "subject", from = V(-2.6, 6.5, -2), to = V(-30, 2.5, -4), fov = 58,
		hide = "subject", hud = "busWindow", filter = false, burst = false, signature = true,
	},
} :: { [string]: Shot }

-- Filters: a label (the pill on a photo; "" for none) and the tint multiplied into the viewport's
-- ImageColor3. Labels avoid real brand names, so the instant-camera filter is "Instant".
PhoneCatalog.Filters = {
	none = { label = "" },
	vhs = { label = "VHS", tint = rgb(235, 225, 255) },
	polaroid = { label = "Instant", tint = rgb(255, 236, 205) },
	cctv = { label = "CCTV", tint = rgb(185, 200, 195) },
	retro = { label = "1987", tint = rgb(255, 214, 160) },
	nightvision = { label = "Night Vision", tint = rgb(120, 255, 140) },
} :: { [string]: { label: string, tint: Color3? } }

-- Night vision only makes sense in the dark, or with a UFO overhead (filterAllowed).
PhoneCatalog.NightVisionEvents = { UFO = true } :: { [string]: boolean }

-- A downtown tower: [1..6] and x, z, w, d, h, color (studs; x, z the footprint's centre).
export type Tower = { [number]: any, x: number, z: number, w: number, d: number, h: number, color: Color3 }
local function tower(x: number, z: number, w: number, d: number, h: number, color: Color3): Tower
	return { x, z, w, d, h, color, x = x, z = z, w = w, d = d, h = h, color = color }
end

-- Scenery sets behind the road (Phone/Scenery builds them; the recipes live there). Every tower's
-- inner edge stays at least 29 studs off the centreline, clear of the road and its shoulders.
PhoneCatalog.Sets = {
	open = { label = "Open road" },
	walls = { label = "Sound walls" },
	overpass = { label = "Overpass" },
	bridge = { label = "Bridge" },
	downtown = {
		label = "Downtown",
		towers = {
			tower(-36, -14, 10, 12, 34, rgb(120, 128, 140)),
			tower(38, -20, 12, 14, 48, rgb(96, 110, 132)),
			tower(-50, -40, 14, 14, 62, rgb(140, 146, 156)),
			tower(52, -52, 14, 12, 28, rgb(110, 124, 150)),
			tower(-40, -70, 12, 16, 44, rgb(84, 96, 118)),
			tower(42, -84, 12, 12, 70, rgb(150, 154, 162)),
			tower(-62, -96, 16, 14, 36, rgb(104, 116, 134)),
			tower(64, -110, 16, 16, 54, rgb(128, 136, 150)),
			tower(-46, -124, 14, 12, 66, rgb(92, 104, 126)),
			tower(34, -128, 10, 10, 22, rgb(136, 140, 148)),
		},
	},
} :: { [string]: { label: string, towers: { Tower }? } }

-- Which set a player's moment gets, from where their car is (PhoneService.pickLook):
-- RoadNetwork.featureAt(track.road, track.s), then the road's kind, then a weighted pick.
PhoneCatalog.SetByFeature = { bridge = "bridge", tunnel = "overpass", overpass = "overpass", underpass = "overpass" } :: { [string]: string }
PhoneCatalog.SetByRoadKind = { street = "downtown", ramp = "downtown" } :: { [string]: string }
PhoneCatalog.SetPicks = {
	player = { { "open", 3 }, { "walls", 2 }, { "overpass", 1 } }, -- anywhere else, or no track
	npc = { { "open", 3 }, { "walls", 2 }, { "overpass", 1 }, { "bridge", 1 }, { "downtown", 1 } },
} :: { [string]: { Weighted } }

-- The weather stamped on a post (ReplicatedStorage.RoadRageWorld's "Weather" when it was made).
PhoneCatalog.Weathers = { "Clear", "Cloudy", "Rain", "Storm", "Fog" } :: { string }

-- Post formats. captionInPicture: the card draws the caption itself (the Feed shows only the tags).
-- needs: the content a format can't do without (formatAllowed):
--   "memes" / "headlines" / "expect"  that list on the moment (or on the NPC account for npc posts)
--   "short"                           a caption template of at most Config.Phone.CardTextMax characters
PhoneCatalog.Formats = {
	photo = { wide = false, captionInPicture = false },
	meme = { wide = false, captionInPicture = false, needs = "memes" },
	news = { wide = false, captionInPicture = false, needs = "headlines" },
	split = { wide = false, captionInPicture = false, needs = "expect" },
	honker = { wide = false, captionInPicture = true, needs = "short" },
	quote = { wide = false, captionInPicture = true, needs = "short" },
} :: { [string]: { wide: boolean, captionInPicture: boolean, needs: string? } }

-- Per kind of post: format weights (f) and filter weights (t). Shots come from the post's stage.
PhoneCatalog.Looks = {
	brakeCheck = {
		f = { { "photo", 5 }, { "meme", 2 }, { "split", 2 }, { "news", 1 } },
		t = { { "none", 6 }, { "cctv", 2 }, { "vhs", 1 }, { "retro", 1 }, { "nightvision", 1 } },
	},
	rageMode = {
		f = { { "photo", 5 }, { "news", 2 }, { "meme", 2 } },
		t = { { "none", 5 }, { "vhs", 2 }, { "retro", 1 }, { "nightvision", 1 } },
	},
	sabotaged = {
		f = { { "photo", 4 }, { "news", 2 }, { "meme", 1 } },
		t = { { "none", 5 }, { "cctv", 2 }, { "vhs", 1 }, { "nightvision", 1 } },
	},
	sabotager = {
		f = { { "photo", 4 }, { "news", 1 }, { "meme", 1 } },
		t = { { "none", 5 }, { "vhs", 1 }, { "retro", 1 }, { "cctv", 1 } },
	},
	splashed = {
		f = { { "photo", 4 }, { "meme", 2 }, { "news", 1 } },
		t = { { "none", 5 }, { "polaroid", 2 }, { "vhs", 1 } },
	},
	splasher = {
		f = { { "photo", 4 }, { "meme", 2 } },
		t = { { "none", 5 }, { "polaroid", 1 }, { "retro", 1 } },
	},
	roadside = {
		f = { { "photo", 4 }, { "news", 3 }, { "split", 1 } },
		t = { { "none", 4 }, { "vhs", 2 }, { "nightvision", 2 }, { "cctv", 1 }, { "retro", 1 }, { "polaroid", 1 } },
	},
	npc = {
		f = { { "photo", 3 }, { "honker", 2 }, { "quote", 2 }, { "meme", 1 } },
		t = { { "none", 5 }, { "polaroid", 2 }, { "retro", 1 }, { "vhs", 1 } },
	},
	npcBrag = {
		f = { { "photo", 3 }, { "honker", 3 } },
		t = { { "none", 5 }, { "cctv", 1 }, { "vhs", 1 } },
	},
	npcFlung = {
		f = { { "photo", 3 }, { "honker", 2 }, { "news", 1 } },
		t = { { "none", 5 }, { "vhs", 1 }, { "nightvision", 1 } },
	},
} :: { [string]: { f: { Weighted }, t: { Weighted } } }

-- 📷 Camera snaps (shared/PhoneSnap): the moment, its look, its zoom shots and a fallback stage. A
-- snap's real stage is built from the post itself (stageFor below).
Moments.snap = PhoneSnap.Moment :: any
PhoneCatalog.Looks.snap = PhoneSnap.Looks :: any
PhoneCatalog.Stages.snap = PhoneSnap.FallbackStage :: any
for id, shot in PhoneSnap.Shots do
	PhoneCatalog.Shots[id] = shot :: any
end

-- NPC accounts' signature looks, on their own timer posts (kind "npc") only. Each list is ADDED to
-- the base weights (Looks.npc.f / .t, the npcSolo stage's shots): an id already there gains the
-- weight. thumb: an instant-camera (polaroid) picture gets a thumb over the lens.
PhoneCatalog.NpcLooks = {
	BrakeChecker = { s = { { "reverse", 3 } } },
	Truck = { s = { { "cab", 3 } } },
	Bus = { s = { { "window", 3 } } },
	Rubbernecker = { s = { { "zoom", 3 } } },
	SundayDriver = { f = { { "quote", 3 } }, t = { { "polaroid", 3 } }, thumb = true },
	Texter = { f = { { "honker", 4 } } },
	LostTourist = { f = { { "quote", 2 } }, s = { { "drone", 2 } }, t = { { "retro", 2 } } },
	StudentDriver = { f = { { "split", 2 } } },
	Commuter = { f = { { "honker", 2 } }, t = { { "cctv", 1 } } },
} :: { [string]: { f: { Weighted }?, s: { Weighted }?, t: { Weighted }?, thumb: boolean? } }

-- City accounts mostly write text posts: a line short enough is usually drawn as a card.
for _, id in PhoneCatalog.CityAccountIds do
	PhoneCatalog.NpcLooks[id] = { f = { { "honker", 6 }, { "quote", 3 } } }
end

-- Where a picture says it was taken (news sub-strip, quote byline, the computer feed's header).
PhoneCatalog.LocationNames = {
	open = "Route 7 Northbound",
	walls = "The Sound Wall Stretch",
	overpass = "Under the Exit 7 Overpass",
	bridge = "Rage River Bridge",
	downtown = "Downtown Gridlock",
} :: { [string]: string }

-- The overpass set's green gantry sign (short: it's a few pixels wide on a phone).
PhoneCatalog.SignTexts = {
	"EXIT 7 CLOSED",
	"ALL LANES STOPPED",
	"EXPECT DELAYS. ALL OF THEM.",
	"DOWNTOWN: 2 HRS",
	"JAM AHEAD. ALSO BEHIND.",
	"HONKING WILL NOT HELP",
	"LEFT LANE: NO",
} :: { string }

-- The news format's ticker (4 in a row from a seeded start). Traffic news about NPCs, traffic
-- and the app, never about a player.
PhoneCatalog.Tickers = {
	"Sunday Driver's blinker enters its third week",
	"Brake Checker denies owning a gas pedal",
	"Lost Tourist passes the same billboard for the ninth time",
	"Scientists confirm the left lane is not faster",
	"City Bus stops at every stop, and several non-stops",
	"Local cow outpaces entire highway",
	"Merge Monster merges into a lane that does not exist",
	"Won't Let You Merge still won't let you merge",
	"Texting Driver replies 'omw' for the 40th time today",
	"Student Driver's instructor requests hazard pay",
	"Semi Truck completes 9-point turn, everyone claps",
	"Rubbernecker slows to 1 mph to look at nothing",
	"Average speed on the ring road: yes",
	"Weather: partly cloudy with a chance of brake lights",
	"HonkGram passes one billion honks, nobody moves",
	"Experts: honking does not move cars. Honking continues",
	"Exit 7 still closed. Exit 7 may be a myth",
	"Commuter finishes entire podcast series, still on Mile 7",
	"Traffic report: the jam is now visible from space",
	"UFO spotted over the jam, refuses to land, cites parking",
} :: { string }

-- Handwritten lines under an instant-camera (polaroid) picture.
PhoneCatalog.PolaroidLines = {
	"the jam, day 400",
	"wish you were here (you are, 3 cars back)",
	"road trip!! (we did not move)",
	"best commute ever :)",
	"mile 7. again.",
	"our favourite spot in traffic",
	"stopped for a photo. so did everyone",
	"greetings from the jam!",
} :: { string }

-- "Honker for ..." in a honker card's footer.
PhoneCatalog.HonkerDevices = { "Steering Wheel", "Cupholder", "Rear View Mirror", "Glovebox", "Sun Visor" } :: { string }

--------------------------------------------------------------------------------------------------
-- Building a caption (same code on the server and every client)
--------------------------------------------------------------------------------------------------

-- Every caption a post of `kind` can use, in a fixed order: the moment's own captions, then the
-- variants for `key` (an NPC personality or roadside event), then the NPC account's own lines.
-- Posts store an index into this list.
function PhoneCatalog.captionPool(kind: string, key: string?): { string }
	local moment = Moments[kind]
	if not moment then
		return {}
	end
	local pool = table.clone(moment.captions)
	if key then
		local variants = moment.variants and moment.variants[key]
		if variants then
			table.move(variants, 1, #variants, #pool + 1, pool)
		end
		local account = PhoneCatalog.Accounts[key]
		local field = moment.accountLines
		if account and field then
			local lines = (account :: any)[field]
			if lines then
				table.move(lines, 1, #lines, #pool + 1, pool)
			end
		end
	end
	return pool
end

-- Every hashtag a post of `kind` can carry: the moment's own, then the global ones.
function PhoneCatalog.tagPool(kind: string): { string }
	local moment = Moments[kind]
	local pool = if moment then table.clone(moment.tags) else {}
	table.move(PhoneCatalog.GlobalTags, 1, #PhoneCatalog.GlobalTags, #pool + 1, pool)
	return pool
end

-- Who an NPC actor ({ k = "n", p = id, h = ? }) is: a DriverPersonalities driver, or a city
-- account, which carries its own name, emoji and car. nil for anything else.
function PhoneCatalog.npcFace(actor: any): { name: string, emoji: string, body: string, color: Color3? }?
	if type(actor) ~= "table" or actor.k ~= "n" then
		return nil
	end
	local personality = DriverPersonalities.ById[actor.p]
	if personality then
		return { name = personality.displayName, emoji = personality.emoji, body = personality.body, color = personality.color }
	end
	local account = PhoneCatalog.Accounts[actor.p]
	if not account or not account.emoji then
		return nil
	end
	local name = account.name
	if account.handles then
		name = if type(actor.h) == "number" then account.handles[actor.h] else nil
	end
	return { name = name or PhoneCatalog.Someone, emoji = account.emoji, body = account.body or "Sedan", color = nil }
end

-- The display name of a post's actor: a player's DisplayName, an NPC's character name, or
-- "someone" once they've untagged themselves.
function PhoneCatalog.actorName(actor: any): string
	if type(actor) ~= "table" then
		return PhoneCatalog.Someone
	end
	if actor.k == "p" and type(actor.n) == "string" then
		return actor.n
	elseif actor.k == "n" then
		local face = PhoneCatalog.npcFace(actor)
		return if face then face.name else PhoneCatalog.Someone
	end
	return PhoneCatalog.Someone
end

-- The "@handle" of an NPC actor's account, or nil when the name already is the handle (the small
-- random accounts) or the actor isn't an NPC account.
function PhoneCatalog.handleOf(actor: any): string?
	if type(actor) ~= "table" or actor.k ~= "n" then
		return nil
	end
	local account = PhoneCatalog.Accounts[actor.p]
	if not account or account.handles or account.handle == "" then
		return nil
	end
	return account.handle
end

-- Does the post name a player other than its author (or someone who untagged themselves)? Those
-- are the posts 🤡 can't go on. Same answer on the server and every phone, whatever names a
-- phone was shown.
function PhoneCatalog.namesOtherPlayer(post: any): boolean
	local roles = post.roles or {}
	for index, actor in post.actors or {} do
		if index ~= roles.me and type(actor) == "table" and actor.k ~= "n" then
			return true
		end
	end
	return false
end

-- The key captionPool uses for a post: its NPC's personality, else its roadside event.
function PhoneCatalog.captionKey(post: any): string?
	local roles = post.roles or {}
	local npcActor = roles.npc and post.actors and post.actors[roles.npc]
	if npcActor and npcActor.k == "n" then
		return npcActor.p
	end
	local extra = post.x or {}
	return if type(extra.event) == "string" then extra.event else nil
end

-- The values that fill a post's placeholders.
function PhoneCatalog.fields(post: any): { [string]: string }
	local actors = post.actors or {}
	local roles = post.roles or {}
	local extra = post.x or {}
	local fields = {
		me = PhoneCatalog.actorName(actors[roles.me or 1]),
		them = PhoneCatalog.actorName(actors[roles.them or 0]),
		npc = "a driver",
		npcEmoji = "🚗",
		item = "something",
		itemEmoji = "💥",
		event = "something",
		eventEmoji = "👀",
	}
	local npcActor = roles.npc and actors[roles.npc]
	local face = PhoneCatalog.npcFace(npcActor)
	if face then
		fields.npc = face.name
		fields.npcEmoji = face.emoji
	end
	local item = type(extra.item) == "string" and SabotageCatalog.ById[extra.item]
	if item then
		fields.item = item.name
		fields.itemEmoji = item.emoji
	end
	local event = type(extra.event) == "string" and PhoneCatalog.Events[extra.event]
	if event then
		fields.event = event.label
		fields.eventEmoji = event.emoji
	end
	return fields
end

-- Fills {placeholders} in `text` from `fields`. Unknown placeholders are left as they are.
function PhoneCatalog.fill(text: string, fields: { [string]: string }): string
	local result = string.gsub(text, "{(%w+)}", function(name: string): string?
		return fields[name]
	end)
	return result
end

-- A post's caption and hashtags, ready to show.
function PhoneCatalog.render(post: any): (string, { string })
	local pool = PhoneCatalog.captionPool(post.kind, PhoneCatalog.captionKey(post))
	local template = pool[post.cap] or pool[1] or ""
	local caption = PhoneCatalog.fill(template, PhoneCatalog.fields(post))
	-- "someone water-ballooned me" reads better as "Someone water-ballooned me".
	caption = string.gsub(caption, "^%l", string.upper)
	local tags = {}
	local tagPool = PhoneCatalog.tagPool(post.kind)
	for _, index in post.tags or {} do
		local tag = tagPool[index]
		if tag then
			table.insert(tags, tag)
		end
	end
	return caption, tags
end

--------------------------------------------------------------------------------------------------
-- Looks: picking and checking (same code on the server and every client)
--------------------------------------------------------------------------------------------------

local TWO_31 = 2147483648
local TWO_16 = 65536
local LCG_A = 1103515245

-- A number from 1 to n, the same on every phone: ((seed * 1103515245 + salt * 12345) // 65536) % n + 1.
-- The arithmetic is done modulo 2^31 (the product is split so it never loses precision, whatever
-- the seed), so think of it as (that // 65536) % 32768 % n + 1. Every small choice inside a picture
-- (the meme, the headline, counts, streaks, the sound word) uses its own fixed `salt`.
function PhoneCatalog.roll(seed: number, salt: number, n: number): number
	n = math.floor(tonumber(n) or 0)
	if n <= 1 then
		return 1
	end
	local s = tonumber(seed) or 0
	if s ~= s or s == math.huge or s == -math.huge then
		s = 0
	end
	s = math.floor(s) % TWO_31
	local hi = s // TWO_16
	local lo = s % TWO_16
	-- (hi * 2^16 + lo) * A mod 2^31, with every partial product under 2^53.
	local x = ((hi * LCG_A) % 32768) * TWO_16 + (lo * LCG_A) % TWO_31
	local t = math.floor(tonumber(salt) or 0) % TWO_31
	x = (x + (t * 12345) % TWO_31) % TWO_31
	return (x // TWO_16) % n + 1
end

-- The id a weighted list { { id, weight }, ... } lands on for r01 in [0, 1). "" for an empty list.
function PhoneCatalog.pickWeighted(list: { Weighted }, r01: number): string
	local total = 0
	for _, entry in list do
		total += math.max(0, tonumber(entry[2]) or 0)
	end
	if total <= 0 then
		return if list[1] then tostring(list[1][1]) else ""
	end
	local target = math.clamp(tonumber(r01) or 0, 0, 0.999999) * total
	for _, entry in list do
		target -= math.max(0, tonumber(entry[2]) or 0)
		if target < 0 then
			return tostring(entry[1])
		end
	end
	return tostring(list[#list][1])
end

-- Two weighted lists added together (an id in both gets both weights), in a fixed order.
local function mergeWeights(base: { Weighted }, extra: { Weighted }?): { Weighted }
	local merged = {}
	local at = {}
	for _, list in { base, extra or {} } do
		for _, entry in list do
			local id = entry[1]
			if at[id] then
				merged[at[id]][2] += entry[2]
			else
				table.insert(merged, { id, entry[2] })
				at[id] = #merged
			end
		end
	end
	return merged
end

local function listHas(list: { Weighted }, id: string): boolean
	for _, entry in list do
		if entry[1] == id then
			return true
		end
	end
	return false
end

-- The stage a kind of post is drawn on (npcSolo for anything unknown).
local function stageForKind(kind: any): (string, Stage)
	local moment = type(kind) == "string" and Moments[kind]
	local id = if moment then moment.stage else ""
	local stage = PhoneCatalog.Stages[id]
	if stage then
		return id, stage
	end
	return "npcSolo", PhoneCatalog.Stages.npcSolo
end

-- The stage a post is drawn on (the same lookup Phone/Stage has always used). A snap carries its
-- own: the cars where the server measured them (PhoneSnap.stageFor).
function PhoneCatalog.stageFor(post: any): (string, Stage)
	if type(post) == "table" and post.kind == PhoneSnap.KIND then
		local stage = PhoneSnap.stageFor(post)
		if stage then
			return "snap", stage :: Stage
		end
	end
	return stageForKind(type(post) == "table" and post.kind or nil)
end

-- The NPC account's signature look, which only its own timer posts (kind "npc") use.
function PhoneCatalog.npcLookFor(kind: string, key: string?)
	if kind ~= "npc" or not key then
		return nil
	end
	return PhoneCatalog.NpcLooks[key]
end

-- Every weighted list a post of `kind` picks its look from: formats (f), shots (s) and filters
-- (t), with the NPC account's signature look added in. PhoneService.pickLook draws from these.
function PhoneCatalog.lookWeights(kind: string, key: string?): { f: { Weighted }, s: { Weighted }, t: { Weighted } }
	local looks = PhoneCatalog.Looks[kind] or PhoneCatalog.Looks.npc
	local _, stage = stageForKind(kind)
	local signature = PhoneCatalog.npcLookFor(kind, key)
	return {
		f = mergeWeights(looks.f, signature and signature.f),
		s = mergeWeights(stage.shots, signature and signature.s),
		t = mergeWeights(looks.t, signature and signature.t),
	}
end

-- Can a post of `kind` (with caption key `key`) be drawn in `format`? A format is dropped when its
-- content is missing: meme needs memes, news needs headlines, split needs expectations (on the
-- moment, or on the NPC account for npc posts), and honker and quote need a caption template of
-- at most Config.Phone.CardTextMax characters.
function PhoneCatalog.formatAllowed(kind: string, key: string?, format: string, capTemplate: string?): boolean
	local spec = PhoneCatalog.Formats[format]
	local moment = Moments[kind]
	if not spec or not moment then
		return false
	end
	local needs = spec.needs
	if not needs then
		return true
	end
	if needs == "short" then
		if type(capTemplate) ~= "string" or capTemplate == "" then
			return false
		end
		local length = utf8.len(capTemplate) or #capTemplate
		return length <= Config.Phone.CardTextMax
	end
	local list = (moment :: any)[needs]
	if type(list) == "table" and #list > 0 then
		return true
	end
	local account = kind == "npc" and key and PhoneCatalog.Accounts[key]
	if account then
		local own = (account :: any)[needs]
		return type(own) == "table" and #own > 0
	end
	return false
end

-- Can a picture use `filter`? Night vision only at night (phase 4) or with a UFO overhead.
function PhoneCatalog.filterAllowed(filter: string, phase: number?, event: string?): boolean
	if not PhoneCatalog.Filters[filter] then
		return false
	end
	if filter == "nightvision" then
		return phase == 4 or (event ~= nil and PhoneCatalog.NightVisionEvents[event] == true)
	end
	return true
end

-- Every headline a news post of `kind` can show: the moment's own, then the variants for `key`.
-- Pick one with roll(seed, 14, #list).
function PhoneCatalog.headlinePool(kind: string, key: string?): { string }
	local moment = Moments[kind]
	if not moment or not moment.headlines then
		return {}
	end
	local pool = table.clone(moment.headlines)
	local variants = key and moment.headlineVariants and moment.headlineVariants[key]
	if variants then
		table.move(variants, 1, #variants, #pool + 1, pool)
	end
	return pool
end

-- Every meme (or expectation) a post of `kind` can show: the moment's own, else the NPC account's.
function PhoneCatalog.memePool(kind: string, key: string?): { Meme }
	local moment = Moments[kind]
	if moment and moment.memes then
		return moment.memes
	end
	local account = kind == "npc" and key and PhoneCatalog.Accounts[key]
	return (account and account.memes) or {}
end

function PhoneCatalog.expectPool(kind: string, key: string?): { Expect }
	local moment = Moments[kind]
	if moment and moment.expect then
		return moment.expect
	end
	local account = kind == "npc" and key and PhoneCatalog.Accounts[key]
	return (account and account.expect) or {}
end

-- The look a post is drawn with. Every field of post.look is checked (a string, in its catalog,
-- allowed for this kind of post and its stage); a missing or bad one falls back on the seed, so
-- posts made before looks existed still draw, the same on every phone. Night vision isn't
-- re-checked here (the phone doesn't know the server's phase rule inputs), only that the kind can
-- use it.
function PhoneCatalog.resolveLook(post: any): Look
	local look = if type(post) == "table" and type(post.look) == "table" then post.look else {}
	local kind = if type(post) == "table" and type(post.kind) == "string" then post.kind else "npc"
	local seed = if type(post) == "table" then tonumber(post.seed) or 0 else 0
	local key = if type(post) == "table" then PhoneCatalog.captionKey(post) else nil
	local _, stage = PhoneCatalog.stageFor(post)
	local weights = PhoneCatalog.lookWeights(kind, key)

	local f = look.f
	if type(f) ~= "string" or not listHas(weights.f, f) then
		f = "photo"
	elseif f ~= "photo" then
		local pool = PhoneCatalog.captionPool(kind, key)
		local template = pool[tonumber(post.cap) or 1] or pool[1]
		if not PhoneCatalog.formatAllowed(kind, key, f, template) then
			f = "photo"
		end
	end

	local s = look.s
	if type(s) ~= "string" or not PhoneCatalog.Shots[s] or not listHas(weights.s, s) then
		local shots = stage.shots
		s = if #shots > 0 then shots[PhoneCatalog.roll(seed, 1, #shots)][1] else "classic"
		if not PhoneCatalog.Shots[s] then
			s = "classic"
		end
	end

	local t = look.t
	if type(t) ~= "string" or not PhoneCatalog.Filters[t] or not listHas(weights.t, t) then
		t = "none"
	end
	if PhoneCatalog.Shots[s].filter == false then
		t = "none"
	end

	local c = look.c
	if type(c) ~= "string" or not PhoneCatalog.Sets[c] then
		c = "open"
	end

	local w = look.w
	if type(w) ~= "string" or not table.find(PhoneCatalog.Weathers, w) then
		w = "Clear"
	end

	return { f = f, s = s, t = t, c = c, w = w }
end

--------------------------------------------------------------------------------------------------
-- Emoji age check (the same ranges tools/luau-check uses)
--------------------------------------------------------------------------------------------------

-- Emoji 13.0+ code points: most of U+1FA70-1FAFF, apart from these Emoji 12.0 ranges...
local EMOJI_12_IN_EXTENDED_A = { { 0x1FA70, 0x1FA73 }, { 0x1FA78, 0x1FA7A }, { 0x1FA80, 0x1FA82 }, { 0x1FA90, 0x1FA95 } }
-- ...and these, elsewhere.
local NEW_EMOJI_ELSEWHERE = {
	[0x1F6D6] = true, [0x1F6D7] = true, [0x1F6DC] = true, [0x1F6DD] = true, [0x1F6DE] = true, [0x1F6DF] = true,
	[0x1F6FB] = true, [0x1F6FC] = true, [0x1F7F0] = true, [0x1F90C] = true, [0x1F972] = true, [0x1F977] = true,
	[0x1F978] = true, [0x1F979] = true, [0x1F9A3] = true, [0x1F9A4] = true, [0x1F9AB] = true, [0x1F9AC] = true,
	[0x1F9AD] = true, [0x1F9CB] = true, [0x1F9CC] = true, [0x26A7] = true,
}

local function tooNew(codepoint: number): boolean
	if codepoint >= 0x1FA70 and codepoint <= 0x1FAFF then
		for _, range in EMOJI_12_IN_EXTENDED_A do
			if codepoint >= range[1] and codepoint <= range[2] then
				return false
			end
		end
		return true
	end
	return NEW_EMOJI_ELSEWHERE[codepoint] == true
end

-- True if `text` holds an emoji newer than Emoji 12.0 (Roblox would draw nothing for it).
function PhoneCatalog.hasTooNewEmoji(text: string): boolean
	local ok, found = pcall(function()
		for _, codepoint in utf8.codes(text) do
			if tooNew(codepoint) then
				return true
			end
		end
		return false
	end)
	return not ok or found == true -- text that isn't valid UTF-8 doesn't pass either
end

-- Symbols Roblox's fonts have no glyph for (they draw as a box or nothing): curly quotes, bullets,
-- ● ✕ ▸ ™. Picture text sticks to ASCII, emoji, "·" and "—".
local NO_GLYPH = {
	[0x2018] = true, [0x2019] = true, [0x201C] = true, [0x201D] = true, [0x2022] = true, [0x25CF] = true,
	[0x2715] = true, [0x25B8] = true, [0x2122] = true, [0x2026] = true,
}

-- True if `text` holds a symbol from NO_GLYPH.
function PhoneCatalog.hasMissingGlyph(text: string): boolean
	local ok, found = pcall(function()
		for _, codepoint in utf8.codes(text) do
			if NO_GLYPH[codepoint] then
				return true
			end
		end
		return false
	end)
	return not ok or found == true
end

-- Every piece of text in this catalog that can reach a screen, checked for emoji Roblox can't draw
-- and symbols its fonts lack; picture text (memes, headlines, tickers, the sign, sound words, the
-- polaroid lines) is also checked for player names ({me} / {them}), since everyone sees it.
-- Returns the offending strings (empty when everything is fine), each a plain string for a
-- too-new emoji, or prefixed with the reason ("names a player in picture text: ...",
-- "symbol Roblox fonts can't draw: ..."). PhoneService warns about them.
function PhoneCatalog.check(): { string }
	local bad = {}
	local function look(text: string)
		if PhoneCatalog.hasTooNewEmoji(text) then
			table.insert(bad, text)
		end
		if PhoneCatalog.hasMissingGlyph(text) then
			table.insert(bad, "symbol Roblox fonts can't draw: " .. text)
		end
	end
	-- Shown inside the picture to every viewer: no player names.
	local function picture(text: string)
		look(text)
		if string.find(text, "{me}", 1, true) or string.find(text, "{them}", 1, true) then
			table.insert(bad, "names a player in picture text: " .. text)
		end
	end
	local function memes(list: { Meme }?)
		for _, entry in list or {} do
			picture(entry.top)
			picture(entry.bottom)
			picture(entry.short)
		end
	end
	local function expects(list: { Expect }?)
		for _, entry in list or {} do
			picture(entry.label)
			picture(entry.emoji)
		end
	end
	for _, app in PhoneCatalog.Apps do
		look(app.emoji)
		look(app.name)
	end
	for _, reaction in PhoneCatalog.Reactions do
		look(reaction.emoji)
	end
	for _, event in PhoneCatalog.Events do
		look(event.emoji)
	end
	look(table.concat(PhoneCatalog.GlobalTags, " "))
	for _, text in PhoneCatalog.Text do
		look(text)
	end
	for _, moment in Moments do
		look(moment.emoji)
		look(moment.label)
		look(table.concat(moment.captions, " "))
		look(table.concat(moment.tags, " "))
		for _, list in moment.variants or {} do
			look(table.concat(list, " "))
		end
		memes(moment.memes)
		expects(moment.expect)
		for _, text in moment.headlines or {} do
			picture(text)
		end
		for _, list in moment.headlineVariants or {} do
			for _, text in list do
				picture(text)
			end
		end
	end
	for _, account in PhoneCatalog.Accounts do
		look(account.handle)
		look((account.name or "") .. (account.emoji or ""))
		look(table.concat(account.handles or {}, " "))
		if account.paired and #(account.handles or {}) ~= #account.lines then
			table.insert(bad, "paired account with " .. #account.lines .. " lines but " .. #(account.handles or {}) .. " handles")
		end
		look(table.concat(account.lines, " "))
		look(table.concat(account.brags or {}, " "))
		look(table.concat(account.flung or {}, " "))
		memes(account.memes)
		expects(account.expect)
	end
	for _, stage in PhoneCatalog.Stages do
		for _, sticker in stage.stickers do
			look(sticker.text)
		end
		for _, word in stage.sound or {} do
			picture(word)
		end
	end
	for _, filter in PhoneCatalog.Filters do
		picture(filter.label)
	end
	for _, set in PhoneCatalog.Sets do
		look(set.label)
	end
	for _, list in { PhoneCatalog.SignTexts, PhoneCatalog.Tickers, PhoneCatalog.PolaroidLines, PhoneCatalog.HonkerDevices } do
		for _, text in list do
			picture(text)
		end
	end
	for _, text in PhoneCatalog.LocationNames do
		picture(text)
	end
	for _, personality in DriverPersonalities.List do
		look(personality.emoji)
	end
	return bad
end

return PhoneCatalog
