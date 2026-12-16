class_name ScanTargets
extends RefCounted
## Collects scannable candidates per game mode and builds the scan target dictionary (metadata)
## per kind by duck-typing the world objects (StarSystem bodies, stations, wrecks, anomalies,
## asteroid fields, vessels, planet flora/creatures/tiles/POIs). Nothing here mutates world
## state; Scanner owns selection, timing and the Discoveries call.

const FOOT_FLORA_RANGE := 90.0
const FOOT_CREATURE_RANGE := 160.0
const FOOT_MINERAL_RANGE := 40.0
const FOOT_POI_RANGE := 90.0
const MIN_SENSOR_RANGE := 2500.0
const PLANET_ON_FOOT_SCORE := 400.0
const ORE_KEYS: Array[String] = ["ore_ferrite", "ore_copper", "ore_titanium", "ore_sulfur", "ore_crystal", "ore_ice", "ore_carbon"]

const PLANET_REWARDS: Dictionary = {
	"verdant": 500, "jungle": 480, "ocean": 460, "fungal": 440, "crystal": 420,
	"stormlocked": 380, "machine": 360, "tundra": 320, "toxic": 300, "desert": 280,
	"volcanic": 260, "frozen": 220, "barren": 150,
}

const TEAM_NAMES: Dictionary = {
	C.TEAM_PLAYER: "Player",
	C.TEAM_MERIDIAN: "Meridian Compact",
	C.TEAM_PIRATE: "Rust Choir",
	C.TEAM_VAEL: "Vael",
	C.TEAM_KORRUN: "Korrun",
	C.TEAM_SWARM: "Machine Swarm",
	C.TEAM_NEUTRAL: "Independent",
}

# --- helpers ----------------------------------------------------------------------------------

static func planet_reward(biome: String, is_moon: bool = false) -> int:
	var base := int(PLANET_REWARDS.get(biome, 180))
	if is_moon:
		return maxi(120, int(round(float(base) * 0.55)))
	return base

## Marker position on a disc toward `from` (so a huge planet's marker sits on its visible face).
static func _disc_marker(center: Vector2, radius: float, from: Vector2) -> Vector2:
	var to := from - center
	var l2 := to.length_squared()
	if l2 <= 0.0001:
		return center
	var l := sqrt(l2)
	if l <= radius:
		# Flying over the disc: the planet is all around; float the marker above the ship.
		return from + Vector2(0.0, -220.0)
	return center + to / l * radius * 0.98

static func _pilot_score(from: Vector2, fwd: Vector2, target_pos: Vector2, eff: float) -> float:
	if eff <= 0.5:
		return eff
	var to := target_pos - from
	var l2 := to.length_squared()
	if l2 < 0.0001:
		return eff
	var dot := (to / sqrt(l2)).dot(fwd)
	var factor := 1.0
	if dot < 0.35:
		factor = 1.0 + (0.35 - dot) * 1.4
	return eff * factor

static func _cand(kind: String, id: String, base_name: String, pos: Vector2, distance: float, score: float, body_id: String, ref: Variant, data: Dictionary = {}) -> Dictionary:
	return {
		"kind": kind,
		"id": id,
		"base_name": base_name,
		"pos": pos,
		"distance": distance,
		"score": score,
		"body_id": body_id,
		"ref": ref,
		"data": data,
	}

static func _vessels() -> Array[Node]:
	var out: Array[Node] = []
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return out
	var tree: SceneTree = loop
	out = tree.get_nodes_in_group("vessels")
	return out

static func _system_name(sys: StarSystem, discoveries: Discoveries) -> String:
	if sys == null:
		return ""
	if discoveries != null:
		return discoveries.system_name(sys.sid)
	return sys.display_name()

static func _ship_class_key(v: Vessel) -> String:
	if v == null:
		return "ship"
	if v.design == null:
		return "ship"
	var role := str(v.design.meta.get("role", ""))
	if role == "":
		role = str(v.design.kind)
	role = role.to_lower().strip_edges().replace(" ", "_")
	return role if role != "" else "ship"

static func _ship_class_label(v: Vessel) -> String:
	if v == null or v.design == null:
		return "civilian craft"
	var role := str(v.design.meta.get("role", ""))
	if role != "":
		return role
	var kind := str(v.design.kind)
	return kind if kind != "" else "civilian craft"

static func _hull_pct(v: Vessel) -> int:
	if v == null or not is_instance_valid(v) or v.design == null:
		return 100
	var cur := 0.0
	var mx := 0.0
	for uid_v: Variant in v.design.parts:
		var uid := int(uid_v)
		var m := 0.0
		if v.has_method("part_hp_max"):
			m = float(v.call("part_hp_max", uid))
		if m <= 0.0:
			continue
		var c := m
		if v.has_method("part_hp"):
			c = float(v.call("part_hp", uid))
		mx += m
		cur += maxf(c, 0.0)
	if mx <= 0.0:
		return 0
	return clampi(roundi(cur / mx * 100.0), 0, 100)

