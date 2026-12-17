extends RefCounted
## Performance regression suite: count-based / deterministic assertions for the CPU-bottleneck
## fixes and the adaptive performance safety net.
##   - Settings frame-time watchdog (warm-up, rise, hysteresis, recovery, 7 FPS -> tier 3)
##   - GI / GIBridge adaptive quality tiers + pass mode transitions
##   - Fx adaptive tier (lights, shadows, glow, particle density) and instant recovery
##   - GIBridge terrain/flora cache (no per-frame tile scans; invalidated by edits/camera moves)
##   - BaseView redraw throttling, cached origins / ore-glow veins, lamp lights dropped under load
##   - SurfaceWalk ship-footprint cache reuse
##   - ChunkStore stream fast path + TileWorld revision counter
##   - Real-main landed-base smoke check: bridge cache hits while GI runs

const MAIN_SCENE := "res://src/main.tscn"
const Common := preload("res://tests/scenarios/base_scene_common.gd")
const SETTING_KEYS: Array[String] = [
	"gfx_preset", "gi", "shadows", "glow", "particles", "debris", "res_scale", "auto_perf", "fps_cap",
	"path_tracing", "ray_tracing", "upscaler",
]

class FakePlanet extends Node2D:
	var world: TileWorld = null
	func tile_at_tile(tx: int, ty: int) -> int:
		return world.get_tile(tx, ty) if world != null else 0
	func tile_to_world(tx: int, ty: int) -> Vector2:
		return Vector2(float(tx) * 16.0 + 8.0, float(ty) * 16.0 + 8.0)

var _saved: Dictionary = {}
var _had_file: bool = false
var _saved_text: String = ""

func run(t: TestCtx) -> void:
	await t.step(1)
	_backup_settings()
	_apply_mem({
		"gfx_preset": "High", "gi": true, "shadows": true, "glow": true,
		"particles": 1.0, "debris": true, "res_scale": 1.0, "auto_perf": true,
		"path_tracing": false, "ray_tracing": false, "upscaler": "off",
	})
	Settings.reset_perf()
	_test_watchdog(t)
	_test_gi_tier_mapping(t)
	await _test_gi_adaptive(t)
	await _test_fx_adaptive(t)
	await _test_bridge_terrain_cache(t)
	await _test_base_view_perf(t)
	_test_surface_walk_cache(t)
	await _test_streaming_perf(t)
	await _test_tile_world_perf(t)
	await _test_real_main_base_cache(t)
	# --- cleanup -------------------------------------------------------------------------------
	Settings.reset_perf()
	_restore_settings()
	await t.step(2)

# --- settings helpers --------------------------------------------------------------------------

func _backup_settings() -> void:
	for k: String in SETTING_KEYS:
		_saved[k] = Settings.get_value(k)
	_had_file = FileAccess.file_exists(Settings.PATH)
	if _had_file:
		_saved_text = FileAccess.get_file_as_string(Settings.PATH)

func _apply_mem(vals: Dictionary) -> void:
	for k: String in vals:
		Settings.set_value(k, vals[k], false)
	if Settings.has_method("reset_perf"):
		Settings.reset_perf()
	Ev.emit("settings_changed", {})

func _restore_settings() -> void:
	if _had_file:
		var f := FileAccess.open(Settings.PATH, FileAccess.WRITE)
		if f != null:
			f.store_string(_saved_text)
			f.close()
	else:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(Settings.PATH))
	Settings.load_settings()
	Settings.apply()

# --- 1. adaptive frame-time watchdog -----------------------------------------------------------

