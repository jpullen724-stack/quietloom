class_name OnFootPlayer
extends Node
## On-foot controller for the player's Character: movement, aiming, guns, reload, melee, gadgets,
## interaction prompts and hacking. Owned by Player; ticks only while Player.state == ON_FOOT and
## the tree is not paused (PauseAim drives the character while pause-and-aim is active/executing).
##
## Public surface used by Player / HUD / PauseAim / tests:
##   character, oxygen, gadgets, selected_gadget, prompt, prompt_alt, aim_override_active
##   on_stand(ch), on_seat(), on_respawn(), forget()
##   aim_world(), aim_local(), aim_dir_local(), set_aim_override_world(p), clear_aim_override()
##   fire_direction(dir_local), select_weapon(id), start_reload(), cancel_reload(), melee()
##   select_gadget(id), cycle_gadget(step), use_gadget()
##   current_interaction(), prompt_text(), hack_state(), is_hacking()
##   helm_stand_spot(interior) [static], find_helm_prop(interior) [static]

const INTERACT_RANGE := 16.0
const RELOAD_TIME := 1.2
const HACK_MOVE_TOLERANCE := 2.5
# --- surface survival tuning ---
const MINE_REACH := 42.0
const MINE_TICK := 0.1
const MINE_POWER_PER_TICK := 0.8
const HARVEST_REACH := 18.0
const BOARD_REACH := 20.0
const LOOT_REACH := 30.0
const LOOT_AUTO_REACH := 14.0
const O2_DRAIN_RATE := 4.0
const O2_REFILL_RATE := 12.0
const HAZARD_DRAIN_RATE := 10.0
# --- EVA / spacewalk tuning ---
const EVA_EXIT_OFFSET := 22.0        # px outward from the exterior hatch centre
const EVA_REENTRY_RANGE := 34.0      # px from the exterior hatch to board again
const EVA_TETHER_RADIUS := 280.0     # safety tether from the ship's centre of mass
const EVA_MOVE_SPEED := 72.0
const EVA_BOOST_SPEED := 112.0
const EVA_ACCEL := 620.0             # snappy suit thrusters; still a little zero-g slide
const EVA_BRAKE := 300.0             # gentle auto-brake when no movement input
const EVA_BRAKE_ACTION := 800.0      # Ctrl / sneak: hard suit-thruster brake
const EVA_O2_DRAIN_RATE := 2.0       # O2 %/s while outside in vacuum
const EVA_VACUUM_DPS := 12.0         # hp/s once suit O2 is empty

var player: Player = null
var character: Character = null

var oxygen: float = 100.0
var gadgets: Dictionary = {"frag": 3, "emp": 3, "smoke": 2, "breach": 2}
var selected_gadget: String = "frag"

# --- surface (outside on a planet) state ---
var hazard_meters: Dictionary = {"thermal": 100.0, "cold": 100.0, "toxic": 100.0, "acid": 100.0, "radiation": 100.0}
var surface_active: bool = false
var surface_planet: Planet = null
var surface_breathable: bool = false
var surface_hazard_type: String = "none"
var surface_hazard_intensity: float = 0.0
var surface_env_label: String = ""
var surface_hazard_name: String = ""
var _hz_warn_type: String = ""
var _hz_warn_stage: int = 0
var _o2_warn_stage: int = 0
var mining_active: bool = false
var mining_progress: float = 0.0
var mining_tile_name: String = ""
var mining_target: Vector2 = Vector2.ZERO
var _mine_acc: float = 0.0
var _mine_tile: Vector2i = Vector2i(-1, -1)
var _surface_drops: Array[Dictionary] = []
var _surface_next_shot: float = -999.0
# --- EVA / spacewalk state (outside the ship in vacuum) ---
var eva_active: bool = false
var eva_vessel: Vessel = null
var eva_hatch: Door = null
var eva_hatch_world: Vector2 = Vector2.ZERO
var eva_outward_local: Vector2 = Vector2.RIGHT
var eva_outward_world: Vector2 = Vector2.RIGHT
var eva_vel: Vector2 = Vector2.ZERO
var _eva_tether: float = EVA_TETHER_RADIUS
var _eva_prev_hatches_enabled: bool = false
var _eva_prev_door_open: bool = false
var _eva_prev_door_locked: bool = false
var _eva_prev_door_had_timer: bool = false
var _eva_prev_door_timer: float = 0.0
# --- base build mode state (on surface) ---
var build_mode: bool = false
var build_part_id: String = "outpost_core"
var build_cursor_override_active: bool = false
var build_cursor_override_world: Vector2 = Vector2.ZERO
var _u_was_down: bool = false

var aim_override_active: bool = false
var aim_override_world: Vector2 = Vector2.ZERO

# --- safe-zone weapons stowed state (friendly stations / safe hubs, see CombatRules) ---
var _stowed_toast_time: float = -999.0

# Weapon reload.
var reload_left: float = 0.0
var reload_total: float = 0.0
var reload_weapon: String = ""

# Interaction / hacking.
var prompt: String = ""
var prompt_alt: String = ""
var _interaction: Dictionary = {}
var _hack_target: Dictionary = {}
var _hack_elapsed: float = 0.0
var _hack_duration: float = 0.0
var _hack_label: String = ""
var _hack_origin: Vector2 = Vector2.ZERO
var _hack_hp: float = 0.0
var _hack_blocked: bool = false      # F must be released after a cancelled-by-damage hack
var _interact_latch: bool = false    # ignore the F press that was used to leave the cockpit

var _touched_vessels: Array[Vessel] = []
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()

func _init() -> void:
	_rng.randomize()

func _ready() -> void:
	Ev.on("creature_died", _on_creature_died)
	Ev.on("character_hurt", _on_character_hurt)

func _exit_tree() -> void:
	Ev.off("creature_died", _on_creature_died)
	Ev.off("character_hurt", _on_character_hurt)
	_stop_mining()

# =============================================================================================
# Static interior helpers
# =============================================================================================

static func find_helm_prop(inter: ShipInterior) -> Dictionary:
	if inter == null:
		return {}
	for p_v: Variant in inter.props:
		if p_v is Dictionary and str((p_v as Dictionary).get("kind", "")) == "prop_helm":
			return p_v as Dictionary
	return {}

## A free walkable tile centre right next to the helm prop (where the player stands when leaving
## the pilot seat and where the seated body sits). Falls back to the largest room's centre.
static func helm_stand_spot(inter: ShipInterior) -> Vector2:
	if inter == null:
		return Vector2.ZERO
	var helm := find_helm_prop(inter)
	if not helm.is_empty():
		var t_v: Variant = helm.get("tile", Vector2i.ZERO)
		if t_v is Vector2i:
			var start: Vector2i = t_v
			var visited: Dictionary = {start: true}
			var queue: Array[Vector2i] = [start]
			var qi := 0
			var dirs: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]
			while qi < queue.size() and qi < 512:
				var cur: Vector2i = queue[qi]
				qi += 1
				for d: Vector2i in dirs:
					var nb: Vector2i = cur + d
					if visited.has(nb):
						continue
					visited[nb] = true
					if not inter.is_walkable(nb):
						continue
					if inter.prop_kind_at(nb) != "":
						continue
					if inter.door_at_tile(nb) != null:
						continue
					return Vector2((float(nb.x) + 0.5) * float(C.ITILE), (float(nb.y) + 0.5) * float(C.ITILE))
	# Fallback: centre of the largest room.
	var best_center := Vector2.ZERO
	var best_count := -1
	for rid_v: Variant in inter.rooms:
		var room: Dictionary = inter.rooms[rid_v]
		var cnt: int = (room.get("tiles", []) as Array).size()
		if cnt > best_count:
			best_count = cnt
			var c_v: Variant = room.get("center", Vector2.ZERO)
			best_center = c_v if c_v is Vector2 else Vector2.ZERO
	return best_center

# =============================================================================================
# Lifecycle (called by Player)
# =============================================================================================

## The player stood up: `ch` is now walking around inside its vessel (or outside on a surface).
func on_stand(ch: Character) -> void:
	_abort_eva()
	character = ch
	_cancel_hack()
	_hack_blocked = false
	_interact_latch = Input.is_action_pressed("interact")
	cancel_reload()
	_stowed_toast_time = -999.0
	_interaction = {}
	prompt = ""
	prompt_alt = ""
	aim_override_active = false
	_clear_surface_state()
	for v: Vessel in _touched_vessels:
		if v != null and is_instance_valid(v):
			v.interior_visible = false
	_touched_vessels.clear()

## The player sat at a helm: keep the Character reference but stop on-foot bookkeeping.
func on_seat() -> void:
	_abort_eva()
	_cancel_hack()
	_hack_blocked = false
	_interact_latch = false
	cancel_reload()
	_stowed_toast_time = -999.0
	_interaction = {}
	prompt = ""
	prompt_alt = ""
	aim_override_active = false
	_clear_surface_state()
	for v: Vessel in _touched_vessels:
		if v != null and is_instance_valid(v):
			v.interior_visible = false
	_touched_vessels.clear()

## Fresh loadout after respawn.
func on_respawn() -> void:
	_abort_eva()
	_cancel_hack()
	cancel_reload()
	release_visibility()
	character = null
	_clear_surface_state()
	reset_loadout()

func forget() -> void:
	_abort_eva()
	_cancel_hack()
	cancel_reload()
	release_visibility()
	character = null
	_clear_surface_state()

func reset_loadout() -> void:
	_abort_eva()
	gadgets = Gadgets.START_COUNTS.duplicate()
	selected_gadget = "frag"
	oxygen = 100.0
	_interaction = {}
	prompt = ""
	prompt_alt = ""
	surface_active = false
	surface_planet = null
	surface_env_label = ""
	mining_active = false
	mining_progress = 0.0
	build_mode = false
	build_cursor_override_active = false
	_u_was_down = false
	_stowed_toast_time = -999.0
	_surface_drops.clear()
	for k: String in hazard_meters.keys():
		hazard_meters[k] = 100.0
	_surface_next_shot = -999.0

func release_visibility() -> void:
	for v: Vessel in _touched_vessels:
		if v != null and is_instance_valid(v):
			v.interior_visible = false
	_touched_vessels.clear()

# =============================================================================================
# Queries
# =============================================================================================

func _char_valid() -> bool:
	return character != null and is_instance_valid(character) and not character.is_queued_for_deletion()

func _vessel() -> Vessel:
	if not _char_valid():
		return null
	var v: Vessel = character.vessel
	if v == null or not is_instance_valid(v):
		return null
	return v

func set_aim_override_world(p: Vector2) -> void:
	aim_override_active = true
	aim_override_world = p

func clear_aim_override() -> void:
	aim_override_active = false

func aim_world() -> Vector2:
	if aim_override_active:
		return aim_override_world
	return Game.world_mouse()

func aim_local() -> Vector2:
	var v := _vessel()
	if v == null:
		return Vector2.ZERO
	return v.to_local(aim_world())

func aim_dir_local() -> Vector2:
	if not _char_valid():
		return Vector2.RIGHT
	var v := _vessel()
	if v == null:
		return Vector2.RIGHT.rotated(character.facing)
	var d: Vector2 = v.to_local(aim_world()) - character.interior_pos
	if d.length_squared() < 0.04:
		return Vector2.RIGHT.rotated(character.facing)
	return d.normalized()

func is_reloading() -> bool:
	return reload_left > 0.0

func reload_progress() -> float:
	if reload_left <= 0.0 or reload_total <= 0.0:
		return 0.0
	return clampf(1.0 - reload_left / reload_total, 0.0, 1.0)

func weapon_id() -> String:
	if _char_valid():
		return character.weapon
	return "pistol"

func weapon_name(id: String = "") -> String:
	var wid := id if id != "" else weapon_id()
	match wid:
		"pistol":
			return "Pistol"
		"smg":
			return "SMG"
		"shotgun":
			return "Shotgun"
		"rifle":
			return "Rifle"
		_:
			return wid.capitalize()

