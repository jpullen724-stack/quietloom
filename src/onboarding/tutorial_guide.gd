class_name TutorialGuide
extends Node
## Linear NPC-driven onboarding / progression. One step at a time; each step is taught by a named
## NPC call and completed by a real in-game action. Also the single source of truth for feature
## unlocking (HUD progressive disclosure + input gates). Save provider: "tutorial".

const SAVE_KEY := "tutorial"
const RAW_ORES: Array[String] = ["ferrite_ore", "silicate", "copper_ore", "titanium_ore", "carbon", "sulfur", "water_ice", "lumen_crystal", "biomass"]

const CHAPTER_TITLES: Array[String] = [
	"Wake Up", "Scrap & Craft", "First Refit", "First Blood",
	"Living Ship", "The Signal", "Free Play",
]

## Step table. `waypoint` is resolved at runtime in _waypoint_for_step().
const STEPS: Array[Dictionary] = [
	{"id": "dock", "ch": 0, "title": "Dock at Meridian Station",
		"text": "Mara Voss is hailing you. Fly up to Meridian Station and press F when the dock prompt appears. W/S flies forward and reverse without flipping the hull, Q/E slides you sideways, and A/D only turns the hull. Reverse and strafe only move you if a thruster or an RCS quad points that way — your loaner has RCS quads, but custom hulls may not.",
		"hint": "W/S fwd/reverse (no flip) · Q/E strafe · A/D turn · Space brake · F dock · reverse/strafe need thrusters/RCS", "keys": ["W", "S", "Q", "E", "A", "D", "Space", "F"]},
	{"id": "leave_cockpit", "ch": 0, "title": "Step out of the cockpit",
		"text": "The clamps are locked. Press V to step out of the pilot seat and walk your loaner Pathfinder.",
		"hint": "V: walk ship while docked · scroll wheel zooms in", "keys": ["V"]},
	{"id": "explore_ship", "ch": 0, "title": "Look around your ship",
		"text": "Walk into at least two other rooms — quarters, medbay, cargo hold or reactor.",
		"hint": "WASD walk · doors open as you approach · scroll to zoom in", "keys": ["W", "A", "S", "D", "Scroll"]},
	{"id": "sit_helm", "ch": 0, "title": "Return to the helm",
		"text": "Walk back to the cockpit and press F at the helm to take the pilot seat.",
		"hint": "F at the helm sits back down", "keys": ["F"]},
	{"id": "station_services", "ch": 0, "title": "Check in with Meridian Station",
		"text": "Docked, press F to open Station Services and see what Meridian offers.",
		"hint": "Press F docked to open Station Services", "keys": ["F"]},
	{"id": "scan_derelict", "ch": 1, "title": "Scan the drifting derelict",
		"text": "Mara marked a derelict near the station. Press U to undock, fly to the marker and press R to scan it.",
		"hint": "U undocks · R scans the marked target", "keys": ["U", "R"]},
	{"id": "dock_derelict", "ch": 1, "title": "Dock with the derelict",
		"text": "Bring your docking clamp close to the derelict and press F to latch on.",
		"hint": "Slow down near the marker, then press F to dock", "keys": ["F"]},
	{"id": "board_loot", "ch": 1, "title": "Board and search a crate",
		"text": "Tap F to step aboard your ship, walk through the dock tube into the wreck and search a cargo crate.",
		"hint": "WASD walk through the dock tube · F searches a crate", "keys": ["W", "A", "S", "D", "F"]},
	{"id": "return_station", "ch": 1, "title": "Return to Meridian Station",
		"text": "Walk back through the dock tube to your own helm (F to sit), then press U to undock and fly back to Meridian Station.",
		"hint": "Own helm: F to sit · U undocks · fly to station · F docks", "keys": ["F", "U"]},
	{"id": "land_planet", "ch": 1, "title": "Land on the homeworld",
		"text": "Undock (press U) and fly to the marked green homeworld. Enter its glowing atmosphere ring, brake below 140 and press L to land.",
		"hint": "U undocks · fly into the atmosphere ring · Space brakes · L lands", "keys": ["W", "A", "S", "D", "Space", "L", "U"]},
	{"id": "leave_ship_surface", "ch": 1, "title": "Step onto the surface",
		"text": "Press F to leave the ship and step out onto the planet.",
		"hint": "Press F in the landed ship", "keys": ["F"]},
	{"id": "mine_ore", "ch": 1, "title": "Mine some ore",
		"text": "Point the mouse at a Ferrite, Copper, Carbon or Silicate vein and hold right-click to cut it loose.",
		"hint": "Aim at Ferrite / Copper / Carbon / Silicate ore · hold RMB to mine", "keys": ["RMB"]},
	{"id": "craft", "ch": 1, "title": "Refine it at the fabricator",
		"text": "Open Inventory with I, switch to the Craft tab and refine the ore you mined.",
		"hint": "I opens Inventory · Craft tab · Craft x1", "keys": ["I"]},
	{"id": "return_to_ship", "ch": 1, "title": "Board your ship and take off",
		"text": "Walk back to your ship, press F to board, then press L to lift off into orbit.",
		"hint": "Follow the marker back to your ship · F boards · L lifts off to orbit", "keys": ["W", "A", "S", "D", "F", "L"]},
	{"id": "open_builder", "ch": 2, "title": "Open the ship builder",
		"text": "Get back to space and press B to open the ship builder. Check the STATS panel: Forward, Reverse, Left and Right thrust must all be covered — an RCS quad pushes every direction, while a directional thruster only pushes along its arrow/facing. If a direction shows NO THRUST, the ship cannot move that way. Fix any validation warnings before you Apply.",
		"hint": "B opens the builder while piloting in space · STATS shows Forward / Reverse / Left / Right thrust coverage", "keys": ["B"]},
	{"id": "apply_refit", "ch": 2, "title": "Refit your ship",
		"text": "Pick a part on the left, click an empty cell next to the hull (or bind a weapon to key 2), keep all four thrust directions covered (an RCS quad pushes every way; rotate a directional thruster so its arrow points where you need to move), clear the validation warnings and press Apply.",
		"hint": "Pick a part · click beside the hull · check 4-way thrust + warnings · Apply (top right)", "keys": ["B"]},
	{"id": "open_tactical", "ch": 3, "title": "Check your tactical map",
		"text": "Sefa Orr sent a practice drone near you. Open the tactical map with T to see everything around you.",
		"hint": "T opens the tactical map · Tab cycles targets", "keys": ["T"]},
	{"id": "destroy_target", "ch": 3, "title": "Destroy the training drone",
		"text": "Target the drone, keep the cursor on it and fire with LMB or 1.",
		"hint": "Mouse aims your guns · LMB or 1 fires · Space brakes", "keys": ["Tab", "LMB", "1"]},
	{"id": "defeat_pirate", "ch": 3, "title": "Drive off the pirate scout",
		"text": "A lone scout is shadowing you. Break it before it calls friends.",
		"hint": "Keep firing · Q/E strafe · Shift boosts · watch heat", "keys": ["LMB", "Q", "E", "Shift"]},
	{"id": "hire_crew", "ch": 3, "title": "Hire your first crew member",
		"text": "Dock at the station and open Services → Crew Office. Hire a specialist to crew your ship.",
		"hint": "Dock · F Station Services · Crew Office", "keys": ["F"]},
	{"id": "set_waypoint", "ch": 4, "title": "Set a navigation waypoint",
		"text": "Open the tactical map with T, move the cursor and press B to drop a navigation waypoint.",
		"hint": "T tactical map · move cursor · B sets the waypoint", "keys": ["T", "B"]},
	{"id": "board_pirate", "ch": 4, "title": "Board the raider hulk",
		"text": "Mara found a derelict raider nearby. Scan it, dock, step aboard and loot a crate.",
		"hint": "R scan · F dock/board · walk the dock tube · F loot", "keys": ["R", "F"]},
	{"id": "claim_ship", "ch": 4, "title": "Claim a ship for your fleet",
		"text": "At the raider's empty helm, hold F to claim the vessel for your fleet.",
		"hint": "Walk to the raider's helm · hold F to claim", "keys": ["F"]},
	{"id": "warp", "ch": 5, "title": "Follow the signal",
		"text": "Walk back to your Pathfinder helm (F to sit) — the loaner carries the warp drive. Open the galaxy map with M, click a neighbouring star, then press WARP.",
		"hint": "Pathfinder helm: F to sit · M galaxy map · click a neighbour · WARP/Enter", "keys": ["F", "M"]},
	{"id": "scan_signal", "ch": 5, "title": "Scan the signal echo",
		"text": "The signal echoes from a drifting wreck just ahead. Face it and press R to scan it.",
		"hint": "Aim at the marked echo · R scans what is in front of you", "keys": ["R"]},
	{"id": "free_play", "ch": 6, "title": "You're cleared for free flight",
		"text": "The galaxy is yours: take contracts, follow the signal, refit, board, build and grow your crew and fleet.",
		"hint": "Esc pause · H controls · T tactical · M galaxy map", "keys": []},
]

