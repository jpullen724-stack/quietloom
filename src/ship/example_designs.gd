class_name ExampleDesigns
extends RefCounted
## Built-in example ships. Every builder returns a valid design through add_part()
## (except wreck(), which is intentionally damaged and core-less).
##
## Mobile defaults follow a Nimbatus-style all-direction layout: a balanced main engine
## (or cluster) paired with RCS quads around the hull so forward, reverse, left, right and
## rotation are all real part thrust (no fly-by-wire vectoring needed for basic movement).

static func all() -> Dictionary:
	return {
		"starter_ship": starter_ship(),
		"pathfinder_ship": pathfinder_ship(),
		"starter_drone": starter_drone(),
		"gunship": gunship(),
		"hauler": hauler(),
		"mothership": mothership(),
		"station": station(),
		"wreck": wreck(),
	}

static func _design(nm: String, kind: String, paint: int = 2) -> ShipDesign:
	var d := ShipDesign.new()
	d.name = nm
	d.kind = kind
	d.paint = paint
	return d

static func _put(d: ShipDesign, def_id: String, x: int, y: int, rot: int = 0, mods: Array = []) -> int:
	var uid := d.add_part(def_id, Vector2i(x, y), rot)
	if uid < 0:
		push_warning("ExampleDesigns: could not place %s at (%d,%d)" % [def_id, x, y])
		return -1
	if not mods.is_empty():
		var out: Array = []
		for m_v: Variant in mods:
			if m_v is Dictionary:
				out.append({"id": str((m_v as Dictionary).get("id", "")), "n": int((m_v as Dictionary).get("n", 1))})
		d.parts[uid]["mods"] = out
	return uid

static func _fill_hull(d: ShipDesign, x0: int, y0: int, x1: int, y1: int) -> void:
	for y in range(y0, y1 + 1):
		for x in range(x0, x1 + 1):
			if d.part_at(Vector2i(x, y)) == 0:
				d.add_part("hull", Vector2i(x, y), 0)

static func _mod(id: String, n: int = 1) -> Dictionary:
	return {"id": id, "n": n}

# --- starter ship ---------------------------------------------------------------------------

static func starter_ship() -> ShipDesign:
	var d := _design("Wren-class Starter", "ship", 0)
	_put(d, "radiator", 0, 0)
	# Symmetric top/bottom RCS quad pair around the reactor/cockpit row: real reverse/strafe
	# authority on top of the main engine (Nimbatus-style all-direction starter).
	_put(d, "rcs", 1, 0, 0)
	_put(d, "battery", 2, 0)
	_put(d, "hull", 3, 0)
	_put(d, "solar", 4, 0)

	_put(d, "thruster_m", 0, 1, 0)
	_put(d, "hull", 1, 1)
	_put(d, "reactor_s", 2, 1)
	_put(d, "cockpit", 3, 1)
	_put(d, "hull", 4, 1)
	_put(d, "shield_s", 5, 1)

	_put(d, "radiator", 0, 2)
	_put(d, "rcs", 1, 2, 0)
	_put(d, "hull", 2, 2)
	_put(d, "fuel_tank", 3, 2)
	_put(d, "cargo_s", 4, 2)
	_put(d, "hull", 5, 2)
	_put(d, "docking_clamp", 6, 2, 0)
	# One forward pulse laser in the nose notch, bound to the primary fire group (LMB / key 1).
	var gun_uid := _put(d, "wpn_pulse", 5, 0, 0)
	if gun_uid > 0:
		d.parts[gun_uid]["key"] = "part_1"
	# Sensor array in the nose tip: gives the starter a real 900 px targeting range instead of
	# falling back to the 600 px minimum. Sits inside the existing bounds (the docking clamp
	# below already reaches x=6), so the hull footprint and interior room layout do not change.
	_put(d, "sensor", 6, 0)
	return d

# --- pathfinder (roomy campaign starter) ----------------------------------------------------

