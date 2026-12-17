<img src="assets/icon.svg" width="64" height="64" alt="">

# QUIETLOOM

*A Quiet Galaxy Remembers.*

**QUIETLOOM** is an original single-player, top-down 2D space game for Windows PC, built in
**Godot 4.8** (GDScript, Forward+ / Vulkan renderer). You are a **wright**: a salvager-pilot who
builds ships out of parts, drifts between stars, boards wrecks and pirate hulls, walks the surface
of alien worlds, and follows a signal through a galaxy that has gone quiet.

## Premise: the Loom and the Quiet

A lattice of lantern-stars called **the Loom** once kept every jump safe. Something called **the
Quiet** is putting the lanterns out, leaving pockets of starless silence and systems that have
forgotten how to speak. The vanished **Lanternkeepers** left a warning encoded in ruins, relics and
a language you learn one word at a time. You carry a **Relic Shard** that still listens. The
seven-step mystery unfolds through the Logbook's signal trail as you scan anomalies, enter quiet
pockets, read ruins and recover relics; you can also ignore it entirely and chart, name, build and
survive in a fresh seeded galaxy. Outside the fixed starter system (Meridian Anchorage), every system, planet,
species name and ruin is generated deterministically from the galaxy seed.

---

## Quick start (Windows)

Prerequisites: Windows 11, PowerShell, Node.js only for development tooling (not needed to play).
The game ships with a portable **Godot 4.8** lookup wrapper, `tools\godot.cmd`. It uses, in order:
`%GODOT_BIN%`, the portable install at `%LOCALAPPDATA%\Temp\opencode\godot\Godot_v4.8-stable_win64_console.exe`,
then `godot` on `PATH`.

```powershell
# First time in a fresh checkout: build the class cache and import baked assets.
tools\godot.cmd --headless --path . --import

# Play (windowed; opens on the title screen).
tools\godot.cmd --path .

# Play directly in the arena sandbox (no title screen, not the galaxy campaign).
tools\godot.cmd --path . --arena=default --no-menu
```

Optional launch arguments (pass them after the scene path, e.g. `-- --seed=1234`):

| Argument | Effect |
|---|---|
| `--arena=default` / `--arena=empty` / `--arena=dense` | Start the arena sandbox instead of the galaxy campaign. `empty` has no asteroids; `dense` fills it. |
| `--seed=<int>` | Galaxy seed (default `20261215`). |
| `--system=<id or name>` | Starting system id or name in the galaxy campaign. |
| `--menu` | Force the title screen to open (also used by screenshot tooling). |
| `--no-menu` | Skip the title screen. |
| `--benchmark` | Jump straight into the built-in 4-stage performance benchmark. |

> Windowed runs must always include `--quit-after <frames>` when scripted, and **never run two
> windowed Godot instances against the same project at once**. Logic tests are headless.

### Running tests

The headless runner uses a deterministic 60 Hz fixed step and needs no display:

```powershell
# Every suite in tests/suites/test_*.gd
powershell -ExecutionPolicy Bypass -File tools\test.ps1

# One suite: file tests/suites/test_polish.gd
powershell -ExecutionPolicy Bypass -File tools\test.ps1 -Suite polish

# A breaker script under tests/breaker/ (e.g. tests/breaker/combat/fx_storm.gd)
powershell -ExecutionPolicy Bypass -File tools\test.ps1 -Suite breaker/combat/fx_storm
```

The raw runner command is
`tools\godot.cmd --headless --path . --fixed-fps 60 --quit-after 4000000 res://tests/run.tscn -- --suite=<name>`
(add `--verbose` to print every passing check). `tools\test.ps1` wraps it with a hard timeout and
prints each suite's check count; exit code 0 means every check passed.

**Latest full project suite result:** `35 suites, 15,421 checks, 0 failed` (34 original suites plus
the new `test_polish`; re-run `tools\test.ps1` for a live log). Breaker scripts live in
`tests/breaker/{physics,builder,combat,boarding,generation}/` and are run by area; the existing
breaker passes are recorded in `PROGRESS.md`, `BUGS.md` and `tests/reports/*.md`. The FX storm
breaker (`breaker/combat/fx_storm`) was re-run after the explosion tuning: 20 checks, 0 failed.

### Screenshots

`tests/shot.tscn` runs a scene windowed, optionally invokes a script in `tests/scenarios/`, waits and
saves the root viewport (world + HUD + UI):

```powershell
tools\godot.cmd --path . --quit-after 900 res://tests/shot.tscn -- --menu ^
    --script=res://tests/scenarios/polish_title_menu.gd --frames=30 --size=1600x900 ^
    --out=tests/reports/polish_title_menu.png
```

Useful options after `--`: `--scene=res://src/main.tscn` (default), `--script=res://tests/scenarios/<name>.gd`,
`--frames=N`, `--shots=N`, `--every=M`, `--size=WxH`, `--out=PATH`. Milestone 8 inspection captures
live in `tests/reports/`:

- `polish_title_menu.png` — title screen
- `polish_settings_graphics.png`, `polish_settings_audio.png`, `polish_settings_controls.png` — settings tabs
- `polish_pause.png`, `polish_pause_controls.png` — pause menu and live bindings panel
- `polish_binding_bar.png` — HUD binding bar with part-art icons
- `polish_gi_interior_on.png` / `polish_gi_interior_off.png` — GI on/off in the cut-away starter interior
- `polish_gi_planet_on.png` / `polish_gi_planet_off.png` — GI on/off on a planet surface

---

## Redesign WIP: onboarding, living ship interiors, crew and GUI

### Default ship redesign: longitudinally symmetric, Nimbatus-style hulls

All mobile built-in ships (`ExampleDesigns.*`; `data/parts.json` unchanged) were redesigned so
each reads as a clean, intentional modular vessel instead of a lopsided grid of parts. Every
occupied cell mirrors across the ship's longitudinal centreline (bounds middle row): odd-height
ships use one centreline row, even-height ships use a two-row centre band with self-mirrored
2x2 modules. Mirrored pods/modules use the same part or the same role family top vs bottom
(fixed single-instance parts such as the Pathfinder's warp drive/airlock/clamp or the bridge
cockpit pair with a same-role filler on the mirrored cell), the hull is one connected structure
with a continuous centreline spine and no isolated single-cell protrusions, and RCS quads come
in strict mirrored top/bottom pairs instead of a one-sided cluster. All six still cover
forward/reverse/left/right with real embedded part thrust (RCS quads are omnidirectional, directional
engines push only along their facing; there is no main-engine vector fill), power draw is
covered by generation (the starter is now self-powered too), radiators cover the worst diagonal
burn, and every doored interior room is reachable from the core room.

| Design | Parts | Bounds | Mass | Thrust F / B / L-R | RCS quads (layout) | Power gen/draw | Heat cap/diss (worst) | Extras |
|---|---|---|---|---|---|---|---|---|
| Wren-class Starter (`starter_ship`, 7×3) | 21 | 7×3 | 90 | 12400 / 4400 | 2 — mirrored pair (1,0)/(1,2) around 1 `thruster_m` | 64/63 (battery 400) | 80/24 (17) | mirrored radiator/RCS/battery pairs; extra solar at (6,1) makes it self-powered; pulse laser (5,0) `part_1`, sensor (6,0), cockpit (3,1), battery (2,0), cargo (4,2), clamp (6,2), reactor/corridor rooms unchanged for on-foot tests; 8 rooms |
| Wren-class Pathfinder (`pathfinder_ship`, 14×9) | 63 | 14×9 | 317 | 37200 / 13200 | 6 — rear pairs (0..1,2)/(0..1,6) + wing-tip pair (11,3)/(11,5) around 3 `thruster_m` | 200/191 (battery 400) | 240/72 (47) | identical twin-strut dorsal/ventral outrigger pods (solar/fuel/radiator/battery/armor); paired quarters/medbay/cargo/reactor top & bottom; fixed airlock (3,6), clamp (8,6), warp (1,4), cockpit (10,4), sensor (12,4), gun (13,4) `part_1`; top-row armour caps at (3,2)/(8,2); 13 rooms |
| Gnat Drone (`starter_drone`, 7×3) | 15 | 7×3 | 41 | 6900 / 4400 | 2 — mirrored pair (1,0)/(1,2) around 1 `thruster_s` | 88/22 | 80/24 (12.5) | identical top/bottom wing rows (RCS, solar, radiator, solar); straight centre spine (thruster, hull, reactor, drone core, hull, logic sensor, logic gate); <=24 parts; 3 rooms |
| Bulwark Gunship (`gunship`, 10×6) | 36 | 10×6 | 276 | 49600 / 17600 | 8 — 2×2 blocks (0..1,0..1) top and (0..1,4..5) bottom flanking 1 `thruster_l` | 220/173 | 240/72 (60) | rows 0/5 and 1/4 exact pairs (quarters, fuel tanks, radiators, autocannon/pulse pods); centre rows 2-3 self-mirrored engine/reactor/shield/cargo/railgun+missile; cockpit paired with sensor; 9 rooms |
| Mule Hauler (`hauler`, 10×4) | 29 | 10×4 | 208 | 24800 / 8800 | 4 — mirrored pairs (0,0)/(1,0) and (0,3)/(1,3) around 2 stacked `thruster_m` | 220/109 (battery 400) | 240/72 (40) | rows 0/3 exact mirrored pods (RCS, radiators, battery, hull, fuel tank, shield); centre band reactor_l + two cargo_l (320) + hull corridor + cockpit/clamp/sensor nose; 7 rooms |
| Loom Mothership (`mothership`, 15×7) | 59 | 15×7 | 499 | 33600 / 17600 | 8 — 2×2 blocks (0..1,1..2) top and (0..1,4..5) bottom around 2 centreline `thruster_m` | 440/348 | 320/96 (66) | paired reactors, 3×3 hangar, stacked crew deck (lab/drone bay/drone factory), paired fuel tanks/quarters/cargo holds/shields, bridge cockpit/medbay/brigs, paired sensor_l and weapon pods, 3 docking clamps; 19 rooms |

