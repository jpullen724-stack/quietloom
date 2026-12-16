extends Node
## Bootstrap. Owns the world SubViewport (resolution scale and post FX), plus the HUD and UI layers.
## The world (Game.world, Game.camera) lives inside world_viewport; HUD and screens live in the root.
## Start order: world (StarSystem in galaxy mode, Arena with `--arena=<variant>`) -> AIDirector ->
## CombatManager -> CrewSpawner -> CameraRig -> Fx -> Player -> Hud -> ScreenManager, then the
## starter ship spawns.
##
## User arguments: `--arena=<variant>` (default | empty | dense) starts the arena sandbox instead of
## the galaxy; `--seed=<int>` picks the galaxy seed; `--system=<id|name>` picks the starting system.
## When main is instanced by the test runner without arguments it boots the arena (legacy suites);
## tests pass `forced_mode = "galaxy"` before adding it to the tree to boot the galaxy path.

## Screens registered with the ScreenManager on start: screen name -> script path.
## Guarded by ResourceLoader.exists(), so screens not present in this build are skipped.
const SCREENS: Dictionary = {
	"pause": "res://src/ui/pause_menu.gd",
	"builder": "res://src/builder/builder_screen.gd",
	"galaxy_map": "res://src/ui/galaxy_map.gd",
	"logbook": "res://src/ui/logbook.gd",
	"settings": "res://src/ui/settings_screen.gd",
	"main_menu": "res://src/ui/main_menu.gd",
	"inventory": "res://src/ui/inventory_screen.gd",
	"market": "res://src/ui/market_screen.gd",
	"missions": "res://src/ui/missions_screen.gd",
	"services": "res://src/ui/services_screen.gd",
	"decipher": "res://src/ui/decipher_screen.gd",
	"epilogue": "res://src/ui/epilogue_screen.gd",
	"base": "res://src/ui/base_panel.gd",
	"tactical": "res://src/ui/tactical_map.gd",
	"benchmark": "res://src/ui/benchmark_screen.gd",
}

const DEFAULT_ARENA := "default"
const DEFAULT_GALAXY_SEED := Galaxy.DEFAULT_SEED
const STARTING_WARP_FUEL := 2
## Fresh-save economy: a small purse and a starter kit, not a debug war chest.
const STARTER_CREDITS := 150
const STARTER_KIT: Dictionary = {
	"ferrite_plate": 4, "glass": 2, "copper_wire": 1, "medkit": 1, "oxygen_can": 1,
}
const TEST_RUNNER_SCENE := "res://tests/run.tscn"

var world_viewport: SubViewport
var world_tex: TextureRect
var _upscale_mat: ShaderMaterial = null
var _fsr_shader: Shader = null
var _temporal: TemporalUpscaler = null
var hud_layer: CanvasLayer
var ui_layer: CanvasLayer
var arena_variant: String = DEFAULT_ARENA

## Test / tool hook: set before adding main to the tree: "" = auto, "arena", "galaxy".
var forced_mode: String = ""
var is_galaxy: bool = false
var galaxy: Galaxy = null
var system: StarSystem = null
var warp_overlay: WarpOverlay = null
var discoveries: Discoveries = null
var scanner: Scanner = null
var inventory: Inventory = null
## 2D radiance-cascade GI + the bridge that submits the live world to it (Milestone 8).
var gi: GI = null
var gi_bridge: GIBridge = null
# Economy / meta managers (Milestone 7): reputation, markets, scrapping, missions, language/mystery,
# station services. Also exposed through Game metadata.
var reputation: ReputationManager = null
var market: MarketManager = null
var salvage: SalvageManager = null
var missions: MissionManager = null
var language: LanguageManager = null
var services: StationServices = null
var fleet: FleetManager = null
var fleet_director: FleetDirector = null
var bases: BaseManager = null

# Onboarding / progression: NPC comms, waypoints, linear tutorial guide, guide overlay.
var tutorial_guide: TutorialGuide = null
var comms_director: CommsDirector = null
var waypoints: WaypointSystem = null
var guide_ui: GuideUI = null
var perf_overlay: PerfOverlay = null
var ship_crew: ShipCrew = null
var _staged_vessels: Array[Vessel] = []
var _staging_t: float = 0.0

var _save_provider: Galaxy.SaveProvider = null
var _start_system: int = Galaxy.HOME_ID

# --- adaptive audio state (title menu, flight, combat danger, landing/surface, station) ------
const AUDIO_TICK := 0.2
const AUDIO_COMBAT_HOLD := 4.0
const AUDIO_COMBAT_RANGE := 2000.0
const AMBIENCE_LOOPS: Array[String] = ["amb_space", "amb_planet_wind", "amb_rain", "amb_station"]
var _audio_accum: float = 0.0
var _audio_combat_hold: float = 0.0
var _audio_combat_on: bool = false
var _audio_loops_on: Dictionary = {}

func _ready() -> void:
	Game.main = self
	# Creative/sandbox cheats are opt-in via the command line only (off by default).
	Game.mode = C.GAME_CREATIVE if OS.get_cmdline_user_args().has("--creative") else C.GAME_NORMAL
	var arena_arg := _parse_arena_arg()
	if forced_mode == "galaxy":
		arena_arg = ""
	elif forced_mode == "arena":
		if arena_arg == "":
			arena_arg = DEFAULT_ARENA
	elif arena_arg == "" and _under_test_runner():
		arena_arg = DEFAULT_ARENA
	if arena_arg != "":
		arena_variant = arena_arg
		is_galaxy = false
	else:
		is_galaxy = true
	_build()
	Ev.on("settings_changed", _apply_settings)
	Ev.on("screen_closed", _on_screen_closed)
	Ev.on("screen_opened", _on_audio_screen_opened)
	Ev.on("warp", _on_audio_event)
	Ev.on("reputation_changed", _on_reputation_changed)
	Ev.on("tutorial_changed", _on_tutorial_changed)
	Ev.on("weather_changed", _on_weather_changed)
	get_window().size_changed.connect(_apply_resolution)
	_apply_settings()
	_apply_reputation_effects()

