# QUIETLOOM — GUI / UX pass brief for a collaborator

Thanks for taking a look at the GUI! This branch is the **redesign WIP**: calm safe start, NPC-driven
onboarding, progressive HUD, living ship interiors + crew perks, and a first pass at a warm
"salvager's datapad" UI identity. Feel free to rework the GUI — just keep the gameplay hooks below
working and run the tests noted at the bottom.

## How to run / test

```powershell
# run the game (title screen; New Game starts the guided intro)
tools\godot.cmd --path . --no-menu

# run a test suite (headless, saves are isolated in user://saves_test/)
powershell -ExecutionPolicy Bypass -File tools\test.ps1 -Suite redesign
powershell -ExecutionPolicy Bypass -File tools\test.ps1 -Suite polish
powershell -ExecutionPolicy Bypass -File tools\test.ps1 -Suite main_menu
```

Godot 4.8 portable wrapper: `tools\godot.cmd`. After adding new `class_name` scripts run
`tools\godot.cmd --headless --path . --import`.

## What changed in the redesign (so you don't undo it by accident)

- **Fresh start**: 150 cr + small starter kit, roomy `Wren-class Pathfinder` (Kestrel layout: 14×9, 58 parts, 11 rooms)
  (`ExampleDesigns.pathfinder_ship()`), no ambient hostile waves in the home system.
- **Progressive disclosure**: `TutorialGuide.feature_unlocked(feature)` gates HUD widgets and
  input shortcuts while the onboarding is running. Skipping/finishing unlocks everything.
  - `Hud._feature(name)` is how the HUD asks what to draw.
  - `Player._feature_unlocked(name)` / `_can_use(...)` gates shortcuts (B builder, M map, T
    tactical, J logbook, R scan, ...).
- **Onboarding layer**: `GuideUI` (`src/onboarding/guide_ui.gd`) draws on top of the HUD:
  objective card (top-right), waypoint marker/edge arrow, one-line contextual hint, NPC comms
  card, BEGIN/SKIP intro card, `H` controls overlay, `C` crew panel.
- **Waypoints**: `WaypointSystem` (`src/onboarding/waypoint_system.gd`). Custom waypoint is set
  with `B` on the tactical map (`src/ui/tactical_map.gd`).
- **NPCs/comms**: `CommsDirector` (`src/onboarding/comms_director.gd`) + `data/onboarding_npcs.json`
  (Mara Voss, Orin Kade, Juno Pell, Tarn Ives, Sefa Orr, Kael Ryn, Lio Marrow).
- **Tutorial**: `TutorialGuide` (`src/onboarding/tutorial_guide.gd`), 26 steps across 7 chapters (includes board-your-ship-and-take-off after crafting),
  save provider `"tutorial"`, grants chapter rewards.
- **Crew**: `ShipCrew` (`src/onboarding/ship_crew.gd`), save provider `"ship_crew"`. Hire at
  Station Services → Crew Office (`src/ui/services_screen.gd`). Roles/perks:
  - Pilot: autopilot to the navigation waypoint (works while you walk your ship)
  - Gunner: auto-fires bound turrets at hostiles in range
  - Engineer: repairs hull parts over time
  - Medic: heals you on foot aboard
  - Scavenger: +25% crate/scrap loot
  Hired crew stand visibly in the ship interior; talk with `F`.
- **Interior**: `ExampleDesigns.pathfinder_ship()` has 11 rooms (corridor, cockpit, 2 quarters,
  2 medbays, 3 cargo, 5 reactor rooms, airlock). `InteriorView` draws pixel-art crisp
  (`TEXTURE_FILTER_NEAREST`). Camera dynamic zoom on foot inside a ship: stands still →
  eases in; walking → widens; wheel zoom up to ~9× (`src/player/camera_rig.gd`).
- **Player weapons follow the mouse** while piloting (`Settings.pilot_turrets_follow_mouse`,
  default on; toggle in Settings → Gameplay → "Turrets follow cursor").