`station()` (immobile orbital hub with `st_dock` ports at (3,9),(6,9),(9,9)) and `wreck()` (broken,
core-less) are unchanged in role and layout. Regression coverage lives in
`tests/suites/test_ship_design.gd` (615 checks: all-six-ship thrust coverage/symmetry/power/heat
budget, strict top/bottom RCS balance, longitudinal occupancy symmetry, role-matched mirrored cells,
no isolated protrusions, connected hull and continuous centre spine, interior core reachability,
structural cells) and `tests/suites/test_flight_movement.gd` (341 checks: all six defaults fly in
four directions without spin, sustained reverse/strafe power/heat/hull checks, RCS draw scaling,
embedded-thrust proof on synthetic hulls, a layout symmetry/RCS balance regression, plumes/puffs
and tutorial/controls copy).

### Embedded thrust, builder coverage and shipwright tutorial redesign

- **Truly embedded thrust physics:** `Vessel._integrate_forces` has no main-engine fly-by-wire
  vector fill. An omni RCS quad (`omni: true`) pushes every local axis with balanced thrust through
  the centre of mass (no stray spin when sliding/backing); a directional thruster pushes only along
  its facing/arrow, applies force at its own off-centre position (real torque) and draws power/heat
  only when the commanded local input has a positive component along that facing. A forward-only
  hull asked to reverse or strafe produces zero force, zero thruster power/heat, no plume and no
  spin. `brake` simply requests thrust opposite local velocity, so only installed thrusters pointing
  that way can slow the drift: an RCS/default ship can cancel any drift, while a forward-only ship
  cannot cancel forward or sideways drift (its forward engine does oppose backward drift).
- **Builder stats and compass:** the STATS panel has a `THRUST COVERAGE` heading/hint and labeled
  `Forward`, `Reverse`, `Left`, `Right` bars. Any axis with zero actual thrust shows a loud red
  `NO THRUST` label (with a tooltip explaining which direction cannot be flown), not a faint dash.
  The canvas draws a low-clutter four-axis thrust compass in the top-right corner, with arrow
  lengths sized to actual fwd/rev/left/right stats, red crosses for missing axes and an explicit
  `NO THRUST: …` / `ALL DIRECTIONS COVERED` footer; it reads live `compute_stats()` so edits update
  it immediately. Placed thrusters, placement/move ghosts and mirror previews all show the same
  thrust arrows (four-way for RCS quads, single arrow along facing for directional thrusters).
- **Non-blocking validation warnings:** `BuilderModel.validate()` adds warning items (never errors;
  Apply stays enabled) for mobile kinds with parts: one consolidated `No thrusters: this vessel
  cannot move - add a directional thruster or an RCS quad` when nothing produces thrust, otherwise
  one actionable warning per uncovered direction (forward/reverse/left/right) naming the RCS quad
  or the correctly facing directional thruster fix. RCS quads clear all four warnings live;
  stations and empty drafts are skipped. Part tooltips/inspector lines now describe RCS quads as
  embedded omnidirectional thrust and directional thrusters as pushing along their arrow/facing.
- **Onboarding copy:** Orin Kade's First Refit chapter and the dock/pilot hints teach the scheme:
  press `B` for the builder, `STATS` lists Forward/Reverse/Left/Right, RCS quads push every
  direction, directional thrusters only push along their arrow/facing, `NO THRUST` means you cannot
  move that way, check validation warnings and Apply. When a tutorial is active the builder shows a
  prominent shipwright banner with the same 4-way coverage/validation reminder. The controls sheet
  footer explains reverse/strafe need thrusters or an RCS quad pointing that way (defaults have RCS,
  custom hulls may not). Tutorial step IDs/count (26) and progression logic are unchanged.
- **Tests:** `test_flight_movement` 341 checks (embedded-thrust synthetic forward-only vs directional
  hulls, RCS draw scaling, brownout without vectoring, RCS-only puffs vs directional plumes, tutorial
  copy), `test_builder` 688 checks (missing-direction/no-thruster warnings, RCS clearing warnings,
  non-blocking Apply, NO THRUST labels, compass/arrow helpers, tooltips/inspector, live builder
  banner/ghost preview), `breaker/physics/flight` 23 checks (forward-only brake/strafe/reverse
  semantics restored). Full headless suite: **54 suites, 19,291 checks, 1 failed** — the only miss
  is the pre-existing `test_vessel` 2000-part per-tick perf threshold on this machine (2302 µs vs
  1000 µs; HEAD baseline `vessel.gd` measured 2313 µs), all other suites green. Legacy
  `Vessel.MANEUVER_*` constants remain declared only as compatibility references for
  `tests/suites/test_ship_design.gd`, which is outside this pass's file ownership; flight physics
  no longer reads them.

### Friend PR #1 merged: benchmark suite, F3 perf overlay, rendering optimizations, Vulkan Forward+

Merged `franktheglock/quietloom` PR #1 (commit `9f223f7`) on top of the redesign pass 2 work:

- **Built-in 4-stage benchmark** (`src/core/benchmark_runner.gd`, `src/ui/benchmark_screen.gd`):
  Space Flight, Heavy Combat & FX Storm, Ship Interior & GI, and Planet Surface stages with
  wall-clock pacing, FPS / 1% low / avg-p50-p95-p99-max frame times, draw calls, memory,
  sparklines, delta vs. previous run, and timestamped JSON reports in `user://benchmarks/`.
  Open from the Main Menu (Benchmark), Pause Menu, Settings → Graphics, or launch with
  `-- --benchmark`.
- **Live performance monitor overlay (`F3`)**: FPS, 1% low, P95/max frame time, 180-frame
  sparkline, CPU/GPU stats, world telemetry, GI state and perf tier; toggle also lives in
  Settings → Graphics → *Performance overlay [F3]* (`Settings.show_perf_overlay`). Zero draw
  cost while hidden.
- **Rendering and streaming optimizations**: 60 Hz GI cascade cap with camera-delta UV
  reprojection on intermediate high-FPS frames (`gi.gd`, `gi_bridge.gd`, `composite.gdshader`);
  batched FX quads and thruster plumes via `RenderingServer.canvas_item_add_triangle_array`
  (one GPU draw call per texture instead of per-particle transform breaks); flora shadow
  batching + off-screen culling; budgeted chunk streaming (1 synchronous chunk build per frame
  while panning in live windowed play) + hidden off-screen chunk sprites.
- **Renderer**: `project.godot` now defaults to Vulkan **Forward+** (`forward_plus`, `mobile`
  fallback) instead of GL Compatibility. Verified windowed on Vulkan 1.4 Forward+; the built-in
  standard benchmark on this machine (RX 9070 XT, 1600×900) reported ~220 avg FPS / ~89 1% low
  overall (Space Flight ~437, Combat & FX ~327, Interior & GI ~435, Planet Surface ~95 avg).
- **Compatibility with pass 2**: merged cleanly with the persistent start, 2.5D depth toggle
  (`view_25d`), weather/hazard fairness and guided takeoff changes; full suite after merge:
  **48 suites, 17,421 checks, 0 failed** (includes new `test_benchmark`, 24 checks).

### Rendering options pass: rendering backend, ray/path-traced 2D GI, FSR 1.0 and upscaler settings

Added under Settings → Graphics (all persisted in `Settings`):

- **Rendering backend — Vulkan / DirectX 12 / OpenGL:** dropdown lists *Vulkan (Forward+)*
  (default), *DirectX 12 (Forward+)* (Windows; same Forward+ renderer through Godot's D3D12
  driver) and *OpenGL (Compatibility)* fallback. Selecting a backend saves `Settings.render_api`
  and **Restart & Apply** relaunches the game with `--rendering-driver` / `--rendering-method`
  while preserving project path and user arguments (`Settings.build_relaunch_args` /
  `ensure_project_path_args`). The selected backend is also applied automatically on the next
  launch if it differs from the running driver. Verified windowed: Vulkan 1.4 Forward+ and
  Direct3D 12 12_0 Forward+ on Radeon RX 9070 XT (both run the FSR shader and RT GI fine).
- **Ray tracing / Path tracing (software 2D light transport):** new toggles `ray_tracing` and
  `path_tracing` drive new GI quality tiers `GI.QUALITY_RT` (7 cascade levels, 3 px probe base,
  denser ray intervals/distance field) and `GI.QUALITY_PATH` (7 levels, 2.5 px probe base,
  higher distance-field resolution) in the radiance-cascade GI. They enable GI automatically,
  are mutually exclusive, and override preset GI quality. **Honest scope:** Godot 4.8's 2D
  canvas renderer has no hardware GPU ray tracing / path tracing (DXR / Vulkan RT) pipeline, so
  these run as high-density software 2D ray-marched global illumination, not 3D path tracing.
- **FSR 1.0 2D spatial upscaler:** `Settings.upscaler = "fsr1"` attaches a custom
  `src/gfx/shaders/fsr1_2d.gdshader` canvas pass to the world display implementing AMD
  FidelityFX FSR 1 (EASU 12-tap edge-adaptive spatial upsampling + RCAS contrast-adaptive
  sharpening, MIT-licensed algorithm ported to a single Godot 2D shader; HUD stays crisp).
  Pair with the existing Resolution scale slider below 100% for real reconstruction from a
  lower internal resolution. Verified at 0.75× on Vulkan and D3D12 via the built-in screenshot
  harness (`tests/reports/render_fsr_rt.png`).