const CHAPTER_CALLS: Dictionary = {
	0: ["mara", [
		"Wake up, salvager. Your Guild loaner is in orbit off Meridian Station.",
		"Clamps are open. Fly up to the station and press F when the dock prompt appears — we'll talk properly inside.",
	]],
	1: ["mara", [
		"Nice and gentle on the stick. Your first job is a drifting derelict just off the station.",
		"Scan it with R, latch on with F, then board and see what the cargo crates are holding.",
	]],
	2: ["orin", [
		"Orin Kade, station shipwright. Check your STATS: RCS quads push every way, directional thrusters push only along their arrow.",
		"Press B to open the builder. NO THRUST means you cannot move that way — cover all four directions, fix warnings and Apply.",
	]],
	3: ["sefa", [
		"Sefa Orr, gunnery. I put a practice drone right next to you — it won't shoot back.",
		"Tab locks a target, your guns follow the cursor now. Fire with LMB. When it's scrap, a pirate scout is next.",
	]],
	4: ["kael", [
		"Kael Ryn. I left a raider hulk drifting nearby — empty hull, still has a helm and cargo.",
		"Board it, search a crate, and hold F at the empty helm to claim the whole ship for your fleet.",
	]],
	5: ["lio", [
		"Lio Marrow, archive desk. The Lanternkeepers' signal bends around a gravity lens two jumps rimward.",
		"You have warp fuel aboard your Pathfinder for one hop. Sit at its helm, open the galaxy map with M, pick a neighbour and jump.",
	]],
	6: ["mara", [
		"You're licensed, crewed and flying. The Guild board is open, and the signal is yours to follow.",
		"Good hunting. Keep your hull tight and your credits moving.",
	]],
}

const CHAPTER_REWARDS: Dictionary = {
	0: {"credits": 100, "text": "Guild advance: 100 cr"},
	1: {"credits": 250, "items": {"ferrite_plate": 4, "glass": 2}, "blueprint": "wpn_railgun", "text": "Salvage payout: 250 cr, 4 ferrite plates, 2 glass, Railgun blueprint"},
	2: {"credits": 150, "items": {"ferrite_plate": 3}, "text": "Refit stipend: 150 cr + 3 ferrite plates"},
	3: {"credits": 300, "blueprint": "drone_bay", "text": "First-blood bonus: 300 cr + Drone Bay blueprint"},
	4: {"credits": 350, "blueprint": "shield_l", "text": "Salvage broker fee: 350 cr + Large Shield blueprint"},
	5: {"credits": 500, "text": "Signal grant: 500 cr"},
}

const STEP_CLEAR_FLAGS: Array[String] = [
	"docked_station", "left_cockpit", "visited_rooms", "sat_helm", "services_opened",
	"scanned", "docked_derelict", "looted", "returned_station", "landed", "surface",
	"mined", "crafted", "builder_opened", "refit_applied", "tactical_opened",
	"target_destroyed", "pirate_destroyed", "crew_hired", "waypoint_set",
	"board_looted", "ship_claimed", "warped", "signal_scanned", "took_off",
]

var comms: CommsDirector = null
var waypoints: WaypointSystem = null

var _started: bool = false
var _skipped: bool = false
var _completed: bool = false
var _needs_intro: bool = true
var _step: int = 0
var _flags: Dictionary = {}
var _rewarded: Dictionary = {}
var _visited_rooms: Dictionary = {}
var _was_on_foot: bool = false
var _warped_total: int = 0
var _mined_base: int = -1
var _announced_chapter: int = -1
var _waypoint_key: String = ""
var _waypoint_t: float = 0.0
var _mine_wp_computed: bool = false
var _mine_wp_spec: Dictionary = {}
var _bound: bool = false

