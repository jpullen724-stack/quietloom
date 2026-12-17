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
	# Nimbatus-style compact starter: a clean 7x3 hull with mirrored top/bottom rows around the
	# centre engine row (radiator, RCS quad and battery pairs; hull/cargo corridor and nose
	# weapon/control pairs). Self-powered: reactor + two solar panels cover the full 63 draw.
	# Interior rooms/doors along rows y=1..2 keep the exact cockpit/reactor/corridor/cargo layout
	# (and fixed crate cell (4,2)) relied on by the on-foot wall-walk and crate tests.
	# row 0 (top): radiator, RCS, battery, hull, solar, pulse laser (part_1), nose sensor
	_put(d, "radiator", 0, 0)
	_put(d, "rcs", 1, 0, 0)
	_put(d, "battery", 2, 0)
	_put(d, "hull", 3, 0)
	_put(d, "solar", 4, 0)
	var gun_uid := _put(d, "wpn_pulse", 5, 0, 0)
	if gun_uid > 0:
		d.parts[gun_uid]["key"] = "part_1"
	_put(d, "sensor", 6, 0)
	# row 1 (centreline spine): engine, hull, reactor, cockpit, hull, shield, solar
	_put(d, "thruster_m", 0, 1, 0)
	_put(d, "hull", 1, 1)
	_put(d, "reactor_s", 2, 1)
	_put(d, "cockpit", 3, 1)
	_put(d, "hull", 4, 1)
	_put(d, "shield_s", 5, 1)
	_put(d, "solar", 6, 1)
	# row 2 (bottom): mirrored radiator/RCS/battery pair, fuel cell, cargo hold, hull, dock clamp
	_put(d, "radiator", 0, 2)
	_put(d, "rcs", 1, 2, 0)
	_put(d, "battery", 2, 2)
	_put(d, "fuel_tank", 3, 2)
	_put(d, "cargo_s", 4, 2)
	_put(d, "hull", 5, 2)
	_put(d, "docking_clamp", 6, 2, 0)
	return d

# --- pathfinder (roomy campaign starter) ----------------------------------------------------

## "Wren-class Pathfinder": a Nimbatus-inspired modular vessel with strict longitudinal symmetry
## around the centreline (y=4). A central warp core and hull corridor spine runs between the
## three-engine tail bank (paired RCS quads above/below) and the glass cockpit/sensor/pulse nose.
## Twin solar outrigger pods (identical top and bottom: solar arrays, fuel tank, radiator, battery,
## armour) hang off the fuselage on mirrored twin struts. Quarters, medbay, cargo and reactor
## modules are paired top and bottom around the spine; the ventral airlock and docking clamp at
## (3,6)/(8,6) sit under matched top-row armour caps so the hull occupancy stays symmetric.
## Thrust is genuinely omnidirectional with symmetric top/bottom RCS (3/3).
static func pathfinder_ship() -> ShipDesign:
	var d := _design("Wren-class Pathfinder", "ship", 0)
	# --- dorsal outrigger pod (y=0..1) on twin struts (y=2) ---
	_put(d, "solar", 4, 0)
	_put(d, "solar", 5, 0)
	_put(d, "solar", 6, 0)
	_put(d, "radiator", 7, 0)
	_put(d, "armor", 4, 1)
	_put(d, "fuel_tank", 5, 1)
	_put(d, "radiator", 6, 1)
	_put(d, "battery", 7, 1)
	# --- upper outrigger mounts (y=2): armour cap over airlock/clamp + twin struts + power cell ---
	_put(d, "rcs", 0, 2, 0)
	_put(d, "rcs", 1, 2, 0)
	_put(d, "solar", 2, 2)
	_put(d, "armor", 3, 2)
	_put(d, "strut", 4, 2)
	_put(d, "strut", 7, 2)
	_put(d, "armor", 8, 2)
	# --- upper fuselage (y=3), mirrored by the lower fuselage (y=5) ---
	_put(d, "thruster_m", 0, 3, 0)
	_put(d, "armor", 1, 3)
	_put(d, "armor", 2, 3)
	_put(d, "hull", 3, 3)
	_put(d, "quarters", 4, 3)
	_put(d, "medbay", 6, 3)
	_put(d, "cargo_s", 7, 3)
	_put(d, "reactor_s", 8, 3)
	_put(d, "solar", 9, 3)
	_put(d, "radiator", 10, 3)
	_put(d, "rcs", 11, 3, 0)
	# --- main spine (y=4): engine bank, warp core, hull corridor, cockpit, sensor, pulse laser ---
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
	# --- lower fuselage (y=5): warp core fills x1..2 here; the rest mirrors y=3 ---
	_put(d, "thruster_m", 0, 5, 0)
	_put(d, "hull", 3, 5)
	_put(d, "quarters", 4, 5)
	_put(d, "medbay", 6, 5)
	_put(d, "cargo_s", 7, 5)
	_put(d, "reactor_s", 8, 5)
	_put(d, "solar", 9, 5)
	_put(d, "radiator", 10, 5)
	_put(d, "rcs", 11, 5, 0)
	# --- ventral mounts (y=6): RCS pair, solar, airlock, struts, docking clamp ---
	_put(d, "rcs", 0, 6, 0)
	_put(d, "rcs", 1, 6, 0)
	_put(d, "solar", 2, 6)
	_put(d, "airlock", 3, 6, 1)
	_put(d, "strut", 4, 6)
	_put(d, "strut", 7, 6)
	_put(d, "docking_clamp", 8, 6, 1)
	# --- ventral outrigger pod (y=7..8), exact mirror of the dorsal pod ---
	_put(d, "armor", 4, 7)
	_put(d, "fuel_tank", 5, 7)
	_put(d, "radiator", 6, 7)
	_put(d, "battery", 7, 7)
	_put(d, "solar", 4, 8)
	_put(d, "solar", 5, 8)
	_put(d, "solar", 6, 8)
	_put(d, "radiator", 7, 8)
	return d

