extends RefCounted
## Milestone 8 polish tests: GI bridge wiring in the real main world (submissions with GI on,
## zero submissions with GI off, interior/terrain/flash sources), graphic settings actually applied
## (glow, shadows, particles, debris, GI quality mapping, res scale), adaptive audio state +
## live volume buses, starter sensor, binding bar part-art icons, camera zoom, explosion tuning.

const MAIN_SCENE := "res://src/main.tscn"
const SETTING_KEYS: Array[String] = [
	"gfx_preset", "gi", "shadows", "glow", "particles", "debris", "res_scale",
	"vol_master", "vol_music", "vol_sfx", "window_mode", "vsync", "fps_cap",
	"path_tracing", "ray_tracing", "upscaler",
]

var _saved: Dictionary = {}
var _had_file: bool = false
var _saved_text: String = ""
var _main: Node = null

func run(t: TestCtx) -> void:
	await t.step(1)
	_backup_settings()
	_apply_mem({
		"gfx_preset": "High", "gi": true, "shadows": true, "glow": true,
		"particles": 1.0, "debris": true, "res_scale": 1.0,
		"path_tracing": false, "ray_tracing": false, "upscaler": "off",
	})
	# Earlier suites in the same headless process may leave shared state behind.
	Game.mode = C.GAME_NORMAL
	Game.set_player_mode(C.PM_PILOT)
	_main = (load(MAIN_SCENE) as PackedScene).instantiate()
	t.tree.root.add_child(_main)
	await t.step(8)

	await _test_gi_wiring(t)
	await _test_gi_quality_mapping(t)
	await _test_graphics_settings(t)
	await _test_fx_overexposure(t)
	await _test_starter_sensor(t)
	await _test_binding_icons(t)
	await _test_camera_zoom(t)
	await _test_interior_and_terrain_gi(t)
	await _test_audio_integration(t)
	await _test_audio_sliders(t)

	# --- cleanup -------------------------------------------------------------------------------
	t.release_all()
	Sfx.stop_all()
	if t.tree.paused:
		t.tree.paused = false
	if Game.ui != null and is_instance_valid(Game.ui):
		(Game.ui as ScreenManager).close_all()
	if _main != null and is_instance_valid(_main):
		_main.queue_free()
	_main = null
	await t.step(4)
	OS.delay_msec(100)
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
	Ev.emit("settings_changed", {})

func _restore_mem() -> void:
	for k: String in _saved:
		Settings.set_value(k, _saved[k], false)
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

func _slot_with_tex(fx: Fx, tex_id: int) -> int:
	for i: int in fx.pool.active_n:
		var s: int = fx.pool.active_slot(i)
		if fx.pool.tex[s] == tex_id:
			return s
	return -1

func _check_gi_passes_disabled(t: TestCtx, gi: GI, msg: String) -> void:
	var want: int = SubViewport.UPDATE_DISABLED
	var vps: Array = [gi._occ_vp, gi._em_vp, gi._irr_vp]
	vps.append_array(gi._jfa_vps)
	vps.append_array(gi._level_vps)
	var all_off: bool = vps.size() > 0
	for vp_v: Variant in vps:
		if vp_v == null or not is_instance_valid(vp_v as Object):
			all_off = false
			continue
		if (vp_v as SubViewport).render_target_update_mode != want:
			all_off = false
	t.ok(all_off, msg)

# --- 1. GI wiring in the real main --------------------------------------------------------------

