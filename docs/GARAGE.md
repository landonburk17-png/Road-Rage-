# Car collection

Collecting cars is the reason to come back. The jam, chat matching, rage and sabotage stay as they are; the collection sits on top and gives every session a goal. Open **GARAGE** on the driving dock to see the collection book.

Cars come from two places: **crates** (fast, random) and the **dealership** (the exact car you want, for cash, much slower). **Challenges**, playtime and the daily streak hand out free crates. Better crates are sold for Robux.

**Pillars:** *Every rival is a frenemy* (the rare car beside you is one you want) and *Clip-able in 10 seconds*. **The clip:** someone opens a crate in the jam, "📦 SUN KING · LEGENDARY" pops up over their car, the server gets the announcement, and every neighbour honks.

Switch: `Config.Collection.Enabled` (on by default). Off leaves the six playtime cars and nothing else.

## The cars

68 cars in 13 sets, plus 4 game-pass candidates kept out of the game until a pass exists (`src/shared/CarCatalog.luau`). Rarity sets the crate odds, the dealership price, the plate colour, the collection score and the road effects: Epic cars have a neon underglow, Legendary cars add a light and sparkles.

| Set | Cars |
|---|---|
| Rush Hour Regulars | Night Cab (Common), Parcel Rocket (Common), Beige Bean (Common), Short Bus (Uncommon) |
| Weekend Warriors | Sand Flea (Common), Coastliner (Uncommon), Trailbreaker (Uncommon), Mud King (Rare) |
| Working Stiffs | Haul Boss (Uncommon), Sweet Tooth (Rare), Tow Rage (Rare), Long Story (Epic) |
| Street Legends | Slipstream GT (Rare), Brawler (Rare), Flatline (Epic), Apex R (Legendary) |
| Road Ragers | Demo Derby (Uncommon), Air Horn (Rare), Grudge (Epic), Rage Rocket (Epic) |
| Golden Hour | Gold Rush (Epic), Chrome Bean (Epic), Sun King (Legendary), Gridlock King (Legendary) |
| Night Shift | Trash Talk (Common), Speed Trap (Uncommon), Siren Song (Uncommon), Spin Cycle (Rare), Undercover (Rare), Hot Seat (Epic) |
| Retro Rides | Bubble Trouble (Common), Tri-Hard (Common), Peace Wagon (Uncommon), Tailfin (Rare), Sunday Best (Epic), Jukebox (Legendary) |
| Neon Nights | Lunchbox (Common), Glowstick (Uncommon), Sideways (Rare), Afterburn (Epic), Overboost (Epic), Neon Ghost (Legendary) |
| Heavy Hitters | Hay Fever (Common), Dumpster Fire (Uncommon), Piggy Bank (Rare), Snow Problem (Rare), Six Pack (Epic), Fort Knocks (Legendary) |
| Future Shock | Smart Pill (Common), Static (Uncommon), Float Pool (Rare), Zero Hour (Epic), Voltage (Epic), Halo (Legendary) |
| Green Light (limited, season 1) | Go Getter (Uncommon), Fresh Start (Uncommon), Right of Way (Rare), Jump Start (Rare), Launch Day (Epic), Green Wave (Legendary): only out of the Green Light Crate |
| Day One | Nine to Five (Uncommon), Carpool (Uncommon), School Run (Rare), Scout (Rare), Workhorse (Rare), Dune Hopper (Epic), Red Mist (Legendary), Blue Streak (Legendary): the Roblox-made vehicle models the game wore before Claude's meshes, each set on its own car in `CarModels.Cars` |
| Showroom Exclusives (candidates) | Phantom Lane, Overlord, Redline Zero, Umbra: all Legendary, `passOnly`, speed 108 to 112 (crate cars top out at 105) |

That is 10 Common, 13 Uncommon, 16 Rare, 14 Epic and 9 Legendary in the regular crates and at the dealership, plus the 6 limited Green Light cars (2 Uncommon, 2 Rare, 1 Epic, 1 Legendary), which only their own crate gives and which leave the dealership when that crate retires ([the car economy](CAR_ECONOMY.md), stage 5). The Showroom set reaches the book only once one of its cars has a `passId`: a `passOnly` row without one is drawn by the preview tool and left out of the game, and a set with no car in the game is hidden. The host's five original cars (Rust Bucket, Toddler, Road Bully, Menace, Tank) stay in the book under **Originals** and are bought with cash as before.