func _test_watchdog(t: TestCtx) -> void:
	Settings.reset_perf()
	t.eq(Settings.get_perf_tier(), 0, "watchdog starts at tier 0")
	t.ok(bool(Settings.DEFAULTS.get("auto_perf", false)), "auto_perf default is on")
	var events: Array = []
	var cb := func(d: Dictionary) -> void: events.append(d)
	Ev.on("perf_tier_changed", cb)

	# Warm-up: even catastrophic frames during the first 2.5 s (asset load / shader compile) do
	# not degrade the game.
	for i in 140:
		Settings.feed_frame_ms(140.0, 1.0 / 60.0)
	t.eq(Settings.get_perf_tier(), 0, "watchdog ignores warm-up slow frames")
	t.eq(events.size(), 0, "no tier events during warm-up")

	# Healthy 60 FPS frames keep tier 0.
	for i in 180:
		Settings.feed_frame_ms(16.0, 1.0 / 60.0)
	t.eq(Settings.get_perf_tier(), 0, "healthy frames keep tier 0")

	# A single long hitch does not degrade (EMA is smoothed and needs sustained slow frames).
	Settings.feed_frame_ms(500.0, 0.5)
	Settings.feed_frame_ms(16.0, 1.0 / 60.0)
	t.eq(Settings.get_perf_tier(), 0, "one hitch does not change tier")

	# Sustained 60 ms frames (about 16 FPS) -> tier 2.
	for i in 240:
		Settings.feed_frame_ms(60.0, 1.0 / 60.0)
	t.eq(Settings.get_perf_tier(), 2, "sustained 60 ms frames raise tier to 2")
	t.eq(events.size(), 1, "one perf_tier_changed event emitted for the rise")
	if not events.is_empty():
		t.eq(int((events[events.size() - 1] as Dictionary).get("tier", -1)), 2, "event carries new tier")

	# Hysteresis: 2 s of healthy frames is not enough to recover.
	for i in 120:
		Settings.feed_frame_ms(8.0, 1.0 / 60.0)
	t.eq(Settings.get_perf_tier(), 2, "short healthy window does not recover tier")

	# After 7+ s healthy, recover exactly one tier.
	for i in 440:
		Settings.feed_frame_ms(8.0, 1.0 / 60.0)
	t.eq(Settings.get_perf_tier(), 1, "long healthy window recovers one tier at a time")
	for i in 440:
		Settings.feed_frame_ms(8.0, 1.0 / 60.0)
	t.eq(Settings.get_perf_tier(), 0, "further healthy time recovers to tier 0")

	# The owner-reported 7 FPS (148.9 ms/frame) reaches the top tier.
	events.clear()
	for i in 320:
		Settings.feed_frame_ms(148.9, 0.1489)
	t.eq(Settings.get_perf_tier(), 3, "7 FPS (148.9 ms) frames raise tier to 3")
	t.ok(not events.is_empty(), "tier 3 change emitted an event")

	# An intentional 30 FPS cap is not treated as slowness.
	Settings.reset_perf()
	Settings.set_value("fps_cap", 30, false)
	for i in 200:
		Settings.feed_frame_ms(33.4, 1.0 / 30.0)
	t.eq(Settings.get_perf_tier(), 0, "intentional 30 FPS cap does not degrade quality")
	Settings.set_value("fps_cap", 0, false)

	Settings.reset_perf()
	t.eq(Settings.get_perf_tier(), 0, "reset_perf returns to tier 0")
	t.eq(int(Settings.perf_stats().get("tier", -1)), 0, "perf_stats reports tier 0")
	Ev.off("perf_tier_changed", cb)

# --- 2. GI quality tier mapping ----------------------------------------------------------------

func _test_gi_tier_mapping(t: TestCtx) -> void:
	t.eq(GI.perf_adjusted_quality(GI.QUALITY_HIGH, 0), GI.QUALITY_HIGH, "tier 0 keeps high GI")
	t.eq(GI.perf_adjusted_quality(GI.QUALITY_HIGH, 1), GI.QUALITY_LOW, "tier 1 caps high GI at low")
	t.eq(GI.perf_adjusted_quality(GI.QUALITY_LOW, 1), GI.QUALITY_LOW, "tier 1 keeps low GI")
	t.eq(GI.perf_adjusted_quality(GI.QUALITY_HIGH, 2), GI.QUALITY_OFF, "tier 2 turns GI off")
	t.eq(GI.perf_adjusted_quality(GI.QUALITY_HIGH, 3), GI.QUALITY_OFF, "tier 3 turns GI off")
	t.eq(GI.perf_adjusted_quality(GI.QUALITY_OFF, 0), GI.QUALITY_OFF, "tier 0 keeps GI off")

