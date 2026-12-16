class_name Inventory
extends RefCounted
## Shared survival bank: resource quantities, credits, blueprint unlocks and gear upgrade levels.
## Save provider registered with Save.register(self, "inventory"). Credits are authoritative here:
## Discoveries pays its first-scan / story rewards through a credits_provider wired to
## on_credit_reward(delta, reason). One active Inventory can be registered as the weak "active"
## reference so the Vessel cargo hook can add the cargo_cap gear bonus without touching core code.

const SAVE_KEY := "inventory"
const SAVE_VERSION := 1
const DEFAULT_UNLOCK_COST_MULT := 25
const MIN_UNLOCK_COST := 50
const HAZARD_TYPES: Array[String] = ["thermal", "cold", "toxic", "acid", "radiation"]

static var _active_ref: WeakRef = null

var bank: Dictionary = {}             # resource id -> qty (int > 0)
var credits: int = 0
var unlocked: Dictionary = {}         # part id -> true
var gear_levels: Dictionary = {}      # upgrade id -> level
var last_safe_station: String = ""

func _init(p_register_save: bool = true) -> void:
	_apply_default_unlocks()
	if p_register_save:
		Save.register(self, SAVE_KEY)

func _apply_default_unlocks() -> void:
	unlocked.clear()
	var parts_v: Variant = DB.table("parts")
	if not (parts_v is Dictionary):
		return
	for id_v: Variant in (parts_v as Dictionary):
		var def_v: Variant = (parts_v as Dictionary)[id_v]
		if def_v is Dictionary:
			unlocked[str(id_v)] = int((def_v as Dictionary).get("tier", 1)) <= 1

# --- active registry ---------------------------------------------------------------------------

## Registers the inventory used by the player's ship cargo hook (Vessel.cargo_cap).
static func set_active(inv: Inventory) -> void:
	_active_ref = weakref(inv) if inv != null else null

static func clear_active(inv: Inventory) -> void:
	if inv == null or _active_ref == null:
		return
	if _active_ref.get_ref() == inv:
		_active_ref = null

static func active() -> Inventory:
	if _active_ref == null:
		return null
	var v: Variant = _active_ref.get_ref()
	if v is Inventory:
		return v as Inventory
	return null

## The active inventory, or the one stored by main.gd on Game as metadata.
static func current() -> Inventory:
	var a := active()
	if a != null:
		return a
	var meta_v: Variant = null
	if Game.has_meta("inventory"):
		meta_v = Game.get_meta("inventory")
	if meta_v is Inventory:
		return meta_v as Inventory
	return null

## Cargo capacity bonus for the player's vessel from the cargo_cap upgrade (0 when none active).
static func player_cargo_bonus() -> int:
	var inv := active()
	if inv == null:
		return 0
	return inv.cargo_bonus()

# --- bank operations ---------------------------------------------------------------------------

## Adds n of resource id. Unknown ids and n <= 0 are ignored; returns the amount added.
func add(id: String, n: int) -> int:
	if id == "" or n <= 0:
		return 0
	if not DB.resources.has(id):
		return 0
	bank[id] = int(bank.get(id, 0)) + n
	return n

func count(id: String) -> int:
	var q := int(bank.get(id, 0))
	return q if q > 0 else 0

## Removes up to n of resource id; returns how many were removed. Never goes negative.
func remove(id: String, n: int) -> int:
	if id == "" or n <= 0:
		return 0
	var have := count(id)
	if have <= 0:
		return 0
	var got := mini(n, have)
	if got >= have:
		bank.erase(id)
	else:
		bank[id] = have - got
	return got

## Cost is {resource id: qty, optional "credits": amount}. Empty/invalid entries are ignored.
func can_afford(cost: Dictionary) -> bool:
	for k_v: Variant in cost:
		var key := str(k_v)
		var need_v: Variant = cost[k_v]
		if typeof(need_v) != TYPE_INT and typeof(need_v) != TYPE_FLOAT:
			return false
		var need := int(need_v)
		if need <= 0:
			continue
		if key == "credits":
			if credits < need:
				return false
		elif count(key) < need:
			return false
	return true