func _exit_tree() -> void:
	Ev.off("settings_changed", _apply_settings)
	Ev.off("screen_closed", _on_screen_closed)
	Ev.off("screen_opened", _on_audio_screen_opened)
	Ev.off("warp", _on_audio_event)
	Ev.off("reputation_changed", _on_reputation_changed)
	Ev.off("tutorial_changed", _on_tutorial_changed)
	Ev.off("weather_changed", _on_weather_changed)
	Ev.off("save_request", _on_save_request)
	for key_m: String in ["tutorial", "comms", "waypoints", "ship_crew", "perf_overlay"]:
		if Game.has_meta(key_m):
			var mv: Variant = Game.get_meta(key_m)
			if mv != null and is_instance_valid(mv) and ((mv as Node).get_parent() == self or (mv as Node).get_parent().get_parent() == self):
				Game.remove_meta(key_m)
	if Game.get("ship_crew") == ship_crew:
		Game.set("ship_crew", null)
	_clear_staged_vessels()
	if Game.main == self:
		_stop_audio_loops()
		Sfx.music("")
		_audio_combat_on = false
		_audio_combat_hold = 0.0
		if Game.has_meta("gi"):
			Game.remove_meta("gi")
		Game.set("gi", null)
		gi = null
		gi_bridge = null
	if reputation != null:
		reputation.dispose()
		reputation = null
	if market != null:
		market.dispose()
		market = null
	if salvage != null:
		salvage.dispose()
		salvage = null
	if missions != null:
		missions.dispose()
		missions = null
	if language != null:
		language.dispose()
		language = null
	if services != null:
		services.dispose()
		services = null
	for prop: String in ["reputation", "market", "salvage", "missions", "language", "services"]:
		Game.set(prop, null)
		if Game.has_meta(prop):
			Game.remove_meta(prop)
	if _save_provider != null:
		var cur: Variant = Save.providers.get("galaxy", null)
		if cur == _save_provider:
			Save.unregister("galaxy")
		_save_provider = null
	if discoveries != null:
		var cur_d: Variant = Save.providers.get(Discoveries.SAVE_KEY, null)
		if cur_d == discoveries:
			Save.unregister(Discoveries.SAVE_KEY)
		discoveries = null
	if inventory != null:
		var cur_i: Variant = Save.providers.get(Inventory.SAVE_KEY, null)
		if cur_i == inventory:
			Save.unregister(Inventory.SAVE_KEY)
		Ev.off("docked", Callable(inventory, "on_docked"))
		Inventory.clear_active(inventory)
		inventory = null
	if Game.has_meta("inventory"):
		Game.remove_meta("inventory")
	Game.set("inventory", null)
	if bases != null:
		var cur_b: Variant = Save.providers.get(BaseManager.SAVE_KEY, null)
		if cur_b == bases:
			Save.unregister(BaseManager.SAVE_KEY)
		if Game.has_meta("bases"):
			Game.remove_meta("bases")
		bases = null
	if fleet != null and is_instance_valid(fleet):
		var cur_f: Variant = Save.providers.get(FleetManager.SAVE_KEY, null)
		if cur_f == fleet:
			Save.unregister(FleetManager.SAVE_KEY)
	if Game.has_meta("fleet"):
		var mf_v: Variant = Game.get_meta("fleet")
		if mf_v == fleet or mf_v == null:
			Game.remove_meta("fleet")
	fleet = null
	if Game.has_meta("fleet_director"):
		Game.remove_meta("fleet_director")
	fleet_director = null
	Game.set("fleet", null)
	scanner = null
	if is_inside_tree():
		get_tree().paused = false
	if Game.main == self:
		Game.main = null
		Game.world = null
		Game.system = null
		Game.camera = null
		Game.player = null
		Game.hud = null
		Game.ui = null
		Game.fx = null
		Game.director = null
		Game.combat = null
		Game.projectiles = null
		Game.crew = null
		Game.remove_meta("planet")

func _build() -> void:
	# --- world viewport and root-viewport display (structure kept from the bootstrap) ---
	world_viewport = SubViewport.new()
	world_viewport.name = "WorldViewport"
	world_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	world_viewport.handle_input_locally = false
	world_viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	world_viewport.use_hdr_2d = true
	add_child(world_viewport)
	Game.world_viewport = world_viewport
	# Temporal upscaler helper viewports render after the world viewport in tree order.
	_temporal = TemporalUpscaler.new()
	_temporal.name = "TemporalUpscaler"
	add_child(_temporal)
	_temporal.setup(world_viewport)

	var bg := CanvasLayer.new()
	bg.name = "WorldDisplay"
	bg.layer = -10
	add_child(bg)
	world_tex = TextureRect.new()
	world_tex.name = "WorldTexture"
	world_tex.texture = world_viewport.get_texture()
	world_tex.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	world_tex.stretch_mode = TextureRect.STRETCH_SCALE
	world_tex.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	world_tex.set_anchors_preset(Control.PRESET_FULL_RECT)
	world_tex.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bg.add_child(world_tex)
	_fsr_shader = load("res://src/gfx/shaders/fsr1_2d.gdshader") as Shader
	if _fsr_shader != null:
		_upscale_mat = ShaderMaterial.new()
		_upscale_mat.shader = _fsr_shader

	hud_layer = CanvasLayer.new()
	hud_layer.name = "HUD"
	hud_layer.layer = 1
	hud_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(hud_layer)
	ui_layer = CanvasLayer.new()
	ui_layer.name = "UI"
	ui_layer.layer = 2
	ui_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(ui_layer)

	# --- world contents (order matters: world, CameraRig, Player, HUD, ScreenManager) ---
	var world_node: Node2D = null
	if is_galaxy:
		world_node = _build_galaxy_world()
	else:
		var arena := Arena.new()
		arena.name = "Arena"
		arena.variant = arena_variant
		world_viewport.add_child(arena)
		system = null
		Game.system = null
		Game.world = arena
		world_node = arena

	# Encounter director: procedural pirate waves and neutral traders around the player. Ambient
	# spawning is off for the empty sandbox and in headless runs (tests drive it explicitly).
	var director := AIDirector.new()
	director.name = "AIDirector"
	# In galaxy play ambient hostiles stay OFF until the player has reached the combat chapter
	# and is in a genuinely dangerous system; the home system is always calm.
	var arena_ambient := arena_variant != "empty" and DisplayServer.get_name() != "headless"
	director.auto_waves = arena_ambient if not is_galaxy else false
	director.ambient_traders = arena_ambient if not is_galaxy else false
	world_node.add_child(director)
	Game.director = director

	# Enemy fleets: carrier + escorts + drones, boarding parties, paced waves and far despawn.
	var fdir := FleetDirector.new()
	fdir.name = "FleetDirector"
	fdir.auto_waves = arena_ambient if not is_galaxy else false
	world_node.add_child(fdir)
	fleet_director = fdir
	Game.set_meta("fleet_director", fdir)

	# Combat: projectiles, weapon controllers attached to every vessel, salvage pickups.
	var cm := CombatManager.new()
	cm.name = "CombatManager"
	world_node.add_child(cm)
	Game.combat = cm

	# Crew: patrols, guards, stealth vision and internal turrets for every crewed vessel. Lives in
	# the world viewport (not under the world content) so system rebuilds do not remove it.
	var crew := CrewSpawner.new()
	crew.name = "CrewSpawner"
	world_viewport.add_child(crew)
	Game.crew = crew

	var cam := CameraRig.new()
	cam.name = "CameraRig"
	world_viewport.add_child(cam)
	cam.make_current()
	Game.camera = cam

	# 2D global illumination (radiance cascades): GI lives under the world viewport and renders
	# its pass chain + multiply overlay above the world image. GIBridge feeds it each frame and
	# maps the Settings preset/toggle onto GI's quality; when GI is off it costs nothing.
	_apply_resolution()
	var gi_node := GI.new()
	gi_node.name = "GI"
	gi_node.follow_settings = true
	world_viewport.add_child(gi_node)
	gi_node.setup(world_viewport, cam)
	gi = gi_node
	# Game.gd is lead-owned; expose the reference through Game metadata and main.gi for direct
	# access (Game.set matches the Inventory pattern and starts working if lead adds `var gi`).
	Game.set("gi", gi_node)
	Game.set_meta("gi", gi_node)
	var bridge := GIBridge.new()
	bridge.name = "GIBridge"
	world_viewport.add_child(bridge)
	bridge.setup(gi_node, world_viewport, cam)
	gi_bridge = bridge

	# Effects layer: pooled particles, explosions, debris, flashes, shake and the glow environment.
	# Lives directly in the world viewport (not under the world content).
	var fx := Fx.new()
	fx.name = "Fx"
	world_viewport.add_child(fx)
	Game.fx = fx

	var player := Player.new()
	player.name = "Player"
	add_child(player)
	Game.player = player

	# Survival: shared inventory bank (save provider, credits wallet, blueprint unlocks, gear) +
	# station dock cargo transfer. The single active inventory also feeds the Vessel cargo bonus.
	inventory = Inventory.new()
	Inventory.set_active(inventory)
	Game.set("inventory", inventory)
	Game.set_meta("inventory", inventory)
	# Fresh boot starts with the small starter purse/kit; loading a save overwrites it with the
	# saved inventory payload, and new_game() re-applies it below.
	_apply_starter_state()
	Ev.on("docked", Callable(inventory, "on_docked"))
	# Fleet: owned ships/drones/mothership roster, orders, crew and save provider "fleet".
	fleet = FleetManager.new()
	fleet.name = "FleetManager"
	add_child(fleet)
	Game.set("fleet", fleet)
	Game.set_meta("fleet", fleet)
	# Discovery: logbook save provider + scanner. Created for the galaxy and the arena sandbox;
	# the scanner lives on main so system rebuilds keep it, and pauses with the tree. First-scan
	# and story rewards are paid into the shared Inventory wallet through the credits_provider hook.
	discoveries = SurvivalDiscoveries.new()
	discoveries.set_credits_provider(Callable(inventory, "on_credit_reward"))
	scanner = Scanner.new()
	scanner.name = "Scanner"
	scanner.discoveries = discoveries
	add_child(scanner)

	# Economy / meta layer: factions & reputation, station markets, wreck scrapping, mission boards,
	# languages/ruins/mystery, station services. Each registers its own Save provider and Ev hooks.
	reputation = ReputationManager.new()
	market = MarketManager.new(reputation)
	salvage = SalvageManager.new()
	salvage.inventory = inventory
	missions = MissionManager.new(reputation)
	missions.inventory = inventory
	missions.discoveries = discoveries
	missions.salvage = salvage
	language = LanguageManager.new()
	language.discoveries = discoveries
	language.inventory = inventory
	services = StationServices.new(reputation, market, missions, language)
	services.inventory = inventory
	for prop: String in ["reputation", "market", "salvage", "missions", "language", "services"]:
		var mgr_v: Variant = self.get(prop)
		Game.set(prop, mgr_v)
		Game.set_meta(prop, mgr_v)
	# Planet bases: BaseManager save provider + runtime/views ("bases" meta; main.bases).
	bases = BaseManager.new()
	bases.name = "BaseManager"
	add_child(bases)
	Game.set_meta("bases", bases)

	# Onboarding: waypoints, named-NPC comms and the linear tutorial/progression manager. The
	# tutorial manager is also what HUD/Player query for progressive feature unlocking.
	waypoints = WaypointSystem.new()
	waypoints.name = "WaypointSystem"
	add_child(waypoints)
	Game.set_meta("waypoints", waypoints)
	comms_director = CommsDirector.new()
	comms_director.name = "CommsDirector"
	add_child(comms_director)
	Game.set_meta("comms", comms_director)
	tutorial_guide = TutorialGuide.new()
	tutorial_guide.name = "TutorialGuide"
	tutorial_guide.comms = comms_director
	tutorial_guide.waypoints = waypoints
	add_child(tutorial_guide)
	Game.set_meta("tutorial", tutorial_guide)
	# Living ship crew: named specialists, their visible crew posts and their gameplay perks.
	ship_crew = ShipCrew.new()
	ship_crew.name = "ShipCrew"
	add_child(ship_crew)
	Game.set_meta("ship_crew", ship_crew)
	Game.set("ship_crew", ship_crew)

	var hud := Hud.new()
	hud.name = "Hud"
	hud_layer.add_child(hud)
	hud.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	Game.hud = hud
	guide_ui = GuideUI.new()
	guide_ui.name = "GuideUI"
	hud_layer.add_child(guide_ui)
	guide_ui.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	guide_ui.set_managers(tutorial_guide, comms_director, waypoints)

	var ui := ScreenManager.new()
	ui.name = "ScreenManager"
	ui_layer.add_child(ui)
	Game.ui = ui
	for screen_name_v: Variant in SCREENS:
		var screen_name := str(screen_name_v)
		var screen_path := str(SCREENS[screen_name_v])
		if ResourceLoader.exists(screen_path):
			ui.register(screen_name, screen_path)

	var perf_layer := CanvasLayer.new()
	perf_layer.name = "PerfOverlayLayer"
	perf_layer.layer = 10
	perf_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(perf_layer)
	perf_overlay = PerfOverlay.new()
	perf_layer.add_child(perf_overlay)
	Game.set_meta("perf_overlay", perf_overlay)

	# --- the player's starter ship ---
	if is_galaxy and system != null:
		_spawn_galaxy_starter(player as Player)
	else:
		var arena2 := Game.world as Arena
		var starter := player.spawn_ship(ExampleDesigns.starter_ship(), arena2.spawn_point)
		if fleet != null and starter != null and is_instance_valid(fleet):
			fleet.register_owned(starter, "player")
	# Title screen on a normal windowed launch (never under tests/tools, `--no-menu` skips it,
	# `--menu` forces it for screenshots; `--benchmark` jumps straight into the built-in benchmark).
	if OS.get_cmdline_user_args().has("--benchmark"):
		call_deferred("open_benchmark", true)
	elif _want_main_menu():
		call_deferred("open_main_menu")