func _test_gi_wiring(t: TestCtx) -> void:
	var gi: GI = _main.get("gi") as GI
	var bridge: GIBridge = _main.get("gi_bridge") as GIBridge
	t.ok(gi != null and is_instance_valid(gi), "main creates a GI node")
	t.ok(bridge != null and is_instance_valid(bridge), "main creates a GIBridge node")
	t.ok(Game.has_meta("gi") and Game.get_meta("gi") == gi, "Game metadata exposes the GI instance")
	if gi == null or bridge == null:
		return
	t.eq(gi.get_parent(), _main.get("world_viewport"), "GI lives under the world viewport")
	t.eq(bridge.get_parent(), _main.get("world_viewport"), "GIBridge lives under the world viewport")
	t.ok(gi.follow_settings, "GI keeps follow_settings enabled")
	t.eq(bridge.gi, gi, "bridge is bound to the GI instance")
	t.eq(Game.world_viewport.get_camera_2d(), Game.camera, "world camera is the CameraRig")

	# GI on + High preset: active, built at high quality and receiving real submissions.
	await t.step(3)
	t.ok(gi.is_active(), "GI is active in the real main world with High preset")
	t.eq(gi.get_built_quality(), GI.QUALITY_HIGH, "High preset builds GI at QUALITY_HIGH")
	t.ok(bridge.feeding(), "GIBridge reports feeding while GI is active")
	t.ok(bridge.last_vessels >= 1, "bridge sees the nearby player vessel (%d)" % bridge.last_vessels)
	t.ok(bridge.last_occluders > 0, "bridge submits hull occluders (%d)" % bridge.last_occluders)
	t.ok(bridge.last_emitters > 0, "bridge submits emissive part emitters (%d)" % bridge.last_emitters)
	t.eq(bridge.last_occluders, gi.get_occluder_count(), "GI stored every bridge occluder this frame")
	t.eq(bridge.last_emitters, gi.get_emitter_count(), "GI stored every bridge emitter this frame")
	t.ok(gi.get_occluder_count() <= GIBridge.MAX_OCCLUDERS, "occluder submissions stay within the cap")
	t.ok(gi.get_emitter_count() <= GIBridge.MAX_EMITTERS, "emitter submissions stay within the cap")
	var overlay: ColorRect = gi.get_overlay()
	t.ok(overlay != null and overlay.visible, "GI overlay is visible while active")

	# FX flash events become brief emitters (step the bridge deterministically so frame-time
	# hiccups in the shared headless process cannot expire the short flash before it is checked).
	var cam_center: Vector2 = (Game.camera as Camera2D).get_screen_center_position()
	Ev.emit("fx_explosion", {"pos": cam_center + Vector2(40.0, 10.0), "size": 1.4})
	t.ok(bridge.get_flash_count() >= 1, "fx_explosion adds a brief GI flash emitter")
	bridge._process(1.0 / 60.0)
	t.ok(bridge.last_flash_emitters >= 1, "flash emitter is submitted while alive (%d)" % bridge.last_flash_emitters)
	for i: int in 30:
		bridge._process(1.0 / 60.0)
	t.eq(bridge.get_flash_count(), 0, "explosion flash emitters expire quickly")
	await t.step(1)

	# GI off: zero submissions, inactive, overlay hidden, every pass disabled.
	_apply_mem({"gi": false})
	await t.step(3)
	t.ok(not gi.is_active(), "turning the gi toggle off deactivates GI")
	t.ok(not bridge.feeding(), "GIBridge is not feeding while GI is off")
	t.eq(bridge.last_occluders, 0, "GI off: bridge submits no occluders")
	t.eq(bridge.last_emitters, 0, "GI off: bridge submits no emitters")
	t.eq(gi.get_occluder_count() + gi.get_emitter_count(), 0, "GI off: GI buffer stays empty")
	t.ok(gi.get_overlay() != null and not gi.get_overlay().visible, "GI off: overlay is hidden")
	_check_gi_passes_disabled(t, gi, "GI off: every pass viewport is UPDATE_DISABLED")
	var skipped_before: int = bridge.frames_skipped
	var active_before: int = bridge.frames_active
	await t.step(4)
	t.eq(bridge.frames_active, active_before, "GI off: bridge does not run active frames")
	t.gt(float(bridge.frames_skipped - skipped_before), 0.0, "GI off: bridge skips every frame")
	Ev.emit("fx_explosion", {"pos": cam_center, "size": 2.0})
	t.eq(bridge.get_flash_count(), 0, "GI off: FX flash handler is a no-op")

	# Back on: submissions resume.
	_apply_mem({"gi": true})
	await t.step(4)
	t.ok(gi.is_active() and bridge.feeding(), "re-enabling gi restores GI + bridge")
	t.ok(bridge.last_occluders > 0 and bridge.last_emitters > 0, "submissions resume after re-enabling gi")

# --- 2. GI quality mapping from presets ---------------------------------------------------------

