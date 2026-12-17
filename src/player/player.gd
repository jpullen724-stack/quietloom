class_name Player
extends Node
## Player state machine. PILOT reads the flight actions each physics tick and writes the piloted
## vessel's `control` (it never moves the vessel directly). ON_FOOT drives the player's Character
## through OnFootPlayer (guns, gadgets, hacking, pause-and-aim) and guided docking lives in
## Boarding. Screens drive the MENU and BUILDER states through the ScreenManager: B opens the
## builder on the current ship, Esc opens the pause menu. When the player dies the DEAD state
## shows the DeathScreen until the player respawns in a fresh starter ship.
##
## Prompt priority in PILOT: dock candidate -> "F: Dock"; else docked -> tap F acts (Station
## services / board wreck / leave cockpit) while U ("U: Undock", tap or hold) releases the clamps;
## else -> "F: Leave cockpit". On foot at your own helm: "F: Sit at helm". Sitting sets
## vessel.pilot = character; standing clears it.

enum State { PILOT, MENU, BUILDER, ON_FOOT, DEAD, LANDED, WARPING }

const EV_SCREEN_OPENED := "screen_opened"
const EV_SCREEN_CLOSED := "screen_closed"
const UNDOCK_HOLD_TIME := 0.45
const ON_FOOT_CAMERA_RADIUS := 24.0

# --- galaxy / planets / warp tuning -----------------------------------------------------------
const ATMO_ZOOM := 1.15            # target zoom inside a planet's disc (small ships a bit closer)
const ATMO_ZOOM_SMALL_BONUS := 0.12
const LAND_MAX_ALT := 0.35         # must be at least this low in the atmosphere ring to land
const LAND_MAX_SPEED := 140.0      # px/s
const LAND_MIN_CLEARANCE := 24.0
const TAKEOFF_SPEED := 40.0        # px/s away from the surface
const WARP_DURATION := 2.2         # seconds
const WARP_MIDPOINT := 0.5
const DEEP_SPACE_FALLBACK_ZOOM := 0.75
const NO_DRIVE_REASON := "No warp drive installed — fit a Warp Drive to jump between systems."

var vessel: Vessel = null
var state: int = State.PILOT
var character: Character = null
var seated: bool = false

## Current star system id (galaxy mode). Kept across warps and saved by the main save provider.
var system_id: int = 0

# --- landing / atmosphere state ---------------------------------------------------------------
var _atmo_planet: Node2D = null
var _atmo_name: String = ""
var _atmo_alt: float = 1.0
var _atmo_zoom: float = 0.0
var _landed_vessel: Vessel = null
var _landed_planet: Node2D = null
var _landed_pos: Vector2 = Vector2.ZERO
var _landed_name: String = ""
var _landed_key: String = ""
var _landed_planet_id: int = -1
var _landed_moon_id: int = -1
var _landed_planet_center: Vector2 = Vector2.ZERO
var _pad_base_id: String = ""
# Takeoff ascent sequence: lifts the ship from the surface straight into orbit so the player
# never has to guess which way "up" is on a planet surface.
var _ascending: bool = false
var _ascent_planet: Node2D = null
var _ascent_name: String = ""
var _ascent_dir: Vector2 = Vector2.UP
var _ascent_from: Vector2 = Vector2.ZERO
var _ascent_to: Vector2 = Vector2.ZERO
var _ascent_rot0: float = 0.0
var _ascent_rot1: float = 0.0
var _ascent_t: float = 0.0
var _ascent_dur: float = 1.35

# --- warp state -------------------------------------------------------------------------------
var _warp_target: int = -1
var _warp_from: int = -1
var _warp_cost: int = 0
var _warp_time: float = 0.0
var _warp_switched: bool = false
var _warp_paused_tree: bool = false
var _map_block_frame: int = -1

var onfoot: OnFootPlayer = null
var boarding: Boarding = null
var pause_aim: PauseAim = null
var gadgets: Gadgets = null
var death_screen: DeathScreen = null

var _pre_menu_state: int = State.PILOT
var _f_hold: float = 0.0
var _f_hold_active: bool = false
var _f_consumed: bool = false
var _u_hold: float = 0.0
var _death_paused_by_us: bool = false
var _last_death_cause: String = ""
var _pilot_visible: Array[Vessel] = []
var _fx_overlay: OnFootFx = null

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_ensure_helpers()
	Ev.on(EV_SCREEN_OPENED, _on_screen_opened)
	Ev.on(EV_SCREEN_CLOSED, _on_screen_closed)
	Ev.on("character_died", _on_character_died)
	Ev.on("vessel_destroyed", _on_vessel_destroyed)
	Ev.on("docked", _on_docked_safe)

func _exit_tree() -> void:
	Ev.off(EV_SCREEN_OPENED, _on_screen_opened)
	Ev.off(EV_SCREEN_CLOSED, _on_screen_closed)
	Ev.off("character_died", _on_character_died)
	Ev.off("vessel_destroyed", _on_vessel_destroyed)
	Ev.off("docked", _on_docked_safe)
	if pause_aim != null and is_instance_valid(pause_aim):
		pause_aim.cancel_all()
	if _death_paused_by_us and is_inside_tree():
		var tree := get_tree()
		if tree != null:
			tree.paused = false
	_death_paused_by_us = false
	if _warp_paused_tree and is_inside_tree():
		var tree2 := get_tree()
		if tree2 != null:
			tree2.paused = false
	_warp_paused_tree = false
	process_mode = Node.PROCESS_MODE_PAUSABLE
	_clear_landed_refs()
	if death_screen != null and is_instance_valid(death_screen):
		death_screen.queue_free()
	death_screen = null
	var old_char := character
	if vessel != null and is_instance_valid(vessel):
		if vessel.pilot == self or (old_char != null and is_instance_valid(old_char) and vessel.pilot == old_char):
			vessel.pilot = null
		_write_neutral_to(vessel)
	_free_character()

func _ensure_helpers() -> void:
	if pause_aim == null:
		pause_aim = PauseAim.new()
		pause_aim.name = "PauseAim"
		pause_aim.player = self
		add_child(pause_aim)
	if onfoot == null:
		onfoot = OnFootPlayer.new()
		onfoot.name = "OnFootPlayer"
		onfoot.player = self
		add_child(onfoot)
	if boarding == null:
		boarding = Boarding.new()
		boarding.name = "Boarding"
		boarding.player = self
		add_child(boarding)
	if gadgets == null:
		gadgets = Gadgets.new()
		gadgets.name = "Gadgets"
		gadgets.player = self
		add_child(gadgets)

# --- state ----------------------------------------------------------------------------------

func is_on_foot() -> bool:
	return state == State.ON_FOOT

func _set_state(s: int) -> void:
	if state == s:
		return
	state = s
	match s:
		State.PILOT:
			Game.set_player_mode(C.PM_PILOT)
		State.MENU:
			Game.set_player_mode(C.PM_MENU)
		State.BUILDER:
			Game.set_player_mode(C.PM_BUILDER)
		State.ON_FOOT:
			Game.set_player_mode(C.PM_ON_FOOT)
		State.DEAD:
			Game.set_player_mode(C.PM_MENU)
		State.LANDED:
			Game.set_player_mode(C.PM_PILOT)
		State.WARPING:
			Game.set_player_mode(C.PM_PILOT)

func _on_screen_opened(d: Dictionary) -> void:
	var nm := str(d.get("name", ""))
	if nm == "pause":
		if state == State.ON_FOOT:
			if pause_aim != null and is_instance_valid(pause_aim):
				pause_aim.cancel_all()
			_pre_menu_state = State.ON_FOOT
			_set_state(State.MENU)
		elif state != State.BUILDER and state != State.DEAD and state != State.WARPING:
			_pre_menu_state = state if state == State.LANDED else State.PILOT
			_set_state(State.MENU)
	elif nm == "builder":
		_set_state(State.BUILDER)
	elif nm == "galaxy_map":
		if state == State.PILOT:
			_pre_menu_state = State.PILOT
			_set_state(State.MENU)
			Game.set_player_mode(C.PM_GALAXY_MAP)
		_map_block_frame = Engine.get_physics_frames() + 2
	elif nm == "logbook":
		_map_block_frame = Engine.get_physics_frames() + 2
	elif nm == "tactical":
		_map_block_frame = Engine.get_physics_frames() + 2
		Game.set_player_mode(C.PM_TACTICAL)

func _on_screen_closed(d: Dictionary) -> void:
	var nm := str(d.get("name", ""))
	var data_v: Variant = d.get("data", {})
	var data: Dictionary = data_v if data_v is Dictionary else {}
	# Any screen close (Esc on services/inventory, Apply in the builder, Resolve on pause, ...)
	# can leave the closing key still held; ignore toggles for a couple of physics frames so the
	# same press does not immediately reopen a screen or fire the pause menu.
	_map_block_frame = maxi(_map_block_frame, Engine.get_physics_frames() + 2)
	if nm == "inventory":
		_map_block_frame = Engine.get_physics_frames() + 2
	elif nm == "pause":
		if state == State.MENU:
			var restore: int = _pre_menu_state
			if restore != State.ON_FOOT and restore != State.PILOT and restore != State.LANDED:
				restore = State.PILOT
			if restore == State.ON_FOOT and (character == null or not is_instance_valid(character) or not character.alive or (character.vessel == null and not (onfoot != null and is_instance_valid(onfoot) and onfoot.is_eva_outside()))):
				restore = State.PILOT
			if restore == State.LANDED and (not _vessel_valid() or _landed_vessel != vessel or _landed_planet == null or not is_instance_valid(_landed_planet)):
				restore = State.PILOT
			_set_state(restore)
			if restore == State.ON_FOOT:
				var cam := Game.camera as CameraRig
				if cam != null and is_instance_valid(cam) and character != null and is_instance_valid(character):
					cam.set_target(character, ON_FOOT_CAMERA_RADIUS)
			_pre_menu_state = State.PILOT
	elif nm == "builder":
		if state == State.BUILDER:
			var dv: Variant = data.get("design", null)
			if bool(data.get("saved", false)) and dv is ShipDesign:
				rebuild_vessel(dv as ShipDesign)
			_set_state(State.PILOT)
	elif nm == "galaxy_map":
		_map_block_frame = Engine.get_physics_frames() + 2
		if state == State.MENU:
			var restore := _pre_menu_state
			if restore == State.ON_FOOT and (character == null or not is_instance_valid(character) or not character.alive or (character.vessel == null and not (onfoot != null and is_instance_valid(onfoot) and onfoot.is_eva_outside()))):
				restore = State.PILOT
			if restore != State.ON_FOOT:
				restore = State.PILOT
			_pre_menu_state = State.PILOT
			_set_state(restore)
	elif nm == "logbook":
		_map_block_frame = Engine.get_physics_frames() + 2
	elif nm == "tactical":
		_map_block_frame = Engine.get_physics_frames() + 2
		if Game.player_mode == C.PM_TACTICAL:
			if state == State.ON_FOOT:
				Game.set_player_mode(C.PM_ON_FOOT)
			else:
				Game.set_player_mode(_pilot_vessel_mode())

## The planet base manager created by main.gd (null in stripped-down test scenes).
func _bases() -> BaseManager:
	if Game.main != null and is_instance_valid(Game.main):
		var bv: Variant = (Game.main as Object).get("bases")
		if bv is BaseManager and is_instance_valid(bv):
			return bv as BaseManager
	if Game.has_meta("bases"):
		var mv: Variant = Game.get_meta("bases")
		if mv is BaseManager and is_instance_valid(mv):
			return mv as BaseManager
	return null

## The discovery scanner created by main.gd (null in stripped-down test scenes).
func _scanner() -> Scanner:
	if Game.main == null or not is_instance_valid(Game.main):
		return null
	var sv: Variant = (Game.main as Object).get("scanner")
	if sv is Scanner and is_instance_valid(sv):
		return sv as Scanner
	return null

## Scan action (R): starts the scanner channel on its current target. Nothing else.
func _call_scanner_scan() -> void:
	var sc := _scanner()
	if sc != null:
		sc.request_scan()

## Inventory action (I): toggles the "inventory" screen through the ScreenManager.
func toggle_inventory() -> bool:
	if Game.ui == null or not is_instance_valid(Game.ui) or not (Game.ui is ScreenManager):
		return false
	var ui := Game.ui as ScreenManager
	if ui.is_open("inventory"):
		var top := ui.top()
		if top != null:
			ui.close(top)
		_map_block_frame = Engine.get_physics_frames() + 2
		return true
	if not ui.has_screen("inventory"):
		return false
	if state != State.PILOT and state != State.ON_FOOT and state != State.LANDED:
		return false
	_map_block_frame = Engine.get_physics_frames() + 2
	_write_neutral()
	return ui.open("inventory", {}) != null

