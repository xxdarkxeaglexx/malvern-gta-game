# Malvern Prototype v2 — Godot 4.3 (playable)

Open-world crime-game prototype: a drivable + walkable 5 × 5 km chunk of real
Malvern, AR geography. Godot 4.3, Mobile/Compatibility renderer
(`gl_compatibility`), no textures, one directional light, shadows off.

## How to open

- **Godot 4.3** (exact binary used here:
  `Godot_v4.3-stable_linux.x86_64`, 4.3.stable.official.77dcf97d8).
  Open this folder as the project, or run it headless:
  `Godot_v4.3-stable_linux.x86_64 --headless --path .`
- **Web build:** `web-export/index.html` (single-threaded export, so it runs
  from plain static hosting — no special COOP/COEP headers needed). Serve the
  whole `web-export/` folder, e.g. `python3 -m http.server` inside it, then
  open `http://localhost:8000/index.html`. Do not open the file directly
  with `file://` — the `.wasm` will not load.
- **Android:** no Gradle build was attempted. The web export is the playable
  form for now; the touch controls below are the Android control scheme and
  work in any touch browser.

## Graphics chunk 1 (2026-11-24, live)
Characters first: police onto the shared MultiMesh rig (15 boxes, navy +
cap + gold badge, pistol at wanted ≥ 3; 4 officers = 1 draw call, was
~44); eyes for player/pedestrians/police via a second eye batch (the
shared BoxMesh holds one colour per instance, so eyes can't live in the
body batch — verified in renders). City detail at 0 extra draws: upper
window grids (30), painted sign bands, hydrant/bins/bench/newspaper
boxes at Main/Page. Atmosphere: colder greyer nights, moon 0.14→0.22,
midnight ambient 0.32→0.42, distance fog. Perf: draws day 106→70, night
106→70, library 136→96, museum 127→91; art_mesh now indexed; pickups
freeze beyond 80 m; no new lights. Smoke 0 script errors, v2 numbers
intact. Patch notes: `~/workspace/tmp/malvern-graphics-chunk1/`.
Deferred: brick variation (GLB generator not in repo), beveled mesh.

## Controls chunk (2026-11-24, live)
GTA 3 layout, both sticks + FIRE. Right stick (camera_stick.gd, blue,
"LOOK") orbits the chase camera on foot (yaw 2.2 rad/s, pitch clamped
-55°..+12°) and around the car while driving (auto-recentres behind the
car); left stick (joystick.gd, "MOVE") has a 0.12 dead zone. Multi-touch:
each stick tracks its own touch index, so move + look work at once.
FIRE button (big, above the right stick) shoots toward the crosshair
(centre-screen, on foot + armed only); hold repeats at the pistol's
0.35 s rate. Layout: RUN above MOVE, FIRE/RELOAD above LOOK on foot,
GAS/BRAKE in the same slots while driving, steer < > in the MOVE stick's
footprint while driving (stick hides), ENTER/EXIT bottom-centre (label
flips to EXIT while driving). Desktop: right-button mouse drag orbits the
camera; WASD + left-click shoot unchanged.
**Found and fixed in this chunk:** v2's touch buttons were never visible
or tappable — the touch root Control's FULL_RECT anchors left it at size
(0,0), so every button sat at its raw offset (offscreen). The FIRE button
Shane asked for had never been on screen; his one shot in the play video
came from tap-to-shoot (emulated mouse click). Fixed by sizing the root
from the viewport explicitly + on resize. Same trap caught the crosshair
(centred from the viewport rect now). Perf: 0 new 3D draws (day vantage
39 with HUD hidden, same as chunk 1); +20 canvas draws from the now-
visible UI. Probe: `-- --controls` (layout portrait + landscape, stick
yaw/pitch, both sticks, FIRE, car orbit, draw isolation). Smoke 0 script
errors, v2 numbers intact. Patch notes:
`~/workspace/your_files/malvern-controls-chunk-patch-notes-2026-11-24.txt`.
Deferred: brick variation.

## Graphics chunk 2 (2026-11-25, live)
KayKit City Builder Bits 1.0 (CC0, by Kay Lousberg — www.kaylousberg.com;
credit in the game credits): buildings A–H dress the OSM footprints
(`assets/buildings_kaykit.glb`, 195 tiles, 195,730 tris, 1 material on
the shared `citybits_texture.png` atlas — OSM layout and heights kept,
library + museum keep their art-pass silhouettes), KayKit cars replace
the procedural player + police cars (`kaykit_car.gd`, sedan / police,
wheels spin on pivots, arcade physics unchanged), and KayKit props
(`kaykit_props.gd`, 1 draw) replace the procedural street furniture at
Main/Page (hydrant, bins, bench, news boxes) and add dumpsters, 4
sidewalk streetlights, traffic lights A/B/C at 3 real intersections,
and the watertower on the hill east of downtown. The streetscape
storefronts drop their recessed entries + upper window grids + Art Deco
fins (the KayKit tiles have their own doors/windows) and keep the
parapets, crown, glow windows, neon and sign bands (now 0.20 m proud,
in front of the tile face). Window bands on every plain box's sides +
back (dark glass quads, 0 draws) so the buildings read as buildings,
not blank slabs. No new lights; no road-network rebuild. Perf: draws
day 70 -> 89, night 70 -> 89, library 96 -> 115, museum 91 -> 110
(+18-19, mostly the cars' separate wheel meshes + the props mesh;
buildings still 1 draw). Smoke 0 script errors, v2 numbers intact,
controls probe all pass. Live pck 9,124,512 B, md5
7acb3be0f0b94631eb05e9ae5e623f32. Patch notes:
`~/workspace/tmp/malvern-kaykit-chunk2/PATCH_NOTES-chunk2.txt`.

