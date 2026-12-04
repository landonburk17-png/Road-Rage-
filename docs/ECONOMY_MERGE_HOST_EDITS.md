# Economy merge: the host-script side

**Approved by Landon on 2026-11-30 (plan as written: 1:1 cash, new shop prices, Nuke kept).**

The host scripts now live in this repo (`host/RoadRage.server.luau` and
`host/RoadRageClient.client.luau`, synced by `default.project.json`), so the merge edits are in
those files instead of being pasted by hand. They all read one switch,
`Config.Economy.Unified` in `src/shared/Config.luau`. **While it is `false`, both scripts behave
exactly as before.**

## What the host scripts do when the switch is on

| Script | Off (today) | On (merged) |
| --- | --- | --- |
| `ServerScriptService.RoadRage` | Cash and original cars in `s.cash` / `s.owned`, saved to `RoadRageV1` | Cash and original cars in the add-on wallet through `HostBridge`; `RoadRageV1` is only read once by the migration and never written |
| | Driving pays `s.cash += 12` | Driving pays `HostBridge.addCash(p, 12)` |
| | GARAGE buys original cars with `s.cash` | GARAGE buys them with `HostBridge.spendCash` and `unlockCar` (collection cars are unchanged) |
| | `ability` runs CHAOS | `ability` replies "Chaos abilities moved to the SHOP" |
| | Its `ProcessReceipt` grants cash packs and **forwards every other product to `SabotageService.processReceipt`** | No handler; the add-on's `SabotageService` owns `ProcessReceipt` and grants cash packs from `Config.Economy.CashPacks` |
| | | `HostBridge.CashChanged` refreshes its wallet when jam pay lands or the shop charges |
| `StarterPlayerScripts.RoadRageClient` | Dock: GARAGE · CHAOS · CASH · RESET | Dock: GARAGE · SHOP · CASH · RESET; SHOP opens the add-on shop |
| | CASH lists `RoadRageConfig.Products` | CASH lists `Config.Economy.CashPacks` |

`HostBridge.registerHost` (`destroyCar`, `carAge`) runs in both modes. It only matters for the
shop's Explode and Nuke, which stay hidden until the switch is on.

The forwarding in the unmerged handler fixes a gap from before: with two economies, a Robux
sabotage product would never have been granted because the host handler owned `ProcessReceipt`.

## Turned on (2026-12-04)

Landon asked for the merge on 2026-12-04, and `Config.Economy.Unified` is now `true` on `main`.

- `Config.Economy.CashPacks` is empty because the snapshot of `RoadRageConfig.Products` had no
  products. If the live place sells cash packs, copy them in; the server warns at boot about any
  that are missing.
- Brand-new players get `Config.Economy.NewPlayerBonus` ($500, the old game's starting cash) once
  on top of `Config.Sabotage.StartingCash`, so they start with the same total as before.
- Everything that pays or charges goes through the one wallet: jam pay, honk chorus, jam buddies,
  ride rewards, garage rewards, the dealership, the shop, and car customization (through HostBridge).

Not using Rojo? Copy the complete source of both `host/` files into the two scripts in Studio,
as `docs/GARAGE.md` describes.

## Switching on safely

- Flip `Unified` with a soft shutdown (Creator Hub: restart servers for the update) so no old-version server keeps paying out RoadRageV1 cash next to the merged wallet.
- Rolling back to `Unified = false` gives players their pre-merge RoadRageV1 balance again while the merged wallet keeps it too. That duplication is the price of a safe, read-only migration. Turning it back on doesn't double-count, because `migratedV1` stays set.

## What to test in Studio with the switch on

- Join with an account that has an old save: cash = old cash + add-on cash, owned cars are kept. Rejoin: the cash doesn't double.
- Buy a car in GARAGE: the top-right wallet drops and the car stays owned after a rejoin.
- Play a minute in the jam: the jam pay shows in the top-right wallet.
- The dock's SHOP button opens the sabotage shop, and EMP, Launch, Explode and Server Nuke are listed.
- Explode a second test player within 180 studs: their car blows up and respawns. Try again with them insured: it's blocked and reflected.
- Server Nuke: 5-second countdown, insured and newly joined players survive.
- A test cash pack (Studio purchases are free) adds cash once.
- Output has no `[RoadRage]` warnings.