## Opens the inventory screen (non-toggling). Returns the screen node or null.
func open_inventory() -> Node:
	if Game.ui == null or not is_instance_valid(Game.ui) or not (Game.ui is ScreenManager):
		return null
	var ui := Game.ui as ScreenManager
	if not ui.has_screen("inventory"):
		return null
	_map_block_frame = Engine.get_physics_frames() + 2
	return ui.open("inventory", {})

## Logbook action (J): opens the "logbook" screen through the ScreenManager.
func _open_logbook() -> bool:
	if Game.ui == null or not is_instance_valid(Game.ui):
		return false
	if not (Game.ui is ScreenManager):
		return false
	var ui := Game.ui as ScreenManager
	if not ui.has_screen("logbook"):
		return false
	if ui.is_open("logbook"):
		return true
	return ui.open("logbook") != null

# --- progression feature gates ---------------------------------------------------------------

## True when the tutorial/progression layer allows a feature. Without a tutorial manager
## (arena sandbox, tests/tools) everything is allowed. Skipped/finished tutorials unlock all.
func _feature_unlocked(feature: String) -> bool:
	if not Game.has_meta("tutorial"):
		return true
	var t_v: Variant = Game.get_meta("tutorial")
	if t_v == null or not is_instance_valid(t_v) or not (t_v as Object).has_method("feature_unlocked"):
		return true
	return bool((t_v as Object).call("feature_unlocked", feature))

func _tutorial_ref() -> TutorialGuide:
	if not Game.has_meta("tutorial"):
		return null
	var t_v: Variant = Game.get_meta("tutorial")
	if t_v is TutorialGuide and is_instance_valid(t_v):
		return t_v as TutorialGuide
	return null

## True while the scripted onboarding is running (not skipped / completed).
func _tutorial_active() -> bool:
	var t := _tutorial_ref()
	return t != null and t.tutorial_active()

func _tutorial_step_is(step_id: String) -> bool:
	var t := _tutorial_ref()
	return t != null and t.tutorial_active() and str(t.current_step().get("id", "")) == step_id

## Gate helper for input actions: returns true when allowed, otherwise explains why not.
func _can_use(feature: String, label: String) -> bool:
	if _feature_unlocked(feature):
		return true
	Ev.toast("%s unlocks later in the Guild onboarding." % label, "info")
	Sfx.play("hack_fail", 0.35)
	return false

# --- vessel management ----------------------------------------------------------------------

func _vessel_valid() -> bool:
	return vessel != null and is_instance_valid(vessel) and not vessel.is_queued_for_deletion()

## Switches the piloted vessel at any time (null clears it). Updates vessel.pilot and the camera.
func set_vessel(v: Vessel) -> void:
	_ensure_helpers()
	if pause_aim != null and is_instance_valid(pause_aim):
		pause_aim.cancel_all()
	var old_char: Character = character if (character != null and is_instance_valid(character)) else null
	if old_char != null and onfoot != null:
		onfoot.forget()
	# Release our interior visibility flags before the vessel goes away.
	_clear_pilot_visibility()
	var new_ok: bool = v != null and is_instance_valid(v) and not v.is_queued_for_deletion()
	if _vessel_valid():
		if vessel.pilot == self or (old_char != null and vessel.pilot == old_char):
			vessel.pilot = null
		_write_neutral_to(vessel)
	_free_character()
	character = null
	seated = false
	var landed_cleared := false
	if _landed_vessel != null and v != _landed_vessel:
		# The vessel was replaced (death, rebuild, boarding another ship): the landed state belongs
		# to the old hull and must not carry over to the new one.
		_clear_landed_refs()
		landed_cleared = true
	if new_ok:
		vessel = v
		vessel.pilot = self
	else:
		vessel = null
	if state == State.ON_FOOT or state == State.DEAD or (state == State.LANDED and landed_cleared):
		_set_state(State.PILOT)
	if (state == State.PILOT or state == State.LANDED) and (Game.player_mode == C.PM_PILOT or Game.player_mode == C.PM_DRONE):
		Game.set_player_mode(_pilot_vessel_mode())
	if _atmo_planet != null and not is_instance_valid(_atmo_planet):
		_atmo_planet = null
		_atmo_name = ""
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		if _vessel_valid():
			cam.set_target(vessel, _vessel_radius(vessel))
		elif new_ok:
			cam.set_target(v, _vessel_radius(v))
		else:
			cam.set_target(null, 0.0)

func _is_drone_vessel(v: Vessel) -> bool:
	return v != null and is_instance_valid(v) and (v.kind == "drone" or (v.design != null and v.design.kind == "drone"))

## Player mode while at the helm: PM_DRONE when piloting a drone vessel, otherwise PM_PILOT.
func _pilot_vessel_mode() -> int:
	if _vessel_valid() and _is_drone_vessel(vessel):
		return C.PM_DRONE
	return C.PM_PILOT

## Half-diagonal of a vessel's footprint in world px (camera framing radius).
func _vessel_radius(v: Vessel) -> float:
	if v.design != null:
		var bounds: Rect2i = v.design.bounds()
		if bounds.size.x > 0 and bounds.size.y > 0:
			var w := float(bounds.size.x * C.PART)
			var h := float(bounds.size.y * C.PART)
			return 0.5 * sqrt(w * w + h * h)
	return CameraRig.SMALL_RADIUS

## Aborts any in-progress takeoff ascent (teleports, system changes, respawns).
func _cancel_ascent() -> void:
	if not _ascending:
		return
	_ascending = false
	if _vessel_valid():
		vessel.freeze = false
		vessel.linear_velocity = Vector2.ZERO
		vessel.angular_velocity = 0.0

## Creates a vessel in the world at `pos` (the world position of its centre of mass) and pilots it.
func spawn_ship(design: ShipDesign, pos: Vector2, rot: float = 0.0) -> Vessel:
	if design == null:
		return null
	_ascending = false
	var parent: Node = Game.world if (Game.world != null and is_instance_valid(Game.world)) else get_parent()
	var v := Vessel.new()
	v.name = "PlayerShip"
	parent.add_child(v)
	v.setup(design, {"team": C.TEAM_PLAYER, "pos": pos, "rot": rot})
	set_vessel(v)
	return v

## Rebuilds the piloted vessel in place with an edited design: same world transform, rotation,
## velocity, angular velocity and team; hp of parts that still exist is kept (new parts are full);
## energy/fuel/shield/heat pools are carried over (clamped to the new capacities).
func rebuild_vessel(new_design: ShipDesign) -> Vessel:
	if new_design == null:
		return null
	if not _vessel_valid():
		var sp := Vector2.ZERO
		if Game.world != null and is_instance_valid(Game.world):
			var spv: Variant = Game.world.get("spawn_point")
			if spv is Vector2:
				sp = spv as Vector2
		return spawn_ship(new_design, sp, 0.0)
	var old: Vessel = vessel
	var old_xf: Transform2D = old.global_transform
	var old_vel: Vector2 = old.linear_velocity
	var old_ang: float = old.angular_velocity
	var old_hp: Dictionary = old.hp.duplicate()
	var old_energy: float = old.energy
	var old_fuel: float = old.fuel
	var old_shield: float = old.shield
	var old_heat: float = old.heat
	var old_team: int = old.team
	var old_cargo: Dictionary = old.cargo.duplicate()
	var old_name: String = str(old.name)
	var parent: Node = old.get_parent()
	if parent == null:
		parent = Game.world if (Game.world != null and is_instance_valid(Game.world)) else get_parent()
	var old_index: int = old.get_index() if old.get_parent() == parent else -1

	var hp_given: Dictionary = {}
	for uid_v: Variant in new_design.parts:
		var uid: int = int(uid_v)
		if old_hp.has(uid):
			hp_given[uid] = float(old_hp[uid])

	# Preserve the seated pilot's Character across the rebuild (the old body is a child of `old`).
	var was_seated: bool = seated
	var saved_char: Dictionary = {}
	if was_seated and character != null and is_instance_valid(character) and character.alive:
		saved_char = {
			"kind": character.kind, "hp": character.hp, "max_hp": character.max_hp,
			"weapon": character.weapon, "ammo": character.ammo.duplicate(),
		}

	var nv := Vessel.new()
	nv.name = old_name if old_name != "" else "PlayerShip"
	parent.add_child(nv)
	if old_index >= 0 and nv.get_parent() == parent:
		parent.move_child(nv, mini(old_index, parent.get_child_count() - 1))
	nv.setup(new_design, {
		"team": old_team,
		"xform": old_xf,
		"vel": old_vel,
		"ang_vel": old_ang,
		"hp": hp_given,
	})
	nv.energy = clampf(old_energy, 0.0, float(nv.stats.get("battery", 0.0)))
	nv.fuel = clampf(old_fuel, 0.0, float(nv.stats.get("fuel_cap", 0.0)))
	nv.shield = clampf(old_shield, 0.0, float(nv.stats.get("shield_cap", 0.0)))
	nv.heat = maxf(0.0, old_heat)
	# Preserve ship cargo across a refit (warp fuel, salvage, bought goods). Anything that no
	# longer fits in the new hull goes to the station bank instead of vanishing.
	for ck_v: Variant in old_cargo.keys():
		var cid := str(ck_v)
		var cqty := int(old_cargo[ck_v])
		if cqty <= 0:
			continue
		var moved := nv.add_cargo(cid, cqty)
		if moved < cqty:
			var binv := Inventory.current()
			if binv != null:
				binv.add(cid, cqty - moved)
	set_vessel(nv)
	if not saved_char.is_empty() and nv.design != null:
		# Re-seat the character in the rebuilt ship.
		_ensure_helpers()
		var ch := Character.new()
		ch.name = "PlayerCharacter"
		ch.setup(str(saved_char.get("kind", "player")), C.TEAM_PLAYER, nv, OnFootPlayer.helm_stand_spot(nv.get_interior()))
		ch.hp = float(saved_char.get("hp", 100.0))
		ch.max_hp = float(saved_char.get("max_hp", 100.0))
		ch.weapon = str(saved_char.get("weapon", "pistol"))
		var ammo_v: Variant = saved_char.get("ammo", {})
		if ammo_v is Dictionary:
			ch.ammo = (ammo_v as Dictionary).duplicate()
		ch.visible = false
		character = ch
		onfoot.character = ch
		nv.pilot = ch
		seated = true
	if is_instance_valid(old) and not old.is_queued_for_deletion():
		old.queue_free()
	return nv

# --- on foot <-> cockpit --------------------------------------------------------------------

func _free_character() -> void:
	var old_c: Character = character if (character != null and is_instance_valid(character)) else null
	character = null
	if old_c != null:
		if old_c.vessel != null and is_instance_valid(old_c.vessel) and old_c.vessel.pilot == old_c:
			old_c.vessel.pilot = null
		var p: Node = old_c.get_parent()
		if p != null:
			p.remove_child(old_c)
		old_c.queue_free()
	if onfoot != null and onfoot.character != null:
		if not is_instance_valid(onfoot.character) or onfoot.character == old_c:
			onfoot.character = null

## True when the player can stand up from the pilot seat (the ship has a walkable interior with a
## helm prop).
func can_leave_cockpit() -> bool:
	if not _vessel_valid() or vessel.design == null:
		return false
	var inter: ShipInterior = vessel.get_interior()
	if inter == null or inter.rooms.is_empty():
		return false
	return not OnFootPlayer.find_helm_prop(inter).is_empty()

## True when a planet node exposes the real surface API needed to walk outside.
func _surface_ready(p: Node2D) -> bool:
	if p == null or not is_instance_valid(p):
		return false
	if not p.has_method("is_walkable_at") or not p.has_method("mine_tile"):
		return false
	return p.get("gen") != null and p.get("world") != null

## True when the landed ship sits on a walkable planet surface (F leaves the ship outside).
func _can_leave_landed_surface() -> bool:
	if not _vessel_valid():
		return false
	if _landed_vessel != vessel:
		return false
	if _landed_planet == null or not is_instance_valid(_landed_planet):
		return false
	return _surface_ready(_landed_planet)

## Leaves the cockpit: on a landed planet the Character steps out into the world just beside the
## ship; otherwise it appears at the helm prop of the cockpit. Works while docked, landed or in
## the open sandbox. Returns true on success.
func enter_on_foot() -> bool:
	_ensure_helpers()
	if boarding != null and boarding.is_docking():
		return false
	if not _vessel_valid():
		return false
	if (state == State.LANDED or state == State.PILOT) and _can_leave_landed_surface():
		return _enter_on_foot_surface(_landed_planet)
	if state != State.PILOT:
		return false
	var v: Vessel = vessel
	var inter: ShipInterior = v.get_interior()
	if inter == null or inter.rooms.is_empty():
		Ev.toast("This ship has no interior to walk in.", "warn")
		return false
	# Never step out of a helmless ship: with no helm prop there would be no way to sit back down.
	if OnFootPlayer.find_helm_prop(inter).is_empty():
		return false
	var spot: Vector2 = OnFootPlayer.helm_stand_spot(inter)
	pause_aim.cancel_all()
	_write_neutral_to(v)
	_clear_pilot_visibility()
	# Standing clears the pilot seat.
	if v.pilot == self or v.pilot == character:
		v.pilot = null
	seated = false
	if character == null or not is_instance_valid(character) or not character.alive:
		_free_character()
		character = Character.new()
		character.name = "PlayerCharacter"
		character.setup("player", C.TEAM_PLAYER, v, spot)
		character.facing = 0.0
	else:
		character.visible = true
		character.sneaking = false
		character.sprinting = false
		character.vel = Vector2.ZERO
		character.set_vessel(v, spot)
	onfoot.on_stand(character)
	onfoot.update_visibility_now()
	_set_state(State.ON_FOOT)
	fx_overlay()
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_target(character, ON_FOOT_CAMERA_RADIUS)
	return true

