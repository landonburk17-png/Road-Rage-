# Car collection

Collecting cars is the reason to come back. The jam, chat matching, rage and sabotage stay as they are; the collection sits on top and gives every session a goal. Open **GARAGE** on the driving dock to see the collection book.

**Pillars:** *Every rival is a frenemy* (the rare car beside you is one you want, and spotting it fills your book) and *Clip-able in 10 seconds*. **The clip:** a gold Legendary with underglow rolls up window to window in the jam, the "👀 Spotted" toast fires, and the other player's book flips a silhouette into the real car.

Switch: `Config.Collection.Enabled` (on by default). Off leaves the six playtime cars and nothing else.

## The cars

24 cars in 6 sets of 4. Rarity sets the plate colour, the collection score and the road effects: Epic cars have a neon underglow, Legendary cars add a light and sparkles.

| Set | Car | Rarity | How it is earned |
|---|---|---|---|
| Rush Hour Regulars | Night Cab | Common | 10 minutes of playtime |
| | Parcel Rocket | Common | 20 minutes |
| | Beige Bean | Common | $1,500 cash |
| | Short Bus | Uncommon | Finish 3 commutes |
| Weekend Warriors | Sand Flea | Common | 3 minutes |
| | Coastliner | Uncommon | 30 minutes |
| | Trailbreaker | Uncommon | 45 minutes |
| | Mud King | Rare | Daily lot, $9,000 |
| Working Stiffs | Haul Boss | Uncommon | $3,500 cash |
| | Sweet Tooth | Rare | Meet 15 chat partners (🔍 Looking to chat; a partner counts once per visit) |
| | Tow Rage | Rare | Daily lot, $9,500 |
| | Long Story | Epic | Daily lot, $20,000 |
| Street Legends | Slipstream GT | Rare | 60 minutes |
| | Brawler | Rare | $7,500 cash |
| | Flatline | Epic | Daily lot, $18,000 |
| | Apex R | Legendary | 10 hours of playtime |
| Road Ragers | Demo Derby | Uncommon | Land 5 sabotages |
| | Air Horn | Rare | Honk 1,000 times |
| | Grudge | Epic | Land 40 sabotages |
| | Rage Rocket | Epic | 7-day login streak |
| Golden Hour | Gold Rush | Epic | Spot 12 different cars |
| | Chrome Bean | Epic | Complete 2 sets |
| | Sun King | Legendary | Complete 4 sets |
| | Gridlock King | Legendary | Own 20 cars |

The host's five original cars (Rust Bucket, Toddler, Road Bully, Menace, Tank) stay in the book under **Originals** and are bought with cash as before.

## Why players come back

- **Daily streak.** The first join of each UTC day pays cash ($150 rising to $1,000 on day 7, then repeating) and counts toward the Rage Rocket. Missing one day keeps the streak (`Streak.GraceDays`).
- **The daily lot.** Four cars are only sold at the lot, which stocks two of them per day, the first at 25% off. It is the same for everyone and changes at 00:00 UTC, so "is the Flatline in today?" is a reason to open the game.
- **Car spotting.** Stay within 45 studs of another player's collection car for 4 seconds and it is added to your book, with a one-time cash reward ($25 Common to $600 Legendary). Cars you have neither spotted nor can buy today are silhouettes named "???". Twelve spots earn the Gold Rush.
- **Sets.** Finishing a set pays $2,500 once and adds 5% to driving cash for good (30% at most).
- **Long goals.** Apex R (10 hours), Grudge (40 sabotages), Sun King and Gridlock King take weeks.

## Showing off

Cars are seen window to window in the jam, so the collection is visible there: a plate over every car shows its name in the rarity colour and the driver's collection score (★), Epic and Legendary cars glow, an Epic or Legendary unlock is announced to the server, and every unlock opens a "NEW CAR" reveal with a spinning model.

## Fairness

- Every car has a free path. Nothing is random: the lot is fixed per day and shown with its price, and there are no crates.
- `passId` on a catalog row sells that one named car as a game pass (no pass is configured yet). A pass never replaces the free path. Pass cars are never written to the save: ownership is asked from Roblox on every visit (`GetPassOwnershipAsync`), so a free trial or a refunded pass gives the car only while Roblox says the pass is active. A trial car does not count toward sets or collection size.
- Cars differ in speed and HP the way the originals already do; the jam itself is not a race, and no Legendary is the best at everything.
- Only the server grants cars: by its own clock and counters, by MarketplaceService for passes, and for cash after the host script has taken the money. The client sends a car id and nothing else.