func _ready() -> void:
	Save.register(self, SAVE_KEY)
	_bind()
	# Headless boots (tests, tools, soaks) default to free flight so legacy suites that drive
	# main directly keep every control available. A real windowed launch starts at the intro;
	# new_game()/reset() always brings the intro back explicitly.
	if DisplayServer.get_name() == "headless" and not _started and not _skipped:
		_skipped = true
		_completed = true
		_needs_intro = false

func _exit_tree() -> void:
	_unbind()

func _bind() -> void:
	if _bound:
		return
	_bound = true
	Ev.on("docked", _on_docked)
	Ev.on("loot", _on_loot)
	Ev.on("scan_completed", _on_scan_completed)
	Ev.on("crafted", _on_crafted)
	Ev.on("warp", _on_warp)
	Ev.on("player_landed", _on_landed)
	Ev.on("player_took_off", _on_took_off)
	Ev.on("vessel_destroyed", _on_vessel_destroyed)
	Ev.on("vessel_claimed", _on_claimed)
	Ev.on("derelict_claimed", _on_claimed)
	Ev.on("screen_opened", _on_screen_opened)
	Ev.on("screen_closed", _on_screen_closed)
	Ev.on("waypoint_set", _on_waypoint_set)
	Ev.on("crew_hired", _on_crew_hired)
	Ev.on("crew_roster_changed", _on_crew_hired)

func _unbind() -> void:
	if not _bound:
		return
	_bound = false
	Ev.off("docked", _on_docked)
	Ev.off("loot", _on_loot)
	Ev.off("scan_completed", _on_scan_completed)
	Ev.off("crafted", _on_crafted)
	Ev.off("warp", _on_warp)
	Ev.off("player_landed", _on_landed)
	Ev.off("player_took_off", _on_took_off)
	Ev.off("vessel_destroyed", _on_vessel_destroyed)
	Ev.off("vessel_claimed", _on_claimed)
	Ev.off("derelict_claimed", _on_claimed)
	Ev.off("screen_opened", _on_screen_opened)
	Ev.off("screen_closed", _on_screen_closed)
	Ev.off("waypoint_set", _on_waypoint_set)
	Ev.off("crew_hired", _on_crew_hired)
	Ev.off("crew_roster_changed", _on_crew_hired)

# --- public API -----------------------------------------------------------------------------

func reset() -> void:
	_started = false
	_skipped = false
	_completed = false
	_needs_intro = true
	_step = 0
	_flags.clear()
	_rewarded.clear()
	_visited_rooms.clear()
	_was_on_foot = false
	_warped_total = 0
	_mined_base = -1
	_announced_chapter = -1
	_waypoint_key = ""
	if waypoints != null and is_instance_valid(waypoints):
		waypoints.clear_objective()
	Ev.emit("tutorial_changed", {"step": _step, "id": str(STEPS[0]["id"])})

func needs_intro() -> bool:
	return _needs_intro and not _started and not _skipped

func is_started() -> bool:
	return _started

func is_skipped() -> bool:
	return _skipped

func is_completed() -> bool:
	return _completed

func start_tutorial(skip: bool = false) -> void:
	if skip:
		skip_tutorial()
		return
	_started = true
	_skipped = false
	_completed = false
	_needs_intro = false
	_enter_step(_step, true)
	_announce_chapter(chapter())
	Ev.emit("tutorial_changed", {"step": _step, "id": _current_id()})

func skip_tutorial() -> void:
	_skipped = true
	_started = false
	_completed = true
	_needs_intro = false
	if waypoints != null and is_instance_valid(waypoints):
		waypoints.clear_objective()
	_waypoint_key = ""
	Ev.toast("Onboarding skipped — free flight: all systems unlocked. Press H for controls.", "info")
	Ev.emit("tutorial_changed", {"step": -1, "id": "skipped"})
	Ev.emit("tutorial_skipped", {})

func current_step() -> Dictionary:
	var i := clampi(_step, 0, STEPS.size() - 1)
	var out: Dictionary = (STEPS[i] as Dictionary).duplicate()
	out["index"] = i
	out["count"] = STEPS.size()
	out["chapter_title"] = CHAPTER_TITLES[clampi(int(out.get("ch", 0)), 0, CHAPTER_TITLES.size() - 1)]
	out["active"] = _started and not _skipped and not _completed
	return out

func _current_id() -> String:
	return str(STEPS[clampi(_step, 0, STEPS.size() - 1)]["id"])

func chapter() -> int:
	if _skipped or _completed and _step >= STEPS.size():
		return 6
	if _completed and _step >= STEPS.size() - 1 and _current_id() == "free_play":
		return 6
	if _skipped:
		return 6
	return clampi(int(STEPS[clampi(_step, 0, STEPS.size() - 1)]["ch"]), 0, 6)

func objective_title() -> String:
	if not _started or _skipped:
		return ""
	return str(STEPS[clampi(_step, 0, STEPS.size() - 1)]["title"])

func objective_text() -> String:
	if not _started or _skipped:
		return ""
	return str(STEPS[clampi(_step, 0, STEPS.size() - 1)]["text"])

func objective_hint() -> String:
	if not _started or _skipped:
		return ""
	if _current_id() == "mine_ore" and _raw_ore_count() > 0 and not _has_refine_ready():
		return "That ore needs another ingredient — find Ferrite, Copper, Carbon or Silicate"
	if _current_id() == "warp":
		var pl: Variant = Game.player
		if pl != null and is_instance_valid(pl) and int(pl.get("state")) == Player.State.PILOT:
			var pv: Variant = pl.get("vessel")
			if pv is Vessel and is_instance_valid(pv) and not _vessel_has_warp_drive(pv as Vessel):
				return "This ship has no warp drive — press F to step out and return to your Pathfinder helm"
	return str(STEPS[clampi(_step, 0, STEPS.size() - 1)].get("hint", ""))

func objective_keys() -> Array:
	if not _started or _skipped:
		return []
	var kv: Variant = STEPS[clampi(_step, 0, STEPS.size() - 1)].get("keys", [])
	return kv as Array if kv is Array else []

func tutorial_active() -> bool:
	return _started and not _skipped and not _completed

