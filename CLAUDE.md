# Rush Hour Rage: guide for Claude

A Roblox driving game about heavy traffic, rage, sabotage and voice chat. This repo is meant to be
extended mostly by AI. Read this file first, then the doc for your task:

- `docs/GAME_DESIGN.md`: pillars, systems, NPC cast, and the **Status** table (built vs backlog)
- `docs/MONETIZATION.md`: the sabotage economy and its fairness rules
- `docs/VIRAL_PLAYBOOK.md`: growth features and why they matter
- `docs/VOICE_CHAT.md`: voice features, setup and platform limits

## Design pillars (check every feature against these)
1. **Traffic is the villain.** 2. **Every rival is a frenemy.** 3. **Rage is a resource.**
4. **Clip-able in 10 seconds.** 5. **Fun without voice.**
When proposing a feature, name the pillar it serves and the 10-second clip it creates.

## Repo map
| Path | Becomes in Studio | Contents |
|---|---|---|
| `src/shared` | `ReplicatedStorage.RoadRage` | Config, LaneMath, RoadLayout, DriverPersonalities, SabotageCatalog, QuickChat, Remotes, CarCatalog, CarBlueprints (generated), CarBody, CarModels (which real mesh model dresses which body), WorldCatalog, WorldClock |
| `src/server` | `ServerScriptService.RoadRageServer` | `Main.server`, `Services/*`, `Util/RateLimiter`, `HostBridge` (the host script's door to our wallet), `EditPreview` (the jam map copy Studio's editor shows) |
| `src/client` | `StarterPlayer.StarterPlayerScripts.RoadRage` | `Main.client`, `Controllers/*` |
| `host` | `ServerScriptService.RoadRage`, `StarterPlayerScripts.RoadRageClient` | The host game's two scripts (see below) |
| `tools/car-preview` | not in Studio | `designs.js` and `designs-expansion.js` (source of every car body), `build.js` (writes CarBlueprints), `preview.js` (renders the cars to PNG) |
| `default.project.json` | Rojo mapping | `src/` is the source of truth, not the place file |