## Crates

`Config.Collection.Crates`. A tier is either earned by playing or sold for Robux, never both.

| Crate | How you get it | Common | Uncommon | Rare | Epic | Legendary |
|---|---|---|---|---|---|---|
| Commuter | Finishing all 4 daily challenges (one a day), finishing the tutorial (once) | 60% | 28% | 9% | 2.4% | 0.6% |
| Rush Hour | Finishing all 3 weekly challenges (one a week), or $400 cash | | 46% | 39% | 12% | 3% |
| Turbo | Robux | | 35% | 42% | 18% | 5% |
| Gold | Robux | | | | 75% | 25% |
| Green Light (limited) | $750 cash, until it retires (its cars are also at the dealership) | | 50% | 34% | 12% | 4% |

- Every car of a rarity is equally likely, so with today's catalog a Commuter crate gives each Common 6%, each Uncommon about 2.545%, each Rare about 0.692%, each Epic about 0.185% and each Legendary about 0.086% (the book prints the exact four-decimal figures). `CarCatalog.cratePool` works these out; the book shows them and the server rolls on the same list.
- **Free crates (Landon, 2026-12-07):** exactly three sources. One Commuter crate a day for finishing all 4 daily challenges (`Challenges.Daily.Bonus`), one Rush Hour crate a week for finishing all 3 weekly challenges (`Challenges.Weekly.Bonus`), and one Commuter crate for finishing (not skipping) the new-player tutorial, once per account (`Config.Tutorial.Crate`). Everything else free pays cash. The playtime rule (`Crates.Playtime`) is off: its 3-minute first crate would have doubled up with the tutorial's. Playtime is active time only: it runs while JamPayService's anti-AFK test says you are playing (driving, honking, quick chat, a lobby action in the last 150 s), so does "Play for N minutes".
- **Duplicates are kept** as another copy of the car, each with its own condition and maybe a ⭐ Signature edition ([the car economy](CAR_ECONOMY.md), `Config.Collection.Copies`). Any copy can be scrapped for cash ($50 Common to $750 Legendary, twice that for a Signature), kept well under every cash crate's price. With `Copies.Enabled = false` a duplicate pays that cash by itself, as it did before 2026-12-07.
- **Opening** happens in the book, one crate or up to ten at once. The best pull shows over your car for the players around you, and an Epic or Legendary is announced to the server.

### Roblox's paid random items rules (they apply to Turbo and Gold)

Read on 2026-12-03 at create.roblox.com/docs/production/monetization/paid-random-items. Check it again before changing crates.

