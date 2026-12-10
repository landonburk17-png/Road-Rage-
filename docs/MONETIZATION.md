# Monetization: "Pay to get ahead, pay to sabotage" (done fairly)

The pitch is pay-to-get-ahead and pay-to-sabotage. That can turn into a pay-to-bully game that kids quit and that gets reported. The rules below keep it a game people come back to *and* spend in. **They're already built into `SabotageService`. Don't remove them.**

## Principles

1. **Everything has an earnable path.** Every item has a `cashPrice` that comes from jam pay (playtime). Robux skips the grind. Paying is never the only way.
2. **Counterplay always exists.** Insurance blocks *and reflects*. Every victim gets a free revenge for 60 seconds. Victims gain rage (power) when they're hit.
3. **No one gets farmed.** Per-target immunity (10 s after a hit), a cap of 4 hits per target per minute, new-player protection (45 s), and per-buyer cooldowns.
   - The jam's 💦 water balloon (`Config.Window`) is a free prank, not a shop item, so it keeps its **own** counters (12 s immunity, 3 per target per minute, new-player protection, 10 s after joining the jam) and never counts toward the sabotage ones. Otherwise a friend could splash you to make you immune to a paid sabotage. Its counterplay is the window, Tune out and a free balloon back that the thrower can't dodge (it ignores the thrower's protection, window and per-minute cap, so being splashed by a friend can't make an attacker immune to it).
4. **Nobody pays for nothing.** If a Robux sabotage can't land (target left, got protected, road too busy), the buyer gets a token for it, automatically. If their save didn't load (so a token would never be saved), the receipt is left for Roblox to deliver again after a rejoin instead.
5. **Clear prices, and odds on screen.** Sabotage items have fixed prices and fixed effects. The one random purchase is the car collection's Robux crates (`docs/GARAGE.md`): every car and its odds are shown before buying, restricted players can't buy or open them, and every crate car can also be earned from free crates or bought at the dealership.
6. **Attribution is the product.** People pay to be *seen* sabotaging someone. Announcements with names are a feature.

## The catalog (`src/shared/SabotageCatalog.luau`)

| Item | Kind | R$ (suggested) | Cash | Cooldown | What it does |
|---|---|---|---|---|---|
| 🟤 Mud Splat | Sabotage | 15 | 150 | 15 s | Mud on the target's windshield for 6 s |
| 🔦 High Beams | Sabotage | 15 | 150 | 15 s | Flickering blinding brights for 5 s |
| 🙃 Flip Out | Sabotage | 25 | 300 | 30 s | Target's camera upside-down for 5 s |
| 🤡 Clown Horn | Sabotage | 10 | 100 | 20 s | Target's horn honks like a clown for 2 min |
| 👵 Grandma Convoy | Sabotage | 35 | 400 | 25 s | 5 Sunday Drivers pull out in front of the target |
| 🛢️ Oil Slick | Sabotage | 49 | 600 | 30 s | Target spins out |
| 📌 Flat Tire | Sabotage | 49 | 600 | 30 s | Target's speed is capped for 8 s |
| 🚧 Surprise Roadwork | Sabotage | 49 | 500 | 40 s | Target's lane gets coned off just ahead of them |
| 🚛 Truck Wall | Sabotage | 99 | 1,200 | 60 s | Trucks crawl side-by-side across every lane |
| 🔀 Car Swap | Sabotage | 149 | 2,000 | 120 s | Swap places with a player ahead of you |
| 🔥 Nitro | Boost | 25 | 250 | 10 s | Burst of speed |
| 🚨 Siren | Boost | 49 | 600 | 45 s | Traffic in your lane pulls over for 10 s |
| 🚁 Airlift | Boost | 99 | 1,500 | 90 s | Helicopter drops you 300 studs ahead |
| 🛡️ Insurance | Defense | bundle only | 1,000 | 2 s | Blocks + reflects the next sabotage (stacks). Robux: a bundle of 5 (`Config.Sabotage.Bundles`), no single product |
| 🚗 Rush Hour | Chaos | 199 | 5,000 | 180 s | Traffic x1.8 for the whole server for 60 s |
| 🚂 Freight Train | Chaos | 149 | 2,500 | 120 s | A train blocks the road in front of the leader |
| ⚡ EMP\* | Sabotage | 25 | 250 | 25 s | Target within 180 studs stalls for 4 s (was CHAOS Brake + EMP) |
| 🦘 Launch\* | Sabotage | 25 | 300 | 30 s | Target within 180 studs is launched upward |
| 💣 Explode\* | Sabotage | 99 | 1,200 | 60 s | Target within 180 studs explodes (host `destroyCar`) |
| ☢️ Server Nuke\* | Chaos | 199 | 6,000 | 300 s (+180 s server-wide) | 5 s countdown, then every unprotected, uninsured car explodes |

