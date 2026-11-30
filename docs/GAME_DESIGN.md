# Rush Hour Rage: Game Design

> **Pitch:** You're late for work. The highway is a parking lot. Everyone in the server is trying to clock in first, and every one of them can drop a Grandma Convoy in front of you.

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
| **10 seconds** | Pull up next to someone → "👋 Hey neighbor!" / yell / honk → hang out, or hit DRIVE AWAY and squeeze out as the jam parts |
| **30 seconds** | Get stuck → honk / yell → NPC reacts (yields, gets spiteful, brake-checks you) → the next lane starts moving → merge |
| **1 commute (~3 min)** | START COMMUTE → on-ramp → weave, sabotage, survive → clock in at EXIT 42 → cash + time + kill-feed glory |
| **Session (20-40 min)** | Commute again → spend cash on sabotages/boosts → get revenge → chase a PB → "one more run" |
| **Week** | Daily rewards → weekly update / event (Mega Rush Hour, new map, new NPC) → leaderboards reset |

## Systems

### The jam (`JamService` + `JamController` + TrafficService jam mode)
The social core. All numbers are in `Config.Jam` (`Enabled = false` brings back the free-flowing highway).

| Piece | How it works | Pillar | The 10-second clip |
|---|---|---|---|
| **Bumper-to-bumper traffic** | NPC spacing drops to about one car length, and every NPC's speed is capped by a stop-and-go wave that rolls backwards up the road. Each lane is out of phase, so the other lane always looks faster. | 1 | Your lane is dead stopped while the next lane creeps past you. Again. |
| **Neighbours** | Anyone within `ChatRadius` studs is "next to" you. A card shows who, which side, how long, and 🎙 if they have voice. "Alex pulled up on your left!" | 2 | A stranger rolls up, you both hit 👋, then argue about who's later for work. |
| **Quick chat** | 10 preset lines (`shared/QuickChat`) pop as a bubble over your car for players nearby. Preset text, so no filtering needed. Keys: G, then 1-9/0. | 5 | "🙄 Nice blinker" bubble over the car that just cut you off. |
| **DRIVE AWAY** | The NPCs ahead in your lane pull aside, hazards on, and wait until you're past. Free every 35 s, or pay 20 rage (nothing is charged if the lane ahead is already clear). Racers get the parted lane but not the shove, and paid sabotage convoys don't move. The player you left gets a "drove away from you. Rude." and a little rage. | 2, 3, 4 | The jam parts like a curtain and you squeeze out while your ex-neighbour sits there. |
| **Tune out** | A personal mute per neighbour: their voice stops reaching you (AudioDeviceInput access list), their bubbles hide, their honks stop filling your rage. Roblox's mute/block still work. | 5 + safety | n/a: this is the "I don't like you" button that isn't drama. |
| **Jam buddies** | +💢5 every 15 s side by side with the same player, only if you crept forward since the last payout (capped at 20/min, no AFK farming). | 2 | "We've been stuck together 4 minutes, we're best friends now." |
| **Neighbour honks** | Honking with someone next to you adds a little rage to them. | 2, 3 | Honk wars between two cars that can't go anywhere. |
| **Join the jam** | Cars are dropped into the jam on spawn, right beside another player when there is one, with traffic packed in around them. Fall or drive off the jam road (outside a commute) and you're put back after 8 s. Driving off into RageCity to free-roam is left alone, and so is a garage swap there. A JOIN THE JAM button covers the rest. | 2 | Respawn and land next to the player who just exploded you. |

**Rage hooks:** crawling fills rage at half the usual rate in the jam (everyone crawls), being ditched and being honked at add a little, DRIVE AWAY can spend it, and **Rage Mode** parts the lane ahead as well as launching cars: the ultimate bust-out.

### The commute (`CommuteService`)
- START COMMUTE drops your car behind the on-ramp line. The timer starts when you cross `StartLine` and stops at `FinishLine`.
- The in-game clock runs from 8:45 AM, and par time (3:00 real time) lands on 9:00 AM. Beat it and you're **ON TIME**. Miss it and the HUD screams **LATE FOR WORK!**
- Reward = base + an on-time bonus per second under par + a bonus per sabotage you landed.
- Live standings (P3/7) drive the "Leader / Ahead / Behind" sabotage targeting.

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

Every non-Commuter gets a floating name tag so players instantly read *"oh no, a SUNDAY DRIVER."* That readability is half the comedy.