- **Temporal 2D upscaler (motion vectors + TAA + RCAS):** third selectable upscaler mode
  (`Settings.upscaler = "temporal"`, `TemporalUpscaler` + `temporal_2d.gdshader`). It renders the
  low-res world into a ping-pong HDR history pair at window resolution and reprojects the
  previous resolved frame using:
  - analytic **camera reprojection** (pan + zoom) for the static world, terrain and background;
  - **per-object world-space motion vectors** drawn into a low-res RG-encoded MotionMap for moving
    vessels, orbiting planets/moons and the player character on a planet surface (world-space
    deltas → signed UV motion, ±0.0156 UV range with 32× encoding).
  History is clamped to the current frame's local raw-colour neighbourhood and weighted reactively
  (`exp(-colour_diff*14)`) so cuts, teleports, warp/system changes, viewport resizes and fast
  objects do not ghost; the current frame is reconstructed with FSR 1 EASU + RCAS before blending.
  HUD/UI stays crisp. **Honest scope:** this is a custom 2D temporal resolve built on the FSR 1
  EASU/RCAS algorithm — not AMD FSR 2.2/3/4 or NVIDIA DLSS, which require engine-integrated
  depth/motion-vector pipelines, frame generation or NVIDIA's proprietary NGX SDK. Verified
  windowed under Vulkan and D3D12 at 0.75× with no shader errors (`tests/reports/render_temporal.png`).
- **FSR 2.2 / FSR 3 / FSR 4 / NVIDIA DLSS:** listed in the Upscaler dropdown as **unavailable**
  (disabled entries) with an explanatory note. FSR 2.2/3/4 need temporal motion vectors/frame
  generation and FSR 4/DLSS need proprietary SDK/NGX integration that Godot 4.8's 2D renderer
  does not expose; no fake toggles were wired for them.
- **Tests:** `tests/suites/test_rendering_options.gd` (90 checks) covers defaults, labels, API
  availability, relaunch argument building/project-path injection, SettingsScreen controls
  (including disabled entries and mutual exclusion), GI quality mapping/rebuilds at RT/PATH, FSR
  shader attach/detach, motion-vector encode/decode/reprojection math, temporal resolve activation,
  ping-pong history buffers, motion-map sizing and moving-ship motion vector emission. Full suite:
  **49 suites, 17,511 checks, 0 failed**. Screenshots: `tests/reports/render_settings.png`,
  `tests/reports/render_fsr_rt.png`, `tests/reports/render_temporal.png`.

### Friend PR #2 merged: CRT terminal UI redesign (amber phosphor menus, CRT backdrops, icon HUD)

Merged `franktheglock/quietloom` PR #2 (commit `aa72d07`) on top of the Nimbatus-style ship pass 3:

- **Menus/modals as a salvaged ship console:** shared CRT shader include (curvature, scanlines,
  aperture mask, bloom, rolling hum band, flicker/power-on warm-up), `crt_feed` shows the paused
  game tinted/dimmed behind modals, `crt_tube` + procedural `loom_field` render the animated title
  backdrop at 640×360. Bundled OFL **VT323** display font for titles; menu rows are inverse-video
  amber terminal rows with a blinking block cursor.
- **Restyled screens:** main menu, pause, settings, inventory, services, market, missions,
  logbook, galaxy/tactical maps, death, epilogue, name prompt, benchmark, decipher, base panel
  and onboarding cards. Filler text removed (no boot log/status bar/footers/key-hint lines).
- **New settings:** *CRT screen effects* (`Settings.crt_effects`, default on) and *Reduce motion*
  (`Settings.reduce_motion`, default off). CRT auto-disables at perf tier ≥ 2. Both toggles live
  alongside the existing *2.5D depth* and *Performance overlay [F3]* in Settings → Graphics.
- **Gameplay HUD:** unified vector icon set (`src/ui/hud_icons.gd`) for hull/shield/power/heat/
  fuel/health/O2/hazard/cargo/credits/fleet/contracts/speed; toasts are typed terminal log lines
  that fold repeats into xN counters; amber radar with rotating sweep and flare blips; key-cap
  prompts (`[F] LEAVE COCKPIT`, `HOLD [F] HACK REACTOR`); binding bar shows only bound slots;
  meter label/bar overlap fixed; interior room tags shrink/skip when they don't fit.
- **Compatibility with ship pass 3:** merged cleanly with the persistent home start, Kestrel
  Pathfinder, orbital-hub station, merged-hull silhouette/2.5D depth, weather/hazard fairness,
  F3 overlay and benchmark. Full suite after merge: **48 suites, 17,421 checks, 0 failed**
  (all 48 suites unchanged in count; PR updated `test_flight` quit label to case-insensitive).
- Verified windowed on Vulkan Forward+: title screen, settings panel and start HUD screenshots
  captured to `tests/reports/crt_menu.png`, `crt_settings.png`, `crt_start.png`.

### Ship pass 3: Nimbatus-style ship system, station and starting-area overhaul

**What was studied in the installed Nimbatus (`A:\steam\steamapps\common\Nimbatus\Windows64`):**
- `Assembly-CSharp.dll` metadata (extracted with `dnfile`) shows the drone builder is a free-form
  attachment tree, not a fixed grid: `DronePart` has `ParentDronePart`, `Children`, `Joint`,
  `AddChild`/`SetParent`/`PreviewParenting`, overlap checks (`ShouldBePlaced`, `IsOverlapping`,
  `CheckOverlap`), `FlipVertically`/`FlipHorizontally`, rotate-left/right and per-part skins
  (`DroneSkin`, `SkinRotation`, `SkinFlippedX/Y`, `SkinPivot`, `SkinZOrder`). Parts form the tree
  categories `EDronePartType`: BasicPart, Weapon, Thruster, DefensePart, Battery, FuelTank,
  MechanicalPart, SensorPart, LogicPart, HarvestingPart. `DronePartData` serialises a root part +
  children with skins, and `DronePartTemplateManager`/`DronePartTemplateData` save reusable
  sub-assemblies as zipped templates with an image.
- `ECoating` adds per-component heat/cold/friction coatings; weapons are assembled from
  emitters + ammunition + upgrades (`Weapon`, `Ammunition`, `WeaponPreset`, `EWeaponType`,
  `EWeaponAttributeType`); the last two weapon slots/keys are bindable (`KeyBindingUi`); the
  workshop has `UndoManager`, `DisplayGrid`, centre-of-mass, velocity/angular-velocity and
  overlap overlays, test-drive toggles (gravity/enemies/air resistance) and preconditions such
  as `DroneSize`, `DronePartCount`, `AffordDeployCost`.
- Art direction from the installed reference screenshots and part atlas: dark slate/gunmetal
  chunky plates with thick ink outlines, functional modules as dark casings with saturated
  glowing cores (cyan solar/glass, amber reactors, green/cyan engine glow, red weapon parts),
  exposed lattice trusses, and a teal blueprint drafting grid in the workshop.

**How that was translated into QUIETLOOM (grid + interior simulation kept intact):**
- **Material system:** `ArtStyle` part palettes were rewritten to the Nimbatus material language
  (dark gunmetal/steel hull and armour, tinted engine/power/defense/control/cargo/weapon
  casings, bright emissive cores and cyan solar/glass). `PartPainter.frame` now draws a bold
  2px ink outline on every part; hull slabs are calmer and more beveled; solar arrays use dark
  steel bezels with bright blue cells. Re-baked `assets/generated/parts*.png` (`bake_art --parts`).
- **Merged-hull rendering (`ShipSilhouette`, `VesselHull`):** every vessel/enemy/station gets a
  cached white silhouette mask built from its actual part alpha shapes and dilated 3px. VesselHull
  draws a bold ink contour, a world-space cast shadow and a 3-layer extruded sidewall from that
  mask (counter-rotated so the light stays top-left while the ship spins — real 2.5D depth).
  The builder draws the same silhouette behind the blueprint so the design reads as one chunky
  machine. Huge stress designs (>600 parts / >1200 cells) skip the pixel pass to keep the editor
  fast (5000-part open: ~190 ms).
- **Kestrel Pathfinder:** the starter exterior was rebuilt again as a genuinely modular 14×9
  craft around a central warp core, a single-cell corridor spine with upper/lower quarters +
  medbay + cargo + reactor pods, dorsal and ventral solar outrigger pods held off the hull by
  exposed trusses, fuel tank/battery/radiators, shield, gyro, cockpit + sensor + pulse laser
  nose, ventral airlock and docking clamp. After the all-direction balance pass it carries twin
  `thruster_m` engines plus 4 symmetric rear-corner RCS quads: 58 parts, 11 rooms, mass 312,
  thrust F/B/L/R 24800/8800/8800/8800, accel 79.5 px/s², power 204/185 (battery 200), heat
  cap/dissipation 160/48, HP 4350, 900 sensor, 150 shield, validation clean with no warnings.
  `test_redesign` bounds/cargo/room checks still pass; airlock (3,6), docking clamp (8,6) and
  warp drive (1,4) cells are unchanged.
- **Meridian Station / orbital hub:** `ExampleDesigns.station()` is no longer a filled 15×9
  rectangle. It is now a 16×10 plus-shaped orbital hub: `st_core` inside a walkable hull ring,
  `st_hangar` on the north arm flanked by solar wings, `st_market` + `st_missions` on the west
  truss arm, `st_shipyard` + `st_reactor` on the east arm, `st_bar` + `st_crew` + `st_dock`
  ports south, cargo/medbay rooms, solar wings and point-defence pulse turrets; 47 parts,
  13 rooms, 15 service props. This also cut station draw/silhouette cost vs the old 135-part block.