## All-or-nothing spend.
func spend(cost: Dictionary) -> bool:
	if not can_afford(cost):
		return false
	for k_v: Variant in cost:
		var key := str(k_v)
		var need := maxi(0, int(cost[k_v]))
		if need <= 0:
			continue
		if key == "credits":
			credits = maxi(0, credits - need)
		else:
			remove(key, need)
	return true

func refund(cost: Dictionary) -> void:
	for k_v: Variant in cost:
		var key := str(k_v)
		var qty_v: Variant = cost[k_v]
		if typeof(qty_v) != TYPE_INT and typeof(qty_v) != TYPE_FLOAT:
			continue
		var qty := int(qty_v)
		if qty <= 0:
			continue
		if key == "credits":
			add_credits(qty)
		else:
			add(key, qty)

func can_afford_credits(n: int) -> bool:
	return n <= 0 or credits >= n

func spend_credits(n: int) -> bool:
	if n <= 0:
		return true
	if credits < n:
		return false
	credits -= n
	return true

func add_credits(n: int) -> void:
	if n == 0:
		return
	credits = maxi(0, credits + n)

## Credits provider callback for Discoveries.set_credits_provider (delta, reason).
func on_credit_reward(delta: int, _reason: String = "") -> void:
	add_credits(delta)

## Bank value at base resource values plus wallet credits.
func total_value() -> int:
	var total := 0
	for k_v: Variant in bank:
		var id := str(k_v)
		var qty := int(bank[k_v])
		if qty <= 0:
			continue
		if not DB.resources.has(id):
			continue
		total += int(DB.res(id).get("value", 0)) * qty
	return total + credits

# --- blueprints --------------------------------------------------------------------------------

static func upgrade_table() -> Dictionary:
	var t: Variant = DB.table("upgrades")
	if not (t is Dictionary):
		return {}
	var out: Dictionary = {}
	for k_v: Variant in (t as Dictionary):
		var key := str(k_v)
		if key.begins_with("_"):
			continue
		var rec_v: Variant = (t as Dictionary)[k_v]
		if rec_v is Dictionary and (rec_v as Dictionary).has("effect"):
			out[key] = rec_v
	return out

static func unlock_cost_mult() -> int:
	var t: Variant = DB.table("upgrades")
	if t is Dictionary:
		var m_v: Variant = (t as Dictionary).get("_unlock_cost_mult", null)
		if m_v is int or m_v is float:
			return maxi(1, int(m_v))
	return DEFAULT_UNLOCK_COST_MULT

## Credit cost to unlock a part blueprint: 25x the base resource value of the part's cost.
func unlock_cost(part_id: String) -> int:
	if not DB.parts.has(part_id):
		return 0
	var def: Dictionary = DB.part(part_id)
	if def.is_empty():
		return 0
	var cost_v: Variant = def.get("cost", {})
	var base := 0
	if cost_v is Dictionary:
		for r_v: Variant in (cost_v as Dictionary):
			var rid := str(r_v)
			var qty := int((cost_v as Dictionary)[r_v])
			base += int(DB.res(rid).get("value", 0)) * maxi(0, qty)
	if base <= 0:
		base = 10
	return maxi(MIN_UNLOCK_COST, base * unlock_cost_mult())

func available(part_id: String) -> bool:
	if Game.is_creative():
		return true
	return bool(unlocked.get(part_id, false))

## Unlocks a blueprint blueprint for credits. False when unknown, already unlocked or too poor.
func unlock_blueprint(part_id: String) -> bool:
	if part_id == "" or not DB.parts.has(part_id):
		return false
	if bool(unlocked.get(part_id, false)):
		return false
	if Game.is_creative():
		unlocked[part_id] = true
		return true
	var cost := unlock_cost(part_id)
	if not spend_credits(cost):
		return false
	unlocked[part_id] = true
	Ev.emit("blueprint_unlocked", {"part_id": part_id, "cost": cost})
	return true

# --- gear --------------------------------------------------------------------------------------