func ammo_count(id: String = "") -> int:
	var wid := id if id != "" else weapon_id()
	if not _char_valid():
		return 0
	return int(character.ammo.get(wid, 0))

func ammo_text() -> String:
	var wid := weapon_id()
	var w: Dictionary = OnFootData.weapon(wid)
	if w.is_empty():
		return "-"
	if not bool(w.get("ammo", true)):
		return "∞"
	return str(ammo_count(wid))

func gadget_count(kind: String) -> int:
	return int(gadgets.get(kind, 0))

func current_interaction() -> Dictionary:
	return _interaction

func prompt_text() -> String:
	return prompt

func is_hacking() -> bool:
	return not _hack_target.is_empty()

func hack_state() -> Dictionary:
	if _hack_target.is_empty():
		return {"active": false, "progress": 0.0, "label": ""}
	var p: float = 0.0
	if _hack_duration > 0.0:
		p = clampf(_hack_elapsed / _hack_duration, 0.0, 1.0)
	return {"active": true, "progress": p, "label": _hack_label}

## True while the player is outside on a planet surface (Character.vessel == null).
func is_surface_outside() -> bool:
	return surface_active and _char_valid() and character.vessel == null

## True while the player is on a zero-g spacewalk outside their own vessel.
func is_eva_outside() -> bool:
	return eva_active and _char_valid() and character.vessel == null

## True while on-foot weapons are stowed because the character is inside a friendly station /
## safe hub (see CombatRules). False on planet surfaces, EVA, hostile/neutral ships, derelicts
## and the player's own ship interior.
func weapons_stowed() -> bool:
	if not _char_valid():
		return false
	return CombatRules.weapons_stowed_for_character(character)

## HUD-facing weapon panel state. When `stowed` is true (inside a friendly station/safe hub)
## the HUD shows the stowed/safe-zone labels instead of the loaded weapon and ammo count.
func weapon_hud_state() -> Dictionary:
	var wid := weapon_id()
	var w: Dictionary = OnFootData.weapon(wid)
	var uses_ammo: bool = not w.is_empty() and bool(w.get("ammo", true))
	if weapons_stowed():
		return {
			"stowed": true,
			"title": CombatRules.STOWED_TITLE,
			"subtitle": CombatRules.STOWED_ZONE_LABEL,
			"status": CombatRules.STOWED_STATUS,
			"ammo_text": CombatRules.STOWED_AMMO_TEXT,
			"weapon_id": wid,
			"weapon_name": weapon_name(wid),
			"uses_ammo": uses_ammo,
			"reloading": false,
			"hacking": false,
		}
	var idx: int = OnFootData.WEAPON_ORDER.find(wid)
	if idx < 0:
		idx = 0
	return {
		"stowed": false,
		"title": weapon_name(wid).to_upper(),
		"subtitle": "WEAPON %d / %d" % [idx + 1, OnFootData.WEAPON_ORDER.size()],
		"status": "",
		"ammo_text": ammo_text(),
		"weapon_id": wid,
		"weapon_name": weapon_name(wid),
		"uses_ammo": uses_ammo,
		"reloading": is_reloading(),
		"reload_progress": reload_progress(),
		"hacking": is_hacking(),
		"hack_label": str(hack_state().get("label", "")).to_upper(),
	}

## Rate-limited toast + soft cue when the player tries to use stowed weapons in a safe zone.
func _stowed_feedback() -> void:
	if Game.time - _stowed_toast_time < CombatRules.STOWED_TOAST_INTERVAL:
		return
	_stowed_toast_time = Game.time
	Ev.toast(CombatRules.STOWED_TOAST, "info")
	Sfx.play("cancel", 0.28)

## Stops an already-executing pause-and-aim shot sequence when the weapons are stowed so a queued
## shot cannot spin on the blocked trigger. PauseAim lives outside this file; queued moves still
## work while stowed.
func _cancel_executing_pause_aim() -> void:
	if player == null or not is_instance_valid(player):
		return
	var pa: PauseAim = player.pause_aim
	if pa != null and is_instance_valid(pa) and pa.executing:
		pa.cancel_all()

## World position of the airlock hatch's exterior face (valid during EVA).
func eva_hatch_world_pos() -> Vector2:
	if eva_vessel != null and is_instance_valid(eva_vessel) and eva_hatch != null:
		return eva_vessel.to_global(eva_hatch.pos)
	return eva_hatch_world

## World position of the tethered vessel's centre of mass (valid during EVA).
func eva_anchor_world() -> Vector2:
	if eva_vessel != null and is_instance_valid(eva_vessel):
		var com_v: Variant = eva_vessel.stats.get("com", null)
		var local: Vector2 = com_v as Vector2 if com_v is Vector2 else Vector2.ZERO
		return eva_vessel.to_global(local)
	return eva_hatch_world

## Suit oxygen capacity including the o2_cap gear upgrade.
func o2_capacity() -> float:
	return Crafting.o2_cap(_inventory())

## Hazard protection capacity including the hazard_cap gear upgrade.
func hazard_capacity() -> float:
	return Crafting.hazard_cap(_inventory())

func hazard_meter(kind: String) -> float:
	return float(hazard_meters.get(kind, 0.0))

## Mining beam HUD state: {active, progress (0..1), name, target}.
func mining_state() -> Dictionary:
	return {"active": mining_active, "progress": mining_progress, "name": mining_tile_name, "target": mining_target}

func surface_drop_count() -> int:
	return _surface_drops.size()

func surface_drops() -> Array[Dictionary]:
	return _surface_drops

# --- survival helpers --------------------------------------------------------------------------

func _inventory() -> Inventory:
	return Inventory.current()

func _fx() -> OnFootFx:
	if player == null or not is_instance_valid(player):
		return null
	if player.has_method("fx_overlay"):
		var fx_v: Variant = player.call("fx_overlay")
		if fx_v is OnFootFx and is_instance_valid(fx_v):
			return fx_v as OnFootFx
	return null

func _surface_planet() -> Planet:
	if not _char_valid() or character.vessel != null:
		return null
	if player == null or not is_instance_valid(player):
		return null
	if not player.has_method("landed_planet"):
		return null
	var pv: Variant = player.call("landed_planet")
	if pv is Planet and is_instance_valid(pv):
		return pv as Planet
	return null

func _end_surface_mode() -> void:
	if not surface_active:
		return
	surface_active = false
	surface_planet = null
	surface_env_label = ""
	build_mode = false
	_u_was_down = false
	_stop_mining()
	var fx := _fx()
	if fx != null:
		fx.clear_surface_fx()
	_surface_drops.clear()

## Stops any surface action (beam, drops, prompts) when the player dies or is seated.
func stop_surface_action() -> void:
	prompt = ""
	prompt_alt = ""
	_end_surface_mode()
	_abort_eva()

func _clear_surface_state() -> void:
	surface_active = false
	surface_planet = null
	surface_env_label = ""
	surface_hazard_name = ""
	_hz_warn_type = ""
	_hz_warn_stage = 0
	_o2_warn_stage = 0
	surface_breathable = false
	surface_hazard_type = "none"
	surface_hazard_intensity = 0.0
	build_mode = false
	build_cursor_override_active = false
	_u_was_down = false
	_stop_mining()
	var fx := _fx()
	if fx != null:
		fx.clear_surface_fx()
	_surface_drops.clear()

func _stop_mining() -> void:
	var was := mining_active
	mining_active = false
	mining_progress = 0.0
	mining_tile_name = ""
	_mine_acc = 0.0
	_mine_tile = Vector2i(-1, -1)
	if was:
		var fx := _fx()
		if fx != null:
			fx.set_beam(false)

## Uses a consumable from the shared bank on the on-foot character. Returns true when consumed.
func use_inventory_item(id: String) -> bool:
	var inv := _inventory()
	if inv == null or inv.count(id) <= 0:
		return false
	if not _char_valid() or not character.alive:
		return false
	match id:
		"medkit":
			if character.hp >= character.max_hp - 0.5:
				return false
			if inv.remove(id, 1) <= 0:
				return false
			character.heal(50.0)
			Ev.toast("Medkit used (+50 HP)", "good")
			return true
		"oxygen_can":
			var cap := o2_capacity()
			if oxygen >= cap - 0.5:
				return false
			if inv.remove(id, 1) <= 0:
				return false
			oxygen = minf(cap, oxygen + 60.0)
			Ev.toast("Oxygen canister used (+60 O2)", "good")
			return true
		"hazard_cell":
			var hcap := hazard_capacity()
			var need := false
			for k_v: Variant in hazard_meters:
				if float(hazard_meters[k_v]) < hcap - 0.5:
					need = true
					break
			if not need:
				return false
			if inv.remove(id, 1) <= 0:
				return false
			for k2_v: Variant in hazard_meters:
				hazard_meters[k2_v] = hcap
			Ev.toast("Hazard cell used (protection recharged)", "good")
			return true
	return false

func _handle_consumable_hotkeys() -> void:
	var slots: Array = Keys.SLOT_ACTIONS
	if slots.size() < 9:
		return
	if Input.is_action_just_pressed(str(slots[6])):
		use_inventory_item("medkit")
	if Input.is_action_just_pressed(str(slots[7])):
		use_inventory_item("oxygen_can")
	if Input.is_action_just_pressed(str(slots[8])):
		use_inventory_item("hazard_cell")

func _on_character_hurt(data: Dictionary) -> void:
	if not _char_valid():
		return
	var cv: Variant = data.get("character", null)
	if not (cv is Character) or cv != character:
		return
	var armor := Crafting.suit_armor(_inventory())
	if armor <= 0.0:
		return
	var amount := float(data.get("amount", 0.0))
	if amount > 0.0 and character.alive:
		character.heal(amount * armor)

# =============================================================================================
# Surface walking / mining / harvesting / looting (Character.vessel == null)
# =============================================================================================

func _tick_surface(delta: float, planet: Planet) -> void:
	if surface_planet != planet or not surface_active:
		_hz_warn_type = ""
		_hz_warn_stage = 0
		_o2_warn_stage = 0
	surface_active = true
	surface_planet = planet
	character.tick(delta)
	if not character.alive:
		_stop_mining()
		prompt = ""
		prompt_alt = ""
		build_mode = false
		return
	_tick_surface_suit(delta, planet)
	if not character.alive:
		_stop_mining()
		return
	# B toggles base build mode on the planet surface (unlocked by the outpost chapter).
	if Input.is_action_just_pressed("builder") and character.can_act():
		if build_mode:
			exit_build_mode()
		else:
			var bases_ok := true
			if Game.has_meta("tutorial"):
				var t_v: Variant = Game.get_meta("tutorial")
				if t_v != null and is_instance_valid(t_v) and (t_v as Object).has_method("feature_unlocked"):
					bases_ok = bool((t_v as Object).call("feature_unlocked", "bases"))
			if bases_ok:
				enter_build_mode()
			else:
				Ev.toast("Outpost building unlocks after the mining outpost chapter.", "info")
				Sfx.play("hack_fail", 0.35)
	# U opens the base panel (palette in build mode, or near any base module).
	var u_down := Input.is_physical_key_pressed(KEY_U)
	if u_down and not _u_was_down:
		_u_was_down = true
		open_base_panel()
	elif not u_down:
		_u_was_down = false
	_ensure_camera_target()
	_update_surface_aim()
	_handle_surface_movement(delta)
	if build_mode:
		prompt = ""
		prompt_alt = ""
		_handle_base_build(delta, planet)
		return
	_handle_surface_combat(delta)
	_tick_surface_drops(delta)
	var tgt := _aim_mine_target(planet)
	_update_surface_interaction(planet, tgt)
	_update_surface_mining(delta, planet, tgt)

# =============================================================================================
# Base building (on surface) + base panel hooks
# =============================================================================================

func _bases() -> BaseManager:
	if Game.has_meta("bases"):
		var mv: Variant = Game.get_meta("bases")
		if mv is BaseManager and is_instance_valid(mv):
			return mv as BaseManager
	if Game.main != null and is_instance_valid(Game.main):
		var bv: Variant = (Game.main as Object).get("bases")
		if bv is BaseManager and is_instance_valid(bv):
			return bv as BaseManager
	return null