\* Ported from Road_Rage_V2's CHAOS menu. Shown while `Config.Economy.Unified` is on, which it is since 2026-12-04 (see "Merging the two economies" below). Old CHAOS Spin is the existing Oil Slick.

Since the merge everything is paid in one $ wallet: jam pay gives $20 a minute you actually play ($50 next to another player) on top of the host's driving pay ($12 per 5 s of driving, halved by `Config.Economy.DrivePayScale`), about $4,000 an hour alone and $6,000 with others, so a cheap sabotage costs a few minutes in the jam. Tune it in `Config.JamPay` and the catalog.

**Insurance is harder to get (Landon, 2026-12-05).** The only free Insurance is on day 1 of the daily reward calendar (`Config.Collection.Streak.Items`), so every new player learns what it does; it comes back each time the 7-day week starts over. Nobody starts with one and there is no daily one any more (`Config.Sabotage.StartingShields` / `DailyShields` = 0). After that it costs 1,000 🔩 Bolts each (about a quarter of an hour of play), or a Robux bundle of 5 (`Config.Sabotage.Bundles.Insurance`, shown as `5x R$ ...` in the shop once its `productId` is filled; the price is set in Creator Hub, suggested R$ 79). A bundle is saved with its receipt in the player's profile, like cash packs, and goes straight onto the shield count. It stays earnable: Bolts come from playing.

**Shop copy rule:** every blockable item shows "🛡️ Insurance can block & reflect this." (the shop adds it automatically). Product descriptions in Creator Hub should say the same. Buyers must know a sabotage can bounce back.

## Setting up Robux products

1. Publish the place (File → Publish to Roblox). Products belong to the experience.
2. Creator Hub → your experience → **Monetization → Developer Products** → create one product per catalog item. Use the item's name, a matching icon, and the description from the catalog plus the Insurance line.
3. Copy each product ID into `productId` in `SabotageCatalog.luau` (Insurance has none: its Robux product is the 5-pack, whose id goes in `Config.Sabotage.Bundles.Insurance.productId`). Robux buttons stay hidden while `productId = 0`, so everything works with cash only until then.
4. Test in Studio. Studio purchase prompts are free test purchases and `ProcessReceipt` still fires.
5. Or have Claude do steps 2-3: the Roblox Studio MCP has an `rbx-open-cloud-usage` skill that can create developer products through Open Cloud. Ask for prices to be confirmed before anything is created.

### ProcessReceipt (important if your game already sells things)
Roblox allows **one** `MarketplaceService.ProcessReceipt` handler per game.
- If Road Rage is your only monetization, leave `Config.Monetization.OwnProcessReceipt = true`.
- If your game **already** sets `ProcessReceipt`, set it to `false` and forward from your handler:
  ```lua
  local decision = SabotageService.processReceipt(receiptInfo)
  -- returns NotProcessedYet for products that aren't Road Rage items, so handle yours as usual
  ```
- The handler is idempotent. Granted purchase IDs are recorded in the `RoadRage_Purchases_v1` DataStore, plus an in-memory guard. A failure returns `NotProcessedYet` so Roblox retries.