## Graphics + terrain overhaul — gfx3 (2026-11-25, ready to deploy)
Shane's pick after his Nov 25 play video (7–10 FPS, flat empty terrain):
make the ground read, without making FPS worse. Visuals only — no
gameplay, police, car, movement, weapon, wanted, pickup or touch
change; no new lights (one DirectionalLight3D, shadows OFF); no new
textures (vertex colours + existing palette only); `emulate_mouse_from_touch`
stays ON; no collision/input code touched.
- Terrain vertex colours (`main.gd` `_terrain_color()`): deterministic
  sin-hash of (x, z) + height blends 4 ground tones — lawn, dry grass,
  dark green, bare dirt — higher ground lerps pale. Same 32,768 tris.
- Groundwork bake (`~/workspace/crime-game-malvern/build_groundwork.py`,
  real OSM ways + DEM heights, nothing invented): light sidewalks
  (2.2 m, DEM+0.20) + dark curb faces along 59 roads within 650 m of
  downtown (3,220 segments), faded-yellow centre dashes (3 m every
  9 m, 3,647, skipped near Main/Page where streetscape paints), 267
  boxy street trees (trunk + 2 canopies, alternating sides every
  ~40 m, skipped inside buildings / near intersections) + 7 in the
  real recreation ground. `assets/groundwork.glb`, 41,064 tris, chunked
  2x2 by centroid (NW 5,878 / NE 8,058 / SW 11,128 / SE 16,000) so the
  renderer can cull unseen cells — a single merged mesh is always
  fully drawn (its city-wide AABB never culls).
- Buildings chunked (`split_kaykit_chunks.py`): the KayKit visual mesh
  split 4x4 by triangle centroid into 11 non-empty cells (downtown
  core cell 74,599 tris), collision mesh copied verbatim, total still
  178,420 tris. `assets/buildings_kaykit_chunks.glb` (source
  `buildings_kaykit.glb` moved out of assets/ to
  `~/workspace/crime-game-malvern/buildings_kaykit_source.glb` — it
  was dead weight in the export; the splitter re-run from the moved
  source reproduces the chunks byte-identically).
- Sky/fog (`day_night.gd`): deeper blue day sky tops, sun 1.05/1.15/
  1.05 at 9/12/16 h, moon 0.22→0.26, night ambient brighter
  (0.14,0.16,0.24)→(0.17,0.19,0.27) @ 0.48, night fog 0.0022→0.0020.
  Golden-hour keys unchanged.
- Perf (artpass, old code → gfx3; budget was +10 draws max):
  day 206/298,193 → 215/303,999 (+9, +5,806); night same; night_page
  157/292,081 → 162/224,991 (+5, −67,090); library 104/280,715 →
  109/213,625 (+5, −67,090); museum → 99/209,951 (no baseline);
  day_page 150/291,105 → 155/224,015 (+5, −67,090); closeup
  189/295,049 → 198/300,855 (+9, +5,806). Radio: hud_on 110 → 114,
  prims 282,077 → 197,651 (−30%). Worst case +9 draws (Main St, where
  all 4 groundwork cells + the downtown building cell stay in frame);
  every cross-town vantage saves 27–67k prims. Draws are the binding
  constraint at Main St, not prims.