func _test_gi_quality_mapping(t: TestCtx) -> void:
	t.eq(GIBridge.gi_quality_for("High", true), GI.QUALITY_HIGH, "quality map: High + gi on -> QUALITY_HIGH")
	t.eq(GIBridge.gi_quality_for("Ultra", true), GI.QUALITY_HIGH, "quality map: Ultra + gi on -> QUALITY_HIGH")
	t.eq(GIBridge.gi_quality_for("Medium", true), GI.QUALITY_OFF, "quality map: Medium -> off")
	t.eq(GIBridge.gi_quality_for("Low", true), GI.QUALITY_OFF, "quality map: Low -> off")
	t.eq(GIBridge.gi_quality_for("Custom", true), GI.QUALITY_LOW, "quality map: Custom + gi on -> QUALITY_LOW")
	t.eq(GIBridge.gi_quality_for("Custom", false), GI.QUALITY_OFF, "quality map: Custom + gi off -> off")
	t.eq(GIBridge.gi_quality_for("High", false), GI.QUALITY_OFF, "quality map: High + gi off -> off")

	var gi: GI = _main.get("gi") as GI
	var bridge: GIBridge = _main.get("gi_bridge") as GIBridge
	if gi == null or bridge == null:
		return
	# Custom preset with gi on -> QUALITY_LOW (4 cascade levels, 14 passes).
	_apply_mem({"gfx_preset": "Custom", "gi": true})
	await t.step(4)
	t.ok(gi.is_active(), "Custom + gi on keeps GI active")
	t.eq(gi.get_built_quality(), GI.QUALITY_LOW, "Custom + gi on builds GI at QUALITY_LOW")
	t.eq(gi.get_level_count(), 4, "QUALITY_LOW has 4 cascade levels")
	t.ok(bridge.feeding() and bridge.last_occluders > 0, "bridge feeds low-quality GI too")
	# Ultra preset -> QUALITY_HIGH.
	_apply_mem({"gfx_preset": "Ultra", "gi": true})
	await t.step(4)
	t.eq(gi.get_built_quality(), GI.QUALITY_HIGH, "Ultra preset builds GI at QUALITY_HIGH")
	t.eq(gi.get_level_count(), 6, "QUALITY_HIGH has 6 cascade levels")
	# Medium / Low presets (gi off in the preset) -> GI off.
	for preset: String in ["Medium", "Low"]:
		var vals: Dictionary = {"gfx_preset": preset}
		for k: String in Settings.PRESETS[preset]:
			vals[k] = Settings.PRESETS[preset][k]
		_apply_mem(vals)
		await t.step(3)
		t.ok(not gi.is_active(), "%s preset leaves GI off" % preset)
		t.eq(bridge.last_occluders, 0, "%s preset: bridge skips submissions" % preset)
		t.ok(gi.get_overlay() != null and not gi.get_overlay().visible, "%s preset: overlay hidden" % preset)
	# Restore High.
	_apply_mem({"gfx_preset": "High", "gi": true, "glow": true, "shadows": true, "particles": 1.0, "debris": true, "res_scale": 1.0})
	await t.step(4)
	t.ok(gi.is_active() and gi.get_built_quality() == GI.QUALITY_HIGH, "back to High: GI active at QUALITY_HIGH")

# --- 3. glow / shadows / particles / debris / res_scale -----------------------------------------