- **Starting view fixes:** home spawn is 700 px directly left of Meridian Station; home station is
  level (rot 0) and the ship faces true station centre with rot 0, so the opening view is a clear
  horizontal Pathfinder with the orbital hub dead ahead. Fixed a latent `StarSystem` bug where
  merely being within 3 km of a planet's atmosphere switched the planet to surface mode and made
  its global `CanvasModulate` dusk tint darken the whole star system (now surface mode only starts
  inside the atmosphere). Fixed `ExampleDesigns.station()` so the home station stays clear of the
  homeworld atmosphere at the new spawn.
- **Other Nimbatus-inspired gameplay/visual fixes:** `SurfaceWalk.find_spawn` now prefers a hatch
  tile with at least one open cardinal step (leaving the ship never drops you in a pocket); fixed
  an asteroid-field radius unit bug in `AsteroidFieldNode._carve_blob` (pixel distance compared to
  tile-space radius), so asteroid fields now contain real multi-tile rock blobs instead of
  1-tile stubs.
- **Builder:** Nimbatus-blueprint teal drafting field with brighter cyan grid lines, merged ink
  silhouette + soft shadow behind the design, neutral-steel hull palette, all existing tools kept
  (drag-move, paint, mirror, rotate, copy/pick, undo/redo, COM marker, stats, validation, test fly,
  save/load/export/import). The grid/interior architecture was kept instead of adopting Nimbatus's
  free-form fragile-joint tree because QUIETLOOM's walkable ship interiors, rooms, crew and
  docking/boarding tests depend on cell occupancy; the free-form tree/skins/coatings/templates are
  documented as the reference model, while the merged-hull silhouette acts as our visual "skin".
- **Tests:** full suite after this pass: **48 suites, 17,421 checks, 0 failed**. Screenshots
  refreshed: `tests/reports/redesign_builder.png`, `tests/reports/redesign_start.png`.

### Latest pass: persistent start, Nimbatus-inspired exterior/art, guided takeoff and 2.5D depth

- **Persistent starting area ("Meridian Anchorage"):** every galaxy seed starts in the same
  handcrafted home system — fixed name, sun, station names/positions, planet orbits, asteroid
  fields, homeworld and spawn point. Your loaner Pathfinder spawns 700 px directly left of **Meridian Station**
  (visible on screen, level nose pointing at the station) beside **Kade's Yard**. Only the planets
  themselves vary with the seed: terrain seeds always differ, non-homeworld biomes/descriptions
  vary, while planet II is always the safe **verdant homeworld** used by the first landing lesson.
  Pre-onboarding saves are treated as already onboarded instead of being forced back into Chapter 0.
- **Nimbatus-inspired Pathfinder exterior (superseded by ship pass 3):** the starter was first
  reshaped into a modular multi-room craft and has since been rebuilt as the 14×9 Kestrel
  Pathfinder (58 parts, 11 rooms, forked engine cluster, solar outrigger pods on trusses).
- **Art/readability pass:** cleaner Nimbatus-style hull plates (no repeated circuit-plate motif),
  punchier saturated module palette, colour-correct faction station paint (Meridian blue, Rust
  red, Vael green, Korrun violet), baked into the part atlas (`tools/bake_art.gd --parts`).
- **2.5D depth pass** (Settings → Gameplay → *2.5D depth*, on by default): extruded sidewall
  silhouettes + soft cast shadows under every ship, enemy and station (`VesselHull`), drop shadows
  under characters, combined with the existing normal-mapped parts, GI, emissive glow, layered
  parallax backgrounds and dynamic interior zoom. Toggle off for classic flat pixel rendering.
- **Guided takeoff:** pressing `L` while landed now runs a short ascent animation that lifts the
  ship out of the atmosphere and places it in open orbit above the planet — no guessing which way
  is "up" or getting stuck running into scenery. Landing approach shows contextual prompts
  (`Slow below 140 (Space) to land`, then `L: Land on <world>`). Tutorial gains a
  **"Board your ship and take off"** step with a waypoint back to your ship.
- **Weather & hazard fairness:** parked/landed (frozen) ships are sheltered and never chewed up by
  storms; severe weather triggers a clear warning toast (and storms only damage exposed ships).
  On foot, active hazards show a prominent top-centre alert (`SUIT HAZARD: … protection 64%`)
  with the exact fix ("return to your ship, F to board, L to take off"), and staged toasts fire
  when protection starts draining, runs low and depletes. The tutorial homeworld is always safe
  (verdant, breathable, no hazard) so the first planet lesson cannot kill a new player by surprise.
- **Nimbatus reference:** the Nimbatus site (`nimbatus.ch`) and the locally installed game were
  used as inspiration for the modular silhouette, bright part colour language, bold dark outlines,
  clean hull plates and 2.5D depth presentation. No Nimbatus assets were copied into the project.


The current build starts with a **guided, NPC-driven onboarding** instead of dropping you into a
hostile fleet:

- **Fresh start:** 150 cr, a small starter kit and a roomy 13×7 **Wren-class Pathfinder** (Kestrel layout, 14×9, 58 parts,
  twin main engines + 4 symmetric RCS quads for true all-direction flight) with
  11 interior rooms (corridor, cockpit/helm, quarters, medbays, cargo holds, reactor rooms,
  airlock). Home space is calm: no ambient pirate/fleet waves until the combat chapters unlock
  them in dangerous systems.
- **Intro card + NPC comms:** *Mara Voss* (Guild dispatcher), *Orin Kade* (shipwright),
  *Juno Pell* (quartermaster), *Tarn Ives* (prospector), *Sefa Orr* (gunnery), *Kael Ryn*
  (salvage broker) and *Lio Marrow* (archivist) call you on comms, teach one thing at a time and
  hand out the tutorial contracts. The intro can be skipped to free flight from the card.
- **26-step onboarding:** one-action lessons across 7 chapters, with per-step progress dots
  (`CH n / 7`). Onboarding now includes assisted docking near a station/derelict hull, fragile
  practice targets staged beside the pilot, an ore-vein waypoint on the homeworld, single-visit
  builder refit, warp fuel kept in ship cargo across station docking and refits, a guard that
  keeps the loaner's Warp Drive fitted during the lessons, and a signal-echo wreck staged near
  the first warp arrival point. The First Refit chapter teaches embedded thrust construction:
  `B` opens the builder, `STATS` lists Forward/Reverse/Left/Right, RCS quads push every direction,
  directional thrusters only push along their arrow/facing, `NO THRUST` means the ship cannot move
  that way, and validation warnings should be cleared before Apply; the dock/pilot hints and
  controls footer note that reverse/strafe need thrusters or RCS pointing that way (the loaner has
  RCS quads, custom hulls may not).
- **Always one objective + waypoint:** a compact objective card sits top-right; a single amber
  waypoint marker/distance (or edge arrow) points at the next thing; contextual hints disappear
  once done. The HUD only reveals widgets as chapters unlock them.
- **Chapters:** Wake Up (dock, walk ship, station services) → Scrap & Craft (scan/board/loot a
  derelict, return, land, mine, craft) → First Refit (builder) → First Blood (practice drone,
  pirate scout, first crew hire) → Living Ship (waypoint autopilot, board & claim a raider) →
  The Signal (first warp, scan) → Free Play.
- **Crew with perks:** hire specialists at **Station Services → Crew Office**. They stand at
  posts inside your ship (talk with `F`) and grant perks:
  - **Pilot** — set a waypoint on the tactical map (`T`, then `B`); the ship flies itself there,
    even while you walk around the ship.
  - **Gunner** — auto-fires your bound weapons at hostile ships in range while you pilot.
  - **Engineer** — repairs damaged hull parts over time.
  - **Medic** — heals you on foot while aboard.
  - **Scavenger** — +25% loot from crates and scrapped wrecks.
  Press `C` for the crew panel; hired crew show floating name tags inside your ship.
- **Interior detail & dynamic zoom:** walking inside a ship lets you zoom much closer (wheel up
  to ~9×; standing still eases in, walking eases back out) with crisp nearest-filtered pixel art
  for doors, bunks, medbeds, crates, reactors and crew. Use `V` to step out of your ship while
  docked at a station (where `F` opens Station Services), or `F` in open space.
- **Mouse-tracking turrets:** player-piloted weapons aim at the cursor by default; toggle in
  **Settings → Gameplay → Turrets follow cursor**.
- **H toggles the Controls sheet** (only unlocked controls shown) and `C` toggles the crew sheet.
- **4K backdrops:** the three painted nebula skies are now 4096×4096 textures
  (`tools/make_4k_textures.py`), lazy-loaded so startup stays fast. Pixel-art atlases, tiles and
  icons stay at native pixel resolution and render nearest-neighbour so they stay crisp on a 4K
  display; fullscreen uses your display's native resolution (3840×2160 on a 4K monitor).
- **Adaptive performance:** a frame-time watchdog automatically sheds GI, glow, FX lights and
  redraw rate if frames stay slow (Settings → Adaptive performance, on by default); HUD redraws
  at 30 Hz. `tools/perf_probe.tscn` measures per-scene frame times.
- **Save isolation:** automated/headless runs write to `user://saves_test/`, never your real
  campaign saves. Creative/sandbox cheats are only enabled with the `--creative` CLI flag.

See `FRIEND_GUI_BRIEF.md` for the GUI architecture, style palette and good places to help.

## Default controls

Every action is rebindable in **Settings → Controls** (click a binding, press a key or mouse button;
Esc cancels; amber means changed from default; one physical input drives one action). Bindings use
physical key codes, so WASD stays in the same place on any keyboard layout.

### Flying (pilot mode)