## Steps out of the landed ship onto the planet surface: Character.vessel = null, parented to
## Game.world at a walkable tile just outside the ship footprint.
func _enter_on_foot_surface(planet: Node2D) -> bool:
	var v: Vessel = vessel
	pause_aim.cancel_all()
	_write_neutral_to(v)
	_clear_pilot_visibility()
	if v.pilot == self or v.pilot == character:
		v.pilot = null
	seated = false
	var planet_obj := planet as Planet
	var spawn_world := SurfaceWalk.find_spawn(planet_obj, v, 4.0)
	if not spawn_world.is_finite():
		spawn_world = vessel_center()
	var world_node: Node = Game.world
	if character == null or not is_instance_valid(character) or not character.alive:
		_free_character()
		character = Character.new()
		character.name = "PlayerCharacter"
		if world_node != null and world_node.is_inside_tree():
			world_node.add_child(character)
		character.setup("player", C.TEAM_PLAYER, null, Vector2.ZERO)
	else:
		character.visible = true
		character.sneaking = false
		character.sprinting = false
		character.vel = Vector2.ZERO
	character.set_vessel(null, Vector2.ZERO)
	character.interior_pos = spawn_world
	character.facing = 0.0
	_place_character_world(spawn_world)
	onfoot.on_stand(character)
	_set_state(State.ON_FOOT)
	fx_overlay()
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_zoom_goal(0.0)
		cam.set_target(character, ON_FOOT_CAMERA_RADIUS)
	return true

func _place_character_world(world_pos: Vector2) -> void:
	if character == null or not is_instance_valid(character):
		return
	character.interior_pos = world_pos
	var parent_node := character.get_parent()
	if parent_node is Node2D:
		character.position = (parent_node as Node2D).to_local(world_pos)
	else:
		character.position = world_pos

## Climbs back into the landed ship from the surface (within ~20 px of its footprint, or remote when
## `ignore_reach` is true, used by take-off L while outside). Returns to PILOT/LANDED, seated.
func board_surface_ship(ignore_reach: bool = false) -> bool:
	_ensure_helpers()
	if state != State.ON_FOOT or not _vessel_valid() or _landed_vessel != vessel:
		return false
	if character == null or not is_instance_valid(character) or not character.alive or character.vessel != null:
		return false
	if not ignore_reach and not SurfaceWalk.within_board_reach(vessel, character.world_pos(), OnFootPlayer.BOARD_REACH):
		return false
	pause_aim.cancel_all()
	onfoot.on_seat()
	var inter: ShipInterior = vessel.get_interior()
	var spot := Vector2.ZERO
	if inter != null and not inter.rooms.is_empty():
		spot = OnFootPlayer.helm_stand_spot(inter)
	character.set_vessel(vessel, spot)
	character.vel = Vector2.ZERO
	character.sneaking = false
	character.sprinting = false
	character.visible = false
	vessel.pilot = character
	seated = true
	_write_neutral_to(vessel)
	_set_state(State.LANDED)
	_update_pilot_visibility()
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_target(vessel, _vessel_radius(vessel))
		cam.set_zoom_goal(_atmo_zoom_goal())
	return true

## Sits at the helm of the vessel the character is in: the Character becomes the seated pilot
## (hidden, `vessel.pilot = character`) and the player is back in PILOT. A helm on a claimed ship
## (team player) also becomes the piloted vessel. Returns true on success.
func sit_at_helm() -> bool:
	_ensure_helpers()
	# Clear any interact latch left over from standing up (V/F) so the first docked F tap
	# after sitting at the helm opens Station Services instead of being swallowed.
	_f_hold_active = false
	_f_consumed = false
	_u_hold = 0.0
	if state != State.ON_FOOT:
		return false
	if character == null or not is_instance_valid(character) or not character.alive:
		return false
	var cv: Vessel = character.vessel
	if cv == null or not is_instance_valid(cv) or cv.design == null or cv.is_queued_for_deletion():
		return false
	# You can only sit at an actual helm, standing next to it (no remote sitting from mid-air).
	var cinter: ShipInterior = cv.get_interior()
	if cinter == null or OnFootPlayer.find_helm_prop(cinter).is_empty():
		return false
	if character.interior_pos.distance_to(OnFootPlayer.helm_stand_spot(cinter)) > 26.0:
		return false
	pause_aim.cancel_all()
	onfoot.on_seat()
	if cv != vessel:
		if _vessel_valid():
			_write_neutral_to(vessel)
			if vessel.pilot == self or vessel.pilot == character:
				vessel.pilot = null
		_clear_pilot_visibility()
		vessel = cv
	character.sneaking = false
	character.sprinting = false
	character.vel = Vector2.ZERO
	character.visible = false
	vessel.pilot = character
	seated = true
	_write_neutral_to(vessel)
	_set_state(State.PILOT)
	Game.set_player_mode(_pilot_vessel_mode())
	_update_pilot_visibility()
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_target(vessel, _vessel_radius(vessel))
	return true

func _update_pilot_visibility() -> void:
	if not _vessel_valid():
		_clear_pilot_visibility()
		return
	var docked: bool = boarding != null and boarding.is_docked(vessel)
	var comp: Array[Vessel] = []
	if docked:
		comp = Boarding.linked_vessels(vessel, true)
	for v: Vessel in _pilot_visible:
		if v != null and is_instance_valid(v) and not comp.has(v):
			v.interior_visible = false
	_pilot_visible.clear()
	for v2: Vessel in comp:
		if v2 == null or not is_instance_valid(v2) or v2.is_queued_for_deletion():
			continue
		v2.interior_visible = true
		_pilot_visible.append(v2)

func _clear_pilot_visibility() -> void:
	for v: Vessel in _pilot_visible:
		if v != null and is_instance_valid(v):
			v.interior_visible = false
	_pilot_visible.clear()

# --- death / respawn ------------------------------------------------------------------------

func _on_character_died(d: Dictionary) -> void:
	var c_v: Variant = d.get("character", null)
	if character == null or not (c_v is Character) or c_v != character:
		return
	var cause := str(d.get("cause", "unknown"))
	if Game.is_creative():
		# Creative mode: no death, the player gets back up.
		var ch: Character = character
		if is_instance_valid(ch):
			ch.alive = true
			ch.hp = ch.max_hp
			ch.knocked_out = false
			ch.ko_until = 0.0
			ch.stunned_until = 0.0
			if ch.vessel != null and is_instance_valid(ch.vessel):
				ch.set_vessel(ch.vessel, ch.interior_pos)
			ch.queue_redraw()
		return
	_die(cause)

func _on_vessel_destroyed(d: Dictionary) -> void:
	var v_v: Variant = d.get("vessel", null)
	if not (v_v is Vessel):
		return
	var v: Vessel = v_v as Vessel
	if v != vessel:
		return
	if boarding != null and is_instance_valid(boarding):
		boarding.abort_dock()
	if state == State.ON_FOOT:
		var tethered_eva: bool = onfoot != null and is_instance_valid(onfoot) and onfoot.eva_vessel == v
		if character == null or not is_instance_valid(character) or character.vessel == v or tethered_eva:
			_die("ship destroyed")
		else:
			_pilot_visible.erase(v)
		return
	if state == State.WARPING:
		_abort_warp_and_recover()
		if _vessel_valid():
			return
	if state == State.PILOT or state == State.MENU or state == State.BUILDER or state == State.LANDED or state == State.WARPING:
		_clear_landed_refs()
		_die("ship destroyed")

func _die(cause: String) -> void:
	if state == State.DEAD:
		return
	_clear_landed_refs()
	_end_warp_freeze()
	_last_death_cause = cause
	if pause_aim != null and is_instance_valid(pause_aim):
		pause_aim.cancel_all()
	if onfoot != null and is_instance_valid(onfoot):
		onfoot.stop_surface_action()
	if boarding != null and is_instance_valid(boarding):
		boarding.abort_dock()
	_write_neutral()
	Ev.emit("player_died", {"cause": cause})
	_set_state(State.DEAD)
	_show_death_screen(cause)

func _show_death_screen(cause: String) -> void:
	if death_screen != null and is_instance_valid(death_screen):
		return
	if not is_inside_tree():
		return
	var ds := DeathScreen.new()
	ds.name = "DeathScreen"
	ds.cause = cause
	ds.player = self
	death_screen = ds
	var host: Node = null
	if Game.ui != null and is_instance_valid(Game.ui):
		host = Game.ui.get_parent()
		if host == null:
			host = Game.ui
	elif Game.hud != null and is_instance_valid(Game.hud) and Game.hud.get_parent() != null:
		host = Game.hud.get_parent()
	if host == null:
		host = get_tree().root
	host.add_child(ds)
	if ds is Control:
		(ds as Control).set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if not get_tree().paused:
		get_tree().paused = true
		_death_paused_by_us = true

func _close_death_screen() -> void:
	if death_screen != null and is_instance_valid(death_screen):
		var p: Node = death_screen.get_parent()
		if p != null:
			p.remove_child(death_screen)
		death_screen.queue_free()
	death_screen = null
	if _death_paused_by_us and is_inside_tree():
		get_tree().paused = false
	_death_paused_by_us = false

func death_cause() -> String:
	return _last_death_cause

## Respawns the player in a fresh ship back in PILOT. Arena: at the arena spawn. Galaxy: at the
## last safe station (or the starting station), losing the old ship and its cargo but keeping the
## Inventory bank/credits, blueprints and discoveries (all owned by the persistent providers).
func respawn() -> void:
	if not is_inside_tree():
		return
	_ensure_helpers()
	_cancel_ascent()
	_ascending = false
	_close_death_screen()
	_clear_landed_refs()
	_exit_atmosphere(false)
	_end_warp_freeze()
	pause_aim.cancel_all()
	if boarding != null and is_instance_valid(boarding):
		boarding.abort_dock()
	var old_v: Vessel = vessel if _vessel_valid() else null
	var old_id: int = old_v.get_instance_id() if old_v != null else 0
	var old_cargo: Dictionary = old_v.cargo.duplicate() if old_v != null else {}
	_clear_pilot_visibility()
	vessel = null
	if old_v != null:
		if boarding != null and is_instance_valid(boarding):
			boarding.detach_and_cleanup(old_v)
		if old_v.pilot == self or old_v.pilot == character:
			old_v.pilot = null
		_write_neutral_to(old_v)
		old_v.cargo.clear()
		old_v.queue_free()
	if onfoot != null and is_instance_valid(onfoot):
		onfoot.on_respawn()
	_free_character()
	if gadgets != null and is_instance_valid(gadgets):
		gadgets.clear_all()
	seated = false
	_last_death_cause = ""
	_set_state(State.PILOT)
	var galaxy_mode: bool = Game.world is StarSystem and current_galaxy() != null
	var safe := _safe_station_info()
	# Own planet base pad acts as a respawn anchor (bases milestone); otherwise the galaxy
	# respawns at the last safe station with a fresh loaner pod, losing ship and cargo.
	var anchor: Dictionary = {}
	var anchor_bm := _bases()
	if anchor_bm != null:
		anchor = anchor_bm.respawn_anchor_for_player()
	var anchor_ok := bool(anchor.get("ok", false))
	var anchor_pos := Vector2.ZERO
	var anchor_entry: Dictionary = {}
	if anchor_ok:
		var ap_v: Variant = anchor.get("pos", Vector2.ZERO)
		if ap_v is Vector2 and (ap_v as Vector2).is_finite():
			anchor_pos = ap_v as Vector2
		var ev2: Variant = anchor.get("entry", {})
		if ev2 is Dictionary:
			anchor_entry = ev2 as Dictionary
	var nv: Vessel = null
	if anchor_ok:
		nv = spawn_ship(ExampleDesigns.starter_ship(), anchor_pos, 0.0)
	elif galaxy_mode:
		var req_sid := int(safe.get("sid", -1))
		if req_sid < 0:
			var main_n := Game.main
			if main_n != null and is_instance_valid(main_n):
				var ss_v: Variant = (main_n as Object).get("_start_system")
				if ss_v is int:
					req_sid = int(ss_v)
			if req_sid < 0:
				req_sid = Galaxy.HOME_ID
		var sys := Game.world as StarSystem
		if sys.sid != req_sid or sys.details.is_empty():
			enter_system(req_sid, Vector2.INF, 0.0)
			sys = Game.world as StarSystem
		var spawn_pos := sys.spawn_point
		var stid := int(safe.get("station_id", 0))
		var station := _find_system_station(sys, stid)
		if station != null:
			var sc := Targeting.center(station)
			var dir := spawn_pos - sc
			if dir.length_squared() < 1.0:
				dir = Vector2.RIGHT
			spawn_pos = sc + dir.normalized() * 760.0
		var design: ShipDesign = null
		var main_d := Game.main
		if main_d != null and is_instance_valid(main_d) and (main_d as Object).has_method("_galaxy_starter_design"):
			var dv: Variant = (main_d as Object).call("_galaxy_starter_design")
			if dv is ShipDesign:
				design = dv as ShipDesign
		if design == null:
			design = ExampleDesigns.starter_ship()
		nv = spawn_ship(design, spawn_pos, 0.0)
		if nv != null:
			nv.add_cargo("warp_fuel", 2)
	else:
		var spawn := Vector2.ZERO
		if Game.world != null and is_instance_valid(Game.world):
			var sp: Variant = Game.world.get("spawn_point")
			if sp is Vector2:
				spawn = sp as Vector2
		nv = spawn_ship(ExampleDesigns.starter_ship(), spawn, 0.0)
	if nv != null:
		nv.pilot = self
		_set_state(State.PILOT)
		_clear_respawn_threats(nv)
		var cam := Game.camera as CameraRig
		if cam != null and is_instance_valid(cam):
			cam.set_target(nv, _vessel_radius(nv))
			cam.reset_zoom_nudge()
		if anchor_ok and not anchor_entry.is_empty():
			if restore_landed_state(anchor_entry, anchor_pos, 0.0):
				var b_v: Variant = anchor.get("base", null)
				if b_v is PlayerBase:
					Ev.toast("Respawned at %s" % (b_v as PlayerBase).name, "good")
		# A clear, calm respawn: tell the player what happened and where they are now.
		var where := "the arena dock"
		if anchor_ok:
			where = str(anchor.get("name", "your outpost"))
		elif galaxy_mode:
			where = str(safe.get("name", "Meridian Station"))
			if where == "":
				where = "Meridian Station"
		Ev.toast("Respawned at %s. Fresh ship, cargo lost; credits, blueprints and upgrades kept." % where, "good")
	Ev.emit("player_respawned", {
		"vessel": nv, "lost_ship_id": old_id, "lost_cargo": old_cargo,
		"safe_station": safe, "galaxy_mode": galaxy_mode,
		"base_id": str(anchor.get("base_id", "")) if anchor_ok else "",
	})