func _test_graphics_settings(t: TestCtx) -> void:
	var fx: Fx = Game.fx as Fx
	t.ok(fx != null and is_instance_valid(fx), "main has an Fx layer")
	if fx == null:
		return
	var env: Environment = fx.get_environment()
	var cam_center: Vector2 = (Game.camera as Camera2D).get_screen_center_position()
	# Initial High state.
	t.eq(fx.capacity(), 3000, "High preset + particles 1.0 gives Fx capacity 3000")
	t.eq(fx.light_count(), 8, "High preset gives 8 pooled FX lights")
	t.ok(env != null and env.glow_enabled, "glow on: FX WorldEnvironment glow is enabled")
	var shadows_ok: bool = fx.light_count() > 0
	for i: int in fx.light_count():
		if not fx.get_light(i).shadow_enabled:
			shadows_ok = false
	t.ok(shadows_ok, "shadows on: every pooled FX light casts shadows")
	# Immediate apply through Settings.set_value (apply_now = true).
	Settings.set_value("glow", false)
	t.ok(env != null and not env.glow_enabled, "Settings.set_value('glow', false) disables glow immediately")
	Settings.set_value("glow", true)
	t.ok(env != null and env.glow_enabled, "Settings.set_value('glow', true) re-enables glow immediately")
	Settings.set_value("shadows", false)
	var all_off: bool = true
	for i: int in fx.light_count():
		if fx.get_light(i).shadow_enabled:
			all_off = false
	t.ok(all_off, "shadows off: light shadow_enabled is false on every pooled light")
	Settings.set_value("shadows", true)
	var all_on: bool = true
	for i: int in fx.light_count():
		if not fx.get_light(i).shadow_enabled:
			all_on = false
	t.ok(all_on, "shadows on again: light shadows restored")

	# Particle density scales capacity and spawn counts.
	Settings.set_value("particles", 0.5)
	t.eq(fx.capacity(), 1500, "particles 0.5 halves High capacity to 1500")
	fx.clear()
	fx.explosion(cam_center, 1.0)
	var half_live: int = fx.live_count()
	Settings.set_value("particles", 1.0)
	t.eq(fx.capacity(), 3000, "particles 1.0 restores capacity 3000")
	fx.clear()
	fx.explosion(cam_center, 1.0)
	var full_live: int = fx.live_count()
	t.gt(float(full_live), float(half_live), "higher particle density spawns more explosion particles (%d vs %d)" % [full_live, half_live])
	Settings.set_value("particles", 0.0)
	t.eq(fx.capacity(), 0, "particles 0 drops Fx capacity to 0")
	t.ok(not fx.is_physics_processing() and not fx.is_processing(), "particles 0 stops Fx processing")
	fx.explosion(cam_center, 2.0)
	t.eq(fx.live_count(), 0, "particles 0: emitters spawn nothing")
	Settings.set_value("particles", 1.0)
	t.eq(fx.capacity(), 3000, "particles 1.0 brings capacity back")

	# Debris toggle: debris() and explosion chunks vanish.
	fx.clear()
	Settings.set_value("debris", true)
	fx.debris(Vector2.ZERO, Vector2.ZERO, 8, Color.WHITE)
	t.eq(fx.live_count(), 8, "debris on: debris(8) spawns 8 chunks")
	fx.clear()
	Settings.set_value("debris", false)
	fx.debris(Vector2.ZERO, Vector2.ZERO, 8, Color.WHITE)
	t.eq(fx.live_count(), 0, "debris off: debris() is a no-op")
	fx.explosion(cam_center, 1.5)
	var chunks: int = fx.count_texture(Fx.T_DEBRIS_0) + fx.count_texture(Fx.T_DEBRIS_1) + fx.count_texture(Fx.T_DEBRIS_2) + fx.count_texture(Fx.T_DEBRIS_3)
	t.eq(chunks, 0, "debris off: explosions spawn no debris chunks")
	t.gt(float(fx.live_count()), 0.0, "debris off: explosions still spawn fire/smoke")
	fx.clear()
	Settings.set_value("debris", true)
	fx.explosion(cam_center, 1.0)
	var chunks_on: int = fx.count_texture(Fx.T_DEBRIS_0) + fx.count_texture(Fx.T_DEBRIS_1) + fx.count_texture(Fx.T_DEBRIS_2) + fx.count_texture(Fx.T_DEBRIS_3)
	t.gt(float(chunks_on), 0.0, "debris on again: explosions spawn debris chunks")
	fx.clear()

	# Resolution scale resizes the world SubViewport (and GI rebuilds to match).
	var wv: SubViewport = _main.get("world_viewport") as SubViewport
	var win_px := Vector2(get_window_size())
	if win_px.x < 16.0 or win_px.y < 16.0:
		win_px = Vector2(1920, 1080)
	Settings.set_value("res_scale", 0.5)
	await t.step(4)
	# The viewport has a 64 px minimum (headless windows are tiny); either way the size must
	# match the resolution-scale formula exactly.
	var want_half := Vector2i(maxi(64, roundi(win_px.x * 0.5)), maxi(64, roundi(win_px.y * 0.5)))
	t.eq(wv.size, want_half, "res_scale 0.5 resizes the world viewport to the scaled size (%s)" % str(want_half))
	var gi: GI = _main.get("gi") as GI
	if gi != null:
		t.eq(gi._built_size, wv.size, "GI rebuilt for the scaled viewport size")
	Settings.set_value("res_scale", 1.0)
	await t.step(4)
	var want_full := Vector2i(maxi(64, roundi(win_px.x)), maxi(64, roundi(win_px.y)))
	t.eq(wv.size, want_full, "res_scale 1.0 resizes the world viewport back to the window size (%s)" % str(want_full))
	# Low preset through the real settings screen path: no glow, no lights/shadows, low particles.
	Settings.set_preset("Low")
	await t.step(3)
	t.eq(fx.capacity(), 240, "Low preset sets Fx capacity 600 * 0.4 density = 240")
	t.eq(fx.light_count(), 0, "Low preset removes pooled FX lights")
	t.ok(env != null and not env.glow_enabled, "Low preset turns glow off")
	t.ok(gi != null and not gi.is_active(), "Low preset turns GI off")
	Settings.set_preset("High")
	await t.step(4)
	t.ok(env != null and env.glow_enabled, "High preset restores glow")
	t.ok(gi != null and gi.is_active(), "High preset restores GI")