| Action | Default | What it does |
|---|---|---|
| Thrust forward / back | `W` / `S` | Accelerate along the nose / reverse. |
| Turn left / right | `A` / `D` | Rotate (reaction wheel / gyro torque, scaled by mass). |
| Strafe left / right | `Q` / `E` | Lateral thrust from RCS quads (all built-in mobile ships carry them around the hull). |
| Boost | `Shift` | Extra thrust, burns boost fuel. |
| Brake | `Space` | Flight assist; counter-thrust to come to rest. |
| Fire bound parts | `LMB` | Fires the part(s) bound to slot `part_1` (you can also press slots directly). |
| Fire-group slots | `1 2 3 4 5 6 7 8 9 0 - =` | Fire any part bound to that slot in the Builder. |
| Target next hostile | `Tab` | Cycles hostiles inside your sensor range (starter sensor: 900 px). |
| Camera zoom | Mouse wheel | Nudge the follow camera in/out within its limits. |
| Dock / interact | `F` | Dock to a nearby clamp target; docked at a station tap to open Station Services; docked at a wreck tap to board it; in open space tap to leave the cockpit. Hold `F` to undock. |
| Walk ship while docked | `V` | Step out of the pilot seat into your own ship interior while clamped to a station. |
| Controls sheet / Crew panel | `H` / `C` | `H` shows only the controls unlocked so far; `C` shows hired crew and perk status. |
| Land / take off | `L` | Land when low and slow over clear ground; press again to lift off. |
| Scan | `R` | Scan the highlighted target (ship scanner, 0.7 s channel). |
| Galaxy map | `M` | Open the star map (pan, zoom, select, warp). |
| Logbook | `J` | Discovery logbook, story signal trail, rename entries. |
| Inventory | `I` | Resources, crafting, upgrades and blueprint unlocks. |
| Tactical map | `T` | Paused system overview: select own ships/drones, issue orders, take control. Press `B` at the cursor to set a navigation waypoint (a hired Pilot flies you there). |
| Extra turret / cursor aim | `LMB` / `Q E` | Player weapons track the mouse cursor by default (`pilot_turrets_follow_mouse`). On foot inside a ship, the mouse wheel zooms in for details. |
| Builder | `B` | Edit the current ship (free in Creative; paid from inventory in normal play). |
| Pause menu | `Esc` | Resume, Builder, Controls, Settings, Main Menu, Quit. |

### On foot (inside ships/stations or on a planet surface)

| Action | Default | What it does |
|---|---|---|
| Move | `W A S D` | Walk. |
| Sprint / Sneak | `Shift` / `Ctrl` | Faster but noisier / slower and quieter. |
| Fire | `LMB` | Shoot the current weapon. |
| Aim / cycle gadget | `RMB` | Cycle gadgets; on a planet surface hold `RMB` to mine the targeted tile. |
| Melee | `V` | Silent melee strike / takedown. |
| Reload | `R` | Reload the current gun (also the Scan binding; on foot `R` reloads). |
| Gadget | `G` | Use the selected gadget (Frag, EMP, Smoke, Breach charge). |
| Weapons 1–4 / consumables 7–9 | `1`–`4` / `7`–`9` | Switch pistol/SMG/shotgun/rifle; use medkit / O2 / power cell from the inventory. |
| Interact / hack / use | `F` | Use terminals, loot crates, harvest flora, collect drops, board your ship, hack doors/turrets/helms (hold), claim/scrap derelicts in flight. |
| Base build mode / panel (surface) | `B` / `U` | `B` toggles planet base build mode (`LMB` place, `RMB` remove, wheel/keys cycle part); `U` opens the Base panel near a module. |
| Pause-and-aim | `Space` | Freeze time on foot; LMB queues a shot, RMB queues a move (up to 3), Backspace clears, Space/Enter executes. |
| Inventory / Logbook / Tactical / Pause | `I` / `J` / `T` / `Esc` | Same screens as in flight. |

### Screens

- **Builder:** `LMB` place/select, drag to paint, `RMB` remove, `MMB` pan / `P` pick, `R` rotate ghost,
  `Shift+R` rotate hovered part, `M` mirror, `X`/`Del` remove selected, arrow keys pan, mouse wheel
  zoom, `F` fit, `Ctrl+Z` / `Ctrl+Y` undo/redo, `Ctrl+S` save dialog, `1`–`0 - =` bind hovered part to
  a fire slot, `Esc` cancel/close.
- **Galaxy map:** drag or `WASD` pan, wheel zoom 0.5×–3×, click select, `Enter` or the WARP button to
  jump, `M`/`Esc` close.
- **Logbook:** `Up`/`Down` select, `Tab`/`Shift+Tab` change category, `Enter` rename an entry,
  `J`/`Esc` close.
- **Name prompt:** type a name, `Enter` confirm, `Esc` keep the generated name.
- **Pause-and-aim:** `LMB` queue shot, `RMB` queue move, `Backspace` clear queue, `Space`/`Enter`
  execute; "Pause-and-aim auto pause" in Settings re-engages the pause after each batch.
- **Inventory:** mouse/tabs for Resources, Craft, Upgrades, Blueprints, transfer ship cargo; `I`/`Esc`
  close.

- **Tactical map (`T`):** paused system overview. Left-click selects an owned ship/drone or target;
  right-click issues contextual orders (move, attack, guard, mine, salvage, return); keys switch
  order modes/take direct control; the side panel lists your fleet with hull/shield/order/crew and
  enemy contacts. `T`/`Esc` closes and resumes.
- **Mothership, drones and fleets:** claim captured/derelict ships with `F` near a wreck or via the
  helm/`Hacking.apply claim`, hire crew (mechanics repair out of combat, gunners boost fire rate,
  marines defend against boarders) at station crew offices or the mothership crew office, and launch
  drones/ships from `drone_bay` / `hangar` capacity (example: the Loom Mothership design). Drones
  can be piloted directly (switching your active vessel; `PM_DRONE`) or given move/attack/guard/
  mine/salvage/return/auto orders; the drone factory builds drones from blueprints/resources.
  Hostile fleets (carrier + escorts + drones) spawn in paced waves, escort their carrier, focus your
  ships and try to board you when you are disabled/slow; they despawn when far or defeated and all
  state persists via the `fleet` save provider (`data/fleet.json`).

---

## Game systems in plain language

### Flight, seamless landing and star systems

- One continuous 2D world per star system: no scene change between space and a planet surface. A
  planet is a huge flat disc (radius 9,000–18,000 px) at its orbital position; flying onto it *is*
  descending onto it. The camera never rotates; ship-local `+X` is forward.
- Thrust, turn and strafe come from real parts and movement is **embedded**: there is no
  main-engine fly-by-wire vector fill. Thrusters push at their own positions, so off-centre
  directional engines spin you; reaction wheels and RCS counter torque up to their capacity. An
  **RCS quad** (`omni`) pushes every local direction (forward/reverse/left/right) with balanced
  thrust through the centre of mass (no stray spin when sliding or backing up), while a
  **directional thruster** pushes only along its facing/arrow and applies its force off-centre at
  its own position. A forward-only hull asked to reverse or strafe produces zero force, draws no
  thruster power/heat, shows no plume and does not spin. **Brake** fires only installed thrusters
  pointing opposite local drift: an RCS/default ship can stop any drift; a forward-only ship
  cannot cancel forward or sideways drift (its forward engine does oppose backward drift). Every
  built-in mobile default (Starter, Pathfinder, Gnat Drone, Gunship, Hauler, Mothership) is
  Nimbatus-style omnidirectional, with RCS quads around the hull providing real
  forward/reverse/lateral jets. Power, heat, fuel and ammo are real limits. Boosting burns fuel;
  normal flight does not.
- Approach a planet and the atmosphere ring zooms the camera in, tints the view and streams terrain
  chunks around you. Press `L` low and slow over clear, solid ground to land; press `L` again to take
  off. Terrain collisions apply to projectiles while over the ground.
- Star systems contain a star with corona heat, planets and moons (each a real streamed surface),
  asteroid fields made of destructible `TileWorld` rock, stations, derelict wrecks and anomalies
  (lenses, quiet pockets, cradles). Asteroids and stations are solid; stations are real vessels with
  interiors you can dock to and walk through.
- Use the **Galaxy Map** (`M`) to inspect 500 seeded systems, warp-range rings, danger, economy and
  faction labels, and to jump. Warping needs a **Warp Drive** and enough range plus warp fuel; range
  and fuel are shown on the map. The galaxy map also draws your discovered renames and the signal
  trail of the mystery.

### Modular ship builder and blueprints

- Open the builder with `B` while piloting (stand up and sit at the helm first if you are on foot).
  It edits a working copy of the current ship through `BuilderModel`; Apply rebuilds your vessel, and
  Cancel discards. `Test Fly` lets you try a design.
- Place, remove, rotate, pick and drag-paint parts on a 32 px grid from 66 part definitions across
  structure, propulsion, power, defense, control, cargo, weapons, utility, crew, logic and station
  categories. Multi-cell parts, mirror symmetry, hull paint and per-part paint are supported.
- The live stats panel tracks mass, acceleration, turn rate, power generation/draw, heat, shield,
  cargo, fuel, part count and cost, plus a `THRUST COVERAGE` block with labeled
  `Forward` / `Reverse` / `Left` / `Right` bars: any direction with zero actual thrust shows a loud
  red `NO THRUST` label with a tooltip (RCS quad pushes every direction; directional thrusters push
  only along their arrow/facing).
- The validation panel lists clickable errors/warnings (missing core, disconnected parts, blocked
  weapons/thrusters, ...). Builder warnings are advisory and never disable Apply: a mobile design
  with parts gets one `No thrusters: this vessel cannot move - add a directional thruster or an RCS
  quad` warning when nothing produces thrust, or one actionable `No reverse thrust` / `No left
  thrust` / `No right thrust` / `No forward thrust` warning per uncovered direction (add an RCS quad
  or a correctly facing directional thruster); an RCS quad clears all four live. Part tooltips and
  the inspector describe RCS quads as embedded omnidirectional thrust and directional thrusters as
  pushing along their facing/arrow.