func is_build_mode() -> bool:
	return build_mode

func enter_build_mode(part_id: String = "") -> bool:
	if not is_surface_outside() or character == null or not character.alive:
		return false
	if part_id != "" and BaseBuild.has_part(part_id):
		build_part_id = part_id
	build_mode = true
	build_cursor_override_active = false
	prompt = ""
	prompt_alt = ""
	_stop_mining()
	Sfx.play("click", 0.35)
	return true

func exit_build_mode() -> void:
	if not build_mode:
		return
	build_mode = false
	build_cursor_override_active = false
	Sfx.play("cancel", 0.3)

func toggle_build_mode() -> bool:
	if build_mode:
		exit_build_mode()
		return false
	return enter_build_mode()

func set_build_part(part_id: String) -> bool:
	if not BaseBuild.has_part(part_id):
		return false
	build_part_id = part_id
	return true

func cycle_build_part(step: int = 1) -> String:
	var ids := BaseBuild.ids()
	if ids.is_empty():
		return build_part_id
	var idx := ids.find(build_part_id)
	if idx < 0:
		idx = 0
	idx = posmod(idx + step, ids.size())
	build_part_id = ids[idx]
	return build_part_id

func set_build_cursor_override_world(p: Vector2) -> void:
	build_cursor_override_active = true
	build_cursor_override_world = p

func clear_build_cursor_override() -> void:
	build_cursor_override_active = false

func build_cursor_world() -> Vector2:
	if build_cursor_override_active:
		return build_cursor_override_world
	return Game.world_mouse()

## Live build-mode ghost state for HUD and tests:
## {active, part_id, part_name, origin, rect_world, ok, reason, cost_text, base_id, has_base}
func build_state() -> Dictionary:
	var out := {
		"active": build_mode, "part_id": build_part_id, "part_name": BaseBuild.part_name(build_part_id),
		"origin": Vector2i.ZERO, "rect_world": Rect2(), "ok": false, "reason": "",
		"cost_text": BaseBuild.cost_text(BaseBuild.cost_of(build_part_id, Game.is_creative())),
		"base_id": "", "has_base": false,
	}
	if not build_mode:
		return out
	var planet := _surface_planet()
	if planet == null or not _char_valid():
		out["reason"] = "Not on the surface"
		return out
	var cursor := build_cursor_world()
	var tile := BaseBuild.tile_of(planet, cursor)
	var fp := BaseBuild.footprint(build_part_id)
	out["origin"] = tile
	out["rect_world"] = BaseBuild.rect_from_tiles(planet, tile, fp)
	var bm := _bases()
	if bm == null:
		out["reason"] = "Base manager unavailable"
		return out
	var target_base_id := ""
	if build_part_id != "outpost_core":
		var nb := bm.nearest_base_on_planet(planet, BaseBuild.rect_center(planet, tile, fp))
		if nb != null:
			target_base_id = nb.id
	out["base_id"] = target_base_id
	out["has_base"] = target_base_id != ""
	var chk := bm.can_place(target_base_id, build_part_id, tile, planet)
	out["ok"] = bool(chk.get("ok", false))
	out["reason"] = str(chk.get("reason", ""))
	return out

func place_at_build_cursor() -> Dictionary:
	if not build_mode:
		return {"ok": false, "reason": "Not in build mode"}
	var planet := _surface_planet()
	if planet == null or not _char_valid():
		return {"ok": false, "reason": "Not on the surface"}
	var bm := _bases()
	if bm == null:
		return {"ok": false, "reason": "Base manager unavailable"}
	var tile := BaseBuild.tile_of(planet, build_cursor_world())
	var target_base_id := ""
	if build_part_id != "outpost_core":
		var fp := BaseBuild.footprint(build_part_id)
		var nb := bm.nearest_base_on_planet(planet, BaseBuild.rect_center(planet, tile, fp))
		if nb != null:
			target_base_id = nb.id
	var res := bm.place_part(target_base_id, build_part_id, tile, planet)
	if bool(res.get("ok", false)):
		Sfx.play("place", 0.5)
		Ev.emit("base_changed")
	else:
		Sfx.play("error", 0.35)
	return res

func remove_at_build_cursor() -> bool:
	if not build_mode:
		return false
	var planet := _surface_planet()
	if planet == null or not _char_valid():
		return false
	var bm := _bases()
	if bm == null:
		return false
	var hit := bm.module_at_world(planet, build_cursor_world())
	if hit.is_empty():
		return false
	var bv: Variant = hit.get("base", null)
	if not (bv is PlayerBase):
		return false
	var base: PlayerBase = bv as PlayerBase
	var ov: Variant = hit.get("origin", Vector2i.ZERO)
	var origin: Vector2i = ov as Vector2i if ov is Vector2i else Vector2i.ZERO
	var mv: Variant = hit.get("module", {})
	var id := str((mv as Dictionary).get("id", "")) if mv is Dictionary else ""
	var ok := bm.remove_part(base.id, origin)
	if ok:
		Sfx.play("pickup", 0.45)
		if id == "outpost_core":
			Ev.toast("Dismantled outpost (%s returned)" % base.name, "info")
		else:
			Ev.toast("Picked up %s (+50%% materials)" % BaseBuild.part_name(id), "info")
		Ev.emit("base_changed")
	return ok

func _handle_base_build(_delta: float, _planet: Planet) -> void:
	if not build_mode:
		return
	if Input.is_action_just_pressed("gadget"):
		cycle_build_part(1)
		Sfx.play("hover", 0.35)
	if Input.is_action_just_pressed("fire"):
		place_at_build_cursor()
	if Input.is_action_just_pressed("aim"):
		remove_at_build_cursor()

## Opens the "base" screen through the ScreenManager. Near a base (or in build mode) works on
## foot; in build mode with no base nearby it shows the build palette only.
func open_base_panel() -> Node:
	var ui_v: Variant = Game.ui
	if not (ui_v is ScreenManager) or not is_instance_valid(ui_v):
		return null
	var ui := ui_v as ScreenManager
	if not ui.has_screen("base"):
		Ev.toast("Base panel is not available.", "warn")
		return null
	if ui.is_open("base"):
		return ui.top()
	var bm := _bases()
	var base_id := ""
	var planet := _surface_planet()
	if bm != null and planet != null and _char_valid():
		var pos := character.world_pos()
		var near := bm.nearest_base(pos, 60.0)
		if not near.is_empty():
			base_id = str(near.get("id", ""))
		elif build_mode:
			var near2 := bm.nearest_base(pos, 100.0)
			if not near2.is_empty():
				base_id = str(near2.get("id", ""))
	if base_id == "" and not build_mode:
		Ev.toast("No base nearby. Press %s to enter base build mode." % Keys.label("builder"), "warn")
		return null
	var args := {
		"base_id": base_id, "build_mode": build_mode, "selected_part": build_part_id,
		"onfoot": self, "planet": planet, "inventory": Inventory.current(), "manager": bm,
	}
	return ui.open("base", args)

func _tick_surface_suit(delta: float, planet: Planet) -> void:
	var inv := _inventory()
	var o2_max := Crafting.o2_cap(inv)
	var hz_max := Crafting.hazard_cap(inv)
	var pos := character.world_pos()
	var atmo: Dictionary = planet.atmosphere
	var pressure := planet.pressure_at(pos)
	var breathable: bool = bool(atmo.get("breathable", false)) and pressure >= 0.1
	var hz: Dictionary = planet.hazard_at(pos)
	var htype := str(hz.get("type", "none"))
	var hint := float(hz.get("intensity", 0.0))
	if hint < 0.02:
		htype = "none"
		hint = 0.0
	surface_breathable = breathable
	surface_hazard_type = htype
	surface_hazard_intensity = hint
	var hazard_on := htype != "none" and hint > 0.0
	var hazard_name := str(atmo.get("hazard_name", htype.capitalize())) if atmo.has("hazard_name") else htype.capitalize()
	surface_hazard_name = hazard_name if hazard_on else ""
	if Game.is_creative():
		oxygen = o2_max
		for k_v: Variant in hazard_meters:
			hazard_meters[k_v] = hz_max
		surface_env_label = "CREATIVE"
		return
	# Recharge protections that are not currently being drained.
	for k2_v: Variant in hazard_meters:
		var k := str(k2_v)
		if k != htype:
			hazard_meters[k] = minf(hz_max, float(hazard_meters.get(k, 0.0)) + 10.0 * delta)
	if breathable and not hazard_on:
		oxygen = minf(o2_max, oxygen + O2_REFILL_RATE * delta)
	elif not breathable:
		oxygen = maxf(0.0, oxygen - O2_DRAIN_RATE * delta)
	if oxygen <= 0.0:
		character.take_damage(3.0 * delta, "vacuum", null)
		if not character.alive:
			return
	if hazard_on:
		var cur := float(hazard_meters.get(htype, 0.0))
		cur = maxf(0.0, cur - HAZARD_DRAIN_RATE * hint * delta)
		hazard_meters[htype] = cur
		if cur <= 0.0:
			character.take_damage((2.0 + 4.0 * hint) * delta, htype, null)
			if not character.alive:
				return
	if not breathable:
		surface_env_label = "VACUUM  ·  O2 DRAINING" if pressure < 0.1 else "THIN AIR  ·  O2 DRAINING"
	elif hazard_on:
		surface_env_label = "HAZARD  ·  %s" % str(atmo.get("hazard_name", htype)).to_upper()
	else:
		surface_env_label = "BREATHABLE"
		if oxygen < o2_max - 0.5:
			surface_env_label = "BREATHABLE  ·  O2 REFILLING"

	# Clear, actionable suit warnings so a new player always knows what is happening and
	# exactly how to stop it (board the ship with F, then L lifts off to orbit).
	if hazard_on:
		if _hz_warn_type != htype:
			_hz_warn_type = htype
			_hz_warn_stage = 0
			Ev.toast("HAZARD: %s - suit protection is draining. Return to your ship (F) and take off (L)." % hazard_name, "warn")
		var cur_hz := float(hazard_meters.get(htype, 0.0))
		if _hz_warn_stage < 1 and cur_hz <= hz_max * 0.25:
			_hz_warn_stage = 1
			Ev.toast("Suit protection low (%d%%) - get back to your ship now!" % roundi(cur_hz / maxf(hz_max, 1.0) * 100.0), "warn")
		if _hz_warn_stage < 2 and cur_hz <= 0.0:
			_hz_warn_stage = 2
			Ev.toast("Suit protection depleted - %s is hurting you! Board your ship (F) or leave the area." % hazard_name, "bad")
	else:
		_hz_warn_type = ""
		_hz_warn_stage = 0
	if not breathable:
		if _o2_warn_stage == 0:
			_o2_warn_stage = 1
			Ev.toast("No breathable air - suit oxygen is draining. Return to your ship (F) to refill.", "warn")
		if _o2_warn_stage < 2 and oxygen <= o2_max * 0.25:
			_o2_warn_stage = 2
			Ev.toast("Suit oxygen low - use an oxygen can (8) or board your ship!", "bad")
	else:
		_o2_warn_stage = 0

func _update_surface_aim() -> void:
	var pos := character.world_pos()
	var d := aim_world() - pos
	if d.length_squared() > 0.25:
		character.face_local(d.angle())