func _check_gi_modes(t: TestCtx, gi: GI, want: int, msg: String) -> void:
	var vps: Array = [gi._occ_vp, gi._em_vp, gi._irr_vp]
	vps.append_array(gi._jfa_vps)
	vps.append_array(gi._level_vps)
	var all_ok: bool = vps.size() > 4
	for vp_v: Variant in vps:
		if vp_v == null or not is_instance_valid(vp_v as Object):
			all_ok = false
			continue
		if (vp_v as SubViewport).render_target_update_mode != want:
			all_ok = false
	t.ok(all_ok, msg)

func _test_gi_adaptive(t: TestCtx) -> void:
	await t.step(1)
	Settings.set_perf_tier(0, "test")
	Settings.set_value("gfx_preset", "Ultra", false)
	Settings.set_value("gi", true, false)
	var host := Node.new()
	t.tree.root.add_child(host)
	var wv := SubViewport.new()
	wv.size = Vector2i(320, 180)
	wv.use_hdr_2d = true
	wv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	host.add_child(wv)
	var world := Node2D.new()
	wv.add_child(world)
	var cam := Camera2D.new()
	cam.position = Vector2(50.0, 40.0)
	world.add_child(cam)
	cam.make_current()
	var gi := GI.new()
	gi.name = "PerfGI"
	gi.follow_settings = true
	wv.add_child(gi)
	gi.setup(wv, cam)
	t.ok(gi.is_active(), "Ultra + tier 0: GI active")
	t.eq(gi.get_built_quality(), GI.QUALITY_HIGH, "Ultra + tier 0 builds QUALITY_HIGH")
	t.eq(gi.get_level_count(), 6, "tier 0 high GI has 6 cascade levels")
	t.eq(gi.get_pass_count(), 17, "tier 0 high GI pass count unchanged")
	_check_gi_modes(t, gi, SubViewport.UPDATE_ALWAYS, "tier 0: all GI passes update")

	Settings.set_perf_tier(1, "test")
	t.ok(gi.is_active(), "tier 1 keeps GI active at reduced quality")
	t.eq(gi.get_built_quality(), GI.QUALITY_LOW, "tier 1 rebuilds GI at QUALITY_LOW")
	t.eq(gi.get_level_count(), 4, "tier 1 low GI has 4 cascade levels")
	t.ok(gi.get_overlay() != null and gi.get_overlay().visible, "tier 1: overlay visible")
	_check_gi_modes(t, gi, SubViewport.UPDATE_ALWAYS, "tier 1: low GI passes update")

	Settings.set_perf_tier(2, "test")
	t.ok(not gi.is_active(), "tier 2 disables GI")
	t.ok(gi.get_overlay() != null and not gi.get_overlay().visible, "tier 2: overlay hidden")
	_check_gi_modes(t, gi, SubViewport.UPDATE_DISABLED, "tier 2: every GI pass disabled")

	Settings.set_perf_tier(3, "test")
	t.ok(not gi.is_active(), "tier 3 keeps GI disabled")

	Settings.set_perf_tier(0, "test")
	t.ok(gi.is_active(), "tier 0 restores GI activity")
	t.eq(gi.get_built_quality(), GI.QUALITY_HIGH, "tier 0 restores QUALITY_HIGH")
	t.eq(gi.get_pass_count(), 17, "tier 0 restores full pass chain")
	await t.step(2)
	_check_gi_modes(t, gi, SubViewport.UPDATE_ALWAYS, "tier 0: passes update again after recovery")
	host.queue_free()
	await t.step(2)
	_apply_mem({"gfx_preset": "High", "gi": true})

# --- 3. Fx adaptive tier -----------------------------------------------------------------------

