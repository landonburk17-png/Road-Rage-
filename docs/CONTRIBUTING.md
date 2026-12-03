# Contributing from your own PC

For a second developer working with their own Claude Code on their own computer. Claude: read this
together with `CLAUDE.md` (which loads by itself) before you change anything. The feature brief for
the first-person camera and the in-car phone is `docs/PHONE_AND_FIRST_PERSON.md`.

## 1. Setup (once)

1. **Roblox Studio**: install it from create.roblox.com and sign in.
2. **Git**: install Git for Windows (git-scm.com) or GitHub Desktop.
3. **Rojo CLI** (syncs `src/` and `host/` into Studio): install [Rokit](https://github.com/rojo-rbx/rokit),
   then run `rokit add --global rojo-rbx/rojo`. The repo pins no Rojo version; use the latest 7.x.
   Check with `rojo --version`.
4. **Rojo Studio plugin**: run `rojo plugin install`, or install "Rojo" from the Creator Store, then
   restart Studio. The plugin's version should match the CLI's.
5. **Clone**: `git clone https://github.com/landonburk17-png/Road-Rage-.git`, then `cd Road-Rage-`.
6. **Private commit email** (the repo is public): GitHub → Settings → Emails, then
   `git config user.email <id>+<username>@users.noreply.github.com`.
7. **Claude Code**: open the `Road-Rage-` folder in Claude Code. `CLAUDE.md` loads automatically.
   For the pre-PR check, run once: `cd tools/luau-check && npm install --ignore-scripts` (needs Node.js).
   Optional: connect the Roblox Studio MCP so Claude can run `/playtest` in your Studio.

## 2. Get a place file

Rojo syncs every script, but **not** the world. A blank Baseplate will not start the game with the
default project, because the host script waits forever for two things that live only in the place:

- `ReplicatedStorage.RoadRageConfig` (ModuleScript: the original cars, ability prices, cash packs)
- `Workspace.RageCity` (the original city: traffic light parts and spawn slots)

So get a copy of Landon's place:

1. Landon adds you as a collaborator on the experience (Creator Hub → the experience → Collaborators),
   or sends you `Road_Rage_V2.rbxlx` directly.
2. Open it in Studio, then **File → Save to File As...** a local copy, for example
   `Documents\RoadRageDev.rbxlx`. Work in that local copy.

**Do not run Rojo inside a Team Create session or the published place.** Rojo writes your branch's
scripts into whatever place is open, so in Team Create it would overwrite the game for Landon too.
Never publish or save over the live place; Landon does that.

If you only need the add-on (no host game), `rojo serve addon.project.json` in a fresh Baseplate
works: a demo map is built and any car with a VehicleSeat joins the jam. The host's cars, garage and
HUD won't be there, so test anything camera or HUD related in the real place.

## 3. Daily loop

1. `git checkout main && git pull`, then `git checkout -b <you>/<feature>` (one branch per feature).
2. `rojo serve` in the repo folder (uses `default.project.json`: add-on plus the host scripts).
3. Open your local place copy → Rojo plugin → **Connect**. Edits in `src/` sync live.
4. Press **Play** (F5). Fix every error and every warning that starts with `[RoadRage]`.
5. Before pushing: `node tools/luau-check/check.js src host` must pass.
6. Push the branch and open a pull request into `main`. Landon reviews and merges it. Landon's PC
   pulls `main` automatically, so a merged PR shows up in Landon's Studio within a minute.

## 4. Collaboration rules

Landon and Landon's own Claude sessions change this repo every day. These rules keep both sides from
breaking each other.

- **Always a branch and a pull request.** Never push to `main`. Keep PRs small: one feature, or one
  step of a feature, per PR. Landon merges them himself.
- **New files over edits.** Put your work in new modules, for example
  `src/client/Controllers/FirstPersonController.luau`, `src/client/Controllers/PhoneController.luau`,
  `src/client/Controllers/Phone/*`, `src/server/Services/PhoneService.luau`,
  `src/shared/PhoneCatalog.luau`.
- **Shared files get small, additive edits only.** These are the ones you will need:
  - `src/shared/Config.luau`: add one new table (`Config.Phone`, `Config.FirstPerson`). Don't edit
    other tables.
  - `src/shared/Remotes.luau`: add your remotes with `table.insert(EVENTS, ...)` like RideService
    does. One remote per feature that carries `(action, arg)`, not one per button.
  - `src/client/Controllers/UI.luau` (`UI.Hud`, the shared HUD layout): add one button or slot. Reuse
    the design system (colors, fonts, panels) instead of new styles.
  - `src/server/Main.server.luau` / `src/client/Main.client.luau`: add your service or controller
    to `ORDER`. Never remove or reorder existing entries (a merge once dropped `LobbyService`).
- **Hands off while the world rebuild is in progress** (the road loop and realistic town): don't
  edit `RoadLayout`, `DemoMapBuilder`, `WorldBuilder`, `WorldCatalog`, `WorldService`, `RoadNetwork`,
  `TrafficService`, `CityService` or `EditPreview`. Read them freely. If your feature needs a change
  there, open an issue or ask Landon instead.
- **Don't change the host game** (`host/`, `ReplicatedStorage.RoadRageConfig`, anything in the place
  file) without asking Landon first. If you need a hook there, describe the exact edit in your PR.
- **Merge `main` into your branch** before opening a PR and whenever GitHub shows a conflict. Keep
  both sides of every conflict, then rerun luau-check. Don't make Landon resolve conflicts in
  GitHub's web editor: that once deleted the downtown code from `main`.
- **Update the Status table** in `docs/GAME_DESIGN.md` with one row per feature you add.

## 5. Architecture rules that matter most for new features

The full list is in `CLAUDE.md`. In short:

- **Server authoritative.** Clients send intents. Every client → server remote type-checks each
  argument (`typeof`, NaN, string length), is rate-limited with `Util/RateLimiter`, and is
  re-validated on the server (is that player really nearby? really in a car?).
- **Numbers in `Config`, content in catalogs.** Never hard-code a cooldown or a list of apps in code.
- **HUD state** comes from StateService's 4 Hz `State` packet. Add a field there rather than a new
  remote per value (that's a small additive edit in `StateService`).
- **Text**: any player-written text another player sees goes through `TextService:FilterStringAsync`
  on the server, filtered for each recipient. Prefer presets (see `QuickChat.luau` and how JamService
  filters it).
- **Voice is optional.** Every feature works without voice. Never record or transmit audio.
- **Lobby and rides**: a player in the party lobby (`LobbyService.isInLobby`) or riding as a
  passenger (`VehicleService.getVehicle(player) == nil`, `getPresence` / `getRideDriver` for social
  features) needs its own case in anything you build.
- Luau style: tabs, double quotes, `task.*`, a block comment at the top of every module explaining
  its job, `--!strict` in pure-logic modules. Emoji only up to Emoji 12.0 (luau-check flags newer).