func _handle_surface_movement(delta: float) -> void:
	if not character.can_act():
		character.vel = Vector2.ZERO
		character.sprinting = false
		return
	var sneak: bool = Input.is_action_pressed("sneak")
	var sprint: bool = Input.is_action_pressed("sprint") and not sneak
	character.sneaking = sneak
	var ix: float = Input.get_axis("move_left", "move_right")
	var iy: float = Input.get_axis("move_up", "move_down")
	var dir := Vector2(ix, iy)
	if dir.length_squared() > 1.0:
		dir = dir.normalized()
	var speed := OnFootData.WALK_SPEED
	if sneak:
		speed = OnFootData.SNEAK_SPEED
	elif sprint:
		speed = OnFootData.SPRINT_SPEED
	var planet := surface_planet
	if planet == null:
		return
	var from := character.world_pos()
	if dir.length_squared() > 0.0001:
		if planet.is_liquid_at(from):
			speed *= 0.45
		var ship: Vessel = player.vessel if (player != null and player.vessel != null and is_instance_valid(player.vessel)) else null
		var to := SurfaceWalk.move(planet, ship, from, dir, speed, delta, character.radius)
		var bm := _bases()
		if bm != null:
			var rects := bm.solid_rects_near(to)
			if not rects.is_empty():
				for _i in 2:
					to = BaseBuild.resolve_rects(to, character.radius, rects)
					to = SurfaceWalk.resolve_terrain(planet, to, character.radius)
					to = SurfaceWalk.clamp_to_disc(planet, to)
		_place_character_world(to)
		character.vel = dir * speed
		character.sprinting = sprint
	else:
		character.vel = Vector2.ZERO
		character.sprinting = false

func _place_character_world(world_pos: Vector2) -> void:
	character.interior_pos = world_pos
	var parent_node := character.get_parent()
	if parent_node is Node2D:
		character.position = (parent_node as Node2D).to_local(world_pos)
	else:
		character.position = world_pos

func _handle_surface_combat(delta: float) -> void:
	if reload_left > 0.0:
		reload_left -= delta
		if reload_left <= 0.0:
			_finish_reload()
	if not character.can_act():
		return
	var n: int = mini(OnFootData.WEAPON_ORDER.size(), Keys.SLOT_ACTIONS.size())
	for i in n:
		if Input.is_action_just_pressed(str(Keys.SLOT_ACTIONS[i])):
			select_weapon(str(OnFootData.WEAPON_ORDER[i]))
	if Input.is_action_just_pressed("reload"):
		start_reload()
	if Input.is_action_just_pressed("melee"):
		surface_melee()
	_handle_consumable_hotkeys()
	var wid: String = character.weapon
	var w: Dictionary = OnFootData.weapon(wid)
	if w.is_empty():
		return
	var automatic: bool = wid == "smg"
	if GuideUI.fire_blocked():
		return
	var want_fire: bool = Input.is_action_pressed("fire") if automatic else Input.is_action_just_pressed("fire")
	if not want_fire or reload_left > 0.0:
		return
	surface_fire(wid, w)

## On-foot gunplay on the planet surface: hitscan rays against nearby creatures.
func surface_fire(wid: String, w: Dictionary) -> bool:
	if not _char_valid() or not character.alive or not character.can_act():
		return false
	if surface_planet == null:
		return false
	if Game.time + 0.00001 < _surface_next_shot:
		return false
	if reload_left > 0.0:
		return false
	var uses_ammo: bool = bool(w.get("ammo", true))
	if uses_ammo and not Game.is_creative() and int(character.ammo.get(wid, 0)) <= 0:
		if not start_reload():
			Sfx.play("error", 0.35)
		return false
	var pos := character.world_pos()
	var aim := aim_world()
	var base_dir := aim - pos
	if base_dir.length_squared() < 0.04:
		base_dir = Vector2.RIGHT.rotated(character.facing)
	base_dir = base_dir.normalized()
	character.face_local(base_dir.angle())
	var wrange: float = float(w.get("range", 260.0))
	var dmg: float = float(w.get("dmg", 0.0)) * Crafting.weapon_damage_mult(_inventory())
	var spread_rad: float = deg_to_rad(float(w.get("spread", 0.0)))
	var pellets: int = maxi(1, int(w.get("pellets", 1)))
	var col_v: Variant = w.get("color", Color(1, 1, 1))
	var col: Color = col_v if col_v is Color else Color(1.0, 1.0, 1.0)
	var planet := surface_planet
	var creatures := planet.get_creatures()
	var muzzle := pos + base_dir * 3.5
	if uses_ammo and not Game.is_creative():
		character.ammo[wid] = maxi(0, int(character.ammo.get(wid, 0)) - 1)
	elif uses_ammo:
		character.ammo[wid] = int(character.ammo.get(wid, 0)) + 1
	character.last_shot_time = Game.time
	_surface_next_shot = Game.time + 1.0 / maxf(float(w.get("rate", 1.0)), 0.001)
	var fx := _fx()
	for _i in pellets:
		var ang := base_dir.angle() + _rng.randf_range(-spread_rad, spread_rad)
		var pdir := Vector2.RIGHT.rotated(ang)
		var max_d := wrange
		var tr: Dictionary = planet.terrain_ray(muzzle, muzzle + pdir * wrange)
		if bool(tr.get("hit", false)):
			var hp_v: Variant = tr.get("pos", null)
			if hp_v is Vector2:
				max_d = minf(wrange, muzzle.distance_to(hp_v as Vector2))
		var best_c: Creature = null
		var best_t := max_d
		for c_v: Variant in creatures:
			if not (c_v is Creature) or not is_instance_valid(c_v):
				continue
			var c: Creature = c_v as Creature
			if not c.alive:
				continue
			var cp := c.get_world_pos()
			var oc := cp - muzzle
			var b := oc.dot(pdir)
			if b < 0.0:
				continue
			var cr := maxf(c.size * 0.6, 6.0)
			var cval := oc.dot(oc) - cr * cr
			var disc := b * b - cval
			if disc < 0.0:
				continue
			var t := b - sqrt(disc)
			if t < 0.0:
				t = 0.0
			if t <= best_t:
				best_t = t
				best_c = c
		var end_p := muzzle + pdir * best_t
		if best_c != null:
			best_c.take_damage(dmg, "kinetic", character)
			Sfx.play_at("hit_flesh", end_p, 0.55)
		if fx != null:
			fx.add_burst(end_p, 3.0, col, "frag", 0.14)
		Ev.emit("fx_tracer", {"from": muzzle, "to": end_p, "color": col})
	Ev.emit("fx_muzzle", {"pos": muzzle, "dir": base_dir, "color": col, "size": float(w.get("muzzle_size", 1.0))})
	Ev.emit("noise", {"vessel": null, "pos": pos, "radius": float(w.get("noise", 90.0)), "kind": "gunshot", "source": character})
	Sfx.play_at(str(w.get("sound", "gunshot")), muzzle, 0.7)
	return true

## On-foot melee on the surface: hits the nearest creature in a 70 degree cone within 16 px.
func surface_melee() -> Creature:
	if not _char_valid() or not character.alive or not character.can_act():
		return null
	if surface_planet == null:
		return null
	var pos := character.world_pos()
	var fdir := Vector2.RIGHT.rotated(character.facing)
	var best_c: Creature = null
	var best_d := 16.0 + 0.0001
	for c_v: Variant in surface_planet.get_creatures():
		if not (c_v is Creature) or not is_instance_valid(c_v):
			continue
		var c: Creature = c_v as Creature
		if not c.alive:
			continue
		var to_c := c.get_world_pos() - pos
		var d := to_c.length()
		if d > 16.0 + c.size * 0.4 or d >= best_d:
			continue
		if d > 0.0001 and absf(fdir.angle_to(to_c)) > deg_to_rad(40.0):
			continue
		best_d = d
		best_c = c
	if best_c == null:
		return null
	best_c.take_damage(30.0 * Crafting.melee_power_mult(_inventory()), "melee", character)
	Sfx.play_at("melee", best_c.get_world_pos(), 0.7)
	return best_c

func _aim_mine_target(planet: Planet) -> Dictionary:
	var out := {
		"valid": false, "world": Vector2.ZERO, "tile": Vector2i(-1, -1), "name": "",
		"progress": 0.0, "color": Color(1.0, 0.78, 0.42),
	}
	if not _char_valid() or not character.alive or planet == null:
		return out
	var pos := character.world_pos()
	var aim := aim_world()
	var dist := aim.distance_to(pos)
	if dist > MINE_REACH or dist < 2.0:
		return out
	if not planet.contains_world(aim):
		return out
	var tid := planet.tile_at(aim)
	if tid <= 0:
		return out
	var flags := TileWorld.flags_of(tid)
	if (flags & C.T_LIQUID) != 0:
		return out
	var def := DB.tile(tid)
	var hard := int(def.get("hard", 0))
	if hard <= 0:
		return out
	var wt := planet.world_to_tile(aim)
	out["valid"] = true
	out["tile"] = wt
	out["world"] = planet.tile_to_world(wt.x, wt.y)
	out["name"] = str(def.get("name", "Rock"))
	out["progress"] = clampf(planet.world.mine_progress(wt.x, wt.y) / float(hard), 0.0, 1.0)
	var cv: Variant = def.get("color", null)
	if cv is Array and (cv as Array).size() >= 3:
		var ca: Array = cv as Array
		out["color"] = Color(float(ca[0]), float(ca[1]), float(ca[2])).lightened(0.15)
	return out

func _update_surface_mining(delta: float, planet: Planet, tgt: Dictionary) -> void:
	var want := Input.is_action_pressed("aim") and character.can_act() and bool(tgt.get("valid", false))
	if not want:
		_stop_mining()
		return
	var fx := _fx()
	var tile_w: Vector2 = tgt.get("world", Vector2.ZERO)
	var wt: Vector2i = tgt.get("tile", Vector2i(-1, -1))
	var tid := planet.tile_at(tile_w)
	var def := DB.tile(tid)
	var hard := maxi(1, int(def.get("hard", 1)))
	var col: Color = tgt.get("color", Color(1.0, 0.78, 0.42))
	mining_active = true
	mining_tile_name = str(tgt.get("name", "Rock"))
	mining_target = tile_w
	mining_progress = clampf(planet.world.mine_progress(wt.x, wt.y) / float(hard), 0.0, 1.0)
	if wt != _mine_tile:
		_mine_tile = wt
		_mine_acc = 0.0
	var from := character.world_pos() + Vector2.RIGHT.rotated(character.facing) * 4.0
	if fx != null:
		fx.set_beam(true, from, tile_w, col, mining_progress)
	_mine_acc += delta
	var guard := 0
	while _mine_acc >= MINE_TICK and guard < 4:
		guard += 1
		_mine_acc -= MINE_TICK
		var mult := Crafting.mining_mult(_inventory())
		var res: Dictionary = planet.mine_tile(tile_w, MINE_POWER_PER_TICK * mult)
		if bool(res.get("broken", false)):
			var drop := str(res.get("drop", ""))
			var broken_tid := int(res.get("tile", 0))
			var bdef := DB.tile(broken_tid)
			var bcolor := Color(1.0, 0.86, 0.6)
			var bcv: Variant = bdef.get("color", null)
			if bcv is Array and (bcv as Array).size() >= 3:
				var ba: Array = bcv as Array
				bcolor = Color(float(ba[0]), float(ba[1]), float(ba[2])).lightened(0.25)
			if drop != "":
				# One mined tile always yields enough to run a refine recipe (which takes 2 units),
				# so the tutorial's first mining trip can immediately be refined.
				var amount := maxi(2, 1 + (1 if int(bdef.get("hard", 1)) >= 4 else 0))
				var inv := _inventory()
				if inv != null:
					inv.add(drop, amount)
				var rname := str(DB.res(drop).get("name", drop))
				var msg := "+%d %s" % [amount, rname]
				Ev.toast(msg, "good")
				if fx != null:
					fx.float_text(tile_w, msg, Color(1.0, 0.94, 0.72))
			if fx != null:
				fx.spark(tile_w, bcolor, 12)
			Sfx.play_at("hit_rock", tile_w, 0.85, 1.08)
			_stop_mining()
			break
		mining_progress = clampf(float(res.get("progress", 0.0)), 0.0, 1.0)
		if fx != null:
			fx.set_beam(true, from, tile_w, col, mining_progress)
			fx.spark(tile_w, col, 2)
		Sfx.play_at("hit_rock", tile_w, 0.3, 1.0 + 0.08 * float(guard))