- **Odds before purchase.** A Robux crate can only be bought from its DETAILS sheet, which lists every car with its percent, the total per rarity and the duplicate cash table. The free tiers show the same sheet.
- **Exact odds that add up to 100%.** `CarCatalog.cratePool` works the chances out in whole units of 0.0001% (a rarity's share is split between its cars, and the few units an uneven split leaves over go to the first cars by id). The sheet prints them with up to four decimals, so what a player reads is what is rolled and nothing is rounded. Keep a tier's rarity odds to four decimals at most.
- **Each player's own odds.** With copies on nothing can be had only once (a car you own comes again as another copy), so every player's odds are the listed ones. The sheet also lists the condition odds and the Signature chance, because they are part of what the crate gives. (With copies off a car is owned once and pulling it again pays cash: the sheet then marks the cars you own as "cash" and gives your own two totals.)
- **Restricted players.** `PolicyService:GetPolicyInfoForPlayerAsync(player).ArePaidRandomItemsRestricted` is checked on the server. Those players can neither buy nor open Robux crates (the book says so instead of showing a buy button). They keep free crates, challenges and the dealership, so every car stays reachable.
- **Never sell a crate for cash.** Cash can be bought with Robux, and anything random bought with a currency that Robux can buy counts as a paid random item too.
- **If you add a pity timer or a luck boost,** the rules ask for its numbers on screen and odds that update while it is active. Neither exists today.
- In Creator Hub, the experience's Maturity & Compliance questionnaire asks whether the game has paid random items. Answer yes once a Robux crate is on sale.

### Selling the Robux crates

1. Creator Hub → the experience → Monetization → Developer Products: create "Turbo Crate" and "Gold Crate". Suggested prices: 99 and 349 Robux. In the description, say that it contains one random car and that the odds are shown in the game before buying.
2. Put the two product ids in `Config.Collection.Crates.Tiers.Turbo.productId` and `.Gold.productId`.
3. Until then the book shows "COMING SOON" (and "TEST BUY" in Studio, `StudioTestPurchases`).

Receipts go through the game's one `ProcessReceipt`: `SabotageService.processReceipt` hands crate products to `GarageService.processReceipt`, which records the purchase id and adds the crate in a single `UpdateAsync`, and only then answers `PurchaseGranted`.

## The book's look (2026-12-07)

Landon asked for the garage and collection screens to look better. The book (`GarageView`) keeps its pages and every button, and changes how they are dressed:

- **It is bigger.** The book grows with the window up to 1.5 times its design size (`MAX_SCALE`; it stopped at 1.1 and sat small in the middle of a desktop). Text that shrinks to fit (`fit`) follows the same scale: a TextScaled label ignores a UIScale, so every limit is tagged and multiplied when the scale changes.
- **Header and tabs.** The title is in the display font, a thin bar under it shows how much of the collection is yours, and each tab has an icon. Crates waiting to be opened and open challenges show as a count badge on the tab's corner (amber for crates).
- **Car cards** carry their rarity: a strip of the rarity colour along the bottom (dim until the car is yours), a wash of that colour behind an owned car, a white outline on the selected one and an "x3" chip when you hold several copies.
- **The showroom.** The selected car turns on a backdrop in its rarity colour with a pool of light under it, and SPEED and HP are two small bars measured against the best car in the book.
- **Crate cards** have a wash of the tier's colour, a small crate in that colour, and the number you hold as an amber badge. The odds line and the DETAILS button are where they were.

Client only: no request, price, odds text or rule changed.

### Search, sort, filters and crates of their own (2026-12-10)

Landon asked for more ways to sort and look up cars, a better crate than a box, and a CHALLENGES page that pops more, then for an inventory like CSGO's instead of only a static collection. Still client only.

- **CARS toolbar** (`GarageCarFilter`): a search box (name, set or rarity; a silhouette's name stays secret), SORT (set, rarity, name, newest to the game, fastest, toughest, price, owned first, condition, most copies) and FILTER, a panel of chips: show all / owned / not owned / can buy now, rarity, set, condition (and Signature), today's deals, limited, game pass, 2+ copies. Chips in a row are OR'd, rows AND'd. Any sort but SET shows one flat grid; the cards move between grids, so no thumbnail is rebuilt. The choice lasts for the play session. Typing never drives the car (ContextActionService ignores keys while a TextBox has focus, and every add-on key handler checks `gameProcessed`).
- **Crates** (`GarageCrateArt`): each tier has its own 3D crate that sways on its card: Commuter a wooden shipping crate with a traffic cone on the lid, Rush Hour a blue road case with a hazard band and an amber beacon, Turbo a purple case with a chrome turbo fan, Gold a treasure chest with gems and light from the seam, Green Light a crate wearing a traffic light on green. A tier without a design gets the plain crate in its colour. The odds line on each card now colours each rarity; DETAILS and the odds sheet are unchanged.
- **Challenges**: pill headers with the reset time and "n / m DONE", an icon per challenge, thick bars, rewards as tickets, amber rows when 75% done, green rows when done, the "finish them all" row in its crate's colour, and a brighter reward calendar.
- **INVENTORY tab** (`GarageInventoryView`, only while `Copies.Enabled`): every copy you hold is its own item card, the way a CSGO inventory lists skins: picture, rarity colour, name, condition and a wear bar with the copy's marker, ⭐ for Signature, and a chip for DRIVING, IN A TRADE or HOLD 2d 5h. Twelve cards a page with ◀ ▶. The same toolbar as CARS with item sorts (rarity, best or worst condition, name, set, tradable first, fastest, toughest) and filters (tradable, on hold, driving, condition, Signature, rarity, set, duplicates, limited, in a trade). Picking a card shows it turning on a stage with its exact wear, copy number and trade status, and DRIVE, TRADE UP, TRADE, SELL (only when those tabs exist) and SCRAP (two taps, never the last copy of the car you drive or one on the trade table). The buttons only open the tab that does the job (or send the request CARS already sends), so every rule stays on the server. The collection book on CARS stays the set-completion view. To try it in Studio: with Studio's API access off (nothing can be saved then), the in-memory test garage starts with two or three copies of every car in mixed conditions, every set marked paid (`Copies.StudioFullGarage`; set it to false to test the dealership, which only sells cars you don't own).
- **The book**: an amber wash from the header and a blue one from the floor, an amber bar under the open tab, and a rarity glow behind each car card's picture.

## The delivery

Getting a car should feel like getting a real one, so every new car has a full-screen delivery (`src/client/Controllers/CarReveal.luau`, numbers in `Config.Collection.Reveal`), whether it came out of a crate, was bought at the dealership or arrived with a game pass:

1. **Arrive.** The car turns on a turntable as a dark silhouette.
2. **Climb.** The light behind it steps up one rarity at a time (grey, green, blue, purple, gold) and holds a beat on the last one. The longer it climbs, the better the car.
3. **Reveal.** A flash, the car in full colour, its name. Epic and Legendary cars, and a car that completes a set, throw confetti.
4. **Papers.** Registered to you, its number in your collection, its set progress, top speed and toughness, then DRIVE IT (and CUSTOMIZE when the customization module is in the build).

The condition of a crate copy (and ⭐ Signature) is on the line under its name. With copies off, a duplicate gets a quick version that ends on the cash it was traded in for. Opening several crates plays the delivery for the best new car, then turns the result cards over. A tap skips to the reveal, and DRIVE IT only appears after a moment so a skip tap can't press it.

It is presentation only: the server has rolled the crate and granted the car before it plays, and the climb shows the rarity that was rolled. If it can't play, the old in-book reveal and the "NEW CAR" popup take over. Three sounds are optional (`Config.Sounds.RevealRise`, `RevealHit`, `RevealBig`; empty = silent): use Roblox-made audio only.

Pillar: *clip-able in 10 seconds*. The clip: the light climbs past purple, holds, turns gold, and the Legendary appears in a burst of confetti.

## The dealership

Every crate car also has a cash price (`Config.Collection.Dealership.Price`, or `price` on its catalog row): $1,000 Common, $2,000 Uncommon, $4,000 Rare, $8,000 Epic, $15,000 Legendary. Cash is the car currency since the two-currency split (see "Two currencies" below): playtime pays no cash (Landon, 2026-12-04: cash is the hard, mostly paid currency); Landon's target is a Common every couple of days and a Legendary about once a month, sooner with crate luck: a daily player gets about $500 a day from the streak calendar and challenges, so a Common is 2 days and a Legendary about 30. Robux cash packs are the fast way, free crates the free way. Two cars are 25% off each UTC day, the same two for everyone ("is the Flatline on sale today?").

## Challenges

`Config.Collection.Challenges`. Three dailies per UTC day: two fixed ones you can always do alone (honk 25, play 20 minutes) plus one picked from the pool, which needs another player. Three weeklies per week (Monday to Sunday): play 2 hours plus two picked from the pool. The picks are the same for everyone. Each challenge pays cash the moment its goal is reached; finishing all of them pays the period's bonus crate (the last row on the CHALLENGES tab, and the CRATES tab says how many of today's are done).

| Daily | Reward | Weekly | Reward |
|---|---|---|---|
| Honk 25 times (every day) | $40 | Play for 2 hours (every week) | $200 |
| Play for 20 minutes (every day) | $80 | Honk 300 times | $200 |
| Meet 2 chat partners | $60 | Meet 10 chat partners | $300 |
| | | Go into Rage Mode 2 times | $250 |
| Land 2 sabotages | $60 | Land 15 sabotages | $250 |
| Park next to 2 players' cars | $60 | Park next to 10 players' cars | $250 |
| **All 3 of today's** | **Commuter crate** | **All 3 of this week's** | **Rush Hour crate** |

"Go into Rage Mode" left the dailies with the rage rework (2026-12-10): a Rage Mode takes about 25 minutes of play now, and less with a mic, which must not decide who gets the daily crate. Its $40 moved to "Play for 20 minutes". The weekly one went from 8 times to 2.

No challenge needs a purchase ("open N crates" is gone), because the free crate only comes after all of them. Retired ids: `d_hour`, `d_crates`, `w_crates` (never reuse them).

The counters come from the add-on's services through `GarageService.addStat(player, key)` (`honks`, `chats`, `rages`, `sabotages`). A chat partner counts once per visit. To add a challenge, add a row with a new `id`.

## Other reasons to come back

- **Daily streak.** The first join of each UTC day pays cash ($150, 200, 300, 300, 400, 400, then $950 on day 7: $2,700 a week, then repeating), plus a free 🛡️ Insurance on day 1. No crates since 2026-12-07 (days 3, 5 and 7 pay more cash instead). The CHALLENGES tab shows it as a 7-day DAILY REWARDS calendar. Missing one day keeps the streak (`Streak.GraceDays`).
- **Car spotting.** Stay within 45 studs of another player's collection car for 4 seconds: the first time you see a car it pays cash once ($5 Common to $100 Legendary), and every sighting counts for the "park next to" challenges.
- **Sets.** Finishing a set pays $2,500 once and adds 5% to driving pay (🔩 Bolts) for good (60% at most: all 12 regular sets count; raise `MaxDriveBonus` with each new set). Game-pass cars never count toward a set, so a pass never buys set rewards. A limited set (Green Light) has no set reward either: a late player couldn't finish it once its crate has retired.

## Showing off

Cars are seen window to window in the jam, so the collection is visible there: a plate over every car shows its name in the rarity colour and the driver's collection score (★), Epic and Legendary cars glow, crate pulls show over the car, and an Epic or Legendary pull is announced to the server.

## Fairness

- Every crate car can be earned without Robux: free crates from playing, and the dealership for the exact car.
- Robux crates only change how fast a collection grows. Their odds are on screen before the purchase.
- **Game-pass exclusives (planned, not built):** Landon wants some cars sold only as game passes, faster and better looking than the rest. A catalog row with `passOnly = true` and a `passId` is in no crate and has no price. Pass cars are never written to the save: ownership is asked from Roblox on every visit (`GetPassOwnershipAsync`), so a free trial or a refunded pass gives the car only while Roblox says the pass is active, and a trial car does not count toward collection size. No pass car, bought or on trial, counts toward sets (`GarageLedger.completedSets` skips `passOnly` cars).
- Only the server grants cars: it rolls the crate, checks the price and takes the cash through the host script. The client sends a tier or a car id and nothing else.

## How the cars look, and what code can and cannot do

Each body is built from Roblox parts (boxes, wedges, cylinders, balls): 44 body styles, shared by the cars through paint, accent and finish. The first 20 (`designs.js`, 60 to 90 parts each) read as chunky, toy-like low-poly cars. The 24 added on 2026-12-03 (`designs-expansion.js`, 38 to 178 parts, most 110 to 155; spokes and small trim count as parts) add spoked wheels with brake calipers, lamp clusters with housings and indicators, rounded edges and open interiors.

- **Designing without Studio.** `tools/car-preview/designs.js` and `designs-expansion.js` are the source for every body. `node tools/car-preview/build.js` writes `src/shared/CarBlueprints.luau`; `node tools/car-preview/preview.js` renders every catalog car to `tools/car-preview/out/sheet-N.png` (setup once: `cd tools/car-preview && npm install --ignore-scripts`). The preview shows shape and colour. It does not show Roblox lighting, reflections or neon glow.
- **What parts cannot do:** curved panels, real wheel arches, decals and smooth reflections. Finishes (Gloss, Metallic, Pearl, Chrome, Gold) are `Reflectance` values on SmoothPlastic in `CarBody.luau` and need a look in Studio.

### Real car models

A body can be a real mesh model instead of parts. `src/shared/CarModels.luau` lists which model dresses which body style (or one car), and the part-built body stays as the fallback, the collision box and the preview.

- **How it works.** At server start `Services/CarModelLoader` takes each source model, copies only its visible parts and textures (scripts, seats, sounds, constraints and GUIs are never copied and the source is never put into the game), turns it nose-forward, scales it to the car's footprint, puts the wheels on the road and marks the bodywork. The result goes to `ReplicatedStorage.RoadRageCarModels`, and `CarBody.build` clones it for cars on the road and for the book's thumbnails, painting the marked panels in the car's own colour and finish. A model that fails to load or has more than `Config.Collection.Models.MaxParts` visible parts is skipped with a warning.
- **Roblox's own vehicles load by id, with nothing to do in Studio.** `InsertService:LoadAsset` only loads models made by Roblox or owned by the game's owner (someone else's free model fails with "not authorized"; checked in Studio on 2026-12-03). Roblox's 2021 drivable set is used for eight body styles: Sports Car (Coupe), Supercar (Super), Sedan (Taxi), SUV (Wagon), Light Utility Vehicle (Offroad), Pickup Truck, Van and Dune Buggy. They are 23 to 46 mesh parts each with plain-coloured panels, so every car keeps its own paint. They are Roblox-made library assets, which this project's rules allow.
- **A Creator Store model by someone else** has to be in the place: insert it in Studio, put it in `ServerStorage.RoadRageCarModelSources`, name it like the body style or the car id, and save the place. The loader treats it like any other source. Add an entry in `CarModels.luau` only if it needs help (`yaw` when it faces the wrong way, `paint` to name its panels, `drop` to leave parts out, `keepColors` for a model that is one textured mesh). Before using one, check that it names no real car brand and that its listing allows use in a game.
- **Models made for us** (an artist's, or Claude's own) follow the part names of the "Car model artist brief" doc (2026-12-07): `Body...` for paint, `Accent_...`, `Glass`, `Rim_...`, `Tire_...`, `Headlight`, `BrakeLight`, `Blinker...`, `Chrome_...`, `Trim_...`, `White_...` (fixed white, such as whitewalls and race roundels), `Seat_...` (seat leather, a fixed dark brown), `Red_...` and `Tan_...` (a fixed red and a wafer tan) and `Glow_...` (neon in the car's accent colour). `_Prop_` in a name (`Glow_Prop_TaxiSign`, `Accent_Prop_Stripes`) marks what makes the collection's car special, and NPC traffic cars, which wear these models too, leave those parts off (CarBody `props = false`), so the traffic stays plain. Landon imports the files with Studio's importer (File > Import 3D, several files at once, default settings, so the meshes belong to his account), puts the models in `ServerStorage.RoadRageCarModelSources` (each one is already named after its body style) and saves the place. No entry in `CarModels.luau` is needed: a model there with a part named `Body` and wheels named `Tire_...` or `Rim_...` is read with `CarModels.BriefRoles` by itself, and the loader gives glass, tyres, trim and lamps the look of a part-built car's (`CarBody.styleRole`), so nothing is fixed by hand. A model placed under a body that has a Roblox asset (Super, Taxi) replaces the asset. A body with no wheels can't be recognised by its tyres, so Hover has a line (`Hover = { roles = BRIEF, lift = 0.3 }`). Add an entry only to correct one, for example `Hyper = { yaw = 180 }` if a car faces backwards; for a body with an asset the correction goes in that line's `placed` table (`Super = { asset = ..., placed = { yaw = 180 } }`), so the asset stays the fallback.
- **Claude's meshes (2026-12-07, Landon chose "Claude models every car"):** all 44 bodies in the brief's order, built with Blender's Python module in `tools/car-mesh` (its README says how). Wave 1 is the 9 bodies that carry every Legendary and the game-pass candidates: Hyper, Track, Super, Grand, LuxSuv, Limo, Widebody, Finner and Armored, 26 to 34 parts and 16.8k to 19.5k triangles each. The FBX files are in the project files (`car-models/wave1/`). Wave 2 is the 10 Epic bodies plus Muscle from wave 3: Roadster, Drift, Hover, Taxi, Hatch, Hotrod, Blown, Rocket, FireTruck, SixWheel and Muscle, 14 to 42 parts and 8.8k to 13.9k triangles each (Taxi, Hatch and Muscle are traffic bodies too, so they are kept lighter), in `car-models/wave2/`. Wave 3 is the other 9 Rare bodies: Pickup, Coupe, Rig, Cruiser, Tow, Monster, Mixer, Plow and IceCream, 25 to 60 parts and 7.6k to 9.0k triangles each, in `car-models/wave3/` (Pickup, Coupe and Rig are traffic bodies; placed Pickup and Coupe models replace the Roblox assets; Monster has a `CarModels` line that sizes it by length, because its tyres stand far outside the body). Wave 4 is the last 15, the Common and Uncommon bodies: Wagon, Buggy, Kei, Pod, Bus, Offroad, Derby, Ambulance, Camper, Dump, Van, Garbage, Bubble, Trike and Tractor, 20 to 51 parts and 3.7k to 6.0k triangles each, in `car-models/wave4/` (Wagon, Bus and Van are traffic bodies: NPC wagons leave the surfboards off and NPC vans and buses are plain). All 44 are in one zip, `car-models/car-models-all-44.zip`. None of them seen in Studio yet.
- **What stays part-built** until a model is in the place: every body without one. Today that is all of them except the eight Roblox vehicles above; all 44 switch to Claude's meshes as soon as their files are imported.
- **Switch:** `Config.Collection.Models.Enabled = false` puts every car back on its part-built body.

## Add or change a car

- **A new car on an existing body:** add a row to `src/shared/CarCatalog.luau` (id, label, body, set, rarity, colours, finish, speed, hp). Its rarity puts it in the crates and prices it. Adding a car changes the per-car odds of its rarity, which the book recalculates. Keep ids stable after release.
- **A new body:** write it in `tools/car-preview/designs.js` (or `designs-expansion.js`, which gets the shared builders and detail helpers such as `spokes`, `lampCluster` and `rbox`), add it to `designs` in designs.js or to the table designs-expansion.js returns, run the build and the preview. Body names must be unique; the build stops on a duplicate.
- **Numbers** (crate odds, playtime crates, prices, deals, challenges, streak, spotting, set bonus, rarity points) are in `Config.Collection`.

## Saving

One record per player in DataStore `RoadRage_Garage_v1` (a separate store in Studio): playtime, owned cars, equipped car, counters, unopened crates, crate purchase ids, challenge progress, spotted cars, paid set rewards and the streak. It is written with `UpdateAsync` and retries, every 60 seconds (10 seconds after a change) and on leave and shutdown.

- Playtime, counters and earned crates are credited per server visit, and the owned and spotted lists only grow, so two servers holding the same player for a moment cannot lose or double anything.
- Opening a crate and recording a crate purchase each happen inside one `UpdateAsync` on the stored record, so a crate cannot be opened twice from two servers and a receipt is granted once.
- The daily check-in happens inside the load's `UpdateAsync`, so it counts once per day. The streak cash has its own marker (`streak.paid`), saved right after the cash is handed over.
- If the host's wallet did not load, the garage loads read-only for that visit: nothing is counted, paid, sold or opened. A save that fails to load gives a session-only garage that is never written back.
- In Studio without API access the record lives in memory, so crates and challenges can be play-tested; nothing is saved.
- Cash stays in the host's wallet (or the merged one): the garage asks the host to pay rewards through `Garage.Reward`. If the server dies between a crate being opened and its duplicate cash being paid, that cash is lost.

`src/server/Services/GarageLedger.luau` holds the save rules as pure functions; `luau tests/garage-ledger.luau` checks them.

## What changed in the host scripts

- `ServerScriptService.RoadRage`: buying a collection car with cash (`Garage.priceFor` / `Garage.purchased`), one `garage` action that forwards the book's requests (`Garage.request`: open a crate, buy a crate, check a pass), the plate (`Garage.decorate` after `CarRig.attach`), paying collection rewards and showing its notices (`Garage.Reward`, `Garage.Notice`), the set bonus on driving cash (`Garage.drivePay`), the name tag's height over tall bodies (`CarBody.tagHeight`), and telling the garage whether the wallet loaded (`Garage.load(p, joinedAt, walletOk)`).
- `StarterPlayerScripts.RoadRageClient`: GARAGE opens the collection book directly, the book's requests are passed to the server, and a notice is also handed to the book (`garage.notice`), which shows it over its own pages (the normal toast is drawn underneath the open book). Notices that arrive while the party lobby has the HUD switched off (the streak message at join) wait and show when the HUD is back.

## Check in Studio

1. Press Play and open GARAGE: tabs CARS, CRATES and CHALLENGES. CARS shows twelve set sections plus Originals (no Showroom Exclusives until one of its cars has a pass id), with today's deals on top.
2. On a new save (or with the Player attribute `RoadRageTutorialReset`), finish the tutorial cards: "🎓 Tutorial done: a free Commuter Crate" appears. Skipping gives none, and a second finish on the same save gives none. It needs a real save: in Studio, turn on API access to DataStores first, or it is never given (temporary data). The CRATES tab says "Free Commuter Crate today: finish all 4 daily challenges (n of 4 done)". Open it on the CRATES tab and watch the delivery (silhouette, the light climbing to the car's rarity, the reveal, the papers; a tap skips); DRIVE IT respawns you in the car with a plate over it.
3. On CRATES, tap DETAILS on each tier: every car is listed with its percent and each sheet adds up to 100%. Cars you own say "cash", and the top line gives your own odds.
4. Tap GET on the Turbo crate, then TEST BUY (Studio only) and open it. Open several at once and check a car you already own arrives as a COPY with its own condition.
5. On CHALLENGES, honk until a honk challenge finishes (if one is active today) and check the reward arrives.
6. Give yourself cash and buy a car on CARS: two taps, cash goes down, the card turns owned.
7. With two players (Test → Start, 2 players): one of them must drive a collection car (the five original cars are never spotted), so open a crate and DRIVE IT first. Park side by side for 4 seconds for the "Spotted" toast on the other player's screen, and open a crate so the other player sees the pull over your car.
8. Tap GET then BUY on a crate that isn't on sale, or buy a car you can't afford: the message shows inside the book, over the page.
9. Look at an Epic or Legendary: underglow, sparkles, the gold and chrome finishes.
10. Saving needs API access: Game Settings → Security → Enable Studio Access to API Services. Rejoin and check cars, crates, challenge progress and the streak are still there.
11. Real Robux crates and game passes need a published place with real product and pass ids.

## Original cars and the lobby (2026-12-04)
- The five original Road_Rage_V2 cars sit on the dealership curve: `Config.Collection.OriginalPrices` wins over the host's `RoadRageConfig.Cars[id].price` (Rust Bucket free, Toddler $1,000, Road Bully $2,000, Tank $4,000, Menace $8,000). `CarCatalog.originalPrice` is asked by both the host's `buyCar` and the book. Players keep originals they already own.
- The party lobby's 🚗 GARAGE button opens the book over your bay: the host HUD script makes `Players.LocalPlayer.RoadRageOpenGarage` (a BindableEvent), and `LobbyController` re-enables the `RoadRageGarage` ScreenGui and hides its own screen until the book closes.

## Two currencies (2026-12-04, Landon)
- **💵 Cash** is the car currency: dealership cars, the original cars and crates. It comes from Robux cash packs (`Config.Economy.CashPacks`) or slowly: challenges, the streak calendar, sets, duplicates and spotting. Playtime itself pays only Bolts (`Config.JamPay.HardCash = 0`). Everyone starts with `Economy.Bolts.StarterCash` ($1,000).
- **🔩 Bolts** (`Config.Economy.Bolts`) are the item currency: jam pay, the host's driving pay, the honk chorus, jam buddies and the carpool pay Bolts, and Bolts buy sabotage items (their `cashPrice`) and customization. Bolts never buy cars or crates.
- **Crates for cash** (`cashPrice` on a tier): Rush Hour $400, Turbo $1,000, Gold $2,500. Cash can be bought with Robux, so these are paid random items: the BUY button is only in the odds sheet, and PolicyService-restricted accounts can't buy (they still open the Rush Hour crates they earn). `GarageService` takes the cash through the host's `Garage.setWallet` hooks and refunds it if the crate can't be saved.
- **Switching over:** a save from before the split moves its whole cash balance into Bolts once (`boltsSplit` in `RoadRage_Player_v1`) and gets the starter cash. `Bolts.Enabled = false` is the rollback (one wallet again; Bolts already split stay in the save, unused).

