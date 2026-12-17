extends RefCounted
## Redesign integration suite: fresh-save starter state, safe home, own-ship doors, roomy
## Pathfinder interior, progressive HUD/unlock gates, NPC-driven tutorial chapters, waypoints,
## node comms, crew hiring/perks (engineer, medic, scavenger, pilot autopilot, gunner), dynamic
## interior zoom, and save isolation. Boots the real galaxy main.

const MAIN_SCENE := "res://src/main.tscn"

var _main: Node = null
var _tut: TutorialGuide = null
var _crew: ShipCrew = null
var _waypoints: WaypointSystem = null
var _comms: CommsDirector = null
var _inv: Inventory = null
var _player: Player = null
var _sys: StarSystem = null

func run(t: TestCtx) -> void:
	await t.step(1)
	t.ok(Save.is_test_dir(), "headless test runs isolate saves in user://saves_test/")
	t.ok(Save.path("x").begins_with("user://saves_test/"), "save paths point at the test save directory")
	Game.galaxy_seed = Galaxy.DEFAULT_SEED
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	_main.set("forced_mode", "galaxy")
	t.tree.root.add_child(_main)
	await t.step(6)
	t.ok(Game.main == _main, "galaxy main boots")
	_player = Game.player as Player
	_sys = Game.system as StarSystem
	_inv = _main.get("inventory") as Inventory
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_crew = _main.get("ship_crew") as ShipCrew
	_waypoints = _main.get("waypoints") as WaypointSystem
	_comms = _main.get("comms_director") as CommsDirector
	if _player == null or _sys == null or _inv == null or _tut == null or _crew == null or _waypoints == null or _comms == null:
		t.ok(false, "main exposes onboarding and crew managers")
		await _cleanup(t)
		return
	t.ok(Save.providers.has("tutorial"), "tutorial save provider registered")
	t.ok(Save.providers.has("ship_crew"), "ship_crew save provider registered")
	t.ok(Game.has_meta("tutorial") and Game.has_meta("waypoints") and Game.has_meta("ship_crew"), "onboarding managers exposed via Game metadata")

	await _test_fresh_start(t)
	await _test_interior_and_zoom(t)
	await _test_tutorial_chapters(t)
	await _test_playtest_regressions(t)
	await _test_crew_perks(t)
	await _test_save_and_skip(t)
	await _cleanup(t)

func _cleanup(t: TestCtx) -> void:
	t.release_all()
	if t.tree.paused:
		t.tree.paused = false
	if _comms != null and is_instance_valid(_comms):
		_comms.clear_all()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	await t.step(4)

# =============================================================================================
# Fresh start: starter purse/kit, roomy starter ship, calm home, intro + gates
# =============================================================================================