func _update_surface_interaction(planet: Planet, tgt: Dictionary) -> void:
	prompt = ""
	prompt_alt = ""
	var pos := character.world_pos()
	var ship: Vessel = player.vessel if (player != null and player.vessel != null and is_instance_valid(player.vessel)) else null
	var near_ship := ship != null and not ship.is_queued_for_deletion() and SurfaceWalk.dist_to_ship(ship, pos) <= BOARD_REACH
	var plant: Dictionary = {}
	if planet.flora != null:
		plant = planet.flora.nearest_plant(pos, HARVEST_REACH)
	var drop_i := _nearest_drop(pos, LOOT_REACH)
	var key := Keys.label("interact")
	if near_ship:
		prompt = "%s: Board ship" % key
	elif not plant.is_empty():
		prompt = "%s: Harvest %s" % [key, str(plant.get("species", "plant"))]
	elif drop_i >= 0:
		prompt = "%s: Collect %s" % [key, _drop_label(_surface_drops[drop_i])]
	var mine_hint := ""
	if bool(tgt.get("valid", false)):
		mine_hint = "%s: Mine %s" % [Keys.label("aim"), str(tgt.get("name", "Rock"))]
		if prompt == "":
			prompt = mine_hint
		else:
			prompt_alt = mine_hint
	var bm := _bases()
	if bm != null:
		var near_base := bm.nearest_base(pos, 60.0)
		if not near_base.is_empty():
			var base_hint := "U: Base panel  ·  %s: Build" % Keys.label("builder")
			if prompt == "":
				prompt = base_hint
			elif prompt_alt == "":
				prompt_alt = base_hint
	var down := Input.is_action_pressed("interact")
	if not down:
		_interact_latch = false
	if GuideUI.interact_blocked():
		_interact_latch = true
	else:
		var just := Input.is_action_just_pressed("interact") and not _interact_latch
		if just and character.can_act():
			if near_ship:
				if player != null and player.has_method("board_surface_ship"):
					player.call("board_surface_ship")
			elif not plant.is_empty():
				_harvest_surface_plant(planet, pos)
			elif drop_i >= 0:
				_collect_drop(drop_i)

func _harvest_surface_plant(planet: Planet, pos: Vector2) -> void:
	var res: Dictionary = planet.flora.harvest(pos)
	var items_v: Variant = res.get("items", {})
	var items: Dictionary = items_v if items_v is Dictionary else {}
	var hazard := str(res.get("hazard", ""))
	var ppos_v: Variant = res.get("pos", pos)
	var ppos: Vector2 = ppos_v if ppos_v is Vector2 else pos
	if items.is_empty():
		Ev.toast("Nothing harvested from the plant.", "info")
		Sfx.play_at("pickup", ppos, 0.35)
	else:
		var inv := _inventory()
		var bonus := Crafting.harvest_bonus(inv)
		var parts: Array[String] = []
		for k_v: Variant in items:
			var rid := str(k_v)
			var base_n := int(items[k_v])
			if base_n <= 0:
				continue
			var n := base_n + bonus
			if inv != null:
				inv.add(rid, n)
			var rname := str(DB.res(rid).get("name", rid))
			parts.append("+%d %s" % [n, rname])
		if not parts.is_empty():
			var msg := ", ".join(parts)
			Ev.toast(msg, "good")
			var fx := _fx()
			if fx != null:
				fx.float_text(ppos, msg, Color(0.75, 0.96, 0.65))
				fx.spark(ppos, Color(0.6, 0.92, 0.55), 8)
		Sfx.play_at("pickup", ppos, 0.7)
	if hazard == "thorns":
		character.take_damage(5.0, "melee", null)
		Ev.toast("Thorns pricked you.", "warn")
	elif hazard == "toxic":
		var cap_h := hazard_capacity()
		hazard_meters["toxic"] = maxf(0.0, float(hazard_meters.get("toxic", cap_h)) - 20.0)
		Ev.toast("Toxic sap burns your suit!", "warn")

func _drop_label(d: Dictionary) -> String:
	var items: Dictionary = d.get("items", {})
	if items.is_empty():
		return "loot"
	var keys: Array = items.keys()
	keys.sort()
	var rid := str(keys[0])
	if items.size() == 1:
		return "%dx %s" % [int(items[rid]), str(DB.res(rid).get("name", rid))]
	return "%s +%d more" % [str(DB.res(rid).get("name", rid)), items.size() - 1]

func _nearest_drop(pos: Vector2, max_dist: float) -> int:
	var best := -1
	var best_d := max_dist * max_dist
	for i in _surface_drops.size():
		var d: Dictionary = _surface_drops[i]
		var dp: Vector2 = d.get("pos", Vector2.ZERO)
		var d2 := dp.distance_squared_to(pos)
		if d2 <= best_d:
			best_d = d2
			best = i
	return best

func _tick_surface_drops(delta: float) -> void:
	if _surface_drops.is_empty():
		return
	var pos := character.world_pos()
	var i := _surface_drops.size() - 1
	while i >= 0:
		var d: Dictionary = _surface_drops[i]
		d["age"] = float(d.get("age", 0.0)) + delta
		if d.get("planet", null) != surface_planet:
			_remove_drop_at(i)
		else:
			var dp: Vector2 = d.get("pos", Vector2.ZERO)
			if dp.distance_squared_to(pos) <= LOOT_AUTO_REACH * LOOT_AUTO_REACH:
				_collect_drop(i)
		i -= 1

func _collect_drop(index: int) -> void:
	if index < 0 or index >= _surface_drops.size():
		return
	var d: Dictionary = _surface_drops[index]
	var items: Dictionary = d.get("items", {})
	var pos: Vector2 = d.get("pos", Vector2.ZERO)
	var inv := _inventory()
	var parts: Array[String] = []
	for k_v: Variant in items:
		var rid := str(k_v)
		var n := int(items[k_v])
		if n <= 0:
			continue
		if inv != null:
			inv.add(rid, n)
		parts.append("+%d %s" % [n, str(DB.res(rid).get("name", rid))])
	if not parts.is_empty():
		var msg := ", ".join(parts)
		Ev.toast(msg, "good")
		var fx := _fx()
		if fx != null:
			fx.float_text(pos, msg, Color(1.0, 0.94, 0.72))
	Sfx.play_at("pickup", pos, 0.7)
	_remove_drop_at(index)

func _remove_drop_at(index: int) -> void:
	if index < 0 or index >= _surface_drops.size():
		return
	var d: Dictionary = _surface_drops[index]
	var fx := _fx()
	if fx != null and d.has("marker"):
		fx.remove_marker(int(d["marker"]))
	_surface_drops.remove_at(index)

func _on_creature_died(data: Dictionary) -> void:
	if player == null or not is_instance_valid(player) or player.state != Player.State.ON_FOOT:
		return
	if not _char_valid() or character.vessel != null:
		return
	var planet := _surface_planet()
	if planet == null:
		return
	var dp: Variant = data.get("planet", null)
	if dp != null and dp != planet:
		return
	var pos_v: Variant = data.get("pos", null)
	var loot_v: Variant = data.get("loot", null)
	if not (pos_v is Vector2) or not (loot_v is Dictionary):
		return
	var loot: Dictionary = loot_v
	if loot.is_empty():
		return
	var items: Dictionary = {}
	for k_v: Variant in loot:
		var rid := str(k_v)
		var n := int(loot[k_v])
		if n > 0 and not DB.res(rid).is_empty():
			items[rid] = n
	if items.is_empty():
		return
	var drop_pos := _nearest_walkable_near(planet, pos_v as Vector2)
	var marker := -1
	var fx := _fx()
	if fx != null:
		var col := Color(1.0, 0.86, 0.45)
		var keys: Array = items.keys()
		keys.sort()
		var cdef := DB.res(str(keys[0]))
		var cv: Variant = cdef.get("color", null)
		if cv is Array and (cv as Array).size() >= 3:
			var ca: Array = cv as Array
			col = Color(float(ca[0]), float(ca[1]), float(ca[2])).lightened(0.2)
		marker = fx.add_marker(drop_pos, col)
	var rec := {"pos": drop_pos, "items": items, "age": 0.0, "planet": planet}
	if marker >= 0:
		rec["marker"] = marker
	_surface_drops.append(rec)

func _nearest_walkable_near(planet: Planet, pos: Vector2) -> Vector2:
	if planet.is_walkable_at(pos):
		return pos
	for ring in range(1, 5):
		for i in 8:
			var ang := float(i) * TAU / 8.0
			var cand := pos + Vector2(cos(ang), sin(ang)) * float(ring) * 8.0
			if planet.is_walkable_at(cand):
				return cand
	return pos

# =============================================================================================
# EVA / spacewalk (outside the ship's own exterior airlock hatch, in vacuum)
# =============================================================================================

func _clear_eva_fields() -> void:
	eva_active = false
	eva_vessel = null
	eva_hatch = null
	eva_hatch_world = Vector2.ZERO
	eva_outward_local = Vector2.RIGHT
	eva_outward_world = Vector2.RIGHT
	eva_vel = Vector2.ZERO
	_eva_tether = EVA_TETHER_RADIUS
	_eva_prev_hatches_enabled = false
	_eva_prev_door_open = false
	_eva_prev_door_locked = false
	_eva_prev_door_had_timer = false
	_eva_prev_door_timer = 0.0

## Restores the airlock hatch/interior flags saved when the spacewalk began.
func _restore_eva_hatch() -> void:
	var v := eva_vessel
	var h := eva_hatch
	if v == null or not is_instance_valid(v) or v.is_queued_for_deletion() or h == null:
		return
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return
	if inter.doors.has(h):
		h.locked = _eva_prev_door_locked
		if not _eva_prev_door_open and h.open and not h.broken:
			inter._force_close_door(h, true)
		if _eva_prev_door_had_timer:
			inter._auto_timers[h.id] = _eva_prev_door_timer
		else:
			inter._auto_timers.erase(h.id)
	inter.hatches_enabled = _eva_prev_hatches_enabled

## Clears EVA state (restoring the hatch when possible) without moving the Character.
func _abort_eva(restore_hatch: bool = true) -> void:
	if restore_hatch and (eva_vessel != null or eva_hatch != null):
		_restore_eva_hatch()
	_clear_eva_fields()

func _player_is_landed() -> bool:
	if player == null or not is_instance_valid(player):
		return false
	var raw: Variant = player.get("_landed_planet")
	if raw != null and is_instance_valid(raw) and raw is Node2D:
		var lv: Variant = player.get("_landed_vessel")
		if lv == null or lv == _vessel() or lv == player.get("vessel"):
			return true
	return false

func _is_exterior_hatch(dr: Door) -> bool:
	if dr == null or dr.kind != "hatch" or dr.tiles.is_empty():
		return false
	return (dr.room_b < 0 and dr.room_a >= 0) or (dr.room_a < 0 and dr.room_b >= 0)

## Vessel-local outward normal of an exterior hatch (away from its interior room).
func _exterior_normal_local(inter: ShipInterior, dr: Door) -> Vector2:
	if inter == null or dr == null or dr.tiles.is_empty():
		return Vector2.RIGHT
	inter.is_walkable(dr.tiles[0])  # ensure the interior grid is fresh for tile_room_id lookups
	var perp := Vector2(0.0, 1.0) if dr.horizontal else Vector2(1.0, 0.0)
	var inside_room: int = dr.room_a if dr.room_a >= 0 else dr.room_b
	if inside_room >= 0:
		for t_v: Variant in dr.tiles:
			if not (t_v is Vector2i):
				continue
			var t: Vector2i = t_v
			for sgn: float in [1.0, -1.0]:
				var probe := Vector2i(roundi(float(t.x) + perp.x * sgn), roundi(float(t.y) + perp.y * sgn))
				if inter.tile_room_id(probe) == inside_room:
					return -perp * sgn
		# Fallback: compare the doorway position with the interior room bounds.
		if inter.rooms.has(inside_room):
			var b_v: Variant = (inter.rooms[inside_room] as Dictionary).get("bounds", Rect2i())
			if b_v is Rect2i:
				var b: Rect2i = b_v
				var cx := (float(b.position.x) + float(b.size.x) * 0.5) * float(C.ITILE)
				var cy := (float(b.position.y) + float(b.size.y) * 0.5) * float(C.ITILE)
				if dr.horizontal:
					return Vector2(0.0, 1.0 if dr.pos.y >= cy else -1.0)
				return Vector2(1.0 if dr.pos.x >= cx else -1.0, 0.0)
	return Vector2(0.0, 1.0)

