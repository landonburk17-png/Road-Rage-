# Car customization

Every collection car can be customized on its own, and each car keeps its own parts. A new car starts stock, so the cash a player has sunk into one car is a reason to keep driving it, and the next car is a fresh project. Open **GARAGE**, pick a car you own and tap **🎨 CUSTOMIZE** to open the paint shop.

**Pillars:** *Clip-able in 10 seconds* and *Every rival is a frenemy*. **The clip:** a matte-black car with gold rims and rainbow underglow rolls up beside you in the night jam and honks "🦆 QUACK!". Cars are seen window to window in the jam, so this is where a build gets shown off.

Switch: `Config.Customize.Enabled` (on). Off hides the button and every car drives stock.

## What you can change

All of it is in `Config.Customize.Slots`. Prices are paid in 🔩 Bolts since the two-currency split (2026-12-04; cash before, or with `Config.Economy.Bolts.Enabled = false`), so read the $ below as Bolts.

| Slot | Options | Price |
|---|---|---|
| 🎨 Paint | 18 colours | $600 to $2,500 |
| ✨ Finish | Gloss, Matte, Metallic, Pearl, Mirror Chrome, Solid Gold | $500 to $14,000 |
| 🏁 Stripes | the car's second colour (accent parts), 9 colours | $700 to $2,000 |
| ⚙️ Rims | 8 colours, from Gloss Black to Gold | $1,000 to $4,500 |
| 🔩 Trim | the chrome parts: Blackout, Body Colour, Gold | $1,500 to $4,000 |
| 🕶️ Windows | Clear, Dark, Limo, Blue Mirror, Amber | $500 to $1,500 |
| 💡 Underglow | 7 colours and Rainbow. Epic and Legendary cars have one already; this recolours it, and gives every other car one (with a little light on the road) | $4,000, Rainbow $9,000 |
| 📯 Horn | Beep Beep, Big Rig, Air Horn, Rubber Duck, Ahooga, Party Tune: what the honk bubble over the car says, in its own colour, for everyone (sound on or off), plus the pitch of `Config.Sounds.Horn` once one is set | $1,500 to $5,000 |
| 🔥 Engine | Stage 1 to 3: +2 / +4 / +6 top speed | $3,000 / $7,000 / $15,000 |
| 💨 Turbo | Stage 1 to 3: pulls 8 / 16 / 25% harder toward top speed | $2,500 / $6,000 / $12,000 |
| 🌀 Tires | Sport, Track, Slicks: 10 / 20 / 30% more grip | $2,000 / $5,000 / $10,000 |

Buying the top option of every slot on one car costs about $105,000, roughly the price of a Legendary at the dealership, so a favourite car is a long project. The first paint job costs less than five minutes of driving.

- **Owned parts swap for free.** Stock is always free. Tuning stages are bought in order; you can drop back to a lower stage you own.
- **Try before you buy.** Tapping a swatch only puts it on the car in the panel. The car on the road changes when you buy or equip.
- **Two taps** for anything of `ConfirmOver` ($5,000) or more.
- **The plate** over a tuned car shows its tuning level: "SLIPSTREAM GT · ★ 120 · ⚙ 7".

## Fairness

- No Robux, nothing random, every price on screen. Cash can be bought with Robux elsewhere in the game, but a customization is a fixed item at a fixed price, so the paid random items rules don't apply.
- **Tuning is capped.** `SpeedCap` (106) is the most top speed tuning can give any car. The fastest crate car is 105 and the game-pass cars start at 108, so a pass car stays the fastest car in the game, and a car already at or over the cap (every pass car) gets no speed from the engine (it still gets turbo and tires). In the jam, top speed matters little anyway: the traffic wall sets the pace.
- Everything else is looks.

## How it works