- Probes (all re-run after): check-only 0 errors; smoke 420 frames,
  numbers intact (walk 2.66, drive 58.10, wanted 1, HP 50→64, money
  970); missions / carjack / copshoot / progression failures=0.
  Two failures, both PROVEN not this chunk's: (1) police
  `pit_executed` FAIL — pre-existing from the police-exit chunk: the
  probe places the chaser stopped 10 m behind the player at wanted 2
  and `_driver_exit_step` deploys its driver on foot before it can PIT
  (log: "driver got out of police car" at the chaser's spot; the PIT
  passed 6x in the police chunk's own logs, before the exit chunk).
  Needs a gameplay decision (exempt CHASE cars from driver-exit, or
  fix the probe) — not changed here, visuals-only chunk. (2) driveby
  `driveby_onfoot_after` ammo −3 — correct SMG behaviour: the probe's
  0.3 s hold fires 3x at the SMG's 0.12 s interval (pistol is 0.35 s);
  same code + pistol equipped passes −1, failures=0. The probe's
  "exactly −1" assumes the pistol; the persisted progression profile
  now has the SMG equipped.
- Export: `web-export/index.pck` 10,405,760 B, md5
  5ce334703e2932f06b9443d6791b3843 (live is 9,029,696 B,
  660ab11a0a1e6821d95b12126fc28ee0). Logs:
  `~/workspace/tmp/malvern-gfx3/logs/`.
- Only Shane can judge on his phone: real FPS (headless llvmpipe
  renders at ~7 FPS and prove nothing about the phone), whether the
  terrain/sidewalks/trees read better, day vs night feel.

## Building shading — graphics plan change 1 (2026-12-08, NOT live until Phoenix deploys)
Early-2000s "pre-lit" look baked into the building vertex colours by
`tools/bake_building_shading.py` (Python 3 + numpy + Pillow, free). Walls
darken toward the ground (50% at the ground, gone by 3 m), undersides
(eaves, awnings) darken to 60%, and walls facing a taller neighbour within
10 m darken up to 35% more (alleys). Nothing goes below 40%. The real-time
sun is unchanged (no new lights, shadows off). Only the COLOR_0 numbers
inside `assets/buildings_kaykit_chunks.glb` changed: same vertices,
triangles, nodes, material and file layout, so draw calls, triangles and
memory are unchanged by construction. The collision mesh is untouched.
No GDScript changed; no gameplay number changed. The script refuses to run
twice (it tags the file); to re-tune, restore the original GLB from
`ed692b5` first.

## Page Ave corner storefront fix (2026-12-12, NOT live until Phoenix deploys)
Shane's report (Dec 8): "on page street at the intersection, the green
building SHOULD NOT be in the street, it's over the sidewalk". The green
building was the 15 m KayKit storefront (3 tiles, grey-blue upper floor,
green ground floor, green/white awnings) on the south-east corner of
Main St x Page Ave (streetscape key `corner_se`). Its front was laid at
yaw 1.630, the direction from the building's centroid to the middle of
its Page Ave wall, but the real wall (OSM corners (-20.21, -42.86) to
(-8.11, -51.62)) runs at yaw 0.627. Turned 57.5 deg too far, half of the
tile block was buried in the building and half stood across the Page Ave
sidewalk and about 4 m into the road, showing a blank green side wall.
- `tools/fix_page_corner_tiles.py` (Python 3 + numpy + Pillow, free)
  turns only those tiles (1,305 tris) onto the real wall, main face
  0.12 m proud like every KayKit tile, each tile re-seated on the ground
  under its new spot. Same vertices, triangles, colours, nodes, material
  and file layout in `assets/buildings_kaykit_chunks.glb`; collision mesh
  untouched. Runs once (tags the file).
- `streetscape.gd` `corner_se` row: yaw 1.630 -> 0.627, wall middle
  (-14.16, -47.24), so the parapet, window glow and orange neon sit on
  the tiles again.
- Draw calls: 0 added (art-pass shots identical except day_page +3 from a
  traffic car in frame). No new lights, no gameplay number changed.

## AAA buildings — world graphics step 1 (2026-12-13, NOT live until Phoenix deploys)
Shane's pick (Dec 13): "World graphics", buildings first (trees and sky
are later, separate steps). One shared ShaderMaterial on all 11 visual
building chunks, so draw calls do not change; no lights, shadows off.
- `building_facade.gdshader` (new): walls get red brick (most, the Brick
  Capital look), dark brick, buff brick, painted stucco or stone block,
  picked per building, with mortar, lit/shaded brick edges, a few burnt
  bricks, grime blotches and rain streaks; the old terracotta panels get
  brick too. Windows get frames, sash bars, a shadowed top, blinds and
  curtains, glass that mirrors the sky colour and the street (stronger at
  a slant), and at night about 4 in 10 rooms (most shops) glow warm
  (emission only). Flat roofs get tar and gravel with stains. Trim,
  awnings and signs keep their colours. Baked shading is kept. At most 4
  texture reads a pixel; brick and window detail fades out by 150 m.
- `tools/bake_facade_coords.py` (new, runs once, tags the GLB): writes
  the per-building style into COLOR_0 alpha (a building = KayKit tile
  pieces that touch; 125 buildings), a random number per window into the
  glass alpha, and the place inside each window (0..1) into a new
  TEXCOORD_1 (UV2). Same vertices, triangles, nodes and material.
- `tools/make_facade_tiles.py` (new): our own `facade_brick.png` and
  `facade_weather.png` (512 px, mipmapped, VRAM compressed).
- `main.gd`: `_apply_building_facades()` sets the material; a 0.5 s timer
  copies the sky horizon colour and the darkness into it.
- Supersedes the unmerged `brick-tiles-dec8` branch (same job, more
  detail); merging both would clash on the building material.
- Draw calls (art-pass shots, main -> branch): day 143 -> 142, night 145
  -> 144, night_page 133 -> 128, library 86 -> 88, museum 91 -> 89,
  day_page 125 -> 123, closeup_day 129 -> 129, closeup_night 124 -> 125
  (the swings of a few either way are people and cars in frame; the
  buildings add none). No gameplay number changed.

## Camera-clip chunk (2026-11-28, NOT live until Phoenix verifies)
Shane's report "walks through buildings" was the CHASE CAMERA, measured
headless in Godot 4.3 on every building before any fix:
- The camera arms were thin rays. A hit parks the camera ON the wall
  face (`SpringArm3D.margin` does nothing on the ray path), so the near
  plane and the KayKit tiles (0.12 m proud) sat inside the wall. On-foot
  camera aimed at the building side of every wall/corner: 11,007 of
  77,568 camera spots inside a collision box, 50,746 within 0.2 m.
- 83 of 211 collision boxes had a bottom corner > 0.3 m above the
  terrain (up to 4.2 m) — the camera slid under them.
- The big concave trimesh made the physics sweep miss walls (GJK on huge
  triangles / a 183 x 236 m box).
Fix (no gameplay, police, mission or input code touched):
- `player.gd`: every chase-camera arm (on foot + any car, set on
  `enter_car`, so carjacked / mission / police cars too) sweeps a
  0.3 m sphere and ignores the player + the driven car. The radius must
  stay below the 0.35 m player capsule: a sphere that starts overlapping
  a wall makes Godot 4.3's sweep return "no hit" (camera at full length).
