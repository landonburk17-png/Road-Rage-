# Car collection

Open **GARAGE** on the driving dock. The scrolling list shows collection cars first, followed by the originals. Choose **VIEW** for a 3D preview. **BACK** returns to the list. The preview uses the same body geometry as the drivable car. Time unlocks happen automatically while a player is in the experience, including solo or parked. **DRIVE** equips the car and respawns it through the original driving controller.

| Car | Body | Default total playtime |
|---|---|---|
| Sand Flea | Open roll-cage buggy | 3 minutes |
| Night Cab | Checker taxi | 10 minutes |
| Parcel Rocket | Delivery van | 20 minutes |
| Coastliner | Surf wagon | 30 minutes |
| Trailbreaker | Off-roader | 45 minutes |
| Slipstream GT | Winged coupe | 60 minutes |

## Configure a car

Edit `src/shared/CarCatalog.luau`. Each row defines the permanent ID, display name, body style, width, length, paint, trim, speed, HP and unlock options. Add a row and reuse a body style for a new variant. New silhouettes go in `src/shared/CarBody.luau`.

- Set `minutes` for a playtime unlock.
- Set `passId` to a game pass from this experience for permanent Robux access. Its price and sale status are set in Creator Hub. **VIEW ROBUX PASS** opens Roblox's purchase prompt.
- Set both to offer either route. Omit `minutes` for a pass-exclusive car. All six launch entries use example times and have no pass assigned.
- Keep IDs stable after release. Existing owners retain an unlocked car when requirements change.

## Install and verify

For the V2 place, run `rojo serve` from the repository root, or use the README’s Option D. After updating an older checkout, stop Play and restart Rojo, reconnect the plugin in Edit mode, then press Play and open GARAGE. The first entry is Sand Flea. `rojo serve garage.project.json` also works. The garage project maps both host scripts and the add-on, and keeps the place's existing `ReplicatedStorage.RoadRageConfig` with its original car and product settings. For hand installation, insert the three add-on folders, then copy the complete source from `host/RoadRage.server.luau` into **ServerScriptService.RoadRage** and `host/RoadRageClient.client.luau` into **StarterPlayer.StarterPlayerScripts.RoadRageClient**. If your host contains custom edits, merge the garage changes into those scripts first.

In Studio, open GARAGE, cycle through all models and equip an original you own. Stay three minutes, equip Sand Flea, drive, reset, and rejoin. Test rejoining with Studio API Services enabled on a published test place. The garage uses a separate Studio store. A failed load displays a session-only notice and prevents writes to the affected save. For game passes, test an existing owner, purchase completion, and cancel on a published test experience with a real pass configured.

New garage records track played seconds, owned collection IDs and the equipped ID. Existing car purchases, wallet and receipts still use their original paths. The server periodically checkpoints time and saves on exit. The ledger regression test runs with `luau tests/garage-ledger.luau`.