- **4K backdrops**: `assets/generated/bg_nebula_a/b/c.png` are 4096×4096
  (`tools/make_4k_textures.py`; 1K masters in `assets/art_src/backdrops/1k/`). They are lazy-loaded
  in `Art` so startup stays fast. Pixel-art atlases stay native resolution for crisp 4K display
  rendering (the game canvas scales to the window; fullscreen on a 4K monitor renders at 4K).
- **Adaptive performance safety net**: `Settings.auto_perf`; see `src/core/settings.gd` and
  `tools/perf_probe.tscn`. Drops GI/glow/lights/FX density if frame times stay high.
- **CRT terminal UI pass merged (PR #2):** amber-phosphor CRT menus/modals (`UiTheme.add_crt_backdrop`,
  `src/ui/shaders/crt_*` + `loom_field.gdshader`), bundled VT323 display font, menu rows as
  inverse-video terminal rows with blinking cursor, vector icon HUD (`src/ui/hud_icons.gd`),
  typed/folded toasts and amber radar. Settings gained `crt_effects` and `reduce_motion`;
  keep those hooks and the existing `view_25d` / `show_perf_overlay` / benchmark paths when
  iterating on the GUI. Reference captures: `tests/reports/crt_menu.png`, `crt_settings.png`,
  `crt_start.png`.
- **Rendering options (latest):** Settings → Graphics gained *Upscaling* (FSR 1.0 real 2D
  EASU+RCAS spatial upscaler; FSR 2.2/3/4 + DLSS listed disabled as unavailable in Godot 2D),
  *Ray tracing* / *Path tracing* toggles (software 2D radiance-cascade GI tiers, not hardware
  RT), Temporal 2D upscaler (motion vectors + TAA + EASU/RCAS), and a *Rendering backend* section
  (Vulkan / DirectX 12 / OpenGL with Restart & Apply).
  Keep the scrollable Graphics layout and those controls intact when restyling.
- **Nimbatus-style ship pass (latest):** part art palette/material rewrite + 2px ink outlines,
  merged-hull ink silhouette/shadow/extrusion (`ShipSilhouette`, `VesselHull`, builder canvas),
  redesigned 14×9 "Kestrel" Pathfinder and 16×10 plus-shaped Meridian Station orbital hub,
  horizontal home spawn left of the level station, teal blueprint builder canvas. The starter
  ship starts 700 px left of Meridian Station facing it; interior is unchanged at 11 rooms.