## True when this main is the actual launched game scene (not a test/tool instance).
func _want_main_menu() -> bool:
	var args := OS.get_cmdline_user_args()
	if args.has("--no-menu"):
		return false
	if args.has("--menu"):
		return true
	if DisplayServer.get_name() == "headless" or _under_test_runner():
		return false
	if not is_inside_tree():
		return false
	var tree := get_tree()
	if tree == null:
		return false
	return tree.current_scene == self

## Opens the title screen (Continue / New Game / Load / Settings / Benchmark / Quit).
func open_main_menu() -> void:
	if Game.ui == null or not is_instance_valid(Game.ui):
		return
	Game.ui.open("main_menu")

## Opens the built-in performance benchmark screen.
func open_benchmark(autostart: bool = false, return_to: String = "") -> void:
	if Game.ui == null or not is_instance_valid(Game.ui):
		return
	Game.ui.open("benchmark", {"autostart": autostart, "return_to": return_to})

var _ambient_sync_t: float = 0.0

func _physics_process(delta: float) -> void:
	if missions != null and not get_tree().paused:
		missions.update(delta)
	# Re-evaluate ambient threat permissions a couple of times per second (chapter progress,
	# warping between systems of different danger, reputation truce).
	_ambient_sync_t -= delta
	if _ambient_sync_t <= 0.0:
		_ambient_sync_t = 0.5
		_sync_ambient_directors()
	_staging_t -= delta
	if _staging_t <= 0.0:
		_staging_t = 0.5
		_sync_tutorial_staging()

## True when the tutorial/progression layer has unlocked a feature. Before the tutorial manager
## exists (tests, tools) advanced ambient threats are treated as locked in galaxy play.
func _tutorial_feature(feature: String) -> bool:
	if not Game.has_meta("tutorial"):
		return false
	var t_v: Variant = Game.get_meta("tutorial")
	if t_v == null or not is_instance_valid(t_v) or not (t_v as Object).has_method("feature_unlocked"):
		return false
	return bool((t_v as Object).call("feature_unlocked", feature))

func _system_danger() -> float:
	if system != null and is_instance_valid(system) and system.details is Dictionary:
		return float((system.details as Dictionary).get("danger", 0.0))
	return 0.0

## Ambient hostile waves: arena keeps its legacy sandbox behaviour; galaxy play requires the
## tutorial to have unlocked ambient threats (combat chapter) AND a dangerous system, and never
## during a pirate truce. Home/danger-0 systems are always calm.
func _ambient_waves_allowed(kind: String = "pirates") -> bool:
	if not is_galaxy:
		return arena_variant != "empty" and DisplayServer.get_name() != "headless"
	if DisplayServer.get_name() == "headless":
		return false
	if _system_danger() <= 0.0:
		return false
	if reputation != null and reputation.pirate_truce():
		return false
	var feature := "ambient_threats" if kind == "pirates" else "ambient_fleets"
	return _tutorial_feature(feature)