# --- starter drone --------------------------------------------------------------------------

static func starter_drone() -> ShipDesign:
	var d := _design("Gnat Drone", "drone", 5)
	# Clean 7x3 dart: identical top/bottom wing rows (RCS quad, solar pair, radiator) mirrored
	# around a straight centreline spine (thruster, hull, reactor, drone core, hull, logic sensor,
	# logic gate). 15 parts, <=24 limit, all-direction RCS pair balanced 1/1.
	# row 0 (top wing)
	_put(d, "rcs", 1, 0, 0)
	_put(d, "solar", 2, 0)
	_put(d, "radiator", 3, 0)
	_put(d, "solar", 4, 0)
	# row 1 (spine)
	_put(d, "thruster_s", 0, 1, 0)
	_put(d, "hull", 1, 1)
	_put(d, "reactor_s", 2, 1)
	_put(d, "drone_core", 3, 1)
	_put(d, "hull", 4, 1)
	_put(d, "logic_sensor", 5, 1)
	_put(d, "logic_gate", 6, 1)
	# row 2 (bottom wing, identical to top wing)
	_put(d, "rcs", 1, 2, 0)
	_put(d, "solar", 2, 2)
	_put(d, "radiator", 3, 2)
	_put(d, "solar", 4, 2)
	var sensor_uid := d.part_at(Vector2i(5, 1))
	if sensor_uid != 0:
		d.parts[sensor_uid]["custom"] = {"type": "enemy_in_range", "op": "<", "value": 600, "channel": "enemy_near"}
	var gate_uid := d.part_at(Vector2i(6, 1))
	if gate_uid != 0:
		d.parts[gate_uid]["custom"] = {"gate": "and", "in_a": "enemy_near", "in_b": "enemy_near", "channel": "alert"}
	return d

# --- gunship --------------------------------------------------------------------------------