- `src/shared/CarMods.luau` dresses a car built by `CarBody.build`: it repaints parts by their `Role` attribute (CarBody now tags every blueprint part; the mesh loader already tags paint and accent, every named part of a model whose `CarModels` entry has `roles`, and otherwise CarMods finds a mesh model's glass by material and its rims by name), adds or removes the underglow, and writes the horn on the model. It remembers each part's stock look the first time it touches it, so it can run again whenever the mods change and "stock" restores the car exactly. It also turns the tuning slots into numbers for CarRig (`CarMods.tune`).
- `Services/CustomizeService` holds what each player owns and wears, per car. The host calls `Garage.decorate` after building a car; CustomizeService hooks in there (`Garage.setDecorator`) to put on the paint and `CarRig.setTune`. Changes while driving go straight onto the live car.
- `Controllers/CustomizeController` is the paint shop panel, the try-on preview, and the rainbow underglow animation (tagged `RoadRageRainbow`, animated on each device, nothing over the network). The collection book shows your own build on the car you select.
- One remote, `Customize`: the client sends `("buy" | "equip", carId, slot, option)`; the server checks types, rate (`RateLimiter`), that the player owns the car, that the option exists and that a tuning stage's previous stage is owned, and reads the price from Config.

## Cash

- **Economies merged** (`Config.Economy.Unified`): the add-on wallet, through HostBridge.
- **Economies separate** (today): the host script's wallet, through three hooks it registers with `HostBridge.registerHost`: `spendCash(player, amount) -> boolean`, `addCash(player, amount)` and `getCash(player) -> number`. `ServerScriptService.RoadRage` registers them (added 2026-12-04 with Landon's OK; in Studio, where the host wallet isn't loaded from the store, spending is allowed so the shop can be tested). Without them the panel opens, previews work, and the buy button says NOT AVAILABLE.

The cash is taken first, then the purchase is written at once. If the write fails, the part is taken back and the cash refunded; if the player left while it was saving (their wallet is already saved), the part is kept and saved again instead. While the economies are separate, the cash and the parts live in two stores, so a server crash between the two saves can leave a player with the part and their cash back: it only ever goes in the player's favour.

## Saving

DataStore `RoadRage_Mods_v1` (`RoadRage_Mods_Studio_v1` in Studio), one record per player:

```
{ v = 1, cars = { [carId] = { own = { ["paint:red"] = true, ["engine:1"] = true }, on = { paint = "red", engine = "1" }, spent = 900 } } }
```

- Purchases write at once with `UpdateAsync`. Equipping marks the record dirty; it is saved every `SaveEvery` seconds, on leave and on shutdown.
- Owned parts are a union of what is stored and what this server holds, so two servers holding the same player for a moment can't lose a purchase. What is worn is last writer wins.
- A save that didn't load leaves customization read-only for that visit. In Studio without API access an in-memory record stands in, so the shop can be play-tested.
- Option ids are what the save holds: keep them stable after release. Renaming a label or changing a price is safe.

## Add an option

Add a row to the slot in `Config.Customize.Slots` with a new `id`, a `label`, a `price` and what the slot's kind needs (`color`, `finish`, `reflectance`, `transparency`, `text` / `pitch` for a horn, `speed` / `accel` / `grip` for tuning). A new slot needs a `kind` CarMods already knows (paint, finish, accent, rim, trim, tint, glow, horn, tune).

## Check in Studio

1. Play, open GARAGE, pick an owned collection car: 🎨 CUSTOMIZE shows under its button.
2. Tap swatches in each tab: the car in the panel changes, nothing is charged.
3. Buy a paint and an underglow: cash goes down, the car on the road changes at once, and the swatch says ON. Close and reopen GARAGE: the book's car shows the new paint.
4. Rainbow underglow cycles colours on the road and in the panel. Try it at night.
5. Buy a horn and honk (H): the bubble over the car says the horn's text.
6. Buy Engine Stage 1, then try Stage 3: it asks for Stage 2 first. Drive: the plate says ⚙ 1.
7. Respawn, switch cars and back: each car keeps its own parts.
8. Try a car with a real mesh model (Sports Car, Supercar, Taxi...) to check its glass and rims take tint and rim colours; if a model's rims don't change, add its rim part names to the `meshRole` check in CarMods.
9. Output shows no `[RoadRage]` warnings.