func _sync_ambient_directors() -> void:
	if Game.director != null and is_instance_valid(Game.director):
		var director := Game.director as AIDirector
		if director != null:
			var want_p := _ambient_waves_allowed("pirates")
			if director.auto_waves != want_p:
				director.auto_waves = want_p
				if want_p and director.wave_timer <= 0.0:
					director.wave_timer = director.first_wave_delay
			if is_galaxy:
				var want_t := DisplayServer.get_name() != "headless" and _tutorial_feature("ambient_traders")
				director.ambient_traders = want_t
	if fleet_director != null and is_instance_valid(fleet_director):
		var want_f := _ambient_waves_allowed("fleets")
		if fleet_director.auto_waves != want_f:
			fleet_director.auto_waves = want_f
			if want_f and fleet_director.wave_timer <= 0.0:
				fleet_director.wave_timer = fleet_director.first_wave_delay

## Applies the fixed fresh-save start: 150 credits, a small starter kit, no unlocked tier-2+
## blueprints and no debug money/items (the old test/soak state is gone).
func _apply_starter_state() -> void:
	if inventory == null or not is_instance_valid(inventory):
		return
	inventory.load_data({})
	inventory.credits = STARTER_CREDITS
	for rid_v: Variant in STARTER_KIT:
		inventory.add(str(rid_v), int(STARTER_KIT[rid_v]))

func _on_reputation_changed(_data: Dictionary) -> void:
	_apply_reputation_effects()

## Applies reputation/progression thresholds to the encounter and fleet directors.
func _apply_reputation_effects() -> void:
	_sync_ambient_directors()

# --- station / economy screen openers ---------------------------------------------------------

## Opens the station hub screen for a docked/targeted station (or a specific service screen:
## "market", "missions", or a services tab like "shipyard"/"hangar"/"crew"/"bar"). Returns the
## screen node or null.
func open_station_screen(station: Vessel, service: String = "") -> Node:
	var ui := Game.ui as ScreenManager
	if ui == null or not is_instance_valid(ui):
		return null
	if station == null or not is_instance_valid(station):
		return null
	var scr_name := "services"
	var args := {
		"station": station, "services": services, "market": market,
		"missions": missions, "language": language, "inventory": inventory,
	}
	if service == "market":
		scr_name = "market"
	elif service == "missions":
		scr_name = "missions"
	elif service != "":
		args["tab"] = service
	return ui.open(scr_name, args)

func open_decipher(args: Dictionary = {}) -> Node:
	var ui := Game.ui as ScreenManager
	if ui == null or not is_instance_valid(ui):
		return null
	var a := args.duplicate()
	if not a.has("language"):
		a["language"] = language
	if not a.has("discoveries"):
		a["discoveries"] = discoveries
	return ui.open("decipher", a)

func open_epilogue(args: Dictionary = {}) -> Node:
	var ui := Game.ui as ScreenManager
	if ui == null or not is_instance_valid(ui):
		return null
	var a := args.duplicate()
	if not a.has("language"):
		a["language"] = language
	return ui.open("epilogue", a)

func _on_screen_closed(data: Dictionary) -> void:
	var sname := str(data.get("name", ""))
	if sname == "benchmark":
		var bd_v: Variant = data.get("data", {})
		var bd: Dictionary = bd_v if bd_v is Dictionary else {}
		var ret := str(bd.get("return_to", ""))
		if ret != "" and Game.ui != null and is_instance_valid(Game.ui) and Game.ui.has_screen(ret):
			Game.ui.call_deferred("open", ret)
		_sync_audio_state()
		return
	if sname != "main_menu":
		return
	var d_v: Variant = data.get("data", {})
	var d: Dictionary = d_v if d_v is Dictionary else {}
	var action := str(d.get("action", ""))
	if action == "new_game" or action == "load":
		call_deferred("_apply_menu_action", d.duplicate())
	elif action == "benchmark":
		call_deferred("open_benchmark", false, "main_menu")
	_audio_combat_hold = 0.0
	_sync_audio_state()

# --- adaptive music / ambience ----------------------------------------------------------------

func _process(delta: float) -> void:
	_audio_accum += delta
	if _audio_accum < AUDIO_TICK:
		return
	_audio_accum = 0.0
	_sync_audio_state()

func _on_audio_screen_opened(data: Dictionary) -> void:
	if str(data.get("name", "")) == "main_menu":
		_sync_audio_state()

func _on_audio_event(_data: Dictionary) -> void:
	_sync_audio_state()

## Current music base ("menu" | "space" | "planet") and ambience loop volumes for the live game
## state. Exposed for tests/tooling; no side effects.
func audio_plan() -> Dictionary:
	var ui_v: Variant = Game.ui
	var menu_open: bool = false
	if ui_v != null and is_instance_valid(ui_v) and ui_v is ScreenManager:
		menu_open = (ui_v as ScreenManager).is_open("main_menu")
	var p: Player = null
	var pv: Variant = Game.player
	if pv != null and is_instance_valid(pv) and pv is Player:
		p = pv as Player
	var on_foot: bool = p != null and p.state == Player.State.ON_FOOT
	var landed: bool = p != null and p.state == Player.State.LANDED
	var warping: bool = p != null and p.state == Player.State.WARPING
	var surface_outside: bool = on_foot and p.onfoot != null and is_instance_valid(p.onfoot) and p.onfoot.is_surface_outside()
	var planet: Planet = null
	if landed or surface_outside:
		planet = _audio_planet(p)
	var base := "space"
	if menu_open:
		base = "menu"
	elif landed or surface_outside:
		base = "planet"
	var loops: Dictionary = {}
	if menu_open:
		loops["amb_station"] = 0.30
	elif on_foot and not surface_outside:
		loops["amb_station"] = 0.55
	elif landed or surface_outside:
		var wid := "clear"
		if planet != null and planet.weather != null:
			wid = planet.weather.current_id
		if wid == "rain" or wid == "storm":
			loops["amb_rain"] = 0.55
		else:
			loops["amb_planet_wind"] = 0.45
	elif warping:
		pass
	else:
		loops["amb_space"] = 0.40
		if p != null and p.vessel != null and p.boarding != null and is_instance_valid(p.boarding) and p.boarding.is_docked(p.vessel):
			loops["amb_station"] = 0.32
	var danger := false
	if not menu_open and not warping and not landed and not surface_outside and p != null and p.state == Player.State.PILOT:
		danger = _player_in_danger(p)
	return {"base": base, "loops": loops, "danger": danger, "menu_open": menu_open, "warping": warping}

func _audio_planet(p: Player) -> Planet:
	if p != null and p.has_method("landed_planet"):
		var pv: Variant = p.call("landed_planet")
		if pv is Planet and is_instance_valid(pv):
			return pv as Planet
	if Game.has_meta("planet"):
		var mv: Variant = Game.get_meta("planet")
		if mv is Planet and is_instance_valid(mv):
			return mv as Planet
	return null

func _player_in_danger(p: Player) -> bool:
	if p == null or p.vessel == null or not is_instance_valid(p.vessel) or p.vessel.design == null:
		return false
	var mine: Vessel = p.vessel
	var pc: Vector2 = Targeting.center(mine)
	var r2: float = AUDIO_COMBAT_RANGE * AUDIO_COMBAT_RANGE
	# A fresh shield hit means combat is underway even if the attacker already broke off.
	var cap: float = float(mine.stats.get("shield_cap", 0.0))
	if cap > 0.0 and mine.shield > 0.0 and mine.shield < cap - 0.5:
		return true
	if not is_inside_tree():
		return false
	for n_v: Node in get_tree().get_nodes_in_group("vessels"):
		if not (n_v is Vessel) or not is_instance_valid(n_v):
			continue
		var v: Vessel = n_v as Vessel
		if v == mine or v.design == null or v.is_derelict or v.is_queued_for_deletion():
			continue
		if not C.hostile(mine.team, v.team):
			continue
		if Targeting.center(v).distance_squared_to(pc) <= r2:
			return true
	return false