func gear_level(id: String) -> int:
	var lv := int(gear_levels.get(id, 0))
	if lv < 0:
		return 0
	var info: Dictionary = upgrade_table().get(id, {})
	if info.is_empty():
		return 0
	return mini(lv, int(info.get("max_level", 0)))

func set_gear_level(id: String, level: int) -> void:
	var info: Dictionary = upgrade_table().get(id, {})
	if info.is_empty():
		return
	var lv := clampi(level, 0, int(info.get("max_level", 0)))
	if lv <= 0:
		gear_levels.erase(id)
	else:
		gear_levels[id] = lv

## Sum of per_level * level over every upgrade with the given effect.
func effect_total(effect: String) -> float:
	var total := 0.0
	var tbl := upgrade_table()
	for id_v: Variant in tbl:
		var info: Dictionary = tbl[id_v]
		if str(info.get("effect", "")) != effect:
			continue
		var lv := gear_level(str(id_v))
		if lv > 0:
			total += float(info.get("per_level", 0.0)) * float(lv)
	return total

func mining_power_mult() -> float:
	return 1.0 + effect_total("mining_power")

func harvest_bonus() -> int:
	return int(round(effect_total("harvest_bonus")))

func o2_capacity() -> float:
	return 100.0 + effect_total("o2_cap")

func hazard_capacity() -> float:
	return 100.0 + effect_total("hazard_cap")

func weapon_damage_mult() -> float:
	return 1.0 + effect_total("weapon_damage")

func melee_power_mult() -> float:
	return 1.0 + effect_total("melee_power")

func cargo_bonus() -> int:
	return int(round(effect_total("cargo_cap")))

func suit_armor() -> float:
	return clampf(effect_total("suit_armor"), 0.0, 0.75)

# --- cargo transfer ----------------------------------------------------------------------------

## Moves every known resource from a vessel's cargo hold into the bank. Returns what was stored.
## Unknown resource ids stay on the vessel (never lost).
func transfer_cargo(vessel: Vessel) -> Dictionary:
	var moved: Dictionary = {}
	if vessel == null or not is_instance_valid(vessel):
		return moved
	var keys: Array = vessel.cargo.keys()
	for k_v: Variant in keys:
		var id := str(k_v)
		var qty := int(vessel.cargo.get(k_v, 0))
		if qty <= 0 or DB.res(id).is_empty():
			continue
		var stored := add(id, qty)
		if stored > 0:
			vessel.take_cargo(id, stored)
			moved[id] = int(moved.get(id, 0)) + stored
	return moved

## Ev "docked" handler: station docks automatically store the player's ship cargo in the bank.
func on_docked(data: Dictionary) -> void:
	var target_v: Variant = data.get("target", null)
	var vessel_v: Variant = data.get("vessel", null)
	if not (target_v is Vessel) or not (vessel_v is Vessel):
		return
	var target := target_v as Vessel
	var vessel := vessel_v as Vessel
	if not is_station(target):
		return
	var pv: Variant = Game.player
	if pv != null and is_instance_valid(pv):
		var own_v: Variant = (pv as Object).get("vessel")
		if own_v != null and own_v != vessel:
			return
	# Auto-store ordinary cargo, but keep warp fuel aboard the ship: the galaxy map and warp
	# drive read warp_fuel from ship cargo, so banking it on the first station dock would leave
	# the player unable to jump. Any warp fuel already in the station bank is loaded back aboard
	# when the ship has a warp drive and spare cargo space (buy/craft -> dock to refuel).
	var kept_fuel := int(vessel.cargo.get("warp_fuel", 0))
	if kept_fuel > 0:
		vessel.take_cargo("warp_fuel", kept_fuel)
	var stored := transfer_cargo(vessel)
	if kept_fuel > 0:
		vessel.add_cargo("warp_fuel", kept_fuel)
	if _vessel_has_warp_drive(vessel):
		var bank_fuel := int(bank.get("warp_fuel", 0))
		var space := vessel.cargo_cap() - vessel.cargo_used()
		if bank_fuel > 0 and space > 0:
			var loaded := vessel.add_cargo("warp_fuel", mini(bank_fuel, space))
			if loaded > 0:
				if bank_fuel - loaded <= 0:
					bank.erase("warp_fuel")
				else:
					bank["warp_fuel"] = bank_fuel - loaded
	if stored.is_empty():
		return
	var total := 0
	for k_v: Variant in stored:
		total += int(stored[k_v])
	Ev.toast("Stored %d cargo in station bank" % total, "good")

