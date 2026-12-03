--!strict
--[[
	PhoneCatalog: the in-car phone's content. The apps on the home screen, the Feed's reactions, every
	caption the game writes, the NPC accounts and how each kind of post is staged. Numbers live in
	Config.Phone; code lives in PhoneService (server) and PhoneController + Controllers/Phone (client).

	The Feed's rule: posts write themselves. Something happens to you (brake-checked, splashed,
	sabotaged, Rage Mode, a UFO beside the jam) and the server offers you a ready-made post. Captions
	are ALWAYS written by the game from the templates below, never typed by a player, so every player
	can see them and the Feed needs no chat permission (docs/PHONE_AND_FIRST_PERSON.md, "The Feed").

	A post travels as data, not text: { kind, actors, roles, cap, tags, x } (see PhoneService). Both
	sides build the same caption from it with `render`, so when someone untags themselves the server
	only swaps their actor for "someone" and every phone redraws the caption.

	Placeholders in captions and stickers:
	  {me}        the post's author (a player, or an NPC account)
	  {them}      the other player in the moment (the attacker, the thrower, the victim...)
	  {npc}       the NPC driver in the moment ("Brake Checker"), {npcEmoji} its emoji
	  {item}      the sabotage item's name, {itemEmoji} its emoji (SabotageCatalog)
	  {event}     the roadside event ("a UFO"), {eventEmoji} its emoji

	Writing captions: many variations per moment, so the jokes don't repeat; first person from the
	author; frenemy teasing, never mean, and never a ranking of a named player (the brief's safety
	rule). Emoji only up to Emoji 12.0 (2019): newer ones draw as nothing in Roblox. `check()` runs
	on the server at startup and warns about any that slip in; tools/luau-check flags them too.
]]

local DriverPersonalities = require(script.Parent:WaitForChild("DriverPersonalities"))
local SabotageCatalog = require(script.Parent:WaitForChild("SabotageCatalog"))

local rgb = Color3.fromRGB