func _test_fresh_start(t: TestCtx) -> void:
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_sys = Game.system as StarSystem
	_inv = _main.get("inventory") as Inventory
	t.eq(_inv.credits, 150, "new game starts with a small 150 cr purse")
	t.eq(_inv.count("ferrite_plate"), 4, "starter kit has 4 ferrite plates")
	t.eq(_inv.count("glass"), 2, "starter kit has 2 glass")
	t.eq(_inv.count("copper_wire"), 1, "starter kit has 1 copper wire")
	t.eq(_inv.count("medkit"), 1, "starter kit has 1 medkit")
	t.ok(_inv.bank.size() <= 6, "no debug resource dump in the starter bank (%d kinds)" % _inv.bank.size())
	t.eq(_inv.unlocked.get("wpn_railgun", false), false, "tier-2 blueprints start locked")
	var v: Vessel = _player.vessel
	t.ok(v != null and is_instance_valid(v), "player has a starter ship")
	if v != null and v.design != null:
		t.eq(v.design.name, "Wren-class Pathfinder", "galaxy starter is the roomy Wren-class Pathfinder")
		t.approx(float(v.cargo.get("warp_fuel", 0.0)), 2.0, 0.001, "starter cargo holds 2 warp fuel")
		var bounds: Rect2i = v.design.bounds()
		t.ok(bounds.size.x >= 12 and bounds.size.y >= 6, "starter hull is much larger than the old 7x4 hull (%dx%d)" % [bounds.size.x, bounds.size.y])
	t.ok(not _player.vessel.stats.is_empty(), "starter ship stats computed")
	# Persistent starting area: identical home system layout/station/spawn for every seed,
	# while planet terrain seeds and non-homeworld biomes vary per galaxy seed.
	var ga := Galaxy.generate(24680)
	var gb := Galaxy.generate(13579)
	var ha := ga.system(0)
	var hb := gb.system(0)
	var da := ga.system_details(0)
	var db := gb.system_details(0)
	t.eq(str(ha.get("name", "")), "Meridian Anchorage", "home system has a fixed name for every seed")
	t.eq(str(hb.get("name", "")), "Meridian Anchorage", "home name does not vary with the galaxy seed")
	t.eq(int(ha.get("seed", 0)), int(hb.get("seed", 0)), "home system seed (star, backdrop) is identical for every seed")
	if (ha.get("pos", Vector2.ZERO) as Vector2).distance_to(hb.get("pos", Vector2.ZERO) as Vector2) < 0.001:
		t.ok(true, "home system sits at the same galaxy-map position for every seed")
	else:
		t.ok(false, "home system galaxy position varies by seed")
	t.eq(int(da.get("homeworld_index", -1)), 1, "home system marks planet II as the homeworld")
	t.eq((da.get("home", Vector2.ZERO) as Vector2).distance_to(db.get("home", Vector2.ZERO) as Vector2) < 0.001, true, "spawn point is identical across seeds")
	t.eq(str(da.stations[0].get("name", "")), "Meridian Station", "main station is Meridian Station for every seed")
	t.eq(float(da.stations[0].get("offset", 0.0)), float(db.stations[0].get("offset", 0.0)), "station position is identical across seeds")
	t.eq(str(da.stations[1].get("name", "")), "Kade's Yard", "second home station is fixed too")
	if da.planets.size() > 1 and db.planets.size() > 1:
		t.eq(str(da.planets[1].get("biome", "")), "verdant", "homeworld is always the safe verdant planet")
		t.eq(bool(da.planets[1].get("homeworld", false)), true, "homeworld is flagged for waypoints/onboarding")
		t.ok(int(da.planets[1].get("seed_value", 0)) != int(db.planets[1].get("seed_value", 0)), "homeworld terrain seed differs per galaxy seed")
		t.ok(float(da.planets[1].get("orbit", 0.0)) == float(db.planets[1].get("orbit", 0.0)), "planet orbits stay in the same place")
	var st_spawned := _sys.station_list[0] as Vessel if _sys != null and not _sys.station_list.is_empty() else null
	if st_spawned != null and _player != null and _player.vessel != null:
		var sd := Targeting.center(_player.vessel).distance_to(Targeting.center(st_spawned))
		t.ok(sd > 500.0 and sd < 1100.0, "start ship spawns close beside Meridian Station so it is on screen (%.0f px)" % sd)
		t.eq(str(st_spawned.get_meta("station_name", "")), "Meridian Station", "home station meta uses the fixed name")
	# Fresh campaign shows the skippable intro, not free flight.
	t.ok(_tut.needs_intro(), "new game shows the onboarding intro card")
	var guide := _main.get("guide_ui") as GuideUI
	t.ok(guide != null, "GuideUI overlay exists")
	if guide != null:
		guide._layout_intro()
		var click := InputEventMouseButton.new()
		click.button_index = MOUSE_BUTTON_LEFT
		click.pressed = true
		click.position = guide._begin_rect.get_center()
		guide._input(click)
		await t.step(2)
		t.ok(_tut.is_started() and not _tut.needs_intro(), "clicking BEGIN on the intro card starts the tutorial")
		t.ok(_comms.has_call(), "Mara's first call opens after BEGIN")
		var idx0 := int(_comms.current_call().get("line_index", 0))
		var adv := InputEventKey.new()
		adv.keycode = KEY_F
		adv.physical_keycode = KEY_F
		adv.pressed = true
		guide._input(adv)
		await t.step(1)
		t.ok(int(_comms.current_call().get("line_index", 0)) > idx0 or not _comms.has_call(), "F advances the comms card")
		_comms.clear_all()
	t.eq(_tut.feature_unlocked("builder"), false, "builder is locked during the intro")
	t.eq(_tut.feature_unlocked("galaxy_map"), false, "galaxy map is locked during the intro")
	var hud := Game.hud as Hud
	t.ok(hud != null, "HUD exists")
	if hud != null:
		t.eq(hud._feature("builder"), false, "HUD hides advanced widgets during the intro")
		t.eq(hud._feature("inventory"), true, "HUD keeps basic widgets during the intro")
	# Safe home system: ambient hostile directors stay off.
	t.eq(_main.call("_ambient_waves_allowed", "pirates"), false, "home system never spawns ambient pirates")
	t.eq(_main.call("_ambient_waves_allowed", "fleets"), false, "home system never spawns ambient fleets")
	var director := Game.director as AIDirector
	var fdir: Variant = Game.get_meta("fleet_director") if Game.has_meta("fleet_director") else null
	if director != null:
		t.eq(director.auto_waves, false, "AIDirector auto waves disabled at start")
	if fdir is FleetDirector and is_instance_valid(fdir):
		t.eq((fdir as FleetDirector).auto_waves, false, "FleetDirector auto waves disabled at start")

# =============================================================================================
# Interior space + dynamic zoom
# =============================================================================================

func _test_interior_and_zoom(t: TestCtx) -> void:
	var v: Vessel = _player.vessel
	var inter: ShipInterior = v.get_interior()
	t.ok(inter != null, "starter ship builds an interior")
	if inter == null:
		return
	t.ok(inter.rooms.size() >= 7, "Pathfinder interior has at least 7 rooms (got %d)" % inter.rooms.size())
	var has_cargo := false
	var has_bunk := false
	var has_medbed := false
	var has_core := false
	for p_v: Variant in inter.props:
		var kind := str((p_v as Dictionary).get("kind", ""))
		if kind == "prop_crate":
			has_cargo = true
		elif kind == "prop_bunk":
			has_bunk = true
		elif kind == "prop_medbed":
			has_medbed = true
		elif kind == "prop_core":
			has_core = true
	t.ok(has_cargo, "interior has cargo crate props to loot")
	t.ok(has_bunk, "interior has quarters bunks")
	t.ok(has_medbed, "interior has medbay beds")
	t.ok(has_core, "interior has reactor cores")
	var hp := OnFootPlayer.find_helm_prop(inter)
	t.ok(not hp.is_empty(), "interior has a helm prop")
	# Dynamic interior zoom: standing still eases in, wheel zooms in much further.
	var ok := _player.enter_on_foot()
	await t.step(2)
	t.ok(ok and _player.state == Player.State.ON_FOOT, "player can step into the roomy interior")
	var cam := Game.camera as CameraRig
	if cam != null:
		t.ok(cam.is_interior_view(), "camera recognises the interior view")
		var z0: float = cam.zoom_goal()
		await t.step(80)
		var z1: float = cam.zoom_goal()
		t.ok(z1 > z0 + 0.2, "standing still zooms in to show detail (%.2f -> %.2f)" % [z0, z1])
		for i in 6:
			cam.nudge_zoom(1)
		t.ok(cam.zoom_goal() > 6.0, "interior wheel zoom reaches close-up detail levels (%.2f)" % cam.zoom_goal())
		cam.reset_zoom_nudge()
	_player.sit_at_helm()
	await t.step(2)
	t.eq(_player.state, Player.State.PILOT, "sitting at the helm returns to PILOT")