static func _biome_def(biome: String) -> Dictionary:
	var bt: Variant = DB.table("biomes")
	if bt is Dictionary and (bt as Dictionary).has(biome):
		var v: Variant = (bt as Dictionary)[biome]
		if v is Dictionary:
			return v as Dictionary
	return {}

static func _weather_names(biome: String) -> Array:
	var out: Array = []
	var b := _biome_def(biome)
	var wv: Variant = b.get("weather", {})
	if not (wv is Dictionary):
		return out
	var keys: Array = (wv as Dictionary).keys()
	keys.sort()
	var wt: Variant = DB.table("weather")
	for k_v: Variant in keys:
		var kid := str(k_v)
		if kid == "clear":
			continue
		if float((wv as Dictionary)[k_v]) <= 0.0:
			continue
		var nm := kid.capitalize()
		if wt is Dictionary and (wt as Dictionary).has(kid) and (wt as Dictionary)[kid] is Dictionary:
			var wn := str(((wt as Dictionary)[kid] as Dictionary).get("name", ""))
			if wn != "":
				nm = wn
		nm = nm.to_lower()
		nm = nm.substr(0, 1).to_upper() + nm.substr(1).to_lower() if nm.find(" ") >= 0 else nm
		nm = nm.substr(0, 1).to_lower() + nm.substr(1)
		out.append(nm)
		if out.size() >= 3:
			break
	if out.is_empty():
		out.append("clear skies")
	return out

static func _atmosphere_text(b: Dictionary) -> String:
	var breathable := bool(b.get("breathable", false))
	var pressure := float(b.get("pressure", 1.0))
	var p_word := "breathable" if breathable else "unbreathable"
	if pressure < 0.75:
		return "thin, " + p_word
	if pressure > 1.25:
		return "dense, " + p_word
	return p_word

static func _resource_names(b: Dictionary) -> Array:
	var out: Array = []
	var ov: Variant = b.get("ore", [])
	if ov is Array:
		for r_v: Variant in (ov as Array):
			var rid := str(r_v)
			var nm := str(DB.res(rid).get("name", rid.capitalize()))
			if not out.has(nm):
				out.append(nm)
	return out

static func _body_num(entry: Dictionary) -> int:
	if str(entry.get("kind", "planet")) == "moon":
		return 1000 + int(entry.get("parent_planet_id", 0)) * 10 + int(entry.get("moon_id", 0))
	return int(entry.get("id", 0))

static func _planet_details(sys: StarSystem, entry: Dictionary) -> Dictionary:
	if sys == null or sys.details.is_empty():
		return {}
	var planets: Array = sys.details.get("planets", [])
	if str(entry.get("kind", "planet")) == "planet":
		for p_v: Variant in planets:
			if p_v is Dictionary and int((p_v as Dictionary).get("id", -1)) == int(entry.get("id", -2)):
				return p_v as Dictionary
		return {}
	var parent_id := int(entry.get("parent_planet_id", -1))
	var moon_id := int(entry.get("moon_id", -1))
	for p2_v: Variant in planets:
		if not (p2_v is Dictionary):
			continue
		var p2: Dictionary = p2_v
		if int(p2.get("id", -2)) != parent_id:
			continue
		var moons: Array = p2.get("moons", [])
		for m_v: Variant in moons:
			if m_v is Dictionary and int((m_v as Dictionary).get("id", -1)) == moon_id:
				return m_v as Dictionary
	return {}

# --- pilot / drone candidates -----------------------------------------------------------------