- `main.gd` `_build_buildings()`: the same 211 boxes become convex
  shapes (big footprints cut into <= 24 m pieces that overlap 3 m — butt
  joints let the player sink 0.45 m into a seam), 202 ground boxes get
  an 8 m foundation pushed into the ground, 9 roof spires untouched.
  759 convex pieces, one body, layer 513 as before, ~27 ms at load
  (desktop). Draw calls unchanged (collision is never drawn).
- `--solid` probe extended (stages 20-27): every building (202 OSM +
  7 gas-station stores) walked into at RUN speed from every open side,
  driven into once, every corner run past with the camera on the
  building side; camera checked every frame. Run fast with
  `--fixed-fps 60` (~6 min here); real time not measured (estimate 40+ min).

## Controls

- **Desktop:** `WASD` / arrows to walk (Shift = run) or drive (`W` gas,
  `S` brake/reverse, `A`/`D` steer). `E` enter/exit car. Mouse click to
  shoot, right-button drag to look around. `R` reload.
- **Touch (phone):** bottom-left `MOVE` stick to walk (push to the edge
  to run), bottom-right `LOOK` stick for the camera; big `FIRE` + `RELOAD`
  above the right stick (on foot), `GAS` / `BRAKE` in the same slots while
  driving, steer `◀` `▶` in the move stick's spot while driving, `RUN`
  above the move stick (on foot), `ENTER`/`EXIT` bottom-centre. Crosshair
  centre-screen while on foot and armed. Chase camera follows, and drifts
  back behind you when you stop looking.
- HUD: health bar, `$` money, ammo, wanted stars (★, hidden at 0), FPS,
  speed (driving only), interaction prompt centre-bottom, top compass strip.

## What is in the scene

- **Terrain** — `assets/terrain.obj`, baked from
  `malvern_heightmap_16bit.png` (USGS 3DEP DEM). **128 subdivisions**
  (129 × 129 verts, 32,768 tris). 5000 × 5000 m, height range **68.79 m**,
  base elevation **+70.11 m**. Collidable (`ConcavePolygonShape3D`), so the
  player and cars sit exactly on the visual ground. Orientation: PNG row 0
  is north = **−Z**; no flip at import. Ground height at runtime is sampled
  from the heightmap PNG (bilinear, ~0.27 m steps at 8-bit import precision).
- **Buildings v2** — `assets/buildings_v2.glb`: **202 buildings, 28,571 tris**,
  one merged mesh, 1 PBR material, vertex colours. Varied heights by type
  (3–12 m), gable roofs on 13 of 18 qualifying church/civic footprints,
  steeples on all 9 churches, vertex-colour window bands (discrete windows
  on 38 detailed buildings), shop-front accent bands + awnings on 10/10
  commercial buildings, per-type colours (brick commercial, tan residential,
  grey civic, stone church, white hospital, red fire station). Collision:
  trimesh `StaticBody3D`, so cars and the player bump into buildings.
  Heights are class rules — OSM has **no** `building:levels` (0/202),
  `height` (0/202) or `roof:shape` (0/202) tags here.
- **Roads** — `assets/roads.glb`: **985 ribbons, 47,320 tris**, one dark
  asphalt mesh, visual only. Widths by class (primary 10 m, residential 6 m,
  footway 2 m, etc.). Roads sit at DEM height + 0.15 m.
- **Player car** — arcade `CharacterBody3D`, max 28 m/s (~100 km/h).
  Parked on South Main St at local (−3.5, 2.4) until the player enters it.
- **Lighting:** one `DirectionalLight3D`, shadows OFF; plain sky colour +
  ambient light. No fog, no textures, no effects (except the 0.06 s muzzle
  flash light when shooting).

## Systems (all live in v2)

- **Walkable character** (`player.gd`): box-built low-poly humanoid,
  walk 4 m/s, run 8 m/s, camera-relative movement, terrain safety net
  (snaps back up if it ever falls >1 m below sampled ground). Spawn on foot
  at South Main St. Enter/exit car with `E` / ENTER button within 3.5 m.
  **Safe exit (fixed 2026-11-24):** exiting is BLOCKED while the car is
  moving at ≥ 2.0 m/s — the prompt says "Slow down to exit car" instead
  of the exit prompt, and `exit_car()` returns false without moving the
  player. Once slow, the car speed decays to 0 over ~0.6 s as before.
  The exit spot is picked from right → left → front → back, skipping any
  spot blocked by a wall/roof (sphere + downward-ray physics check), so
  the player never spawns inside a building. Input actions: `interact`
  (E, physical_keycode set) + `run` (Shift) in `project.godot`; the raw
  `KEY_E` / `KEY_SHIFT` fallbacks in `player.gd` are kept.
- **Guns + money** (`weapons.gd`, `pickups.gd`, `game_state.gd`): starting
  pistol (12-round mag, 48 reserve, reload 1.4 s, fire rate 0.35 s, range
  60 m, damage 34, hitscan raycast, tracer + muzzle flash). 2 gun pickups
  (+24 reserve each) and 10 cash pickups ($25–$100, $575 total, cash
  respawns after 60 s) scattered downtown within ~150 m of spawn.
  Money counter in the HUD; money lasts the session.