func _sync_audio_state() -> void:
	if not is_inside_tree():
		return
	var plan: Dictionary = audio_plan()
	var base := str(plan.get("base", "space"))
	var menu_open := bool(plan.get("menu_open", false))
	var warping := bool(plan.get("warping", false))
	var danger := bool(plan.get("danger", false))
	if danger:
		_audio_combat_hold = AUDIO_COMBAT_HOLD
	else:
		_audio_combat_hold = maxf(0.0, _audio_combat_hold - AUDIO_TICK)

	# --- music base + combat layer (crossfaded by Sfx) ---
	var cur_base: String = Sfx.music_base()
	if menu_open:
		_audio_combat_on = false
		if cur_base != "menu":
			Sfx.music("menu")
	elif warping:
		# Warp: drop any combat layer and return to the calm base while the world is frozen.
		if _audio_combat_on:
			Sfx.music("")
			Sfx.music(base)
			_audio_combat_on = false
		elif cur_base != base:
			Sfx.music(base)
	else:
		if cur_base != base:
			Sfx.music(base)
		var want_combat: bool = _audio_combat_hold > 0.0
		if want_combat and not _audio_combat_on:
			Sfx.music("combat")
			_audio_combat_on = true
		elif not want_combat and _audio_combat_on:
			# Sfx.music("space"/"planet") keeps the combat layer on; a quick "" + base clears it
			# while leaving the base layer's target unchanged (combat fades out, base stays).
			Sfx.music("")
			Sfx.music(base)
			_audio_combat_on = false

	# --- ambience loops ---
	var loops: Dictionary = plan.get("loops", {})
	for lname: String in AMBIENCE_LOOPS:
		var want_vol: float = float(loops.get(lname, 0.0))
		if want_vol > 0.0:
			Sfx.loop(lname, true, want_vol)
			_audio_loops_on[lname] = true
		elif bool(_audio_loops_on.get(lname, false)):
			Sfx.loop(lname, false)
			_audio_loops_on.erase(lname)

func _stop_audio_loops() -> void:
	for k_v: Variant in _audio_loops_on.keys():
		Sfx.loop(str(k_v), false)
	_audio_loops_on.clear()

func _apply_menu_action(d: Dictionary) -> void:
	var action := str(d.get("action", ""))
	if action == "new_game":
		if not is_galaxy or system == null:
			Ev.toast("New Game needs the galaxy campaign.", "warn")
			return
		var sd := int(d.get("seed", 0))
		if sd == 0:
			sd = DEFAULT_GALAXY_SEED
		new_game(sd, int(d.get("system", -1)))
		Ev.toast("New galaxy seeded  %d" % sd, "good")
	elif action == "load":
		var slot := str(d.get("slot", ""))
		if slot == "":
			return
		if Save.load_game(slot):
			Ev.toast("Loaded %s" % slot, "good")
		else:
			Ev.toast("Could not load %s: %s" % [slot, Save.last_error], "bad")

# --- galaxy mode -----------------------------------------------------------------------------

func _build_galaxy_world() -> Node2D:
	var sd := _parse_seed_arg()
	if sd == 0:
		sd = int(Game.galaxy_seed)
	if sd == 0:
		sd = DEFAULT_GALAXY_SEED
	Game.galaxy_seed = sd
	galaxy = Galaxy.generate(sd)
	var sid := _parse_system_arg()
	if sid < 0:
		sid = Galaxy.HOME_ID
	sid = clampi(sid, 0, maxi(galaxy.systems.size() - 1, 0))
	_start_system = sid
	var sys := StarSystem.new()
	sys.name = "StarSystem"
	world_viewport.add_child(sys)
	sys.setup(galaxy, sid)
	system = sys
	Game.system = sys
	Game.world = sys

	warp_overlay = WarpOverlay.new()
	warp_overlay.name = "WarpOverlay"
	add_child(warp_overlay)

	_save_provider = Galaxy.SaveProvider.new()
	_save_provider.save_cb = Callable(self, "_save_galaxy_data")
	_save_provider.load_cb = Callable(self, "_load_galaxy_data")
	Save.register(_save_provider, "galaxy")
	Ev.on("save_request", _on_save_request)
	return sys

## Starter ship for galaxy play: the roomy Wren-class Pathfinder with a real multi-room interior
## (cockpit, corridor, quarters, medbays, cargo holds, reactor rooms, airlock) and a warp drive.
func _galaxy_starter_design() -> ShipDesign:
	return ExampleDesigns.pathfinder_ship()

func _spawn_galaxy_starter(player: Player) -> void:
	if player == null or system == null or galaxy == null:
		return
	# New Game can be triggered while a previous starter ship is still in the world (the title
	# screen boots a galaxy in the background): release it cleanly so only one Pathfinder spawns.
	var old_v: Vessel = player.vessel
	if old_v != null and is_instance_valid(old_v) and not old_v.is_queued_for_deletion():
		if player.boarding != null and is_instance_valid(player.boarding):
			player.boarding.detach_and_cleanup(old_v)
		if old_v.pilot == player or old_v.pilot == player.character:
			old_v.pilot = null
		player.set_vessel(null)
		old_v.queue_free()
	# Face the station's true centre (main_station_pos is the node origin, offset by the
	# station's centre of mass), so the home Pathfinder opens level, nose toward the station.
	var face_pos := system.main_station_pos
	if not system.station_list.is_empty():
		var st0 := system.station_list[0] as Vessel
		if st0 != null and is_instance_valid(st0):
			face_pos = Targeting.center(st0)
	var rot := (face_pos - system.spawn_point).angle()
	if _start_system == Galaxy.HOME_ID:
		rot = 0.0
	var v := player.spawn_ship(_galaxy_starter_design(), system.spawn_point, rot)
	if v != null:
		v.add_cargo("warp_fuel", STARTING_WARP_FUEL)
		if fleet != null and is_instance_valid(fleet):
			fleet.register_owned(v, "player")
	player.system_id = _start_system
	galaxy.mark_visited(_start_system)
	galaxy.record_known_stations(_start_system, system.details, true)

## Starts a fresh galaxy game (new seed and/or starting system) in the running galaxy-mode main.
func new_game(seed_value: int = 0, p_system_id: int = -1) -> void:
	if not is_galaxy or system == null:
		return
	var sd := seed_value
	if sd == 0:
		sd = int(Game.galaxy_seed)
	if sd == 0:
		sd = DEFAULT_GALAXY_SEED
	Game.galaxy_seed = sd
	galaxy = Galaxy.generate(sd)
	Game.mode = C.GAME_CREATIVE if OS.get_cmdline_user_args().has("--creative") else C.GAME_NORMAL
	if inventory != null:
		_apply_starter_state()
		inventory.last_safe_station = ""
	if discoveries != null:
		discoveries.reset()
	if reputation != null:
		reputation.reset()
	if market != null:
		market.reset()
	if salvage != null:
		salvage.reset()
	if missions != null:
		missions.reset()
	if language != null:
		language.reset()
	if services != null:
		services.reset()
	if fleet_director != null and is_instance_valid(fleet_director):
		fleet_director.reset()
	if fleet != null and is_instance_valid(fleet):
		fleet.reset()
	if scanner != null and scanner.has_method("cancel_scan"):
		scanner.cancel_scan()
	var sid := p_system_id if p_system_id >= 0 else Galaxy.HOME_ID
	sid = clampi(sid, 0, maxi(galaxy.systems.size() - 1, 0))
	_start_system = sid
	_clear_staged_vessels()
	system.setup(galaxy, sid)
	if salvage != null:
		salvage.apply_to_system(system)
	var player := Game.player as Player
	if player != null:
		player.system_id = sid
		_spawn_galaxy_starter(player)
	# Fresh campaign: reset onboarding (intro card + Mara's first call) and waypoints.
	if comms_director != null and is_instance_valid(comms_director):
		comms_director.reset()
	if waypoints != null and is_instance_valid(waypoints):
		waypoints.reset()
	if ship_crew != null and is_instance_valid(ship_crew):
		ship_crew.reset()
	if tutorial_guide != null and is_instance_valid(tutorial_guide):
		tutorial_guide.reset()
	_sync_tutorial_staging()