## Scannable candidates for PILOT / DRONE (and the shared system rules). `sys` may be null (arena:
## only other vessels are scannable). In front of the ship is strongly preferred; everything in
## sensor range is eligible; when nothing is in range the system star overview is offered.
static func pilot_candidates(sys: StarSystem, galaxy: Galaxy, from: Vector2, forward: Vector2, sensor: float, self_vessel: Vessel = null, discoveries: Discoveries = null) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var fwd := forward.normalized() if forward.length_squared() > 0.001 else Vector2.RIGHT
	var range_px := maxf(sensor, MIN_SENSOR_RANGE)
	var sid := sys.sid if sys != null else -1
	if sys != null:
		# Planets and moons: distance to the disc, not the centre.
		for entry: Dictionary in sys.body_entries:
			var node_v: Variant = entry.get("node", null)
			if node_v == null or not is_instance_valid(node_v):
				continue
			var center: Vector2 = entry.get("center", Vector2.ZERO)
			var rad := float(entry.get("radius", 1000.0))
			var eff := maxf(0.0, center.distance_to(from) - rad)
			if eff > range_px:
				continue
			var kind := str(entry.get("kind", "planet"))
			var id := ""
			if kind == "moon":
				id = "moon:%d:%d:%d" % [sid, int(entry.get("parent_planet_id", 0)), int(entry.get("moon_id", 0))]
			else:
				id = "planet:%d:%d" % [sid, int(entry.get("id", 0))]
			var marker := _disc_marker(center, rad, from)
			out.append(_cand(kind, id, str(entry.get("name", "Body")), marker, eff, _pilot_score(from, fwd, marker, eff), str(entry.get("key", "")), entry))
		# Asteroid fields: within range of their centre.
		for f_v: Variant in sys.fields:
			if not is_instance_valid(f_v):
				continue
			var fnode := f_v as AsteroidFieldNode
			var fc := fnode.center
			var fd := fc.distance_to(from)
			if fd > range_px:
				continue
			var fid := int(fnode.get("field_id"))
			var eff_f := maxf(0.0, fd - float(fnode.field_radius) * 0.6)
			out.append(_cand("asteroid", "asteroid:%d:%d" % [sid, fid], "%s Belt %s" % [_system_name(sys, discoveries), _roman(fid + 1)], fc, eff_f, _pilot_score(from, fwd, fc, eff_f), "asteroid:%d" % fid, fnode, {"field_id": fid}))
		# The star itself.
		if sys.star != null and is_instance_valid(sys.star):
			var srad := sys.star_radius()
			var sc := sys.star_pos
			var s_eff := maxf(0.0, sc.distance_to(from) - srad)
			if s_eff <= range_px:
				var sp := _disc_marker(sc, srad, from)
				out.append(_cand("star", "star:%d" % sid, _system_name(sys, discoveries), sp, s_eff, _pilot_score(from, fwd, sp, s_eff), "star:%d" % sid, null, {"overview": false}))
		# Stations.
		for st_v: Variant in sys.station_list:
			if not (st_v is Vessel) or not is_instance_valid(st_v):
				continue
			var v := st_v as Vessel
			if v.design == null or v.is_queued_for_deletion():
				continue
			var c := Targeting.center(v)
			var vr := maxf(Targeting.radius(v), 32.0)
			var veff := maxf(0.0, from.distance_to(c) - vr)
			if veff > range_px:
				continue
			var st_id := int(v.get_meta("station_id", 0))
			out.append(_cand("station", "station:%d:%d" % [sid, st_id], str(v.get_meta("station_name", v.design.name)), c, veff, _pilot_score(from, fwd, c, veff), "station:%d" % st_id, v))
		# Wrecks.
		for w_v: Variant in sys.wrecks:
			if not (w_v is Vessel) or not is_instance_valid(w_v):
				continue
			var wv := w_v as Vessel
			if wv.design == null or wv.is_queued_for_deletion():
				continue
			var wc := Targeting.center(wv)
			var wr := maxf(Targeting.radius(wv), 32.0)
			var weff := maxf(0.0, from.distance_to(wc) - wr)
			if weff > range_px:
				continue
			var wid := int(wv.get_meta("wreck_id", 0))
			out.append(_cand("wreck", "wreck:%d:%d" % [sid, wid], str(wv.design.name) if wv.design.name != "" else "Derelict", wc, weff, _pilot_score(from, fwd, wc, weff), "wreck:%d" % wid, wv))
		# Anomalies.
		for a_v: Variant in sys.anomaly_nodes:
			if not is_instance_valid(a_v):
				continue
			var an := a_v as AsteroidFieldNode.Anomaly
			if an == null:
				continue
			var ac := an.global_position
			var ar := maxf(an.radius, 100.0)
			var aeff := maxf(0.0, from.distance_to(ac) - ar)
			if aeff > range_px:
				continue
			var am := _disc_marker(ac, ar, from)
			out.append(_cand("anomaly", "anomaly:%d:%d" % [sid, an.anomaly_id], an.display_name(), am, aeff, _pilot_score(from, fwd, am, aeff), "anomaly:%d" % an.anomaly_id, an))
	# Other vessels (ships) in the system / arena.
	for n_v: Node in _vessels():
		if not (n_v is Vessel) or not is_instance_valid(n_v):
			continue
		var ov := n_v as Vessel
		if ov == self_vessel or ov.is_queued_for_deletion() or ov.design == null:
			continue
		# Never present the player's own ships / claimed fleet as survey discoveries.
		if ov.team == C.TEAM_PLAYER:
			continue
		if bool(ov.get_meta("station", false)) or bool(ov.get_meta("wreck", false)):
			continue
		var oc := Targeting.center(ov)
		var orad := maxf(Targeting.radius(ov), 16.0)
		var oeff := maxf(0.0, from.distance_to(oc) - orad)
		if oeff > range_px:
			continue
		var cls_key := _ship_class_key(ov)
		var base_nm := ov.design.name.strip_edges()
		if base_nm == "":
			base_nm = _ship_class_label(ov)
		out.append(_cand("ship", "ship:%s:%d" % [cls_key, ov.team], base_nm, oc, oeff, _pilot_score(from, fwd, oc, oeff), "", ov))
	# Overview fallback: nothing in range -> deep scan of the system star.
	if out.is_empty() and sys != null and sys.star != null and is_instance_valid(sys.star):
		var sc2 := sys.star_pos
		var srad2 := sys.star_radius()
		var s_eff2 := maxf(0.0, sc2.distance_to(from) - srad2)
		out.append(_cand("star", "star:%d" % sid, _system_name(sys, discoveries), sc2, s_eff2, 1.0e12, "star:%d" % sid, null, {"overview": true}))
	return out