func get_window_size() -> Vector2i:
	if _main != null and is_instance_valid(_main) and _main.is_inside_tree():
		return _main.get_window().size
	return Vector2i(1920, 1080)

# --- 4. explosion overexposure tuning -----------------------------------------------------------

func _test_fx_overexposure(t: TestCtx) -> void:
	var fx: Fx = Game.fx as Fx
	if fx == null:
		return
	fx.clear()
	fx.explosion(Vector2(100.0, 100.0), 2.5)
	var max_r: float = 0.0
	var hard_r: float = 0.0
	for i: int in fx.pool.active_n:
		var s: int = fx.pool.active_slot(i)
		max_r = maxf(max_r, fx.pool.r0[s])
		if fx.pool.tex[s] == Fx.T_GLOW_HARD:
			hard_r = maxf(hard_r, fx.pool.r0[s])
	t.gt(float(hard_r), 0.0, "big explosion still has a hot core particle")
	t.ok(hard_r <= 1.7, "explosion core flash peak stays below white-out (r=%.2f)" % hard_r)
	t.ok(max_r <= 1.9, "explosion particle peak colours stay in HDR range (max r=%.2f)" % max_r)
	t.ok(fx.active_lights() >= 1, "big explosion still flashes a dynamic light")
	var best_e: float = 0.0
	for i: int in fx.light_count():
		best_e = maxf(best_e, fx.light_energy(i))
	t.ok(best_e > 0.0 and best_e <= 1.3, "explosion light flash energy is toned down (%.2f)" % best_e)
	fx.clear()

# --- 5. starter sensor --------------------------------------------------------------------------

func _test_starter_sensor(t: TestCtx) -> void:
	var d: ShipDesign = ExampleDesigns.starter_ship()
	var sensors: int = 0
	for uid_v: Variant in d.parts:
		if str((d.parts[uid_v] as Dictionary).get("def", "")) == "sensor":
			sensors += 1
	t.eq(sensors, 1, "starter ship carries one sensor part")
	var st: Dictionary = d.compute_stats()
	t.approx(float(st.get("sensor_range", 0.0)), 900.0, 0.01, "starter ship sensor range is 900 px")
	t.eq(d.bounds(), Rect2i(0, 0, 7, 3), "starter hull bounds are unchanged by the nose sensor")
	var val: Dictionary = d.validate()
	t.ok(bool(val.get("ok", false)), "starter ship still validates")
	t.ok((val.get("warnings", []) as Array).is_empty(), "starter ship validates with no warnings (%s)" % str(val.get("warnings", [])))
	t.gt(float(st.get("power_gen", 0.0)), 0.0, "starter ship still generates power")
	t.gt(float(st.get("battery", 0.0)), 0.0, "starter ship still has a battery buffer")
	var galaxy_design: Variant = _main.call("_galaxy_starter_design")
	if galaxy_design is ShipDesign:
		var gd: ShipDesign = galaxy_design as ShipDesign
		var g_sensor: int = 0
		for uid_v2: Variant in gd.parts:
			if str((gd.parts[uid_v2] as Dictionary).get("def", "")) == "sensor":
				g_sensor += 1
		t.eq(g_sensor, 1, "galaxy starter refit keeps the sensor part")
		t.gt(float((gd.compute_stats() as Dictionary).get("sensor_range", 0.0)), 600.0, "galaxy starter has real sensor range above the 600 px fallback")

# --- 6. HUD binding bar icons -------------------------------------------------------------------

func _test_binding_icons(t: TestCtx) -> void:
	var hud: Hud = Game.hud as Hud
	var player: Player = Game.player as Player
	t.ok(hud != null and is_instance_valid(hud), "main has a HUD")
	if hud == null or player == null or player.vessel == null:
		return
	var v: Vessel = player.vessel
	var slots: Array = hud.binding_slots(v)
	t.eq(slots.size(), C.BIND_SLOTS, "binding_slots returns 12 slots")
	t.eq((slots[0] as Array).size(), 1, "starter has one part bound to slot 1 (part_1)")
	if (slots[0] as Array).size() >= 1:
		var entry: Dictionary = (slots[0] as Array)[0]
		t.eq(str(entry.get("def", "")), "wpn_pulse", "slot 1 is bound to the pulse laser")
	var icon: Dictionary = hud.binding_icon("wpn_pulse")
	t.ok(bool(icon.get("is_part_art", false)), "binding icon uses the part art texture")
	t.ok(icon.get("tex", null) is Texture2D, "binding icon texture is a Texture2D")
	var src: Rect2 = icon.get("src", Rect2(0, 0, 0, 0))
	t.eq(src.size, Vector2(32.0, 32.0), "binding icon crops a 32x32 part art cell")
	t.ok(src.position.x > 0.0 or src.position.y > 0.0, "binding icon crop is a real atlas region, not the fallback cell")
	t.ok(not Art.has("icon:wpn_pulse"), "no dedicated UI icon exists for the pulse laser (part art crop is used)")
	var fallback_icon: Dictionary = hud.binding_icon("__no_such_part__")
	t.ok(bool(fallback_icon.get("is_part_art", false)), "unknown part ids still return a drawable fallback texture")
	t.eq((fallback_icon.get("src", Rect2(0, 0, 0, 0)) as Rect2).size, Vector2(32.0, 32.0), "fallback binding icon rect is 32x32")