export type App = { id: string, name: string, emoji: string, color: Color3, ready: boolean, blurb: string }
export type Reaction = { id: string, emoji: string }
export type StageCar = {
	role: string, -- which actor: "me", "them", "npc", or "v1".."v3" (Rage Mode's flying NPCs)
	x: number, y: number, z: number, -- studs; the stage's cars face -Z
	yaw: number?, pitch: number?, roll: number?, -- degrees
	brake: boolean?, -- brake lights blazing
	glow: Color3?, -- an underglow (Rage Mode red)
}
export type Sticker = { text: string, over: string?, at: Vector3?, up: number?, size: number?, rot: number? }
export type Stage = {
	cars: { StageCar },
	filler: { Vector3 }, -- cheap background cars (x, 0, z)
	stickers: { Sticker },
	from: Vector3?, -- camera position, else DEFAULT_FROM
	to: Vector3?, -- camera target, else DEFAULT_TO
}
export type Moment = {
	id: string,
	emoji: string,
	label: string, -- the draft's headline ("Brake checked!")
	stage: string,
	captions: { string },
	variants: { [string]: { string } }?, -- extra captions keyed by NPC personality or roadside event
	accountLines: string?, -- also use this list from the NPC account's entry in Accounts
	tags: { string },
}
export type Account = {
	handle: string,
	lines: { string }, -- posted on a timer, in character
	brags: { string }?, -- after it brake checks a player
	flung: { string }?, -- after a player's Rage Mode launched it
}

local PhoneCatalog = {}

--------------------------------------------------------------------------------------------------
-- Apps (home screen order). Only the Feed is built (step 1 of the brief); the rest say "coming soon".
--------------------------------------------------------------------------------------------------

PhoneCatalog.Apps = {
	{ id = "Feed", name = "HonkGram", emoji = "📰", color = rgb(255, 92, 120), ready = true, blurb = "What the jam is posting" },
	{ id = "Camera", name = "Camera", emoji = "📷", color = rgb(58, 70, 92), ready = false, blurb = "Snap the jam, flip to selfie" },
	{ id = "Map", name = "Map", emoji = "🗺️", color = rgb(56, 170, 110), ready = false, blurb = "Where you are, who's near, open exits" },
	{ id = "Radio", name = "Radio", emoji = "📻", color = rgb(142, 86, 255), ready = false, blurb = "Something to crawl along to" },
	{ id = "Garage", name = "Garage", emoji = "🏆", color = rgb(255, 176, 46), ready = false, blurb = "Your collection at a glance" },
	{ id = "Rate", name = "Rate", emoji = "⭐", color = rgb(255, 122, 30), ready = false, blurb = "Rate the driver you sat next to" },
	{ id = "Ride", name = "Ride", emoji = "🚗", color = rgb(46, 112, 255), ready = false, blurb = "Invite a friend into your car" },
	{ id = "Texts", name = "Texts", emoji = "💬", color = rgb(64, 200, 255), ready = false, blurb = "Message drivers you've met" },
	{ id = "Calls", name = "Calls", emoji = "📞", color = rgb(56, 224, 138), ready = false, blurb = "Call a friend across the map" },
} :: { App }

--------------------------------------------------------------------------------------------------
-- Reactions: taps only, so they work for every player (no typed comments).
--------------------------------------------------------------------------------------------------

PhoneCatalog.Reactions = {
	{ id = "love", emoji = "❤️" },
	{ id = "lol", emoji = "😂" },
	{ id = "rage", emoji = "💢" },
	{ id = "clown", emoji = "🤡" },
} :: { Reaction }

PhoneCatalog.ReactionById = {} :: { [string]: Reaction }
for _, reaction in PhoneCatalog.Reactions do
	PhoneCatalog.ReactionById[reaction.id] = reaction
end

-- Who an untagged (or unknown) actor turns into.
PhoneCatalog.Someone = "someone"

--------------------------------------------------------------------------------------------------
-- Roadside events (WorldCatalog.Events names) as the Feed talks about them.
--------------------------------------------------------------------------------------------------

PhoneCatalog.Events = {
	Breakdown = { label = "a breakdown", emoji = "🔧" },
	PoliceChase = { label = "a police chase", emoji = "🚓" },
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
		"{npcEmoji} {npc} brake checked me. In a JAM. Where nobody is moving.",
		"Me: going 4 mph. {npc}: and I took that personally. {npcEmoji}",
		"{npc} slammed the brakes so hard my airbag filed a complaint.",
		"Brake checked by {npc}. My coffee is now on the ceiling. ☕",
		"POV: you leave one car length and {npc} sees it as a challenge. {npcEmoji}",
		"{npc} braked for absolutely nothing. Honestly? Respect the commitment.",
		"Tailgating? Me? I was two inches away like a normal person. {npcEmoji}",
		"Today's forecast: 100% chance of {npc} brake lights. 🛑",
		"Just got brake checked by {npc}. Adding them to my prayers. And my list. 📝",
		"{npc} hit the brakes like they saw a spider on the dashboard.",
		"My reflexes vs {npc}: 1-0 to me. My heart rate vs {npc}: 0-1.",
		"Nobody: ... Absolutely nobody: ... {npc}: 🛑🛑🛑",
		"Brake lights so bright I can see them with my eyes closed. Thanks {npc}.",
		"{npc} said 'after you' and then did not let me go after them.",
		"Every day I wake up and choose peace. Every day {npc} chooses brakes.",
	},
	variants = {
		StudentDriver = {
			"The 🔰 STUDENT DRIVER panicked and stopped dead. Honestly, same.",
			"Got brake checked by a student driver. Their instructor looked at me like it was MY fault. 🔰",
			"Lesson 1: the brake. The student driver has mastered lesson 1. 🔰",
		},
		LostTourist = {
			"The Lost Tourist stopped to read a sign. On the highway. I was behind them. 🗺️",
			"Lost Tourist slammed on the brakes to ask me for directions. I don't know where we are either.",
			"Hazards on, brakes on, map upside down. The Lost Tourist is having a day. 🗺️",
		},
		BrakeChecker = {
			"The Brake Checker has one hobby and today I was it. 😈",
			"Brake Checker struck again. Their car doesn't even have a gas pedal, I'm convinced. 😈",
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
		"I asked nicely. Then I asked with RAGE MODE.",
		"Therapist: and how does the traffic make you feel? Me: 🤬🚗💨",
		"Not my proudest moment. Definitely my favorite though.",
		"Those cars were in my way. Were. 😤",
		"Deep breaths, they said. I took one. Then I hit RAGE.",
		"When the jam won't move, you move the jam. 💥",
		"Rage meter said 100. Who am I to argue?",
		"Somewhere a {npc} is explaining me to their insurance company.",
		"Sorry to everyone in the fast lane. No I'm not. 🤬",
		"Yoga teacher said let it all out. So I did. On the highway.",
		"I'm a very calm person. The meter is just broken. Probably.",
		"Day 1 of anger management: going great, cars are flying.",
		"Traffic tried me and traffic found out. 💥",
		"Five seconds of RAGE MODE is cheaper than therapy.",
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
		"{them} hit me with {item} {itemEmoji}. I have screenshots. I have a long memory. 📝",
		"Sending love and light to {them}, who just hit me with {item}. And revenge. Mostly revenge.",
		"Who did this? (It was {them}. {itemEmoji})",
		"{them} used {item} on me and I'm choosing to see it as flirting.",
		"Thank you {them} for the {item} {itemEmoji}. I will be returning the favour shortly. 😤",
		"Day 1 of my revenge arc. Target: {them}.",
		"{item} from {them}. Wow. I didn't get you anything. Yet.",
		"{them}: *uses {item}*. Me: *opens the shop*. 💢",
		"Not {them} hitting me with {item} while I'm just trying to get to work.",
		"Just found out {them} has {item} money. Noted. 📝",
		"{itemEmoji} {item}? From {them}? On a weekday?",
		"Plot twist: {them} is the villain in my story. And villains get revenge'd.",
		"{them} thought I wouldn't post this. {them} was wrong. {itemEmoji}",
	},
	tags = { "#RevengeArc", "#Frenemies", "#Sabotaged", "#ItsPersonalNow", "#WatchYourMirrors" },
}

-- You landed a sabotage on someone (SabotageService.Landed). Author: the attacker; {them} the victim.
Moments.sabotager = {
	id = "sabotager",
	emoji = "😈",
	label = "Direct hit!",
	stage = "sabotagedThem",
	captions = {
		"Gifted {them} a {item} {itemEmoji}. Thoughtful? Yes. Necessary? Also yes.",
		"{them} looked too comfortable. Fixed it. {itemEmoji}",
		"No thoughts, just {item}. Sorry {them} 🤷",
		"{them} if you're reading this: it was the {item}. And it was me. 😇",
		"Spent my hard-earned money on {them}. Worth every cent.",
		"{item} delivered to {them}. Rate your delivery experience ⭐⭐⭐⭐⭐",
		"I'm not saying {them} needed a {item}. I'm just not NOT saying it.",
		"Friendship is temporary. {item} is forever. Love you {them}. {itemEmoji}",
		"Me: I'm gonna be nice today. Also me: {item} on {them}.",
		"{them} and I are best friends. This is how we show it. {itemEmoji}",
		"Breaking news: local driver receives {item}. Sender: me. 📰",
		"It's not sabotage if you say sorry. Sorry {them}! {itemEmoji}",
	},
	tags = { "#Frenemies", "#SabotageSzn", "#NothingPersonal", "#ItWasMe", "#SorryNotSorry" },
}

-- A water balloon hit you through your open window (JamService.Splashed). Author: the target.
Moments.splashed = {
	id = "splashed",
	emoji = "💦",
	label = "SPLASHED!",
	stage = "splashMe",
	captions = {
		"{them} water-ballooned me through my window. I was having a good day. 💦",
		"Note to self: roll the window UP when {them} is around. 💦",
		"Free car wash from {them}. Inside the car. 💦",
		"Me: window down, vibing. {them}: 💦",
		"{them} has declared war. I have a donut and a grudge. 🍩",
		"Soaked by {them}. My seats will never be the same.",
		"Hydration is important, but {them} took it too far. 💦",
		"Can't believe {them} wasted a perfectly good balloon on my face.",
		"My hair took 40 minutes this morning. {them} took 4 seconds. 💦",
		"The forecast said dry. The forecast didn't know about {them}.",
		"I'm not crying, {them} just water-ballooned me. 💦",
		"{them} owes me a towel and an apology. In that order.",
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
		"Direct hit on {them}. Three points. 🏀",
		"{them} left the window down. That's on them. 💦",
		"Just helped {them} cool off. You're welcome. 💦",
		"Water balloon to {them}: delivered. Arm: still got it. 💪",
		"{them} said it was hot today. I listen to my friends.",
		"Rate my aim. {them} rated it 💦/10.",
		"Hit {them} from a moving car. Okay, a car going 2 mph. Still counts. 🎯",
		"{them} rolled the window down. I took that as an invitation.",
		"Little gift for {them}: one balloon, extra wet. 💦",
		"Splash first, apologize never. Hi {them}! 👋",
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
		"Traffic so slow I had time to watch {event} from start to finish. {eventEmoji}",
		"Just saw {event} on the shoulder. Still a better commute than yesterday. {eventEmoji}",
		"Me, stuck in traffic, staring at {event} like it's a movie. 🍿",
		"{event}?? On MY commute?? {eventEmoji}",
		"Nobody is going to believe me about {event}. That's why I'm posting it. 📸",
		"The jam: 0 mph. {event}: the most exciting thing all week. {eventEmoji}",
	},
	variants = {
		Breakdown = {
			"Somebody's day is going worse than mine. Stay strong, tow truck friend. 🔧",
			"A breakdown on the shoulder. At least THEY have an excuse for not moving.",
		},
		PoliceChase = {
			"A police chase is going faster than the entire highway. Must be nice to MOVE. 🚓",
			"Watched a police chase go by. They were the only ones doing the speed limit. 🚨",
		},
		Cow = {
			"There is a cow on the highway and it is moving faster than me. 🐄",
			"The cow got the shoulder. I got the jam. Who's the real animal here? 🐄",
			"A cow just walked past my car. It didn't even honk. More manners than most drivers. 🐄",
		},
		Parade = {
			"A parade on the shoulder. Finally, somebody's celebrating this traffic. 🎉",
			"The parade is moving faster than the jam. I'm thinking of joining it. 🎉",
		},
		UFO = {
			"UFO over the highway. I'd let them abduct me if it gets me out of this lane. 🛸",
			"Even the aliens are stuck in this jam. 👽",
			"The UFO hovered over us for a minute and then flew away. Even they didn't want to deal with this traffic. 🛸",
		},
		Balloons = {
			"Hot-air balloons at sunrise. Beautiful. Still haven't moved a single inch. 🎈",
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

-- An NPC bragging about the player it just brake checked. {them} is that player.
Moments.npcBrag = {
	id = "npcBrag",
	emoji = "😈",
	label = "",
	stage = "npcBrag",
	captions = {
		"Just brake checked {them}. You should've seen their face. {npcEmoji}",
		"{them} was tailgating me. Was. 😎",
		"Shoutout to {them} for helping me test my brake lights. They work! 🛑",
	},
	accountLines = "brags",
	tags = { "#BrakeCheckSzn", "#StillGotIt", "#BackOff" },
}

-- An NPC complaining about the player whose Rage Mode launched it. {them} is that player.
Moments.npcFlung = {
	id = "npcFlung",
	emoji = "😵",
	label = "",
	stage = "npcFlung",
	captions = {
		"I was just sitting there and {them} launched me into next week. 😵",
		"One minute I'm in traffic, the next I'm in the sky. Thanks {them}.",
		"{them} in Rage Mode is a natural disaster. 🌪️",
		"Can someone tell {them} that honking is free and flinging me is NOT. 😵",
		"I have seen the clouds up close. {them} sent me there.",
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
			"{them} got a little too close. So I got a little too stoppy. 😈",
			"New personal best: made {them} spill their drink. ☕",
			"{them} learned about brakes today. Class dismissed. 😎",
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
			"Signal? I barely know her.",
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
			"My front bumper and their back bumper are in a committed relationship.",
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
			"{them} was SO close behind me so I panicked and stopped. Sorry!! 🔰",
			"I did an emergency stop and {them} was there for it! My instructor gave me a thumbs up?? 🔰",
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
			"If you're driving beside me, smile! I'm watching. 👀",
			"Whole lane behind me crawling at my speed. Teamwork.",
			"Saw a cow. Stopped for ten minutes. No regrets. 🐄",
		},
		flung = { "I was staring at {them} when they went into Rage Mode. Best view I've ever had. 👀" },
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
			"Stopped to read a sign. {them} did not enjoy it. 🗺️",
			"Hit the brakes to check the map. {them} checked their brakes too! We're like twins. 🗺️",
		},
		flung = { "{them} sent me flying and now I REALLY don't know where I am. 🗺️" },
	},
} :: { [string]: Account }

--------------------------------------------------------------------------------------------------
-- Stages: how each kind of post is staged in its ViewportFrame (Controllers/Phone/Stage).
-- Cars face -Z; +X is right. Lanes are 12 studs apart on the stage.
--------------------------------------------------------------------------------------------------

PhoneCatalog.DEFAULT_FROM = Vector3.new(15, 9, 19)
PhoneCatalog.DEFAULT_TO = Vector3.new(0, 1.5, -5)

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
	},
	npcSolo = {
		cars = {
			{ role = "me", x = 0, y = 0, z = -4 },
		},
		filler = { Vector3.new(0, 0, 8), Vector3.new(-12, 0, 2), Vector3.new(12, 0, 4), Vector3.new(-12, 0, 14), Vector3.new(12, 0, -12) },
		stickers = {
			{ text = "{npcEmoji}", over = "me", up = 5, size = 32, rot = -8 },
		},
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
	},
} :: { [string]: Stage }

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