## Clears the battlefield around a respawned ship: every live hostile wave/fleet is removed,
## active projectiles are wiped and the wave timers restart so the player wakes up safe.
func _clear_respawn_threats(nv: Vessel) -> void:
	if nv == null or not is_instance_valid(nv):
		return
	var dir_v: Variant = Game.director
	if dir_v is AIDirector and is_instance_valid(dir_v):
		(dir_v as AIDirector).clear_waves()
	var fd_v: Variant = Game.get_meta("fleet_director") if Game.has_meta("fleet_director") else null
	if fd_v != null and is_instance_valid(fd_v) and fd_v.has_method("reset"):
		(fd_v as Object).call("reset")
	if Game.projectiles != null and is_instance_valid(Game.projectiles) and Game.projectiles.has_method("clear"):
		Game.projectiles.call("clear")
	var tree := get_tree()
	if tree == null:
		return
	var center := Targeting.center(nv)
	for n_v: Node in tree.get_nodes_in_group("vessels"):
		if not (n_v is Vessel) or not is_instance_valid(n_v) or n_v == nv:
			continue
		var ov: Vessel = n_v as Vessel
		if ov.is_queued_for_deletion():
			continue
		if not C.hostile(ov.team, C.TEAM_PLAYER):
			continue
		if Targeting.center(ov).distance_to(center) <= 6000.0:
			ov.queue_free()

func _find_system_station(sys: StarSystem, station_id: int) -> Vessel:
	if sys == null:
		return null
	for st_v: Variant in sys.station_list:
		if not (st_v is Vessel) or not is_instance_valid(st_v):
			continue
		var st := st_v as Vessel
		if int(st.get_meta("station_id", -1)) == station_id:
			return st
	if not sys.station_list.is_empty() and sys.station_list[0] is Vessel and is_instance_valid(sys.station_list[0] as Vessel):
		return sys.station_list[0] as Vessel
	return null

func _safe_station_info() -> Dictionary:
	var svc_v: Variant = _manager("services")
	if svc_v is StationServices:
		var info := (svc_v as StationServices).last_safe_station()
		if not info.is_empty():
			return info
	var inv := Inventory.current()
	if inv != null and inv.last_safe_station != "":
		var main_n := Game.main
		if main_n != null and is_instance_valid(main_n):
			var gv: Variant = (main_n as Object).get("galaxy")
			if gv is Galaxy:
				var g := gv as Galaxy
				for sid in g.systems.size():
					if not bool(g.systems[sid].get("has_station", false)):
						continue
					var stations: Array = g.system_details(sid).get("stations", [])
					for st_v: Variant in stations:
						if st_v is Dictionary and str((st_v as Dictionary).get("name", "")) == inv.last_safe_station:
							return {"sid": sid, "station_id": int((st_v as Dictionary).get("id", 0)), "name": inv.last_safe_station}
		return {"sid": -1, "station_id": 0, "name": inv.last_safe_station}
	return {}

# --- screens --------------------------------------------------------------------------------

## Opens the pause menu (pauses the world through the ScreenManager). Returns the screen or null.
func open_pause() -> Node:
	var ui := Game.ui as ScreenManager
	if ui == null or not is_instance_valid(ui):
		return null
	if not ui.has_screen("pause"):
		Ev.toast("Pause menu is not available.", "warn")
		return null
	return ui.open("pause", {})

## Opens the builder on the current ship. Normal play attaches the shared-inventory EconomyAdapter
## (costs, refunds, blueprint locks); Creative mode or args {"free": true} opens a free build.
func open_builder(args: Dictionary = {}) -> Node:
	var ui := Game.ui as ScreenManager
	if ui == null or not is_instance_valid(ui):
		return null
	if ui.is_open("builder"):
		return ui.open("builder", {})
	if not ui.has_screen("builder"):
		Ev.toast("Ship builder is not available.", "warn")
		return null
	if state == State.ON_FOOT or (state == State.MENU and _pre_menu_state == State.ON_FOOT):
		Ev.toast("Sit at the helm to edit your ship.", "warn")
		return null
	if state != State.PILOT:
		return null
	if not _vessel_valid():
		Ev.toast("No ship to edit.", "warn")
		return null
	var b_args := {"design": vessel.design.clone(), "live": true}
	if not Game.is_creative() and not bool(args.get("free", false)):
		var inv := Inventory.current()
		if inv != null:
			b_args["economy"] = EconomyAdapter.new(inv)
	var scr: Node = ui.open("builder", b_args)
	if scr == null:
		Ev.toast("Ship builder could not be opened.", "warn")
	return scr

# --- economy: stations / wreck scrapping / ruins / last safe station --------------------------

func _main_ref() -> Node:
	if Game.main != null and is_instance_valid(Game.main):
		return Game.main
	return null

func _manager(prop: String) -> Variant:
	var m := _main_ref()
	if m == null:
		return null
	return m.get(prop)

func _station_is_station(v: Variant) -> bool:
	return v is Vessel and is_instance_valid(v) and Inventory.is_station(v as Vessel)

func _docked_station() -> Vessel:
	if not _vessel_valid() or boarding == null or not is_instance_valid(boarding):
		return null
	if not Boarding.is_docked(vessel):
		return null
	for lv: Vessel in Boarding.linked_vessels(vessel, false):
		if _station_is_station(lv):
			return lv
	return null

func _docked_wreck() -> Vessel:
	if not _vessel_valid() or boarding == null or not is_instance_valid(boarding):
		return null
	if not Boarding.is_docked(vessel):
		return null
	var sv: Variant = _manager("salvage")
	for lv: Vessel in Boarding.linked_vessels(vessel, false):
		if sv is SalvageManager:
			var sm := sv as SalvageManager
			if sm.is_scrap_target(lv) and not sm.is_scrapped(lv):
				return lv
	return null

func _station_access(station: Vessel) -> Dictionary:
	var rep_v: Variant = _manager("reputation")
	if rep_v is ReputationManager:
		return (rep_v as ReputationManager).station_access(station)
	return {"allowed": true, "dock_allowed": true, "trade_allowed": true, "missions_allowed": true, "hostile": false, "embargoed": false, "reason": ""}

func _scrap_target() -> Vessel:
	if not _vessel_valid():
		return null
	var sv: Variant = _manager("salvage")
	if not (sv is SalvageManager):
		return null
	var sm := sv as SalvageManager
	var from_pos := vessel_center()
	var t := sm.target_for_player(self, from_pos)
	# Lesson ships staged for onboarding are boarded/claimed, never scrapped out from under the
	# tutorial (scrapping the derelict would delete the target of the next step).
	if t != null and is_instance_valid(t) and bool(t.get_meta("tutorial_staged", false)):
		return null
	return t

func _scrap_vessel(target: Vessel) -> bool:
	var sv: Variant = _manager("salvage")
	if not (sv is SalvageManager) or target == null or not is_instance_valid(target):
		return false
	var res := (sv as SalvageManager).scrap(target)
	if not bool(res.get("ok", false)):
		var reason := str(res.get("reason", "Cannot scrap that."))
		if reason != "":
			Ev.toast(reason, "warn")
		return false
	return true

func _open_station_services(station: Vessel, service: String = "") -> bool:
	var m := _main_ref()
	if m != null and (m as Object).has_method("open_station_screen"):
		var scr_v: Variant = (m as Object).call("open_station_screen", station, service)
		return scr_v != null
	return false

func open_decipher(args: Dictionary = {}) -> bool:
	var m := _main_ref()
	if m != null and (m as Object).has_method("open_decipher"):
		return (m as Object).call("open_decipher", args) != null
	return false

func _on_docked_safe(data: Dictionary) -> void:
	var target_v: Variant = data.get("target", null)
	if not (target_v is Vessel) or not is_instance_valid(target_v):
		return
	if not Inventory.is_station(target_v as Vessel):
		return
	var vessel_v: Variant = data.get("vessel", null)
	if vessel_v is Vessel and vessel_v != vessel:
		return
	var station := target_v as Vessel
	var svc_v: Variant = _manager("services")
	if svc_v is StationServices:
		(svc_v as StationServices).record_safe_station(station)
	else:
		var inv := Inventory.current()
		if inv != null:
			inv.last_safe_station = str(station.get_meta("station_name", station.design.name if station.design != null else "Station"))

func _service_label(service: String) -> String:
	match service:
		"market":
			return "Station Market"
		"missions":
			return "Mission Board"
		"shipyard":
			return "Shipyard"
		"hangar":
			return "Hangar"
		"crew":
			return "Crew Office"
		"bar":
			return "Bar"
		_:
			return service.capitalize()

## Service terminal in reach while walking inside a station interior.
func _onfoot_station_terminal() -> Dictionary:
	if state != State.ON_FOOT or character == null or not is_instance_valid(character) or not character.alive:
		return {}
	var v: Vessel = character.vessel
	if v == null or not is_instance_valid(v) or not Inventory.is_station(v):
		return {}
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return {}
	var prop: Dictionary = inter.prop_near(character.interior_pos, 20.0)
	if prop.is_empty():
		return {}
	if str(prop.get("kind", "")) != "prop_terminal":
		return {}
	var svc := str(prop.get("service", ""))
	if svc == "":
		return {}
	return {"service": svc, "prop": prop, "vessel": v}