func _find_near_exterior_hatch(inter: ShipInterior, pos: Vector2) -> Door:
	var best: Door = null
	var best_d := INTERACT_RANGE + 0.0001
	for dr: Door in inter.doors:
		if not _is_exterior_hatch(dr):
			continue
		var d := Hacking.door_dist(dr, pos)
		if d <= INTERACT_RANGE and d < best_d:
			best_d = d
			best = dr
	return best

func _neutralize_vessel_for_eva(v: Vessel) -> void:
	if v == null or not is_instance_valid(v):
		return
	# Direct property changes only: keep freeze state / dock links / leased-vessel rules intact.
	var c: Dictionary = v.control
	c["thrust"] = Vector2.ZERO
	c["turn"] = 0.0
	c["fire"] = {}
	c["boost"] = false
	c["brake"] = false
	v.linear_velocity = Vector2.ZERO
	v.angular_velocity = 0.0

## Leaves the ship through its exterior airlock hatch: Character is reparented to Game.world
## just outside the hatch while the ship is held still and the hatch stays open.
func start_eva_exit(door: Door = null) -> bool:
	if eva_active:
		return false
	if not _char_valid() or not character.alive or not character.can_act():
		return false
	if player == null or not is_instance_valid(player):
		return false
	var v := _vessel()
	if v == null or v.design == null or v.is_queued_for_deletion():
		return false
	var own_v: Variant = player.vessel
	if not (own_v is Vessel) or own_v != v:
		return false
	if _player_is_landed():
		return false
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return false
	var hatch: Door = door
	if hatch == null or not inter.doors.has(hatch) or not _is_exterior_hatch(hatch):
		hatch = _find_near_exterior_hatch(inter, character.interior_pos)
	if hatch == null or not inter.doors.has(hatch) or not _is_exterior_hatch(hatch):
		return false
	if Hacking.door_dist(hatch, character.interior_pos) > INTERACT_RANGE + 0.5:
		return false
	var outward_local := _exterior_normal_local(inter, hatch)
	eva_vessel = v
	eva_hatch = hatch
	eva_outward_local = outward_local
	eva_outward_world = v.global_transform.basis_xform(outward_local).normalized()
	eva_hatch_world = v.to_global(hatch.pos)
	_neutralize_vessel_for_eva(v)
	# Enable/open the hatch and hold it open for the whole spacewalk (the auto-close timer would
	# otherwise seal the airlock 0.8 s after we step outside).
	_eva_prev_hatches_enabled = inter.hatches_enabled
	_eva_prev_door_open = hatch.open
	_eva_prev_door_locked = hatch.locked
	_eva_prev_door_had_timer = inter._auto_timers.has(hatch.id)
	_eva_prev_door_timer = float(inter._auto_timers.get(hatch.id, 0.0))
	inter.hatches_enabled = true
	if not hatch.broken:
		hatch.locked = false
	if not hatch.open:
		inter._force_open_door(hatch, true)
	if not hatch.broken:
		hatch.locked = true
	inter._auto_timers.erase(hatch.id)
	# Hide the cutaway interiors while outside; _update_visibility() restores them on re-entry.
	for hv: Vessel in _touched_vessels:
		if hv != null and is_instance_valid(hv):
			hv.interior_visible = false
	_touched_vessels.clear()
	v.interior_visible = false
	# Reparent the Character to the open world just outside the hatch.
	var exit_world := eva_hatch_world + eva_outward_world * EVA_EXIT_OFFSET
	character.set_vessel(null, exit_world)
	character.visible = true
	character.sneaking = false
	character.sprinting = false
	character.vel = Vector2.ZERO
	character.facing = eva_outward_world.angle()
	character.queue_redraw()
	_place_character_world(exit_world)
	eva_vel = Vector2.ZERO
	var anchor := eva_anchor_world()
	_eva_tether = maxf(EVA_TETHER_RADIUS, anchor.distance_to(exit_world) + 80.0)
	eva_active = true
	_interaction = {}
	prompt = ""
	prompt_alt = ""
	_interact_latch = true
	_cancel_hack()
	cancel_reload()
	_end_surface_mode()
	_o2_warn_stage = 0
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_target(character, Player.ON_FOOT_CAMERA_RADIUS)
	Ev.toast("Airlock open - spacewalk engaged. Float back to the hatch and press %s to re-enter." % Keys.label("interact"), "info")
	return true

func _tile_centre(t: Vector2i) -> Vector2:
	return Vector2((float(t.x) + 0.5) * float(C.ITILE), (float(t.y) + 0.5) * float(C.ITILE))

func _eva_tile_ok(inter: ShipInterior, t: Vector2i, rid: int) -> bool:
	if not inter.is_walkable(t):
		return false
	if inter.prop_kind_at(t) != "":
		return false
	if inter.door_at_tile(t) != null:
		return false
	if rid >= 0 and inter.tile_room_id(t) != rid:
		return false
	return true

## Nearest walkable, prop-free floor tile of the hatch's airlock room, searched BFS outward from
## the door tiles (falls back to the closest free floor tile anywhere in the ship).
func _reentry_spot(inter: ShipInterior, hatch: Door) -> Vector2:
	if inter == null:
		return Vector2.INF
	var door_pos := hatch.pos if hatch != null else Vector2.ZERO
	var rid := -1
	if hatch != null:
		rid = hatch.room_a if hatch.room_a >= 0 else hatch.room_b
	var dirs: Array[Vector2i] = [Vector2i(1, 0), Vector2i(0, 1), Vector2i(-1, 0), Vector2i(0, -1)]
	var visited: Dictionary = {}
	var seeds: Array[Vector2i] = []
	if hatch != null:
		for t_v: Variant in hatch.tiles:
			if not (t_v is Vector2i):
				continue
			var t: Vector2i = t_v
			for d: Vector2i in dirs:
				var nb := t + d
				if visited.has(nb) or not _eva_tile_ok(inter, nb, rid):
					continue
				visited[nb] = true
				seeds.append(nb)
	if seeds.is_empty() and rid >= 0 and inter.rooms.has(rid):
		var tiles_v: Variant = (inter.rooms[rid] as Dictionary).get("tiles", [])
		if tiles_v is Array:
			for tv: Variant in tiles_v:
				if not (tv is Vector2i):
					continue
				var tt: Vector2i = tv
				if visited.has(tt) or not _eva_tile_ok(inter, tt, rid):
					continue
				visited[tt] = true
				seeds.append(tt)
	# Deterministic order: closest to the hatch first, tie-break by y then x.
	for i in range(seeds.size()):
		var bi := i
		for j in range(i + 1, seeds.size()):
			var da := _tile_centre(seeds[j]).distance_squared_to(door_pos)
			var db := _tile_centre(seeds[bi]).distance_squared_to(door_pos)
			if da < db - 1e-6 or (absf(da - db) <= 1e-6 and (seeds[j].y < seeds[bi].y or (seeds[j].y == seeds[bi].y and seeds[j].x < seeds[bi].x))):
				bi = j
		if bi != i:
			var tmp := seeds[i]
			seeds[i] = seeds[bi]
			seeds[bi] = tmp
	var queue: Array[Vector2i] = []
	queue.append_array(seeds)
	var qi := 0
	while qi < queue.size() and qi < 4096:
		var cur: Vector2i = queue[qi]
		qi += 1
		if _eva_tile_ok(inter, cur, rid):
			return _tile_centre(cur)
		for d2: Vector2i in dirs:
			var nb2 := cur + d2
			if visited.has(nb2) or not _eva_tile_ok(inter, nb2, rid):
				continue
			visited[nb2] = true
			queue.append(nb2)
	# Last resort: nearest free floor tile anywhere in the ship.
	var best := Vector2.INF
	var best_d := INF
	for rid_v: Variant in inter.rooms:
		var room: Dictionary = inter.rooms[rid_v]
		for tv2: Variant in (room.get("tiles", []) as Array):
			if not (tv2 is Vector2i):
				continue
			var t2: Vector2i = tv2
			if inter.prop_kind_at(t2) != "" or inter.door_at_tile(t2) != null or not inter.is_walkable(t2):
				continue
			var c := _tile_centre(t2)
			var dd := c.distance_squared_to(door_pos)
			if dd < best_d:
				best_d = dd
				best = c
	return best

## Boards the ship again from EVA: Character is reparented into the airlock interior on a safe
## walkable tile; hatches/interiors/camera are restored and Player stays ON_FOOT.
func enter_eva_ship() -> bool:
	if not eva_active:
		return false
	if not _char_valid() or not character.alive:
		return false
	var v := eva_vessel
	if v == null or not is_instance_valid(v) or v.is_queued_for_deletion():
		return false
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return false
	var spot := _reentry_spot(inter, eva_hatch)
	if not spot.is_finite():
		return false
	var face_angle := eva_outward_local.angle()
	_restore_eva_hatch()
	_clear_eva_fields()
	character.set_vessel(v, spot)
	character.interior_pos = spot
	character.position = spot
	character.vel = Vector2.ZERO
	character.sneaking = false
	character.sprinting = false
	character.visible = true
	character.face_local(face_angle)
	character.tick_eva_anim(false, 0.0)
	character.queue_redraw()
	_interaction = {}
	prompt = ""
	prompt_alt = ""
	_interact_latch = true
	_o2_warn_stage = 0
	_update_visibility()
	_ensure_camera_target()
	var cam := Game.camera as CameraRig
	if cam != null and is_instance_valid(cam):
		cam.set_target(character, Player.ON_FOOT_CAMERA_RADIUS)
	Ev.toast("Airlock sealed - back aboard.", "good")
	return true

func _tick_eva_suit(delta: float) -> void:
	var o2_max: float = maxf(o2_capacity(), 1.0)
	if Game.is_creative():
		oxygen = o2_max
		return
	oxygen = maxf(0.0, oxygen - EVA_O2_DRAIN_RATE * delta)
	if oxygen <= 0.0:
		character.take_damage(EVA_VACUUM_DPS * delta, "vacuum", null)
		if not character.alive:
			return
	if _o2_warn_stage == 0:
		_o2_warn_stage = 1
		Ev.toast("Spacewalk: suit oxygen draining. Return to the airlock hatch and press %s." % Keys.label("interact"), "warn")
	if _o2_warn_stage < 2 and oxygen <= o2_max * 0.25:
		_o2_warn_stage = 2
		Ev.toast("Suit oxygen low (%d%%) - re-enter the ship now!" % roundi(oxygen / o2_max * 100.0), "bad")
	if _o2_warn_stage < 3 and oxygen <= 0.0:
		_o2_warn_stage = 3
		Ev.toast("Suit oxygen depleted - vacuum is hurting you! Get back to the airlock!", "bad")