Server boot order (`Main.server.luau`): DataService → TrafficService → CityService → WorldService → RageService → SabotageService → JamService → MatchService → AutoDriveService → LobbyService → JamPayService → RoadsideEventService → CyclistService → StateService. VehicleService, CarRig (driving physics for the host's cars), RoadNetwork (loads the roads and their links; use its API for lane positions, `project`, `featureAt`) DemoMapBuilder (builds the demo map from `RoadLayout.Maps`) and WorldBuilder (the scenery, called by WorldService) are helpers.
Client controllers (`Main.client.luau`): HudController, ShopController, EffectsController, InputController, VoiceRageController, TrafficVisualsController, WorldController, AmbientController, RoadsideEventController, JamController, AutoDriveController, LobbyController, plus the `UI` helper module.

**The living world** (`Config.World`, content in `WorldCatalog`): `WorldService` owns the shared clock (`ClockEpoch` → `shared/WorldClock`) and weather, and has `WorldBuilder` build the scenery once at startup (zones, landmarks, streetlights, billboards, rail line, props, Terrain ground, river and hills) into `Workspace.RoadRage.World`, only on open ground and never within `KeepClear` of parts that aren't ours (RageCity, the lobby). Anything that moves or glows is tagged (`RoadRageGlow`, `RoadRageLamp`, `RoadRageBillboard`, `RoadRageSpin`, `RoadRageBlink`) and animated on each device by `WorldController` (sky, weather, grading, night lights) and `AmbientController` (planes, helicopter, birds, trains, boats, pedestrians), which read `ReplicatedStorage.RoadRageWorld` attributes. Nothing ambient goes over the network. New scenery is a `WorldCatalog` entry plus a builder in WorldBuilder's `PROPS` / `LANDMARKS`. **Roadside events** (`RoadsideEventService` → `RoadsideEventController`, content in `WorldCatalog.Events`): the server only publishes what, where and when as a JSON attribute per slot (`Event1`, `Event2`...) with the road's centreline; each device builds and animates it as a function of server time, so everyone nearby sees the same moment. A new event is a catalog entry plus a builder in the controller's `EVENTS`. They must never collide with or change traffic.

**The party lobby is the start menu** (`Config.Lobby`, `LobbyService`, `LobbyController`): every player joins into a private garage bay (far from the roads) with their car parked, gathers a party, and the leader's DRIVE TOGETHER sends the party into the jam: members who chose to ride go in the leader's car (RideService), and own cars join wherever the jam has room, so you have to find your friends (`Config.Lobby.OwnCarsTogether = false`, Landon 2026-12-03). While someone is in the lobby, `JamService.setJoinHold` keeps auto-join, `join` and `placeBeside` away from them, and `JamService.addVoiceFilter` lets only their party hear them. Anything new that moves a player into the jam must respect `LobbyService.isInLobby(player)` (or `JamService.isHeld`). When merging, keep `"LobbyService"` in `ORDER` in `Main.server.luau`: a merge once dropped it and the lobby silently stopped running.

**The jam is the core game** (`Config.Jam`, `JamService`, `JamController`): bumper-to-bumper stop-and-go traffic, a neighbours card for players within voice range, quick chat, DRIVE AWAY (the lane ahead parts), tune out, auto-join beside another player, window up/down with 🍩 snacks and 💦 water balloons (`Config.Window`), and the 🚨 fender-bender standstill cleared by a honk chorus (`Config.Standstill`). **Looking to chat** (`Config.Match`, `MatchService`) is the chat-room layer on top: players who flip 🔍 are paired by the server and the traffic brings them together (lane parting or a shuffle), with DRIVE AWAY as a free skip. **The traffic wall** (`Config.Wall`, TrafficService "Traffic wall") boxes every player in on the main road and opens only for a match being brought together (`TrafficService.openWall`), Drive Away / Rage Mode (`openEscape`), Siren and Nitro; players side by side share a pocket. Anything new that should let a player move freely must open their wall, and anything that parts or clears a lane must stop at the next player in it, never take the cars right in front of or behind another player (`clearUpTo`, `otherWall`), and only lean another box's side columns in toward it (`squeezable`). Matchmaking and anything that places players must use lane distance (`TrafficService.getTrack(player).s`: every lane of a road shares one distance axis), never world axes: roads curve and cross over each other. **The main road is a loop** (`road.loop`, `lane.path.loop`): s runs in [0, `road.length`) and starts again at the seam (s = 0, the lap line). Never subtract or compare two lane distances directly: use `LaneMath.delta` / `ahead` / `near` / `inSpan`, and `LaneMath.wrap` before storing one (the rules are in the `LaneMath` header; on a road that isn't a loop they are plain arithmetic). Never hard-code the lap length, and anything that reads TrafficService's occupancy lists must skip `entry.alias` copies. See "The jam" in `docs/GAME_DESIGN.md`.

**Car collecting is the return loop** (`Config.Collection`, `GarageService`, `GarageLedger`, `CarCatalog`, client `GarageView`; design in `docs/GARAGE.md`): 54 cars in 11 sets and rarities behind the host's GARAGE button. Cars come out of crates (free ones from playtime, the daily streak and daily / weekly challenges; better ones for Robux) or are bought outright at the cash dealership, which takes far longer. Challenges count what the add-on's services report through `GarageService.addStat(player, "honks" | "chats" | "rages" | "sabotages")`. Robux crates are paid random items: the book shows every car's odds before the purchase, `GarageService` refuses players PolicyService marks as restricted, and a crate is never sold for cash (cash can be bought with Robux). A new car is a `CarCatalog` row; a new body is written in `tools/car-preview/designs.js` (or `designs-expansion.js`), built into `CarBlueprints.luau` and checked with `preview.js` (never edit CarBlueprints by hand). A body can also be a real mesh model: `CarModels.luau` maps a body style or car id to a source (a Roblox-made asset id loaded at run time, or a model saved in `ServerStorage.RoadRageCarModelSources`), `Services/CarModelLoader` strips, scales and paints-marks it once at server start, and `CarBody.build` uses it, falling back to the part-built body. Never parent a source model into the game or copy anything but its visible parts: store models carry scripts. Every crate car keeps a free path (free crates and the dealership); game-pass exclusives are `passOnly` rows. The host script requires GarageService before the add-on boots, so GarageService must not require road or traffic services, and it never touches the wallet: cash rewards go out through `Garage.Reward` for the host to pay.