## Ruin / glyph stone in reach while walking on a planet surface.
func _near_ruin_site() -> Dictionary:
	if state != State.ON_FOOT or onfoot == null or not is_instance_valid(onfoot) or not onfoot.is_surface_outside():
		return {}
	if character == null or not is_instance_valid(character) or not character.alive:
		return {}
	var planet := onfoot.surface_planet
	if planet == null or not is_instance_valid(planet):
		return {}
	var pos := character.world_pos()
	var planet_name := str(planet.name)
	# Ruin POI first (a ruin site is a bigger landmark than a single glyph tile).
	var pois_v: Variant = planet.poi_list
	if pois_v is Array:
		for poi_v: Variant in (pois_v as Array):
			if not (poi_v is Dictionary):
				continue
			var poi: Dictionary = poi_v
			if str(poi.get("kind", "")) != "ruins":
				continue
			var wp_v: Variant = poi.get("world_pos", null)
			if not (wp_v is Vector2):
				continue
			var reach := maxf(140.0, float(poi.get("radius", 120.0)) + 24.0)
			if (wp_v as Vector2).distance_to(pos) <= reach:
				return {
					"kind": "ruin", "source_id": "poi:%d:%s" % [system_id, str(poi.get("id", ""))],
					"planet": planet_name, "system_id": system_id, "poi": poi,
				}
	# Glyph stone tile in reach.
	if planet.world != null and planet.gen != null:
		var wt := planet.world_to_tile(pos)
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var tx := wt.x + dx
				var ty := wt.y + dy
				var tid: int = planet.tile_at_tile(tx, ty)
				if tid <= 0:
					continue
				var td := DB.tile(tid)
				if str(td.get("key", "")) != "ruin_glyph":
					continue
				var tw: Vector2 = planet.tile_to_world(tx, ty)
				if tw.distance_to(pos) <= 44.0:
					return {
						"kind": "glyph", "source_id": "glyph:%d:%s:%d:%d" % [system_id, planet_name, tx, ty],
						"planet": planet_name, "system_id": system_id, "pos": tw,
					}
	return {}

func _study_ruin_site(site: Dictionary) -> bool:
	var lang_v: Variant = _manager("language")
	if not (lang_v is LanguageManager):
		return false
	var lang := lang_v as LanguageManager
	var res := lang.study_ruin(
		str(site.get("source_id", "ruin")), str(site.get("planet", "")),
		int(site.get("system_id", system_id)), "surface", true
	)
	var learned_v: Variant = res.get("learned", [])
	if learned_v is Array and (learned_v as Array).is_empty():
		Ev.toast("The glyphs hold no new words yet.", "info")
	var ins_v: Variant = res.get("inscription", {})
	var ins_id := str((ins_v as Dictionary).get("id", "")) if ins_v is Dictionary else ""
	return open_decipher({"focus_inscription": ins_id})

# --- prompts / HUD queries ------------------------------------------------------------------

## Primary interaction prompt for the HUD ("" when there is nothing to do).
func prompt_text() -> String:
	if state == State.LANDED:
		if _can_leave_landed_surface() or (_vessel_valid() and can_leave_cockpit()):
			return "%s: Leave ship   |   %s: Take off to orbit" % [Keys.label("interact"), Keys.label("land")]
		return "%s: Take off to orbit" % Keys.label("land")
	if state == State.ON_FOOT:
		var term := _onfoot_station_terminal()
		if not term.is_empty():
			return "%s: %s" % [Keys.label("interact"), _service_label(str(term.get("service", "")))]
		var of_prompt: String = onfoot.prompt if (onfoot != null and is_instance_valid(onfoot)) else ""
		if of_prompt == "":
			var site := _near_ruin_site()
			if not site.is_empty():
				return "%s: Decipher ruin" % Keys.label("interact")
		return of_prompt
	if state == State.PILOT:
		if boarding == null or not is_instance_valid(boarding):
			return ""
		var key: String = Keys.label("interact")
		if boarding.is_docking():
			return "Docking..."
		if boarding.has_candidate():
			var cv: Vessel = boarding.candidate_vessel
			if cv != null and _station_is_station(cv):
				var ac := _station_access(cv)
				if not bool(ac.get("dock_allowed", true)):
					return "Docking refused - %s" % str(ac.get("reason", "hostile station"))
			return "%s: Dock" % key
		if _vessel_valid() and boarding.is_docked(vessel):
			var st := _docked_station()
			if st != null:
				# The first interior lesson asks for V (walk ship); make that the headline prompt
				# instead of Station Services so the eye follows the objective.
				if _tutorial_step_is("leave_cockpit") and can_leave_cockpit():
					return "%s: Walk ship" % Keys.label("melee")
				return "%s: Station services" % key
			var wr := _docked_wreck()
			if wr != null:
				# Tapping F steps aboard your own ship so you can walk the dock tube into the
				# derelict; scrapping it from the pilot seat is the explicit X action.
				if can_leave_cockpit():
					return "%s: Board wreck   |   %s: Scrap" % [key, Keys.label("cruise")]
				return "%s: Scrap wreck" % key
			# Docked to a non-station vessel (e.g. the claimed raider): stepping out is the way back
			# to your own helm. During the later warp/scan lessons keep this prompt out of the way
			# of the scan prompt unless the warp lesson needs it.
			if can_leave_cockpit() and (not _tutorial_active() or _tutorial_step_is("warp")):
				return "%s: Leave cockpit" % key
		# Claiming derelicts unlocks with the boarding chapter; before that F only scraps.
		var can_claim := _feature_unlocked("board")
		if _vessel_valid() and can_claim and not boarding.is_docked(vessel):
			var claim := salvage_claim_candidate()
			if claim != null:
				var cname := str(claim.design.name) if claim.design != null else "derelict"
				return "%s: Claim %s" % [key, cname]
		if _vessel_valid():
			var scrap := _scrap_target()
			if scrap != null:
				var wn := "wreck"
				if scrap.design != null and scrap.design.name != "":
					wn = scrap.design.name
				return "%s: Scrap %s" % [key, wn]
		# Landing approach prompt: tells the pilot exactly when L will land.
		if _atmo_planet != null and is_instance_valid(_atmo_planet) and _vessel_valid() and not _ascending:
			if _atmo_alt < LAND_MAX_ALT:
				if vessel.linear_velocity.length() < LAND_MAX_SPEED:
					return "%s: Land on %s" % [Keys.label("land"), _atmo_name]
				return "Slow below %d (%s) to land" % [int(LAND_MAX_SPEED), Keys.label("brake")]
			return "Descend into the atmosphere ring to land"
		if _vessel_valid() and can_leave_cockpit() and not _tutorial_active():
			return "%s: Leave cockpit" % key
		return ""
	return ""

## Secondary prompt line under the primary one (e.g. "U: Undock" while docked in PILOT).
func prompt_secondary_text() -> String:
	if state == State.ON_FOOT:
		var alt: String = onfoot.prompt_alt if (onfoot != null and is_instance_valid(onfoot)) else ""
		if alt == "" and not _near_ruin_site().is_empty():
			var of_p: String = onfoot.prompt if (onfoot != null and is_instance_valid(onfoot)) else ""
			if of_p == "":
				return "Study the Lanternkeeper glyphs"
		return alt
	if state == State.PILOT and _vessel_valid() and boarding != null and is_instance_valid(boarding):
		if boarding.is_docking():
			return ""
		if not boarding.has_candidate() and boarding.is_docked(vessel):
			if _docked_station() != null:
				return "%s: Undock   |   %s: Walk ship" % [Keys.label("undock"), Keys.label("melee")]
			if _docked_wreck() != null:
				return "%s: Undock   |   %s: Scrap wreck" % [Keys.label("undock"), Keys.label("cruise")]
			return "%s: Undock" % Keys.label("undock")
		if not _tutorial_active() and not boarding.has_candidate() and not boarding.is_docked(vessel) and _scrap_target() != null and can_leave_cockpit():
			return "%s: Leave cockpit" % Keys.label("interact")
	return ""

## Active hack state for the HUD progress ring: {active, progress (0..1), label}.
func hack_state() -> Dictionary:
	if onfoot != null and is_instance_valid(onfoot):
		return onfoot.hack_state()
	return {"active": false, "progress": 0.0, "label": ""}

## World-space overlay node for on-foot tracers / burst rings (created under Game.world on demand).
func fx_overlay() -> OnFootFx:
	if Game.world == null or not is_instance_valid(Game.world):
		return null
	if _fx_overlay != null and is_instance_valid(_fx_overlay) and _fx_overlay.get_parent() == Game.world:
		return _fx_overlay
	var existing: Node = Game.world.get_node_or_null("OnFootFx")
	if existing is OnFootFx and is_instance_valid(existing):
		_fx_overlay = existing as OnFootFx
		return _fx_overlay
	_fx_overlay = OnFootFx.new()
	_fx_overlay.name = "OnFootFx"
	Game.world.add_child(_fx_overlay)
	return _fx_overlay

# --- input / simulation ---------------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_K:
				if is_inside_tree() and not get_tree().paused:
					if _can_use("logbook", "Deciphering") and open_decipher({}):
						if get_viewport() != null:
							get_viewport().set_input_as_handled()
						return
			if state == State.ON_FOOT and ke.is_action_pressed("interact"):
				var term := _onfoot_station_terminal()
				if not term.is_empty():
					if get_viewport() != null:
						get_viewport().set_input_as_handled()
					_open_station_services(term.get("vessel") as Vessel, str(term.get("service", "")))
					return
				var of_p: String = onfoot.prompt if (onfoot != null and is_instance_valid(onfoot)) else ""
				if of_p == "":
					var site := _near_ruin_site()
					if not site.is_empty():
						if get_viewport() != null:
							get_viewport().set_input_as_handled()
						_study_ruin_site(site)
						return
	if state != State.PILOT and state != State.ON_FOOT:
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if not mb.pressed:
			return
		var cam := Game.camera as CameraRig
		if cam == null or not is_instance_valid(cam):
			return
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			cam.nudge_zoom(1)
			if get_viewport() != null:
				get_viewport().set_input_as_handled()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			cam.nudge_zoom(-1)
			if get_viewport() != null:
				get_viewport().set_input_as_handled()

func _physics_process(delta: float) -> void:
	if state == State.WARPING:
		_update_warp(delta)
		return
	if _ascending:
		_update_ascent(delta)
		return
	if state == State.ON_FOOT:
		if character == null or not is_instance_valid(character) or character.is_queued_for_deletion():
			_die("ship destroyed")
			return
		# Pilot crew perk: while you are walking your own ship, the hired pilot flies it along
		# the navigation waypoint (docked ships just hold position).
		if _vessel_valid() and character.vessel == vessel:
			var crew_walk := _ship_crew()
			if crew_walk != null and crew_walk.autopilot_active():
				_apply_autopilot(vessel, delta)
		if Input.is_action_just_pressed("pause") and Engine.get_physics_frames() > _map_block_frame:
			if onfoot != null and is_instance_valid(onfoot) and onfoot.is_build_mode():
				onfoot.exit_build_mode()
				return
			open_pause()
			return
		if Input.is_action_just_pressed("inventory") and Engine.get_physics_frames() > _map_block_frame:
			if toggle_inventory():
				return
		if Input.is_action_just_pressed("logbook") and Engine.get_physics_frames() > _map_block_frame:
			if _can_use("logbook", "The logbook") and _open_logbook():
				return
		if Input.is_action_just_pressed("tactical") and Engine.get_physics_frames() > _map_block_frame:
			if _can_use("tactical", "The tactical map") and open_tactical_map() != null:
				return
		if Input.is_action_just_pressed("scan"):
			if _can_use("scan", "The scanner"):
				_call_scanner_scan()
		# Taking off with L while outside on the surface remote-seats the pilot and lifts off.
		if Input.is_action_just_pressed("land") and onfoot != null and is_instance_valid(onfoot) and onfoot.is_surface_outside():
			if board_surface_ship(true):
				request_take_off()
				return
		return
	if state == State.LANDED:
		_write_neutral()
		if Input.is_action_just_pressed("pause") and Engine.get_physics_frames() > _map_block_frame:
			open_pause()
			return
		if Input.is_action_just_pressed("inventory") and Engine.get_physics_frames() > _map_block_frame:
			if toggle_inventory():
				return
		if Input.is_action_just_pressed("logbook") and Engine.get_physics_frames() > _map_block_frame:
			if _can_use("logbook", "The logbook") and _open_logbook():
				return
		if Input.is_action_just_pressed("tactical") and Engine.get_physics_frames() > _map_block_frame:
			if _can_use("tactical", "The tactical map") and open_tactical_map() != null:
				return
		if Input.is_action_just_pressed("scan"):
			if _can_use("scan", "The scanner"):
				_call_scanner_scan()
		_update_landed(delta)
		return
	if state != State.PILOT:
		_write_neutral()
		return
	if Input.is_action_just_pressed("pause") and Engine.get_physics_frames() > _map_block_frame:
		_write_neutral()
		open_pause()
		return
	if Input.is_action_just_pressed("inventory") and Engine.get_physics_frames() > _map_block_frame:
		if toggle_inventory():
			return
	if Input.is_action_just_pressed("builder"):
		if _can_use("builder", "The ship builder"):
			_write_neutral()
			open_builder()
		return
	if Input.is_action_just_pressed("map") and Engine.get_physics_frames() > _map_block_frame:
		if _can_use("galaxy_map", "The galaxy map"):
			_write_neutral()
			if open_galaxy_map() != null:
				return
	if Input.is_action_just_pressed("logbook") and Engine.get_physics_frames() > _map_block_frame:
		if _can_use("logbook", "The logbook"):
			_write_neutral()
			if _open_logbook():
				return
	if Input.is_action_just_pressed("tactical") and Engine.get_physics_frames() > _map_block_frame:
		if _can_use("tactical", "The tactical map"):
			_write_neutral()
			if open_tactical_map() != null:
				return
	if Input.is_action_just_pressed("scan"):
		if _can_use("scan", "The scanner"):
			_call_scanner_scan()
	if _vessel_valid():
		# While clamped (including the docking ease) flight controls and triggers are neutral:
		# input keys must never rotate/tow the station or fire into the hull the ship is docked to.
		var dock_locked: bool = boarding != null and is_instance_valid(boarding) and (boarding.is_docking() or boarding.is_docked(vessel))
		if dock_locked:
			_write_neutral()
		else:
			_write_pilot_controls(vessel)
			# Pilot crew perk: autopilot flies to the navigation waypoint until you grab the stick.
			var crew_p := _ship_crew()
			if crew_p != null and crew_p.autopilot_active():
				if _pilot_manual_input():
					crew_p.cancel_autopilot("manual")
				else:
					_apply_autopilot(vessel, delta)
		_handle_pilot_interact(delta)
		_update_pilot_visibility()
		_update_pilot_atmosphere(delta)
	else:
		_write_neutral()
		_f_hold_active = false
		_f_consumed = false
		_u_hold = 0.0
		if vessel != null and not is_instance_valid(vessel):
			_die("ship destroyed")