- **Wanted** (`game_state.gd`): 0–5 stars. Shooting in public +1, killing
  +1 (max 5). **LOS cooldown (police chunk, Nov 25):** break line of sight
  from ALL police (foot officers + cars) for **6.0 s** and wanted drops 1
  star; at 1 star it clears fully. HUD shows "LOSING THEM... Ns" under the
  stars (stars blink while the clock runs); any new crime restarts the
  clock. The old 25 s no-chase decay is gone — the cooldown replaces it
  (the Contraband mission still wins by this real decay, 2 → 1). Arrest
  clears wanted and fines $100.
- **Police** (`police.gd`, `police_car.gd`): 4 foot officers based at the
  real police HQ (see POIs), patrol a loop south of HQ, chase at 5 m/s
  (7 m/s at wanted ≥ 3), lose the player after 10 s without line-of-sight
  or beyond 60 m, then search 10 s, then patrol. Within 2 m for 2 s they
  arrest: wanted cleared, −$100, player respawns at South Main St.
  Officers can be shot down (100 HP; downed officers stay down for the
  run). 2 police cars patrol a downtown loop on real OSM road vertices;
  at wanted ≥ 2 the nearest car chases at the 28 m/s player-car cap, with
  alternating red/blue light-bar emissive boxes (no lights).
  - **PIT maneuvers (wanted ≥ 2):** the chasing car pulls alongside and
    rams the player's rear quarter (trigger < 3.0 m from the rear-quarter
    point, 1.5 m behind + 2.3 m to the side), yaw kick 0.85 rad, player
    speed ×0.45, police speed ×0.6, 8 s between attempts, only above
    8 m/s. Slows/spins, never insta-wrecks.
  - **Roadblocks (wanted ≥ 3):** 2 police cars parked across the road at
    the nearest patrol waypoint 45–100 m ahead of the player (fallback
    150 m) + 2 foot officers posted beside them. Ram a car and it scatters
    aside (push 9 m/s, spin, goes non-solid, player speed ×0.6 per car);
    drive around or turn off instead. Clears when wanted < 3 or the player
    gets 80 m past; 15 s respawn cooldown. Waypoints sit ON real roads, so
    a roadblock is on the road by construction — never in a building.
  - LOS fix: the driven car is excluded from officer/car LOS rays (before,
    every cop "lost" a driving player because the ray ended inside the
    player car body). Officers refresh LOS in all states now (was
    CHASE-only); SEARCH officers within 12 m with LOS re-spot the player.
- **Police shoot + death / respawn** (`cop_pistol.gd`, `police.gd`,
  `police_car.gd`, `hud.gd`, `main.gd` — police-shoot chunk, Nov 25):
  ONE shared cop pistol for the 4 foot officers AND the driver who gets
  out of a stopped police car — the numbers live only in `cop_pistol.gd`,
  nowhere else. **10 damage, 1 shot every 1.2 s, 25% miss outright**
  (the tracer visibly lands 0.8–1.6 m to the side on a miss), 30 m range,
  fires from wanted ≥ 2 with clear line of sight. One raycast per shot,
  one thin tracer box for 0.12 s, no lights, no audio. Foot officers fire
  in CHASE / ROADBLOCK (and CAR_EXIT); the pistol pose is drawn at 3+
  stars. **Driver exit:** a stopped police car (speed < 0.5 m/s, not
  PIT / roadblock / jacked / held) with the player within 30 m at wanted
  ≥ 2 puts its driver out on foot (one of the existing 4 officer slots,
  CAR_EXIT state) to shoot; the car stays parked and jackable. If the
  player gets > 60 m away or wanted drops to 0, the driver walks back
  (CAR_RETURN) and gets in if the car is still there and not stolen,
  otherwise he stays on foot as a normal officer. **Death:** at 0 HP the
  WASTED screen shows for 3.0 s (player frozen, cops stop shooting and
  cannot arrest), then a GTA-style hospital respawn at Baptist Health
  (HOSPITAL_POS): health back to 100, wanted cleared to 0, **$100
  hospital bill** taken from money if the player has it (never below
  $0 — broke players pay $0). The pistol and all ammo are kept. Arrest
  is a different path and is unchanged (South Main St, $100 fine).
- **Hospital / fire** (`emergency_markers.gd`, `emergency_poi.json`):
  tall coloured signs + floating labels at the real POIs. Hospital heal
  zone (12 m radius, +10 HP/s, green cross sign + floor ring). Static red
  fire truck parked outside the real fire station (collides).