## How the cars look, and what code can and cannot do

Each body is built from Roblox parts (boxes, wedges, cylinders, balls): 20 body styles of 60 to 90 parts each, shared by the 24 cars through paint, accent and finish. They read as chunky, toy-like low-poly cars.

- **Designing without Studio.** `tools/car-preview/designs.js` is the source for every body. `node tools/car-preview/build.js` writes `src/shared/CarBlueprints.luau`; `node tools/car-preview/preview.js` renders every catalog car to `tools/car-preview/out/sheet-N.png` (setup once: `cd tools/car-preview && npm install --ignore-scripts`). The preview shows shape and colour. It does not show Roblox lighting, reflections or neon glow.
- **What parts cannot do:** curved panels, real wheel arches, decals and smooth reflections. Finishes (Gloss, Metallic, Pearl, Chrome, Gold) are `Reflectance` values on SmoothPlastic in `CarBody.luau` and need a look in Studio.
- **The next step up** is real meshes. `CarBody.build` is the only place that makes a body, so a catalog row could point at a mesh model instead of a blueprint without touching the collection. Meshes live in the place file, not in this repo, so that step needs Studio open.

## Add or change a car

- **A new car on an existing body:** add a row to `src/shared/CarCatalog.luau` (id, label, body, set, rarity, colours, finish, speed, hp, and one unlock rule). Keep ids stable after release: owners keep a car when its rule changes.
- **A new body:** write it in `tools/car-preview/designs.js`, add it to `designs`, run the build and the preview.
- **Numbers** (rarity points, streak cash, lot size and discount, spotting range and rewards, set bonus) are in `Config.Collection`.

## Saving

One record per player in DataStore `RoadRage_Garage_v1` (a separate store in Studio): playtime, owned cars, equipped car, stat counters, spotted cars, paid set rewards and the streak. It is written with `UpdateAsync` and retries, every 60 seconds (10 seconds after a change) and on leave and shutdown. Playtime and counters are credited per server visit, and the owned and spotted lists only grow, so two servers holding the same player for a moment cannot lose or double anything. The daily check-in happens inside the load's `UpdateAsync`, so it counts once per day. The streak cash has its own marker (`streak.paid`), saved right after the cash is handed over, so a player who leaves mid-load is paid on the next join instead of losing the day. If the host's wallet did not load, the garage loads read-only for that visit: no streak day is spent and no reward goes to a wallet that won't be saved. A save that fails to load gives a session-only garage that is never written back. Cash stays in the host's wallet (or the merged one): the garage asks the host to pay rewards through `Garage.Reward`.

`src/server/Services/GarageLedger.luau` holds the save rules as pure functions; `luau tests/garage-ledger.luau` checks them.

## What changed in the host scripts

- `ServerScriptService.RoadRage`: buying a collection car with cash (`Garage.priceFor` / `Garage.purchased`), the plate (`Garage.decorate` after `CarRig.attach`), paying collection rewards and showing its notices (`Garage.Reward`, `Garage.Notice`), the set bonus on driving cash (`Garage.drivePay`), the name tag's height over tall bodies (`CarBody.tagHeight`), and telling the garage whether the wallet loaded (`Garage.load(p, joinedAt, walletOk)`).
- `StarterPlayerScripts.RoadRageClient`: GARAGE opens the collection book directly.

## Check in Studio

1. Press Play and open GARAGE: six set sections plus Originals, thumbnails fill in, silhouettes for unseen cars, today's lot on top.
2. Stay three minutes: the Sand Flea reveal pops up. DRIVE IT respawns you in it with a plate over the car.
3. Buy the Beige Bean ($1,500): two taps, cash goes down, the card turns owned.
4. With two players (Test → Start, 2 players): park side by side for 4 seconds and check the "Spotted" toast and the card revealing.
5. Look at an Epic or Legendary (temporarily give a car `minutes = 0`): underglow, sparkles, the gold and chrome finishes.
6. Daily streak and saving need API access: Game Settings → Security → Enable Studio Access to API Services. Rejoin and check the car, counters and streak are still there.
7. Game passes need a published test place with a real pass id.