- The canvas draws per-part thrust arrows (four-way for RCS quads, single facing arrow for
  directional thrusters) on placed parts, placement/move ghosts and mirror previews, plus a compact
  top-right four-axis thrust compass with arrows sized to actual fwd/rev/left/right authority, red
  crosses for missing axes and a `NO THRUST: …` / `ALL DIRECTIONS COVERED` footer. Centre of mass
  and weapon/logic links are drawn too. When a tutorial is active the builder adds a shipwright
  banner reminding the player to check all four STATS directions, RCS vs directional arrows,
  `NO THRUST` and validation warnings before Apply.
- **Fire-group bindings:** bind any part to slots `part_1`…`part_12` (keys `1`–`0 - =`); hold/toggle
  behaviour and logic channels are configurable in the inspector. The HUD binding bar shows the bound
  part's own art crop for each slot (and `+N` when several parts share a slot).
- **Logic:** named channels driven by sensors (enemy in range, hull/shield/heat/cargo/fuel
  percentages, timers), gates (AND/OR/XOR/NOT) and any part can be gated by a channel.
- **Weapon mod stacks:** every weapon part has an ordered mod list with stack counts; all mods work
  on all weapons because every weapon fires projectiles through one pipeline.
- **Blueprints:** save/load named designs locally (`user://blueprints/`, hashed filenames so similar
  names never collide), pick built-in examples (starter ship, Gnat drone, Bulwark gunship, Mule
  hauler, Loom mothership, Lantern station, derelict wreck), and export/import shareable `QL1:`
  codes. A `QL1:` code is `QL1:` + base64(zlib-deflated JSON) + a 4-hex checksum; imports validate
  size (1 MiB payload limit), checksum, structure and hostile input safely. Blueprints never store hit
  points.
- In normal play the builder is attached to your shared inventory: added parts cost resources and
  credits, removed parts refund, and locked part blueprints must be unlocked in the Inventory with
  credits. Creative mode (where available) gives free building.

### Combat, weapon mods, part damage and enemies

- **10 weapon cores:** Pulse Laser, Autocannon, Scatter Cannon, Railgun, Missile, Plasma Caster, Arc
  Emitter, Cutting Beam, Mine and Torpedo. Each has damage type, fire rate, projectile speed,
  spread/pellets, ammo/energy/heat costs and sound/visual identity.
- **15 composable mods:** Splitter, Seeker, Ricochet, Penetrator, Blast Charge, EMP Coil, Incendiary,
  Chain Lightning, Gravity Well, Cryo Coating, Corrosive, Proximity Fuse, Nanite Swarm, Overcharge and
  Siphon. Mods are ordered effect objects with hooks (fire/step/hit/end), so combinations such as
  pierce + bounce + split + explosive all compose; stacks are clamped to each mod's maximum and
  projectile/well/descendant budgets are capped.
- Shots are simulated in flat arrays and tested against exact hull cells, terrain tiles, characters
  and pickups. Shield emitters absorb damage (with regen after a quiet moment); armour reduces it;
  parts lose HP. A destroyed part is removed, the ship's connectivity is recomputed, and every
  disconnected group becomes its own vessel fragment (a fragment keeping a core stays alive; others
  become derelicts you can salvage or board). Fire, EMP, heat overheat, collisions and ramming all
  run through the same damage entry point.
- Enemy **AI** flies generated fighter/gunship/station designs with avoidance, facing, firing groups
  and target selection. An **AIDirector** spawns ambient pirate waves and neutral traders in windowed
  play (off in headless tests and `--arena=empty`). The HUD shows hull/shield/power/heat/fuel,
  speed, radar, target bracket/panel, toasts and binding bar. Killing ships drops salvage pickups
  that are pulled in by tractor beams and stored as cargo/resources.

### Interiors, docking, boarding, stealth, hacking and on-foot play

- Every vessel's interior is generated from its own parts: each part cell becomes 4×4 interior tiles
  (8 px) with room types (cockpit, corridor, reactor, cargo, medbay, quarters, airlock, station
  services, ...). Shared room edges get doors; the cut-away view shows rooms, doors, props, machines,
  pileups of crates/bunks/terminals/helms, fog of war for unseen rooms, fire, smoke, breaches and
  atmosphere/pressure per room.
- **Docking:** approach a station, friendly ship or derelict and press `F` when prompted; close to
  the hull (within ~300 px) a forgiving guided clamp eases you into the nearest valid dock pose
  even if you are not perfectly aligned (hostile warships and lesson targets are never auto-docked).
  The guided ease latches you flush and opens matching dock doors on both hulls. Hold `F` to undock.
  You can walk between docked vessels. Warp fuel stays in ship cargo across station docking, and
  docking with a Warp Drive fitted loads banked warp fuel back aboard.
- **Boarding:** leave your cockpit with `F` to stand inside your own ship, or dock and walk into a
  station/wreck/pirate hull. Crewed ships have patrols, guards and civilians with vision cones,
  light/sneak/smoke modifiers, hearing, noise investigation, alert states and internal turrets.
  Sneak (`Ctrl`), use cover and noise, or fight with four guns and melee. Claim a hostile ship at its
  helm once no living hostile crew remains, or sabotage a helm/reactor and hack doors/turrets/terminals.
- **Gadgets:** Frag, EMP, Smoke and Breach charges (`G` use, `RMB` cycle) with timed fuses; breach
  charges cut rooms open and vent pressure. Hull breaches drain suit oxygen in vacuum; fire and smoke
  spread through rooms; sealed doors and life support matter.
- **Pause-and-aim (`Space` on foot):** time freezes, you queue up to three shots/moves with the mouse,
  then execute them in order. Settings can keep re-pausing after each batch.
- **Consumables and suit:** medkit, oxygen canister and power cell are available from the inventory
  (hotkeys `7`/`8`/`9`); suit oxygen drains in vacuum/toxic rooms and refills in pressurised air;
  hazard protection drains in planetary hazards and recharges in safety. There is no hunger.
- **Getting in/out of a landed ship:** on a planet surface the same `F` near your landed ship boards
  it; `L` takes off.

### Procedural galaxy, scanning, logbook and the mystery

- **500-system spiral galaxy** generated from a 64-bit seed (`20261215` by default), with faction
  ownership (Meridian, Rust, Vael, Korrun, and more), economy types, danger ratings, star types,
  0–6 planets with moons, asteroid fields, stations, wrecks, anomalies and twists such as quiet
  pockets. Galaxy connectivity is repaired at generation time so every system is reachable at the
  starter warp range.
- **Discovery scanner (`R`):** in flight the scanner targets what your ship's sensor range sees in
  front of you; on foot it targets nearby flora, creatures, ore, ruins/POIs and the planet under
  your feet. A 0.7 s channel completes a scan. First scans of a kind or body pay credits (wired into
  the shared Inventory wallet) and unlock logbook entries with generated descriptions and facts.
- **Naming:** first discoveries open a name prompt; keep the generated name or type your own.
  Rename any logbook entry later with `Enter`; renamed systems appear on the galaxy map.
- **Logbook (`J`):** browse planets, moons, stars, stations, wrecks, ships, anomalies, flora,
  creatures, minerals, asteroid fields, POIs, species, signals and story entries; search, switch
  categories, read descriptions, facts, rewards and the active **signal trail** hint.
- **The Loom and the Quiet:** the story is a 7-step chain (`lens`, `quiet_pocket`, `ruin`, `relic`,
  `word`, `lighthouse`, `finale`) driven by real gameplay events — scan a Weeping Lens anomaly, enter
  a quiet pocket, scan Lanternkeeper ruins, recover a Relic Shard, learn your first Loomtongue word
  and follow the trail to the Loom Heart. Steps pay credits and can unlock special blueprints
  (`lantern_relay`, `relic_capacitor`). Lore, species and language tables live in `data/lore.json`,
  `data/species.json` and `data/story.json`. Exploration continues freely alongside or after the
  story.

### Survival: inventory, crafting, upgrades, surface walking and mining

- **Shared inventory bank** (`I`): one persistent pool of resources and credits shared across your
  ships, plus a per-vessel cargo hold. Docking at a station automatically transfers your ship's cargo
  into the bank; the inventory header also has a **Transfer ship cargo** button. Four tabs:
  **Resources** (raw, refined, components, ammo, consumables, artifacts with a Use button),
  **Craft** (recipes with have/need colouring and Craft ×1 / ×5 / All), **Upgrades** (gear levels,
  pips, costs, Buy) and **Blueprints** (parts locked/unlocked with part-art icons; unlock with credits).
- **Resources and recipes:** 36 resource definitions; 22 recipes — 7 refining recipes (ore to plates,
  glass, wire, alloys, circuits, carbon fibre), 3 component recipes, 5 ammunition recipes and 7
  consumables (medkit, O2 can, power cell, repair kits, etc.). Crafting consumes inputs atomically,
  plays feedback and is free in Creative.
- **Gear upgrades:** Mining Laser (+35% mining power per level), Harvest Gauntlet (+1 harvest yield),
  Extended O2 Tank (+25 O2), Hazard Shielding (+25 hazard capacity), Weapon Tuning (+15% on-foot
  weapon damage), Kinetic Amplifier (+25% melee), Cargo Rack (+8 cargo cap) and Suit Plating (+8%
  damage reduction). Costs escalate per level and use refined resources plus credits.
