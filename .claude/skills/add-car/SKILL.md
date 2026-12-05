---
name: add-car
description: Add a car to Rush Hour Rage's car collection (the GARAGE book, crates and the cash dealership). Covers a CarCatalog row on an existing body, a brand-new part-built body designed in tools/car-preview (built into CarBlueprints and checked in PNG renders), a new set, game-pass exclusive cars, and changing an existing car's stats, rarity, colours or look. Use whenever the user wants a new car, truck, bus or other vehicle in the collection, a new car set or body style, more crate cars, or to rebalance or restyle cars, even when they only describe a vehicle idea ("a hot dog truck with a giant sausage on the roof").
---

# Add a car

A car is a row in `src/shared/CarCatalog.luau` that points at a body in `src/shared/CarBlueprints.luau`.
The full design is in `docs/GARAGE.md`. Read its "The cars" and "Add or change a car" sections
first. Then follow these steps in order. Work on a branch and open a pull request (CLAUDE.md).

## 1. Pitch it

Answer these in a few lines before writing anything:

- **Name and look.** Labels are short puns about traffic, jobs or the car itself ("Trash Talk",
  "Speed Trap", "Dumpster Fire"). The label has to fit on the plate over the car.
- **Set and rarity.** Which set it joins and why. Rarity sets the crate odds, the dealership price,
  the plate colour, the collection score and the road effects (Epic cars get underglow,
  Legendary cars add a light and sparkles).
- **The clip.** CLAUDE.md asks every feature for one. For a car it's usually the crate reveal
  climbing to its rarity, or the car being seen window to window in the jam.

If the user named any of these, use theirs. Otherwise choose them yourself and say what you chose.
Don't stop to ask.

## 2. See where it fits

```bash
node .claude/skills/add-car/scripts/catalog-report.js
```

The script reads the catalog, the blueprints and Config, and prints:

- every set with its cars
- the speed and HP range of each rarity
- the per-car crate odds
- every body's size and part count
- the totals the docs quote

It also runs the checks CarCatalog runs with `assert` at startup. Those checks matter: if one
fails in Studio, the whole add-on stops loading, and `luau-check` can't catch it. Add car ids or
body names as arguments to see their details.

Use it to choose a body and numbers that fit:

- **Reuse a body if you can.** Many cars share one: Night Cab and Gold Rush are both `Taxi`, told
  apart by paint, accent and finish. Design a new body only when the car needs a shape no body has
  (a different silhouette, not just a recolour).
- **Speed and HP follow the rarity bands and a trade-off.** Fast cars are fragile (speed around
  100, HP 70 to 120). Heavy vehicles are slow and tough (speed 52 to 72, HP 220 to 400).
  - A crate car's speed stays at 105 or below. Tuning can raise any crate car to
    `Config.Customize.SpeedCap` (106), and game-pass cars start at 108, so a pass car always stays
    the fastest car in the game.
  - A game-pass car is `Legendary`, has `passOnly = true` and a speed of 108 to 112.

## 3. Write the catalog row

Add the row inside its set's block in `rows`. The order of the rows is the order of the book.

```lua
{ id = "HotDogger", label = "Hot Dogger", body = "FoodTruck", set = "Working", rarity = "Rare", finish = "Gloss", speed = 64, hp = 190,
	color = rgb(220, 60, 40), accent = rgb(255, 210, 60) },
```

- **`id`**: PascalCase, and permanent. Players' collections (`RoadRage_Garage_v1`) and their
  customization (`RoadRage_Mods_v1`) are saved by id, so renaming one takes the car away from
  everyone who owns it. Change `label` instead, and never reuse an id.
- **`color` / `accent`**: paint and trim. The accent also colours hubs, calipers and the Epic and
  Legendary underglow. A dark accent (every channel below 128) makes the underglow use the paint
  colour instead. Choose a pair that still contrasts in the preview.
- **`finish`**: optional. `Matte`, `Gloss` (the default), `Metallic`, `Pearl`, `Chrome` or `Gold`.
  Chrome, Gold and Pearl are mostly used on Epic and Legendary cars, so they look special.
- **`price`**: only to override the rarity price in `Config.Collection.Dealership`. Usually leave it
  out.
- **Game-pass exclusives**: `passOnly = true`, no price, and no `passId` until Landon creates the pass.
  Without a pass id the car is a candidate: the preview draws it and the game leaves it out. Never
  create a game pass or developer product yourself.
- **`minutes` and `launch`**: only for the switched-off garage. Leave them out of new cars.

## 4. A new body (only if step 2 said so)

Bodies are JavaScript in `tools/car-preview`, so a cloud session can render them without Studio.
Never edit `CarBlueprints.luau` by hand: it's generated.

1. **Write it in `tools/car-preview/designs-expansion.js`.** Start by copying the closest existing
   body function. That file has the shared builders (`sedan`, `van`, `truck`, `axle`, `pillar`,
   `headlamps`) and the detail helpers (`spokes`, `wheels`, `rbox`, `lampCluster`, `tailCluster`,
   `lightbar`, `cockpit`, `fender`, `hazard`, `dressSedan`, `dressVan`, `dressTruck`). Add the body
   to the table the file returns. Body names are unique PascalCase; the build stops on a duplicate.