func _handle_pilot_interact(delta: float) -> void:
	if boarding == null or not is_instance_valid(boarding):
		return
	if boarding.is_docking():
		_f_hold_active = false
		_u_hold = 0.0
		return
	if GuideUI.interact_blocked():
		# F/click was consumed by the guide UI (comms/intro/controls); do not let that same
		# press open services, dock, or leave the cockpit.
		_f_hold_active = false
		_f_consumed = false
		_u_hold = 0.0
		return
	var f_just: bool = Input.is_action_just_pressed("interact")
	var f_down: bool = Input.is_action_pressed("interact")
	var f_up: bool = Input.is_action_just_released("interact")
	if boarding.has_candidate():
		_f_hold_active = false
		_f_consumed = false
		_u_hold = 0.0
		if f_just:
			var cv: Vessel = boarding.candidate_vessel
			if cv != null and _station_is_station(cv):
				var ac := _station_access(cv)
				if not bool(ac.get("dock_allowed", true)):
					Ev.toast(str(ac.get("reason", "Docking refused.")), "warn")
					Sfx.play("hack_fail", 0.4)
					return
			boarding.begin_dock(boarding.candidate_vessel, boarding.candidate)
		return
	if boarding.is_docked(vessel):
		# V steps out of the pilot seat into your own ship even while clamped to a station
		# (where tapping F opens Station Services instead).
		if Input.is_action_just_pressed("melee") and _docked_station() != null:
			_f_hold_active = false
			_f_consumed = true
			_u_hold = 0.0
			enter_on_foot()
			return
		# X (cruise) scraps a docked wreck explicitly while F boards it.
		if Input.is_action_just_pressed("cruise"):
			var wr_x := _docked_wreck()
			if wr_x != null:
				_scrap_vessel(wr_x)
				_f_hold_active = false
				_f_consumed = true
				_u_hold = 0.0
				return
		# Dedicated undock key (U): a tap or hold immediately releases the clamps, so F stays free
		# for Station Services / boarding a wreck / leaving the cockpit. Neither action blocks the other.
		if Input.is_action_pressed("undock"):
			_u_hold += delta
			if Input.is_action_just_pressed("undock") or _u_hold >= UNDOCK_HOLD_TIME:
				_u_hold = 0.0
				_f_hold_active = false
				_f_consumed = true
				boarding.undock_now(vessel)
				return
		else:
			_u_hold = 0.0
		if f_just and not _f_consumed:
			_f_hold_active = true
			_f_hold = 0.0
		if _f_hold_active:
			if f_down:
				_f_hold += delta
			elif not f_just:
				_f_hold_active = false
				if not _f_consumed:
					var st := _docked_station()
					if st != null:
						_open_station_services(st, "")
					elif not enter_on_foot():
						var wr := _docked_wreck()
						if wr != null:
							_scrap_vessel(wr)
				if f_up:
					_f_consumed = false
		elif f_up:
			_f_consumed = false
		return
	# Not docked: tap F to claim a nearby derelict (claim wins when both apply), else scrap a
	# wreck in reach, otherwise leave the cockpit.
	_f_hold_active = false
	_f_consumed = false
	_u_hold = 0.0
	if f_just:
		# During scripted onboarding F never ejects the pilot into empty space by accident;
		# leaving the seat is taught as V while docked (or F once landed).
		if _tutorial_active():
			return
		if _try_salvage_claim():
			return
		var scrap := _scrap_target()
		if scrap != null:
			_scrap_vessel(scrap)
		else:
			enter_on_foot()

## Nearest unowned derelict/wreck within salvage claim range of the piloted vessel (or null).
func salvage_claim_candidate() -> Vessel:
	if not _vessel_valid():
		return null
	var fleet := FleetManager.current()
	if fleet == null:
		return null
	return fleet.salvage_claim_candidate(vessel)

## Claims a nearby unowned derelict/wreck through the salvage interact (F).
func _try_salvage_claim() -> bool:
	var cand := salvage_claim_candidate()
	if cand == null:
		return false
	var fleet := FleetManager.current()
	if fleet == null or not fleet.claim_vessel(cand):
		return false
	Sfx.play("hack_ok", 0.8)
	var nm := str(cand.design.name) if cand.design != null else "derelict"
	Ev.toast("Salvaged %s — open the tactical map (T) to take control." % nm, "good")
	Ev.emit("derelict_claimed", {"vessel": cand})
	return true

func _ship_crew() -> ShipCrew:
	if not Game.has_meta("ship_crew"):
		return null
	var cv: Variant = Game.get_meta("ship_crew")
	if cv is ShipCrew and is_instance_valid(cv):
		return cv as ShipCrew
	return null

## True when the player is actively giving flight input (cancels autopilot so they can take over).
func _pilot_manual_input() -> bool:
	for a: String in ["thrust_fwd", "thrust_back", "turn_left", "turn_right", "strafe_left", "strafe_right", "brake", "boost"]:
		if Input.is_action_pressed(a):
			return true
	return false

## Writes the hired pilot's steering into the vessel controls, keeping any manual fire input.
func _apply_autopilot(v: Vessel, delta: float) -> void:
	var crew := _ship_crew()
	if crew == null or v == null or not is_instance_valid(v):
		return
	var ac: Dictionary = crew.autopilot_controls(v, delta)
	var c: Dictionary = v.control
	var fwd := 1.0 if bool(ac.get("thrust_fwd", false)) else 0.0
	var back := 1.0 if bool(ac.get("thrust_back", false)) else 0.0
	var right := 1.0 if bool(ac.get("strafe_right", false)) else 0.0
	var left := 1.0 if bool(ac.get("strafe_left", false)) else 0.0
	c["thrust"] = Vector2(fwd - back, right - left)
	c["turn"] = (1.0 if bool(ac.get("turn_right", false)) else 0.0) - (1.0 if bool(ac.get("turn_left", false)) else 0.0)
	c["brake"] = bool(ac.get("brake", false))
	c["boost"] = bool(ac.get("boost", false))

## Writes the flight actions into the vessel's control dictionary (local x fwd, local y right).
func _write_pilot_controls(v: Vessel) -> void:
	var c: Dictionary = v.control
	var fwd := 1.0 if Input.is_action_pressed("thrust_fwd") else 0.0
	var back := 1.0 if Input.is_action_pressed("thrust_back") else 0.0
	var left := 1.0 if Input.is_action_pressed("strafe_left") else 0.0
	var right := 1.0 if Input.is_action_pressed("strafe_right") else 0.0
	var turn_l := 1.0 if Input.is_action_pressed("turn_left") else 0.0
	var turn_r := 1.0 if Input.is_action_pressed("turn_right") else 0.0
	c["thrust"] = Vector2(fwd - back, right - left)
	c["turn"] = turn_r - turn_l
	c["boost"] = Input.is_action_pressed("boost")
	c["brake"] = Input.is_action_pressed("brake")
	# Weapons: the primary fire button (LMB) fires binding group part_1; the 12 binding keys
	# (part_1..part_12) each fire their own group directly. Toggle weapons flip on press edges
	# inside the WeaponController.
	var fire_map: Dictionary = {}
	if not GuideUI.fire_blocked():
		if Input.is_action_pressed("fire"):
			fire_map["part_1"] = true
		for i in C.BIND_SLOTS:
			var slot: String = Keys.SLOT_ACTIONS[i]
			if Input.is_action_pressed(slot):
				fire_map[slot] = true
	c["fire"] = fire_map

func _write_neutral_to(v: Vessel) -> void:
	if v == null or not is_instance_valid(v):
		return
	var c: Dictionary = v.control
	c["thrust"] = Vector2.ZERO
	c["turn"] = 0.0
	c["boost"] = false
	c["brake"] = false
	c["fire"] = {}

func _write_neutral() -> void:
	if _vessel_valid():
		_write_neutral_to(vessel)

# --- galaxy, atmosphere, landing and warp ----------------------------------------------------

func is_landed() -> bool:
	return state == State.LANDED

func is_warping() -> bool:
	return state == State.WARPING

## Planet node when the piloted vessel is resting on a planet surface (null otherwise).
func landed_planet() -> Node2D:
	if _landed_vessel == null or vessel != _landed_vessel:
		return null
	if _landed_planet == null or not is_instance_valid(_landed_planet):
		return null
	return _landed_planet

## The vessel currently in the landed state (null otherwise).
func landed_vessel() -> Vessel:
	if _landed_vessel == null or vessel != _landed_vessel:
		return null
	if not is_instance_valid(_landed_vessel):
		return null
	return _landed_vessel

func current_galaxy() -> Galaxy:
	var main := Game.main
	if main != null and is_instance_valid(main):
		var gv: Variant = main.get("galaxy")
		if gv is Galaxy:
			return gv as Galaxy
	var w := Game.world
	if w is StarSystem:
		return (w as StarSystem).galaxy
	return null

## Moves the piloted vessel's centre of mass to `pos` with rotation `rot`, zeroing velocities.
func place_ship(pos: Vector2, rot: float = 0.0) -> void:
	if not _vessel_valid():
		return
	_cancel_ascent()
	_exit_atmosphere(true)
	_clear_landed_refs()
	if state == State.LANDED:
		_set_state(State.PILOT)
	var v: Vessel = vessel
	v.freeze = false
	var com_v: Variant = v.stats.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	v.rotation = rot
	v.global_position = pos - com.rotated(rot)
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()

## Enters a star system: rebuilds the StarSystem if it is not already set up for `sid`, moves the
## player's vessel to `arrival_pos` (default: the system's arrival point) and resets the camera.
func enter_system(sid: int, arrival_pos: Vector2 = Vector2.INF, rot: float = 0.0) -> bool:
	return _enter_system_internal(sid, arrival_pos, rot)

func _enter_system_internal(sid: int, arrival_pos: Vector2, rot: float) -> bool:
	_cancel_ascent()
	var galaxy := current_galaxy()
	var w := Game.world
	if galaxy == null or not (w is StarSystem):
		system_id = maxi(0, sid)
		return false
	var sys := w as StarSystem
	if sys.galaxy == null:
		sys.galaxy = galaxy
	var target := clampi(sid, 0, maxi(galaxy.systems.size() - 1, 0))
	_exit_atmosphere(true)
	_clear_landed_refs()
	if sys.sid != target or sys.details.is_empty():
		sys.setup(galaxy, target)
	system_id = target
	galaxy.mark_visited(target)
	galaxy.record_known_stations(target, sys.details, true)
	var sv: Variant = _manager("salvage")
	if sv is SalvageManager:
		(sv as SalvageManager).apply_to_system(sys)
	var pos: Vector2 = arrival_pos
	if not pos.is_finite():
		pos = sys.arrival_point
	_place_vessel_in_system(sys, pos, rot)
	return true

func _place_vessel_in_system(sys: StarSystem, pos: Vector2, rot: float) -> void:
	if not _vessel_valid():
		return
	var v: Vessel = vessel
	if v.get_parent() != sys:
		var oldp := v.get_parent()
		if oldp != null:
			oldp.remove_child(v)
		sys.add_child(v)
	v.freeze_mode = RigidBody2D.FREEZE_MODE_STATIC
	v.freeze = false
	v.pilot = self
	var com_v: Variant = v.stats.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	v.rotation = rot
	v.global_position = pos - com.rotated(rot)
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_zoom_goal(0.0)
		cam.reset_zoom_nudge()
		cam.set_target(v, _vessel_radius(v))