func _test_fx_adaptive(t: TestCtx) -> void:
	_apply_mem({"gfx_preset": "High", "shadows": true, "glow": true, "particles": 1.0, "debris": true})
	var fx := Fx.new()
	fx.name = "PerfFx"
	t.tree.root.add_child(fx)
	await t.step(2)
	var env: Environment = fx.get_environment()
	t.eq(fx.capacity(), 3000, "tier 0: High preset capacity 3000")
	t.eq(fx.light_count(), 8, "tier 0: 8 pooled FX lights")
	t.ok(env != null and env.glow_enabled, "tier 0: glow on")
	t.approx(fx.effective_density(), 1.0, 0.001, "tier 0: full particle density")
	var shadows_on: bool = fx.light_count() > 0
	for i in fx.light_count():
		if not fx.get_light(i).shadow_enabled:
			shadows_on = false
	t.ok(shadows_on, "tier 0: FX light shadows enabled")

	# Spawn an explosion at tier 0, then degrade: live particles must survive (no pool resize).
	fx.clear()
	fx.explosion(Vector2(100.0, 100.0), 1.0)
	var baseline_live: int = fx.live_count()
	t.gt(float(baseline_live), 0.0, "tier 0: explosion spawned particles")
	Settings.set_perf_tier(1, "test")
	t.eq(fx.light_count(), 4, "tier 1: pooled FX lights capped at 4")
	t.ok(fx.live_count() >= baseline_live, "tier 1: pool capacity kept, live particles survive")
	t.ok(env != null and env.glow_enabled, "tier 1: glow stays on")
	t.approx(fx.effective_density(), 0.85, 0.001, "tier 1: density reduced to 0.85")
	var any_shadow: bool = false
	for i in fx.light_count():
		if fx.get_light(i).shadow_enabled:
			any_shadow = true
	t.ok(not any_shadow, "tier 1: FX light shadows off")
	t.eq(fx.capacity(), 3000, "tier 1: capacity unchanged")
	# Fewer particles spawned at reduced density.
	fx.clear()
	fx.explosion(Vector2(100.0, 100.0), 1.0)
	var tier1_live: int = fx.live_count()
	t.ok(tier1_live > 0 and tier1_live < baseline_live, "tier 1: explosion spawns fewer particles (%d < %d)" % [tier1_live, baseline_live])

	Settings.set_perf_tier(2, "test")
	t.eq(fx.light_count(), 0, "tier 2: pooled FX lights removed")
	t.ok(env != null and not env.glow_enabled, "tier 2: glow off")
	t.approx(fx.effective_density(), 0.6, 0.001, "tier 2: density 0.6")
	Settings.set_perf_tier(3, "test")
	t.approx(fx.effective_density(), 0.35, 0.001, "tier 3: density 0.35")
	t.eq(fx.capacity(), 3000, "tier 3: capacity still bounded at preset value")

	Settings.set_perf_tier(0, "test")
	t.eq(fx.light_count(), 8, "recovery: 8 FX lights restored")
	t.ok(env != null and env.glow_enabled, "recovery: glow restored")
	t.approx(fx.effective_density(), 1.0, 0.001, "recovery: density restored")
	var shadows_back: bool = fx.light_count() > 0
	for i in fx.light_count():
		if not fx.get_light(i).shadow_enabled:
			shadows_back = false
	t.ok(shadows_back, "recovery: shadows restored")
	fx.queue_free()
	await t.step(2)

# --- 4. GIBridge terrain cache -----------------------------------------------------------------

func _find_solid_non_glass_tile() -> int:
	for tid in range(1, 256):
		var flags: int = TileWorld.flags_of(tid)
		if (flags & C.T_SOLID) != 0 and (flags & C.T_GLASS) == 0:
			return tid
	return 0