## Progressive disclosure gates. Skipped/finished onboarding = everything unlocked.
func feature_unlocked(feature: String) -> bool:
	if _skipped or _completed:
		return true
	if not _started:
		# During the intro card only the absolute basics are relevant.
		return feature in ["inventory", "cargo_hud"]
	var ch := chapter()
	match feature:
		"inventory", "cargo_hud":
			return true
		"scan", "inventory_craft":
			return ch >= 1
		"builder":
			return ch >= 2
		"combat_hud", "radar", "targeting", "tactical", "crew":
			return ch >= 3
		"board", "fleet", "bases":
			return ch >= 4
		"galaxy_map", "logbook", "signal_trail", "economy_hud", "missions", "market":
			return ch >= 5
		"ambient_threats":
			return ch >= 3
		"ambient_fleets":
			return ch >= 4
		"ambient_traders":
			return ch >= 2
		_:
			return true

# --- completion / advancement -----------------------------------------------------------------

func _physics_process(delta: float) -> void:
	if not _started or _skipped or _completed:
		return
	_waypoint_t -= delta
	if _waypoint_t <= 0.0:
		_waypoint_t = 0.2
		_refresh_waypoint()
	_poll_step()
	if not _started or _skipped or _completed:
		return
	# _poll_step may have advanced: refresh immediately.
	_refresh_waypoint()

func _poll_step() -> void:
	var id := _current_id()
	var pl: Variant = Game.player
	if pl == null or not is_instance_valid(pl):
		return
	var state_v: Variant = pl.get("state")
	var state: int = int(state_v) if state_v is int else -1
	var on_foot: bool = state == Player.State.ON_FOOT
	var ch_v: Variant = pl.get("character")
	var ch: Character = ch_v as Character if (ch_v is Character and is_instance_valid(ch_v)) else null
	match id:
		"leave_cockpit":
			if on_foot and ch != null and ch.alive:
				_was_on_foot = true
				_mark("left_cockpit")
		"explore_ship":
			if on_foot and ch != null and ch.alive and ch.vessel != null and is_instance_valid(ch.vessel):
				var inter: ShipInterior = ch.vessel.get_interior()
				if inter != null:
					var helm_room := _helm_room(inter)
					var rid: int = inter.room_at(ch.interior_pos)
					if rid >= 0 and rid != helm_room:
						_visited_rooms[rid] = true
						if _visited_rooms.size() >= 2:
							_mark("visited_rooms")
		"sit_helm":
			if state == Player.State.PILOT and _was_on_foot and not on_foot:
				_mark("sat_helm")
		"land_planet":
			if state == Player.State.LANDED:
				_mark("landed")
		"leave_ship_surface":
			if on_foot and ch != null and ch.vessel == null:
				_mark("surface")
		"mine_ore":
			if _mined_base < 0:
				_mined_base = _raw_ore_count()
			elif _raw_ore_count() > _mined_base and _has_refine_ready():
				# Only advance when the mined ore can actually run a refine recipe, so the
				# next "Craft" step is never a dead end (e.g. Gas Ice needs Sulfur as well).
				_mark("mined")
		"hire_crew":
			if _crew_hired_count() > 0:
				_mark("crew_hired")
		"destroy_target":
			# Fallback if the vessel_destroyed event arrived before the step began.
			if _flag("target_destroyed"):
				_mark("target_destroyed")
		"return_to_ship":
			# Completes once the ship has lifted off (landed refs cleared) into PILOT.
			if state == Player.State.PILOT and pl.call("landed_planet") == null:
				_mark("took_off")
		"open_builder":
			if state == Player.State.BUILDER:
				_mark("builder_opened")
		"open_tactical":
			if state == Player.State.MENU and Game.player_mode == C.PM_TACTICAL:
				_mark("tactical_opened")
	_check_complete(id)

func _check_complete(id: String) -> void:
	var ok := false
	match id:
		"dock": ok = _flag("docked_station")
		"leave_cockpit": ok = _flag("left_cockpit")
		"explore_ship": ok = _flag("visited_rooms")
		"sit_helm": ok = _flag("sat_helm")
		"station_services": ok = _flag("services_opened")
		"scan_derelict": ok = _flag("scanned")
		"dock_derelict": ok = _flag("docked_derelict")
		"board_loot": ok = _flag("looted")
		"return_station": ok = _flag("returned_station")
		"land_planet": ok = _flag("landed")
		"leave_ship_surface": ok = _flag("surface")
		"mine_ore": ok = _flag("mined")
		"craft": ok = _flag("crafted")
		"return_to_ship": ok = _flag("took_off")
		"open_builder": ok = _flag("builder_opened")
		"apply_refit": ok = _flag("refit_applied")
		"open_tactical": ok = _flag("tactical_opened")
		"destroy_target": ok = _flag("target_destroyed")
		"defeat_pirate": ok = _flag("pirate_destroyed")
		"hire_crew": ok = _flag("crew_hired")
		"set_waypoint": ok = _flag("waypoint_set")
		"board_pirate": ok = _flag("board_looted")
		"claim_ship": ok = _flag("ship_claimed")
		"warp": ok = _flag("warped")
		"scan_signal": ok = _flag("signal_scanned")
		"free_play": ok = false
	if ok:
		_advance()

func _advance() -> void:
	var old_ch := chapter()
	if _step >= STEPS.size() - 1:
		_completed = true
		_started = false
		if waypoints != null and is_instance_valid(waypoints):
			waypoints.clear_objective()
		_waypoint_key = ""
		Ev.emit("tutorial_changed", {"step": _step, "id": _current_id()})
		Ev.emit("tutorial_completed", {})
		return
	_step += 1
	_enter_step(_step, false)
	var new_ch := chapter()
	if new_ch != old_ch:
		_grant_reward(old_ch)
		_announce_chapter(new_ch)
	if _current_id() == "free_play":
		_completed = true
		_started = false
		if waypoints != null and is_instance_valid(waypoints):
			waypoints.clear_objective()
		_waypoint_key = ""
		if not _rewarded.has(6):
			_rewarded[6] = true
		Ev.emit("tutorial_changed", {"step": _step, "id": "free_play"})
		Ev.emit("tutorial_completed", {})
		return
	Ev.emit("tutorial_changed", {"step": _step, "id": _current_id()})
	Sfx.play("hack_ok", 0.35)