# --- 7. camera zoom polish ----------------------------------------------------------------------

func _test_camera_zoom(t: TestCtx) -> void:
	t.approx(CameraRig.PILOT_ZOOM_SMALL, 1.0, 0.0001, "small-ship pilot zoom is 1.0")
	t.approx(CameraRig.ON_FOOT_ZOOM, 3.2, 0.0001, "on-foot interior camera zoom is 3.2")
	t.ok(CameraRig.ON_FOOT_ZOOM <= CameraRig.ZOOM_MAX, "on-foot zoom stays within the camera zoom limit")
	var cam: CameraRig = Game.camera as CameraRig
	var player: Player = Game.player as Player
	if player != null and player.state == Player.State.PILOT:
		Game.set_player_mode(C.PM_PILOT)
		t.approx(cam.zoom_goal(), 1.0, 0.06, "small starter ship camera zoom goal is about 1.0 in flight")

# --- 8. GI interior + planet terrain submissions -------------------------------------------------

func _test_interior_and_terrain_gi(t: TestCtx) -> void:
	var gi: GI = _main.get("gi") as GI
	var bridge: GIBridge = _main.get("gi_bridge") as GIBridge
	var player: Player = Game.player as Player
	if gi == null or bridge == null or player == null:
		return
	_apply_mem({"gfx_preset": "High", "gi": true})
	await t.step(3)
	# --- on-foot interior: solid tiles as occluders, room/prop/occupant emitters ---
	t.ok(player.enter_on_foot(), "player steps on foot into the starter interior")
	await t.step(8)
	var pv: Vessel = player.vessel
	t.ok(pv != null and pv.interior_visible, "starter interior view is active on foot")
	t.gt(float(bridge.last_interior_occluders), 0.0, "interior GI submits solid wall/prop tiles (%d)" % bridge.last_interior_occluders)
	t.gt(float(bridge.last_emitters), 0.0, "interior GI submits room/prop/occupant emitters (%d)" % bridge.last_emitters)
	t.ok(gi.get_occluder_count() <= GIBridge.MAX_OCCLUDERS + GIBridge.MAX_TERRAIN_TILES, "interior occluders stay capped")
	var sat: bool = player.sit_at_helm()
	await t.step(4)
	t.ok(sat, "player sits back at the helm")
	t.eq(player.state, Player.State.PILOT, "back in PILOT after sitting")
	await t.step(6)
	t.ok(bridge.last_occluders > 0, "hull GI submissions return after leaving the interior")

	# --- planet surface: solid terrain tiles as occluders ---
	var vp: SubViewport = Game.world_viewport
	if vp == null:
		return
	var shot_cam := Camera2D.new()
	shot_cam.name = "PolishPlanetCam"
	shot_cam.process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS
	var planet := Planet.new()
	planet.name = "PolishTestPlanet"
	var center := Vector2(60000.0, 60000.0)
	planet.setup(424242, "verdant", 4000.0, center, {"name": "Polish Test"})
	# Locate a solid surface tile near the planet centre and aim a temporary camera at it.
	var gen: TerrainGen = planet.gen
	var cwt: Vector2i = planet.world_to_tile(center)
	var spot := Vector2.INF
	for ring: int in range(2, 180, 2):
		for a: int in 24:
			var ang: float = float(a) * TAU / 24.0
			var tx: int = cwt.x + roundi(cos(ang) * float(ring))
			var ty: int = cwt.y + roundi(sin(ang) * float(ring))
			var tid: int = gen.tile_id(tx, ty)
			if tid <= 0:
				continue
			var flags: int = TileWorld.flags_of(tid)
			if (flags & C.T_SOLID) != 0 and (flags & C.T_GLASS) == 0:
				spot = planet.tile_to_world(tx, ty)
				break
		if spot.is_finite():
			break
	if not spot.is_finite():
		spot = center
	vp.add_child(shot_cam)
	vp.add_child(planet)
	shot_cam.position = spot
	shot_cam.zoom = Vector2(1.0, 1.0)
	shot_cam.make_current()
	planet.set_view_mode("surface")
	planet.day_length = 100000.0
	planet.time_of_day = 0.35
	for i: int in 3:
		await t.step(1)
		planet.update_streaming(spot, Vector2(1800.0, 1000.0), 1.0)
	bridge.refresh_planets()
	await t.step(3)
	t.ok(bridge.get_planets_tracked() >= 1, "bridge tracks the planet at runtime")
	t.gt(float(bridge.last_terrain_occluders), 0.0, "planet surface GI submits solid terrain tiles (%d)" % bridge.last_terrain_occluders)
	# Turning GI off skips terrain submissions too.
	_apply_mem({"gi": false})
	await t.step(2)
	t.eq(bridge.last_terrain_occluders, 0, "GI off: terrain submissions are skipped")
	_apply_mem({"gi": true})
	await t.step(2)
	# Cleanup temporary planet + camera and restore the real camera.
	shot_cam.queue_free()
	planet.queue_free()
	await t.step(3)
	if Game.camera != null and is_instance_valid(Game.camera):
		(Game.camera as Camera2D).make_current()
	await t.step(2)

