extends RefCounted
## Rendering options suite: rendering backend (Vulkan / DirectX 12 / OpenGL) selection + relaunch
## argument builder, software ray/path-traced GI modes (quality 3/4), FSR 1.0 2D upscaler
## material wiring, and the new SettingsScreen controls (including disabled FSR 2.2/3/4 & DLSS).

const MAIN_SCENE := "res://src/main.tscn"
const SETTINGS_SCREEN := "res://src/ui/settings_screen.gd"

var _had_file := false
var _saved_text := ""
var _saved_data: Dictionary = {}

func _backup() -> void:
	_saved_data = Settings.data.duplicate(true)
	_had_file = FileAccess.file_exists(Settings.PATH)
	if _had_file:
		_saved_text = FileAccess.get_file_as_string(Settings.PATH)

func _restore() -> void:
	if _had_file:
		var f := FileAccess.open(Settings.PATH, FileAccess.WRITE)
		if f != null:
			f.store_string(_saved_text)
			f.close()
	else:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(Settings.PATH))
	Settings.data = _saved_data.duplicate(true)
	Settings.apply()

func _apply_mem(vals: Dictionary) -> void:
	for k: String in vals:
		Settings.set_value(k, vals[k], false)
	Ev.emit("settings_changed", {})

func run(t: TestCtx) -> void:
	await t.step(1)
	_backup()
	Settings.data = Settings.DEFAULTS.duplicate(true)
	Settings.apply()

	# --- 1. defaults + pure helpers ------------------------------------------------------------
	t.eq(bool(Settings.DEFAULTS.get("ray_tracing", true)), false, "ray_tracing defaults off")
	t.eq(bool(Settings.DEFAULTS.get("path_tracing", true)), false, "path_tracing defaults off")
	t.eq(str(Settings.DEFAULTS.get("upscaler", "")), "off", "upscaler defaults off")
	t.eq(str(Settings.DEFAULTS.get("render_api", "")), "vulkan", "render_api defaults to vulkan")
	t.eq(Settings.render_api_label("vulkan"), "Vulkan (Forward+)", "vulkan label")
	t.eq(Settings.render_api_label("d3d12"), "DirectX 12 (Forward+)", "d3d12 label")
	t.eq(Settings.render_api_label("opengl3"), "OpenGL (Compatibility)", "opengl3 label")
	t.ok(Settings.RENDER_API_ORDER.has("vulkan") and Settings.RENDER_API_ORDER.has("d3d12") and Settings.RENDER_API_ORDER.has("opengl3"), "render API order lists vulkan/d3d12/opengl3")
	t.ok(Settings.render_api_available("vulkan"), "vulkan available")
	t.eq(Settings.render_api_available("d3d12"), OS.get_name() == "Windows", "d3d12 availability follows OS")
	t.ok(Settings.render_api_available("opengl3"), "opengl3 fallback available")
	var cur_api := Settings.current_render_api()
	t.ok(cur_api == "vulkan" or cur_api == "d3d12" or cur_api == "opengl3", "current_render_api returns a known API (%s)" % cur_api)

	var eng := PackedStringArray(["--path", ".", "res://src/main.tscn", "--rendering-driver", "vulkan", "--rendering-method=forward_plus", "--audio-driver", "Dummy"])
	var usr := PackedStringArray(["--no-menu", "--render-api-applied", "--seed=7"])
	var a_dx := Settings.build_relaunch_args("d3d12", eng, usr)
	t.eq(a_dx[0], "--rendering-driver", "relaunch args put driver flag first")
	t.eq(a_dx[1], "d3d12", "d3d12 driver selected")
	t.eq(a_dx[2], "--rendering-method", "relaunch args put method flag next")
	t.eq(a_dx[3], "forward_plus", "d3d12 uses Forward+")
	t.ok(a_dx.has("--path") and a_dx.has("res://src/main.tscn") and a_dx.has("--audio-driver"), "existing engine args preserved")
	var vulkan_old := 0
	for a_v: String in a_dx:
		if a_v == "vulkan":
			vulkan_old += 1
	t.eq(vulkan_old, 0, "old rendering-driver value removed")
	var marker_count := 0
	for a_v2: String in a_dx:
		if a_v2 == "--render-api-applied":
			marker_count += 1
		if a_v2 == "forward_plus" or a_v2 == "vulkan":
			pass
	t.eq(marker_count, 1, "single render-api-applied marker appended")
	t.ok(a_dx.has("--no-menu") and a_dx.has("--seed=7"), "user args preserved")
	t.eq(a_dx[a_dx.size() - 1], "--render-api-applied", "marker is the final arg")
	var sep := a_dx.find("--")
	t.ok(sep > 0 and a_dx.find("--no-menu") > sep, "user args come after the -- separator")
	var a_gl := Settings.build_relaunch_args("opengl3", PackedStringArray(["res://src/main.tscn"]), PackedStringArray())
	t.eq(a_gl[1], "opengl3", "opengl3 driver selected")
	t.eq(a_gl[3], "gl_compatibility", "opengl3 uses gl_compatibility method")
	var a_vk := Settings.build_relaunch_args("vulkan", PackedStringArray(["res://src/main.tscn"]), PackedStringArray())
	t.eq(a_vk[1], "vulkan", "vulkan driver selected")
	t.eq(a_vk[3], "forward_plus", "vulkan uses Forward+")
	t.eq(Settings.relaunch_with_render_api("d3d12"), false, "relaunch is a safe no-op in headless tests")
	var path_added := Settings.ensure_project_path_args(PackedStringArray(["res://src/main.tscn"]), true, "C:/game/project/")
	t.ok(path_added.size() == 3 and path_added[0] == "--path" and path_added[1] == "C:/game/project" and path_added[2] == "res://src/main.tscn", "editor relaunch injects --path <project> when missing")
	var path_kept := Settings.ensure_project_path_args(PackedStringArray(["--path", "/already", "res://src/main.tscn"]), true, "/other")
	t.eq(path_kept.size(), 3, "existing --path is not duplicated")
	var exported := Settings.ensure_project_path_args(PackedStringArray(["--benchmark"]), false, "/ignored")
	t.ok(exported.size() == 1 and exported[0] == "--benchmark", "exported build relaunch does not inject --path")

	# --- 2. SettingsScreen controls -----------------------------------------------------------
	var scr: Control = (load(SETTINGS_SCREEN) as GDScript).new()
	t.tree.root.add_child(scr)
	await t.step(2)
	t.ok(scr._toggles.has("ray_tracing") and scr._toggles.has("path_tracing"), "settings screen has ray/path tracing toggles")
	t.ok(scr._upscaler_opt is OptionButton and scr._render_api_opt is OptionButton, "settings screen has upscaler and render API dropdowns")
	t.ok(scr._restart_api_btn is Button, "settings screen has restart-to-apply button")
	var up_opt := scr._upscaler_opt as OptionButton
	t.eq(up_opt.item_count, 7, "upscaler exposes off, FSR 1.0, Temporal 2D and unavailable FSR 2.2/3/4 + DLSS entries")
	t.ok(not up_opt.is_item_disabled(0) and not up_opt.is_item_disabled(1) and not up_opt.is_item_disabled(2), "Off, FSR 1.0 and Temporal 2D are selectable")
	var all_disabled := true
	for di in range(3, up_opt.item_count):
		if not up_opt.is_item_disabled(di):
			all_disabled = false
	t.ok(all_disabled, "FSR 2.2 / FSR 3 / FSR 4 / DLSS entries are disabled/unavailable")
	up_opt.item_selected.emit(1)
	t.eq(str(Settings.get_value("upscaler")), "fsr1", "selecting FSR 1.0 writes upscaler setting")
	up_opt.item_selected.emit(2)
	t.eq(str(Settings.get_value("upscaler")), "temporal", "selecting Temporal 2D writes upscaler setting")
	up_opt.item_selected.emit(3)
	t.eq(str(Settings.get_value("upscaler")), "temporal", "disabled FSR 2.2 selection is ignored")
	up_opt.item_selected.emit(0)
	t.eq(str(Settings.get_value("upscaler")), "off", "selecting Off clears upscaler")

	var ray_cb := scr._toggles["ray_tracing"] as CheckBox
	var path_cb := scr._toggles["path_tracing"] as CheckBox
	ray_cb.button_pressed = true
	ray_cb.toggled.emit(true)
	t.eq(bool(Settings.get_value("ray_tracing")), true, "Ray tracing toggle stores true")
	t.eq(bool(Settings.get_value("gi")), true, "enabling ray tracing also enables GI")
	t.eq(bool(Settings.get_value("path_tracing")), false, "enabling ray tracing leaves path tracing off")
	path_cb.button_pressed = true
	path_cb.toggled.emit(true)
	t.eq(bool(Settings.get_value("path_tracing")), true, "Path tracing toggle stores true")
	t.eq(bool(Settings.get_value("ray_tracing")), false, "enabling path tracing turns ray tracing off")
	(scr._toggles["gi"] as CheckBox).button_pressed = false
	(scr._toggles["gi"] as CheckBox).toggled.emit(false)
	t.eq(bool(Settings.get_value("gi")), false, "GI toggle off")
	t.eq(bool(Settings.get_value("path_tracing")), false, "turning GI off also turns path tracing off")
	t.eq(bool(Settings.get_value("ray_tracing")), false, "turning GI off also turns ray tracing off")

	var api_opt := scr._render_api_opt as OptionButton
	t.eq(api_opt.item_count, 3, "render API dropdown lists vulkan/opengl3 (+ d3d12 on Windows)")
	if OS.get_name() == "Windows":
		api_opt.item_selected.emit(1)
		t.eq(str(Settings.get_value("render_api")), "d3d12", "selecting DirectX 12 stores render_api")
	api_opt.item_selected.emit(0)
	t.eq(str(Settings.get_value("render_api")), "vulkan", "selecting Vulkan stores render_api")
	scr.queue_free()
	await t.step(2)

	# --- 2b. temporal motion-vector math (pure helpers mirroring the shader) -------------------
	var zc := TemporalUpscaler.encode_motion_color(Vector2.ZERO)
	var zq := Color(roundi(zc.r * 255.0) / 255.0, roundi(zc.g * 255.0) / 255.0, zc.b, 1.0)
	t.ok(TemporalUpscaler.decode_motion_uv(zq).length() < 0.0001, "zero motion vector encodes to neutral 0.5 / 128 and decodes to 0")
	var mv := Vector2(0.008, -0.011)
	var mcol := TemporalUpscaler.encode_motion_color(mv)
	var mq := Color(roundi(mcol.r * 255.0) / 255.0, roundi(mcol.g * 255.0) / 255.0, mcol.b, 1.0)
	var mdec := TemporalUpscaler.decode_motion_uv(mq)
	t.approx(mdec.x, mv.x, 0.00025, "encoded motion vector X decodes accurately")
	t.approx(mdec.y, mv.y, 0.00025, "encoded motion vector Y decodes accurately")
	var clampe := TemporalUpscaler.encode_motion_color(Vector2(99.0, -99.0))
	t.ok(clampe.r > 0.999 and clampe.g < 0.001, "extreme motion vectors clamp to the representable range")
	var pan_uv := TemporalUpscaler.reproject_uv(Vector2(0.5, 0.5), Vector2(100.0, 0.0), Vector2(1000.0, 500.0), Vector2(0.0, 0.0), Vector2(1000.0, 500.0))
	t.approx(pan_uv.x, 0.6, 0.0001, "camera pan reprojects current centre to previous screen UV")
	var zoom_uv := TemporalUpscaler.reproject_uv(Vector2(0.75, 0.5), Vector2.ZERO, Vector2(1000.0, 500.0), Vector2.ZERO, Vector2(500.0, 250.0))
	t.approx(zoom_uv.x, 1.0, 0.0001, "camera zoom-out reprojection expands previous screen UV")
	var obj_uv := TemporalUpscaler.motion_uv_for(Vector2(0.0, 0.0), Vector2(10.0, 0.0), Vector2(1600.0, 900.0))
	t.approx(obj_uv.x, -10.0 / 1600.0, 0.00001, "object motion vector points from current back to previous screen position")
	var obj_reproj := TemporalUpscaler.reproject_uv(Vector2(0.5, 0.5), Vector2.ZERO, Vector2(1600.0, 900.0), Vector2.ZERO, Vector2(1600.0, 900.0), obj_uv)
	t.approx(obj_reproj.x, 0.5 - 10.0 / 1600.0, 0.00001, "object motion vector shifts static camera reprojection for moving ships")
	t.ok(TemporalUpscaler.HISTORY_WEIGHT > 0.5 and TemporalUpscaler.HISTORY_WEIGHT < 0.95, "temporal history weight is in a stable accumulation range")

	# --- 3. GI ray/path quality mapping + live quality ----------------------------------------
	t.eq(GIBridge.gi_quality_for("High", true), GI.QUALITY_HIGH, "quality map: High + gi -> HIGH")
	t.eq(GIBridge.gi_quality_for("High", true, true, false), GI.QUALITY_RT, "quality map: ray tracing overrides to QUALITY_RT")
	t.eq(GIBridge.gi_quality_for("High", true, false, true), GI.QUALITY_PATH, "quality map: path tracing overrides to QUALITY_PATH")
	t.eq(GIBridge.gi_quality_for("High", true, true, true), GI.QUALITY_PATH, "path tracing wins when both flags set")
	t.eq(GIBridge.gi_quality_for("Low", true, true, false), GI.QUALITY_RT, "ray tracing works even from Low preset when GI on")
	t.eq(GIBridge.gi_quality_for("High", false, true, false), GI.QUALITY_OFF, "GI toggle off leaves ray tracing off")
	t.eq(GIBridge.gi_quality_for("High", false, false, true), GI.QUALITY_OFF, "GI toggle off leaves path tracing off")

	# --- 4. live main: RT/PATH rebuilds + FSR shader material ---------------------------------
	Settings.data = Settings.DEFAULTS.duplicate(true)
	Settings.apply()
	var main: Node = (load(MAIN_SCENE) as PackedScene).instantiate()
	main.set("forced_mode", "arena")
	t.tree.root.add_child(main)
	await t.step(8)
	var gi: GI = main.get("gi") as GI
	var bridge: GIBridge = main.get("gi_bridge") as GIBridge
	var wt := main.get("world_tex") as TextureRect
	t.ok(gi != null and bridge != null and wt != null, "main exposes GI, GI bridge and world texture")
	if gi != null and bridge != null and wt != null:
		_apply_mem({"gfx_preset": "High", "gi": true, "ray_tracing": false, "path_tracing": false, "upscaler": "off", "res_scale": 1.0})
		await t.step(5)
		t.eq(gi.get_built_quality(), GI.QUALITY_HIGH, "High preset builds QUALITY_HIGH")
		var resets_before_rt: int = gi.get_history_reset_count()
		_apply_mem({"ray_tracing": true})
		await t.step(5)
		t.eq(gi.get_built_quality(), GI.QUALITY_RT, "ray tracing builds QUALITY_RT")
		t.eq(gi.get_level_count(), 7, "QUALITY_RT uses 7 cascade levels")
		t.ok(gi.is_active() and bridge.feeding(), "ray-traced GI active and fed")
		t.ok(gi.get_history_reset_count() > resets_before_rt, "ray tracing quality switch resets GI temporal history")
		t.eq(gi.get_pass_viewports().size(), gi.get_pass_count(), "ray-traced GI pass viewports match pass count")
		var resets_before_path: int = gi.get_history_reset_count()
		_apply_mem({"ray_tracing": false, "path_tracing": true})
		await t.step(5)
		t.eq(gi.get_built_quality(), GI.QUALITY_PATH, "path tracing builds QUALITY_PATH")
		t.eq(gi.get_level_count(), 7, "QUALITY_PATH uses 7 cascade levels")
		t.ok(gi.get_history_reset_count() > resets_before_path, "path tracing quality switch resets GI temporal history")
		var path_tmat := gi._irr_mats[0] as ShaderMaterial
		t.approx(float(path_tmat.get_shader_parameter("history_weight")), float(GI.TEMPORAL_CFG[GI.QUALITY_PATH]["hist"]), 0.0001,
			"path-traced GI temporal resolve uses the configured history weight")
		_apply_mem({"path_tracing": false, "ray_tracing": false})
		await t.step(5)
		t.eq(gi.get_built_quality(), GI.QUALITY_HIGH, "turning tracing off restores preset quality")
		_apply_mem({"upscaler": "fsr1", "res_scale": 0.75})
		await t.step(3)
		var mat := wt.material as ShaderMaterial
		t.ok(mat != null and mat.shader != null and mat.shader.resource_path.ends_with("fsr1_2d.gdshader"), "upscaler=fsr1 assigns the FSR 1.0 EASU+RCAS shader to world display")
		if mat != null:
			t.ok(mat.get_shader_parameter("src_tex") != null, "FSR shader receives world viewport texture")
			var ss_v: Variant = mat.get_shader_parameter("src_size")
			t.ok(ss_v is Vector2 and (ss_v as Vector2).x > 0.0, "FSR shader receives positive source size")
		# Temporal 2D upscaler: ping-pong history viewports, motion map and motion vectors.
		_apply_mem({"upscaler": "temporal", "res_scale": 0.75})
		await t.step(4)
		var temporal := main.get("_temporal") as TemporalUpscaler
		t.ok(temporal != null, "main owns a TemporalUpscaler node")
		if temporal != null:
			t.ok(temporal.shader_ok(), "temporal 2D shader loaded")
			t.ok(temporal.is_active(), "upscaler=temporal activates the temporal resolve")
			t.ok(temporal.motion_map_size().x > 0 and temporal.motion_map_size().y > 0, "motion vector map viewport has a valid size")
			t.ok(temporal._hist_vp.size() == 2 and temporal._hist_mat.size() == 2, "two ping-pong history buffers exist")
			t.ok(temporal._tick_count > 0, "temporal resolve ticks every frame")
			t.ok(wt.material == null, "temporal resolve replaces the direct world display (no FSR material)")
			t.ok(temporal.output_texture() != null and wt.texture == temporal.output_texture(), "world display shows the latest temporal resolve output")
			var pv: Variant = Game.player
			if pv is Player and (pv as Player).vessel != null and is_instance_valid((pv as Player).vessel):
				var vv := (pv as Player).vessel
				vv.linear_velocity = Vector2(260.0, 0.0)
				await t.step(4)
				t.ok(temporal.last_motion_items() > 0, "moving ship emits a motion vector into the motion map (items=%d)" % temporal.last_motion_items())
				vv.linear_velocity = Vector2.ZERO
				await t.step(2)
		_apply_mem({"upscaler": "off", "res_scale": 1.0})
		await t.step(3)
		t.ok(wt.material == null, "upscaler=off clears the world display shader material")
		if temporal != null:
			t.ok(not temporal.is_active(), "upscaler=off deactivates the temporal resolve")
		t.ok(wt.texture == (main.get("world_viewport") as SubViewport).get_texture(), "upscaler=off restores the direct world viewport texture")
	main.queue_free()
	await t.step(3)
	_restore()
	await t.step(1)