static func gunship() -> ShipDesign:
	var d := _design("Bulwark Gunship", "ship", 4)
	# Nimbatus-style heavy fighter: a 10x6 hull mirrored across the centre band (rows 2-3). The
	# centre band carries the self-mirrored heavy engine, reactor, shield, cargo bay and twin nose
	# weapons; rows 0/1 and 5/4 are exact top/bottom pairs: 2x2 RCS quad blocks at the rear corners
	# (4 top / 4 bottom), paired quarters, fuel tanks, radiators and autocannon/pulse wing pods.
	# row 0 (top outer wing)
	_put(d, "rcs", 0, 0, 0)
	_put(d, "rcs", 1, 0, 0)
	_put(d, "quarters", 2, 0)
	_put(d, "fuel_tank_l", 4, 0, 0)
	_put(d, "radiator", 6, 0)
	_put(d, "wpn_autocannon", 7, 0, 0, [_mod("fire", 1)])
	# row 1 (top inner wing): RCS block, hull corridor, cockpit, hull corridor, nose radiators
	_put(d, "rcs", 0, 1, 0)
	_put(d, "rcs", 1, 1, 0)
	_put(d, "hull", 2, 1)
	_put(d, "hull", 3, 1)
	_put(d, "cockpit", 4, 1)
	_put(d, "hull", 5, 1)
	_put(d, "hull", 6, 1)
	_put(d, "radiator", 7, 1)
	_put(d, "radiator", 8, 1)
	# rows 2-3 (self-mirrored centre band): engine, reactor, shield, cargo, railgun + missile
	_put(d, "thruster_l", 0, 2, 0)
	_put(d, "reactor_l", 2, 2)
	_put(d, "shield_l", 4, 2)
	_put(d, "cargo_l", 6, 2)
	_put(d, "wpn_railgun", 8, 2, 0, [_mod("pierce", 1), _mod("overcharge", 1)])
	_put(d, "wpn_missile", 9, 2, 0)
	# row 4 (bottom inner wing): mirror of row 1 (sensor pairs with the cockpit cell)
	_put(d, "rcs", 0, 4, 0)
	_put(d, "rcs", 1, 4, 0)
	_put(d, "hull", 2, 4)
	_put(d, "hull", 3, 4)
	_put(d, "sensor", 4, 4)
	_put(d, "hull", 5, 4)
	_put(d, "hull", 6, 4)
	_put(d, "radiator", 7, 4)
	_put(d, "radiator", 8, 4)
	# row 5 (bottom outer wing): mirror of row 0 (pulse pairs with autocannon cell)
	_put(d, "rcs", 0, 5, 0)
	_put(d, "rcs", 1, 5, 0)
	_put(d, "quarters", 2, 5)
	_put(d, "fuel_tank_l", 4, 5, 0)
	_put(d, "radiator", 6, 5)
	_put(d, "wpn_pulse", 7, 5, 0, [_mod("homing", 1), _mod("overcharge", 1)])
	return d

# --- hauler ---------------------------------------------------------------------------------

static func hauler() -> ShipDesign:
	var d := _design("Mule Hauler", "ship", 3)
	# Nimbatus-style cargo barge: 10x4 hull with exact mirrored outer rows (rows 0 and 3) and a
	# self-mirrored centre band (rows 1-2). Twin stacked engines at the rear, paired RCS/radiator/
	# battery/fuel/shield pods top and bottom, a 4x2 double cargo hold (two cargo_l = 320 units)
	# with the reactor in the rear bay and the cockpit/clamp/sensor command nose.
	# rows 0 and 3 (exact mirrored outer pods)
	for y in [0, 3]:
		_put(d, "rcs", 0, y, 0)
		_put(d, "rcs", 1, y, 0)
		_put(d, "radiator", 2, y)
		_put(d, "battery", 3, y)
		_put(d, "radiator", 4, y)
		_put(d, "hull", 5, y)
		_put(d, "radiator", 6, y)
		_put(d, "fuel_tank_l", 7, y, 0)
		_put(d, "shield_s", 9, y)
	# rows 1-2 (self-mirrored centre band)
	_put(d, "thruster_m", 0, 1, 0)
	_put(d, "reactor_l", 1, 1)
	_put(d, "cargo_l", 3, 1)
	_put(d, "cargo_l", 5, 1)
	_put(d, "hull", 7, 1)
	_put(d, "cockpit", 8, 1)
	_put(d, "docking_clamp", 9, 1, 0)
	_put(d, "thruster_m", 0, 2, 0)
	_put(d, "hull", 7, 2)
	_put(d, "hull", 8, 2)
	_put(d, "sensor", 9, 2)
	return d