# --- 9. adaptive audio state --------------------------------------------------------------------

func _test_audio_integration(t: TestCtx) -> void:
	var main := _main
	var player: Player = Game.player as Player
	var ui: ScreenManager = Game.ui as ScreenManager
	t.ok(main != null and player != null and ui != null, "audio test has main, player and UI")
	if main == null or player == null or ui == null:
		return
	Sfx.stop_all()
	main.set("_audio_combat_hold", 0.0)
	main.set("_audio_combat_on", false)
	await t.step(1)
	# Flight: space base + amb_space loop.
	main.call("_sync_audio_state")
	t.eq(Sfx.music_base(), "space", "flight music base is 'space'")
	t.ok(Sfx.is_loop_on("amb_space"), "flight starts the amb_space ambience loop")
	t.ok(not Sfx.is_loop_on("amb_station"), "flight keeps the station ambience off")
	await t.step(20)
	t.gt(Sfx.loop_gain("amb_space"), 0.1, "amb_space loop fades in during flight")
	# Title menu: menu theme + station ambience; closing returns to flight.
	var menu_node: Node = ui.open("main_menu")
	await t.step(2)
	t.ok(menu_node is MainMenu, "main menu opens for the audio check")
	t.eq(Sfx.music_base(), "menu", "title menu switches music to the menu theme")
	t.ok(Sfx.is_loop_on("amb_station"), "title menu plays station ambience")
	t.ok(not Sfx.is_loop_on("amb_space"), "title menu stops the flight ambience")
	ui.close(menu_node)
	await t.step(2)
	t.eq(Sfx.music_base(), "space", "closing the title menu returns to space music")
	t.ok(Sfx.is_loop_on("amb_space") and not Sfx.is_loop_on("amb_station"), "closing the title menu returns to flight ambience")
	# Combat danger: a hostile vessel nearby brings in the combat layer.
	var pv: Vessel = player.vessel
	var center: Vector2 = Targeting.center(pv) if pv != null else Vector2.ZERO
	var pirate := Vessel.new()
	pirate.name = "PolishAudioPirate"
	Game.world.add_child(pirate)
	pirate.setup(ExampleDesigns.starter_ship(), {"team": C.TEAM_PIRATE, "pos": center + Vector2(520.0, 0.0), "rot": 0.0})
	await t.step(2)
	main.call("_sync_audio_state")
	t.ok(bool(main.get("_audio_combat_on")), "nearby hostile activates the combat music layer")
	t.eq(Sfx.music_base(), "space", "combat keeps the space base layer")
	await t.step(70)
	t.gt(Sfx.music_gain("combat"), 0.3, "combat layer fades in while danger is present")
	pirate.queue_free()
	await t.step(2)
	main.set("_audio_combat_hold", 0.0)
	main.call("_sync_audio_state")
	t.ok(not bool(main.get("_audio_combat_on")), "combat layer is released once danger clears")
	t.eq(Sfx.music_base(), "space", "space base stays after combat")
	await t.step(70)
	t.lt(Sfx.music_gain("combat"), 0.7, "combat layer fades back out")
	# Warp: drop combat + ambience while jumping.
	player._set_state(Player.State.WARPING)
	main.call("_sync_audio_state")
	t.eq(Sfx.music_base(), "space", "warp keeps the calm space base")
	t.ok(not Sfx.is_loop_on("amb_space"), "warp drops the flight ambience loop")
	player._set_state(Player.State.PILOT)
	main.call("_sync_audio_state")
	await t.step(2)
	# Landing / exploring: planet base + planet wind loop.
	player._set_state(Player.State.LANDED)
	main.call("_sync_audio_state")
	t.eq(Sfx.music_base(), "planet", "landed on a planet switches to the planet music base")
	t.ok(Sfx.is_loop_on("amb_planet_wind"), "landed on a calm world plays the wind ambience")
	t.ok(not Sfx.is_loop_on("amb_space"), "landed stops the space ambience")
	player._set_state(Player.State.PILOT)
	main.call("_sync_audio_state")
	await t.step(2)
	t.eq(Sfx.music_base(), "space", "take-off returns to space music")
	t.ok(Sfx.is_loop_on("amb_space") and not Sfx.is_loop_on("amb_planet_wind"), "take-off returns to space ambience")
	# On foot inside a vessel: station-like interior hum.
	t.ok(player.enter_on_foot(), "player steps on foot for the interior audio check")
	main.call("_sync_audio_state")
	t.eq(Sfx.music_base(), "space", "on foot inside a vessel keeps the space music base")
	t.ok(Sfx.is_loop_on("amb_station") and not Sfx.is_loop_on("amb_space"), "on foot inside swaps to the interior hum")
	var sat: bool = player.sit_at_helm()
	await t.step(3)
	t.ok(sat, "player sits back down after the on-foot audio check")
	main.call("_sync_audio_state")
	t.ok(Sfx.is_loop_on("amb_space") and not Sfx.is_loop_on("amb_station"), "sitting back down restores flight ambience")
	# audio_plan pure data sanity.
	var plan: Dictionary = main.call("audio_plan")
	t.eq(str(plan.get("base", "")), "space", "audio_plan reports space base in flight")
	t.ok((plan.get("loops", {}) as Dictionary).has("amb_space"), "audio_plan lists amb_space in flight")

