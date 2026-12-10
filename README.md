# Rush Hour Rage 🚗💢

A heavy-traffic, rage-inducing, voice-chat driving game for Roblox, set up as a **Claude project** so most of it can be built by AI.

- 🚦 **Traffic that hates you.** Eleven NPC driver personalities (brake checkers, Sunday drivers, merge monsters...) running on a real traffic simulation.
- 🚗 **The jam is the game.** Bumper-to-bumper traffic boxes you in next to other players. Talk, honk, trade snacks, or drive away. Every minute you play pays 💢 cash, more next to someone.
- 😈 **Sabotage shop.** 16 items, bought with earned cash or Robux. Insurance reflects attacks, and every victim gets a free revenge.
- 🤬 **Rage meter.** Honking, yelling into your mic and getting wrecked fill it. Rage Mode launches cars out of your way.
- 🎙️ **Voice.** Proximity voice in cars plus yell-to-rage, and every voice feature has a non-voice equivalent.

> **Status:** All of this was written without running it in Studio yet. Run it once (`/playtest`, or just press Play) and fix whatever turns up before you build on it.

## Quick start

> **Second contributor?** Start with [docs/CONTRIBUTING.md](docs/CONTRIBUTING.md): setup on your own PC, where to get a place file, and the collaboration rules.