static func _vessel_has_warp_drive(vessel: Vessel) -> bool:
	if vessel == null or not is_instance_valid(vessel) or vessel.design == null:
		return false
	for uid_v: Variant in vessel.design.parts:
		var uid := int(uid_v)
		if float(vessel.hp.get(uid, 0.0)) <= 0.0:
			continue
		var p: Dictionary = vessel.design.parts[uid_v]
		var def: Dictionary = DB.parts.get(str(p.get("def", "")), {})
		if int(def.get("warp_range", 0)) > 0:
			return true
	return false

static func is_station(v: Vessel) -> bool:
	if v == null or not is_instance_valid(v):
		return false
	if v.kind == "station" or v.has_meta("station"):
		return true
	if v.design != null:
		var meta: Dictionary = v.design.meta
		if meta.has("services") or meta.has("station_id"):
			return true
	return false

# --- persistence -------------------------------------------------------------------------------

func save_data() -> Dictionary:
	var bank_out: Dictionary = {}
	for k_v: Variant in bank:
		var id := str(k_v)
		var q := int(bank[k_v])
		if q > 0 and DB.resources.has(id):
			bank_out[id] = q
	var unlocked_out: Dictionary = {}
	for k2: Variant in unlocked:
		if bool(unlocked[k2]):
			unlocked_out[str(k2)] = true
	var gear_out: Dictionary = {}
	for k3: Variant in gear_levels:
		var gid := str(k3)
		var lv := gear_level(gid)
		if lv > 0:
			gear_out[gid] = lv
	return {
		"version": SAVE_VERSION,
		"bank": bank_out,
		"credits": maxi(0, credits),
		"unlocked": unlocked_out,
		"gear_levels": gear_out,
		"last_safe_station": last_safe_station,
	}

func load_data(d: Dictionary) -> void:
	bank.clear()
	gear_levels.clear()
	credits = maxi(0, _to_int(d.get("credits", 0)))
	last_safe_station = str(d.get("last_safe_station", "")) if d.get("last_safe_station", "") is String else ""
	var bank_v: Variant = d.get("bank", {})
	if bank_v is Dictionary:
		for k_v: Variant in (bank_v as Dictionary):
			var id := str(k_v)
			if not DB.resources.has(id):
				continue
			var q := _to_int((bank_v as Dictionary)[k_v])
			if q > 0:
				bank[id] = q
	_apply_default_unlocks()
	var unl_v: Variant = d.get("unlocked", {})
	if unl_v is Dictionary:
		for k2: Variant in (unl_v as Dictionary):
			var pid := str(k2)
			var flag: Variant = (unl_v as Dictionary)[k2]
			if not bool(flag):
				continue
			if not DB.parts.has(pid):
				continue
			unlocked[pid] = true
	var gear_v: Variant = d.get("gear_levels", {})
	if gear_v is Dictionary:
		for k3: Variant in (gear_v as Dictionary):
			var gid := str(k3)
			var info: Dictionary = upgrade_table().get(gid, {})
			if info.is_empty():
				continue
			var lv := clampi(_to_int((gear_v as Dictionary)[k3]), 0, int(info.get("max_level", 0)))
			if lv > 0:
				gear_levels[gid] = lv

## Tolerant int coercion: ints, finite floats and integer strings; anything else -> def.
static func _to_int(v: Variant, def_value: int = 0) -> int:
	if v is bool:
		return def_value
	if v is int:
		return int(v)
	if v is float:
		return int(v) if is_finite(float(v)) else def_value
	if v is String and (v as String).is_valid_int():
		return (v as String).to_int()
	return def_value