2. **Conventions.** These are written at the top of `designs.js`:
   - -Z is the nose, +Y is up, sizes are in studs.
   - y = 0 is the chassis centre and `GROUND` (-0.93) is the road. Tyres touch `GROUND`.
   - Shapes are `Box`, `Wedge`, `Cyl` (along X) and `Ball`. A `mirror` row is built twice.
3. **Roles.** Give every part a role from this list, because CarBody and CarMods colour and repaint
   parts by role: `paint`, `accent`, `glow`, `glass`, `dark`, `chrome`, `light`, `tail`, `tire`,
   `rim`, `white`, `amber`, `red`, `seat`, `cone`.
   - An unknown role shows as magenta in the preview.
   - Head and tail lamps need the `light` and `tail` roles, because CarFxController finds a car's
     brake lights by role.
4. **Size.** Keep the footprint within the range the report prints for similar vehicles: about
   4.1 to 6 studs wide and 5.6 to 12.6 long. The footprint is the collision box the host's CarRig
   drives in the jam.
5. **Part count.** Each part is an Instance on every player's screen, for every car on the road.
   Existing bodies use 38 to 178 parts (mirrored rows count twice), and most use 110 to 155. Stay
   under about 160 unless the user wants a showpiece.
6. **Build and look.** Run these:

   ```bash
   node tools/car-preview/build.js
   ```

   ```bash
   node tools/car-preview/preview.js <CarId> <BodyName>
   ```

   Setup once: `cd tools/car-preview && npm install --ignore-scripts`. Then open the PNGs in
   `tools/car-preview/out/` with Read. Each car gets a front-three-quarter view and a
   rear-three-quarter view. Repeat until all of these are true:
   - The wheels sit on the ground and nothing floats or pokes through.
   - Lamps are on the right ends.
   - It has windows.
   - Nothing is magenta.
   - The vehicle is recognisable at thumbnail size.

   Tell the user the preview shows shape and colour only, not Roblox lighting, reflections or neon.
7. **Seats.** Add the body to `Config.Ride.SeatsByBody`: 2 for two-seaters, 1 for a tractor-like
   single seat, 3 for single-cab trucks, 4 for the rest. An unlisted body seats 4, so ride-along
   would put four people in a two-seater.
8. **Leave these alone unless asked:**
   - `TrafficBodies`: a rare collection body must stay rare on the road.
   - `CarModels`: real mesh models. Only Roblox-made assets or models placed in Studio, and those
     need Studio.

## 5. A new set (only if the car starts one)

- Add `{ id = ..., label = ... }` to `sets` in CarCatalog. The id is permanent, like a car id.
  Existing sets hold 4 or 6 cars and usually climb from Common towards Legendary. A one-car set is
  a cheap set reward, so add enough cars to make it a real collection.
- Each crate set adds `Config.Collection.SetDriveBonus` (5%) to the driving-pay bonus. Raise
  `Config.Collection.MaxDriveBonus` by the same amount, or the book promises a bonus the cap
  swallows. The report warns about this.
- Game-pass cars never count toward sets, so a pass-only set doesn't raise the cap.

## 6. Odds and fairness

Every car of a rarity is equally likely, so a new car lowers the odds of every other car of its
rarity, in every crate that includes that rarity. Crates bought with Robux or cash are paid random
items: the book recalculates and shows the new odds by itself, so there is nothing to edit.
Still, put the old and new per-car odds from the report in the PR description. Every crate car
must keep a free path (free crates and the dealership). Only `passOnly` cars are excluded.

## 7. Docs

Run the report again and copy its totals into every place that quotes them:

- `docs/GARAGE.md`:
  - the set table and the counts line ("N cars in M sets", "That is X Common, ...")
  - the body-style count and the "What stays part-built" list, if you added a body
  - the `MaxDriveBonus` sentence, if you added a set
  - the example Commuter odds, if a count changed
- the car count in `README.md` and in `CLAUDE.md` ("54 cars in 11 sets")
- the collection row of the Status table in `docs/GAME_DESIGN.md`

The knowledge pack in `claude-ai-project/knowledge/` is generated. Don't edit it. Tell the user
it's stale until they rerun `tools/build-knowledge-pack.ps1`.

## 8. Verify

1. Run the report. It must end with `0 error(s), 0 warning(s)`, apart from warnings you
   explain.
2. Run the Luau checker (setup once: `cd tools/luau-check && npm install --ignore-scripts`):

   ```bash
   node tools/luau-check/check.js src host
   ```
3. Run the `luau-reviewer` subagent on the change.
4. Run `/playtest` if Studio is connected. A cloud session can't, so say what wasn't tested and give
   the user this list to check in Studio:
   - Open GARAGE and find the car in its set.
   - On the CRATES tab, open DETAILS on every tier: each sheet adds up to 100%.
   - Give yourself cash, buy the car and DRIVE IT. Check the plate, the name-tag height and the
     finish in real lighting (underglow and sparkles for Epic and Legendary).
   - For a new body, ride along with a second player and check the seat count.

`git status` must show no change to `CarBlueprints.luau` unless you changed a design. The build
is deterministic, so any other change means someone edited the file by hand.
