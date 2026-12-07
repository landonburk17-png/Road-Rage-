# Car meshes (Claude's models of the collection's cars)

Real mesh car bodies made in a cloud session with Blender's Python module, to the "Car model artist
brief" doc (style, part names, triangle budgets, the 44-body order). Landon chose on 2026-12-07 that
Claude models every car, wave by wave, starting with the bodies that carry the Legendaries and the
game-pass candidates.

| File | Job |
|---|---|
| `kit.py` | The shared toolkit: lofted body shell (11-point cross-sections, end caps, wheel arches, regions that become parts), wheels in eight styles, lamps, wings, pods, mirrors, decals, the part naming, the face check and the export. Its header explains the shell's control points. |
| `bodies/<Body>.py` | One body each, `build(k)`. Sizes and wheel positions come from the body's part-built blueprint (`src/shared/CarBlueprints.luau`), so the mesh car keeps the stance and footprint players know. |
| `make.py` | `python3 make.py <Body> [views] [samples]` builds one body and writes `out/<Body>.fbx` (for Studio), `.glb`, `.blend` and renders (`front,rear,side,top,chase,nose`, or `none`), plus `<Body>_sheet.jpg`. |

Setup once: `pip install bpy` (Blender 5.3 as a module; renders use Cycles on the CPU, about 15 s each).
`out/` is not committed: rebuild it, or take the delivered files from the project files
(`car-models/wave1/`).

## Rules every body follows

- **Part names are the brief's** (`CarModels.BriefRoles` reads them in game): `Body...` (paint),
  `Accent_...`, `Glass...`, `Rim_<wheel>`, `Tire_<wheel>`, `Headlight...`, `BrakeLight...`, `Blinker...`,
  `Chrome_...`, `Trim_...` (dark), `White_...` (fixed white) and `Glow_...` (neon in the car's accent).
  A model with a part `Body` and parts `Tire_...` needs no `CarModels` entry.
- **Triangle budget** by rarity, from the brief: Legendary and game-pass bodies stay under 20,000
  triangles in all; `make.py` prints `PARTS n TRIS n`.
- **Every face faces outward.** Roblox draws only the front of a mesh face, while Cycles draws both,
  so the renders can't show a part that is inside out. `Kit.orient()` (run by `finish`) fixes every
  part but the shell, and `make.py` prints `[kit] warning: <part> faces away...` for anything left.
  A thin sheet seen from both sides has to be a solid (`lathe(..., closed=True)`, boxes, pods).
- **Export:** scene units None and "FBX Unit Scale" (Roblox's Blender guide), so 1 unit is 1 stud with
  the importer's default Scale Unit; the nose is +Y in Blender and -Z (Roblox's front) in the file.
- No real brands, badges or text.

## Getting a body into the game

1. In Studio: File > Import 3D, pick the FBX files (several at once is fine), keep the default
   settings, Import. Each model arrives in the Workspace named after its body style.
2. Move the models into `ServerStorage.RoadRageCarModelSources` and save the place.
3. Play. `Services/CarModelLoader` finds them, turns them nose-forward, scales them to the car's
   collision box and styles the parts by name; every car on that body takes its own paint. A model that
   fails a check prints a `[RoadRage]` warning and the car keeps its part-built body.