# --- tutorial world staging ------------------------------------------------------------------

## Toasts a clear, actionable warning when severe weather rolls in over the player's planet.
func _on_weather_changed(d: Dictionary) -> void:
	if not is_galaxy:
		return
	var planet: Variant = d.get("planet", null)
	if planet == null or not is_instance_valid(planet) or Game.player == null or not is_instance_valid(Game.player):
		return
	var pl := Game.player as Player
	var near := false
	if Game.has_meta("planet") and Game.get_meta("planet") == planet:
		near = true
	elif pl.vessel != null and is_instance_valid(pl.vessel) and (planet as Object).has_method("in_atmosphere"):
		near = bool((planet as Object).call("in_atmosphere", Targeting.center(pl.vessel)))
	elif pl.character != null and is_instance_valid(pl.character) and pl.character.vessel == null and (planet as Object).has_method("contains_world"):
		near = bool((planet as Object).call("contains_world", pl.character.world_pos()))
	if not near:
		return
	var hull_v: Variant = d.get("hull", {})
	var hull_dps := 0.0
	if hull_v is Dictionary:
		hull_dps = float((hull_v as Dictionary).get("dps", 0.0))
	var wname := str(d.get("name", "Storm"))
	var wdesc := str(d.get("desc", ""))
	var msg := "Weather: %s" % wname
	if wdesc != "":
		msg += " - " + wdesc
	if hull_dps > 0.0:
		msg += " Exposed ships take damage - land or leave the planet."
	else:
		msg += " Watch your suit protection."
	Ev.toast(msg, "warn")

func _on_tutorial_changed(_data: Dictionary) -> void:
	_sync_tutorial_staging()

## True when a staged vessel is now the player's own ship / claimed prize / occupied ship and must
## never be freed by tutorial cleanup (e.g. the claimed raider hulk at the end of chapter 4).
func _vessel_protected_from_cleanup(v: Vessel) -> bool:
	if v == null or not is_instance_valid(v):
		return true
	if v.team == C.TEAM_PLAYER or v.has_meta("claimed_from"):
		return true
	if fleet != null and is_instance_valid(fleet) and fleet.is_owned(v):
		return true
	var pl := Game.player as Player
	if pl != null and is_instance_valid(pl):
		if pl.vessel == v:
			return true
		var cv: Variant = pl.get("character")
		if cv is Character and is_instance_valid(cv) and (cv as Character).vessel == v:
			return true
	return false

func _clear_staged_vessels() -> void:
	for i in range(_staged_vessels.size() - 1, -1, -1):
		var v_v: Vessel = _staged_vessels[i]
		_staged_vessels.remove_at(i)
		if not is_instance_valid(v_v) or v_v.is_queued_for_deletion():
			continue
		if _vessel_protected_from_cleanup(v_v):
			v_v.set_meta("tutorial_staged", false)
			continue
		if v_v.is_inside_tree():
			v_v.queue_free()

## Drops staged tutorial ships from earlier lessons (never claimed / occupied / docked ones).
func _prune_staged_obsolete(keep_keys: Array[String]) -> void:
	for i in range(_staged_vessels.size() - 1, -1, -1):
		var v_v: Vessel = _staged_vessels[i]
		if not is_instance_valid(v_v) or v_v.is_queued_for_deletion():
			_staged_vessels.remove_at(i)
			continue
		var keep := false
		for k: String in keep_keys:
			if bool(v_v.get_meta(k, false)):
				keep = true
				break
		if keep:
			continue
		_staged_vessels.remove_at(i)
		if _vessel_protected_from_cleanup(v_v):
			v_v.set_meta("tutorial_staged", false)
			continue
		if v_v.is_inside_tree():
			v_v.queue_free()

func _staged_vessel(meta_key: String) -> Vessel:
	for i in range(_staged_vessels.size() - 1, -1, -1):
		var v_v: Vessel = _staged_vessels[i]
		if not is_instance_valid(v_v) or v_v.is_queued_for_deletion():
			_staged_vessels.remove_at(i)
			continue
		if bool(v_v.get_meta(meta_key, false)):
			return v_v
	return null

func _stage_pos(side: float, along: float) -> Vector2:
	var st := system.main_station_pos
	var a := st - system.star_pos
	if a.length_squared() < 1.0:
		a = Vector2.RIGHT
	a = a.normalized()
	var s := Vector2(-a.y, a.x)
	var pos := st + s * side + a * along
	# Keep staged tutorial ships clear of the star's lethal corona and big bodies.
	for i in 6:
		var too_close_star: bool = pos.distance_to(system.star_pos) < system.star_lethal_radius() * 1.8
		var in_body: bool = not system.body_at(pos, 240.0).is_empty()
		if not too_close_star and not in_body:
			break
		pos = st + (pos - st).rotated(0.7)
	return pos

func _ensure_staged(meta_key: String, design: ShipDesign, side: float, along: float, team: int, derelict: bool) -> Vessel:
	var have := _staged_vessel(meta_key)
	if have != null:
		return have
	return _ensure_staged_at(meta_key, design, _stage_pos(side, along), team, derelict, 1.0)

func _ensure_staged_at(meta_key: String, design: ShipDesign, pos: Vector2, team: int, derelict: bool, hp_frac: float = 1.0) -> Vessel:
	var have := _staged_vessel(meta_key)
	if have != null:
		return have
	if system == null or not is_instance_valid(system) or design == null:
		return null
	var v := Vessel.new()
	v.name = "Tutorial_" + meta_key
	system.add_child(v)
	v.setup(design, {"team": team, "pos": pos, "rot": 0.0, "derelict": derelict})
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	if derelict:
		v.is_derelict = true
	if hp_frac < 1.0:
		# Lesson targets are intentionally fragile so a new pilot's first bursts land clearly.
		for uid_v: Variant in v.hp.keys():
			v.hp[uid_v] = maxf(1.0, float(v.hp[uid_v]) * hp_frac)
		v.shield = 0.0
	v.set_meta(meta_key, true)
	v.set_meta("tutorial_staged", true)
	_staged_vessels.append(v)
	return v

## Spawn point relative to the player's current ship, rotated away from bodies and the station so
## chapter 3 practice targets appear right beside the pilot instead of back at the station.
func _stage_pos_near_player(offset: Vector2, clearance: float = 150.0) -> Vector2:
	var base := system.main_station_pos + Vector2(-560.0, 240.0)
	var pl := Game.player as Player
	var own_v: Vessel = null
	if pl != null and is_instance_valid(pl):
		var pv: Variant = pl.get("vessel")
		if pv is Vessel and is_instance_valid(pv):
			own_v = pv as Vessel
			base = Targeting.center(own_v)
	for i in 8:
		var pos := base + offset.rotated(float(i) * TAU / 8.0)
		if pos.distance_to(system.star_pos) < system.star_lethal_radius() * 1.8:
			continue
		if not system.body_at(pos, clearance).is_empty():
			continue
		var blocked := false
		for st_v: Variant in system.station_list:
			if st_v is Vessel and is_instance_valid(st_v) and pos.distance_to(Targeting.center(st_v as Vessel)) < 520.0:
				blocked = true
				break
		if blocked:
			continue
		# Keep clear of other ships (e.g. a claimed hulk still docked to the Pathfinder).
		for n_v: Node in get_tree().get_nodes_in_group("vessels"):
			if not (n_v is Vessel) or not is_instance_valid(n_v):
				continue
			var ov := n_v as Vessel
			if ov == own_v or ov.is_queued_for_deletion():
				continue
			if pos.distance_to(Targeting.center(ov)) < 320.0:
				blocked = true
				break
		if blocked:
			continue
		return pos
	return base + offset