**There is no race.** The commute race (START COMMUTE, clocking in, standings) was removed on 2026-12-03. 💢 cash comes from **jam pay** (`Config.JamPay`, `JamPayService`): every minute in a car with real input, more next to another player. Anything that pays for time played must ignore Auto Drive moving the car. "Leader / Ahead / Behind" sabotage targets are by jam distance (`TrafficService.jamSpot`).

**The map is several roads** (default `Config.Demo.Layout = "City"`, `Config.City`): the main road (`TrafficService.getMainRoad()`, road `kind` "highway") is the jam: a closed loop of about 7,320 studs (`loop = true` in `RoadLayout.Maps.City`, the road attribute `Loop`, `road.loop` in RoadNetwork) that wraps around a small downtown of ramps and streets (`kind` "ramp" / "street") and has no end, so NPCs and players lap it. Only a highway can be a loop, and a loop has no `Next` and no outgoing links. `Config.Demo.Layout = "CityDeadEnd"` is the old road that ends through the tunnel (the way back if the loop misbehaves); it, `"Winding"`, `"Straight"` and hand-built open roads must keep working, so every end-of-road rule stays behind `not road.loop`. A player downtown has a track whose road isn't the main road, so jam-only logic must check `TrafficService.isJamRoad(track.road)` (or `track.road == TrafficService.getMainRoad()`). A ramp lane beside the highway shares its asphalt but is tracked as the ramp, so anything measured along the jam (paid obstacles, progress) uses `TrafficService.jamSpot(track)`, or `recentJamSpot(player)` for someone just off the lanes. NPCs move between roads through `lane.links` (RoadNetwork); traffic lights and exit gates are `CityService` (`openExit`, `isExitOpen`, `getShortcuts`). Exits are gated by default: downtown must never become a free way out of the jam. CityService's patrol puts anyone who reaches downtown without an opened gate back in the jam, and anything that teleports players (Airlift, match shuffles) keeps them on the jam road.

**Ride along** (`Config.Ride`, `RideService` boots right after JamService, `RideController`): party members can ride as passengers in a friend's car. RideService sets the Player attribute `RideIn` (driver's UserId); the host script then puts the passenger's own car away and gives it back when the attribute clears, and its camera follows the ride car. Passengers sit in plain Seats welded in the driver's car, so `VehicleService.getVehicle(passenger)` is nil on purpose: anything that controls a car (driving, Drive Away, Auto Drive, placing, matching, sabotage targets) keeps using `getVehicle`, so only the driver can do it. Social features (quick chat, neighbours, honks, emotes) use `VehicleService.getPresence` / `getRideDriver`. The party lobby calls `RideService.seatParty` through `LobbyService.setRideHandler`.

## The host game: Road_Rage_V2 (lives in the place file, not in this repo)
These are the team's own scripts. This repo is an add-on to them. Don't rewrite them unless the user asks.
- `ServerScriptService.RoadRage` (Script): spawns each player's arcade car in `workspace.RageCars` (Model `<Name>_Car`, attribute `DriverId`, invisible `Chassis` PrimaryPart, hidden VehicleSeat). **The server simulates these cars** through our `Services/CarRig` (driven by client input; numbers in `Config.CarRig`): the host calls `CarRig.attach` when it spawns a car and `CarRig.step` every Heartbeat. Anything that boosts, spins or auto-drives a host car goes through CarRig (`boost`, `spin`, `setAutopilot`), never by pausing its constraints. It also runs the garage, cash ($12 per 5 s of driving), the Chaos abilities (Brake/Spin/Launch/EMP/Explode/Nuke), car HP and explosions, the traffic lights in `workspace.RageCity` (`Signal_<NS|EW>_<Red|Amber|Green>` parts), DataStore `RoadRageV1`, and the game's only `ProcessReceipt`.
- `ReplicatedStorage.RoadRageConfig`: cars, ability prices, Robux cash packs.
- `StarterPlayerScripts.RoadRageClient`: their HUD (brand top-left, wallet top-right, dock bottom-centre, dashboard bottom-right), WASD/H/C bindings through ContextActionService, and a Scriptable chase camera at RenderPriority Camera + 1.
- One RemoteEvent, `ReplicatedStorage.RoadRageEvent`, with actions `input`, `sync`, `buyCar`, `ability`, `horn`, `reset`.