### Option A: Rojo (recommended)
1. Install [Rojo](https://rojo.space) (for example `rokit add rojo-rbx/rojo`) and the Rojo Studio plugin.
2. For the V2 place, run `rojo serve` in this folder. This syncs both driving-game scripts from `host/` and the add-on. For a baseplate or an unrelated driving host, use `rojo serve addon.project.json`.
3. In Studio, open your driving game (or a fresh Baseplate), then Rojo plugin → **Connect**.
4. Press **Play**. If there are no roads set up yet, a demo highway is built at `(2500, 1, 0)`. Sit in any car with a VehicleSeat and you're dropped into the jam.

### Option B: Claude + the Roblox Studio MCP (no Rojo)
Open your place in Studio, then ask Claude in this folder to *"install the game into Studio"*. It uses the `/install-to-studio` skill and confirms the place before changing anything.

### Option C: Insert from File (no extra tools)
1. Run `powershell -ExecutionPolicy Bypass -File tools\build-rbxmx.ps1` (or ask Claude to). It writes four files to `build/`.
2. In Studio's Explorer, right-click each target, choose **Insert from File...**, and pick its file:
   - `RoadRage_ReplicatedStorage.rbxmx` → **ReplicatedStorage**
   - `RoadRage_ServerScriptService.rbxmx` → **ServerScriptService**
   - `RoadRage_StarterPlayerScripts.rbxmx` → **StarterPlayer › StarterPlayerScripts**
   - `RoadRage_ReplicatedFirst.rbxmx` → **ReplicatedFirst** (the loading screen)
3. To update later, delete the four add-on folders (`ReplicatedStorage.RoadRage`, `ServerScriptService.RoadRageServer`, `StarterPlayerScripts.RoadRage`, `ReplicatedFirst.RoadRage`) and insert the new build. Leave your own `RoadRage` Script, `RoadRageConfig` and `RoadRageClient` alone.

### Open the latest build (one double-click)
Double-click **`Open Latest Build.bat`** in this folder. It pulls the latest `main` from GitHub, rebuilds the test copy of your place with it (Option D) and opens that copy in Studio, so you never test an old build. The first time it looks for `Road_Rage_V2.rbxlx` in Downloads, Documents, Desktop and RobloxProject; if yours is elsewhere, drag the place file onto the .bat once and it's remembered. Close the old test copy in Studio first (it asks). Don't save work into the test copy: it's rebuilt from your original place every time (the previous copy is kept in `build\previous\`).

### Option D: a ready-to-play test copy of your place
`powershell -ExecutionPolicy Bypass -File tools\make-test-place.ps1 -Place "C:\path\to\Road_Rage_V2.rbxlx"`
writes `build\Road_Rage_V2_Traffic.rbxlx` (your place plus the add-on; the original is never modified) and a `Launch ... Test.bat` next to it. The launcher pulls `main` and rebuilds the copy before opening it (the same as `Open Latest Build.bat`); opening the `.rbxlx` directly opens it as last built.

## Player car collection

In the V2 place, **GARAGE** opens the car collection book: 60 cars in 12 sets, won from crates (free from playtime, challenges and the daily streak; better ones for Robux) or bought outright at the cash dealership. The default Rojo project and the explicit `garage.project.json` both include the V2 host scripts. Option D builds a test copy. See [the collection design, settings and the Studio test](docs/GARAGE.md). Car bodies are designed and rendered without Studio in `tools/car-preview`.

## Map setup (your own roads)

```
Workspace
└── RoadRage (Folder)
    ├── Roads (Folder)
    │   └── Highway (Model or Folder)      ← optional attribute SpeedLimit (studs/s)
    │       ├── Lane1 (Folder)             ← leftmost lane in the direction of travel
    │       │   ├── 1 (Part)               ← small parts on the road surface, in driving order
    │       │   ├── 2 (Part)
    │       │   └── ...
    │       └── Lane2, Lane3 ...
```

- Put a waypoint every 50-100 studs on straights and every 10-20 studs through curves. Lanes in the same road should run parallel.
- Roads can curve, climb, cross over each other (keep 25+ studs between stacked roads) and run through tunnels. Give every lane of a road the **same number of waypoints**, side by side: then all lanes share one distance axis and traffic stays aligned through curves.
- Optional road attribute `Features` (for example `bridge:1000-1320;tunnel:4900-5570`, distances along the road) lets the code tell what stretch a spot is on, and keeps freight trains off bridges and out of tunnels.
- No roads yet? The demo builder makes a map from `shared/RoadLayout` (`Config.Demo.Layout`: `"City"`, `"CityDeadEnd"`, `"Winding"` or `"Straight"`). `"City"` is the default: the long jammed road wraps around a small downtown with exits, on-ramps, streets and traffic lights, and is a closed loop (about 7,320 studs), so the jam never ends. A second city, Uptown, sits in the field north of the road, with its own two exits and two on-ramps (two of them on the road's left side). `"CityDeadEnd"` is the same map before the loop: the road ends through the tunnel.
- Traffic flows from waypoint 1 to N. For a two-way road, make two roads, one per direction.
- Several connected roads (what the City map writes, all optional road attributes):
  - `Kind`: `Highway` (default, where the jam is), `Ramp` or `Street` (downtown: lighter traffic, no jam).
  - `Main = true` on the jam road (joining, matches, standstills). `Config.Map.MainRoadName` overrides it.
  - `Loop = true`: the road is a closed ring, and traffic carries on from its last waypoint to its first. Highways only (it is ignored, with a warning, on a `Ramp` or `Street`), never together with `Next`. Put each lane's last waypoint on its first (within 1 stud, `Config.Map.LoopSnap`), or leave the closing stretch out and it is added as one straight segment. Every lane needs the same number of waypoints, side by side, and the join should sit in the middle of a straight at ground level, with no bridge or tunnel over it. Make it at least 2,000 studs round.
  - `Next` (a road name): NPCs reaching the end of this road carry on onto it. `NextLane = "right"` or `"left"` picks the lane they merge into. A `Street` without `Next` carries on, or turns onto whichever street or on-ramp starts where it ends (never left across oncoming traffic). The City map splits every street at each crossing (`A200-1_N` is avenue A200's first block, northbound), so every intersection is a road end.
  - `Signals` (for example `183:NS;383:NS`): stop lines at those distances, each following a traffic light group. `CityService` runs the lights, and lights `Signal` models with a `SignalGroup` attribute in `Workspace.RoadRage.CitySignals` (the lamps are parts named `Red`, `Amber` and `Green`, direct children of the model).
  - `District` (a string, ramps and streets): which city the road belongs to, a key of `Config.City.Districts` (`"Downtown"`, `"Uptown"`). Each district has its own NPC budget and only gets traffic while a driver is near it. Missing means `"Downtown"`.
  - `Gate` (a distance): a boom gate closes this road (an exit into downtown) until `CityService.openExit` lifts it. Put the gate Model (attribute `Road` = the road's name) in `Workspace.RoadRage.ExitGates`. An invisible `Block` part across the road is what stops cars; `Arm` (long along X, hinged at its +X end by the post) and `Board` are the picture. Anyone who reaches a downtown road without coming through an open gate is put back in the jam.
- Lane folders should contain only waypoints. They're hidden automatically when the game runs.
- Once your roads exist, set `Config.Demo.BuildIfMissing = false`.

## Hooking up your cars
- Works with any car where the driver sits in a **VehicleSeat** inside the car's Model, which covers most car kits.
- If your driver seat is a plain `Seat`, set `Config.Vehicle.AcceptPlainSeats = true` and give that seat the attribute `RoadRageDriverSeat = true`.
- Custom NPC car models are optional. Put them in `ServerStorage.RoadRage.NpcCars`: a Model with a PrimaryPart whose front faces forward, plus an optional `Body` attribute ("Sedan", "Truck", ...). Without them, simple blocky cars are generated.
- If your game **already sets `MarketplaceService.ProcessReceipt`**, set `Config.Monetization.OwnProcessReceipt = false` and forward receipts as shown in `docs/MONETIZATION.md`.
- If your game already shows "Cash" or "Best" in leaderstats, ours are skipped.

## Robux, sounds, voice
- **Robux products:** create Developer Products and paste their ids into `SabotageCatalog.luau`. Until then, everything works with in-game cash. See `docs/MONETIZATION.md`.
- **Sounds:** fill in `Config.Sounds` (horn, clown horn, siren, train horn) with audio you own or Roblox-made library audio.
- **Voice:** enable voice in Game Settings and set `VoiceChatService.UseAudioApi = Enabled`. See `docs/VOICE_CHAT.md`.

## Building it with Claude
- **Claude Code** (best, because it can drive Studio through the Roblox Studio MCP): open this folder and `CLAUDE.md` loads automatically. Try:
  - `/add-npc-driver Rubbernecker who slows down near crashes`
  - `/add-sabotage a pigeon that poops on the target's windshield`
  - `/playtest`
  - `/ship-check`
- **Claude Project on claude.ai/code:** from Claude Code in this folder, run `/send-to-project`.
- **claude.ai chat Project:** see `claude-ai-project/PROJECT_INSTRUCTIONS.md`.

## Working from GitHub
The repo is [landonburk17-png/Road-Rage-](https://github.com/landonburk17-png/Road-Rage-). It's **public**, so anyone can read the code.

- **`main` is the version to play-test.** Changes, including the ones Claude makes in claude.ai cloud sessions, come in as pull requests. Merge one, then run `git pull` in this folder. With `rojo serve` running, Studio picks it up. Without Rojo, rerun `tools\build-rbxmx.ps1` or `tools\make-test-place.ps1`.
- **New computer:** `git clone https://github.com/landonburk17-png/Road-Rage-.git`, then follow the Quick start.
- **Not in git:** place files (`*.rbxl`, `*.rbxlx`) and `build/`. The tools rebuild `build/`. Keep your own place file backed up (publishing it to Roblox does that).
- **Knowledge pack:** `claude-ai-project/knowledge/` is a snapshot made by `tools\build-knowledge-pack.ps1`, and `src/` and `docs/` win when they differ. File 09 is the only copy of the original game's scripts in the repo, so rebuild the pack after you change those scripts in Studio, then commit it.
- **Keep your email private:** commits show the email in your git config, and this repo is public. Use the noreply address from GitHub → Settings → Emails: `git config user.email <id>+<username>@users.noreply.github.com`.

## Folder map
```
CLAUDE.md                   ← Claude's project brain (rules, architecture, workflow)
docs/                       ← design, monetization, viral playbook, voice
src/shared/                 ← Config, LaneMath, DriverPersonalities, SabotageCatalog, Remotes
src/server/                 ← Main + Services (Traffic, Jam, Match, JamPay, Sabotage, Rage, Data, State...)
src/client/                 ← Main + Controllers (HUD, Shop, Effects, Input, VoiceRage, TrafficVisuals)
src/first/                  ← ReplicatedFirst: the loading screen
.claude/skills/             ← /add-sabotage /add-npc-driver /install-to-studio /playtest /ship-check
.claude/agents/             ← luau-reviewer, roblox-compliance
claude-ai-project/          ← instructions for a claude.ai Project
tools/build-rbxmx.ps1       ← packs src/ into build/*.rbxmx for "Insert from File"
tools/make-test-place.ps1   ← copies your .rbxlx with the add-on merged in, plus a launcher
default.project.json        ← Rojo mapping
```