- **Planet surface on foot:** while landed, press `F` near the ship to step outside. Walk over the
  streamed terrain with `WASD`; the camera zooms to the surface view. Hold `RMB` while aiming at a
  highlighted solid tile to fire your mining tool — progress builds until the tile breaks and drops
  resources; press `F` near harvestable flora to harvest it, and `F` near a dropped loot bundle to
  collect it. `R` scans nearby flora, creatures, ore, ruins/POIs and the planet under your feet;
  surface creatures can be fought with guns/gadgets/melee and drop loot. Weather hazards (thermal,
  cold, toxic, acid, radiation) and unbreathable atmospheres drain hazard/O2 meters; find shelter in
  pressurised interiors or your ship. Press `F` near the landed ship to board it and `L` to take off
  when ready.
- **Asteroid and ore mining:** weapon fire and ship drills crack asteroid tiles and surface ore
  veins; destructible tiles drop resources that feed the same bank.

### Stations, factions, markets, missions and the mystery

- **Station services:** dock at a station and press `F` at the service prompt/terminal (pilot or on
  foot) to open the station's services: **Market** (per-station stock and prices that vary by economy,
  demand and your reputation; buy/sell resources, ammo, consumables, fuel), **Missions** (job board
  and bounties), **Shipyard/Hangar** (repair, blueprints, stored-ship swap), **Crew office**, and
  **Bar** (rumors/hints). Hostile factions refuse docking and services.
- **Factions & reputation:** Meridian Compact, Rust Choir (pirates), Vael, Korrun, machine Swarm,
  independent stations and the vanished Lanternkeepers; standing changes from kills, missions,
  trade, language study and attacks, affecting prices, mission offers, bounties and station access.
  Standing is shown on the HUD/galaxy map and saved.
- **Missions & bounties:** mission boards generate deterministic offers — deliver, hunt, mine,
  survey, salvage and escort — with active mission tracking in the HUD, galaxy-map target markers,
  rewards (credits, reputation, blueprint unlocks), abandon/fail and turn-in at stations.
- **Scrapping & loot:** docked or nearby derelict wrecks can be scrapped for parts and resources into
  the Inventory bank; destroyed ships drop salvage pickups; missions and trades feed the same bank.
- **Languages, ruins and the mystery:** scanning ruin glyphs and studying ruin sites on planet
  surfaces (`F` near a ruin POI/glyph stone) or in discoveries teaches alien words one by one for the
  Vael/Korrun/other languages; the `decipher` screen shows learned words and translates inscriptions
  as your vocabulary grows. Following the signal trail through story steps leads to the Quiet /
  Lanternkeeper mystery and an epilogue screen; free play continues afterwards.
- **Planet bases (`B` on foot):** press `B` while walking on a planet surface to enter build mode
  (ghost preview follows the tile grid; `LMB` places, `RMB` removes, `B`/`Esc` exits; `U` opens the
  Base panel near a module). Build an `outpost_core`, then power it with solar panels/wind
  turbines/reactors and batteries, storage vaults, refiners, fabricators, miners on ore veins,
  turrets/shields/walls for defense, lamps, a drone pad and a 3x3 `landing_pad`. Modules cost
  resources from the Inventory (free/instant in Creative), run with power/brownout rules, refine and
  craft from base storage, mine veins and defend themselves against creatures. Landing on your pad
  refuels, repairs, auto-stores ship cargo and sets a respawn anchor; bases persist per planet in saves.
- **Death (normal mode):** if your character dies on foot or your piloted ship is destroyed, the
  game pauses on the **YOU DIED** screen. Respawn costs you the active ship and its cargo, but your
  Inventory bank, credits, blueprints, gear upgrades, discoveries, story progress, missions and bases
  persist. In the galaxy you respawn at the last safe station (fresh loaner pod with warp fuel), or
  at your own base landing pad when that anchor applies; in the arena at the arena spawn. Creative
  mode prevents death. Transient action state (mid-dock, mid-warp, mid-fight) is never saved.

### Graphics, lighting, audio and settings

- **2D global illumination (radiance cascades):** `src/gfx/gi.gd` with `GIBridge`
  (`src/gfx/gi_bridge.gd`) wired into the real main world (`main.gi` / `Game` metadata `"gi"`).
  Each frame while active, the bridge submits nearby world geometry within a 1.5-screen view rect:
  - vessels: living hull/part cells as occluders (glass/strut/sensor/logic parts skipped), emissive
    parts (reactors, engines, shields, weapons, warp drives, ...) as emitters, plus soft shield-ring
    glow that flares after a shield hit;
  - cut-away interiors (on foot / interior view): solid wall/prop tiles as occluders; visible lit
    rooms, glowing props (terminals, cores, helms, turrets, benches) and occupants as emitters;
  - planet surfaces: solid terrain tiles as occluders, glowing flora (capped) and the occasional
    creature as emitters;
  - brief FX flashes from explosions, lightning and shielded hits.
  Submissions are capped (900 occluders / 140 emitters) and skipped completely when GI is off.
- **GI quality mapping (from Settings):** High and Ultra presets build GI at `QUALITY_HIGH` (6
  cascades); Low and Medium presets turn GI off; a **Custom** preset with the GI toggle on uses
  `QUALITY_LOW` (4 cascades); any preset with the toggle off disables it. When off, every GI pass
  viewport is `UPDATE_DISABLED`, the multiply overlay is hidden and the bridge does no submissions or
  event work (zero per-frame cost). Measured in the interior scene at 1600×900 with vsync off:
  ~1.28 ms/frame with GI high vs ~0.57 ms/frame with GI off (≈ +0.7 ms).
- **Other graphics settings apply immediately** through `Settings.set_value` / the Settings screen:
  `glow` toggles the Fx `WorldEnvironment` glow; `shadows` toggles `shadow_enabled` on the pooled FX
  `PointLight2D`s; `particles` scales FX particle capacity/spawn counts (0 disables FX simulation);
  `debris` toggles tumbling debris chunks in explosions/`debris()`; `res_scale` resizes the world
  `SubViewport` (with a 64 px minimum). Presets: Low (no GI, no shadows/glow, 0.4 particles,
  res 0.75), Medium (GI off, 0.7 particles), High (GI high, 1.0), Ultra (same visuals plus larger FX
  pools).
- **Adaptive audio:** 63 one-shot/loop SFX plus ambient loops are synthesised by
  `tools/bake_audio.gd`; the four adaptive music layers (`music_menu`, `music_space`,
  `music_planet`, `music_combat`) were generated locally with **ACE Music v1 Flash** (prompts,
  seeds and conversion recipe in `assets/audio/ace_masters/README.md` and
  `tools/ace_music_loops.py`), converted to seamless 32 s 22.05 kHz mono 16-bit WAV loops with
  forward-loop metadata and replaced in `assets/audio/`. `main.gd` drives music and ambience from
  live game state: title menu theme + station hum; flight space base + space ambience; combat danger
  (hostile vessel within 2,000 px or a fresh shield hit) fades in the combat layer on top of the
  current base for 4 s after danger clears; warp drops combat/ambience to a calm base; landing or
  walking a planet surface switches to the planet base + wind/rain ambience (weather-aware); walking
  inside a vessel swaps to interior hum. Master/Music/SFX sliders apply live to the `Master`,
  `Music` and `SFX` audio buses and persist in the settings file.
- **Settings screen** (title menu or pause menu → Settings) has Graphics, Audio and Controls tabs:
  quality presets, individual GI/shadows/glow/debris toggles, particle density and resolution scale
  sliders, window mode, VSync, FPS cap, screen shake, pause-and-aim auto-pause, flight assist, audio
  sliders, and full key/mouse rebinding with reset. Every change applies immediately and saves to
  `user://settings.json`.
- **Title and pause menus:** the title screen offers Continue (latest save summary), New Game
  (optional seed and starting system id fields), Load Game (slot list), Settings and Quit to Desktop.
  The pause menu offers Resume, Open Builder, Controls (live bindings list), Settings, Main Menu and
  Quit to Desktop. `Esc` closes the top screen.

---

## Save, load and autosave

- Saves are atomic JSON files with a SHA-256 checksum header and a `.bak` previous version, stored
  under `user://saves/` — on Windows that is
  `%APPDATA%\Godot\app_userdata\Quietloom\saves\` (`autosave.qlsave`, `<slot>.qlsave`).
- Settings and key bindings persist in `user://settings.json`
  (`%APPDATA%\Godot\app_userdata\Quietloom\settings.json`).