**Driver backlog** (add with `/add-npc-driver`): Rubbernecker (slows near crashes), Lost Tourist (stops and reverses, hazards on), Road Hog SUV (straddles two lanes), Funeral Procession (a slow convoy you legally can't break), Motorcycle Lane-Splitter, Ice Cream Truck (stops, kids run out), Learner with Instructor (two emotes), Getaway Car (cops chase it through traffic), Influencer filming a TikTok (stops for the shot).

### Road events
Built: **Surprise Roadwork** (lane closure), **Freight Train** (everyone waits), **Rush Hour** (traffic density x1.8), NPC **crashes** (ram an NPC hard enough and it stops with hazards on, so traffic piles up behind it. Ramming makes traffic worse, on purpose).

Backlog: drawbridge goes up, ducks crossing, parade, police checkpoint, toll booth with one open lane, school zone, sinkhole, couch in the road, sudden fog, rain (wipers + slippery).

### Rage (`RageService`)
- **Sources:** honking (+2), yelling into your mic (up to about +12/s), being sabotaged (+25), getting brake-checked (+12), crawling in traffic (+2/s). It decays slowly when you're moving.
- **RAGE MODE** (when the meter is full, press R): 5 seconds of boost, a red glow everyone can see, NPC cars around you get **launched into the air**, and a server-wide "🤬 X is in RAGE MODE!" message. It's the release valve and the clip.

### Sabotage (`SabotageService` + `SabotageCatalog`)
16 items across Sabotage / Boost / Defense / Chaos. See `MONETIZATION.md` for the full table and rules. The design rules:
- **Visible attribution.** Every hit is announced with names, because drama needs a villain.
- **Counterplay always exists.** Insurance blocks *and reflects*, every victim gets a free revenge, and targets get immunity windows.
- **The leader is the natural target** (default target = Leader), which works like Mario Kart's blue shell: races stay close and comebacks happen.
- **Everything is earnable with cash.** Robux is a shortcut, not a wall.

### Honk (`RageService.onHonk`)
Honking is the main way non-voice players express rage. It floats a "📯 HONK!" bubble over your car and NPCs react based on their personality. Honking has consequences: a Sunday Driver honked at gets *slower*.

### Voice
Proximity voice in cars plus "yell to rage." See `VOICE_CHAT.md`.

## First-time user experience (the first 60 seconds)

The algorithm and your retention both live or die here.

1. **0-10 s:** Spawn *in a car* next to the on-ramp. No menus. A big pulsing START COMMUTE.
2. **10-30 s:** First NPC is a Sunday Driver in your lane. Tooltip: "Honk at them! 📯" (they slow down, the player laughs).
3. **30-60 s:** "You have a free 🟤 Mud Splat. Throw it at the leader!" (new players start with tokens).
4. **First commute:** Ends in under 3 minutes with a big payout and "NEW PB 🏆".
5. **Right after:** "You got sabotaged by X! FREE REVENGE →" (the revenge loop hooks them into a second run).

*TODO: the scripted tooltips aren't built yet. The tokens and revenge are.*

## Progression (backlog)

- **Job titles as prestige:** Intern → Assistant → Manager → VP → CEO → "Owns The Highway." Each promotion raises the pay multiplier and unlocks a new commute map.
- **Cosmetics:** cars, paint, horns (cosmetic only), bumper stickers ("How's my driving? Call 1-800-EAT-DUST"), custom license plates (**must** go through `TextService` filtering), underglow, a Rage Mode color.
- **Garage:** a lobby showroom so other players can see your car before the run (social flex).

## Maps (backlog)

1. **Interstate** (the demo highway, done): straight 4-lane gridlock.
2. **Downtown Grid:** traffic lights, pedestrians, double-parked delivery vans.
3. **The Bridge:** drawbridge events, one-lane merges, a toll plaza.
4. **School Zone:** speed traps, crossing guards, buses that stop *everywhere*.
5. **Snow Day:** slippery physics, snowplows, jackknifed trucks.

Each map is a new `Workspace.RoadRage.Roads.<Road>` with lanes. The traffic system needs no code changes for a new map.

## Status

| Area | Status |
|---|---|
| Traffic sim, 9 NPC personalities, crashes, brake checks, cut-offs | ✅ Built |
| Commute loop, timer, rewards, standings, leaderboard writes | ✅ Built |
| Sabotage shop (16 items), tokens, cash, Robux flow, Insurance, revenge, anti-grief caps | ✅ Built |
| Rage meter, honk, Rage Mode (car launching) | ✅ Built |
| The jam: bumper-to-bumper stop-and-go traffic, neighbours card, quick chat, DRIVE AWAY, tune out, jam buddies, auto-join beside another player | ⚠️ Built (2026-11-30), needs Studio test and tuning |
| Tune out (per-player voice block via `AudioDeviceInput` access list) | ⚠️ Built, needs testing with two voice accounts in a live server |
| Yell-to-rage (mic loudness) | ⚠️ Built, needs testing on a real voice account |
| HUD, shop UI, screen and camera effects, mobile buttons | ✅ Built (functional, not art-directed) |
| Demo highway builder | ✅ Built |
| Economy + menu merge prep: one wallet (HostBridge), RoadRageV1 migration, cash packs in our ProcessReceipt, CHAOS abilities ported (EMP, Launch, Explode, Nuke) | ⚠️ Built, off until `Config.Economy.Unified` + host script edits (see `docs/MONETIZATION.md`) |
| Anti-exploit pass: remote arg checks, receipt lock, save sanitizing, commute teleport check | ✅ Built (2026-11-30), needs Studio test |
| Developer Products created and IDs filled in | ❌ You do this in Creator Hub |
| Horn/siren/train sound IDs | ❌ Fill in `Config.Sounds` |
| FTUE tooltips, garage, cosmetics, job titles, more maps | ❌ Backlog |
| Window up/down voice muffling, megaphone | ❌ Backlog (`VOICE_CHAT.md`) |
| CaptureService share prompts, invites, analytics funnel | ❌ Backlog (`VIRAL_PLAYBOOK.md`) |

None of this has run in Studio yet. Run `/playtest` before trusting it.