# --- mothership -----------------------------------------------------------------------------

static func mothership() -> ShipDesign:
	var d := _design("Loom Mothership", "mothership", 6)
	# Nimbatus-style carrier, 15x7, strictly mirrored around centreline y=3. Rear: 2x2 RCS quad
	# blocks above/below twin centreline engines, flanked by radiator fins. Mid: paired reactors,
	# 3x3 hangar, stacked crew deck (lab / drone bay / drone factory), paired fuel tanks and
	# quarters, paired cargo holds. Fore: paired shields, command bridge (cockpit/medbay/brigs),
	# sensor pods and four paired weapons, with three docking clamps in the nose column.
	# --- x0..1 rear engine/RCS block ---
	_put(d, "radiator", 0, 0)
	_put(d, "radiator", 1, 0)
	for cy in 2:
		for cx in 2:
			_put(d, "rcs", cx, 1 + cy, 0)
			_put(d, "rcs", cx, 4 + cy, 0)
	_put(d, "thruster_m", 0, 3, 0)
	_put(d, "thruster_m", 1, 3, 0)
	_put(d, "radiator", 0, 6)
	_put(d, "radiator", 1, 6)
	# --- x2..3: paired reactors + hull corridor frame ---
	_put(d, "reactor_l", 2, 0)
	for cy in 3:
		_put(d, "hull", 2, 2 + cy)
		_put(d, "hull", 3, 2 + cy)
	_put(d, "reactor_l", 2, 5)
	# --- x4..6: hangar 3x3 flanked by paired fuel/quarter pods and radiator fins ---
	_put(d, "fuel_tank_l", 4, 0, 0)
	_put(d, "radiator", 6, 0)
	_put(d, "quarters", 4, 1)
	_put(d, "radiator", 6, 1)
	_put(d, "hangar", 4, 2)
	_put(d, "quarters", 4, 5)
	_put(d, "radiator", 6, 5)
	_put(d, "fuel_tank_l", 4, 6, 0)
	_put(d, "radiator", 6, 6)
	# --- x7..8: stacked crew deck (lab / drone bay / drone factory) ---
	_put(d, "lab", 7, 1)
	_put(d, "drone_bay", 7, 2)
	_put(d, "drone_factory", 7, 4)
	# --- x9..10: paired cargo holds + hull corridor link ---
	_put(d, "cargo_l", 9, 0)
	_put(d, "hull", 9, 2)
	_put(d, "hull", 10, 2)
	_put(d, "hull", 9, 3)
	_put(d, "sensor", 10, 3)
	_put(d, "hull", 9, 4)
	_put(d, "hull", 10, 4)
	_put(d, "cargo_l", 9, 5)
	# --- x11..12: paired shields + bridge block (cockpit/medbay flanked by brigs) ---
	_put(d, "shield_l", 11, 0)
	_put(d, "hull", 11, 2)
	_put(d, "brig", 12, 2)
	_put(d, "cockpit", 11, 3)
	_put(d, "medbay", 12, 3)
	_put(d, "hull", 11, 4)
	_put(d, "brig", 12, 4)
	_put(d, "shield_l", 11, 5)
	# --- nose prongs (x13..14): sensor pods, weapon pods and three docking clamps ---
	_put(d, "sensor_l", 13, 0, 0)
	_put(d, "docking_clamp", 13, 1, 0)
	_put(d, "wpn_autocannon", 13, 2, 0, [_mod("overcharge", 2)])
	_put(d, "wpn_pulse", 14, 2, 0)
	_put(d, "docking_clamp", 13, 3, 0)
	_put(d, "wpn_scatter", 13, 4, 0, [_mod("fire", 1)])
	_put(d, "wpn_pulse", 14, 4, 0)
	_put(d, "docking_clamp", 13, 5, 0)
	_put(d, "sensor_l", 13, 6, 0)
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