- **Drive-by shooting** (`main.gd` `_driveby_muzzle` + `_build_driveby_gun`, `touch_controls.gd` FIRE driving slot, drive-by chunk, Nov 25): the FIRE button works WHILE DRIVING — same pistol, same ammo, same 0.35 s rate, same damage, no new button. While driving FIRE sits in its own slot stacked above BRAKE in the right column (100×100 visual, same 168 px hit circle; the FIRE and BRAKE hit circles are tangent at base scale, separate at Large). Shots come from the car window on the side the chase camera is on (camera behind: the driver's side, left); a visible pistol (same silver slide + tan grip as the handgun) sticks out of that window and tracks the camera aim. The ray starts at the camera (the crosshair is the aim — it stays on screen while driving); only the flash + tracer originate at the window. The driven car's body is excluded from the ray, so a shot can never stop in its own roof or door. Speed rule: NO cap — shoot at any speed. Shooting from the car raises wanted exactly like shooting on foot, and police react the same (cooldown / PIT / roadblocks all live). Probe: `-- --driveby` (real injected touches: layout, fire at speed, no self-hit, window gun, crosshair, police react, tap-outside while driving, night render, FIRE slot returns on foot).
- **Compass + HUD** (`compass.gd`, `hud.gd`, `touch_controls.gd`):
  top-centre compass strip (N/E/S/W + diagonals, 15° ticks, heading in
  degrees, POI markers with distance). HUD: health bar, money, ammo,
  wanted stars, FPS, speed, interaction prompt, damage flash. No minimap
  (deliberately skipped: needs world data this chunk didn't own, costs
  per-frame redraw on the 4 GB moto g target; compass covers navigation).
  Fonts 28–34 px with black outlines.

## Real POIs (OSM names only — nothing invented)

Fresh OSM fetch 2026-11-24 (reproduced v1 exactly: 10,024 nodes, 1,326 ways,
17 relations, 202 buildings). All three emergency POIs **are** tagged in OSM:

| POI | Real OSM feature | In-game spot (local x, z) |
|---|---|---|
| Police — Malvern Police Department (+ Sheriff's Office) | Nodes 367131219 / 367131213 inside civic building way 17601542, 215 East Highland Ave | (267, 660) — sign + officer base ~35 m south of the footprint centre (267.66, 694.47), clear of the 9 m building |
| Hospital — Baptist Health Medical Center-Hot Spring County | Way 450693307, 1001 Schneider Drive, 72 beds; main footprint 1475302286, 12 m | (2365, 345) — marker + heal zone ~58 m west of the main footprint centre (2422.82, 345.32). **~2.4 km east of spawn** — the real hospital is at the east edge of the box, so the heal zone is a long drive away |
| Fire — Malvern Fire Department | Node 367130600, footprint 1475308797, 7 m | (265, 372) — marker ~25 m west of the footprint centre (289.53, 372.02); truck parks just clear of the building |
| Courthouse — Hot Spring County Courthouse | Way 1365850693 | (−259, −84), compass marker only |
| City Hall | Way 1365850694 | downtown civic block, officers' old beat reference |

Named shops with footprints in the buildings: McDonald's, Tractor Supply
(215 E Page Ave), NAPA Auto Parts, Walgreens, Regions Bank, Dollar General.
Burger King / Taco Bell / Summit Bank are node-only (no footprint modelled).
Perla Police, North Malvern Fire Station, Wilson Elementary and Ouachita
Vocational are point-only (nearest footprint 218–468 m away, not modelled).
**Correction note:** an earlier parallel chunk searched only the GPKG tables
and concluded all three emergency POIs were untagged, placing GENERIC
downtown spots. That was wrong — the tags live on OSM nodes and on the
multipolygon civic way, which the GPKG table scan missed. The GENERIC
placements were discarded; only the real positions above ship.

## Known data gap — no I-30

There is **no `highway=motorway` in this 5 km box**, so I-30 is not in the
prototype. The widest roads present are primary (US 67 / US 270B — South
Main St, MLK Blvd, East Page Ave). No motorway was invented. If I-30 is
required, it needs a wider / dedicated OSM fetch.

## What was tested (headless, this VM)

Godot 4.3 `--headless --import` — clean, exit 0. All 14 scripts pass
`--check-only` with zero errors. Smoke run `--headless -- --smoke`
(420 physics frames, phased: walk → enter car → drive → FAST-EXIT
BLOCKED at 28 m/s → brake → slow exit → shoot → cash pickup → damage
→ hospital heal). Re-run 2026-11-24 after the safe-exit + obstacle +
input fixes — numbers below are the post-fix run (two identical runs):

| Check | Result |
|---|---|
| Walk (40 frames) | **2.66 m**, entered car: **true** |
| Fast-exit attempt at speed | **speed=28.00 m/s, blocked=true, still_in_car=true, prompt="Slow down to exit car"** |
| Drive (brake 220→300) | **60.38 m**, exited car: **true** (exit at −1.75 m/s — brake reversed slightly, |speed| < 2.0) |
| Shot fired / wanted after shot | **shot=true, wanted=1** |
| Officers at wanted 1 | **["CHASE", "CHASE", "CHASE", "CHASE"]** |
| Police cars at wanted 1 | **["PATROL", "PATROL"]** (correct — cars chase at wanted ≥ 2) |
| Cash pickup ($50 at 15, −40) | **money=50** |
| Ammo after 1 shot | **11 / 36** (12 − 1) |
| Heal zone (1.5 s at +10 HP/s) | **HP 50 → 64, total_healed 14.6, in_heal_zone=true** (was 50 → 69 over 2 s — the heal window is shorter now because damage/teleport moved from frame 300 to 330 to make room for braking) |
| Pickups spawned | **12 total, 10 cash on ground** |
| Officers / police cars spawned | **4 officers, 2 cars** |
| Markers built | **3 (police, hospital, fire_station)** |
| Input actions at startup | **input_run=true, input_interact=true** |
| Script errors during the run | **0** |

### Police shoot + death probe (`-- --copshoot`, 2026-11-25)

`main.gd` `_copshoot_step` (hand-written — Claude Code hit its 5-hour
limit after writing the feature, before writing this probe). Stages:
settle + baselines → driver exit → cop shoots → forced death → hospital
respawn → broke-floor death → done. One run, all PASS, 0 failures:

| Check | Result |
|---|---|
| Baseline | **wanted=0, hp=100, money=250 (probe grant), mag=12, res=36** |
| Driver exit (wanted 2, car stopped 12 m away) | **driver_idx=3 out, PASS** |
| Cop shoots (driver) | **shots=1, hits=1, driver_shots=1, hp 100 → 90** |
| WASTED seen | **wasted_count=1, PASS** |
| Death respawn | **pos=(2365, 45.66, 345) hospital, hp=100, wanted=0** |
| Hospital bill | **money 250 → 150, bill=$100** |
| Ammo kept through death | **mag=12, res=36 (unchanged)** |
| Broke floor (money $0, die again) | **money=0, hp=100, wanted=0, bill=$0, PASS** |
| Return path | **driver back in police car when wanted cleared — observed in the log** |

The 420-frame smoke above was re-run after this feature with identical
numbers (walk 2.66 m, drive 60.38 m, wanted 1, officers CHASE ×4,
hp 50 → 64, money 50, ammo 11, 0 script errors).

One new headless-only line vs the pre-fix run: a single
`ERROR: Parameter "m" is null` at `mesh_get_surface_count` (dummy
rendering server) between the frame-300 exit print and SMOKE DONE.
Bisected with four diagnostic copies of the project (tracer off,
exit query off, ray-only, sphere-only): the trigger is any
`DirectSpaceState` physics query against the trimesh world in
headless — the sphere query and the ray query each trigger exactly
one. It is the same error signature as the 115 teardown lines that
pre-date this fix, it fires in the dummy rendering server only, the
query itself returns the correct result, and it cannot occur on a
real phone/browser (real rendering server). Not a game defect; the
exit obstacle check was kept as designed rather than weakened to
silence a headless log line.

Integration bugs found by the smoke test and fixed: (1) assigning a plain
`Array` literal to the typed `Array[RID]` `exclude_rids` aborted
`_build_gameplay`, so no gun, no pickups, no police and no markers loaded
— fixed with a typed local. (2) Same trap with the typed `Array[Vector3]`
`set_patrol_points` parameter — fixed the same way. (3) The `heal_player`
alias used `ceil()` per frame, healing ~60 HP/s instead of 10 — fixed with
a fractional accumulator (HP 50 → 69 over 2 s proves the rate now).
One headless-only quirk remains: `ERROR: Parameter "m" is null` at
`mesh_get_surface_count` in the dummy rendering server, timestamped to
**after** the smoke report, during `get_tree().quit()` teardown — same
artifact as v1, not a game defect. Plus one identical line mid-run at
frame ~300 (see the smoke table above): it is triggered by the exit-spot
physics query and fires only under the dummy renderer; see the
bisect note there.

Web export: release export to `web-export/` — exit 0, `index.html` +
`index.pck` (**8,996,048 bytes, md5 `b52b9a1fbfcee8ef1eb5131bb142bd4c`**,
re-exported 2026-11-25 after the police-shoot + death feature and the
explicit `emulate_mouse_from_touch=true` in `project.godot`) +
`index.wasm` (34 MB). `.pck` verified to contain the compiled patched
scripts (`cop_pistol.gdc`, `player.gdc`, `main.gdc`, `car.gdc`,
`project.binary` — Godot 4 stores scripts as binary bytecode, so string
literals are not plain-text searchable; the copshoot probe executing the
new driver-exit, shooting, WASTED and hospital-respawn code headless is
the proof the patched code is what ships).

## What was NOT tested — only Shane can judge on his phone

- **Feel:** walking/running, steering, acceleration, braking, camera follow,
  joystick ergonomics — arcade guesses until driven by hand.
- **FPS on a real phone** (target 30 FPS on the moto g 2025): headless has
  no real renderer, so frame counts say nothing about frame rate. v2 adds
  4 officers + 2 police cars + 28k-tri buildings (was 3.8k) — the frame
  cost on device is unmeasured.
- **Touch controls:** layout, responsiveness, joystick vs RUN button
  overlap at bottom-left (joystick is placed under the touch buttons so RUN
  stays clickable, but the overlap is untested in hand).
- **Visuals:** building colours, window bands, shop fronts, sign
  readability at phone size, the ★ glyph in the wanted display (headless
  can't render it — falls back to `*` if it shows as a box), whether the
  hospital/fire/police signs read clearly at distance.
- **The web build in a real browser** (Chrome on the phone): the export
  succeeded and the `.pck` contents were verified, but it has not been
  opened in a browser yet.
- **Police gameplay balance:** foot officers are based ~740 m from downtown
  spawn, so the fast response is the police cars; officers arrive late.
  Arrest, wanted decay while hiding, and officer-down behaviour were
  verified headless in the chunks' own test projects, not in the live game
  (the live smoke test only reached CHASE). Shooting a building/NPC and the
  kill → +1 star path is unproven in the live game (headless world has no
  colliders in the chunk tests).
- **Terrain orientation visually:** the bake math says north = −Z and the
  car drove up Main St as expected, but only looking at the map on a phone
  confirms the streets run the right way against real Malvern.

## Files

| File | What it is |
|---|---|
| `project.godot` | Godot 4.3, `gl_compatibility`, main scene `main.tscn`, 1280×720 landscape; **new:** `GameState` autoload + `interact` (E, physical_keycode 69) and `run` (Shift, keycode/physical 4194325) input actions |
| `main.tscn` / `main.gd` | Root scene; builds world + player + car + all systems; smoke-test mode (`-- --smoke`); **police-shoot chunk:** WASTED death → hospital respawn, `-- --copshoot` probe |
| `car.gd` | Arcade `CharacterBody3D` car controller (unchanged from v1) |
| `player.gd` / `joystick.gd` | Walkable character + virtual joystick |
| `game_state.gd` | Health / money / ammo / wanted (autoload `GameState`) |
| `weapons.gd` / `pickups.gd` | Hitscan pistol + cash/gun pickups |
| `police.gd` / `police_car.gd` | Foot officers + patrol/pursuit cars; **police-shoot chunk (Nov 25):** driver exit (CAR_EXIT/CAR_RETURN), shared-pistol shooting in CHASE / ROADBLOCK / CAR_EXIT |
| `cop_pistol.gd` | **Police-shoot chunk (Nov 25):** the ONE shared cop pistol — 10 dmg, 1 shot / 1.2 s, 25% miss, 30 m range, wanted ≥ 2; used by foot officers AND exited drivers |
| `emergency_markers.gd` / `emergency_poi.json` | Signs, hospital heal zone, fire truck; **real** OSM POI positions |
| `hud.gd` / `compass.gd` / `touch_controls.gd` | HUD, compass strip, touch buttons |
| `menu.gd` / `settings_manager.gd` | **Menu chunk:** main menu (PLAY / SETTINGS / HOW TO PLAY / CREDITS), pause menu (RESUME / SETTINGS / QUIT TO MENU), settings screen; settings persist in `user://settings.cfg` (look/move sensitivity, dead zone, stick response curve, invert, re-centre, button size, music/SFX/mute, quality, FPS, crosshair) |
| `joystick.gd` / `camera_stick.gd` | Virtual sticks — **menu chunk:** settable dead zone, MOVE sensitivity, mild ease-in response curve (full deflection still 1.0) |
| `export_presets.cfg` | Preset `Web`, single-threaded (no COOP/COEP headers needed) |
| `assets/buildings_v2.glb` | 202 detailed buildings (28,571 tris) — replaced by `buildings_kaykit.glb` in chunk 2, kept on disk unused |
| `assets/buildings_kaykit.glb` | **Chunk 2:** 202 KayKit-dressed buildings (197 tiles, 178,543 tris), one merged mesh, 1 atlas material, vertex colours; collision trimesh from the plain boxes |
| `assets/kaykit/` | **Chunk 2:** KayKit City Builder Bits glTF models + `citybits_texture.png` atlas + `LICENSE-KayKit.txt` (CC0, Kay Lousberg) |
| `kaykit_car.gd` | **Chunk 2:** wraps a KayKit car glTF (body + 4 spinning wheel pivots) onto the arcade car |
| `kaykit_props.gd` | **Chunk 2:** merged KayKit street props (1 draw): hydrant, bins, bench, news boxes, dumpsters, streetlights, traffic lights, watertower |
| `assets/roads.glb` | 985 roads (unchanged from v1) |
| `assets/terrain.obj` | Baked terrain mesh, 128 subdiv, 5000×5000 m (unchanged) |
| `assets/malvern_heightmap_16bit.png` | Heightmap PNG, sampled at runtime |
| `web-export/` | Release web export (`index.html`, `index.pck`, `index.wasm`) |

## People chunk (Dec 12): GTA III / PS2-style people

Near people, the player and cops are real low-poly human bodies now, not boxes.

- `person_model.gd` (new): one skinned body (free CC0 MakeHuman base mesh,
  ~3,270-3,310 tris, 23 bones) with one painted 512x512 outfit texture.
  1 draw call each. Posed every frame by `character_rig.gd pose_model()` from
  the same walk numbers the boxes use.
- `assets/people/`: 5 bodies (male, male_heavy, female, male_cap,
  male_heavy_cap) + 11 outfits (hero, 8 locals, navy town patrol, tan county
  deputy). Built by `tools/people/build_bodies.py` and `paint_outfits.py`
  (free: Python, numpy, scipy, pymeshlab, pygltflib, Pillow).
- `pedestrians.gd`: the nearest 8 people within 30 m get a body (kept until
  36 m); everyone else stays on the shared box batch, coloured from the same
  outfit.
- `police.gd`: each officer is a body within 34 m of the camera (kept to 40 m).
- `player.gd`: the player is always a body; the box batch only draws the held
  gun, moved onto the body's real right hand (muzzle flash follows it).
- Cost: up to +8 draw calls for people and +4 for cops when all are close and
  on screen; the player's own draws go from 2 to 1 unarmed (2 armed, same as before). No new lights, no
  shadows, no gameplay numbers changed.
- `tools/people/people_preview.gd`: test-picture tool (not used by the game).

Sources: OpenStreetMap © OpenStreetMap contributors (ODbL); elevation USGS
3DEP. KayKit City Builder Bits 1.0 by Kay Lousberg (www.kaylousberg.com),
CC0. People bodies from the MakeHuman base mesh (MPFB2 assets, CC0).
Credit OSM and KayKit in the game. Work was built by 5 parallel chunks
(buildings, character, systems, police, UI) in `v2-work/` and integrated +
smoke-tested by the coordinator; the v2 chunk folders remain under
`~/workspace/crime-game-malvern/v2-work/` with their own READMEs.