-- The display name of a post's actor: a player's DisplayName, an NPC's character name, or
-- "someone" once they've untagged themselves.
function PhoneCatalog.actorName(actor: any): string
	if type(actor) ~= "table" then
		return PhoneCatalog.Someone
	end
	if actor.k == "p" and type(actor.n) == "string" then
		return actor.n
	elseif actor.k == "n" then
		local personality = DriverPersonalities.ById[actor.p]
		return if personality then personality.displayName else PhoneCatalog.Someone
	end
	return PhoneCatalog.Someone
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
	local personality = npcActor and npcActor.k == "n" and DriverPersonalities.ById[npcActor.p]
	if personality then
		fields.npc = personality.displayName
		fields.npcEmoji = personality.emoji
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
-- Emoji age check (the same ranges tools/luau-check uses)
--------------------------------------------------------------------------------------------------

-- Emoji 13.0+ code points: most of U+1FA70-1FAFF, apart from these Emoji 12.0 ranges...
local EMOJI_12_IN_EXTENDED_A = { { 0x1FA70, 0x1FA73 }, { 0x1FA78, 0x1FA7A }, { 0x1FA80, 0x1FA82 }, { 0x1FA90, 0x1FA95 } }
-- ...and these, elsewhere.
local NEW_EMOJI_ELSEWHERE = {
	[0x1F6D6] = true, [0x1F6D7] = true, [0x1F6DC] = true, [0x1F6DD] = true, [0x1F6DE] = true, [0x1F6DF] = true,
	[0x1F6FB] = true, [0x1F6FC] = true, [0x1F7F0] = true, [0x1F90C] = true, [0x1F972] = true, [0x1F977] = true,
	[0x1F978] = true, [0x1F979] = true, [0x1F9A3] = true, [0x1F9A4] = true, [0x1F9AB] = true, [0x1F9AC] = true,
	[0x1F9AD] = true, [0x1F9CB] = true, [0x1F9CC] = true,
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

-- Every piece of text in this catalog that can reach a screen, checked for emoji Roblox can't draw.
-- Returns the offending strings (empty when everything is fine). PhoneService warns about them.
function PhoneCatalog.check(): { string }
	local bad = {}
	local function look(text: string)
		if PhoneCatalog.hasTooNewEmoji(text) then
			table.insert(bad, text)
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
	for _, moment in Moments do
		look(moment.emoji)
		look(moment.label)
		look(table.concat(moment.captions, " "))
		look(table.concat(moment.tags, " "))
		for _, list in moment.variants or {} do
			look(table.concat(list, " "))
		end
	end
	for _, account in PhoneCatalog.Accounts do
		look(table.concat(account.lines, " "))
		look(table.concat(account.brags or {}, " "))
		look(table.concat(account.flung or {}, " "))
	end
	for _, stage in PhoneCatalog.Stages do
		for _, sticker in stage.stickers do
			look(sticker.text)
		end
	end
	for _, personality in DriverPersonalities.List do
		look(personality.emoji)
	end
	return bad
end

return PhoneCatalog