func _enter_step(idx: int, fresh: bool) -> void:
	_step = clampi(idx, 0, STEPS.size() - 1)
	_mined_base = -1
	_mine_wp_computed = false
	_mine_wp_spec = {}
	for f: String in STEP_CLEAR_FLAGS:
		_flags.erase(f)
	if _current_id() == "mine_ore":
		_mined_base = -1
	if _current_id() == "explore_ship":
		_visited_rooms.clear()
	if _current_id() == "warp":
		_prepare_warp_lesson()
	_refresh_waypoint()

func _mark(flag: String) -> void:
	if _flags.get(flag, false):
		return
	_flags[flag] = true

func _flag(flag: String) -> bool:
	return bool(_flags.get(flag, false))

# --- events -----------------------------------------------------------------------------------

func _on_docked(d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	var target: Variant = d.get("target", null)
	if not (target is Vessel) or not is_instance_valid(target):
		return
	var tv: Vessel = target as Vessel
	if Inventory.is_station(tv):
		_mark("docked_station")
		if _current_id() == "return_station":
			_mark("returned_station")
	else:
		if tv.is_derelict or tv.team != C.TEAM_PLAYER:
			_mark("docked_derelict")

func _on_loot(d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	var v_v: Variant = d.get("vessel", null)
	var pl: Variant = Game.player
	var pv_v: Variant = pl.get("vessel") if pl != null and is_instance_valid(pl) else null
	# Looting a crate aboard a ship other than your own counts for derelict/boarding steps.
	if v_v is Vessel and pv_v is Vessel and v_v != pv_v:
		_mark("looted")
		_mark("board_looted")
	# Looting a crate on foot inside any non-player ship (character vessel differs from player vessel).
	if pl != null and is_instance_valid(pl):
		var cv: Variant = pl.get("character")
		if cv is Character and is_instance_valid(cv) and (cv as Character).vessel != null:
			var aboard: Vessel = (cv as Character).vessel
			if pv_v == null or aboard != pv_v:
				_mark("looted")
				_mark("board_looted")

func _on_scan_completed(_d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_mark("scanned")
	if _warped_total > 0:
		_mark("signal_scanned")

func _on_crafted(d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_mark("crafted")

func _on_warp(_d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_warped_total += 1
	_mark("warped")

func _on_landed(_d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_mark("landed")

func _on_took_off(_d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_mark("took_off")

func _on_vessel_destroyed(d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	var vv: Variant = d.get("vessel", null)
	if not (vv is Vessel) or not is_instance_valid(vv):
		return
	var v: Vessel = vv as Vessel
	if bool(v.get_meta("tutorial_training", false)):
		_mark("target_destroyed")
	elif bool(v.get_meta("tutorial_pirate", false)) or C.hostile(v.team, C.TEAM_PLAYER):
		_mark("pirate_destroyed")

func _on_claimed(_d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_mark("ship_claimed")

func _on_screen_opened(d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	match str(d.get("name", "")):
		"services": _mark("services_opened")
		"builder": _mark("builder_opened")
		"tactical": _mark("tactical_opened")

func _on_screen_closed(d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	if str(d.get("name", "")) == "builder":
		var data_v: Variant = d.get("data", {})
		if data_v is Dictionary and bool((data_v as Dictionary).get("saved", false)):
			_mark("refit_applied")
			# The tree is paused while the builder is open, so the "open_builder" step has not
			# advanced yet when the same builder session closes with Apply. Finish that step
			# first (which clears flags) and then keep refit_applied so one visit + Apply is
			# enough to complete both lessons.
			if _current_id() == "open_builder":
				_mark("builder_opened")
				_advance()
				_mark("refit_applied")

func _on_waypoint_set(_d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_mark("waypoint_set")

func _on_crew_hired(_d: Dictionary) -> void:
	if not _started or _skipped or _completed:
		return
	_mark("crew_hired")

# --- waypoints --------------------------------------------------------------------------------

func _refresh_waypoint() -> void:
	if waypoints == null or not is_instance_valid(waypoints):
		return
	if not _started or _skipped or _completed:
		var key0 := ""
		if _waypoint_key != key0:
			_waypoint_key = key0
			waypoints.clear_objective()
		return
	var spec := _waypoint_for_step()
	var key := JSON.stringify(spec) if not spec.is_empty() else ""
	if key == _waypoint_key:
		return
	_waypoint_key = key
	if spec.is_empty():
		waypoints.clear_objective()
	else:
		waypoints.set_objective(spec)

func _waypoint_for_step() -> Dictionary:
	var id := _current_id()
	var pl: Variant = Game.player
	match id:
		"dock", "station_services", "hire_crew":
			return {"target": "station", "label": "Meridian Station", "icon": "station"}
		"return_station":
			var helm_wp := _own_ship_helm_waypoint("Own helm")
			if not helm_wp.is_empty():
				return helm_wp
			return {"target": "station", "label": "Meridian Station", "icon": "station"}
		"mine_ore":
			return _mine_waypoint()
		"land_planet":
			return {"target": "home_planet", "label": "Homeworld", "icon": "planet"}
		"return_to_ship":
			return {"target": "player_ship", "label": "Your ship", "icon": "ship"}
		"scan_derelict", "dock_derelict":
			return {"target": "derelict", "key": "tutorial_derelict", "label": "Derelict", "icon": "wreck"}
		"board_loot":
			return _roam_waypoint("tutorial_derelict", "Board the derelict", "wreck")
		"destroy_target":
			return {"target": "vessel", "vessel": _meta_vessel("tutorial_training"), "label": "Training drone", "icon": "target"}
		"defeat_pirate":
			return {"target": "vessel", "vessel": _meta_vessel("tutorial_pirate"), "label": "Pirate scout", "icon": "target"}
		"board_pirate":
			return _roam_waypoint("tutorial_boarding", "Raider hulk", "wreck")
		"claim_ship":
			return _helm_waypoint_on("tutorial_boarding", "Raider hulk")
		"explore_ship", "sit_helm":
			if pl != null and is_instance_valid(pl):
				var cv: Variant = pl.get("character")
				var pv: Variant = pl.get("vessel")
				var host: Vessel = null
				if cv is Character and is_instance_valid(cv) and (cv as Character).vessel != null:
					host = (cv as Character).vessel
				elif pv is Vessel and is_instance_valid(pv):
					host = pv as Vessel
				if host != null and is_instance_valid(host):
					var inter: ShipInterior = host.get_interior()
					if inter != null:
						if id == "sit_helm":
							var hp := OnFootPlayer.find_helm_prop(inter)
							if not hp.is_empty():
								var stand: Vector2 = OnFootPlayer.helm_stand_spot(inter)
								return {"vessel": host, "interior_local": stand, "label": "Helm", "icon": "helm"}
						else:
							var room: Variant = _unvisited_room_center(inter)
							if room is Vector2:
								return {"vessel": host, "interior_local": room, "label": "Next room", "icon": "room"}
		"warp":
			return _warp_waypoint()
		"scan_signal":
			return _signal_waypoint()
	return {}

func _roam_waypoint(meta_key: String, label: String, icon: String) -> Dictionary:
	var pl: Variant = Game.player
	if pl != null and is_instance_valid(pl):
		var cv: Variant = pl.get("character")
		if cv is Character and is_instance_valid(cv) and (cv as Character).vessel != null:
			var aboard: Vessel = (cv as Character).vessel
			var inter: ShipInterior = aboard.get_interior()
			if inter != null and bool(aboard.get_meta(meta_key, false)):
				# Point at a cargo crate aboard the target ship.
				for p_v: Variant in inter.props:
					if p_v is Dictionary and str((p_v as Dictionary).get("kind", "")) == "prop_crate":
						var tile_v: Variant = (p_v as Dictionary).get("tile", Vector2i.ZERO)
						if tile_v is Vector2i:
							var pos: Vector2 = Hacking.prop_tile_center(p_v as Dictionary)
							return {"vessel": aboard, "interior_local": pos, "label": "Cargo crate", "icon": "crate"}
				var helm := OnFootPlayer.find_helm_prop(inter)
				if not helm.is_empty():
					return {"vessel": aboard, "interior_local": Hacking.prop_tile_center(helm), "label": "Helm", "icon": "helm"}
			elif GameObject_is_target(aboard, meta_key):
				return {"target": "derelict", "key": meta_key, "label": label, "icon": icon}
	return _roam_target_waypoint(meta_key, label, icon)

static func GameObject_is_target(_v: Object, _k: String) -> bool:
	return false

## Points at the helm of a staged ship: interior helm if you are aboard it, else the ship itself.
func _helm_waypoint_on(meta_key: String, label: String) -> Dictionary:
	var pl: Variant = Game.player
	if pl != null and is_instance_valid(pl):
		var cv: Variant = pl.get("character")
		if cv is Character and is_instance_valid(cv) and (cv as Character).vessel != null:
			var aboard: Vessel = (cv as Character).vessel
			if bool(aboard.get_meta(meta_key, false)):
				var inter: ShipInterior = aboard.get_interior()
				if inter != null:
					var helm := OnFootPlayer.find_helm_prop(inter)
					if not helm.is_empty():
						return {"vessel": aboard, "interior_local": Hacking.prop_tile_center(helm), "label": "Helm", "icon": "helm"}
	return _roam_target_waypoint(meta_key, label, "wreck")

func _roam_target_waypoint(meta_key: String, label: String, icon: String) -> Dictionary:
	var v := _meta_vessel(meta_key)
	if v != null:
		return {"target": "vessel", "vessel": v, "label": label, "icon": icon}
	return {}

func _meta_vessel(meta_key: String) -> Vessel:
	var tree := get_tree()
	if tree == null:
		return null
	for n_v: Node in tree.get_nodes_in_group("vessels"):
		if n_v is Vessel and is_instance_valid(n_v) and not n_v.is_queued_for_deletion():
			var v: Vessel = n_v as Vessel
			if bool(v.get_meta(meta_key, false)):
				return v
	return null

func _helm_room(inter: ShipInterior) -> int:
	var hp := OnFootPlayer.find_helm_prop(inter)
	if hp.is_empty():
		return -1
	return int(hp.get("room", -1))

func _unvisited_room_center(inter: ShipInterior) -> Variant:
	var helm_room := _helm_room(inter)
	for rid_v: Variant in inter.rooms:
		var rid: int = int(rid_v)
		if rid == helm_room or _visited_rooms.has(rid):
			continue
		var room: Dictionary = inter.rooms[rid_v]
		var c_v: Variant = room.get("center", null)
		if c_v is Vector2:
			return c_v
	return null

# --- crew / economy helpers (duck typed so modules can land independently) ---------------------

func _crew_hired_count() -> int:
	if not Game.has_meta("crew_roster"):
		return 0
	var r_v: Variant = Game.get_meta("crew_roster")
	if r_v == null or not is_instance_valid(r_v):
		return 0
	if r_v.has_method("assigned"):
		var arr_v: Variant = (r_v as Object).call("assigned")
		if arr_v is Array:
			return (arr_v as Array).size()
	if r_v.has_method("has_any") and bool((r_v as Object).call("has_any")):
		return 1
	return 0

func _raw_ore_count() -> int:
	var inv := Inventory.current()
	if inv == null:
		return 0
	var total := 0
	for rid: String in RAW_ORES:
		total += inv.count(rid)
	return total

## True when the inventory can run at least one refine-category recipe right now. Used by the
## mining lesson so it only advances once the very next Craft step has a real recipe to press.
func _has_refine_ready() -> bool:
	var inv := Inventory.current()
	if inv == null:
		return false
	for rec_v: Variant in Crafting.recipes_by_cat(inv, "refine"):
		if rec_v is Dictionary:
			var rec: Dictionary = rec_v
			if bool(rec.get("craftable", false)) and int(rec.get("max_times", 0)) > 0:
				return true
	return false

## Makes sure the loaner can actually make the tutorial's one signal jump: repairs a damaged
## Warp Drive part and tops up one warp fuel aboard the warp-capable ship if it was lost/stored.
func _prepare_warp_lesson() -> void:
	var ws := _warp_ship()
	if ws == null or not is_instance_valid(ws) or ws.design == null:
		return
	var had_drive := false
	for uid_v: Variant in ws.design.parts.keys():
		var uid := int(uid_v)
		var p: Dictionary = ws.design.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if int(def.get("warp_range", 0)) > 0:
			had_drive = true
			if float(ws.hp.get(uid, 0.0)) <= 0.0:
				ws.hp[uid] = ws.part_hp_max(uid)
	if not had_drive:
		return
	var fuel_have := int(ws.cargo.get("warp_fuel", 0))
	if fuel_have < 1:
		# Make one cargo slot if salvage filled the hold, banking a unit of other cargo.
		if ws.cargo_cap() - ws.cargo_used() < 1:
			var inv_bank := Inventory.current()
			for ck_v: Variant in ws.cargo.keys():
				var ck := str(ck_v)
				if ck == "warp_fuel" or int(ws.cargo.get(ck, 0)) <= 0:
					continue
				ws.take_cargo(ck, 1)
				if inv_bank != null and not DB.res(ck).is_empty():
					inv_bank.add(ck, 1)
				break
		var fuel_added := ws.add_cargo("warp_fuel", 1)
		if fuel_added > 0:
			var inv := Inventory.current()
			if inv != null and inv.count("warp_fuel") > 0:
				inv.remove("warp_fuel", fuel_added)
	ws.energy = maxf(ws.energy, float(ws.stats.get("battery", 0.0)))

func _vessel_has_warp_drive(v: Vessel) -> bool:
	if v == null or not is_instance_valid(v) or v.design == null:
		return false
	for uid_v: Variant in v.design.parts:
		var uid := int(uid_v)
		if float(v.hp.get(uid, 0.0)) <= 0.0:
			continue
		var p: Dictionary = v.design.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if int(def.get("warp_range", 0)) > 0:
			return true
	return false

## The player's warp-capable ship: their current vessel if it has an alive warp drive, else the
## nearest owned ship that does (e.g. the Pathfinder after claiming the raider hulk).
func _warp_ship() -> Vessel:
	var pl: Variant = Game.player
	if pl == null or not is_instance_valid(pl):
		return null
	var pv: Variant = pl.get("vessel")
	if pv is Vessel and is_instance_valid(pv) and not (pv as Vessel).is_queued_for_deletion():
		var pvv := pv as Vessel
		if pvv.team == C.TEAM_PLAYER and _vessel_has_warp_drive(pvv):
			return pvv
	var tree := get_tree()
	if tree == null:
		return null
	var fallback: Vessel = null
	for n_v: Node in tree.get_nodes_in_group("vessels"):
		if not (n_v is Vessel):
			continue
		var v := n_v as Vessel
		if not is_instance_valid(v) or v.is_queued_for_deletion() or v.team != C.TEAM_PLAYER:
			continue
		if _vessel_has_warp_drive(v):
			return v
		if fallback == null or (v.design != null and str(v.design.name).findn("Pathfinder") >= 0):
			fallback = v
	return fallback

func _own_ship_helm_waypoint(label: String) -> Dictionary:
	var pl: Variant = Game.player
	if pl == null or not is_instance_valid(pl) or int(pl.get("state")) != Player.State.ON_FOOT:
		return {}
	var cv: Variant = pl.get("character")
	var pv: Variant = pl.get("vessel")
	if not (cv is Character) or not is_instance_valid(cv):
		return {}
	var aboard: Vessel = (cv as Character).vessel
	if aboard == null or not is_instance_valid(aboard) or not (pv is Vessel) or not is_instance_valid(pv):
		return {}
	var own := pv as Vessel
	if aboard == own:
		return {}
	var inter: ShipInterior = own.get_interior()
	if inter == null or OnFootPlayer.find_helm_prop(inter).is_empty():
		return {}
	return {"vessel": own, "interior_local": OnFootPlayer.helm_stand_spot(inter), "label": label, "icon": "helm"}

func _warp_waypoint() -> Dictionary:
	var pl: Variant = Game.player
	if pl == null or not is_instance_valid(pl):
		return {}
	var ws := _warp_ship()
	if ws == null:
		return {}
	var state := int(pl.get("state"))
	var pv: Variant = pl.get("vessel")
	if state == Player.State.PILOT and pv == ws:
		return {}
	var cv: Variant = pl.get("character")
	if cv is Character and is_instance_valid(cv) and (cv as Character).vessel != null and (cv as Character).vessel != ws:
		var inter: ShipInterior = ws.get_interior()
		if inter != null and not OnFootPlayer.find_helm_prop(inter).is_empty():
			return {"vessel": ws, "interior_local": OnFootPlayer.helm_stand_spot(inter), "label": "Pathfinder helm", "icon": "helm"}
	return {"target": "vessel", "vessel": ws, "label": "Pathfinder", "icon": "ship"}

## Nearest vein whose drop can immediately feed a refine recipe (Ferrite / Silica / Copper /
## Carbon). Computed once per lesson so the 0.2 s waypoint refresh stays cheap.
func _mine_waypoint() -> Dictionary:
	if _mine_wp_computed:
		return _mine_wp_spec
	_mine_wp_computed = true
	_mine_wp_spec = {}
	var pl: Variant = Game.player
	if pl == null or not is_instance_valid(pl) or int(pl.get("state")) != Player.State.ON_FOOT:
		return {}
	var cv: Variant = pl.get("character")
	if not (cv is Character) or not is_instance_valid(cv) or (cv as Character).vessel != null:
		return {}
	if not Game.has_meta("planet"):
		return {}
	var pv: Variant = Game.get_meta("planet")
	if not (pv is Planet):
		return {}
	var planet := pv as Planet
	if planet.gen == null:
		return {}
	var ch := cv as Character
	var tc := planet.world_to_tile(ch.world_pos())
	var wanted: Array[String] = ["ferrite_ore", "silicate", "copper_ore", "carbon"]
	for ring in range(1, 33):
		for dy in range(-ring, ring + 1):
			for dx in range(-ring, ring + 1):
				if maxi(absi(dx), absi(dy)) != ring:
					continue
				var tx := tc.x + dx
				var ty := tc.y + dy
				var tw := planet.tile_to_world(tx, ty)
				var tid := planet.tile_at(tw)
				if tid <= 0:
					continue
				var flags := TileWorld.flags_of(tid)
				if (flags & C.T_LIQUID) != 0 or (flags & C.T_SOLID) == 0:
					continue
				var def := DB.tile(tid)
				if int(def.get("hard", 0)) <= 0:
					continue
				var drops_v: Variant = def.get("drop", {})
				if not (drops_v is Dictionary):
					continue
				var drops: Dictionary = drops_v
				for rid: String in wanted:
					if drops.has(rid):
						_mine_wp_spec = {"world_pos": tw, "label": "Ore vein", "icon": "ore"}
						return _mine_wp_spec
	return _mine_wp_spec

func _signal_waypoint() -> Dictionary:
	var staged := _meta_vessel("tutorial_signal")
	if staged != null and is_instance_valid(staged):
		return {"target": "vessel", "vessel": staged, "label": "Signal echo", "icon": "scan"}
	var sys: StarSystem = null
	if Game.system is StarSystem and is_instance_valid(Game.system):
		sys = Game.system as StarSystem
	if sys == null:
		return {"target": "planet", "label": "Scan a world", "icon": "scan"}
	var from := Vector2.ZERO
	var pl: Variant = Game.player
	if pl != null and is_instance_valid(pl):
		var pv: Variant = pl.get("vessel")
		if pv is Vessel and is_instance_valid(pv):
			from = Targeting.center(pv as Vessel)
	var best_pos := Vector2.INF
	var best_d := INF
	var best_label := "World"
	for be_v: Variant in sys.body_entries:
		if not (be_v is Dictionary):
			continue
		var be: Dictionary = be_v
		var kind := str(be.get("kind", ""))
		if kind != "planet" and kind != "moon":
			continue
		var nv: Variant = be.get("node", null)
		if not (nv is Node2D) or not is_instance_valid(nv):
			continue
		var c := (nv as Node2D).global_position
		var d := from.distance_to(c)
		if d < best_d:
			best_d = d
			best_pos = c
			best_label = str(be.get("name", "World"))
	for w_v: Variant in sys.wrecks:
		if w_v is Vessel and is_instance_valid(w_v):
			var w := w_v as Vessel
			var wc := Targeting.center(w)
			var wd := from.distance_to(wc)
			if wd < best_d:
				best_d = wd
				best_pos = wc
				best_label = str(w.design.name) if w.design != null and w.design.name != "" else "Derelict"
	for a_v: Variant in sys.anomaly_nodes:
		if a_v is Node2D and is_instance_valid(a_v):
			var ac := (a_v as Node2D).global_position
			var ad := from.distance_to(ac)
			if ad < best_d:
				best_d = ad
				best_pos = ac
				best_label = "Signal anomaly"
	if best_pos.is_finite():
		return {"world_pos": best_pos, "label": best_label, "icon": "scan"}
	return {"target": "planet", "label": "Scan a world", "icon": "scan"}

func _announce_chapter(ch: int) -> void:
	if _announced_chapter == ch:
		return
	_announced_chapter = ch
	if comms == null or not is_instance_valid(comms):
		return
	if not CHAPTER_CALLS.has(ch):
		return
	var entry: Array = CHAPTER_CALLS[ch]
	comms.start_call(str(entry[0]), entry[1] as Array, Callable(), "chapter_%d" % ch)

func _grant_reward(ch: int) -> void:
	if _rewarded.has(ch) or not CHAPTER_REWARDS.has(ch):
		return
	_rewarded[ch] = true
	var rw: Dictionary = CHAPTER_REWARDS[ch]
	var inv := Inventory.current()
	if inv != null:
		var cr := int(rw.get("credits", 0))
		if cr > 0:
			inv.add_credits(cr)
		var items_v: Variant = rw.get("items", {})
		if items_v is Dictionary:
			for rid_v: Variant in (items_v as Dictionary):
				inv.add(str(rid_v), int((items_v as Dictionary)[rid_v]))
		var bp := str(rw.get("blueprint", ""))
		if bp != "" and DB.parts.has(bp):
			inv.unlocked[bp] = true
			Ev.emit("blueprint_unlocked", {"part_id": bp, "cost": 0})
	var txt := str(rw.get("text", "Reward received"))
	Ev.toast(txt, "good")
	Ev.emit("tutorial_reward", {"chapter": ch, "text": txt, "credits": int(rw.get("credits", 0))})

# --- save provider ----------------------------------------------------------------------------

func save_data() -> Dictionary:
	var vis: Array = []
	for rid_v: Variant in _visited_rooms:
		vis.append(int(rid_v))
	return {
		"started": _started,
		"skipped": _skipped,
		"completed": _completed,
		"needs_intro": _needs_intro,
		"step": _step,
		"visited_rooms": vis,
		"was_on_foot": _was_on_foot,
		"warped_total": _warped_total,
		"announced_chapter": _announced_chapter,
		"rewarded": _rewarded.keys(),
		"flags": _flags.duplicate(),
	}

func load_data(d: Dictionary) -> void:
	# Pre-onboarding saves have no tutorial payload: treat them as already onboarded so loading
	# an old campaign never drops the player into Chapter 0 while they are landed somewhere.
	if d.is_empty() or (not d.has("started") and not d.has("step")):
		_started = false
		_skipped = true
		_completed = true
		_needs_intro = false
		_flags.clear()
		_rewarded.clear()
		_waypoint_key = ""
		if waypoints != null and is_instance_valid(waypoints):
			waypoints.clear_objective()
		Ev.emit("tutorial_changed", {"step": -1, "id": "skipped", "loaded": true})
		return
	_started = bool(d.get("started", false))
	_skipped = bool(d.get("skipped", false))
	_completed = bool(d.get("completed", false))
	_needs_intro = bool(d.get("needs_intro", not _started and not _skipped and not _completed))
	_step = clampi(int(d.get("step", 0)), 0, STEPS.size() - 1)
	_visited_rooms.clear()
	var vis_v: Variant = d.get("visited_rooms", [])
	if vis_v is Array:
		for r_v: Variant in (vis_v as Array):
			_visited_rooms[int(r_v)] = true
	_was_on_foot = bool(d.get("was_on_foot", false))
	_warped_total = int(d.get("warped_total", 0))
	_announced_chapter = int(d.get("announced_chapter", -1))
	_rewarded.clear()
	var rw_v: Variant = d.get("rewarded", [])
	if rw_v is Array:
		for rv: Variant in (rw_v as Array):
			_rewarded[int(rv)] = true
	_flags.clear()
	var fl_v: Variant = d.get("flags", {})
	if fl_v is Dictionary:
		for k_v: Variant in (fl_v as Dictionary):
			if bool((fl_v as Dictionary)[k_v]):
				_flags[str(k_v)] = true
	_mined_base = -1
	_waypoint_key = ""
	# Old/partial saves: if the stored step is unknown, fall back safely.
	_refresh_waypoint()
	Ev.emit("tutorial_changed", {"step": _step, "id": _current_id(), "loaded": true})
