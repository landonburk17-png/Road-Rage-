# Rush Hour Rage: Game Design

> **Pitch:** The highway is a parking lot, and everyone in the server is stuck in it with you. Pull up beside strangers, talk, honk, trade snacks or drop a Grandma Convoy on them, and collect the cars you're stuck in.

*"Rush Hour Rage" is a working title. Search Roblox before you lock in a name.*

## Design pillars

Every feature has to serve at least one of these. If it serves none, cut it.

1. **Traffic is the villain.** NPC drivers are hand-made to be annoying: brake checkers, Sunday drivers, merge monsters. The road should produce rage on its own, even in an empty server.
2. **Every rival is a frenemy.** Sabotage, revenge, and reflecting attacks back keep players tangled up with each other. Nobody is safe and everybody has counterplay.
3. **Rage is a resource.** Frustration fills a meter, and a full meter is power (Rage Mode). Players should feel their anger pay off.
4. **Clip-able in 10 seconds.** Every system should produce a short moment with a setup, an escalation, and a payoff that someone wants to record. See `VIRAL_PLAYBOOK.md`.
5. **Fun without voice.** Voice multiplies the fun but isn't required. Most Roblox players can't use voice (it's age-checked and 13+), so every voice feature needs a non-voice version.

## Core loop

**The traffic jam is the game.** Traffic is bumper to bumper. You crawl up beside other players, close enough to talk (proximity voice, or quick chat and honks without voice). If you like them, you ride the jam together. If you don't, you **DRIVE AWAY**.

| Timescale | Loop |
|---|---|
| **10 seconds** | Pull up next to someone → yell / honk / "🙄 Nice blinker" → hang out, or hit DRIVE AWAY and squeeze out as the jam parts |
| **30 seconds** | Boxed in by the traffic wall → honk / yell → the car in front reacts (gets spiteful, brake-checks you) → flip 🔍 or spend your Drive Away → the wall parts and you're out (or your match rolls up beside you) |
| **A few minutes** | Hang out in a pocket with other players → jam pay ticks up every minute (more next to someone) → sabotage, get revenge, Rage Mode out |
| **Session (20-40 min)** | Meet a few chat partners → spend cash on sabotages/boosts → earn crates and cars from playtime → "one more car" |
| **Week** | Daily rewards → weekly update / event (Mega Rush Hour, new map, new NPC) → leaderboards reset |

## Systems

### The jam (`JamService` + `JamController` + TrafficService jam mode)
The social core. All numbers are in `Config.Jam` (`Enabled = false` brings back the free-flowing highway).

| Piece | How it works | Pillar | The 10-second clip |
|---|---|---|---|
| **Bumper-to-bumper traffic** | NPC spacing drops to about one car length, and every NPC's speed is capped by a stop-and-go wave that rolls backwards up the road. Each lane is out of phase, so the other lane always looks faster. On the main road the traffic wall (below) holds the cars right beside you to your speed, so the faster lane is always the one you can't get to. | 1 | The lane two over is flying and you're boxed in by a minivan that matches your every nudge. |
| **Neighbours** | Anyone within `ChatRadius` studs is "next to" you. A card shows who, which side, how long, and 🎙 if they have voice. Rows stay put when someone leaves, and a row that just changed hands ignores taps for half a second, so a tap doesn't land on the wrong player. "Alex pulled up on your left!" | 2 | A stranger rolls up on your left, both windows go down, and the honk war starts. |
| **Quick chat** | 10 preset lines (`shared/QuickChat`) pop as a bubble over your car for players nearby. Follows Roblox's [preset-system guidelines](https://create.roblox.com/docs/chat/preset-system-guidelines): every line goes through `TextService:FilterStringAsync` (once per sender, nothing is shown if filtering fails), one line per 10 s (the 💬 button counts down; a line that can't go out, with no car or after a filter error, tells you why and costs at most 2 s), and lines are gameplay statements with no greetings, questions, farewells or end punctuation. It also follows Roblox chat permissions (`TextChatService:CanUserChatAsync` / `CanUsersChatAsync`): players who can't chat don't get the 💬 button, and pairs who can't chat don't see each other's lines. Quick-chat and window bubbles from players you blocked in the Roblox menu never show (they still appear on the neighbour card). Keys: G, then 1-9/0. | 5 | "🙄 Nice blinker" bubble over the car that just cut you off. |
| **DRIVE AWAY** | The NPCs ahead in your lane pull aside, hazards on, and wait until you're past. Free every 35 s, or pay 20 rage (nothing is charged if the lane ahead is already clear, and cars already pulled aside for someone else then wait for you too). Paid sabotage convoys don't move. The player you left sees a neutral "found a gap and moved on", unless they tuned you out. Nobody earns anything for making someone leave. | 2, 3, 4 | The jam parts like a curtain and you squeeze out while your ex-neighbour sits there. |
| **Tune out** | A personal mute per neighbour. Voice is blocked both ways (`AudioDeviceInput` access lists), so they can't keep listening to you either. Their bubbles and honk rage stop reaching you, you earn no jam-buddy cash beside them, neither of you can throw at the other (except that if you splashed them first, their free revenge balloon still lands), and you're never auto-joined beside each other. They're never told: to them your window just looks up (with the same bubble a real roll-up shows), and their snacks and balloons at you play out like a closed window, on their screen only. A mute is never announced, but it can't be perfectly hidden: your voice cuts out for them instead of sounding muffled like a real roll-up, and in a near-empty server they stop landing beside you. Roblox's mute/block still work. | 5 + safety | n/a: this is the "I don't like you" button that isn't drama. |
| **Jam buddies** | +💢5 every 15 s side by side with the same player, only if you crept forward since the last payout (capped at 20/min, no AFK farming). | 2 | "We've been stuck together 4 minutes, we're best friends now." |
| **Neighbour honks** | Honking with someone next to you adds a little rage to them. | 2, 3 | Honk wars between two cars that can't go anywhere. |
| **Join the jam** | Cars are dropped into the jam on spawn, right beside another player when there is one, with traffic packed in around them. Fall or drive off the jam road and you're put back after 8 s. Driving off into RageCity to free-roam is left alone, and so is a garage swap there. A JOIN THE JAM button covers the rest. | 2 | Respawn and land next to the player who just exploded you. |
| **Window up / down** (`Config.Window`) | V or the WINDOW button. Up muffles your voice for everyone else (a low-pass `AudioFilter` on your mic), blocks snacks, and makes water balloons bounce off. Down is the default. A "🪟⬆ Window up" bubble tells the people around you. | 2, 5 | Roll the window down, really let them have it, roll it back up. |
| **🍩 Pass a snack** | Window to window (they must be right beside you, left or right, within `PassRadius`). Their window must be down when it lands. Takes up to 15 rage off them (never a full meter or Rage Mode), once per pair per 45 s. Y or the 🍩 button on the neighbour card. | 2, 3 | A donut arcs out your window into the car of the guy who was just screaming. |
| **💦 Water balloon** | Same reach. Costs 15 rage, splashes their windshield for 2.5 s and adds a little rage. Hit or bounce is decided **when it lands**: a window rolled up mid-air wins. The victim gets one free balloon back at the thrower for 20 s, which can't be dodged (the thrower's window, protection, the per-minute cap and tune-out don't stop it; a revenge hit earns no revenge back). Anti-grief: 8 s cooldown per thrower, 12 s immunity and 3 splashes per minute per target, new-player protection, 10 s after joining the jam. You can't throw at someone you tuned out (to use your revenge, tune them back in first), and a balloon at someone who tuned you out bounces off what looks like their closed window. Balloons never touch the sabotage counters or Insurance. T or the 💦 button. | 2, 3, 4 | They see it coming, roll the window up just in time, and it bounces back onto the road. |
| **🚨 Fender bender** (`Config.Standstill`) | Every 2.5-4.5 min the whole jam brakes to a stop (over 2 s) for up to 25 s, hazards on everywhere. After 6 s, a **HONK CHORUS** (honks from min(3, players on the road) different players within 3 s) clears it early and pays each honker +💢15. Then traffic surges for 8 s and eases back into stop-and-go. | 1, 2, 4, 5 | The whole highway frozen, then everyone honks at once and the jam breaks loose. |
| **🔍 Looking to chat** (`MatchService`, `Config.Match`) | Chat rooms in traffic. Flip the 🔍 pill (M) and the server pairs you with another driver who's also looking, then the traffic brings you together. Within 220 studs along the road: the NPCs between you pull aside, the cars ahead of the driver in front are held to a crawl, and the one behind drives up. Further away, on another road, or after 25 s: the jam shuffles one of you in beside the other. Your match's car gets a 💬 marker. Side by side, both lanes ahead of you roll at the slower lane's speed so you stay level. **DRIVE AWAY becomes ⏭ SKIP**: side by side it's free (the shove only when the normal charge is ready). Before you've met it still skips, but the lane only parts if your normal charge is ready, so a match is never a way around Drive Away's cost. Both go back in the queue and aren't paired again for 4 min. Toggling off leaves, and drifting out of range for 8 s just ends it: nobody is chased. A respawn mid-chat brings you back together, unless one of you was already driving off. Only players who asked are paired, never across a tune-out, never two players Roblox says can't chat (unless both have voice). A client that has the other blocked passes on the match, and a pass or a tune-out looks like an ordinary skip to the other side (SKIP works the same during that pause, and a tune-out undone within it changes nothing). Nobody is shuffled past a paid roadblock, train or convoy, or onto another road away from one. Nothing needs voice: text-only players match the same way and use quick chat. All distances are lane distance, so it follows any road shape. | 1, 2, 4, 5 | "MATCH FOUND", the jam parts down your lane, and a car with 💬 over it is waiting at the end of it. |
| **🚧 Traffic wall** (TrafficService "Traffic wall", `Config.Wall`) | On the main road the jam boxes every player in: the car in front rolls with the jam (its stalls, brake checks and spite included) and only ever lets you go as fast as the jam goes, one car sits right behind, and a solid bumper-to-bumper column holds each lane beside you at your speed. The cars in front and behind shift sideways to stay in your way (out onto the shoulder after you in an edge lane), so you can't sneak past or split lanes. Out on the hard shoulder you still count as in the edge lane, boxed, parked or waiting out an opening, so it's no way round. You can't weave or overtake on your own. The wall only opens when it's earned: while a 🔍 match is really being brought together (it shuts again if the pair stops getting closer), for 💨 DRIVE AWAY / ⏭ skip, 🤬 Rage Mode (which also flings the wall away), a 🚨 Siren or a 🔥 Nitro. A lane closed ahead (single-lane roadwork, a convoy) opens it so you can merge round. Two or more players side by side share a **pocket**: the lanes open up a bit around them (3 lanes wide where the road allows, about 64 studs long), walled in the same way, so they can show off their cars, pass snacks, throw balloons and sabotage each other. A pocket forms around players up to 45 studs apart end to end (anyone further along gets their own box right beside it), and someone dropped in beside a member joins it. Muting or blocking someone in your pocket makes your Drive Away free right away (once per person every 4 minutes), and the two of you never share a pocket while the mute or block lasts. Someone else's Drive Away, match corridor or Siren never takes the cars right in front of or behind you: a parted lane always stops short of them, and the columns beside you just lean in toward you to let them by, so you stay boxed in (the rest of their opening leans the same way, so they get one straight way past on the far side). Cars making way never pull into the side you're driving along (out on the shoulder, say), and one with nowhere to go ends the opening. With another player right in front, Drive Away says so and costs nothing. Someone parked or AFK for 6 s keeps only their own lane walled, never shares a pocket with active players, and nobody is auto-joined beside them, so nobody else gets stuck in their box. Ramps and downtown streets aren't boxed. Wall cars are borrowed from the traffic around you (never a paid convoy), and a missing one is spawned out of sight and drives up, without eating into the room kept for paid convoys. | 1, 2, 3, 4 | You're boxed in on all four sides, the car beside you matches every nudge... then "MATCH FOUND", the wall parts, your match rolls up, and the cars around you both back off into a little arena. |
| **Courtesy** (`Config.Jam.Yield*`) | The traffic makes space for you. Drift toward the next lane and the NPC beside you there slides over while it and the car behind hold back, for up to 5 s per drift. The jam never fully stops rolling (`CrawlMin` 5) outside a fender bender. Paid sabotage convoys get no courtesy. With the traffic wall on, courtesy only helps where you aren't boxed in: off the main road, or while your wall is open. | 1, 2 | You nose toward a gap that isn't there, and a minivan grudgingly scoots over. |