## "Kestrel" Pathfinder: a Nimbatus-inspired modular build with a central warp core, a low
## single-cell corridor spine, swept solar outrigger pods held off the hull by exposed trusses,
## a glass-cockpit nose with sensor + pulse laser, ventral airlock and docking clamp arms, and
## compact reactor/cargo/quarters pods. Thrust is genuinely omnidirectional: twin main engines
## on the centreline plus top/bottom symmetric RCS quads at the rear corners (forward, reverse
## and lateral are all real part thrust, with no fly-by-wire fill needed).
static func pathfinder_ship() -> ShipDesign:
	var d := _design("Wren-class Pathfinder", "ship", 0)
	# --- dorsal solar outrigger pod (y=0..1) held off the hull by trusses (y=2) ---
	_put(d, "fuel_tank", 3, 0)
	_put(d, "solar", 4, 0)
	_put(d, "solar", 5, 0)
	_put(d, "solar", 6, 0)
	_put(d, "armor", 7, 0)
	_put(d, "armor", 3, 1)
	_put(d, "battery", 4, 1)
	_put(d, "radiator", 5, 1)
	_put(d, "strut", 6, 1)
	_put(d, "armor", 7, 1)
	# One truss becomes a solar panel (power margin for the RCS quads) and the mirrored ventral
	# truss becomes a radiator (heat margin for all-direction burns); both stay solid/structural.
	_put(d, "solar", 4, 2)
	_put(d, "strut", 6, 2)
	# --- upper fuselage (y=3): rear RCS quads replace the old forward-only small thruster pods ---
	_put(d, "rcs", 0, 3, 0)
	_put(d, "rcs", 1, 3, 0)
	_put(d, "armor", 2, 3)
	_put(d, "hull", 3, 3)
	_put(d, "quarters", 4, 3)
	_put(d, "hull", 6, 3)
	_put(d, "medbay", 7, 3)
	_put(d, "reactor_s", 8, 3)
	_put(d, "radiator", 9, 3)
	_put(d, "hull_wedge", 10, 3, 0)
	# --- main spine (y=4): twin main engines, warp core, corridor, cockpit, sensor, gun ---
	_put(d, "thruster_m", 0, 4, 0)
	_put(d, "warp_drive", 1, 4)
	_put(d, "hull", 3, 4)
	_put(d, "hull", 4, 4)
	_put(d, "hull", 5, 4)
	_put(d, "hull", 6, 4)
	_put(d, "hull", 7, 4)
	_put(d, "hull", 8, 4)
	_put(d, "hull", 9, 4)
	_put(d, "cockpit", 10, 4)
	_put(d, "hull", 11, 4)
	_put(d, "sensor", 12, 4)
	var gun_uid := _put(d, "wpn_pulse", 13, 4, 0)
	if gun_uid > 0:
		d.parts[gun_uid]["key"] = "part_1"
	# --- lower fuselage (y=5) ---
	_put(d, "thruster_m", 0, 5, 0)
	_put(d, "hull", 3, 5)
	_put(d, "quarters", 4, 5)
	_put(d, "hull", 6, 5)
	_put(d, "cargo_s", 7, 5)
	_put(d, "reactor_s", 8, 5)
	_put(d, "reactor_s", 9, 5)
	_put(d, "gyro", 10, 5)
	_put(d, "shield_s", 11, 5)
	_put(d, "hull_wedge", 12, 5, 1)
	# --- ventral RCS quads, hatches, trusses (y=6) ---
	_put(d, "rcs", 0, 6, 0)
	_put(d, "rcs", 1, 6, 0)
	_put(d, "armor", 2, 6)
	_put(d, "airlock", 3, 6, 1)
	_put(d, "radiator", 4, 6)
	_put(d, "strut", 6, 6)
	_put(d, "docking_clamp", 8, 6, 1)
	# --- ventral solar outrigger pod (y=7..8) ---
	_put(d, "armor", 4, 7)
	_put(d, "solar", 5, 7)
	_put(d, "radiator", 6, 7)
	_put(d, "armor", 7, 7)
	_put(d, "solar", 5, 8)
	_put(d, "solar", 6, 8)
	return d

# --- starter drone --------------------------------------------------------------------------