func _test_bridge_terrain_cache(t: TestCtx) -> void:
	await t.step(1)
	Settings.set_perf_tier(0, "test")
	Settings.set_value("gfx_preset", "High", false)
	Settings.set_value("gi", true, false)
	var host := Node.new()
	t.tree.root.add_child(host)
	var wv := SubViewport.new()
	wv.size = Vector2i(320, 180)
	wv.use_hdr_2d = true
	wv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	host.add_child(wv)
	var world := Node2D.new()
	wv.add_child(world)
	var cam := Camera2D.new()
	cam.position = Vector2.ZERO
	cam.process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS
	world.add_child(cam)
	cam.make_current()
	await t.step(2)

	var p := Planet.new()
	p.setup(4242, "verdant", 9000.0, Vector2.ZERO, {"name": "PerfCacheWorld"})
	world.add_child(p)
	p.set_view_mode(Planet.VIEW_SURFACE)
	p.update_streaming(Vector2.ZERO, Vector2(400.0, 300.0), 1.0)
	p.camera_in_range = true
	var solid_id: int = _find_solid_non_glass_tile()
	t.ok(solid_id > 0, "found a solid non-glass tile id for terrain occluder test")
	var tc: Vector2i = p.world_to_tile(Vector2.ZERO)
	for dy in range(-2, 3):
		for dx in range(-2, 3):
			p._ensure_tile_loaded(tc.x + dx, tc.y + dy)
			p.world.set_tile(tc.x + dx, tc.y + dy, solid_id)

	var gi := GI.new()
	gi.follow_settings = true
	wv.add_child(gi)
	gi.setup(wv, cam)
	var br := GIBridge.new()
	br.name = "PerfBridge"
	wv.add_child(br)
	br.setup(gi, wv, cam)
	br.set_process(false)
	br.set_physics_process(false)
	await t.step(2)
	t.ok(br.feeding(), "bridge is feeding GI")
	t.ok(gi.is_active() and gi.get_built_quality() == GI.QUALITY_HIGH, "GI active at HIGH under preset High at tier 0")

	# First frame builds the cache and submits terrain occluders.
	br.terrain_cache_builds = 0
	br.terrain_cache_hits = 0
	br._process(1.0 / 60.0)
	var builds1: int = br.terrain_cache_builds
	t.eq(builds1, 1, "first bridge frame builds one terrain cache entry")
	t.gt(float(br.last_terrain_occluders), 0.0, "terrain occluders submitted from cache build")
	t.eq(br.last_occluders, gi.get_occluder_count(), "GI stores every occluder submitted")
	var first_occ: int = br.last_terrain_occluders

	# Next frames reuse the cached scan: no new tile scan, same occluder count.
	for i in 5:
		br._process(1.0 / 60.0)
	t.eq(br.terrain_cache_builds, builds1, "stationary frames do not rebuild the terrain cache")
	t.eq(br.terrain_cache_hits, 5, "stationary frames hit the terrain cache")
	t.eq(br.last_terrain_occluders, first_occ, "cached terrain occluder count matches")

	# Editing a tile bumps the TileWorld revision and invalidates the cache.
	var cache_entry: Dictionary = br._terrain_cache.values()[0]
	var cached_rects: Array = cache_entry["rects"]
	var edit_rect: Rect2 = cached_rects[0]
	var edit_tile: Vector2i = p.world_to_tile(edit_rect.position + edit_rect.size * 0.5)
	p.world.set_tile(edit_tile.x, edit_tile.y, 0)
	br._process(1.0 / 60.0)
	t.eq(br.terrain_cache_builds, builds1 + 1, "tile edit invalidates the terrain cache")
	t.eq(br.last_terrain_occluders, first_occ - 1, "removed tile reduces terrain occluders by one")

	# Camera moving outside the padded cover rebuilds; staying inside hits.
	var hits_before: int = br.terrain_cache_hits
	cam.position = Vector2(900.0, 0.0)
	cam.force_update_scroll()
	await t.step(2)
	br._process(1.0 / 60.0)
	t.ok(br.terrain_cache_hits == hits_before, "large camera move rebuilds terrain cache")
	var builds_after_move: int = br.terrain_cache_builds
	cam.position = Vector2(950.0, 0.0)
	cam.force_update_scroll()
	await t.step(2)
	br._process(1.0 / 60.0)
	t.ok(br.terrain_cache_hits > hits_before, "small camera move inside cover reuses terrain cache")
	t.eq(br.terrain_cache_builds, builds_after_move, "small move did not rebuild")

	# Adaptive tier: bridge throttles GI submissions to half rate at tier >= 1.
	Settings.set_perf_tier(1, "test")
	await t.step(1)
	t.ok(gi.is_active(), "tier 1: GI still active at low quality")
	t.eq(gi.get_built_quality(), GI.QUALITY_LOW, "bridge sync applied tier 1 low quality")
	var skipped0: int = br.frames_skipped
	br._process(1.0 / 60.0)
	br._process(1.0 / 60.0)
	t.eq(br.frames_skipped, skipped0 + 1, "tier 1: bridge skips every other frame")
	Settings.set_perf_tier(2, "test")
	t.ok(not gi.is_active(), "tier 2: bridge sync turns GI off")
	br._process(1.0 / 60.0)
	t.eq(br.last_occluders, 0, "GI off: bridge submits nothing")
	Settings.set_perf_tier(0, "test")
	t.ok(gi.is_active() and gi.get_built_quality() == GI.QUALITY_HIGH, "tier 0: GI back to HIGH")
	host.queue_free()
	await t.step(3)

# --- 5. BaseView throttling / caches -----------------------------------------------------------