**Rage hooks:** crawling fills rage at half the usual rate in the jam (everyone crawls), being honked at or splashed adds a little, DRIVE AWAY can spend it, and **Rage Mode** parts the lane ahead as well as launching cars: the ultimate bust-out.

### Jam pay (`JamPayService`, `Config.JamPay`)
The commute race (START COMMUTE, clocking in, the late-for-work timer, standings) was removed on 2026-12-03: the game is a social jam plus car collecting, not a race. Its cash payout was replaced by playtime pay.
- Every minute in a car you get 20 💢, plus 10 if you spent that minute next to another player (`Config.Jam.ChatRadius`). Pillar 2: staying near people pays.
- Only if you actually played in the last 2.5 minutes: drove, honked, yelled, used Rage Mode or a jam action. Auto Drive moving your car doesn't count, so AFK farming still pays nothing.
- One toast on the first payout, then one every 5 minutes, so it doesn't spam.
- "Leader / Ahead / Behind" sabotage targeting now means the player furthest along the jam, and the nearest player in front of or behind you, by lane distance.

### The cast: NPC drivers (`DriverPersonalities` + `TrafficService`)
Traffic runs on the Intelligent Driver Model, so jams, phantom slowdowns and brake-check shockwaves happen naturally. Each personality tunes speed, following distance and braking, and adds one or two quirks:

| Driver | Quirk | How they react to a honk |
|---|---|---|
| 🚗 Commuter | Normal-ish. The background crowd. | Moves over |
| 👵 Sunday Driver | 40-55% speed, camps in the fast lane, blinker on forever | Slows down out of spite |
| 😈 Brake Checker | Slams the brakes when you tailgate | Brake-checks you |
| 📱 Texting Driver | Drifts across the lane, randomly crawls | Ignores you |
| 🦈 Merge Monster | Cuts in front of real players, then taps the brakes | Slows down out of spite |
| 🙅 Won't Let You Merge | Speeds up when you try to get in front | Slows down out of spite |
| 🚛 Semi Truck | Long, slow, blocks everything | Ignores you |
| 🔰 Student Driver | Stalls randomly, panics | Panic-brakes |
| 🚌 City Bus | Hugs the right lane, stops at "bus stops" | Ignores you |
| 👀 Rubbernecker | Slows to your speed while you're alongside it, staring, so the lane behind it moves at your pace | Slows down out of spite (when it's ahead of you in your lane) |
| 🗺️ Lost Tourist | Stops dead with hazards on ("is THIS our exit?"), swerves into any gap | Panic-brakes |

Every non-Commuter gets a floating name tag so players instantly read *"oh no, a SUNDAY DRIVER."* That readability is half the comedy.