static func starter_drone() -> ShipDesign:
	var d := _design("Gnat Drone", "drone", 5)
	# Top/bottom symmetric RCS quads flank the small rear thruster. A second radiator fills the
	# free nose-top cell (same bounds) so even a full diagonal burn never accumulates heat.
	_put(d, "rcs", 1, 0, 0)
	_put(d, "reactor_s", 2, 0)
	_put(d, "radiator", 3, 0)
	_put(d, "radiator", 4, 0)

	_put(d, "thruster_s", 0, 1, 0)
	_put(d, "hull", 1, 1)
	_put(d, "drone_core", 2, 1)
	_put(d, "hull", 3, 1)
	_put(d, "logic_sensor", 4, 1)
	_put(d, "hull_wedge", 5, 1)

	_put(d, "rcs", 1, 2, 0)
	_put(d, "hull", 2, 2)
	_put(d, "logic_gate", 3, 2)
	var sensor_uid := d.part_at(Vector2i(4, 1))
	if sensor_uid != 0:
		d.parts[sensor_uid]["custom"] = {"type": "enemy_in_range", "op": "<", "value": 600, "channel": "enemy_near"}
	var gate_uid := d.part_at(Vector2i(3, 2))
	if gate_uid != 0:
		d.parts[gate_uid]["custom"] = {"gate": "and", "in_a": "enemy_near", "in_b": "enemy_near", "channel": "alert"}
	return d

# --- gunship --------------------------------------------------------------------------------

static func gunship() -> ShipDesign:
	var d := _design("Bulwark Gunship", "ship", 4)
	# Nimbatus-style gunship: one heavy centreline-ish main engine at the upper rear plus seven
	# RCS quads spread across the top row and rear-lower corner. Forward/reverse/lateral are all
	# real thrust; the two top radiators and corner armor become RCS while five radiators remain
	# (60/s dissipation still exceeds a full diagonal burn's 57/s heat).
	# row 5 (rear-lower RCS cluster + radiators + cargo/weapons)
	_put(d, "rcs", 0, 4, 0)
	_put(d, "rcs", 1, 4, 0)
	_put(d, "rcs", 0, 5, 0)
	_put(d, "rcs", 1, 5, 0)
	_put(d, "radiator", 2, 5)
	_put(d, "radiator", 3, 5)
	_put(d, "radiator", 4, 5)
	_put(d, "cargo_l", 5, 4)
	_put(d, "wpn_missile", 7, 4, 0)
	_put(d, "hull_wedge", 8, 5)
	# row 4
	_put(d, "radiator", 2, 4)
	_put(d, "fuel_tank_l", 3, 4, 0)
	_put(d, "hull", 8, 4)
	# row 3
	_put(d, "hull", 0, 3)
	_put(d, "hull", 1, 3)
	_put(d, "reactor_l", 2, 2)
	_put(d, "cockpit", 4, 3)
	_put(d, "hull", 5, 3)
	_put(d, "quarters", 6, 3, 0)
	_put(d, "armor", 8, 3)
	# row 2 (shield_l covers (4..5, 1..2))
	_put(d, "hull", 6, 2)
	_put(d, "hull", 8, 2)
	# row 1
	_put(d, "thruster_l", 0, 1, 0)
	_put(d, "hull", 2, 1)
	_put(d, "hull", 3, 1)
	_put(d, "shield_l", 4, 1)
	_put(d, "hull", 6, 1)
	_put(d, "wpn_railgun", 7, 1, 0, [_mod("pierce", 1), _mod("overcharge", 1)])
	_put(d, "hull", 8, 1)
	# row 0 (top-edge RCS quads replace corner armor and two radiators)
	_put(d, "rcs", 0, 0, 0)
	_put(d, "radiator", 1, 0)
	_put(d, "rcs", 2, 0, 0)
	_put(d, "hull", 3, 0)
	_put(d, "rcs", 4, 0, 0)
	_put(d, "hull", 5, 0)
	_put(d, "wpn_autocannon", 6, 0, 0, [_mod("fire", 1)])
	_put(d, "wpn_pulse", 7, 0, 0, [_mod("homing", 1), _mod("overcharge", 1)])
	_put(d, "hull_wedge", 8, 0)
	return d

# --- hauler ---------------------------------------------------------------------------------