func _make_module(id: String, origin: Vector2i) -> Dictionary:
	var fp: Vector2i = BaseBuild.footprint(id)
	return {
		"id": id, "def": BaseBuild.def(id), "origin": origin, "size": fp,
		"hp": BaseBuild.hp_of(id), "enabled": true, "storage": {}, "custom": {},
	}

func _test_base_view_perf(t: TestCtx) -> void:
	await t.step(1)
	Settings.set_perf_tier(0, "test")
	var host := Node.new()
	t.tree.root.add_child(host)
	var fake := FakePlanet.new()
	host.add_child(fake)
	var tw := TileWorld.new(16, 32)
	fake.world = tw
	var ore_id: int = DB.tile_id("ore_ferrite")
	if ore_id <= 0:
		ore_id = DB.tile_id("ore_copper")
	tw.set_tile(1, 0, ore_id)

	var base := PlayerBase.new()
	base.id = "perf_base"
	var miner_o := Vector2i(0, 0)
	var lamp_o := Vector2i(5, 0)
	base.modules[miner_o] = _make_module("miner", miner_o)
	base.modules[lamp_o] = _make_module("lamp", lamp_o)
	base.powered[miner_o] = true
	base.powered[lamp_o] = true
	base.power_ratio = 1.0
	var view := BaseView.new()
	host.add_child(view)
	await t.step(1)
	view.bind(base, fake)
	view.set_process(false)

	# Lamp light exists and is on at tier 0.
	var lamp: PointLight2D = view.get_lamp_light(lamp_o)
	t.ok(lamp != null, "lamp module created a PointLight2D")
	t.ok(lamp != null and lamp.enabled and lamp.visible, "tier 0: lamp light enabled")

	# Redraw throttling: 30 Hz default, lower under tiers; time still advances every frame.
	var expected_hz: Array[float] = [30.0, 15.0, 10.0, 8.0]
	var counts: Array[int] = []
	var draws_before: int = view.draw_count
	for tier in 4:
		Settings.set_perf_tier(tier, "test")
		t.approx(view.get_redraw_interval(), 1.0 / expected_hz[tier], 0.0001, "tier %d redraw interval" % tier)
		view.redraw_requests = 0
		var time0: float = view.time
		for i in 60:
			view._process(1.0 / 60.0)
		t.approx(view.time - time0, 1.0, 0.001, "tier %d: animation time still advances 1 s per 60 frames" % tier)
		counts.append(view.redraw_requests)
	t.eq(counts[0], 30, "tier 0: 60 frames at 60 Hz -> 30 redraw requests (30 Hz)")
	t.ok(counts[1] >= 13 and counts[1] <= 16, "tier 1: ~15 redraws per second (got %d)" % counts[1])
	t.ok(counts[2] >= 8 and counts[2] <= 11, "tier 2: ~10 redraws per second (got %d)" % counts[2])
	t.ok(counts[3] >= 6 and counts[3] <= 9, "tier 3: ~8 redraws per second (got %d)" % counts[3])
	t.ok(counts[1] < counts[0] and counts[2] <= counts[1] and counts[3] <= counts[2], "redraw rate drops with tier")
	t.eq(view.draw_count, draws_before, "manual _process calls alone do not draw synchronously")

	# Lamp lights are dropped at tier >= 1 and restored at tier 0.
	Settings.set_perf_tier(1, "test")
	lamp = view.get_lamp_light(lamp_o)
	t.ok(lamp != null and not lamp.enabled and not lamp.visible, "tier 1: lamp PointLight2D disabled")
	Settings.set_perf_tier(0, "test")
	lamp = view.get_lamp_light(lamp_o)
	t.ok(lamp != null and lamp.enabled and lamp.visible, "tier 0: lamp PointLight2D restored")

	# Origin list cached across draws/redraws.
	view.invalidate_cache()
	var ob0: int = view.origin_cache_builds
	var origins_a: Array[Vector2i] = view._sorted_origins_cached()
	var origins_b: Array[Vector2i] = view._sorted_origins_cached()
	t.eq(view.origin_cache_builds, ob0 + 1, "sorted origins built once for repeated draws")
	t.ok(is_same(origins_a, origins_b), "repeated draws reuse the same cached origins array")
	t.eq(origins_a.size(), 2, "cached origins contains both modules")
	var extra_o := Vector2i(9, 0)
	base.modules[extra_o] = _make_module("wall", extra_o)
	view._sorted_origins_cached()
	t.eq(view.origin_cache_builds, ob0 + 2, "module change invalidates the origins cache")
	base.modules.erase(extra_o)

	# Ore-glow vein list cached until tile revision changes.
	view.invalidate_cache()
	var cb0: int = view.ore_cache_builds
	view._refresh_ore_cache()
	view._refresh_ore_cache()
	view._refresh_ore_cache()
	t.eq(view.ore_cache_builds, cb0 + 1, "ore-glow veins built once across repeated refreshes")
	t.gt(float(view.get_ore_glow_cache_size()), 0.0, "miner next to an ore tile finds the vein")
	var ore_count: int = view.get_ore_glow_cache_size()
	tw.set_tile(1, 0, 0)
	view._refresh_ore_cache()
	t.eq(view.ore_cache_builds, cb0 + 2, "tile edit invalidates the ore-glow cache")
	t.ok(view.get_ore_glow_cache_size() < ore_count, "mined-out vein drops from ore-glow cache")
	host.queue_free()
	await t.step(2)