## Tutorial ships are peaceful practice targets / derelicts: remove any crew the ambient
## CrewSpawner put aboard them, but leave real derelicts elsewhere untouched.
func _pacify_staged_vessels() -> void:
	for i in range(_staged_vessels.size() - 1, -1, -1):
		var v_v: Vessel = _staged_vessels[i]
		if not is_instance_valid(v_v) or v_v.is_queued_for_deletion():
			_staged_vessels.remove_at(i)
			continue
		var inter: ShipInterior = v_v.get_interior()
		if inter == null:
			continue
		for occ_v: Variant in inter.occupants.duplicate():
			if not (occ_v is Character):
				continue
			var c: Character = occ_v as Character
			var pc_v: Variant = null
			if Game.player != null and is_instance_valid(Game.player):
				pc_v = Game.player.get("character")
			if pc_v != null and c == pc_v:
				continue
			if c.alive:
				c.die("tutorial_cleanup")
			if is_instance_valid(c) and c.get_parent() == v_v:
				c.queue_free()
		v_v.pilot = null

func _sync_tutorial_staging() -> void:
	if not is_galaxy or system == null or not is_instance_valid(system) or tutorial_guide == null or not is_instance_valid(tutorial_guide):
		return
	if tutorial_guide.needs_intro() or tutorial_guide.is_skipped() or tutorial_guide.is_completed():
		_clear_staged_vessels()
		return
	var ch := tutorial_guide.chapter()
	var sid := str(tutorial_guide.current_step().get("id", ""))
	if ch == 0:
		_clear_staged_vessels()
		return
	# Keep only the ships the active lesson needs; claimed/occupied ships are always protected.
	var keep: Array[String] = []
	if ch == 1:
		keep.append("tutorial_derelict")
	elif ch == 3:
		keep.append("tutorial_training")
		keep.append("tutorial_pirate")
	elif ch == 4:
		keep.append("tutorial_boarding")
	elif ch == 5 and sid == "scan_signal":
		keep.append("tutorial_signal")
	_prune_staged_obsolete(keep)
	if ch == 5:
		# Chapter 5 finale: place a drifting signal echo right beside the arrival point so the
		# last lesson is a short scan, not a 50 km flight across an empty system.
		if sid == "scan_signal":
			var sig := ExampleDesigns.wreck()
			sig.name = "Signal Echo"
			sig.paint = 4
			_ensure_staged_at("tutorial_signal", sig, _stage_pos_near_player(Vector2(340.0, -90.0)), C.TEAM_NEUTRAL, true)
		_pacify_staged_vessels()
		return
	if ch > 5:
		_clear_staged_vessels()
		return
	# Chapter 1: a safe, guaranteed derelict just off Meridian Station for the salvage lesson.
	if ch == 1:
		var d := ExampleDesigns.hauler()
		d.name = "Derelict Mule"
		d.paint = 6
		d.meta["role"] = "Derelict Mule"
		_ensure_staged("tutorial_derelict", d, 620.0, 160.0, C.TEAM_NEUTRAL, true)
	# Chapter 3: practice drone then a lone passive scout, staged beside the pilot and fragile
	# enough that a first burst of pulse-laser fire destroys them in a few seconds.
	if ch == 3:
		if sid == "open_tactical" or sid == "destroy_target":
			var td := ExampleDesigns.starter_drone()
			td.name = "Training Drone"
			td.paint = 6
			_ensure_staged_at("tutorial_training", td, _stage_pos_near_player(Vector2(-380.0, -180.0)), C.TEAM_PIRATE, false, 0.3)
		if sid == "defeat_pirate":
			var pd := ExampleDesigns.starter_ship()
			pd.name = "Rust Scout"
			pd.paint = 2
			_ensure_staged_at("tutorial_pirate", pd, _stage_pos_near_player(Vector2(-420.0, 150.0)), C.TEAM_PIRATE, false, 0.3)
	# Chapter 4: a crewless raider hulk to board and claim.
	if ch == 4 and (sid == "board_pirate" or sid == "claim_ship"):
		var bd := ExampleDesigns.hauler()
		bd.name = "Raider Hulk"
		bd.paint = 2
		# Distinct discovery role so scanning it does not reuse the Derelict Mule's log entry.
		bd.meta["role"] = "Raider Hulk"
		_ensure_staged("tutorial_boarding", bd, 980.0, 90.0, C.TEAM_NEUTRAL, true)
	_pacify_staged_vessels()

# --- save provider ---------------------------------------------------------------------------

func _on_save_request(data: Dictionary) -> void:
	if not is_galaxy or galaxy == null:
		return
	var reason := str(data.get("reason", "auto"))
	call_deferred("_autosave_now", reason)

func _autosave_now(reason: String) -> void:
	if not is_galaxy or galaxy == null:
		return
	Save.autosave(reason)

func _save_galaxy_data() -> Dictionary:
	if galaxy == null or system == null:
		return {}
	var p := Game.player as Player
	var sid := system.sid
	if p != null and is_instance_valid(p) and p.system_id >= 0:
		sid = p.system_id
	var data := {
		"galaxy_seed": str(Game.galaxy_seed),
		"system_id": sid,
		"pos": Save.v2(Vector2.ZERO),
		"rot": 0.0,
		"landed": false,
		"landed_key": "",
		"landed_planet_id": -1,
		"landed_moon_id": -1,
		"warp_fuel": 0,
		"warp_range": 0,
		"visited": [],
		"known_stations": {},
	}
	var vis: Array = []
	for vid_v: Variant in galaxy.visited:
		vis.append(int(vid_v))
	vis.sort()
	data["visited"] = vis
	var ks: Dictionary = {}
	for ksid_v: Variant in galaxy.known_stations:
		var names: Array = []
		var names_v: Variant = galaxy.known_stations[ksid_v]
		if names_v is Array:
			for n_v: Variant in (names_v as Array):
				names.append(str(n_v))
		ks[str(int(ksid_v))] = names
	data["known_stations"] = ks
	if p != null and is_instance_valid(p):
		var st := p.warp_stats()
		data["warp_fuel"] = int(st.get("fuel", 0))
		data["warp_range"] = int(st.get("range", 0))
		if p._vessel_valid():
			var v: Vessel = p.vessel
			data["pos"] = Save.v2(p.vessel_center())
			data["rot"] = v.rotation
			data["landed"] = p.is_landed()
			if p.is_landed():
				data["landed_key"] = p.landed_key()
				data["landed_planet_id"] = p.landed_planet_id()
				data["landed_moon_id"] = p.landed_moon_id()
				# Store the ship position relative to the (orbiting) planet's centre.
				data["landed_offset"] = Save.v2(p.vessel_center() - p.landed_planet_center())
	return data

