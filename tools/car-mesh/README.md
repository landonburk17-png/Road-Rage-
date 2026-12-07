# Car meshes (Claude's models of the collection's cars)

Real mesh car bodies made in a cloud session with Blender's Python module, to the "Car model artist
brief" doc (style, part names, triangle budgets, the 44-body order). Landon chose on 2026-12-07 that
Claude models every car, wave by wave, starting with the bodies that carry the Legendaries and the
game-pass candidates.

| File | Job |
|---|---|
| `kit.py` | The shared toolkit: lofted body shell (11-point cross-sections, end caps, wheel arches, regions that become parts), wheels in eight styles, lamps, wings, pods, mirrors, tubes (`tube`: roll bars, exhausts, ladders), decals that hug the shell (`decal` on the sides, `decal_top` on the hood and roof: stripes, flames, checkers), bands round the nose or tail (`wrap`: bumpers), the part naming, the face check and the export. Its header explains the shell's control points. |
| `bodies/<Body>.py` | One body each, `build(k)`. Sizes and wheel positions come from the body's part-built blueprint (`src/shared/CarBlueprints.luau`), so the mesh car keeps the stance and footprint players know. |
| `make.py` | `python3 make.py <Body> [views] [samples]` builds one body and writes `out/<Body>.fbx` (for Studio), `.glb`, `.blend` and renders (`front,rear,side,top,chase,nose`, or `none`), plus `<Body>_sheet.jpg`. |

Setup once: `pip install bpy` (Blender 5.3 as a module; renders use Cycles on the CPU, about 15 s each).
`out/` is not committed: rebuild it, or take the delivered files from the project files
(`car-models/wave1/` to `wave4/`, all 44 in `car-models/car-models-all-44.zip`).

## Rules every body follows

- **Part names are the brief's** (`CarModels.BriefRoles` reads them in game): `Body...` (paint),
  `Accent_...`, `Glass...`, `Rim_<wheel>`, `Tire_<wheel>`, `Headlight...`, `BrakeLight...`, `Blinker...`,
  `Chrome_...`, `Trim_...` (dark), `White_...` (fixed white), `Seat_...` (leather), `Red_...` and `Tan_...`
  (fixed red and wafer tan) and `Glow_...` (neon in the car's accent). A model with a part `Body` and parts `Tire_...` needs no `CarModels` entry; a body
  with no wheels (Hover) has one, because it can't be recognised by its tyres, and so does one the
  footprint rule would size wrong (Monster's tyres stand far outside its body: `fit` sizes it by length).
- **`_Prop_` marks a part traffic cars leave off** (`Glow_Prop_TaxiSign`, `Accent_Prop_Stripes`): NPCs wear
  the traffic bodies' meshes (Hatch, Taxi, Wagon, Coupe, Muscle, Rig, Bus, Pickup, Van), and the sign
  or stripes are what make the collection's car special.
- **Triangle budget** by the rarest car on the body, from the brief: Legendary and game-pass 12k to 20k,
  Epic 8k to 14k, Rare 5k to 9k, Common and Uncommon 3k to 6k; traffic bodies stay at the low end
  (fewer shell stations and samples, `wheels(segs=16)`). `make.py` prints `PARTS n TRIS n`.
- **Every face faces outward.** Roblox draws only the front of a mesh face, while Cycles draws both,
  so the renders can't show a part that is inside out. `Kit.orient()` (run by `finish`) fixes every
  part but the shell, and `make.py` prints `[kit] warning: <part> faces away...` for anything left.
  A thin sheet seen from both sides has to be a solid (`lathe(..., closed=True)`, boxes, pods). Decals
  are flipped face by face to point away from the shell, and `orient` leaves them alone.
- **Export:** scene units None and "FBX Unit Scale" (Roblox's Blender guide), so 1 unit is 1 stud with
  the importer's default Scale Unit; the nose is +Y in Blender and -Z (Roblox's front) in the file.
- No real brands or badges; words only when generic (the taxi sign's TAXI).

## Pieces and tricks worth reusing

- **Cheap rarities** (Common and Uncommon, 3k to 6k): `wheels(..., lite=True, segs=12 to 14)` drops the
  hub and brake disc behind a disc, hubcap or steel wheel and plainer tyre walls; `shell(...,
  arch_verts=24, cap_steps=(2, 1), stations=6 to 9, samples=[1, ...])` keeps the shell near 1k triangles.
- **Shared body pieces:** `IceCream.van_profile` / `van_regions` (the van shell: Van, and Ambulance's cab with
  `y_front`, for a cab ahead of a separate box), `Pickup.py`'s front, cab and rear (Tow, Monster),
  `Plow.py`'s cab, dump body and chassis with switches (Dump), `Offroad.lugs` (tread blocks, Buggy),
  `Bubble.bumper` (curved chrome bars, Trike), `Pod.blade` (curved light strips), `Taxi.prisms` (raised
  letters and numbers).
- **A spare wheel:** build it with `k.wheel(tag, wh, 0, ...)` at the origin, turn it and apply the
  transform, then rename its parts (`Tire_Spare`, `Rim_Spare`); the kit reads only the blueprint's own
  wheels, so a spare never counts as one.
- **Decals on a curved side:** keep each outline convex (split a "7" or a "1" into convex pieces), or the
  face fill crosses the outline; numbers read mirrored on one side unless the outline is flipped per side.
- **Concave flat parts** (a hopper cheek with an arch cut out): extrude the outline, then a TRIANGULATE
  modifier (`min_vertices=5`) before export, so the importer doesn't guess the fill.
- **A centred wheel** (the Trike's) gets no arch from `cut_arches`: the body file cuts its own well.
- Bubble's `Rim_FL` / `Rim_RL` warn about 3% of their area: faces hidden under the hubcap dome, checked
  and harmless.

## Getting a body into the game

1. In Studio: File > Import 3D, pick the FBX files (several at once is fine), keep the default
   settings, Import. Each model arrives in the Workspace named after its body style.
2. Move the models into `ServerStorage.RoadRageCarModelSources` and save the place.
3. Play. `Services/CarModelLoader` finds them, turns them nose-forward, scales them to the car's
   collision box and styles the parts by name; every car on that body takes its own paint. A model that
   fails a check prints a `[RoadRage]` warning and the car keeps its part-built body.