static func hauler() -> ShipDesign:
	var d := _design("Mule Hauler", "ship", 3)
	# Nimbatus-style cargo hauler: one workhorse main engine + two RCS quads (one in the lower
	# rear engine bay, one in the free nose-top corner) give balanced all-direction thrust while
	# keeping the shield, fuel tank, battery, sensor and 320 cargo untouched.
	# row 0
	_put(d, "radiator", 0, 0)
	_put(d, "hull", 1, 0)
	_put(d, "cargo_l", 2, 0)
	_put(d, "hull", 4, 0)
	_put(d, "hull", 5, 0)
	_put(d, "hull", 6, 0)
	_put(d, "hull_wedge", 7, 0)
	_put(d, "rcs", 8, 0, 0)
	# row 1
	_put(d, "thruster_m", 0, 1, 0)
	_put(d, "radiator", 1, 1)
	_put(d, "hull", 4, 1)
	_put(d, "hull", 5, 1)
	_put(d, "hull", 6, 1)
	_put(d, "hull", 7, 1)
	_put(d, "sensor", 8, 1)
	# row 2
	_put(d, "rcs", 0, 2, 0)
	_put(d, "hull", 1, 2)
	_put(d, "cargo_l", 2, 2)
	_put(d, "reactor_l", 4, 2)
	_put(d, "hull", 6, 2)
	_put(d, "hull", 7, 2)
	_put(d, "docking_clamp", 8, 2, 0)
	# row 3
	_put(d, "radiator", 0, 3)
	_put(d, "battery", 1, 3)
	_put(d, "cockpit", 6, 3)
	_put(d, "shield_s", 7, 3)
	_put(d, "fuel_tank", 8, 3)
	return d

# --- mothership -----------------------------------------------------------------------------

static func mothership() -> ShipDesign:
	var d := _design("Loom Mothership", "mothership", 6)
	# Engines at the back: a central heavy engine flanked top and bottom by symmetric 2x2 RCS
	# quad blocks (Nimbatus-style all-direction carrier) instead of three forward-only engines.
	for cx in 2:
		for cy in 2:
			_put(d, "rcs", cx, cy, 0)
			_put(d, "rcs", cx, 4 + cy, 0)
	_put(d, "thruster_l", 0, 2, 0)
	# reactors
	_put(d, "reactor_l", 2, 0)
	_put(d, "reactor_l", 2, 5)
	# core services
	_put(d, "hangar", 3, 2)
	_put(d, "cargo_l", 6, 0)
	_put(d, "drone_factory", 6, 2)
	_put(d, "shield_l", 6, 4)
	_put(d, "fuel_tank_l", 8, 1, 0)
	_put(d, "drone_bay", 8, 2)
	_put(d, "shield_l", 8, 4)
	_put(d, "fuel_tank_l", 8, 6, 0)
	# crew / command block
	_put(d, "lab", 10, 0, 0)
	_put(d, "quarters", 10, 1, 0)
	_put(d, "cockpit", 10, 2)
	_put(d, "wpn_scatter", 11, 2, 0, [_mod("fire", 1)])
	_put(d, "medbay", 10, 3)
	_put(d, "brig", 11, 3)
	_put(d, "quarters", 10, 4, 0)
	_put(d, "sensor_l", 10, 5, 0)
	_put(d, "sensor", 10, 6)
	# weapons
	_put(d, "wpn_pulse", 8, 0, 0)
	_put(d, "wpn_autocannon", 9, 0, 0, [_mod("overcharge", 2)])
	_put(d, "wpn_pulse", 12, 4, 0)
	# docking clamps
	_put(d, "docking_clamp", 12, 1, 0)
	_put(d, "docking_clamp", 12, 3, 0)
	_put(d, "docking_clamp", 12, 5, 0)
	# radiators and capacitor
	_put(d, "radiator", 4, 0)
	_put(d, "radiator", 5, 0)
	_put(d, "radiator", 4, 1)
	_put(d, "radiator", 5, 1)
	_put(d, "radiator", 2, 2)
	_put(d, "radiator", 2, 3)
	_put(d, "radiator", 2, 4)
	_put(d, "radiator", 4, 5)
	_put(d, "radiator", 5, 5)
	_put(d, "radiator", 4, 6)
	_put(d, "radiator", 5, 6)
	_put(d, "capacitor", 0, 6, 0)
	_fill_hull(d, 0, 0, 11, 6)
	return d