## Two currencies (2026-12-04)
💵 cash buys cars and crates (Robux cash packs, or slowly from play); 🔩 Bolts are earned by playing and buy sabotage items and customization. The `cashPrice` column above is paid in Bolts. Crates are sold for cash, and cash can be bought with Robux, so crates are paid random items: odds before purchase and PolicyService. Details: [GARAGE.md](GARAGE.md#two-currencies-2026-12-04-landon).

## Merging the two economies
Road_Rage_V2 had its own cash, CHAOS menu and ProcessReceipt. Since 2026-12-04 (`Config.Economy.Unified = true`) there is one wallet, one shop and one ProcessReceipt:
- Setting `Config.Economy.Unified = false` is the rollback: the host scripts in `host/` go back to their own wallet and CHAOS menu (see `docs/ECONOMY_MERGE_HOST_EDITS.md`).
- The host's `ServerScriptService.RoadRage` uses `ServerScriptService.RoadRageServer.HostBridge` for cash and cars and registers its `destroyCar` with `HostBridge.registerHost`.
- Each player's `RoadRageV1` save is added to their add-on profile once (1:1, `LegacyCashRate`). It's only read, never written, so turning `Unified` off rolls back to pre-merge balances.
- Robux cash packs move to `Config.Economy.CashPacks`. The purchase id is saved inside the profile with the new balance, and `PurchaseGranted` is returned only after that save succeeds. With the switch on, the host script stops installing its `ProcessReceipt` and the add-on owns it. With it off, the host handler forwards every non-cash-pack product to `SabotageService.processReceipt`.

## Game passes (built 2026-12-04, `Config.Passes`, `PassService`)
Each is off until its id is filled in from Creator Hub; an id of 0 is never offered.

| Pass / product | What it gives | Fairness note |
|---|---|---|
| 👑 **VIP** (pass) | x2 🔩 Bolts earned by playing (`DataService.earnBolts`, never refunds), a free Commuter crate every UTC day (`GarageService.grantDaily`, once per day across servers), a gold 👑 plate | Speeds up the item currency only; the crate is a free tier, so not a paid random item |
| 🎨 **Pro Paint** (pass) | Unlocks buying the Customize options marked `pass = "ProPaint"`: Mirror Chrome and Solid Gold finishes, Rainbow underglow (still priced in Bolts) | Cosmetic only |
| 🏎️ **Showroom cars** (one pass each) | The four `passOnly` cars in `CarCatalog` (Phantom Lane, Overlord, Redline Zero, Umbra): fill each row's `passId` | Faster than crate cars (Landon's call); speed matters little in the jam |
| 🔓 **City Pass** (pass, 100 R$, 2026-12-10, the playtest's only pass) | Opens Downtown and Uptown. Without it every way from the loop into a city is closed by a pile of stopped traffic (`Config.CityPass`, `CityPassService`, client `CityPassController`) | A supporter pass: the jam, the core game, stays free; nothing random |
| 🎁 **Starter Pack** (developer product, offered once) | $2,500 cash + 5,000 Bolts, granted by the one ProcessReceipt (idempotent, saved before PurchaseGranted) | Nothing random in it |

`Config.Passes.Only = "CityPass"` (set for the playtest) turns every other pass and the Starter Pack off even once they have ids; set it to nil to offer them again. The Showroom cars' `passId` rows are not covered by it: leave them empty while it is set.

Offers show on the GARAGE's CRATES page (VIP, STARTER) and in the paint shop (Pro Paint options say GET THE PRO PAINT PASS).

## More passes to consider (not built)

| Pass | Why it sells | Fairness note |
|---|---|---|
| **VIP Commuter** | 2x cash, gold plate, VIP chat tag (no free Insurance: it is a paid item since 2026-12-05) | Grind speed, not power |
| **Horn Pack** | Air horn, goat scream, train horn, "La Cucaracha" (audio you own) | Pure cosmetic, very clip-able |
| **Megaphone** | Your voice carries further (range, **not** volume) | Voice users only; cap loudness |
| **Exclusive cars** | Cars sold only as a game pass, faster and better looking than crate cars (Landon's call, 2026-12-03; `passOnly` rows in `CarCatalog`) | Speed matters little in the jam itself; keep an eye on anything timed that gets added later |
| **Starter Pack** (once per account) | Bundle: 3 Insurance + 3 Mud + Nitro, cheap | Offer it once. No fake countdowns. |

## Free-player monetization: rewarded video ads

Roblox's rewarded video ads (`AdService`: `CreateAdRewardFromDevProductId` + `ShowRewardedVideoAdAsync`) let a player watch an ad for a reward, like a free Grandma Convoy token. That fits well, because non-payers get sabotage power and you still earn. According to Roblox's docs at the time of writing:
- the creator account needs to be 13+ and ID-verified
- the game must be public with roughly 2,000+ unique visitors a month
- rewards can't be randomized

Check the current requirements in Creator Hub before you build it.

## Pricing levers
- **Price optimization:** Creator Hub can run automatic price experiments on developer products. Use it instead of guessing.
- **Regional pricing:** Roblox can localize product prices. The shop already shows the live price from `GetProductInfo`.
- **Impulse tier (10-49 R$)** drives most purchases in sabotage games. Keep the cheap, funny items cheap.

## Compliance checklist (also run `/ship-check`)
- [ ] **Paid random items:** the car crates sold for Robux (`Config.Collection.Crates`) show every car with its odds (summing to 100%) before purchase, and `GarageService` checks `PolicyService:GetPolicyInfoForPlayerAsync(player).ArePaidRandomItemsRestricted`; restricted players keep free crates and the dealership. Never sell a crate for cash (cash can be bought with Robux). Anything new that is random and paid follows the same rules, and the questionnaire below must say the game has paid random items.
- [ ] **No off-platform payments** for in-game benefits. For example, no "donate on TikTok Live to spawn traffic" features tied to real-money gifts.
- [ ] Product names and descriptions match what actually happens, including "can be blocked by Insurance."
- [ ] Any text players write (license plates, chat lines) goes through `TextService:FilterStringAsync` before anyone else sees it.
- [ ] Audio is either yours or Roblox-made library audio.
- [ ] The Maturity & Compliance questionnaire in Creator Hub is filled in honestly (voice, social features, crude humor).
- [ ] The anti-grief guardrails in `SabotageService` are intact.