**Driver backlog** (add with `/add-npc-driver`): Road Hog SUV (straddles two lanes), Funeral Procession (a slow convoy you legally can't break), Motorcycle Lane-Splitter, Ice Cream Truck (stops, kids run out), Learner with Instructor (two emotes), Getaway Car (cops chase it through traffic), Influencer filming a TikTok (stops for the shot).

### Road events
Built: **Fender bender** (jam-wide standstill, cleared by a honk chorus, see "The jam"), **Surprise Roadwork** (lane closure, fenced with cones down both edges so nobody slips in from the side, and in an edge lane the shoulder beside it is closed too; refunded if another player is already in that stretch or riding the line right beside it), **Freight Train** (everyone waits), **Rush Hour** (traffic density x1.8), NPC **crashes** (ram an NPC hard enough and it stops with hazards on, so traffic piles up behind it. Ramming makes traffic worse, on purpose).

Backlog: drawbridge goes up, ducks crossing, parade, police checkpoint, toll booth with one open lane, school zone, sinkhole, couch in the road, wipers and slippery roads in the rain (the rain and fog themselves are built, see "The living world").

### The living world (`WorldService`, `WorldBuilder`, `WorldController`, `AmbientController`, `Config.World`, `WorldCatalog`)
Players spend most of their time boxed in, so the view from the jam is the backdrop to every chat. Pillar 1 (traffic is the villain: the train and the billboards rub it in) and pillar 4 (sunset jams, night jams, storms and the Ferris wheel make better clips).
- **Day and night:** one shared clock runs MORNING RUSH, MIDDAY, EVENING RUSH and NIGHT JAM (about 20 minutes for a full day, `Config.World.DayCycle`), with a banner at each change. At night streetlights, house and office windows, signs and the Ferris wheel glow, the closest lamps and NPC headlights cast real light, and NPC taillights stay lit so the jam is a river of red lights. 10-second clip: the sun setting over a sea of brake lights.
- **Weather:** Clear, Cloudy, Rain, Storm (lightning) and Fog spells picked by the server, faded in on each device: clouds, haze, rain round the camera that stops under bridges and in the tunnel, wet shiny roads.
- **Graphics:** colour grading, bloom and sun rays graded by the time of day (`Config.World.Grades`), depth of field on computers, shadows and environment lighting, Terrain grass under the map and a Terrain water river instead of flat parts, exhaust puffs from nearby NPCs. Every piece has a Config switch; phones and low graphics get less.
- **Seven zones along the road** (`WorldCatalog.Zones`), each with a landmark: Maple Grove suburbs (water tower), Honkworks Industrial (factory with smoking stacks), Gridlock Stadium (big screen with live lines), Merge Mile shops (giant spinning donut), Riverside (turning Ferris wheel, boats), Slowpoke Farms (wind farm), Bottleneck Hills (pines, the ROAD RAGE CITY sign and a radio mast). Streetlights, billboards with rotating jokes, a commuter rail line, and 1,500 props fill the roadside and the land between the roads; hills and snowy mountains ring the map.
- **Ambient life** (each device, near you only): planes with contrails, a NEWS 7 helicopter circling your stretch of jam (spotlight at night), bird flocks, commuter trains that zoom past the jam, boats, people walking downtown.

### Rage (`RageService`)
- **Sources:** honking (+2), yelling into your mic (up to about +12/s), being sabotaged (+25), getting brake-checked (+12), crawling in traffic (+2/s). It decays slowly when you're moving.
- **RAGE MODE** (when the meter is full, press R): 5 seconds of boost, a red glow everyone can see, NPC cars around you get **launched into the air**, and a server-wide "🤬 X is in RAGE MODE!" message. It's the release valve and the clip.

### Sabotage (`SabotageService` + `SabotageCatalog`)
16 items across Sabotage / Boost / Defense / Chaos. See `MONETIZATION.md` for the full table and rules. The design rules:
- **Visible attribution.** Every hit is announced with names, because drama needs a villain.
- **Counterplay always exists.** Insurance blocks *and reflects*, every victim gets a free revenge, and targets get immunity windows.
- **The leader is the natural target** (default target = Leader: whoever is furthest along the jam), so nobody gets comfortable at the front.
- **Everything is earnable with cash.** Robux is a shortcut, not a wall.

### Honk (`RageService.onHonk`)
Honking is the main way non-voice players express rage. It floats a "📯 HONK!" bubble over your car and NPCs react based on their personality. Honking has consequences: a Sunday Driver honked at gets *slower*.

### Voice
Proximity voice in cars plus "yell to rage." See `VOICE_CHAT.md`.

## First-time user experience (the first 60 seconds)

The algorithm and your retention both live or die here.

1. **0-10 s:** Spawn *in a car*, dropped into the jam beside another player. No menus.
2. **10-30 s:** First NPC is a Sunday Driver in your lane. Tooltip: "Honk at them! 📯" (they slow down, the player laughs).
3. **30-60 s:** "You have a free 🟤 Mud Splat. Throw it at the leader!" (new players start with tokens).
4. **First minute:** The first jam pay toast explains you earn every minute you play, more next to someone.
5. **Right after:** "You got sabotaged by X! FREE REVENGE →" (the revenge loop keeps them tangled up with that player).

*TODO: the scripted tooltips aren't built yet. The tokens and revenge are.*

## Progression (backlog)

- **Job titles as prestige:** Intern → Assistant → Manager → VP → CEO → "Owns The Highway." Each promotion raises the jam pay multiplier and unlocks a new map.
- **Cosmetics:** cars, paint, horns (cosmetic only), bumper stickers ("How's my driving? Call 1-800-EAT-DUST"), custom license plates (**must** go through `TextService` filtering), underglow, a Rage Mode color.
- **Garage:** a lobby showroom so other players can see your car before the run (social flex).

## Maps (backlog)

1. **The jam with downtown** (the demo map, done, `RoadLayout.Maps.City`): about 6,350 studs of 4-lane gridlock that wraps around a small downtown on all four sides, climbs back over its own start, crosses a cable bridge over a river and ends through a lit tunnel. Downtown is a 2x2-block grid inside the loop (sidewalks, towers, rooftop billboards, traffic lights) with its own lighter NPC traffic that turns at corners and merges back onto the highway from two on-ramps. It's deliberately small and close: the jam always looks onto it, so it never spreads players out (pillar 2). Its two exits are closed by boom gates; `CityService.openExit` lifts one for a match route (the traffic sends one of a matched pair through downtown to pop out beside the other: the 10-second clip is the gate swinging up just for you). `Config.Demo.Layout = "Winding"` brings back the single winding road (S-bends, a loop that crosses over itself), `"Straight"` the old straight Interstate.
2. **Downtown Grid** (bigger): pedestrians, double-parked delivery vans, more blocks.
3. **The Bridge:** drawbridge events, one-lane merges, a toll plaza.
4. **School Zone:** speed traps, crossing guards, buses that stop *everywhere*.
5. **Snow Day:** slippery physics, snowplows, jackknifed trucks.

Each map is a new `Workspace.RoadRage.Roads.<Road>` with lanes. The traffic system needs no code changes for a new map.

## Status

| Area | Status |
|---|---|
| Traffic sim, 11 NPC personalities, crashes, brake checks, cut-offs | ✅ Built |
| Commute race (timer, standings, best-commute leaderboard) | ❌ Removed 2026-12-03 (Landon: the game is a social jam, not a race). Replaced by jam pay (`JamPayService`, `Config.JamPay`): 20 💢 a minute you actually play, +10 next to another player. ⚠️ Not play-tested yet |
| Sabotage shop (16 items), tokens, cash, Robux flow, Insurance, revenge, anti-grief caps | ✅ Built |
| Rage meter, honk, Rage Mode (car launching) | ✅ Built. Since the 2026-12-01 driving fixes, Rage Mode really boosts the host's cars (55 → about 91 studs/s for 5 s, play-tested); before that it cut their engine |
| Driving physics for the host's cars (2026-12-01 hot fixes, `Services/CarRig` + `Config.CarRig`): 5 ground rays that count NPC roofs, rounded nose and tail colliders, no levelling on the ground, drive along the slope, grip done in code (real top speed), boosts and spins as rig inputs, auto-unstick back onto the lane | ⚠️ Built and play-tested in Studio alone (flat 54.8/55, 15° ramp and lip, 0.6 curb head-on and from a standstill, side curb, NPC roof, unstick, Rage Mode, Auto Drive, wall bump). Not yet: a long jam session, 2+ players, network latency. Next: the full arcade controller (audit rework step 2) |
| The jam: bumper-to-bumper stop-and-go traffic, neighbours card, quick chat, DRIVE AWAY, tune out, jam buddies, auto-join beside another player | ⚠️ Built (2026-11-30), needs Studio test and tuning |
| Tune out (two-way voice block via `AudioDeviceInput` access lists) | ⚠️ Built, needs testing with two voice accounts in a live server |
| Quick chat brought in line with Roblox's preset rules (2026-11-30): `TextService` filtering, 10 s per line, reworded lines, chat-permission retry, Roblox blocks respected | ⚠️ Built, needs Studio test (check that Local Server test players still get the 💬 button) |
| Move quick chat to Roblox **Quick Words** (Roblox requires preset phrases to go through Quick Words by May 2027; set up in Creator Hub → Configure → Chat → Quick Words, no code API documented yet) | ❌ Needs a decision before May 2027 |
| Window up/down, 🍩 snacks, 💦 water balloons, 🚨 fender bender + honk chorus, Rubbernecker + Lost Tourist NPCs | ⚠️ Built (2026-11-30), needs Studio test. Window voice muffling needs two voice accounts in a live server |
| 🔍 Looking to chat: matchmaking queue, lane parting / shuffle to bring a pair together, ⏭ skip, 💬 marker, lane sync; courtesy lane-yielding; jam always slow-rolls | ⚠️ Built (2026-11-30), not play-tested. Needs 2+ players in Studio (Test → Start, 2 players). Tune `Config.Match` and `Config.Jam.Yield*` |
| 🚧 Traffic wall: lone players boxed in on the main road (a front car that rolls with the jam, a rear car, side columns held to your speed, blockers that steer into your way and onto the shoulder), opens only for a match that's really coming together, Drive Away / skip, Rage Mode, Siren, Nitro or a closed lane ahead; the hard shoulder is no way round it; side-by-side players share a 3-lane pocket (never with someone either of them muted or blocked); idle players only hold their own lane; a mute or block in a pocket frees your Drive Away; other players' partings stop at the next player and never take the cars in front of or behind you; roadwork lanes are fenced. Replaces courtesy yielding for boxed players | ⚠️ Built (2026-11-30), not play-tested. Test alone (boxed, shoulder, AFK), with 2 players (match merge, pocket, mute) Tune `Config.Wall` |
| 🚗 Auto Drive (2026-11-30): toggle (bottom-centre pill, Q, R3) that crawls your car with the jam on its own (lane keeping, jam speed, gap to the car ahead); any drive input takes the wheel back; 10 min limit, and it never earns jam pay on its own, CHAOS Spin/Brake/EMP still land. `AutoDriveService` hands `CarRig` a target speed and yaw rate every physics step (`CarRig.setAutopilot`) | ⚠️ Built. Play-tested once in Studio on 2026-12-01 (held the lane within 1 stud at jam speed); bends and stop gap still need tuning in `Config.AutoDrive` |
| 🚗 Ride along (2026-12-03, `Config.Ride`, `RideService`, `RideController`): ride as a passenger in a friend's car. In through the party lobby's DRIVE TOGETHER ("Ride in the leader's car") or a driver's + PASSENGER invite (friends and party only). Seats by car (2 to 4, driver included). The passenger's own car is put away while they ride (host script `RideIn` attribute) and comes back beside the driver on HOP OUT, DROP OFF, a garage swap, or when the car is lost. Passengers can't drive, Drive Away, Auto Drive, get matched or be sabotage targets: the car is one car and its driver does that. They honk (one horn per car, counts once in the honk chorus), quick chat (bubble on the car), react with emoji over the car, talk by voice from inside the car, and fill the driver's rage meter (50%, max 20 per passenger per minute). Passengers earn a carpool drip (2 per 5 s, max 20 per minute, the same as JamPay's base, which passengers don't get) while the car moves in the jam with the driver at the wheel and the server saw them play lately; the driver gets +1 per active passenger. Anti-abuse: someone already in the jam can only hop into a car within 120 studs along the road with no paid obstacle between, not within 30 s of being sabotaged or while someone holds revenge on them, and must wait 20 s between rides. Host camera follows the car you ride in | ⚠️ Built, needs a 2-player Studio test (Test > Clients and Servers) |
| Chat rooms of 3-4 (today a match is a pair), auto-look on join | ❌ Backlog |
| Yell-to-rage (mic loudness) | ⚠️ Built, needs testing on a real voice account |
| HUD, shop UI, screen and camera effects, mobile buttons | ✅ Built |
| UI restyle (2026-12-03): one design system in `Controllers/UI.luau` (color tokens, Builder Sans + Luckiest Guy, glass panels, round action buttons with key chips, bars, chips, pop/pulse motion) used by the HUD, sabotage shop (two-column cards, segmented target/category pickers, dimmed backdrop), jam panels, auto drive and the host HUD; every layer sits on a `UI.canvas` that scales with the screen (`Config.UI`) | ✅ Built, checked in Studio (computer window + iPhone emulator) |
| Simple HUD layout (2026-12-03, "think Roblox Neighbors"): one layout table `UI.Hud` shared by every HUD script. Money pill (host cash + 💢 + 🛡️/🎟️) top left, the host dock as a menu bar on the left that slides away behind a ◀ / ▶ tab (two columns on phones, tucked away by default), no commute clock (the race was removed), the kill feed at the top centre, host notices shown as toasts, the rage meter folded into a RAGE button that fills up, CHAT / AWAY / HONK around RAGE, one neighbours panel (avatars, 💦 🍩 🔇, WINDOW, FIND SOMEONE) instead of the WINDOW button and the looking-to-chat pill, opened and closed by a 👥 button at the top right that shows the neighbour count or match status (open on computers, closed on phones), and the dashboard as a speed pill with AUTO beside it. Phones get big gas / brake / steering buttons from the host script instead of ContextActionService's small ones, and the add-on HONK blows the host horn | ⚠️ Layout checked in Studio (no overlaps, no errors); still needs a jam with a second player and a real phone (pedals) |
| Demo highway builder | ✅ Built |
| Living world (2026-12-03, `Config.World`): shared day/night clock with phase banners, weather (rain, storms, fog), night lights (streetlights, windows, NPC taillights and headlights), colour grading / bloom / sun rays by time of day, Terrain grass, hills, mountains and a Terrain river, seven themed zones with landmarks, streetlights, rotating billboards, a rail line, 1,500 scattered props, and ambient planes, news helicopter, birds, trains, boats and pedestrians | ⚠️ Built, needs a Studio check (look, part count, phone frame rate). Test: in Play, set `ClockOverride` (e.g. 21) or `WeatherOverride` ("Storm") on `ReplicatedStorage.RoadRageWorld` |
| Winding demo road (2026-11-30): curves, river bridge, self-crossing overpass/underpass, tunnel. `RoadNetwork` loads roads and gives every lane one shared distance axis, height-aware lane matching, neighbours ignore cars on another level | ⚠️ Built, needs Studio test (now `Config.Demo.Layout = "Winding"`) |
| Downtown inside the long road (2026-11-30, `Maps.City`, the default): the highway wraps around a 2x2-block downtown; 2 gated exits, 2 on-ramps, two-way streets with traffic lights (`CityService`), NPCs that go straight or turn at every crossing (no left turns across oncoming traffic), wait at the stop line, stop for amber only when they can, run off ramps and zipper-merge onto the highway in order. Downtown and the jam each have their own NPC budget (`Config.City.MaxCars`), so neither thins the other; the jam stays visible beside drivers on ramps and streets. Closed gates stop cars with an invisible block (the arm is only the picture), nose walls close the gaps where ramps leave the highway, and a server patrol puts anyone who reaches downtown without an open gate back in the jam (Airlift, match shuffles and Freight Trains stay out of downtown too). | ⚠️ Built, needs Studio test. Exits stay shut until the match-route side calls `CityService.openExit` (set `Config.City.ExitsGated = false` to drive downtown freely while testing) |
| Economy + menu merge prep: one wallet (HostBridge), RoadRageV1 migration, cash packs in our ProcessReceipt, CHAOS abilities ported (EMP, Launch, Explode, Nuke) | ⚠️ Built, host scripts wired (2026-12-03). Off until `Config.Economy.Unified = true` (see `docs/ECONOMY_MERGE_HOST_EDITS.md`); needs Studio test |
| Anti-exploit pass: remote arg checks, receipt lock, save sanitizing | ✅ Built (2026-11-30), needs Studio test |
| SabotageService repaired (2026-11-30): the PR #3 merge had dropped an `end` (the add-on server could not start at all) and left a second, broken `processReceipt`. Both fixed; one receipt handler with the in-flight lock and the cash-pack branch. A Robux sabotage that can't land for a player whose save didn't load now waits for Roblox to redeliver it instead of banking a token that would never be saved | ⚠️ Fixed, needs Studio test |
| Developer Products created and IDs filled in | ❌ You do this in Creator Hub |
| Horn/siren/train sound IDs | ❌ Fill in `Config.Sounds` |
| Player garage, six collection bodies, playtime unlocks and optional game passes | Built; needs Studio driving and live pass tests. See [garage settings](GARAGE.md). |
| Party lobby start menu (`Config.Lobby`, `LobbyService`, `LobbyController`): you join into a private garage bay with your car on show; party of up to 4 (invites in server, Roblox Party auto-group, 📨 game invites for friends), READY, emotes, voice only within your party; DRIVE TOGETHER sends the party into the jam (riders in the leader's car; own cars land wherever there's room, so you find each other: `OwnCarsTogether`); `setRideHandler` hook for riding in the leader's car | ✅ Built (2026-12-03), needs Studio test with 2+ players |
| FTUE tooltips, cosmetics, job titles, more maps | ❌ Backlog |
| Megaphone | ❌ Backlog (`VOICE_CHAT.md`) |
| CaptureService share prompts, invites, analytics funnel | ❌ Backlog (`VIRAL_PLAYBOOK.md`) |

None of this has run in Studio yet. Run `/playtest` before trusting it.