static func _roman(n: int) -> String:
	var romans: Array = ["I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX", "X"]
	if n >= 1 and n <= romans.size():
		return str(romans[n - 1])
	return str(n)

# --- on-foot candidates -----------------------------------------------------------------------

## The planet/moon entry whose disc contains `pos` (or the preferred node), else {}.
static func find_foot_planet(sys: StarSystem, pos: Vector2, prefer_node: Node2D = null) -> Dictionary:
	if sys == null:
		return {}
	if prefer_node != null and is_instance_valid(prefer_node):
		for entry: Dictionary in sys.body_entries:
			if entry.get("node") == prefer_node:
				return entry
	var best: Dictionary = {}
	var best_d := INF
	for entry2: Dictionary in sys.body_entries:
		var node_v: Variant = entry2.get("node", null)
		if node_v == null or not is_instance_valid(node_v):
			continue
		var p := node_v as Node2D
		var contains := false
		if p.has_method("contains_world"):
			contains = bool(p.call("contains_world", pos))
		else:
			contains = (entry2.get("center", Vector2.ZERO) as Vector2).distance_to(pos) <= float(entry2.get("radius", 0.0))
		if contains:
			var c: Vector2 = entry2.get("center", Vector2.ZERO)
			var d := c.distance_to(pos)
			if d < best_d:
				best_d = d
				best = entry2
	return best