# --- 6. SurfaceWalk ship footprint cache -------------------------------------------------------

func _test_surface_walk_cache(t: TestCtx) -> void:
	SurfaceWalk.clear_cache()
	var vessel := Vessel.new()
	vessel.design = ExampleDesigns.starter_ship()
	var cells_a: Array[Rect2] = SurfaceWalk.ship_local_cells(vessel)
	t.gt(float(cells_a.size()), 0.0, "starter design has ship footprint cells")
	var cells_b: Array[Rect2] = SurfaceWalk.ship_local_cells(vessel)
	t.ok(is_same(cells_a, cells_b), "ship footprint cells are cached and reused")
	# Repeated distance queries use the cached array (no new allocation).
	var p := Vector2(30.0, 20.0)
	var d1: float = SurfaceWalk.dist_to_ship(vessel, p)
	var d2: float = SurfaceWalk.dist_to_ship(vessel, p + Vector2(1.0, 0.0))
	t.ok(absf(d1 - d2) < 5.0, "dist_to_ship uses cached cells consistently")
	# Removing a part changes the design part count -> cache rebuilds.
	var keys: Array = vessel.design.parts.keys()
	keys.sort()
	vessel.design.parts.erase(keys[keys.size() - 1])
	var cells_c: Array[Rect2] = SurfaceWalk.ship_local_cells(vessel)
	t.ok(not is_same(cells_a, cells_c), "design part count change rebuilds cached footprint")
	SurfaceWalk.clear_cache()
	var cells_d: Array[Rect2] = SurfaceWalk.ship_local_cells(vessel)
	t.ok(not is_same(cells_c, cells_d), "clear_cache forces a rebuild")
	vessel.free()

# --- 7. ChunkStore stream fast path ------------------------------------------------------------

func _test_streaming_perf(t: TestCtx) -> void:
	await t.step(1)
	var p := Planet.new()
	p.setup(777, "verdant", 9000.0, Vector2.ZERO, {"name": "PerfStreamWorld"})
	t.tree.root.add_child(p)
	await t.step(1)
	p.set_view_mode(Planet.VIEW_SURFACE)
	var center := Vector2.ZERO
	var view := Vector2(400.0, 300.0)
	p.update_streaming(center, view, 1.0)
	var loaded: int = p.store.loaded_count()
	t.gt(float(loaded), 0.0, "first stream loads chunks")
	var calls0: int = p.store.stream_calls
	var skips0: int = p.store.stream_skips
	p.update_streaming(center, view, 1.0)
	t.eq(p.store.stream_calls, calls0 + 1, "second stream call recorded")
	t.eq(p.store.stream_skips, skips0 + 1, "same-view repeat stream is skipped")
	t.eq(p.store.loaded_count(), loaded, "skipped stream keeps the same loaded chunks")
	# Moving the view invalidates the fast path and loads new chunks.
	p.update_streaming(center + Vector2(1800.0, 0.0), view, 1.0)
	t.eq(p.store.stream_skips, skips0 + 1, "moved view does not take the skip path")
	t.gt(float(p.store.loaded_count()), 0.0, "moved view keeps chunks loaded")
	# Dirty consumption is a cheap no-op when nothing changed; dirty edits still render.
	t.eq(p.store.consume_dirty(), 0, "no dirty chunks -> consume_dirty returns 0")
	var tc: Vector2i = p.world_to_tile(Vector2(1800.0, 0.0))
	p._ensure_tile_loaded(tc.x, tc.y)
	p.world.set_tile(tc.x, tc.y, 0)
	t.eq(p.store.consume_dirty(), 1, "dirty chunk still re-renders")
	t.eq(p.store.consume_dirty(), 0, "clean again after consume_dirty")
	p.queue_free()
	await t.step(1)