# =============================================================================================
# Tutorial chapters walked through with real events / state
# =============================================================================================

func _advance(t: TestCtx, expect_next: String, msg: String) -> void:
	await t.step(3)
	t.eq(str(_tut.current_step().get("id", "")), expect_next, msg)

func _test_tutorial_chapters(t: TestCtx) -> void:
	# The intro was started by the BEGIN click in _test_fresh_start.
	t.ok(_tut.is_started() and not _tut.needs_intro(), "tutorial was started from the intro card")
	t.eq(str(_tut.current_step().get("id", "")), "dock", "first objective is docking at Meridian Station")
	t.eq(str(_tut.objective_title()), "Dock at Meridian Station", "objective title is visible for the HUD card")
	_comms.clear_all()
	# Waypoint points at the station.
	var wp := _waypoints.resolve(_player)
	t.ok(bool(wp.get("valid", false)), "objective waypoint resolves")
	var station := _sys.station_list[0] as Vessel
	if station != null and wp.has("world_pos"):
		t.approx((wp["world_pos"] as Vector2).distance_to(Targeting.center(station)), 0.0, 1.0, "dock waypoint sits on the station")
	# Step 0: dock.
	Ev.emit("docked", {"vessel": _player.vessel, "target": station})
	await _advance(t, "leave_cockpit", "docking advances to leaving the cockpit")
	t.ok(not _tut.feature_unlocked("builder") and not _tut.feature_unlocked("radar") and not _tut.feature_unlocked("missions"), "early chapter gates stay locked")
	t.eq(_tut.feature_unlocked("scan"), false, "scanner is still locked during chapter 0")
	# Chapter 0 completion grants the Guild advance.
	var before_credits := _inv.credits
	# Step 1: leave cockpit.
	t.ok(_player.enter_on_foot(), "entering on foot succeeds")
	await _advance(t, "explore_ship", "leaving the cockpit advances the tutorial")
	# Step 2: explore two other rooms.
	var v: Vessel = _player.vessel
	var ch: Character = _player.character
	var inter: ShipInterior = v.get_interior()
	var helm_room := int(OnFootPlayer.find_helm_prop(inter).get("room", -1))
	var visited := 0
	for rid_v: Variant in inter.rooms:
		var rid: int = int(rid_v)
		if rid == helm_room:
			continue
		var c_v: Variant = (inter.rooms[rid_v] as Dictionary).get("center", null)
		if c_v is Vector2:
			ch.set_vessel(v, c_v as Vector2)
			await t.step(2)
			visited += 1
			if visited >= 2:
				break
	await t.step(3)
	t.eq(str(_tut.current_step().get("id", "")), "sit_helm", "visiting two other rooms advances to returning to the helm")
	# Step 3: walk back to the helm and sit (sitting requires standing at the helm).
	if _player.character != null:
		_player.character.set_vessel(v, OnFootPlayer.helm_stand_spot(inter))
		await t.step(2)
	var sat: bool = _player.sit_at_helm()
	await t.step(3)
	t.ok(sat, "player can sit back at the helm")
	await _advance(t, "station_services", "sitting at the helm completes the interior lesson")
	# Step 4: open services.
	Ev.emit("screen_opened", {"name": "services", "node": null, "args": {}})
	await _advance(t, "scan_derelict", "opening station services advances to the first salvage contract")
	t.eq(_inv.credits, before_credits + 100, "finishing chapter 0 pays the 100 cr Guild advance")
	t.eq(_tut.chapter(), 1, "chapter is now Scrap & Craft")
	t.eq(_tut.feature_unlocked("scan"), true, "scanner unlocks from chapter 1")
	# Staged tutorial derelict exists near the station for chapter 1.
	var derelict: Vessel = _main.call("_staged_vessel", "tutorial_derelict") as Vessel
	t.ok(derelict != null and is_instance_valid(derelict), "a tutorial derelict is staged in chapter 1")
	t.ok(derelict != null and bool(derelict.get_meta("tutorial_derelict", false)), "staged derelict is tagged")
	if derelict != null:
		var dinter: ShipInterior = derelict.get_interior()
		var has_crate := false
		for dp_v: Variant in (dinter.props if dinter != null else []):
			if str((dp_v as Dictionary).get("kind", "")) == "prop_crate":
				has_crate = true
		t.ok(has_crate, "staged derelict has a searchable cargo crate")
		t.ok(dinter != null and not OnFootPlayer.find_helm_prop(dinter).is_empty(), "staged derelict has a claimable helm")
	await t.step(2)
	t.ok(_comms.has_call(), "Mara calls with the next job when chapter 1 begins")
	_comms.clear_all()
	# Step 5: scan.
	Ev.emit("scan_completed", {"id": "test", "new": true})
	await _advance(t, "dock_derelict", "scanning advances to docking the derelict")
	# Step 6: dock with derelict.
	if derelict != null:
		Ev.emit("docked", {"vessel": _player.vessel, "target": derelict})
	await _advance(t, "board_loot", "docking the derelict advances to boarding")
	# Step 7: loot a crate (also credits the Inventory).
	Ev.emit("loot", {"items": {"ferrite_plate": 2}, "vessel": derelict, "by": _player.character})
	await _advance(t, "return_station", "looting a crate advances to returning to the station")
	# Step 8: return to station.
	Ev.emit("docked", {"vessel": _player.vessel, "target": station})
	await _advance(t, "land_planet", "docking the station advances to the homeworld landing")
	# Step 9: land.
	Ev.emit("player_landed", {"planet": null, "pos": Vector2.ZERO, "name": "Homeworld"})
	await _advance(t, "leave_ship_surface", "landing advances to stepping onto the surface")
	# Step 10: step onto surface (character with no vessel).
	_player.enter_on_foot()
	await t.step(2)
	if _player.character != null:
		_player.character.set_vessel(null, Vector2.ZERO)
	await _advance(t, "mine_ore", "stepping outside advances to mining")
	# Step 11: mine ore (raw ore enters the inventory).
	_inv.add("ferrite_ore", 2)
	await _advance(t, "craft", "mining ore advances to refining")
	# Step 12: craft.
	Ev.emit("crafted", {"recipe": "ferrite_plate", "times": 1})
	await _advance(t, "return_to_ship", "crafting advances to boarding and taking off")
	t.eq(_tut.chapter(), 1, "still in Scrap & Craft until the ship is back in orbit")
	# Step 12b: take off back to orbit (guided ascent completes via player_took_off).
	Ev.emit("player_took_off", {"planet": null, "name": "Homeworld"})
	await _advance(t, "open_builder", "taking off advances to the First Refit chapter")
	t.eq(_tut.chapter(), 2, "chapter is now First Refit")
	t.eq(_tut.feature_unlocked("builder"), true, "builder unlocks in chapter 2")
	t.eq(_inv.unlocked.get("wpn_railgun", false), true, "chapter 1 reward unlocks the Railgun blueprint")
	if Game.hud is Hud:
		t.eq((Game.hud as Hud)._feature("builder"), true, "HUD reveals builder-stage widgets")
	# Return the player to PILOT in a fresh ship for the space steps.
	_player.respawn()
	await t.step(4)
	_player = Game.player as Player
	# Step 13: open builder.
	Ev.emit("screen_opened", {"name": "builder", "node": null, "args": {}})
	await _advance(t, "apply_refit", "opening the builder advances")
	# Step 14: apply refit.
	Ev.emit("screen_closed", {"name": "builder", "data": {"saved": true, "design": null}})
	await _advance(t, "open_tactical", "applying a refit advances to the First Blood chapter")
	t.eq(_tut.chapter(), 3, "chapter is now First Blood")
	t.eq(_tut.feature_unlocked("tactical"), true, "tactical map unlocks in chapter 3")
	t.eq(_tut.feature_unlocked("crew"), true, "crew panel unlocks in chapter 3")
	var training: Vessel = _main.call("_staged_vessel", "tutorial_training") as Vessel
	t.ok(training != null and is_instance_valid(training), "a training drone is staged in chapter 3")
	# Step 15: tactical map.
	Ev.emit("screen_opened", {"name": "tactical", "node": null, "args": {}})
	await _advance(t, "destroy_target", "opening the tactical map advances to the drone")
	# Step 16: destroy training drone.
	if training != null:
		Ev.emit("vessel_destroyed", {"vessel": training})
	await _advance(t, "defeat_pirate", "destroying the training drone advances to the pirate scout")
	var scout: Vessel = _main.call("_staged_vessel", "tutorial_pirate") as Vessel
	t.ok(scout != null and is_instance_valid(scout), "a pirate scout is staged for the gunnery lesson")
	# Step 17: destroy pirate scout.
	if scout != null:
		Ev.emit("vessel_destroyed", {"vessel": scout})
	await _advance(t, "hire_crew", "destroying the scout advances to hiring a crew member")
	# Step 18: hire crew (free grant for the test, real paid hire tested separately).
	t.eq(_crew.grant_role_free("medic"), true, "a specialist can be granted free as a reward")
	await _advance(t, "set_waypoint", "hiring a specialist advances to the Living Ship chapter")
	t.eq(_tut.chapter(), 4, "chapter is now Living Ship")
	t.eq(_tut.feature_unlocked("board"), true, "claiming/boarding unlocks in chapter 4")
	t.eq(_tut.feature_unlocked("fleet"), true, "fleet unlocks in chapter 4")
	t.eq(_inv.unlocked.get("drone_bay", false), true, "chapter 3 reward unlocks the Drone Bay blueprint")
	# Step 19: set custom waypoint via the waypoint system (tactical map G does this).
	_waypoints.set_custom(Vector2(400.0, 200.0), "Test waypoint")
	await _advance(t, "board_pirate", "setting a waypoint advances to boarding")
	_crew.cancel_autopilot()
	var hulk: Vessel = _main.call("_staged_vessel", "tutorial_boarding") as Vessel
	t.ok(hulk != null and is_instance_valid(hulk), "a raider hulk is staged for boarding")
	# Step 20: loot aboard the raider.
	Ev.emit("loot", {"items": {"circuits": 1}, "vessel": hulk, "by": _player.character})
	await _advance(t, "claim_ship", "looting the raider advances to claiming it")
	# Step 21: claim ship.
	Ev.emit("vessel_claimed", {"vessel": hulk})
	await _advance(t, "warp", "claiming a ship advances to The Signal chapter")
	t.eq(_tut.chapter(), 5, "chapter is now The Signal")
	t.eq(_tut.feature_unlocked("galaxy_map"), true, "galaxy map unlocks in chapter 5")
	t.eq(_tut.feature_unlocked("missions"), true, "mission board unlocks in chapter 5")
	t.eq(_tut.feature_unlocked("economy_hud"), true, "contract/credits HUD unlocks in chapter 5")
	t.eq(_inv.unlocked.get("shield_l", false), true, "chapter 4 reward unlocks the Large Shield blueprint")
	# Step 22: warp.
	Ev.emit("warp", {"from": 0, "to": 1})
	await _advance(t, "scan_signal", "warping advances to scanning a world")
	# Step 23: scan in the new system.
	Ev.emit("scan_completed", {"id": "sig", "new": true})
	await t.step(4)
	t.ok(_tut.is_completed() and not _tut.is_started(), "tutorial completes after the signal scan")
	t.eq(_tut.chapter(), 6, "free play chapter reached")
	for feat: String in ["builder", "galaxy_map", "missions", "board", "fleet", "bases", "ambient_threats", "radar", "targeting", "logbook", "signal_trail", "economy_hud", "market", "crew"]:
		t.eq(_tut.feature_unlocked(feat), true, "feature '%s' fully unlocked after onboarding" % feat)
	t.eq(_waypoints.has_objective(), false, "objective waypoint clears when onboarding ends")
	t.eq(_inv.credits, 150 + 100 + 250 + 150 + 300 + 350 + 500, "all chapter rewards paid out (1800 cr total)")
	if Game.hud is Hud:
		t.eq((Game.hud as Hud)._feature("economy_hud"), true, "HUD shows all systems unlocked after onboarding")