How the add-on fits in:
- Our server code lives in `ServerScriptService.RoadRageServer`. (`RoadRage` there is their Script.)
- Physics effects on their cars go through `VehicleService.applyServerPhysics`, because the server owns those cars. For host cars it hands pushes and spins to `CarRig`. The server owns a host car only while its chassis keeps `SetNetworkOwner(nil)`: anchoring and unanchoring the chassis silently hands it to the driver's client. `Config.Integration` hooks their horn into our honk and rage logic.
- `Config.Monetization.OwnProcessReceipt = false`: their handler owns purchases.
- Our HUD stays out of their layout: our wallet sits under theirs, and our buttons are on the right edge.
- For now there are two economies (their cash and our 💢 cash) and two sabotage menus (their CHAOS and our SHOP). The whole merge is built behind `Config.Economy.Unified` (HostBridge, RoadRageV1 migration, cash packs, ported CHAOS items), and `host/` reads the same switch, so flipping it is one Config change (`docs/ECONOMY_MERGE_HOST_EDITS.md`). Ask the user before changing their scripts.

## Architecture rules
- **Server authoritative.** Clients send intents only (Honk, BuyItem, JamAction...). For every client→server remote: type-check every argument (`typeof`, NaN), rate-limit with `RateLimiter`, and re-validate on the server.
- **All remotes are declared in `src/shared/Remotes.luau`.** Add new ones there.
- **Numbers go in `Config.luau`. Content goes in catalogs.** A new sabotage is a `SabotageCatalog` entry plus a handler. A new NPC is a `DriverPersonalities` entry (plus a behaviour in TrafficService only if it needs new logic).
- **A player's car is physically owned by that player's client.** Anything that pushes, spins or slows a player car runs in `EffectsController`: the server fires an `Effect`. Teleports go through `VehicleService.placeOnLane` on the server.
- **NPC traffic** is a 1-D lane simulation (Intelligent Driver Model) that steers server-owned physical cars through AlignPosition/AlignOrientation. Never anchor NPC cars or move them with CFrame tweens.
- **Services:** `init()` sets up state without long yields. `start()` connects events and may loop (it runs in its own thread). New service → add it to `ORDER` in `Main.server.luau`. Same for controllers in `Main.client.luau`.
- **HUD state** arrives in StateService's 4 Hz `State` packet. To show something new, add a field there and read it in the HUD. Don't add one remote per value.
- **Never trust** client-sent positions, prices, targets, cooldowns or loudness. Clamp everything.

## Luau style
- Tabs, double quotes, PascalCase modules, camelCase locals/functions, UPPER_CASE constants.
- `--!strict` for pure-logic modules (LaneMath, catalogs). Services may stay non-strict.
- `task.wait` / `task.spawn` / `task.delay`, never `wait` / `spawn` / `delay`. Use generalized iteration (`for k, v in t do`).
- Wrap DataStore / Marketplace / HTTP calls in `pcall` with retries.
- Watch multi-returns: `f(a, LaneMath.project(...))` passes the distance as an extra argument. Wrap it in parentheses to keep only the first value.
- Every module starts with a block comment explaining its job. Comment the *why*.
- Roblox draws emoji only up to Emoji 12.0 (2019). Newer ones, such as 🪟 🪞 🫡 🛞, show as nothing in game, so check an emoji's version before putting it in game text. `tools/luau-check` flags them.