## Tactical map action (T): opens the paused "tactical" screen in PILOT, ON_FOOT or LANDED.
## Returns the screen node or null when the screen is not available / not allowed.
func open_tactical_map() -> Node:
	if state != State.PILOT and state != State.ON_FOOT and state != State.LANDED:
		return null
	var ui := Game.ui as ScreenManager
	if ui == null or not is_instance_valid(ui):
		return null
	if not ui.has_screen("tactical"):
		return null
	_map_block_frame = Engine.get_physics_frames() + 2
	if ui.is_open("tactical"):
		return ui.open("tactical", {})
	if state == State.PILOT:
		_write_neutral()
	return ui.open("tactical", {})

func open_galaxy_map() -> Node:
	if state != State.PILOT:
		return null
	if not (Game.world is StarSystem):
		return null
	var ui := Game.ui as ScreenManager
	if ui == null or not is_instance_valid(ui):
		return null
	_map_block_frame = Engine.get_physics_frames() + 2
	if ui.is_open("galaxy_map"):
		return ui.open("galaxy_map", {})
	if not ui.has_screen("galaxy_map"):
		Ev.toast("Galaxy map is not available.", "warn")
		return null
	_write_neutral()
	return ui.open("galaxy_map", {})

# --- atmosphere / landing --------------------------------------------------------------------

func _warp_overlay() -> WarpOverlay:
	var main := Game.main
	if main != null and is_instance_valid(main):
		var ov_v: Variant = main.get("warp_overlay")
		if ov_v is WarpOverlay and is_instance_valid(ov_v):
			return ov_v as WarpOverlay
	return null

func _body_atmo_color(p: Node2D) -> Color:
	if p != null and is_instance_valid(p):
		var cv: Variant = p.get("atmo_color")
		if cv is Color:
			return cv as Color
		if cv is Array and (cv as Array).size() >= 3:
			var a: Array = cv as Array
			return Color(float(a[0]), float(a[1]), float(a[2]))
		# The real Planet exposes its biome dictionary; atmo_color lives there.
		var bi: Variant = p.get("biome")
		if bi is Dictionary:
			var bc: Variant = (bi as Dictionary).get("atmo_color")
			if bc is Color:
				return bc as Color
			if bc is Array and (bc as Array).size() >= 3:
				var b: Array = bc as Array
				return Color(float(b[0]), float(b[1]), float(b[2]))
	return Color(0.42, 0.68, 1.0)

## Turns a landing_check reason (short token from the real Planet or a full sentence) into a
## player-facing message.
static func _landing_reason_text(reason: String) -> String:
	match reason.strip_edges().to_lower():
		"outside":
			return "No solid ground below — fly further over the disc."
		"edge":
			return "Too close to the edge — find solid ground further in."
		"liquid":
			return "Liquid below — cannot land here."
		"wall":
			return "Too rough to land — rocks below."
		"uninitialised":
			return "Cannot land here."
		"":
			return "Cannot land here."
		_:
			return reason

func _deep_space_zoom() -> float:
	var r := _vessel_radius(vessel) if _vessel_valid() else CameraRig.SMALL_RADIUS
	var t := clampf((r - CameraRig.SMALL_RADIUS) / (CameraRig.HUGE_RADIUS - CameraRig.SMALL_RADIUS), 0.0, 1.0)
	return lerpf(CameraRig.PILOT_ZOOM_SMALL, CameraRig.PILOT_ZOOM_HUGE, t)

func _atmo_zoom_goal() -> float:
	var r := _vessel_radius(vessel) if _vessel_valid() else CameraRig.SMALL_RADIUS
	var t := clampf((r - CameraRig.SMALL_RADIUS) / (CameraRig.HUGE_RADIUS - CameraRig.SMALL_RADIUS), 0.0, 1.0)
	return ATMO_ZOOM + (1.0 - t) * ATMO_ZOOM_SMALL_BONUS

func _landing_footprint(v: Vessel) -> float:
	return maxf(24.0, _vessel_radius(v) * 0.72)

func _update_pilot_atmosphere(_delta: float) -> void:
	var world := Game.world
	var cam := Game.camera as CameraRig
	var cam_ok := cam != null and is_instance_valid(cam)
	if world == null or not is_instance_valid(world) or not world.has_method("atmosphere_at"):
		_exit_atmosphere(true)
		if cam_ok:
			cam.set_zoom_goal(0.0)
		if Input.is_action_just_pressed("land"):
			request_land()
		return
	if not _vessel_valid():
		return
	var atmo_v: Variant = world.call("atmosphere_at", vessel.global_position)
	var atmo: Dictionary = atmo_v if atmo_v is Dictionary else {}
	var overlay := _warp_overlay()
	if atmo.is_empty():
		_exit_atmosphere(true)
		if cam_ok:
			cam.set_zoom_goal(0.0)
		if overlay != null:
			overlay.set_atmo_tint(Color(0.0, 0.0, 0.0), 0.0)
		if Input.is_action_just_pressed("land"):
			request_land()
		return
	var pv: Variant = atmo.get("planet", null)
	var p: Node2D = pv as Node2D if pv is Node2D else null
	var alt := float(atmo.get("altitude", 1.0))
	var bname := str(atmo.get("name", "planet"))
	var acol := _body_atmo_color(p)
	if p != _atmo_planet:
		if _atmo_planet != null and is_instance_valid(_atmo_planet):
			Ev.emit("planet_left", {"planet": _atmo_planet, "name": _atmo_name})
		_atmo_planet = p
		_atmo_name = bname
		Ev.emit("planet_entered", {"planet": p, "name": bname})
		Ev.emit("fx_atmo_entry", {"pos": vessel.global_position, "color": acol})
		Sfx.play("takeoff", 0.4, 1.25)
	_atmo_alt = alt
	var k := clampf(1.0 - maxf(alt, 0.0), 0.0, 1.0)
	if alt <= 0.0:
		k = 1.0
	var goal := lerpf(_deep_space_zoom(), _atmo_zoom_goal(), k)
	_atmo_zoom = goal
	if cam_ok:
		cam.set_zoom_goal(goal)
	if overlay != null:
		# Alpha up to 0.12 at the rim, fading to 0 at the surface.
		overlay.set_atmo_tint(acol, 0.12 * clampf(alt, 0.0, 1.0))
	if Input.is_action_just_pressed("land"):
		request_land()

## Public test/scenario hook: tries to land right now (same checks as pressing the land action).
func request_land() -> bool:
	if state != State.PILOT or not _vessel_valid():
		return false
	var world := Game.world
	if world == null or not is_instance_valid(world) or not world.has_method("atmosphere_at"):
		return false
	return _try_land_on(world)

func _try_land_on(world: Node) -> bool:
	if boarding != null and is_instance_valid(boarding) and boarding.is_docked(vessel):
		Ev.toast("Undock before landing.", "warn")
		return false
	var atmo_v: Variant = world.call("atmosphere_at", vessel.global_position)
	var atmo: Dictionary = atmo_v if atmo_v is Dictionary else {}
	if atmo.is_empty():
		Ev.toast("No planet below to land on.", "warn")
		return false
	var alt := float(atmo.get("altitude", 1.0))
	if alt >= LAND_MAX_ALT:
		Ev.toast("Too high to land — descend closer to the surface.", "warn")
		return false
	if vessel.linear_velocity.length() >= LAND_MAX_SPEED:
		Ev.toast("Too fast to land — slow below %d." % int(LAND_MAX_SPEED), "warn")
		return false
	var pv: Variant = atmo.get("planet", null)
	if not (pv is Node2D):
		return false
	var p := pv as Node2D
	if not p.has_method("landing_check"):
		return false
	var chk_v: Variant = p.call("landing_check", vessel.global_position, _landing_footprint(vessel))
	var chk: Dictionary = chk_v if chk_v is Dictionary else {}
	var chk_ok := bool(chk.get("ok", false))
	if not chk_ok:
		# A station-style landing pad smooths the ground for you: any ship whose centre is over
		# an enabled base landing pad can touch down there even on rough terrain.
		var bm_pad := _bases()
		if bm_pad != null and bm_pad.has_method("_base_pad_at"):
			var pb_v: Variant = bm_pad.call("_base_pad_at", p, vessel_center())
			if pb_v is PlayerBase:
				chk_ok = true
	if not chk_ok:
		Ev.toast(_landing_reason_text(str(chk.get("reason", ""))), "warn")
		return false
	_complete_landing(world, atmo, p)
	return true

func _complete_landing(world: Node, atmo: Dictionary, p: Node2D, silent: bool = false) -> void:
	if not _vessel_valid():
		return
	var v: Vessel = vessel
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	_write_neutral_to(v)
	v.freeze_mode = RigidBody2D.FREEZE_MODE_STATIC
	v.freeze = true
	_landed_vessel = v
	_landed_planet = p
	_landed_pos = v.global_position
	_landed_planet_center = _planet_center_of(p)
	_landed_name = str(atmo.get("name", "planet"))
	var body_v: Variant = atmo.get("body", {})
	if body_v is Dictionary:
		var bd: Dictionary = body_v
		_landed_key = str(bd.get("key", ""))
		_landed_planet_id = int(bd.get("parent_planet_id", bd.get("id", -1)))
		_landed_moon_id = int(bd.get("moon_id", -1))
	if world is StarSystem:
		(world as StarSystem).current_planet = p
	Game.set("planet", p)
	Game.set_meta("planet", p)
	_set_state(State.LANDED)
	_pad_base_id = ""
	var bm := _bases()
	if bm != null:
		var com_v0: Variant = v.stats.get("com", Vector2.ZERO)
		var com0: Vector2 = com_v0 if com_v0 is Vector2 else Vector2.ZERO
		var hook_res := bm.on_player_landed(p, v, v.global_transform * com0)
		if bool(hook_res.get("on_pad", false)):
			_pad_base_id = str(hook_res.get("base_id", ""))
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_zoom_goal(_atmo_zoom_goal())
	var overlay := _warp_overlay()
	if overlay != null:
		overlay.set_atmo_tint(_body_atmo_color(p), 0.0)
	if silent:
		return
	Sfx.play("land")
	Ev.toast("Landed on %s — %s to take off" % [_landed_name, Keys.label("land")], "good")
	Ev.emit("player_landed", {"planet": p, "pos": _landed_pos, "name": _landed_name})
	Ev.emit("save_request", {"reason": "landed"})

## Restores a saved landed state without running landing checks (used by load).
func restore_landed_state(body_info: Dictionary, center_pos: Vector2, rot: float = 0.0) -> bool:
	if not _vessel_valid():
		return false
	var pv: Variant = body_info.get("node", body_info.get("planet", null))
	if not (pv is Node2D):
		return false
	var p := pv as Node2D
	var v: Vessel = vessel
	var com_v: Variant = v.stats.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	_exit_atmosphere(false)
	_clear_landed_refs()
	v.rotation = rot
	v.global_position = center_pos - com.rotated(rot)
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.reset_physics_interpolation()
	_atmo_planet = p
	_atmo_name = str(body_info.get("name", "planet"))
	_atmo_alt = 0.0
	_complete_landing(Game.world, {"name": _atmo_name, "body": body_info}, p, true)
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_target(v, _vessel_radius(v))
	return true

## World position of the piloted vessel's centre of mass (the point the camera follows).
func vessel_center() -> Vector2:
	if not _vessel_valid():
		return Vector2.ZERO
	var com_v: Variant = vessel.stats.get("com", Vector2.ZERO)
	var com: Vector2 = com_v if com_v is Vector2 else Vector2.ZERO
	return vessel.global_transform * com

func landed_key() -> String:
	return _landed_key

func landed_planet_id() -> int:
	return _landed_planet_id

func landed_moon_id() -> int:
	return _landed_moon_id

func landed_planet_center() -> Vector2:
	return _landed_planet_center

## World centre of a planet/moon node (Planet.center keeps up with its orbit).
static func _planet_center_of(p: Node2D) -> Vector2:
	if p == null or not is_instance_valid(p):
		return Vector2.ZERO
	var cv: Variant = p.get("center")
	if cv is Vector2:
		return cv as Vector2
	return p.global_position

func _update_landed(delta: float) -> void:
	if vessel == null or not is_instance_valid(vessel) or vessel != _landed_vessel:
		_clear_landed_refs()
		if _vessel_valid():
			_set_state(State.PILOT)
		else:
			_die("ship destroyed")
		return
	# Landing pad service: repair the most damaged parts over time while parked on a pad.
	if _pad_base_id != "":
		var pad_bm := _bases()
		if pad_bm != null:
			pad_bm.tick_landed_pad(_pad_base_id, vessel, delta)
	# Planets orbit: carry the landed ship along with the surface it sits on.
	if _landed_planet != null and is_instance_valid(_landed_planet):
		var cur_c := _planet_center_of(_landed_planet)
		var shift := cur_c - _landed_planet_center
		if shift.length_squared() > 0.000001:
			vessel.global_position += shift
			_landed_pos = vessel.global_position
			_landed_planet_center = cur_c
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_zoom_goal(_atmo_zoom_goal())
	var overlay := _warp_overlay()
	if overlay != null and _landed_planet != null:
		overlay.set_atmo_tint(_body_atmo_color(_landed_planet), 0.0)
	# F leaves the ship: outside onto the planet surface when landed on a real planet, otherwise
	# inside the ship interior (existing behaviour).
	if Input.is_action_just_pressed("interact"):
		if _can_leave_landed_surface() or can_leave_cockpit():
			if enter_on_foot():
				return
	if Input.is_action_just_pressed("land"):
		request_take_off()