# =============================================================================================
# End-to-end playtest regressions (assisted dock, F/pause latching, builder apply, mine->craft,
# warp fuel/cargo preservation, claimed hulk cleanup, chapter 3/5 staging)
# =============================================================================================

func _step_index(id: String) -> int:
	for i in TutorialGuide.STEPS.size():
		if str((TutorialGuide.STEPS[i] as Dictionary).get("id", "")) == id:
			return i
	return -1

func _step_def(id: String) -> Dictionary:
	for st_v: Variant in TutorialGuide.STEPS:
		if str((st_v as Dictionary).get("id", "")) == id:
			return st_v as Dictionary
	return {}

func _vessel_hp_total(v: Vessel) -> float:
	var total := 0.0
	if v == null or not is_instance_valid(v) or v.design == null:
		return total
	for uid_v: Variant in v.design.parts.keys():
		total += v.part_hp(int(uid_v))
	return total

func _test_playtest_regressions(t: TestCtx) -> void:
	t.eq(TutorialGuide.STEPS.size(), 26, "tutorial defines all 26 onboarding steps")
	t.ok(str(_step_def("warp").get("hint", "")).find("Pathfinder") >= 0 and str(_step_def("warp").get("hint", "")).find("helm") >= 0, "warp step hint points at the Pathfinder helm")
	t.ok(str(_step_def("return_station").get("hint", "")).find("Own helm") >= 0, "return_station hint explains walking back to the own helm")
	t.ok(str(_step_def("mine_ore").get("hint", "")).find("Ferrite") >= 0, "mine_ore hint names refine-able veins")

	# --- assisted docking from a plain approach, plus first-F service opening ---
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_sys = Game.system as StarSystem
	_inv = _main.get("inventory") as Inventory
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_comms = _main.get("comms_director") as CommsDirector
	# Intro/comms cards block weapon fire (clicking a card to advance must not shoot a docked station).
	var guide := _main.get("guide_ui") as GuideUI
	if guide != null:
		guide._process(0.016)
		t.eq(GuideUI.fire_blocked(), true, "intro card blocks weapon fire")
		Input.action_press("fire")
		await t.step(2)
		Input.action_release("fire")
		t.eq((_player.vessel.control.get("fire", {}) as Dictionary).is_empty(), true, "holding fire under the intro does not arm ship weapons")
	_tut.start_tutorial(false)
	_comms.clear_all()
	await t.step(2)
	if guide != null:
		guide._process(0.016)
		t.eq(GuideUI.fire_blocked(), false, "closing the intro/comms clears the fire block")
	var station := _sys.station_list[0] as Vessel
	_player.place_ship(Targeting.center(station) + Vector2(-560.0, 0.0), 0.0)
	await t.step(4)
	t.eq(_player.boarding.has_candidate(), true, "assisted docking offers a candidate near the station hull")
	t.eq(bool(_player.boarding.candidate.get("assisted", false)), true, "close-range fallback candidate is flagged assisted")
	t.eq(_player.boarding.candidate_vessel, station, "assisted candidate targets the station")
	t.eq(_player.prompt_text(), "F: Dock", "assisted candidate shows F: Dock")
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(72)
	t.ok(Boarding.is_docked(_player.vessel), "F completes the assisted guided dock")
	t.eq(str(_tut.current_step().get("id", "")), "leave_cockpit", "assisted dock advances the tutorial to leave_cockpit")
	# Docked controls must be neutral: holding thrust/turn/fire cannot tow/rotate the station or shoot it.
	var st_pos0 := station.global_position
	var st_rot0 := station.global_rotation
	var st_hp0 := _vessel_hp_total(station)
	var pv_docked: Vessel = _player.vessel
	Input.action_press("fire")
	Input.action_press("turn_right")
	Input.action_press("thrust_fwd")
	await t.step(90)
	Input.action_release("fire")
	Input.action_release("turn_right")
	Input.action_release("thrust_fwd")
	await t.step(6)
	t.lt(station.global_position.distance_to(st_pos0), 0.5, "docked ship input does not tow the station (moved %.2f px)" % station.global_position.distance_to(st_pos0))
	t.lt(absf(angle_difference(st_rot0, station.global_rotation)), deg_to_rad(0.25), "docked ship input does not rotate the station")
	t.approx(_vessel_hp_total(station), st_hp0, 0.01, "docked ship fire input does not damage the station")
	t.ok(Boarding.is_docked(pv_docked), "ship stays cleanly docked after mashing docked controls")
	if is_instance_valid(pv_docked):
		var ctrl: Dictionary = pv_docked.control
		t.ok((ctrl.get("thrust", Vector2.ZERO) as Vector2).length() < 0.01 and absf(float(ctrl.get("turn", 0.0))) < 0.01 and (ctrl.get("fire", {}) as Dictionary).is_empty(), "docked vessel controls stay neutral")
	# sit_at_helm resets the interact latch so the very first F tap opens services
	_player.enter_on_foot()
	await t.step(2)
	_player.set("_f_consumed", true)
	var sat := _player.sit_at_helm()
	t.ok(sat, "player sits at helm")
	t.eq(bool(_player.get("_f_consumed")), false, "sit_at_helm clears the stale F latch")
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(4)
	var ui := Game.ui as ScreenManager
	t.ok(ui.is_open("services"), "the first docked F tap after sitting opens Station Services")
	ui.close_all()
	t.ok(int(_player.get("_map_block_frame")) >= Engine.get_physics_frames() + 1, "closing a screen arms the short pause/toggle block")
	await t.step(4)
	# A guide-consumed F press is ignored by the pilot interaction latch
	GuideUI._interact_block_frame = Engine.get_physics_frames() + 2
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(3)
	t.eq(ui.is_open("services"), false, "interact blocked by the guide UI does not open Station Services")
	await t.step(4)
	Input.action_press("interact")
	await t.step(2)
	Input.action_release("interact")
	await t.step(4)
	t.ok(ui.is_open("services"), "after the guide block expires the next F tap opens Station Services")
	ui.close_all()
	await t.step(4)

	# --- one builder visit + Apply completes open_builder and apply_refit together ---
	_tut._step = _step_index("open_builder")
	_tut._enter_step(_tut._step, false)
	_comms.clear_all()
	await t.step(2)
	Ev.emit("screen_opened", {"name": "builder", "node": null, "args": {}})
	Ev.emit("screen_closed", {"name": "builder", "data": {"saved": true, "design": null}})
	await t.step(4)
	t.eq(str(_tut.current_step().get("id", "")), "open_tactical", "one builder session + Apply completes both refit lessons")
	t.eq(_tut.chapter(), 3, "single-visit builder refit reaches chapter 3")
	_comms.clear_all()

	# --- builder refuses removing the loaner Warp Drive during onboarding ---
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_sys = Game.system as StarSystem
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_comms = _main.get("comms_director") as CommsDirector
	_tut.start_tutorial(false)
	_comms.clear_all()
	await t.step(2)
	var bscr: Node = _player.open_builder()
	await t.step(2)
	t.ok(bscr != null, "builder opens in regression setup")
	if bscr != null:
		var model: Variant = bscr.get("model")
		if model != null:
			var bm := model as BuilderModel
			bm.remove_at(Vector2i(1, 4))
			bscr.call("refresh_now")
			var val: Dictionary = bscr.get("_last_validation")
			var errs: Array = val.get("errors", []) as Array
			var has_rule := false
			for e_v: Variant in errs:
				if str(e_v).find("Warp Drive") >= 0:
					has_rule = true
			t.eq(has_rule, true, "builder blocks removing the loaner Warp Drive during onboarding")
		bscr.call("cancel")
		await t.step(3)

	# --- mine_ore only advances once a refine recipe is craftable ---
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_inv = _main.get("inventory") as Inventory
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_comms = _main.get("comms_director") as CommsDirector
	_tut.start_tutorial(false)
	_comms.clear_all()
	_tut._step = _step_index("mine_ore")
	_tut._enter_step(_tut._step, false)
	await t.step(2)
	t.eq(_tut.call("_has_refine_ready"), false, "fresh starter bank has no refine recipe ready")
	_inv.add("water_ice", 2)
	await t.step(3)
	t.eq(str(_tut.current_step().get("id", "")), "mine_ore", "mining only Gas Ice (needs Sulfur) does not advance into a dead-end craft step")
	_inv.add("ferrite_ore", 2)
	await t.step(3)
	t.eq(str(_tut.current_step().get("id", "")), "craft", "mining a refine-able ore advances to craft")

	# --- warp fuel stays aboard station docking and survives a refit cargo copy ---
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_sys = Game.system as StarSystem
	_inv = _main.get("inventory") as Inventory
	var pv: Vessel = _player.vessel
	_inv.on_docked({"vessel": pv, "target": _sys.station_list[0]})
	t.eq(int(pv.cargo.get("warp_fuel", 0)), 2, "station auto-store keeps warp fuel aboard the ship")
	var rebuilt: Vessel = _player.rebuild_vessel(pv.design)
	t.ok(rebuilt != null, "refit rebuild returns a vessel")
	if rebuilt != null:
		t.eq(int(rebuilt.cargo.get("warp_fuel", 0)), 2, "refit rebuild preserves warp fuel cargo")

	# --- warp lesson repairs a broken Warp Drive and supplies one jump of fuel ---
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_comms = _main.get("comms_director") as CommsDirector
	_tut.start_tutorial(false)
	_comms.clear_all()
	var wv: Vessel = _player.vessel
	for uid_v: Variant in wv.design.parts.keys():
		var uid := int(uid_v)
		var wp: Dictionary = wv.design.parts[uid_v]
		if int((DB.parts.get(str(wp.get("def", "")), {}) as Dictionary).get("warp_range", 0)) > 0:
			wv.hp[uid] = 0.0
	wv.cargo.clear()
	_tut._step = _step_index("warp")
	_tut._enter_step(_tut._step, false)
	var ws_after := _player.warp_stats()
	t.eq(bool(ws_after.get("can_warp", false)), true, "entering the warp lesson restores a usable Warp Drive and jump fuel")

	# --- chapter 3 targets spawn near the pilot, are fragile, and are not dockable ---
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_comms = _main.get("comms_director") as CommsDirector
	_tut.start_tutorial(false)
	_comms.clear_all()
	_tut._step = _step_index("destroy_target")
	_tut._enter_step(_tut._step, false)
	await t.step(36)
	var training := _main.call("_staged_vessel", "tutorial_training") as Vessel
	t.ok(training != null and is_instance_valid(training), "chapter 3 training drone is staged")
	if training != null:
		var dist := Targeting.center(training).distance_to(_player.vessel_center())
		t.ok(dist < 800.0, "training drone spawns near the pilot (%.0f px)" % dist)
		var ratio := 9.0
		for uid2_v: Variant in training.design.parts.keys():
			var uid2 := int(uid2_v)
			var mx := training.part_hp_max(uid2)
			if mx > 0.0:
				ratio = minf(ratio, float(training.hp.get(uid2, 0.0)) / mx)
		t.ok(ratio <= 0.35, "training drone hull is weakened for a quick first kill (%.2f max hp ratio)" % ratio)
	t.eq(_player.boarding.has_candidate(), false, "practice targets are never offered as dock candidates")

	# --- claiming the staged raider keeps the claimed hulk after chapter cleanup ---
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_comms = _main.get("comms_director") as CommsDirector
	_tut.start_tutorial(false)
	_comms.clear_all()
	_tut._step = _step_index("claim_ship")
	_tut._enter_step(_tut._step, false)
	await t.step(36)
	var hulk := _main.call("_staged_vessel", "tutorial_boarding") as Vessel
	t.ok(hulk != null and is_instance_valid(hulk), "chapter 4 raider hulk is staged")
	if hulk != null:
		Ev.emit("vessel_claimed", {"vessel": hulk})
		await t.step(6)
		t.ok(is_instance_valid(hulk) and not hulk.is_queued_for_deletion(), "claimed raider hulk survives tutorial staging cleanup")
		t.eq(str(_tut.current_step().get("id", "")), "warp", "claiming the raider advances to the warp lesson")
		t.eq(hulk.team, C.TEAM_PLAYER, "claimed raider stays on the player team")

	# --- chapter 5 signal echo is staged near the arrival point ---
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_waypoints = _main.get("waypoints") as WaypointSystem
	_comms = _main.get("comms_director") as CommsDirector
	_tut.start_tutorial(false)
	_comms.clear_all()
	_tut._step = _step_index("scan_signal")
	_tut._enter_step(_tut._step, false)
	await t.step(36)
	var sig := _main.call("_staged_vessel", "tutorial_signal") as Vessel
	t.ok(sig != null and is_instance_valid(sig), "chapter 5 signal echo wreck is staged")
	var sig_wp := _waypoints.resolve(_player)
	t.eq(str(sig_wp.get("label", "")), "Signal echo", "scan_signal waypoint labels the staged signal echo")
	t.ok(float(sig_wp.get("distance", 99999.0)) < 1000.0, "scan_signal waypoint is close to the player (%.0f px)" % float(sig_wp.get("distance", 99999.0)))
	_comms.clear_all()