## Roblox rules (non-negotiable)
- One `MarketplaceService.ProcessReceipt` per game (`Config.Monetization.OwnProcessReceipt`). Keep it idempotent. A purchased sabotage that can't land is refunded as a token.
- Keep the anti-grief guardrails in SabotageService: cooldowns, target immunity, per-minute cap, new-player protection, Insurance, revenge.
- No paid random items unless odds are shown and `PolicyService` `ArePaidRandomItemsRestricted` is respected.
- Any player-written text shown to others goes through `TextService:FilterStringAsync`.
- Voice is age-checked and 13+, so every voice feature needs a non-voice equivalent. Never record or transmit audio. Mic features may only send a loudness number.
- No real-money or off-platform payments that grant in-game benefits.
- Only use audio/assets we own or Roblox-made library assets.

## Roblox APIs change fast
Before using an API you're not sure about (Audio API, AdService, CaptureService, Open Cloud, anything recent), check the current docs. With the Roblox Studio MCP connected, call `list_roblox_skills` → `get_roblox_skill` (for example `rbx-docs-search`, `rbx-open-cloud-usage`, `rbx-instrument-analytics`). Otherwise read create.roblox.com/docs. Don't trust memory.

## Working with Studio
- Preferred: Rojo (`rojo serve`, then Rojo plugin → Connect). Edits in `src/` sync live.
- No Rojo: `/install-to-studio` pushes `src/` into the open place through the Roblox Studio MCP. Confirm which place first.
- No Rojo and no MCP: run `tools/build-rbxmx.ps1` and have the user add the three `build/*.rbxmx` files with right-click → Insert from File (README, Option C). Rebuild after every `src/` change.
- Fastest for the user: `tools/make-test-place.ps1 -Place <their .rbxlx>` makes `build/<Place>_Traffic.rbxlx` (their place plus the add-on, original untouched) and a launcher .bat. The team's place file was `Downloads\Road_Rage_V2.rbxlx` on 2026-11-29.
- **Edit mode shows a saved copy of the jam map** (`Workspace.RoadRageEditPreview`, built by `src/server/EditPreview.luau` with the same DemoMapBuilder + WorldBuilder code, plus the Terrain it painted). The game deletes it first thing on start (`EditPreview.clear()` in `Main.server`), so play always builds fresh. After changing roads or scenery, refresh it in Edit mode with `require(game.ServerScriptService.RoadRageServer.EditPreview).build()` and ask the user to save.
- Verify with `/playtest`. Fix every error, and every warning that starts with `[RoadRage]`.
- **Never save or publish the place unless the user asks.**

## GitHub and cloud sessions
- The repo is `github.com/landonburk17-png/Road-Rage-` and it is **public**. Never commit secrets, keys or personal info. Place files and `build/` stay out of git (`.gitignore`).
- `main` is the version the user play-tests. Work on a branch and open a pull request. The user merges, pulls into their `RobloxProject` folder, and Rojo (or the build tools) gets it into Studio.
- A cloud session (claude.ai) has no Studio and no place file, so it can't run `/playtest` or `/install-to-studio`. Say what you couldn't test, and list what the user should check in Studio.
- Every session, cloud or local, runs `node tools/luau-check/check.js src host` before opening a PR (setup once: `cd tools/luau-check && npm install --ignore-scripts`). It parses every `.luau` file and flags undefined globals, such as a local used above its declaration or a name lost in a merge. A bad merge once removed one `end` and the whole add-on server stopped loading. It doesn't replace `/playtest`.
- In the repo, the original game's scripts exist only as the snapshot in `claude-ai-project/knowledge/09-host-game-scripts.md`. Read them there. Don't change them unless the user asks, and then give exact Studio paths and paste-ready edits, because they're pasted by hand.
- `claude-ai-project/knowledge/` is generated by `tools/build-knowledge-pack.ps1`. When `src/`, `docs/` or this file change, the pack is stale until the user reruns the script. `src/` and `docs/` win when they differ.

## Skills and subagents in this repo
- Skills: `/add-sabotage`, `/add-npc-driver`, `/install-to-studio`, `/playtest`, `/ship-check`
- Subagents: `luau-reviewer` (after any `src/` change), `roblox-compliance` (before publishing, or when monetization, voice, text or social features change)

## Definition of done
The code runs in Studio, `/playtest` shows no `[RoadRage]` errors, new numbers live in `Config`, and the Status table in `docs/GAME_DESIGN.md` is updated.