func _tick_eva_movement(delta: float) -> void:
	var ix: float = 0.0
	var iy: float = 0.0
	var can := character.can_act()
	if can:
		ix = Input.get_axis("move_left", "move_right")
		iy = Input.get_axis("move_up", "move_down")
	var dir := Vector2(ix, iy)
	if dir.length_squared() > 1.0:
		dir = dir.normalized()
	var boosting: bool = can and Input.is_action_pressed("sprint")
	var braking: bool = can and Input.is_action_pressed("sneak")
	var speed: float = EVA_BOOST_SPEED if boosting else EVA_MOVE_SPEED
	if not can or braking:
		eva_vel = eva_vel.move_toward(Vector2.ZERO, EVA_BRAKE_ACTION * delta)
	elif dir.length_squared() > 0.0001:
		eva_vel = eva_vel.move_toward(dir * speed, EVA_ACCEL * delta)
	else:
		eva_vel = eva_vel.move_toward(Vector2.ZERO, EVA_BRAKE * delta)
	var pos := character.world_pos()
	pos += eva_vel * delta
	if eva_vessel != null and is_instance_valid(eva_vessel):
		var anchor := eva_anchor_world()
		var off := pos - anchor
		var dist := off.length()
		if dist > _eva_tether and dist > 0.0001:
			var n := off / dist
			pos = anchor + n * _eva_tether
			var vn := eva_vel.dot(n)
			if vn > 0.0:
				eva_vel -= n * vn
	_place_character_world(pos)
	character.vel = eva_vel
	character.sneaking = false
	var moving: bool = eva_vel.length() > 2.0 or dir.length_squared() > 0.0001
	character.sprinting = boosting and moving
	character.tick_eva_anim(moving, delta)
	# Face the cursor, or the drift direction when the cursor sits on top of the character.
	var to_aim := aim_world() - pos
	if to_aim.length_squared() > 9.0:
		character.face_local(to_aim.angle())
	elif eva_vel.length_squared() > 1.0:
		character.face_local(eva_vel.angle())

func _tick_eva_interaction() -> void:
	var near := false
	if eva_vessel != null and is_instance_valid(eva_vessel):
		near = character.world_pos().distance_to(eva_hatch_world_pos()) <= EVA_REENTRY_RANGE
	if near:
		prompt = "%s: Re-enter ship" % Keys.label("interact")
	else:
		prompt = ""
	prompt_alt = ""
	var down: bool = Input.is_action_pressed("interact")
	if not down:
		_interact_latch = false
	if GuideUI.interact_blocked():
		_interact_latch = true
		return
	var just: bool = Input.is_action_just_pressed("interact") and not _interact_latch
	if near and just and character.can_act():
		enter_eva_ship()

## Keeps the tethered vessel drift-free for the whole spacewalk (frozen/docked vessels are left
## alone so dock links and leased/frozen rules stay untouched).
func _hold_eva_vessel() -> void:
	var v := eva_vessel
	if v == null or not is_instance_valid(v) or v.is_queued_for_deletion():
		return
	if v.freeze:
		return
	_neutralize_vessel_for_eva(v)

func _tick_eva(delta: float) -> void:
	_end_surface_mode()
	_interaction = {}
	prompt = ""
	prompt_alt = ""
	character.tick(delta)
	if not character.alive:
		return
	_tick_eva_suit(delta)
	if not character.alive or not eva_active:
		return
	_hold_eva_vessel()
	_ensure_camera_target()
	_tick_eva_movement(delta)
	_tick_eva_interaction()

# =============================================================================================
# Per-tick simulation
# =============================================================================================

func _physics_process(delta: float) -> void:
	if player == null or not is_instance_valid(player):
		return
	if player.state != Player.State.ON_FOOT:
		return
	if not _char_valid():
		return
	if not character.alive:
		_cancel_hack()
		cancel_reload()
		_interaction = {}
		prompt = ""
		prompt_alt = ""
		_stop_mining()
		if eva_active:
			_abort_eva()
		return
	# Standing inside a docked ship: U cannot release clamps from the cabin; tell the player how.
	if Input.is_action_just_pressed("undock") and player != null and is_instance_valid(player):
		var docked_v: Vessel = player.vessel
		if docked_v != null and is_instance_valid(docked_v) and character.vessel == docked_v and Boarding.is_docked(docked_v):
			Ev.toast("Sit at the helm (F), then press U to undock.", "info")
	var pa: PauseAim = player.pause_aim
	if pa != null and (pa.active or pa.executing):
		return
	if eva_active:
		_tick_eva(delta)
		return
	var planet := _surface_planet()
	if planet != null:
		_tick_surface(delta, planet)
		return
	_end_surface_mode()
	_tick_oxygen(delta)
	character.tick(delta)
	if not character.alive:
		return
	_update_visibility()
	_ensure_camera_target()
	_update_aim()
	_handle_movement(delta)
	_handle_weapons(delta)
	_scan_interaction()
	_handle_interaction(delta)

func _tick_oxygen(delta: float) -> void:
	if Game.is_creative():
		oxygen = o2_capacity()
		return
	var env: Dictionary = character.environment()
	var vacuum: bool = float(env.get("pressure", 1.0)) < 0.1
	if vacuum:
		oxygen = maxf(0.0, oxygen - 5.0 * delta)
		if oxygen <= 0.0:
			character.take_damage(12.0 * delta, "vacuum", null)
	else:
		oxygen = minf(o2_capacity(), oxygen + 20.0 * delta)

func _update_aim() -> void:
	var v := _vessel()
	if v == null:
		return
	var d: Vector2 = v.to_local(aim_world()) - character.interior_pos
	if d.length_squared() > 0.25:
		character.face_local(d.angle())

## Keeps the camera on the character even after a dock-door transfer reparents the body (which
## briefly removes it from the tree and makes CameraRig drop its target).
func _ensure_camera_target() -> void:
	var cam := Game.camera as CameraRig
	if cam == null or not is_instance_valid(cam):
		return
	if cam.get_target() != character:
		cam.set_target(character, Player.ON_FOOT_CAMERA_RADIUS)

## Immediately refreshes interior visibility + seen rooms for the vessel the character is in and
## every vessel docked to it (called when stepping out of the cockpit).
func update_visibility_now() -> void:
	_update_visibility()

func _update_visibility() -> void:
	var cur := _vessel()
	if cur == null:
		return
	var want: Array[Vessel] = Boarding.linked_vessels(cur, true)
	for v: Vessel in _touched_vessels:
		if v != null and is_instance_valid(v) and not want.has(v):
			v.interior_visible = false
	_touched_vessels.clear()
	var ch_world: Vector2 = character.world_pos()
	for v2: Vessel in want:
		if v2 == null or not is_instance_valid(v2) or v2.is_queued_for_deletion():
			continue
		v2.interior_visible = true
		_touched_vessels.append(v2)
		_update_vision_for(v2, ch_world)

func _update_vision_for(v: Vessel, ch_world: Vector2) -> void:
	if v.design == null:
		return
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return
	var vr: Dictionary = inter.visible_rooms
	vr.clear()
	var my_local: Vector2 = v.to_local(ch_world)
	var my_room: int = int(inter.room_at(my_local))
	for rid_v: Variant in inter.rooms:
		var rid: int = int(rid_v)
		if rid == my_room:
			vr[rid] = true
			continue
		var room: Dictionary = inter.rooms[rid_v]
		var c_v: Variant = room.get("center", Vector2.ZERO)
		var c: Vector2 = c_v if c_v is Vector2 else Vector2.ZERO
		var seen: bool = inter.line_of_sight(my_local, c)
		if not seen:
			for off: Vector2 in [Vector2(8.0, 0.0), Vector2(-8.0, 0.0), Vector2(0.0, 8.0), Vector2(0.0, -8.0)]:
				var sp: Vector2 = c + off
				var t := Vector2i(floori(sp.x / float(C.ITILE)), floori(sp.y / float(C.ITILE)))
				if inter.is_walkable(t) and inter.line_of_sight(my_local, sp):
					seen = true
					break
		if seen:
			vr[rid] = true
	inter.sync_seen()

func _handle_movement(delta: float) -> void:
	var v := _vessel()
	if v == null:
		return
	var sneak: bool = Input.is_action_pressed("sneak")
	var sprint: bool = Input.is_action_pressed("sprint") and not sneak
	character.sneaking = sneak
	var ix: float = Input.get_axis("move_left", "move_right")
	var iy: float = Input.get_axis("move_up", "move_down")
	var dir_world := Vector2(ix, iy)
	if dir_world.length_squared() > 1.0:
		dir_world = dir_world.normalized()
	var dir_local: Vector2 = dir_world.rotated(-v.global_rotation)
	var speed := OnFootData.WALK_SPEED
	if sneak:
		speed = OnFootData.SNEAK_SPEED
	elif sprint:
		speed = OnFootData.SPRINT_SPEED
	var moving: bool = dir_local.length_squared() > 0.0001 and character.can_act()
	character.sprinting = sprint and moving
	if moving:
		character.move_local(dir_local, speed, delta)
	else:
		character.move_local(Vector2.ZERO, 0.0, delta)

func _handle_weapons(delta: float) -> void:
	var stowed: bool = weapons_stowed()
	if stowed:
		# Entering a safe zone with a reload in progress cancels it (never finishes later for free).
		if reload_left > 0.0:
			cancel_reload()
	elif reload_left > 0.0:
		reload_left -= delta
		if reload_left <= 0.0:
			_finish_reload()
	# Switch weapons with the binding slots 1..4 (holstering only: switching never fires).
	var n: int = mini(OnFootData.WEAPON_ORDER.size(), Keys.SLOT_ACTIONS.size())
	for i in n:
		if Input.is_action_just_pressed(str(Keys.SLOT_ACTIONS[i])):
			select_weapon(str(OnFootData.WEAPON_ORDER[i]))
	if stowed:
		_handle_consumable_hotkeys()
		if Input.is_action_just_pressed("aim"):
			cycle_gadget(1)
		var automatic: bool = character.weapon == "smg"
		var trigger: bool = Input.is_action_pressed("fire") if automatic else Input.is_action_just_pressed("fire")
		if trigger or Input.is_action_just_pressed("reload") or Input.is_action_just_pressed("melee") or Input.is_action_just_pressed("gadget"):
			_stowed_feedback()
		return
	if Input.is_action_just_pressed("reload"):
		start_reload()
	if Input.is_action_just_pressed("melee"):
		melee()
	if Input.is_action_just_pressed("gadget"):
		use_gadget()
	if Input.is_action_just_pressed("aim"):
		cycle_gadget(1)
	_handle_consumable_hotkeys()
	var wid: String = character.weapon
	var w: Dictionary = OnFootData.weapon(wid)
	if w.is_empty():
		return
	var automatic: bool = wid == "smg"
	if GuideUI.fire_blocked():
		return
	var want_fire: bool = Input.is_action_pressed("fire") if automatic else Input.is_action_just_pressed("fire")
	if not want_fire:
		return
	if reload_left > 0.0:
		return
	var res: Dictionary = fire_direction(aim_dir_local())
	if bool(res.get("fired", false)):
		return
	var uses_ammo: bool = bool(w.get("ammo", true))
	if uses_ammo and not Game.is_creative() and int(character.ammo.get(wid, 0)) <= 0:
		if Input.is_action_just_pressed("fire") or automatic:
			if not start_reload():
				Sfx.play("error", 0.35)

## Fires the current weapon along `dir_local` (vessel-local). Returns Character.fire_weapon's result.
func fire_direction(dir_local: Vector2) -> Dictionary:
	if player == null or player.state != Player.State.ON_FOOT:
		return {"fired": false}
	if not _char_valid() or not character.alive:
		return {"fired": false}
	if weapons_stowed():
		_stowed_feedback()
		_cancel_executing_pause_aim()
		return {"fired": false, "blocked": "stowed"}
	if reload_left > 0.0:
		return {"fired": false}
	if not character.can_act():
		return {"fired": false}
	var res: Dictionary = character.fire_weapon(dir_local)
	if bool(res.get("fired", false)):
		if Game.is_creative():
			var w: Dictionary = OnFootData.weapon(character.weapon)
			if bool(w.get("ammo", true)):
				character.ammo[character.weapon] = int(character.ammo.get(character.weapon, 0)) + 1
		# Gear weapon_damage bonus: apply the extra share of the hit to the character that was hit.
		var mult := Crafting.weapon_damage_mult(_inventory())
		var tgt_v: Variant = res.get("target", null)
		if mult > 1.0 and str(res.get("hit_kind", "")) == "character" and tgt_v is Character and is_instance_valid(tgt_v):
			var tgt := tgt_v as Character
			if tgt.alive and tgt != character:
				var base_dmg := float(OnFootData.weapon(character.weapon).get("dmg", 0.0))
				tgt.take_damage(base_dmg * (mult - 1.0), "kinetic", character)
	return res