# --- station --------------------------------------------------------------------------------

static func station() -> ShipDesign:
	var d := _design("Lantern Station", "station", 7)
	# Nimbatus-style orbital hub: a compact ring around the station core with service pods on
	# four arms, solar wings fanned around the outside and docking ports on the rim.
	# --- central hub: core inside a walkable hull ring (x6..9, y3..6) ---
	_put(d, "hull", 6, 3)
	_put(d, "hull", 7, 3)
	_put(d, "hull", 8, 3)
	_put(d, "hull", 9, 3)
	_put(d, "hull", 6, 4)
	_put(d, "st_core", 7, 4)
	_put(d, "hull", 9, 4)
	_put(d, "hull", 6, 5)
	_put(d, "hull", 9, 5)
	_put(d, "hull", 6, 6)
	_put(d, "hull", 7, 6)
	_put(d, "hull", 8, 6)
	_put(d, "hull", 9, 6)
	# --- north arm: hangar flanked by solar wings ---
	_put(d, "st_hangar", 7, 0)
	_put(d, "st_solar", 5, 1, 0)
	_put(d, "st_solar", 10, 1, 0)
	# --- west arm: market hall on a truss bridge + mission board below ---
	_put(d, "st_market", 0, 4)
	_put(d, "hull", 3, 4)
	_put(d, "hull", 4, 4)
	_put(d, "hull", 5, 4)
	_put(d, "hull", 3, 5)
	_put(d, "hull", 4, 5)
	_put(d, "hull", 5, 5)
	_put(d, "st_solar", 1, 3, 0)
	_put(d, "st_solar", 1, 7, 0)
	_put(d, "hull", 3, 6)
	_put(d, "hull", 4, 6)
	_put(d, "st_missions", 3, 7)
	# --- east arm: shipyard bridge + reactor stack above it ---
	_put(d, "st_shipyard", 13, 4)
	_put(d, "hull", 10, 4)
	_put(d, "hull", 11, 4)
	_put(d, "hull", 12, 4)
	_put(d, "hull", 10, 5)
	_put(d, "hull", 11, 5)
	_put(d, "hull", 12, 5)
	_put(d, "hull", 13, 3)
	_put(d, "st_reactor", 13, 1)
	_put(d, "st_solar", 13, 0, 0)
	# --- south arm: bar + crew office with docking ports on the rim ---
	_put(d, "st_bar", 6, 7)
	_put(d, "st_crew", 8, 7)
	_put(d, "st_dock", 3, 9, 1)
	_put(d, "st_dock", 6, 9, 1)
	_put(d, "st_dock", 9, 9, 1)
	# --- exposed ribs / bevels around the hub corners ---
	_put(d, "armor", 5, 3)
	_put(d, "cargo_s", 10, 3)
	_put(d, "armor", 5, 6)
	_put(d, "medbay", 10, 6)
	# --- point-defence turrets on the hub corners + long-range sensor mast on the east arm ---
	_put(d, "wpn_pulse", 4, 3, 0)
	_put(d, "wpn_pulse", 11, 3, 0)
	_put(d, "wpn_pulse", 11, 6, 0)
	_put(d, "sensor_l", 10, 7, 0)
	_put(d, "sensor", 11, 8, 0)
	return d

# --- wreck ----------------------------------------------------------------------------------

static func wreck() -> ShipDesign:
	var d := _design("Derelict Wreck", "ship", 0)
	# A broken hull with holes at (2,0), (2,1), (4,1), (2,3), (4,3) and no core.
	_put(d, "hull", 0, 0)
	_put(d, "hull", 1, 0)
	_put(d, "hull", 3, 0)
	_put(d, "hull_wedge", 4, 0, 0)
	_put(d, "armor", 0, 1)
	_put(d, "hull", 1, 1)
	_put(d, "hull", 3, 1)
	_put(d, "hull", 0, 2)
	_put(d, "hull", 1, 2)
	_put(d, "hull", 2, 2)
	_put(d, "cargo_s", 3, 2)
	_put(d, "hull", 4, 2)
	_put(d, "thruster_s", 0, 3, 0)
	_put(d, "hull", 1, 3)
	_put(d, "reactor_s", 3, 3)
	return d