## Public test/scenario hook: takes off if landed. Returns true when it did.
func request_take_off() -> bool:
	if state != State.LANDED:
		return false
	var planet := _landed_planet
	var pname := _landed_name
	if _vessel_valid():
		var v: Vessel = vessel
		v.linear_velocity = Vector2.ZERO
		v.angular_velocity = 0.0
		_write_neutral_to(v)
		# Start the guided ascent toward the planet's orbit edge.
		_ascent_planet = planet
		_ascent_name = pname
		_ascent_t = 0.0
		_ascent_dur = 1.35
		var dir := Vector2.UP
		var target_center := vessel_center()
		if planet != null and is_instance_valid(planet):
			var pc_v: Variant = planet.get("center")
			var pc: Vector2 = pc_v if pc_v is Vector2 else planet.global_position
			var rad := float(planet.get("radius")) if planet.get("radius") != null else 9000.0
			var atmo_h := float(planet.get("atmo_height")) if planet.get("atmo_height") != null else rad * 0.18
			var cur_center := vessel_center()
			if cur_center.distance_squared_to(pc) > 1.0:
				dir = (cur_center - pc).normalized()
			else:
				dir = Vector2.UP
			target_center = pc + dir * (rad + atmo_h + 520.0)
		else:
			var off := vessel_center() - planet.global_position if planet != null and is_instance_valid(planet) else Vector2.UP
			if off.length_squared() > 1.0:
				dir = off.normalized()
			target_center = vessel_center() + dir * 3000.0
		_ascent_dir = dir
		var origin_off := v.global_position - vessel_center()
		_ascent_from = v.global_position
		_ascent_to = target_center + origin_off
		_ascent_rot0 = v.global_rotation
		_ascent_rot1 = dir.angle()
		_ascending = true
		v.linear_velocity = Vector2.ZERO
		v.angular_velocity = 0.0
		v.freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
		v.freeze = true
		Sfx.play("takeoff")
	_clear_landed_refs()
	_set_state(State.PILOT)
	Ev.emit("player_took_off", {"planet": planet, "name": pname})
	Ev.toast("Taking off from %s — climbing to orbit..." % pname, "info")
	return true

## Advances the guided takeoff: smooth climb from the surface to open orbit above the planet.
func _update_ascent(delta: float) -> void:
	var v: Vessel = vessel
	if v == null or not is_instance_valid(v) or v.is_queued_for_deletion():
		_ascending = false
		return
	_ascent_t += delta
	var k := clampf(_ascent_t / maxf(_ascent_dur, 0.05), 0.0, 1.0)
	var e := k * k * (3.0 - 2.0 * k)
	v.freeze_mode = RigidBody2D.FREEZE_MODE_KINEMATIC
	v.freeze = true
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0
	v.global_position = _ascent_from.lerp(_ascent_to, e)
	v.rotation = lerp_angle(_ascent_rot0, _ascent_rot1, e)
	v.reset_physics_interpolation()
	_write_neutral_to(v)
	# Let the atmosphere/zoom overlay react as we climb out.
	_update_pilot_atmosphere(delta)
	if k >= 1.0:
		_ascending = false
		var done_planet := _ascent_planet
		var done_name := _ascent_name
		v.global_position = _ascent_to
		v.rotation = _ascent_rot1
		v.freeze = false
		v.linear_velocity = _ascent_dir * 30.0
		v.angular_velocity = 0.0
		v.reset_physics_interpolation()
		var cam := Game.camera as CameraRig
		if cam != null and is_instance_valid(cam):
			cam.set_target(v, _vessel_radius(v))
		Ev.emit("planet_ascent_complete", {"planet": done_planet, "name": done_name})
		Ev.toast("Orbit reached above %s. You're in space — follow the waypoint." % done_name, "good")

func _clear_landed_refs() -> void:
	if _landed_planet != null and is_instance_valid(_landed_planet):
		var w := Game.world
		if w is StarSystem and (w as StarSystem).current_planet == _landed_planet:
			(w as StarSystem).current_planet = null
	if Game.has_meta("planet"):
		Game.remove_meta("planet")
	Game.set("planet", null)
	_landed_vessel = null
	_landed_planet = null
	_landed_pos = Vector2.ZERO
	_landed_name = ""
	_landed_key = ""
	_landed_planet_id = -1
	_landed_moon_id = -1
	_landed_planet_center = Vector2.ZERO
	_pad_base_id = ""

func _exit_atmosphere(emit_event: bool) -> void:
	if _atmo_planet != null:
		if emit_event and is_instance_valid(_atmo_planet):
			Ev.emit("planet_left", {"planet": _atmo_planet, "name": _atmo_name})
		_atmo_planet = null
		_atmo_name = ""
	_atmo_alt = 1.0
	_atmo_zoom = 0.0
	var overlay := _warp_overlay()
	if overlay != null:
		overlay.set_atmo_tint(Color(0.0, 0.0, 0.0), 0.0)

# --- warp ------------------------------------------------------------------------------------

## Warp capability of the piloted vessel: {range, fuel, can_warp, has_drive, reason}.
func warp_stats() -> Dictionary:
	var range_v := 0
	var fuel := 0
	var has_drive := false
	if _vessel_valid() and vessel.design != null:
		for uid_v: Variant in vessel.design.parts:
			var uid := int(uid_v)
			if float(vessel.hp.get(uid, 0.0)) <= 0.0:
				continue
			var p: Dictionary = vessel.design.parts[uid_v]
			var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
			var wr := int(def.get("warp_range", 0))
			if wr > 0:
				has_drive = true
				range_v = maxi(range_v, wr)
		fuel = int(vessel.cargo.get("warp_fuel", 0))
	var can := false
	var reason := ""
	if not _vessel_valid():
		reason = "No ship"
	elif not has_drive:
		reason = NO_DRIVE_REASON
	elif fuel <= 0:
		reason = "No warp fuel aboard — buy or refine warp fuel to jump."
	else:
		can = true
	return {"range": range_v, "fuel": fuel, "can_warp": can, "has_drive": has_drive, "reason": reason}

## Checks whether the player can warp to `target_id`: {ok, cost, distance, range_ly, reason}.
func can_warp_to(target_id: int) -> Dictionary:
	if not _vessel_valid():
		return {"ok": false, "cost": 0, "distance": 0.0, "range_ly": 0.0, "reason": "No ship"}
	var galaxy := current_galaxy()
	if galaxy == null:
		return {"ok": false, "cost": 0, "distance": 0.0, "range_ly": 0.0, "reason": "The galaxy is out of reach."}
	if target_id < 0 or target_id >= galaxy.systems.size():
		return {"ok": false, "cost": 0, "distance": 0.0, "range_ly": 0.0, "reason": "Unknown system."}
	var st := warp_stats()
	var max_ly := Galaxy.warp_range_ly(int(st["range"]))
	if target_id == system_id:
		return {"ok": false, "cost": 0, "distance": 0.0, "range_ly": max_ly, "reason": "You are already in this system."}
	var dist := galaxy.distance_ly(system_id, target_id)
	var cost := galaxy.fuel_cost(system_id, target_id)
	if int(st["range"]) <= 0:
		return {"ok": false, "cost": cost, "distance": dist, "range_ly": 0.0, "reason": NO_DRIVE_REASON}
	if dist > max_ly + 0.0001:
		return {
			"ok": false, "cost": cost, "distance": dist, "range_ly": max_ly,
			"reason": "Out of range — needs a stronger warp drive (%.1f ly, drive range %d ly)." % [dist, int(max_ly)],
		}
	if int(st["fuel"]) < cost:
		return {
			"ok": false, "cost": cost, "distance": dist, "range_ly": max_ly,
			"reason": "Not enough warp fuel — need %d, have %d." % [cost, int(st["fuel"])],
		}
	return {"ok": true, "cost": cost, "distance": dist, "range_ly": max_ly, "reason": ""}

## Starts a warp jump to `target_id`. Consumes warp fuel, enters WARPING for ~2.2 s (world frozen,
## overlay drawn above everything), rebuilds the system at the midpoint and returns to PILOT.
func begin_warp(target_id: int) -> bool:
	var from_map: bool = state == State.MENU and Game.player_mode == C.PM_GALAXY_MAP
	if state != State.PILOT and not from_map:
		return false
	var chk := can_warp_to(target_id)
	if not bool(chk.get("ok", false)):
		Ev.toast(str(chk.get("reason", "Cannot warp.")), "warn")
		return false
	if not _vessel_valid():
		return false
	var cost := int(chk.get("cost", 1))
	# Close the galaxy map first (ScreenManager unpauses the tree), then pause for the warp itself.
	var ui := Game.ui as ScreenManager
	if ui != null and is_instance_valid(ui) and ui.is_open("galaxy_map"):
		var scr := ui.open("galaxy_map")
		if scr != null:
			ui.close(scr)
	_exit_atmosphere(true)
	_clear_landed_refs()
	if not Game.is_creative():
		vessel.take_cargo("warp_fuel", cost)
	_warp_from = system_id
	_warp_target = target_id
	_warp_cost = cost
	_warp_time = 0.0
	_warp_switched = false
	_write_neutral()
	_warp_paused_tree = true
	get_tree().paused = true
	process_mode = Node.PROCESS_MODE_ALWAYS
	_set_state(State.WARPING)
	Sfx.play("warp")
	var overlay := _warp_overlay()
	if overlay != null:
		var galaxy := current_galaxy()
		var title := "Unknown"
		var faction_id := "none"
		var econ_id := "none"
		if galaxy != null and target_id >= 0 and target_id < galaxy.systems.size():
			var sys := galaxy.system(target_id)
			title = str(sys.get("name", "Unknown")).to_upper()
			faction_id = str(sys.get("faction", "none"))
			econ_id = str(sys.get("economy", "none"))
		var econ_name := str(galaxy.economy_info(econ_id).get("name", econ_id.capitalize())) if galaxy != null else ""
		var subtitle := "%s space  ·  %s" % [Galaxy.faction_display(faction_id), econ_name]
		overlay.begin_warp(WARP_DURATION, title, subtitle)
	return true

func _update_warp(delta: float) -> void:
	_warp_time += delta
	if not _warp_switched and _warp_time >= WARP_DURATION * WARP_MIDPOINT:
		_warp_switched = true
		_warp_midpoint()
		if state != State.WARPING:
			return
	if _warp_time >= WARP_DURATION:
		_finish_warp()

func _warp_midpoint() -> void:
	var target := _warp_target
	var galaxy := current_galaxy()
	if galaxy == null or target < 0 or target >= galaxy.systems.size():
		_abort_warp_and_recover()
		return
	if not _vessel_valid():
		_abort_warp_and_recover()
		return
	var from_id := system_id
	_enter_system_internal(target, Vector2.INF, 0.0)
	Ev.emit("save_request", {"reason": "warp"})
	Ev.emit("warp", {"from": from_id, "to": target})

func _finish_warp() -> void:
	_end_warp_freeze()
	var overlay := _warp_overlay()
	if overlay != null:
		overlay.finish_warp()
	_warp_target = -1
	_warp_time = 0.0
	_warp_switched = false
	if not _vessel_valid():
		if not _recover_vessel():
			_die("ship destroyed")
			return
	_set_state(State.PILOT)
	_write_neutral()

func _abort_warp_and_recover() -> void:
	_end_warp_freeze()
	var overlay := _warp_overlay()
	if overlay != null:
		overlay.finish_warp()
	_warp_target = -1
	_warp_time = 0.0
	_warp_switched = false
	if not _vessel_valid():
		if not _recover_vessel():
			_die("ship destroyed")
			return
	_set_state(State.PILOT)
	_write_neutral()

func _end_warp_freeze() -> void:
	process_mode = Node.PROCESS_MODE_PAUSABLE
	if _warp_paused_tree:
		_warp_paused_tree = false
		if is_inside_tree():
			var tree := get_tree()
			if tree != null:
				tree.paused = false

func _recover_vessel() -> bool:
	var pos := Vector2.ZERO
	var world := Game.world
	if world != null and is_instance_valid(world):
		var spv: Variant = world.get("spawn_point")
		if spv is Vector2:
			pos = spv as Vector2
	var nv := spawn_ship(ExampleDesigns.starter_ship(), pos, 0.0)
	return nv != null