# --- 8. TileWorld revision + fast get_tile -----------------------------------------------------

func _test_tile_world_perf(t: TestCtx) -> void:
	var tw := TileWorld.new(16, 32)
	t.ok(not tw.has_dirty(), "new TileWorld has no dirty chunks")
	var r0: int = tw.get_revision()
	tw.set_tile(3, 4, 5)
	t.eq(tw.get_tile(3, 4), 5, "set/get tile in first chunk")
	t.ok(tw.get_revision() > r0, "set_tile bumps revision")
	t.ok(tw.has_dirty(), "set_tile marks chunk dirty")
	tw.clear_dirty()
	t.ok(not tw.has_dirty(), "clear_dirty clears dirty flag")
	var coords: Array[Vector2i] = [Vector2i(-1, -1), Vector2i(-33, 65), Vector2i(31, 31), Vector2i(32, 0), Vector2i(-32, -32), Vector2i(100000, -100000)]
	for c: Vector2i in coords:
		tw.set_tile(c.x, c.y, 9)
	for c2: Vector2i in coords:
		t.eq(tw.get_tile(c2.x, c2.y), 9, "inlined get_tile matches set_tile at %s" % str(c2))
	var arr := PackedByteArray()
	arr.resize(32 * 32)
	arr.fill(7)
	r0 = tw.get_revision()
	tw.set_chunk_data(Vector2i(5, 5), arr)
	t.ok(tw.get_revision() > r0, "set_chunk_data bumps revision")
	r0 = tw.get_revision()
	tw.remove_chunk(Vector2i(5, 5))
	t.ok(tw.get_revision() > r0, "remove_chunk bumps revision")

# --- 9. Real-main landed outpost integration ---------------------------------------------------

func _test_real_main_base_cache(t: TestCtx) -> void:
	await t.step(1)
	Settings.reset_perf()
	_apply_mem({
		"gfx_preset": "High", "gi": true, "shadows": true, "glow": true,
		"particles": 1.0, "debris": true, "res_scale": 1.0, "auto_perf": true,
	})
	var main: Node = (load(MAIN_SCENE) as PackedScene).instantiate()
	main.set("forced_mode", "galaxy")
	t.tree.root.add_child(main)
	var common: RefCounted = Common.new()
	var info: Dictionary = await common.build(main)
	t.ok(not info.is_empty(), "real-main landed base scenario built")
	var gi: GI = main.get("gi") as GI
	var bridge: GIBridge = main.get("gi_bridge") as GIBridge
	if info.is_empty() or gi == null or bridge == null:
		main.queue_free()
		await t.step(2)
		return
	t.ok(gi.is_active(), "real-main: GI active on landed base at High preset")
	var hits0: int = bridge.terrain_cache_hits
	var builds0: int = bridge.terrain_cache_builds
	for i in 12:
		await t.step(1)
	t.ok(bridge.terrain_cache_hits > hits0, "real-main: bridge reuses terrain cache on landed base (%d hits)" % (bridge.terrain_cache_hits - hits0))
	t.ok(bridge.terrain_cache_builds - builds0 <= 2, "real-main: terrain cache barely rebuilds while stationary (%d builds)" % (bridge.terrain_cache_builds - builds0))
	t.ok(bridge.last_terrain_occluders + bridge.last_occluders > 0, "real-main: GI bridge still submits occluders")
	# HUD/UI + base untouched by adaptive guard at tier 0.
	t.eq(Settings.get_perf_tier(), 0, "real-main: tier 0 during normal run")
	main.queue_free()
	await t.step(4)