# =============================================================================================
# Crew perks
# =============================================================================================

func _test_crew_perks(t: TestCtx) -> void:
	_crew.reset()
	_main.call("new_game", Galaxy.DEFAULT_SEED, 0)
	await t.step(4)
	_player = Game.player as Player
	_sys = Game.system as StarSystem
	_inv = _main.get("inventory") as Inventory
	_tut = _main.get("tutorial_guide") as TutorialGuide
	_crew = _main.get("ship_crew") as ShipCrew
	_waypoints = _main.get("waypoints") as WaypointSystem
	_comms = _main.get("comms_director") as CommsDirector
	if _comms != null:
		_comms.clear_all()
	# Skip onboarding so every input/system is available for the perk checks.
	_tut.start_tutorial(true)
	await t.step(2)
	t.eq(_tut.feature_unlocked("builder"), true, "skipping onboarding unlocks all systems")
	t.eq(_tut.is_skipped(), true, "tutorial is marked skipped")
	t.eq(_tut.needs_intro(), false, "intro stays dismissed after skipping")
	# Roster + credits.
	_inv.credits = 1000
	var before := _inv.credits
	t.eq(_crew.hire_role("engineer", _inv), true, "hiring an engineer succeeds")
	t.eq(_inv.credits, before - 200, "engineer costs 200 cr")
	t.eq(_crew.hire_role("engineer", _inv), false, "cannot hire the same role twice")
	t.eq(_crew.has_role("engineer"), true, "engineer is on the roster")
	t.eq(_crew.assigned_list().size(), 1, "one crew member assigned")
	t.eq(_crew.hire_role("scavenger", _inv), true, "hiring a scavenger succeeds")
	t.eq(_crew.hire_role("medic", _inv), true, "hiring a medic succeeds")
	t.eq(_crew.hire_role("pilot", _inv), true, "hiring a pilot succeeds")
	t.eq(_crew.hire_role("gunner", _inv), true, "hiring a gunner succeeds")
	t.eq(_crew.assigned_list().size(), 5, "all five specialists hired")
	# Onboard characters appear inside the ship at their posts.
	var v: Vessel = _player.vessel
	await t.step(20)
	var inter: ShipInterior = v.get_interior()
	var found_roles: Dictionary = {}
	if inter != null:
		for occ_v: Variant in inter.occupants:
			if occ_v is Character and is_instance_valid(occ_v) and (occ_v as Character).team == C.TEAM_PLAYER:
				var role_meta := str((occ_v as Character).get_meta("crew_role", ""))
				if role_meta != "":
					found_roles[role_meta] = true
	for rid: String in ["pilot", "gunner", "engineer", "medic", "scavenger"]:
		t.ok(found_roles.has(rid), "crew member '%s' stands inside the player's ship" % rid)
	# crew_near finds a crew member for the talk prompt.
	if inter != null:
		var cpos_v: Variant = _crew.role_post(inter, "medic")
		var near := _crew.crew_near(inter, cpos_v as Vector2, 20.0)
		t.eq(str(near.get("role", "")), "medic", "crew_near finds the medic at the medbay post")
	# Engineer: damaged part repairs over time.
	var any_uid := 0
	if v != null and v.design != null:
		for uid_v: Variant in v.design.parts:
			var uid := int(uid_v)
			if v.part_hp_max(uid) > 0.0:
				any_uid = uid
				break
	if any_uid != 0:
		var mx := v.part_hp_max(any_uid)
		v.hp[any_uid] = mx * 0.5
		var hp0: float = v.part_hp(any_uid)
		await t.step(60)
		t.gt(v.part_hp(any_uid), hp0 + 0.3, "engineer repairs damaged hull over time (%.2f -> %.2f)" % [hp0, v.part_hp(any_uid)])
	else:
		t.ok(false, "starter ship has a repairable part")
	# Medic: heals the player on foot aboard.
	t.ok(_player.enter_on_foot(), "player steps on foot for medic test")
	await t.step(2)
	if _player.character != null:
		_player.character.hp = 50.0
		await t.step(45)
		t.gt(_player.character.hp, 50.5, "medic heals the player on foot (%.2f hp)" % _player.character.hp)
	_player.sit_at_helm()
	await t.step(2)
	# Scavenger: +25% yield.
	t.approx(_crew.salvage_yield_mult(), 1.25, 0.001, "scavenger salvage multiplier is 1.25")
	var boosted := _crew.apply_scavenge({"ferrite_plate": 4})
	t.ok(int(boosted.get("ferrite_plate", 0)) >= 5, "scavenger boosts crate loot yield (%s)" % str(boosted))
	# Pilot: autopilot to a custom waypoint steers the ship.
	v = _player.vessel
	t.ok(v != null and is_instance_valid(v), "player has a ship for autopilot")
	if v != null:
		# Open space to the 'south' of the station, ship facing the destination.
		var origin := _sys.main_station_pos + Vector2(1800.0, 1600.0)
		_player.place_ship(origin, 0.0)
		await t.step(3)
		v.linear_velocity = Vector2.ZERO
		v.angular_velocity = 0.0
		var dest := origin + Vector2(700.0, 0.0)
		_waypoints.set_custom(dest, "Autopilot test")
		await t.step(3)
		t.ok(_crew.autopilot_active(), "setting a waypoint engages the pilot crew autopilot")
		var d0: float = Targeting.center(v).distance_to(dest)
		await t.step(50)
		var d1: float = Targeting.center(v).distance_to(dest)
		t.ok(d1 < d0 - 5.0, "autopilot flies toward the destination (%.0f -> %.0f px)" % [d0, d1])
		_crew.cancel_autopilot("test")
		_waypoints.clear_custom()
		await t.step(2)
		t.eq(_crew.autopilot_active(), false, "cancelling autopilot stops the perk")
	# Gunner: auto-fires at a hostile ship directly ahead.
	v = _player.vessel
	if v != null:
		# Spawn a passive hostile right in front of the ship.
		var target := Vessel.new()
		target.name = "GunnerTestTarget"
		_sys.add_child(target)
		var td := ExampleDesigns.starter_drone()
		td.name = "Gunner Test Target"
		target.setup(td, {"team": C.TEAM_PIRATE, "pos": Targeting.center(v) + Vector2(520.0, 0.0), "rot": 0.0})
		target.linear_velocity = Vector2.ZERO
		target.angular_velocity = 0.0
		await t.step(3)
		var thp0 := 0.0
		if is_instance_valid(target) and target.design != null:
			thp0 = target.shield
			for uid_v2: Variant in target.design.parts:
				thp0 += target.part_hp(int(uid_v2))
		await t.step(90)
		var thp1 := 0.0
		var gone: bool = not is_instance_valid(target) or target.is_queued_for_deletion()
		if not gone and target.design != null:
			thp1 = target.shield
			for uid_v3: Variant in target.design.parts:
				thp1 += target.part_hp(int(uid_v3))
		t.ok(gone or thp1 < thp0 - 0.5, "gunner auto-fires and damages the hostile ship (%.1f -> %.1f)" % [thp0, thp1])
		if is_instance_valid(target):
			target.queue_free()
		_crew._clear_gunner_meta()
		await t.step(2)

func _test_save_and_skip(t: TestCtx) -> void:
	# Save providers round-trip the crew roster and tutorial state.
	var crew_snap := _crew.save_data()
	_crew.fire_role("engineer")
	t.eq(_crew.has_role("engineer"), false, "firing removes the engineer")
	_crew.load_data(crew_snap)
	t.eq(_crew.has_role("engineer"), true, "crew roster restored from save data")
	# Tutorial save/load mid-progress.
	_tut.reset()
	_tut.start_tutorial(false)
	await t.step(2)
	Ev.emit("docked", {"vessel": _player.vessel, "target": _sys.station_list[0]})
	await t.step(3)
	var snap := _tut.save_data()
	var step_before := str(_tut.current_step().get("id", ""))
	_tut.reset()
	t.eq(_tut.needs_intro(), true, "reset returns to the intro card")
	_tut.load_data(snap)
	t.eq(str(_tut.current_step().get("id", "")), step_before, "tutorial step restored from save data")
	t.eq(_tut.is_started(), true, "tutorial started flag restored")
	_comms.clear_all()
	# Skip via intro choice also works.
	_tut.reset()
	_tut.start_tutorial(true)
	t.eq(_tut.feature_unlocked("galaxy_map"), true, "skipping from reset unlocks everything")