func _load_galaxy_data(d: Dictionary) -> void:
	if not is_galaxy or system == null:
		return
	var seed_saved := int(str(d.get("galaxy_seed", "0")))
	if seed_saved <= 0:
		seed_saved = int(Game.galaxy_seed)
	if seed_saved <= 0:
		seed_saved = DEFAULT_GALAXY_SEED
	if galaxy == null or galaxy.seed_value != seed_saved or int(Game.galaxy_seed) != seed_saved:
		Game.galaxy_seed = seed_saved
		galaxy = Galaxy.generate(seed_saved)
		system.galaxy = galaxy
		# Force a rebuild even if the id happens to match the old system.
		system.sid = -1
		system.details = {}
	var sid_v: Variant = d.get("system_id", null)
	var sid := 0
	if sid_v == null:
		var p0 := Game.player as Player
		if p0 != null and is_instance_valid(p0):
			sid = p0.system_id
	else:
		var sid_f := float(sid_v)
		sid = int(sid_f) if is_finite(sid_f) else 0
	sid = clampi(sid, 0, maxi(galaxy.systems.size() - 1, 0))
	_start_system = sid

	galaxy.visited.clear()
	var vis_v: Variant = d.get("visited", [])
	if vis_v is Array:
		for id_v: Variant in (vis_v as Array):
			var vid := int(id_v)
			if vid >= 0 and vid < galaxy.systems.size():
				galaxy.visited[vid] = true
	galaxy.known_stations.clear()
	var ks_v: Variant = d.get("known_stations", {})
	if ks_v is Dictionary:
		for k_v: Variant in (ks_v as Dictionary):
			var ksid := int(str(k_v))
			var arr_v: Variant = (ks_v as Dictionary)[k_v]
			if arr_v is Array and ksid >= 0 and ksid < galaxy.systems.size():
				var names: Array = []
				for n_v: Variant in (arr_v as Array):
					names.append(str(n_v))
				galaxy.known_stations[ksid] = names

	var p := Game.player as Player
	var pos := Vector2.INF
	var pos_v: Variant = d.get("pos", null)
	if pos_v is Array:
		pos = Save.to_v2(pos_v, Vector2.INF)
	if not pos.is_finite():
		pos = Vector2.INF
	var rot := 0.0
	var rot_v: Variant = d.get("rot", 0.0)
	if rot_v is float or rot_v is int:
		rot = float(rot_v)
	if p != null and is_instance_valid(p):
		p.enter_system(sid, pos, rot)
	else:
		if system.sid != sid or system.details.is_empty():
			system.setup(galaxy, sid)
	# Restore cargo fuel and the landed state.
	if p == null or not is_instance_valid(p):
		return
	if p._vessel_valid():
		var v: Vessel = p.vessel
		var fuel_saved := 0
		var fv: Variant = d.get("warp_fuel", 0)
		if fv is float or fv is int:
			fuel_saved = maxi(0, int(fv))
		v.cargo.erase("warp_fuel")
		if fuel_saved > 0:
			var cap := int(v.stats.get("cargo_cap", 0.0))
			var space := maxi(0, cap - v.cargo_used())
			if space > 0:
				v.cargo["warp_fuel"] = mini(fuel_saved, space)
		if bool(d.get("landed", false)):
			var lpos := pos
			var lp_v: Variant = d.get("landed_pos", null)
			if lp_v is Array:
				lpos = Save.to_v2(lp_v, pos)
			if not lpos.is_finite():
				lpos = pos
			if not lpos.is_finite():
				lpos = system.spawn_point
			var lkey := str(d.get("landed_key", ""))
			var lpid := int(d.get("landed_planet_id", -1))
			var lmid := int(d.get("landed_moon_id", -1))
			var body := _find_body_by_key(lkey, lpid, lmid)
			if not body.is_empty():
				# Landed: position is saved relative to the planet centre, which may have moved
				# along its orbit since the save was written.
				var off_v: Variant = d.get("landed_offset", null)
				if off_v is Array:
					var bc_v: Variant = body.get("center", Vector2.ZERO)
					var bc: Vector2 = bc_v if bc_v is Vector2 else Vector2.ZERO
					var off := Save.to_v2(off_v, Vector2.ZERO)
					if bc.is_zero_approx():
						var bn_v: Variant = body.get("node", null)
						if bn_v is Node2D and is_instance_valid(bn_v):
							bc = (bn_v as Node2D).position
					lpos = bc + off
				p.restore_landed_state(body, lpos, rot)

func _find_body_by_key(key: String, planet_id: int, moon_id: int) -> Dictionary:
	if system == null:
		return {}
	for entry: Dictionary in system.body_entries:
		if key != "" and str(entry.get("key", "")) == key:
			return entry
	for entry2: Dictionary in system.body_entries:
		if moon_id < 0 and str(entry2.get("kind", "")) == "planet" and int(entry2.get("id", -1)) == planet_id:
			return entry2
		if moon_id >= 0 and str(entry2.get("kind", "")) == "moon" and int(entry2.get("parent_planet_id", -1)) == planet_id and int(entry2.get("moon_id", -1)) == moon_id:
			return entry2
	return {}

# --- arguments / helpers ---------------------------------------------------------------------

func _under_test_runner() -> bool:
	if not is_inside_tree():
		return false
	var tree := get_tree()
	if tree == null or tree.current_scene == null:
		return false
	return tree.current_scene.scene_file_path == TEST_RUNNER_SCENE

func _parse_arena_arg() -> String:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--arena="):
			var v := a.substr(8).strip_edges()
			if v != "":
				return v
	return ""

func _parse_seed_arg() -> int:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--seed="):
			var v := a.substr(7).strip_edges()
			if v.is_valid_int():
				return v.to_int()
	return 0

func _parse_system_arg() -> int:
	for a: String in OS.get_cmdline_user_args():
		if a.begins_with("--system="):
			var v := a.substr(9).strip_edges()
			if v == "":
				continue
			if v.is_valid_int():
				return v.to_int()
			if galaxy != null:
				var id := galaxy.find_by_name(v)
				if id >= 0:
					return id
	return -1

func _apply_settings(_data: Dictionary = {}) -> void:
	_apply_resolution()

## Enables/disables the 2D FSR 1.0 spatial upscaler (EASU+RCAS) on the world display. Works with
## the Resolution scale slider: render the world below 100% and let FSR reconstruct to window res.
func _apply_upscaler() -> void:
	if world_tex == null:
		return
	var mode := str(Settings.get_value("upscaler"))
	var dst_i: Vector2i = Vector2i(maxi(8, get_window().size.x), maxi(8, get_window().size.y))
	var src_i: Vector2i = world_viewport.size
	if src_i.x < 8 or src_i.y < 8:
		src_i = dst_i
	var temporal_on: bool = mode == "temporal" and _temporal != null and _temporal.shader_ok()
	if _temporal != null:
		_temporal.set_active(temporal_on, src_i, dst_i, world_tex if temporal_on else null)
	if temporal_on:
		if world_tex.material != null:
			world_tex.material = null
		var ot := _temporal.output_texture()
		if ot != null and world_tex.texture != ot:
			world_tex.texture = ot
		return
	if world_tex.texture != world_viewport.get_texture():
		world_tex.texture = world_viewport.get_texture()
	if mode == "fsr1" and _upscale_mat != null:
		if world_tex.material != _upscale_mat:
			world_tex.material = _upscale_mat
		_upscale_mat.set_shader_parameter("src_tex", world_viewport.get_texture())
		_upscale_mat.set_shader_parameter("src_size", Vector2(src_i))
		_upscale_mat.set_shader_parameter("dst_size", Vector2(dst_i))
		_upscale_mat.set_shader_parameter("sharpness", 0.2)
	elif world_tex.material != null:
		world_tex.material = null

func _apply_resolution() -> void:
	var win := get_window()
	var scale := clampf(float(Settings.get_value("res_scale")), 0.25, 1.0)
	var px := Vector2(win.size)
	if px.x < 16.0 or px.y < 16.0:
		px = Vector2(1920, 1080)
	var want := Vector2i(maxi(64, roundi(px.x * scale)), maxi(64, roundi(px.y * scale)))
	if world_viewport.size != want:
		world_viewport.size = want
	_apply_upscaler()