# --- 10. audio sliders live + persistence -------------------------------------------------------

func _test_audio_sliders(t: TestCtx) -> void:
	var idx_m: int = AudioServer.get_bus_index("Music")
	var idx_s: int = AudioServer.get_bus_index("SFX")
	var idx_master: int = AudioServer.get_bus_index("Master")
	t.ok(idx_m >= 0 and idx_s >= 0, "Music and SFX buses exist")
	if idx_m < 0 or idx_s < 0:
		return
	t.eq(Sfx.music_bus("space"), "Music", "music layers play on the Music bus")
	var voice_bus_ok: bool = true
	Sfx.stop_all()
	await t.step(1)
	Sfx.play("click", 1.0, 1.0)
	for fv: Dictionary in Sfx.debug_voices():
		if str(fv.get("bus", "")) != "SFX":
			voice_bus_ok = false
	t.ok(voice_bus_ok, "one-shot voices play on the SFX bus")
	Sfx.stop_all()
	Settings.set_value("vol_music", 0.37)
	await t.step(1)
	t.approx(AudioServer.get_bus_volume_db(idx_m), linear_to_db(0.37), 0.05, "music slider updates the Music bus live")
	Settings.set_value("vol_sfx", 0.42)
	t.approx(AudioServer.get_bus_volume_db(idx_s), linear_to_db(0.42), 0.05, "sfx slider updates the SFX bus live")
	Settings.set_value("vol_master", 0.0)
	t.ok(AudioServer.is_bus_mute(idx_master), "master 0 mutes the Master bus")
	Settings.set_value("vol_master", 0.8)
	t.ok(not AudioServer.is_bus_mute(idx_master), "master above 0 unmutes the Master bus")
	# Persistence round trip through the settings file (original file restored in cleanup).
	Settings.set_value("vol_music", 0.43)
	Settings.data["vol_music"] = 0.1
	Settings.load_settings()
	t.approx(float(Settings.get_value("vol_music")), 0.43, 0.001, "volume slider value persists across Settings.load_settings()")
	# Put the in-memory backup back for the remaining cleanup.
	for k: String in _saved:
		Settings.set_value(k, _saved[k], false)
	Ev.emit("settings_changed", {})