- **Performance tooling (merged from PR #1 / Frank):** built-in 4-stage benchmark
  (`BenchmarkRunner`, `BenchmarkScreen`; Main Menu / Pause Menu / Settings → Graphics → "Open
  Benchmark Suite" / `-- --benchmark`), live `F3` performance overlay (`PerfOverlay`,
  `Settings.show_perf_overlay`), Vulkan Forward+ default renderer, 60 Hz GI with UV
  reprojection, batched FX/plumes, flora culling and budgeted chunk streaming. Keep these
  hooks intact when restyling menus or settings.
- **2.5D depth & guided planet loop:** `Settings.view_25d` (Settings → Gameplay → "2.5D depth")
  draws extruded ship sidewalls + drop shadows; landed ships are sheltered from weather; `L`
  runs a guided takeoff to orbit; on-foot hazards/O2 show a top-centre HUD alert and warnings.

## UI style direction (use it or pitch a better one)

- Warm ink/umber plates (`UiTheme.INK #17130f`, `PLATE #221b14`), bone text (`#f2ead8`,
  dim `#b9ab93`), amber primary accent (`#ffb347` / `#e8952e`), teal (`#49d3c0`) reserved for
  friendly/interact/positive, red (`#ff6a5c`) danger.
- Stamped instrument plates: square corners, 1–2 px borders, no big rounded cards.
- Monospace datapad font helper: `UiTheme.font(bold)` (Cascadia Mono / Consolas / Lucida Console).
- Shared factories: `UiTheme.make_theme()`, `make_label()`, `make_section_label()`,
  `make_button()`, `make_divider()`.

Files already restyled (first pass, may still have rough edges / leftover hard-coded colors):
`src/ui/ui_theme.gd`, `main_menu.gd`, `pause_menu.gd`, `settings_screen.gd`,
`services_screen.gd`, `missions_screen.gd`, `base_panel.gd`, `decipher_screen.gd`,
`epilogue_screen.gd`, `name_prompt.gd`, `signal_trail.gd`, `warp_overlay.gd`.

**Not yet deeply restyled / good places to help:**
- `src/ui/inventory_screen.gd` (Craft / Upgrades / Blueprints tabs) — big win.
- `src/ui/logbook.gd`, `galaxy_map.gd`, `tactical_map.gd` (map panels + markers),
  `src/ui/hud.gd` (instruments still a bit number-heavy), `src/builder/builder_*.gd`
  (builder screen theme/palette/validation panel), `src/onfoot/death_screen.gd`.
- Iconography: many HUD buttons are text-only; small pixel icons would reduce clutter.
- Onboarding cards: `GuideUI` is custom-drawn with `draw_string`; feel free to restyle or move to
  Controls while keeping its public methods (`set_managers`, `toggle_controls`, `show_controls`,
  `choose_intro`/intro click zones, `controls_open`, `crew_open`) and input-consumption behavior.
- The 1K master `tools/bake_art.gd` still generates 1K nebula sources; re-run
  `python tools/make_4k_textures.py` after re-baking art.

## Things to keep working (tests check these)

- Node paths/names and public APIs of existing screens (`MainMenu`, `SettingsScreen`,
  `ServicesScreen`, `MarketScreen`, `MissionsScreen`, `Hud` helpers like `binding_slots()`,
  `binding_icon()`, `target_state()`, etc.).
- Input consumption: when a comms call / intro / controls / crew panel is open, `GuideUI`
  consumes F / click / Enter / Esc and arms short static interact/fire blocks
  (`GuideUI.interact_blocked()`, `GuideUI.fire_blocked()`) so dismissing dialogue never triggers
  docked F actions, crate/sit interactions, or fires ship/on-foot guns. Keep those blocks in mind
  when adding new polled interact or fire handlers in `Player` / `OnFootPlayer`.
- Docked controls are neutral: `Player` ignores thrust/turn/fire/autopilot while docking or clamped
  so the station follower cannot be towed, rotated or shot; frozen vessels skip thermal/overheat
  integration in `Vessel._integrate_forces`.
- Objective card header uses 1-based `CH n / 7` and draws one dot per step (26 total) coloured by
  `step.index`; `GuideUI` no longer has a stale `STEPS_COUNT` constant.
- Closing any `ScreenManager` screen arms a short `Player._map_block_frame` guard so the closing key
  (Esc on services/inventory, Apply in builder, etc.) cannot immediately reopen pause or a screen.
- `H` opens controls overlay while the tutorial manager exists (HUD ignores H then).
- Save keys and `save_data()/load_data()` contracts for `inventory`, `tutorial`, `ship_crew`.
- Run at least: `redesign`, `polish`, `main_menu`, `settings_screen`, `market`, `onfoot`,
  `inventory`, `builder`, `fleet`, `base`, `perf`, `art` after GUI edits.

## Known rough spots / TODO ideas

- HUD status panel is still a fairly large text block; could become compact instrument bars.
- Inventory / galaxy map / tactical map / logbook still inherit some generic leftover colors.
- Some old strings in existing files contain mojibake (`A�` etc. from an earlier encoding pass).
- Tutorial staging vessels are simple clones of existing designs (training drone / pirate scout
  at 30 % max part HP, staged beside the pilot; chapter 5 stages a nearby signal-echo wreck);
  combat onboarding is intentionally gentle and lesson targets are never dock candidates.
- Builder validation blocks removing the loaner's last Warp Drive while onboarding is active, so
  players experimenting in the builder cannot dead-end the later warp lesson.
- `guide_ui` uses fallback draws; hover/press states on its buttons are not animated.