## On-foot candidates: flora <= 90 px, creatures <= 160 px, ore tiles <= 40 px from the cursor
## (16 px cells), ruin glyph tiles / POI markers <= 90 px, and always the planet itself. When
## `on_surface` is false (standing inside a landed ship's interior) only the planet is offered.
static func foot_candidates(sys: StarSystem, planet_entry: Dictionary, pos: Vector2, mouse_world: Vector2, on_surface: bool, discoveries: Discoveries = null) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if sys == null or planet_entry.is_empty():
		return out
	var sid := sys.sid
	var node_v: Variant = planet_entry.get("node", null)
	var pnode: Node2D = (node_v as Node2D) if (node_v != null and is_instance_valid(node_v)) else null
	var kind_p := str(planet_entry.get("kind", "planet"))
	var pid := int(planet_entry.get("id", 0))
	var planet_id_str := ("moon:%d:%d:%d" % [sid, int(planet_entry.get("parent_planet_id", 0)), int(planet_entry.get("moon_id", 0))]) if kind_p == "moon" else ("planet:%d:%d" % [sid, pid])
	var body_num := _body_num(planet_entry)
	var center: Vector2 = planet_entry.get("center", Vector2.ZERO)
	var rad := float(planet_entry.get("radius", 1000.0))
	var marker := _disc_marker(center, rad, pos)
	out.append(_cand(kind_p, planet_id_str, str(planet_entry.get("name", "Body")), marker, 0.0, PLANET_ON_FOOT_SCORE, str(planet_entry.get("key", "")), planet_entry))
	if not on_surface or pnode == null:
		return out
	var biome := str(planet_entry.get("biome", ""))
	var planet_name := str(planet_entry.get("name", "Planet"))
	var seed_v := int(planet_entry.get("seed_value", 0))
	# --- flora ---
	var flora_v: Variant = pnode.get("flora")
	if flora_v != null and flora_v is Object and is_instance_valid(flora_v) and (flora_v as Object).has_method("get_plants"):
		var plants_v: Variant = (flora_v as Object).call("get_plants")
		if plants_v is Array:
			for p_v: Variant in (plants_v as Array):
				if not (p_v is Dictionary):
					continue
				var rec: Dictionary = p_v
				if not bool(rec.get("scannable", true)):
					continue
				var ppos_v: Variant = rec.get("pos", Vector2.ZERO)
				var ppos: Vector2 = ppos_v if ppos_v is Vector2 else Vector2.ZERO
				var d := ppos.distance_to(pos)
				if d > FOOT_FLORA_RANGE:
					continue
				var fkind := str(rec.get("kind", "flora"))
				var sp_name := Descriptions.species_name(seed_v, "flora", fkind, str(rec.get("species", "")))
				out.append(_cand("flora", "flora:%d:%d:%s" % [sid, body_num, fkind], sp_name, ppos, d, d, str(planet_entry.get("key", "")), rec))
	# --- creatures ---
	if pnode.has_method("get_creatures"):
		var cr_v: Variant = pnode.call("get_creatures")
		if cr_v is Array:
			for c_v: Variant in (cr_v as Array):
				if not is_instance_valid(c_v) or not (c_v is Creature):
					continue
				var c := c_v as Creature
				if not c.alive or not c.active or not c.scannable:
					continue
				var cpos := c.get_world_pos()
				var cd := cpos.distance_to(pos)
				if cd > FOOT_CREATURE_RANGE:
					continue
				var ckind := c.kind_id if c.kind_id != "" else "creature"
				var cname := Descriptions.species_name(seed_v, "creature", ckind, c.species_name)
				out.append(_cand("creature", "creature:%d:%d:%s" % [sid, body_num, ckind], cname, cpos, cd, cd, str(planet_entry.get("key", "")), c))
	# --- ore tiles + ruin glyph tiles near the cursor ---
	var scan_pos := mouse_world if mouse_world.is_finite() and mouse_world.distance_to(center) <= rad else pos
	if pnode.has_method("world_to_tile") and pnode.has_method("tile_at_tile") and pnode.has_method("tile_to_world"):
		var wt_v: Variant = pnode.call("world_to_tile", scan_pos)
		if wt_v is Vector2i:
			var wt: Vector2i = wt_v
			# Nearest ore tile within 40 px of the cursor.
			var best_ore := {}
			var best_ore_d := INF
			var best_glyph := {}
			var best_glyph_d := INF
			for dy in range(-2, 3):
				for dx in range(-2, 3):
					var tx := wt.x + dx
					var ty := wt.y + dy
					var tid := int(pnode.call("tile_at_tile", tx, ty))
					if tid <= 0:
						continue
					var td := DB.tile(tid)
					if td.is_empty():
						continue
					var key := str(td.get("key", ""))
					if not (key.begins_with("ore_") or key == "ruin_glyph"):
						continue
					var tc_v: Variant = pnode.call("tile_to_world", tx, ty)
					if not (tc_v is Vector2):
						continue
					var tc: Vector2 = tc_v
					if key == "ruin_glyph":
						var gd := tc.distance_to(scan_pos)
						if gd <= FOOT_MINERAL_RANGE and gd < best_glyph_d:
							best_glyph_d = gd
							best_glyph = {"tile_id": tid, "tx": tx, "ty": ty, "pos": tc, "key": key, "name": str(td.get("name", "Glyph Stone"))}
						continue
					var od := tc.distance_to(scan_pos)
					if od <= FOOT_MINERAL_RANGE and od < best_ore_d:
						best_ore_d = od
						best_ore = {"tile_id": tid, "tx": tx, "ty": ty, "pos": tc, "key": key, "name": str(td.get("name", "Ore Vein"))}
			if not best_ore.is_empty():
				var opos: Vector2 = best_ore["pos"]
				out.append(_cand("mineral", "mineral:%d:%d:%s" % [sid, body_num, str(best_ore["key"])], str(best_ore["name"]), opos, best_ore_d, best_ore_d, str(planet_entry.get("key", "")), best_ore))
			if not best_glyph.is_empty():
				var gpos: Vector2 = best_glyph["pos"]
				out.append(_cand("poi", "poi:%d:%d:glyph" % [sid, body_num], "Lantern Glyph", gpos, best_glyph_d, best_glyph_d, str(planet_entry.get("key", "")), best_glyph))
	# --- POI markers ---
	var pois_v: Variant = pnode.get("poi_list")
	if pois_v is Array:
		for poi_v: Variant in (pois_v as Array):
			if not (poi_v is Dictionary):
				continue
			var poi: Dictionary = poi_v
			var wp_v: Variant = poi.get("world_pos", Vector2.ZERO)
			if not (wp_v is Vector2):
				continue
			var wp: Vector2 = wp_v
			var pd := wp.distance_to(pos)
			var reach := maxf(FOOT_POI_RANGE, float(poi.get("radius", 90.0)) * 0.75)
			if pd > reach:
				continue
			out.append(_cand("poi", "poi:%d:%d:%s" % [sid, body_num, str(poi.get("id", "poi"))], str(poi.get("name", "Site")), wp, pd, pd, str(planet_entry.get("key", "")), poi))
	return out

# --- target building --------------------------------------------------------------------------