- Local blueprints persist in `user://blueprints/` (`%APPDATA%\Godot\app_userdata\Quietloom\blueprints\`).
- Registered save providers: the galaxy campaign (`galaxy`: seed, current system, visited systems,
  known stations, ship position/rotation, landed body + offset, warp fuel/range), discovery/logbook
  (`discoveries`: entries, renames, story steps, credits rewards), and the shared inventory
  (`inventory`: resources, credits, blueprint unlocks, gear upgrades).
- The galaxy campaign autosaves on **landing**, **warping** and **story progress**. The arena sandbox
  (`--arena=...`) has no save provider. Settings are saved immediately on every change.

---

## Tips for new players

1. Start in the arena or launch a New Game on the default seed. Fly with `WASD`, brake with `Space`
   when you want to stop, and hold `LMB` to fire the starter pulse laser (your sensor gives 900 px
   targeting range).
2. Open the Builder (`B`) early: add a reactor, radiator or extra gun, check the stats/validation
   panel, and save a blueprint. The starter has a nose sensor, one pulse laser, a docking clamp and
   a shield emitter.
3. Do not overheat: watch the HEAT bar; radiators and heat capacity matter. Thrusters and weapons
   draw power — keep POWER in the green.
4. In a fight, kill the enemy cockpit core (or break the engines) to split and disable a hull.
   Salvage drops feed your cargo and inventory.
5. Approach a station clamp, press `F` to dock, then `F` to stand up. Walk to a terminal or helm;
   `F` interacts, hold to hack. Bring a breach charge or find a door if a room is sealed.
6. Press `R` often in flight and on foot. First scans pay credits, fill the logbook and advance the
   signal trail; name your discoveries.
7. Land on a planet (`L` low and slow), step outside with `F`, and hold `RMB` on ore tiles to mine;
   use crafting and upgrades to turn raw ore into better gear and parts. Watch your O2 and hazard
   meters in hostile weather/atmospheres.
8. Upgrade your warp drive and buy/craft warp fuel before jumping far; warp fuel bought or crafted
   into the station bank loads back aboard when you dock with a Warp Drive fitted. Check the galaxy
   map's range rings and danger estimates before warping.

---

## Project structure

```
res://
  project.godot            Godot 4.8 project (Forward+ renderer with mobile fallback, 2D HDR, physics interpolation)
  data/                    JSON content tables (see below)
  assets/                  generated PNG atlases/audio (all baked by tools/), icon
  src/
    core/                  autoloads: Ev, DB, Game, Settings, Keys, Art, Sfx, Save; const.gd (C)
    main.gd, main.tscn     bootstrap: world SubViewport, GI + bridge, audio state, screens, save provider
    ship/                  ShipDesign, Vessel, hull/glow/plume drawing, interiors, ExampleDesigns, doors
    builder/               builder screen, canvas, model, palette, inspector, stats/validation, blueprints
    combat/                Projectiles, weapon controller, 15 effect classes, AI brain, director,
                           ship generator, targeting, salvage, CombatManager
    fx/                    pooled particles, layers, dynamic lights, explosions, shake, glow environment
    onfoot/                Character, OnFootPlayer, CrewAI, CrewSpawner, Vision, Boarding, Gadgets,
                           Hacking, InternalTurret, PauseAim, DeathScreen, OnFootFx, AimOverlay
    world/                 Galaxy, StarSystem, Planet, TileWorld, terrain gen/painting/chunks, Flora,
                           Creature, Weather, POI, arena/background/parallax/asteroids
    player/                Player state machine, CameraRig
    survival/              Inventory, Crafting, EconomyAdapter, SurfaceWalk, SurvivalDiscoveries
    discovery/             Scanner, Discoveries, ScanTargets, Signals, Descriptions
    ui/                    Hud, ScreenManager, MainMenu, PauseMenu, SettingsScreen, GalaxyMap, Logbook,
                           InventoryScreen, NamePrompt, SignalTrail, WarpOverlay, Death? (onfoot), themes
    gfx/                   GI (gi.gd, gi_bridge.gd) + shaders
  tools/                   godot.cmd, test.ps1, art/audio bake scripts
  tests/
    run.tscn, run.gd       headless suite runner
    shot.tscn, shot.gd     windowed screenshot tool
    suites/                test_*.gd suites (35 suites)
    breaker/               headless breaker scripts by area
    scenarios/             windowed screenshot scenarios (polish_*.gd, flight, builder, discovery, ...)
    reports/               breaker reports and captured screenshots
  DESIGN.md, DECISIONS.md, PROGRESS.md, BUGS.md, POLISH.md, README.md
```

### Data-driven content files (`data/*.json`)

| File | Contents |
|---|---|
| `parts.json` | 66 ship/station/drone part definitions (size, mass, hp, armor, cost, power, heat, thrust, shield, cargo, sensor, interior type, logic/weapon fields, art hints). |
| `weapons.json` | 10 weapon cores (damage, type, rate, speed, life, spread, pellets, ammo, energy, heat, size, colour, sfx). |
| `mods.json` | 15 weapon mods (effect type, params per stack, max stacks, cost). |
| `resources.json` | 36 resources (raw/refined/component/ammo/consumable/artifact, value, fuel/energy values). |
| `recipes.json` | 22 refining/component/ammo/consumable recipes. |
| `upgrades.json` | 8 gear upgrades with per-level costs/effects (+ unlock cost multiplier). |
| `tiles.json` | 67 tile definitions (floors, walls, liquids, hazards, doors, machines, props, planet tiles including ore/liquid/ruin tiles) with flags, hardness, drops. |
| `biomes.json` | 13 biomes (palette, gravity, atmosphere, flora/creature density, ores, hazards, weather weights). |
| `flora.json` / `creatures.json` | 20 harvestable/glowing flora species and 14 creature kinds. |
| `weather.json` | 12 weather states (clear, rain, storm, sandstorm, blizzard, ashfall, ...), visuals, wind, hazards, lightning. |
| `lore.json` / `species.json` / `story.json` | Naming syllables/words, 4 species tables, and the 7-step main mystery. |
| `names.json` / `economies.json` | Galaxy/system/body name parts and 12 economy archetypes used for system generation and map labels. |

---

## Tests and breakers

- **Project suites** (`tests/suites/`, run by `tools\test.ps1`): cover core autoloads, art assets,
  audio baking, flight, the builder and blueprint fuzz/abuse cases, ship design/vessel physics, combat
  projectiles/mods/weapons/AI/director/salvage, FX, interiors, characters, crew AI, on-foot play,
  boarding, discovery/logbook, galaxy/terrain/planets/landing/star systems, survival inventory,
  crafting and surface walking, plus `test_gi`, `test_main_menu`, `test_settings_screen` and the
  Milestone 8 `test_polish` suite (GI bridge on/off submissions, GI quality mapping, graphics
  settings live application, explosion tuning, starter sensor, HUD binding icons, camera zoom,
  interior/planet GI submissions, adaptive audio, audio sliders and persistence).
- **Latest run:** `35 suites, 15,421 checks, 0 failed checks, 0 failed suites` (34 existing suites +
  `test_polish` with 163 checks; full run without concurrent windowed instances).
- **Breakers** (`tests/breaker/`): independent headless abuse passes for physics, builder, combat,
  boarding and generation. Their findings and fixes are listed in `BUGS.md`, reports in
  `tests/reports/*.md`. Headless runs never execute GPU shaders, so lighting/glow/GI visuals are
  verified by windowed screenshot scenarios, not by headless checks.

---

## Known limitations

- **Scope of this build:** all eight milestones are integrated in this branch: flight/builder,
  combat, interiors/boarding, procedural galaxy/planets, survival inventory/crafting/surface mining,
  planet bases, fleet/mothership/drones/tactical map/enemy fleets & boarding, economy/factions/
  markets/missions/languages/ruins/mystery/death rules, and lighting/settings/menus/adaptive audio/
  README. `Game` exposes managers via `Game`/main metadata (`inventory`, `fleet`, `bases`,
  `reputation`, `market`, `missions`, `language`, `services`, `gi`, `fleet_director`) while keeping
  the existing autoload API. `X` remains reserved for a future cruise-drive binding; `Y` (fleet) is
  reserved. See `PROGRESS.md` and `BUGS.md` for final verification status and accepted limits.
- **Accepted physics limits** (from `BUGS.md`): a 1×2 ship at 3000 px/s head-on into another 1×2
  ship can still swap sides (no custom continuous solver); transient contact overlaps of up to ~9 px
  at 500 px/s (up to ~25 px at 1500 px/s, asteroid penetration up to ~31 px at 2500 px/s) can occur
  on impact frames before separation; a docked follower is rigid at the end of each physics step but
  a probe on `physics_frame` observes it one tick behind when the leader rotates hard; two identical
  fresh worlds stay bit-identical only until the first rigid-body contact (later ~1e-5 px solver
  ordering differences).
- **Headless testing caveat:** headless suites validate logic, state, API contracts and data, but
  the dummy renderer executes no shaders or audio mixing. Visual/audio features (GI, glow, opacity,
  bloom, music playback) are therefore checked with windowed screenshot scenarios and live runs.
- **Audio output:** sound effects are synthesised by code and the adaptive music tracks were
  generated with ACE Music v1 Flash; all are baked to mono 22.05 kHz WAVs and played through Godot's
  audio server. Headless verification checks baked files and playback state, not speakers.
- **ACE Music V1 Flash (local audio generator, outside the game runtime):** installed as `acemusic`
  0.3.0 with a CPython 3.14 ROCm 10.1 PyTorch environment on the AMD Radeon RX 9070 XT; models live
  under `~/.local/share/acemusic/models`. The nanovllm backend patch adds a fused GDN decode+norm
  megakernel and cached zero-centred RMSNorm weights (`tools/ace_megakernel/`), measured on the kernel
  microbenchmark at 137 → 87 µs/visit (1.58×); model weights remain under the ACE Music v1 Flash
  Community License.
- **Arena nebula:** the arena parallax nebula is still a soft 1024 px cloud texture stretched over
  the screen and reads blurry on large displays (tracked in `POLISH.md`; it was not changed in this
  pass to avoid touching the unowned arena/background art).
- **Single-player only:** no networking, no online blueprints; `QL1:` codes are meant to be shared by
  copy/paste.

---

## Credits

- **Engine:** [Godot Engine](https://godotengine.org/) 4.8 stable (MIT), Forward+ (Vulkan/D3D12
  /mobile fallback) renderer, GDScript only. No third-party plugins or libraries.
- **Game design, code, world and writing:** original QUIETLOOM work (Quietloom Dev), built with
  T3 Code agent orchestration.
- **Art and audio:** art is 100% procedurally generated in code by the scripts under `tools/`
  (part/interior/character atlases with normal and emissive maps, FX textures, icons, baked SFX).
  The four adaptive music tracks were generated locally with ACE Music v1 Flash (see
  `assets/audio/ace_masters/README.md`) and converted to the project's loop format; model weights and
  generator are not shipped with the game. Inspirations (mechanics only; no content copied): Heat
  Signature (piloting + boarding), Nimbatus (modular builder + part damage), No Man's Sky
  (exploration + discovery).