func select_weapon(id: String) -> bool:
	if not OnFootData.has_weapon(id):
		return false
	if not _char_valid():
		return false
	if character.weapon == id:
		return false
	character.weapon = id
	if reload_left > 0.0:
		cancel_reload()
	return true

## Starts a 1.2 s reload when the current weapon uses ammo and is not already full.
func start_reload() -> bool:
	if not _char_valid() or not character.alive:
		return false
	if weapons_stowed():
		return false
	if reload_left > 0.0:
		return false
	var wid: String = character.weapon
	var w: Dictionary = OnFootData.weapon(wid)
	if w.is_empty() or not bool(w.get("ammo", true)):
		return false
	var full: int = int(OnFootData.START_AMMO.get(wid, 0))
	if full <= 0:
		return false
	if int(character.ammo.get(wid, 0)) >= full:
		return false
	reload_weapon = wid
	reload_total = RELOAD_TIME
	reload_left = RELOAD_TIME
	Sfx.play_at("click", character.world_pos(), 0.5)
	return true

func cancel_reload() -> void:
	reload_left = 0.0
	reload_total = 0.0
	reload_weapon = ""

func _finish_reload() -> void:
	var wid := reload_weapon
	reload_left = 0.0
	reload_total = 0.0
	reload_weapon = ""
	if wid == "" or not _char_valid() or not character.alive:
		return
	if character.weapon != wid:
		return
	var full: int = int(OnFootData.START_AMMO.get(wid, 0))
	if full > 0:
		character.ammo[wid] = maxi(int(character.ammo.get(wid, 0)), full)

func melee() -> Character:
	if not _char_valid() or not character.alive:
		return null
	if weapons_stowed():
		_stowed_feedback()
		return null
	var tgt := character.melee_attack()
	var mult := Crafting.melee_power_mult(_inventory())
	if tgt != null and is_instance_valid(tgt) and mult > 1.0 and tgt.alive and tgt.can_act():
		tgt.take_damage(30.0 * (mult - 1.0), "melee", character)
	return tgt

# --- gadgets -----------------------------------------------------------------------------------

func select_gadget(kind: String) -> bool:
	if not Gadgets.GADGET_ORDER.has(kind):
		return false
	if selected_gadget == kind:
		return false
	selected_gadget = kind
	Sfx.play("hover", 0.4)
	return true

func cycle_gadget(step: int = 1) -> String:
	var order: Array[String] = Gadgets.GADGET_ORDER
	var idx: int = order.find(selected_gadget)
	if idx < 0:
		idx = 0
	idx = posmod(idx + step, order.size())
	selected_gadget = order[idx]
	Sfx.play("hover", 0.4)
	return selected_gadget

func use_gadget() -> bool:
	if not _char_valid() or not character.alive or not character.can_act():
		return false
	if weapons_stowed():
		_stowed_feedback()
		return false
	var kind: String = selected_gadget
	var count: int = int(gadgets.get(kind, 0))
	if count <= 0:
		Sfx.play("error", 0.45)
		Ev.toast("%s out of charges" % str(Gadgets.NAMES.get(kind, kind)), "warn")
		return false
	var v := _vessel()
	if v == null:
		return false
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return false
	var gm: Gadgets = player.gadgets if (player != null and is_instance_valid(player)) else null
	if gm == null:
		return false
	if kind == "breach":
		var room: int = int(inter.room_at(character.interior_pos))
		if not gm.place_breach(v, character, character.interior_pos, aim_dir_local(), room):
			Sfx.play("error", 0.45)
			Ev.toast("No wall or door in reach", "warn")
			return false
		gadgets[kind] = count - 1
		return true
	var to_aim: Vector2 = aim_local() - character.interior_pos
	var dist: float = clampf(to_aim.length(), 0.0, Gadgets.THROW_RANGE)
	var dir: Vector2 = to_aim.normalized() if to_aim.length_squared() > 0.04 else aim_dir_local()
	if dist < 8.0:
		dir = aim_dir_local()
		dist = 24.0
	if not gm.throw_grenade(kind, v, character, character.interior_pos, dir, dist):
		return false
	gadgets[kind] = count - 1
	return true

# --- interaction / hacking ---------------------------------------------------------------------

func _scan_interaction() -> void:
	_interaction = {}
	prompt = ""
	prompt_alt = ""
	var v := _vessel()
	if v == null or not character.alive:
		return
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return
	var pos: Vector2 = character.interior_pos
	var key: String = Keys.label("interact")
	var best: Dictionary = {}
	var best_d := INF
	# Props in reach.
	var own: Variant = player.vessel if (player != null and is_instance_valid(player)) else null
	var prop: Dictionary = inter.prop_near(pos, INTERACT_RANGE)
	if not prop.is_empty():
		var d: float = Hacking.point_rect_dist(pos, Hacking.prop_rect(prop))
		if d <= INTERACT_RANGE:
			var t: Dictionary = Hacking.classify_prop(prop, v, own, key)
			if not t.is_empty():
				t["dist"] = d
				best = t
				best_d = d
	# Doors in reach (only aboard ships that are not yours).
	var door: Door = inter.door_near(pos, INTERACT_RANGE)
	if door != null:
		var d2: float = Hacking.door_dist(door, pos)
		if d2 <= INTERACT_RANGE and d2 < best_d:
			var t2: Dictionary = Hacking.classify_door(door, key, v, own)
			if not t2.is_empty():
				t2["dist"] = d2
				best = t2
				best_d = d2
	# Own ship's exterior airlock hatch: step out for a spacewalk while in space (not landed).
	if own is Vessel and own == v and not _player_is_landed():
		var hatch := _find_near_exterior_hatch(inter, pos)
		if hatch != null:
			var dh := Hacking.door_dist(hatch, pos)
			if dh <= INTERACT_RANGE and dh < best_d:
				best = {
					"type": "eva_exit",
					"prompt": "%s: Exit to spacewalk" % key,
					"hold": false, "duration": 0.0, "door": hatch, "dist": dh,
				}
				best_d = dh
	# Hired crew aboard your ship: walking up and pressing F talks to them.
	if Game.has_meta("ship_crew"):
		var sc_v: Variant = Game.get_meta("ship_crew")
		if sc_v is ShipCrew and is_instance_valid(sc_v) and (own == null or v == own or v.team == C.TEAM_PLAYER):
			var cm: Dictionary = (sc_v as ShipCrew).crew_near(inter, pos, INTERACT_RANGE + 5.0)
			if not cm.is_empty():
				var cp_v: Variant = cm.get("pos", null)
				if cp_v is Vector2:
					var dc: float = (cp_v as Vector2).distance_to(pos)
					if dc <= best_d:
						best = {
							"type": "crew",
							"prompt": "%s: Talk to %s (%s)" % [key, str(cm.get("name", "Crew")), str(cm.get("title", "Crew"))],
							"hold": false, "duration": 0.0, "role": str(cm.get("role", "")), "dist": dc,
						}
						best_d = dc
	_interaction = best
	prompt = str(best.get("prompt", ""))
	if _hack_target.is_empty():
		return
	# Drop an in-progress hack whose target vanished or changed.
	if not _same_target(_hack_target, _interaction) or not _target_valid(_hack_target):
		_cancel_hack()

func _handle_interaction(delta: float) -> void:
	var key_down: bool = Input.is_action_pressed("interact")
	if not key_down:
		_hack_blocked = false
		_interact_latch = false
	if GuideUI.interact_blocked():
		# The guide UI just consumed this F press to dismiss a call or the intro card.
		_interact_latch = true
		_cancel_hack()
		return
	var t: Dictionary = _interaction
	if t.is_empty():
		_cancel_hack()
		return
	var typ := str(t.get("type", ""))
	var key_just: bool = Input.is_action_just_pressed("interact") and not _interact_latch
	if typ == "eva_exit":
		_cancel_hack()
		if key_just:
			var dv: Variant = t.get("door", null)
			if dv is Door:
				start_eva_exit(dv as Door)
			else:
				start_eva_exit(null)
		return
	if typ == "sit":
		_cancel_hack()
		if key_just and player != null and is_instance_valid(player):
			player.sit_at_helm()
		return
	if typ == "crew":
		_cancel_hack()
		if key_just and Game.has_meta("ship_crew"):
			var sc_v2: Variant = Game.get_meta("ship_crew")
			if sc_v2 is ShipCrew and is_instance_valid(sc_v2):
				(sc_v2 as ShipCrew).talk_to(str(t.get("role", "")))
		return
	if bool(t.get("hold", false)):
		if not key_down:
			_cancel_hack()
			return
		if _hack_blocked or _interact_latch:
			return
		if _hack_target.is_empty() or not _same_target(_hack_target, t):
			_cancel_hack()
			_begin_hack(t)
		_tick_hack(delta)
	else:
		# Press-start timed action (crate): runs to completion without holding.
		if key_just and not _hack_blocked and _hack_target.is_empty():
			_begin_hack(t)
		if _hack_target.is_empty():
			return
		if not _same_target(_hack_target, t):
			_cancel_hack()
			return
		_tick_hack(delta)

func _begin_hack(t: Dictionary) -> void:
	_hack_target = t.duplicate()
	_hack_elapsed = 0.0
	_hack_duration = maxf(float(t.get("duration", 1.0)), 0.01)
	_hack_label = str(t.get("label", t.get("prompt", "")))
	_hack_origin = character.interior_pos
	_hack_hp = character.hp

func _cancel_hack() -> void:
	_hack_target = {}
	_hack_elapsed = 0.0
	_hack_duration = 0.0
	_hack_label = ""

func _tick_hack(delta: float) -> void:
	if not _char_valid() or not character.alive:
		_cancel_hack()
		return
	if character.hp < _hack_hp - 0.001:
		_cancel_hack()
		_hack_blocked = true
		Sfx.play_at("hack_fail", character.world_pos(), 0.5)
		return
	if not character.can_act():
		_cancel_hack()
		return
	if character.interior_pos.distance_to(_hack_origin) > HACK_MOVE_TOLERANCE:
		_cancel_hack()
		return
	if not _target_valid(_hack_target):
		_cancel_hack()
		return
	_hack_elapsed += delta
	if _hack_elapsed >= _hack_duration:
		var t: Dictionary = _hack_target
		_cancel_hack()
		var v := _vessel()
		if v != null:
			var gm: Gadgets = player.gadgets if (player != null and is_instance_valid(player)) else null
			Hacking.apply(t, v, character, gm)

func _target_valid(t: Dictionary) -> bool:
	if t.is_empty():
		return false
	var v := _vessel()
	if v == null or v.design == null:
		return false
	var inter: ShipInterior = v.get_interior()
	if inter == null:
		return false
	var typ := str(t.get("type", ""))
	match typ:
		"door":
			var door_v: Variant = t.get("door", null)
			if door_v == null or not (door_v is Object) or not is_instance_valid(door_v):
				return false
			return inter.doors.has(door_v) and not bool(door_v.get("broken"))
		"crate":
			var prop_v: Variant = t.get("prop", null)
			if not (prop_v is Dictionary):
				return false
			var prop: Dictionary = prop_v
			return not bool(prop.get("looted", false)) and inter.props.has(prop)
		"reactor", "turret", "claim", "sabotage":
			var prop2_v: Variant = t.get("prop", null)
			if not (prop2_v is Dictionary):
				return false
			return inter.props.has(prop2_v)
		_:
			return false

func _same_target(a: Dictionary, b: Dictionary) -> bool:
	if a.is_empty() or b.is_empty():
		return false
	if str(a.get("type", "")) != str(b.get("type", "")):
		return false
	var typ := str(a.get("type", ""))
	if typ == "door":
		return a.get("door", null) == b.get("door", null)
	return is_same(a.get("prop", null), b.get("prop", null))