## Builds the full scan target dictionary for a candidate:
## {id, kind, base_name, desc, facts, pos, system_id, body_id, meta, reward, where}
static func build_target(cand: Dictionary, sys: StarSystem, galaxy: Galaxy, discoveries: Discoveries = null) -> Dictionary:
	var kind := str(cand.get("kind", "generic"))
	var id := str(cand.get("id", ""))
	var base_name := str(cand.get("base_name", ""))
	var sid := sys.sid if sys != null else -1
	var where := _system_name(sys, discoveries) if sys != null else ""
	var meta: Dictionary = {}
	var reward := 0
	var ref: Variant = cand.get("ref", null)
	var data: Dictionary = cand.get("data", {}) if cand.get("data", {}) is Dictionary else {}
	match kind:
		"planet", "moon":
			var entry: Dictionary = ref if ref is Dictionary else {}
			var biome := str(entry.get("biome", "barren"))
			var b := _biome_def(biome)
			var det := _planet_details(sys, entry)
			var planet_label := str(entry.get("name", "Planet"))
			if kind == "moon":
				var parent_entry: Dictionary = {}
				if sys != null:
					for pe: Dictionary in sys.body_entries:
						if str(pe.get("kind", "")) == "planet" and int(pe.get("id", -1)) == int(entry.get("parent_planet_id", -1)):
							parent_entry = pe
							break
				if not parent_entry.is_empty():
					planet_label = str(parent_entry.get("name", planet_label))
			var life := float(b.get("flora_density", 0.0)) > 0.0 or float(b.get("creature_density", 0.0)) > 0.0
			var gravity := float(det.get("gravity", 0.0))
			if gravity <= 0.0:
				gravity = float(b.get("gravity", 1.0))
			reward = planet_reward(biome, kind == "moon")
			meta = {
				"body": kind,
				"biome": biome,
				"biome_name": Galaxy.biome_display(biome),
				"gravity": gravity,
				"radius": float(entry.get("radius", 0.0)),
				"seed_value": int(entry.get("seed_value", 0)),
				"planet": planet_label,
				"parent_name": planet_label if kind == "moon" else "",
				"weather": _weather_names(biome),
				"resources": _resource_names(b),
				"life": life,
				"atmosphere": _atmosphere_text(b),
				"has_ring": bool(det.get("has_ring", false)),
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"star":
			var sys_dict: Dictionary = galaxy.system(sid) if (galaxy != null and sid >= 0) else {}
			var st := str(sys_dict.get("star_type", "G"))
			var srad := 2400.0
			if sys != null and sys.star != null and is_instance_valid(sys.star):
				srad = sys.star_radius()
			reward = 40
			var temps: Dictionary = Descriptions.lore().get("star_temperatures", {})
			var colours: Dictionary = Descriptions.lore().get("star_colours", {})
			meta = {
				"star_type": st,
				"star_class": Descriptions.star_class(st),
				"temperature": int(temps.get(st, 5000)),
				"colour": str(colours.get(st, "pale")),
				"star_color": sys_dict.get("star_color", [1.0, 0.9, 0.7]),
				"radius_px": srad,
				"twist": str(sys_dict.get("twist", "")),
				"overview": bool(data.get("overview", false)),
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"station":
			var sv := ref as Vessel
			var services: Array = []
			var fac := "none"
			var econ := "frontier"
			var st_id := 0
			if sv != null and is_instance_valid(sv):
				var sv_v: Variant = sv.get_meta("services", [])
				if sv_v is Array:
					for s_v: Variant in (sv_v as Array):
						services.append(str(s_v))
				fac = str(sv.get_meta("faction", "none"))
				econ = str(sv.get_meta("economy", "frontier"))
				st_id = int(sv.get_meta("station_id", 0))
			var fac_name := Galaxy.faction_display(fac)
			reward = 60
			meta = {
				"body": "station",
				"station_id": st_id,
				"faction": fac,
				"faction_name": fac_name,
				"services": services,
				"economy": econ,
				"economy_name": _economy_name(econ),
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"wreck":
			var wv := ref as Vessel
			var w_id := 0
			var w_tier := 1
			var w_name := base_name
			if wv != null and is_instance_valid(wv):
				w_id = int(wv.get_meta("wreck_id", 0))
				w_tier = int(wv.get_meta("tier", 1))
				if wv.design != null and wv.design.name != "":
					w_name = wv.design.name
			var hints: Array = Descriptions.lore().get("wreck_cargo", [])
			var hint := "scattered scrap"
			if not hints.is_empty():
				var hi: int = TerrainGen.hash_int(sid, w_id, 0x77EC) % hints.size()
				if hi < 0:
					hi = -hi
				hint = str(hints[hi])
			reward = 200
			meta = {
				"body": "wreck",
				"wreck_id": w_id,
				"class": w_name,
				"class_label": "derelict " + w_name.to_lower(),
				"tier": w_tier,
				"hull_pct": _hull_pct(wv),
				"cargo_hint": hint,
				"faction": "derelict",
				"faction_name": "Derelict",
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"anomaly":
			var an := ref as AsteroidFieldNode.Anomaly
			var ak := "signal"
			var a_id := 0
			var ar := 900.0
			var a_seed := 0
			if an != null and is_instance_valid(an):
				ak = an.kind
				a_id = an.anomaly_id
				ar = an.radius
				a_seed = an.seed_value
			var classes: Dictionary = Descriptions.lore().get("anomaly_class", {})
			reward = 800
			meta = {
				"body": "anomaly",
				"anomaly_kind": ak,
				"classification": str(classes.get(ak, ak.replace("_", " "))),
				"anomaly_id": a_id,
				"radius": ar,
				"seed_value": a_seed,
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"ship":
			var ov: Vessel = (ref as Vessel) if (ref != null and is_instance_valid(ref) and ref is Vessel) else null
			var cls_key := _ship_class_key(ov)
			var cls_label := _ship_class_label(ov)
			var team: int = ov.team if ov != null else C.TEAM_NEUTRAL
			var fac_name2 := str(TEAM_NAMES.get(team, "Independent"))
			var hull_pct := _hull_pct(ov)
			var hostile := C.hostile(C.TEAM_PLAYER, team)
			var threat := "low - non-hostile"
			if hostile:
				threat = "high - armed and hostile" if hull_pct > 55 else "moderate - hostile, damaged"
			elif team == C.TEAM_SWARM:
				threat = "high - machine swarm"
			reward = 50
			meta = {
				"body": "ship",
				"class": cls_label,
				"ship_class": cls_label,
				"class_key": cls_key,
				"team": team,
				"faction": "player" if team == C.TEAM_PLAYER else ("meridian" if team == C.TEAM_MERIDIAN else ("rust" if team == C.TEAM_PIRATE else ("vael" if team == C.TEAM_VAEL else ("korrun" if team == C.TEAM_KORRUN else ("swarm" if team == C.TEAM_SWARM else "none"))))),
				"faction_name": fac_name2,
				"threat": threat,
				"hull_pct": hull_pct,
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"asteroid":
			var field := ref as AsteroidFieldNode
			var f_id := int(data.get("field_id", 0))
			var f_rad := 1200.0
			if field != null and is_instance_valid(field):
				f_id = field.field_id
				f_rad = field.field_radius
			var ore_names: Array = []
			for ok: String in ORE_KEYS:
				ore_names.append(ok.capitalize().replace("_", " "))
			reward = 80
			meta = {
				"body": "asteroid",
				"field_id": f_id,
				"field_radius": f_rad,
				"ore_hints": ore_names,
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"flora":
			var rec: Dictionary = ref if ref is Dictionary else {}
			var fk := str(rec.get("kind", "fern"))
			var fscan: Dictionary = rec.get("scan", {}) if rec.get("scan", {}) is Dictionary else {}
			reward = 90
			meta = {
				"body": "flora",
				"biome": str(fscan.get("biome", "")),
				"planet": str(fscan.get("planet", "")),
				"species_kind": fk,
				"species_family": "flora",
				"light": bool(rec.get("light", false)),
				"hazard": str(rec.get("hazard", "")),
				"resource": _harvest_resource(rec),
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"creature":
			var cnode := ref as Creature
			var ckind := cnode.kind_id if cnode != null and is_instance_valid(cnode) else "creature"
			reward = 350
			meta = {
				"body": "creature",
				"biome": str(cnode.planet.biome_id) if cnode != null and is_instance_valid(cnode) and cnode.planet != null else "",
				"planet": str(cnode.planet.name) if cnode != null and is_instance_valid(cnode) and cnode.planet != null else "",
				"species_kind": ckind,
				"species_family": "creature",
				"temperament": cnode.temperament if cnode != null and is_instance_valid(cnode) else "passive",
				"size_cm": int(round((cnode.size if cnode != null and is_instance_valid(cnode) else 10.0) * 14.0)),
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"mineral":
			var mt: Dictionary = ref if ref is Dictionary else {}
			var key := str(mt.get("key", "ore_ferrite"))
			var tid := int(mt.get("tile_id", 0))
			var td := DB.tile(tid)
			var drops: Dictionary = td.get("drop", {}) if td.get("drop", {}) is Dictionary else {}
			var drop_key := ""
			for dk_v: Variant in drops:
				drop_key = str(dk_v)
				break
			reward = 30
			var planet_name := _planet_name_from_cand(sys, cand)
			meta = {
				"body": "mineral",
				"ore_key": key,
				"tile_id": tid,
				"resource_id": drop_key,
				"ore_name": str(DB.res(drop_key).get("name", str(td.get("name", "ore")))) if drop_key != "" else str(td.get("name", "ore")),
				"hardness": int(td.get("hard", 1)),
				"planet": planet_name,
				"biome": _biome_from_cand(sys, cand),
				"tile_x": int(mt.get("tx", 0)),
				"tile_y": int(mt.get("ty", 0)),
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		"poi":
			var poi: Dictionary = ref if ref is Dictionary else {}
			var pk := str(poi.get("poi_kind", ""))
			if pk == "":
				pk = "ruins" if bool(poi.get("glyph", false)) or poi.has("tile_id") else str(poi.get("kind", "ruins"))
			var hides_map: Dictionary = Descriptions.lore().get("poi_hides", {})
			var planet_name2 := _planet_name_from_cand(sys, cand)
			var biome2 := _biome_from_cand(sys, cand)
			reward = 120
			meta = {
				"body": "poi",
				"poi_kind": pk,
				"glyph": bool(poi.has("tile_id")),
				"hides": str(poi.get("hides", hides_map.get(pk, "something worth a closer look"))),
				"planet": planet_name2,
				"biome": biome2,
				"tile_x": int(poi.get("tx", 0)),
				"tile_y": int(poi.get("ty", 0)),
				"system": where,
				"system_id": sid,
				"value": reward,
			}
		_:
			reward = int(Discoveries.default_reward(kind, meta))
			meta = {"body": kind, "system": where, "system_id": sid, "value": reward}
	meta["system"] = where
	meta["system_id"] = sid
	meta["value"] = reward
	meta["where"] = where
	# Description + facts from Descriptions (deterministic from the discovery id).
	var desc_meta := meta.duplicate()
	if kind == "flora" or kind == "creature":
		# Species descriptions name the planet from the scan record when present.
		if str(desc_meta.get("planet", "")) == "":
			var pn := _planet_name_from_cand(sys, cand)
			desc_meta["planet"] = pn
			if str(desc_meta.get("biome", "")) == "":
				desc_meta["biome"] = _biome_from_cand(sys, cand)
	var desc := Descriptions.describe(kind, id, base_name, desc_meta)
	var facts := Descriptions.facts(kind, id, desc_meta)
	var pos_v: Variant = cand.get("pos", Vector2.ZERO)
	var target := {
		"id": id,
		"kind": kind,
		"base_name": base_name,
		"desc": desc,
		"facts": facts,
		"pos": pos_v if pos_v is Vector2 else Vector2.ZERO,
		"system_id": sid,
		"body_id": str(cand.get("body_id", "")),
		"meta": meta,
		"reward": reward,
		"where": where,
	}
	return target

static func _economy_name(econ: String) -> String:
	var et: Variant = DB.table("economies")
	if et is Dictionary and (et as Dictionary).has(econ):
		var ev: Variant = (et as Dictionary)[econ]
		if ev is Dictionary:
			return str((ev as Dictionary).get("name", econ.capitalize()))
	return econ.capitalize()

static func _harvest_resource(rec: Dictionary) -> String:
	var hv: Variant = rec.get("harvest", {})
	if hv is Dictionary:
		return str((hv as Dictionary).get("resource", ""))
	return ""

static func _planet_name_from_cand(sys: StarSystem, cand: Dictionary) -> String:
	if sys == null:
		return ""
	var bid := str(cand.get("body_id", ""))
	for entry: Dictionary in sys.body_entries:
		if str(entry.get("key", "")) == bid:
			if str(entry.get("kind", "")) == "moon":
				for pe: Dictionary in sys.body_entries:
					if str(pe.get("kind", "")) == "planet" and int(pe.get("id", -1)) == int(entry.get("parent_planet_id", -1)):
						return str(pe.get("name", ""))
			return str(entry.get("name", ""))
	return ""

static func _biome_from_cand(sys: StarSystem, cand: Dictionary) -> String:
	if sys == null:
		return ""
	var bid := str(cand.get("body_id", ""))
	for entry: Dictionary in sys.body_entries:
		if str(entry.get("key", "")) == bid:
			return str(entry.get("biome", ""))
	return ""

# --- story hooks ------------------------------------------------------------------------------

## Story notifications for a completed scan: returns an Array of [event_name, data] pairs in the
## order the Scanner should pass them to Discoveries.notify(). Each notify advances at most one
## step, so a ruin scan can satisfy "poi_scanned" (step 3) or "word_learned" (step 5) depending
## on the active step.
static func notification_events(target: Dictionary, sys: StarSystem, galaxy: Galaxy) -> Array:
	var out: Array = []
	var kind := str(target.get("kind", ""))
	var mv: Variant = target.get("meta", {})
	var meta: Dictionary = mv if mv is Dictionary else {}
	var sid := sys.sid if sys != null else -1
	var twist := ""
	if sys != null and galaxy != null and sid >= 0 and sid < galaxy.systems.size():
		twist = str(galaxy.systems[sid].get("twist", ""))
	var id := str(target.get("id", ""))
	match kind:
		"anomaly":
			var ak := str(meta.get("anomaly_kind", ""))
			out.append(["anomaly_scanned", {"kind": ak, "id": id, "sid": sid, "name": str(target.get("base_name", ""))}])
			if ak == "cradle":
				out.append(["relic_found", {"source": "cradle", "id": id, "sid": sid}])
			if twist == "lighthouse" and (ak == "signal" or ak == "cradle"):
				out.append(["finale", {"choice": "rekindle", "id": id, "sid": sid}])
		"poi":
			var pk := str(meta.get("poi_kind", ""))
			out.append(["poi_scanned", {"kind": pk, "id": id, "sid": sid}])
			if pk == "ruins":
				out.append(["word_learned", {"species": "lanternkeepers", "word": "loama", "english": "loom", "id": id, "sid": sid}])
	return out
