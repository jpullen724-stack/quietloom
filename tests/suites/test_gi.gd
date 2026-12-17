extends RefCounted
## Headless tests for the radiance-cascade GI module (src/gfx/gi.gd).
## Rendering/shader output cannot be verified headless (the dummy renderer never executes the
## shaders); these checks cover the API contract, submission bookkeeping, state transitions,
## quality switching, resize rebuilds, settings opt-out and teardown.

func run(t: TestCtx) -> void:
	_test_api_without_tree(t)
	_test_temporal_helpers(t)
	await _test_in_tree(t)


func _test_temporal_helpers(t: TestCtx) -> void:
	# --- stabilization config contract ---
	for q: int in [GI.QUALITY_RT, GI.QUALITY_PATH]:
		var tc: Dictionary = GI.TEMPORAL_CFG[q]
		var hw: float = float(tc["hist"])
		t.ok(hw >= 0.80 and hw <= 0.92, "quality %d temporal history weight in stable 0.80-0.92 range" % q)
		t.gt(float(tc["spatial"]), 0.0, "quality %d enables mild finest-irradiance spatial denoise" % q)
		t.approx(float(GI.QUALITY_CFG[q]["endpoint_aa"]), 1.0, 0.0001, "quality %d trace endpoints use 4-tap AA" % q)
	t.eq(float(GI.TEMPORAL_CFG[GI.QUALITY_LOW]["hist"]), 0.0, "LOW keeps zero temporal lag")
	t.ok(float(GI.TEMPORAL_CFG[GI.QUALITY_HIGH]["hist"]) > 0.0
		and float(GI.TEMPORAL_CFG[GI.QUALITY_HIGH]["hist"]) < float(GI.TEMPORAL_CFG[GI.QUALITY_RT]["hist"]),
		"HIGH uses lighter temporal blending than RT/PATH")
	t.approx(float(GI.QUALITY_CFG[GI.QUALITY_HIGH]["endpoint_aa"]), 0.0, 0.0001, "HIGH keeps single-tap trace look")
	t.ok(GI.RADIANCE_SOFT_KNEE > 0.0 and GI.RADIANCE_SOFT_MAX > GI.RADIANCE_SOFT_KNEE,
		"radiance firefly soft clamp has a positive knee below its asymptotic cap")

	# --- reprojection math: angled 2.5D camera (non-uniform zoom) ---
	var view := Vector2(320.0, 180.0)
	var old_ct := _ct(Vector2(3.2, 2.496), Vector2(100.0, 50.0), view)
	var new_ct := _ct(Vector2(3.2, 2.496), Vector2(110.0, 50.0), view)
	var r: Dictionary = GI.compute_reprojection(old_ct, new_ct, view)
	t.ok(bool(r["valid"]), "pan reprojection is valid")
	var rs: Vector2 = r["scale"]
	var ro: Vector2 = r["offset"]
	t.approx(rs.x, 1.0, 0.0001, "pan reprojection x scale = 1")
	t.approx(rs.y, 1.0, 0.0001, "pan reprojection y scale = 1")
	t.approx(ro.x, 3.2 * 10.0, 0.001, "pan reprojection x offset = zoom.x * camera delta")
	t.approx(ro.y, 0.0, 0.001, "pan reprojection y offset = 0 for horizontal pan")
	t.ok(not GI.temporal_should_reset(old_ct, new_ct, view), "small pan keeps temporal history")

	# Different non-uniform zoom + translation: verify mapping against direct transforms.
	var old2 := _ct(Vector2(2.0, 1.56), Vector2(50.0, 40.0), view)
	var new2 := _ct(Vector2(2.2, 1.716), Vector2(62.0, 30.0), view)
	var r2: Dictionary = GI.compute_reprojection(old2, new2, view)
	t.ok(bool(r2["valid"]), "non-uniform zoom reprojection is valid")
	var s2: Vector2 = r2["scale"]
	var o2: Vector2 = r2["offset"]
	var probe_px := Vector2(123.0, 77.0)
	var got := Vector2(probe_px.x * s2.x + o2.x, probe_px.y * s2.y + o2.y)
	var want: Vector2 = old2 * (new2.affine_inverse() * probe_px)
	t.approx(got.x, want.x, 0.001, "component-wise reprojection matches exact canvas transform mapping (x)")
	t.approx(got.y, want.y, 0.001, "component-wise reprojection matches exact canvas transform mapping (y)")
	t.ok(not GI.temporal_should_reset(old2, new2, view), "moderate zoom/reposition keeps temporal history")

	# --- history reset thresholds ---
	var jump_ct := _ct(Vector2(3.2, 2.496), Vector2(400.0, 50.0), view)
	t.ok(GI.temporal_should_reset(old_ct, jump_ct, view), "large camera jump/teleport resets temporal history")
	var zoom_cut := _ct(Vector2(6.4, 4.992), Vector2(100.0, 50.0), view)
	t.ok(GI.temporal_should_reset(old_ct, zoom_cut, view), "large zoom cut resets temporal history")
	var tilt_cut := _ct(Vector2(3.2, 3.2), Vector2(100.0, 50.0), view)
	t.ok(GI.temporal_should_reset(old_ct, tilt_cut, view), "2.5D tilt zoom snap (single-axis zoom change) resets history")
	var rot_ct := Transform2D(0.4, Vector2(30.0, 20.0))
	t.ok(not bool(GI.compute_reprojection(rot_ct, old_ct, view)["valid"]), "rotated camera transform is rejected")
	t.ok(GI.temporal_should_reset(rot_ct, old_ct, view), "rotation/skew change forces history reset")
	var collapsed := Transform2D(0.0, Vector2.ZERO, 0.0, Vector2(10.0, 10.0))
	t.ok(GI.temporal_should_reset(old_ct, collapsed, view), "degenerate/collapsed transform forces history reset")

	# --- explicit reset API works on a detached instance too ---
	var gi := GI.new()
	var c0: int = gi.get_history_reset_count()
	gi.reset_history()
	t.ok(gi.get_history_reset_count() == c0 + 1 and not gi.is_history_valid(), "reset_history invalidates and counts history resets")
	gi.free()


static func _ct(zoom: Vector2, center: Vector2, view: Vector2) -> Transform2D:
	# World -> view canvas transform for an unrotated Camera2D at `center` with `zoom`.
	return Transform2D(0.0, zoom, 0.0, view * 0.5 - zoom * center)


func _test_api_without_tree(t: TestCtx) -> void:
	var gi := GI.new()
	t.ok(gi.enabled, "new GI is enabled by default")
	t.eq(gi.quality, 2, "new GI defaults to quality 2")
	t.ok(not gi.is_active(), "detached GI is not active")
	t.eq(gi.get_pass_count(), 0, "detached GI has no passes")
	t.eq(gi.get_irradiance_size(), Vector2i.ZERO, "detached GI has no irradiance buffer")

	# submission bookkeeping
	gi.clear_frame()
	t.eq(gi.get_occluder_count(), 0, "clear_frame empties occluders")
	var xf := Transform2D(0.4, Vector2(30.0, 40.0))
	gi.add_occluder_rect(xf, Rect2(-10.0, -10.0, 20.0, 20.0))
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, 0.0, 10.0))
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, -4.0, 10.0))
	t.eq(gi.get_occluder_count(), 1, "rect occluder appended; empty/negative rects ignored")
	var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	img.fill(Color.WHITE)
	var tex := ImageTexture.create_from_image(img)
	gi.add_occluder_tex(xf, Rect2(-8.0, -8.0, 16.0, 16.0), tex)
	gi.add_occluder_tex(xf, Rect2(-8.0, -8.0, 16.0, 16.0), null)
	t.eq(gi.get_occluder_count(), 2, "tex occluder appended; null texture ignored")
	gi.add_emitter(Vector2(5.0, 6.0), 50.0, Color(1.0, 0.5, 0.2))
	gi.add_emitter(Vector2(5.0, 6.0), 0.0, Color(1.0, 0.5, 0.2))
	gi.add_emitter(Vector2(5.0, 6.0), -12.0, Color(1.0, 0.5, 0.2))
	t.eq(gi.get_emitter_count(), 1, "only positive-radius emitters are stored")
	gi.clear_frame()
	t.eq(gi.get_occluder_count(), 0, "clear_frame empties occluder rects/textures")
	t.eq(gi.get_emitter_count(), 0, "clear_frame empties emitters")

	# property clamping and off state without a tree
	gi.quality = 99
	t.eq(gi.quality, 4, "quality clamps to QUALITY_MAX (4 = software path-traced)")
	gi.quality = -5
	t.eq(gi.quality, 0, "quality clamps to 0")
	gi.enabled = false
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, 10.0, 10.0))
	gi.add_emitter(Vector2.ZERO, 20.0, Color.WHITE)
	t.eq(gi.get_occluder_count() + gi.get_emitter_count(), 0, "disabled GI ignores submissions")
	gi.enabled = true
	gi.quality = 2
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, 10.0, 10.0))
	t.eq(gi.get_occluder_count(), 1, "re-enabled GI accepts submissions again")
	gi.sync_settings()
	t.eq(gi.quality, 2, "follow_settings=false does not overwrite quality")
	gi.free()


func _test_in_tree(t: TestCtx) -> void:
	# The runner calls run() from its own _ready(); let the tree finish setting up first.
	await t.step(1)
	var host := Node.new()
	host.name = "GITestHost"
	t.tree.root.add_child(host)
	var wv := SubViewport.new()
	wv.name = "WorldViewport"
	wv.size = Vector2i(320, 180)
	wv.use_hdr_2d = true
	wv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	host.add_child(wv)
	var world := Node2D.new()
	wv.add_child(world)
	var cam := Camera2D.new()
	cam.position = Vector2(100.0, 50.0)
	cam.process_callback = Camera2D.CAMERA2D_PROCESS_PHYSICS
	world.add_child(cam)
	cam.make_current()

	var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	img.fill(Color.WHITE)
	var tex := ImageTexture.create_from_image(img)

	var gi := GI.new()
	gi.name = "GI"
	gi.follow_settings = false
	wv.add_child(gi)
	t.ok(not gi.is_active(), "GI is not active before setup()")
	gi.setup(wv, cam)
	t.ok(gi.is_active(), "GI is active after setup()")
	t.ok(gi.is_built(), "GI built its pass chain on setup()")
	t.eq(gi.get_built_quality(), 2, "built at requested quality 2")
	t.eq(gi.get_level_count(), 6, "quality 2 uses 6 cascade levels")
	t.eq(gi.get_irradiance_size(), Vector2i(80, 45), "quality 2 probe grid = ceil(size / 4)")
	t.eq(gi.get_pass_count(), 19, "quality 2 pass chain: 2 maps + init + 7 JFA + 6 cascades + raw irradiance + 2 temporal targets")
	t.eq(gi.get_pass_viewports().size(), gi.get_pass_count(), "pass viewport list matches the pass count")
	t.ok(gi._irr_raw_vp != null and gi._irr_vps.size() == 2, "raw irradiance + two temporal ping-pong targets exist")
	t.ok(not gi.is_history_valid(), "fresh GI build starts with temporal history invalid")
	var overlay: ColorRect = gi.get_overlay()
	t.ok(overlay != null, "overlay ColorRect exists")
	t.ok(overlay != null and overlay.visible, "overlay is visible while active")
	t.ok(overlay != null and overlay.get_parent() is CanvasLayer, "overlay lives in a root canvas layer")
	_check_modes(t, gi, SubViewport.UPDATE_ALWAYS, "active GI leaves every pass on UPDATE_ALWAYS")

	# submissions while active
	gi.clear_frame()
	var xf := Transform2D(0.2, Vector2(10.0, 20.0))
	gi.add_occluder_rect(xf, Rect2(-5.0, -5.0, 10.0, 10.0))
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, 12.0, 12.0))
	gi.add_occluder_tex(xf, Rect2(-8.0, -8.0, 16.0, 16.0), tex)
	gi.add_occluder_tex(xf, Rect2(-8.0, -8.0, 16.0, 16.0), null)
	gi.add_emitter(Vector2(40.0, 30.0), 60.0, Color(0.2, 1.5, 0.4))
	gi.add_emitter(Vector2(40.0, 30.0), -1.0, Color.WHITE)
	t.eq(gi.get_occluder_count(), 3, "active GI stores rect and texture occluders, ignores null/empty")
	t.eq(gi.get_emitter_count(), 1, "active GI stores valid emitters only")
	gi.clear_frame()
	t.eq(gi.get_occluder_count(), 0, "clear_frame clears occluders while active")
	t.eq(gi.get_emitter_count(), 0, "clear_frame clears emitters while active")

	# step a few frames so _process / frame_pre_draw run
	await t.step(4)
	t.ok(gi.is_active(), "GI stays active across frames")

	# Temporal state: the dummy/headless renderer never emits frame_pre_draw, so drive the GI tick
	# entry point directly to exercise the same per-tick GDScript state logic deterministically.
	_tick(gi)
	t.ok(gi.is_history_valid(), "history becomes valid after GI ticks")
	t.ok(gi._irr_cur >= 0 and gi._irr_cur < 2, "temporal output index is a valid ping-pong slot")
	t.eq(float(gi._irr_mats[gi._irr_cur].get_shader_parameter("history_valid")), 0.0,
		"first GI tick outputs unblended current irradiance")
	_tick(gi)
	t.eq(float(gi._irr_mats[gi._irr_cur].get_shader_parameter("history_valid")), 1.0,
		"next GI tick reprojects temporal history")
	var hist_rid_first: RID = gi._irr_vps[gi._irr_cur].get_texture().get_rid()
	_tick(gi)
	t.ne(gi._irr_vps[gi._irr_cur].get_texture().get_rid(), hist_rid_first, "temporal targets ping-pong each tick")
	var resets_steady: int = gi.get_history_reset_count()
	_tick(gi)
	_tick(gi)
	t.eq(gi.get_history_reset_count(), resets_steady, "steady camera ticks do not reset temporal history")
	var ov_mat := overlay.material as ShaderMaterial
	t.ok(ov_mat != null and _param_rid(ov_mat, "irr_tex") == gi._irr_vps[gi._irr_cur].get_texture().get_rid(),
		"overlay reads the latest resolved temporal irradiance texture")
	var resets_before_jump: int = gi.get_history_reset_count()
	cam.position += Vector2(5000.0, 0.0)
	await t.step(2)
	_tick(gi)
	t.ok(gi.get_history_reset_count() > resets_before_jump, "large camera jump/teleport resets temporal history")
	t.eq(float(gi._irr_mats[gi._irr_cur].get_shader_parameter("history_valid")), 0.0,
		"tick after camera jump outputs current irradiance unblended")
	var resets_before_manual: int = gi.get_history_reset_count()
	gi.reset_history()
	t.ok(not gi.is_history_valid() and gi.get_history_reset_count() == resets_before_manual + 1,
		"reset_history() invalidates history immediately")
	_tick(gi)
	t.ok(gi.is_history_valid(), "history re-accumulates after explicit reset")
	t.eq(float(gi._irr_mats[gi._irr_cur].get_shader_parameter("history_valid")), 0.0,
		"tick after explicit reset outputs current irradiance unblended")
	cam.position = Vector2(100.0, 50.0)
	await t.step(2)
	_tick(gi)

	# --- disabled = fully off, zero work ---
	var resets_before_disable: int = gi.get_history_reset_count()
	gi.enabled = false
	t.ok(not gi.is_active(), "enabled=false deactivates GI")
	t.ok(not gi.is_history_valid(), "disabling GI drops temporal history")
	t.ok(gi.get_history_reset_count() > resets_before_disable, "disabling GI counts a history reset")
	t.ok(overlay != null and not overlay.visible, "overlay hidden when disabled")
	_check_modes(t, gi, SubViewport.UPDATE_DISABLED, "disabled GI disables every pass viewport")
	gi.clear_frame()
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, 10.0, 10.0))
	gi.add_occluder_tex(xf, Rect2(0.0, 0.0, 10.0, 10.0), tex)
	gi.add_emitter(Vector2.ZERO, 30.0, Color.WHITE)
	t.eq(gi.get_occluder_count() + gi.get_emitter_count(), 0, "disabled GI ignores all submissions")
	await t.step(2)
	_check_modes(t, gi, SubViewport.UPDATE_DISABLED, "no pass re-enabled itself while disabled")

	gi.enabled = true
	t.ok(gi.is_active(), "re-enabling restores activity")
	t.ok(not gi.is_history_valid(), "re-enabling starts with temporal history invalid")
	t.ok(overlay != null and overlay.visible, "overlay visible again after re-enable")
	_check_modes(t, gi, SubViewport.UPDATE_ALWAYS, "passes re-enabled with GI")
	await t.step(1)
	_tick(gi)
	t.ok(gi.is_history_valid(), "re-enabled GI re-accumulates temporal history")

	# --- quality switching ---
	var resets_before_q1: int = gi.get_history_reset_count()
	gi.quality = 1
	t.ok(gi.is_active(), "switching to quality 1 stays active")
	t.eq(gi.get_built_quality(), 1, "rebuilt for quality 1")
	t.ok(not gi.is_history_valid() and gi.get_history_reset_count() > resets_before_q1,
		"quality switch rebuild resets temporal history")
	t.eq(gi.get_level_count(), 4, "quality 1 uses 4 cascade levels")
	t.eq(gi.get_irradiance_size(), Vector2i(40, 23), "quality 1 probe grid = ceil(size / 8)")
	t.eq(gi.get_pass_count(), 16, "quality 1 pass chain: 2 maps + init + 6 JFA + 4 cascades + raw irradiance + 2 temporal targets")
	t.ok(gi.get_overlay() != null and gi.get_overlay().visible, "overlay rebuilt and visible for quality 1")
	_check_modes(t, gi, SubViewport.UPDATE_ALWAYS, "quality 1 passes are updating")
	await t.step(1)

	# --- PATH quality: 7 levels, 2.5px probes, temporal + endpoint AA config ---
	var resets_before_path: int = gi.get_history_reset_count()
	gi.quality = GI.QUALITY_PATH
	t.ok(gi.is_active(), "switching to QUALITY_PATH stays active")
	t.eq(gi.get_built_quality(), GI.QUALITY_PATH, "rebuilt for QUALITY_PATH")
	t.ok(not gi.is_history_valid() and gi.get_history_reset_count() > resets_before_path,
		"mode switch to PATH resets temporal history")
	t.eq(gi.get_level_count(), 7, "QUALITY_PATH uses 7 cascade levels")
	t.eq(gi.get_irradiance_size(), Vector2i(128, 72), "QUALITY_PATH probe grid = ceil(size / 2.5)")
	t.eq(gi.get_pass_count(), 20, "QUALITY_PATH pass chain: 2 maps + init + 7 JFA + 7 cascades + raw irradiance + 2 temporal targets")
	t.eq(gi.get_pass_viewports().size(), gi.get_pass_count(), "PATH pass viewports all tracked")
	var tmat := gi._irr_mats[0] as ShaderMaterial
	t.approx(float(tmat.get_shader_parameter("history_weight")), float(GI.TEMPORAL_CFG[GI.QUALITY_PATH]["hist"]), 0.0001,
		"PATH temporal pass receives configured history weight")
	t.approx(float(tmat.get_shader_parameter("spatial_mix")), float(GI.TEMPORAL_CFG[GI.QUALITY_PATH]["spatial"]), 0.0001,
		"PATH temporal pass receives configured spatial mix")
	var finest_mat := gi._level_mats[0] as ShaderMaterial
	t.approx(float(finest_mat.get_shader_parameter("endpoint_aa")), 1.0, 0.0001, "PATH finest trace level enables endpoint AA")
	t.approx(float(finest_mat.get_shader_parameter("radiance_max")), GI.RADIANCE_SOFT_MAX, 0.0001,
		"PATH trace level receives firefly radiance cap")
	_check_modes(t, gi, SubViewport.UPDATE_ALWAYS, "QUALITY_PATH passes are updating")
	await t.step(1)
	_tick(gi)
	t.ok(gi.is_history_valid(), "QUALITY_PATH history valid after ticks")
	t.ok(gi._irr_cur >= 0 and gi._irr_cur < 2, "QUALITY_PATH temporal ping-pong slot is valid")

	gi.quality = 0
	t.ok(not gi.is_active(), "quality 0 turns GI off even when enabled")
	t.ok(gi.get_overlay() != null and not gi.get_overlay().visible, "quality 0 hides the overlay")
	_check_modes(t, gi, SubViewport.UPDATE_DISABLED, "quality 0 disables every pass")
	gi.clear_frame()
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, 10.0, 10.0))
	t.eq(gi.get_occluder_count(), 0, "quality 0 ignores submissions")

	gi.quality = 2
	t.ok(gi.is_active(), "back to quality 2 is active")
	t.eq(gi.get_built_quality(), 2, "back to quality 2 rebuilds at quality 2")
	t.eq(gi.get_level_count(), 6, "quality 2 levels restored")
	t.eq(gi.get_irradiance_size(), Vector2i(80, 45), "quality 2 probe grid restored")
	gi.clear_frame()
	gi.add_occluder_rect(xf, Rect2(0.0, 0.0, 10.0, 10.0))
	t.eq(gi.get_occluder_count(), 1, "quality 2 accepts submissions after rebuild")
	await t.step(2)

	# --- setup is idempotent ---
	var passes_before: int = gi.get_pass_count()
	gi.setup(wv, cam)
	await t.step(1)
	t.ok(gi.is_active(), "second setup() keeps GI active")
	t.eq(gi.get_pass_count(), passes_before, "second setup() with same viewport/camera does not rebuild")

	# --- viewport resize rebuilds the chain ---
	var resets_before_resize: int = gi.get_history_reset_count()
	wv.size = Vector2i(400, 220)
	await t.step(3)
	t.eq(gi._built_size, Vector2i(400, 220), "GI rebuilt for the new viewport size")
	t.ok(gi.get_history_reset_count() > resets_before_resize, "viewport resize rebuild resets temporal history")
	t.ok(gi.is_active(), "GI still active after resize")
	t.eq(gi.get_irradiance_size(), Vector2i(100, 55), "probe grid matches resized viewport")
	t.eq(gi.get_level_count(), 6, "cascade count preserved after resize")
	t.eq(gi.get_pass_viewports().size(), gi.get_pass_count(), "resized pass viewport list matches pass count")
	_check_modes(t, gi, SubViewport.UPDATE_ALWAYS, "passes update after resize")
	_tick(gi)
	t.ok(gi._irr_cur >= 0 and gi._irr_cur < gi._irr_vps.size(), "resized temporal ping-pong slot is valid")
	t.ok(gi.is_history_valid(), "resized GI starts accumulating on its first tick")
	var ov_after := gi.get_overlay().material as ShaderMaterial
	t.ok(ov_after != null and _param_rid(ov_after, "irr_tex") == gi._irr_vps[gi._irr_cur].get_texture().get_rid(),
		"resized overlay reads the latest resolved temporal texture")
	await t.step(2)

	# --- teardown: removing GI removes its helper nodes from the host ---
	wv.remove_child(gi)
	await t.step(3)
	t.eq(host.get_child_count(), 1, "removing GI frees its pass root and overlay, leaving only the world viewport")
	t.ok(not gi.is_active(), "removed GI is inactive")
	t.ok(not gi.is_history_valid(), "teardown drops temporal history")
	t.ok(gi.get_pass_viewports().is_empty(), "teardown releases every pass viewport reference")
	wv.add_child(gi)
	gi.setup(wv, cam)
	t.ok(gi.is_active(), "GI works again after being re-added and set up")
	t.ok(not gi.is_history_valid(), "re-adding GI starts with fresh temporal history")
	await t.step(2)
	t.eq(gi.get_irradiance_size(), Vector2i(100, 55), "re-added GI uses the current viewport size")

	# --- teardown with the host: no errors when everything is freed together ---
	gi.enabled = false
	host.queue_free()
	await t.step(3)
	t.ok(not is_instance_valid(gi), "GI is freed together with its host")


static func _param_rid(mat: ShaderMaterial, pname: String) -> RID:
	if mat == null:
		return RID()
	var v: Variant = mat.get_shader_parameter(pname)
	if v is Texture2D:
		return (v as Texture2D).get_rid()
	return RID()


## Drives one GI tick's GDScript state path in the headless runner (dummy renderer never emits
## RenderingServer.frame_pre_draw, so the real render loop does this in windowed play).
func _tick(gi: GI) -> void:
	if gi != null and is_instance_valid(gi):
		gi._on_frame_pre_draw()


func _check_modes(t: TestCtx, gi: GI, want: int, msg: String) -> void:
	var vps: Array[SubViewport] = gi.get_pass_viewports()
	var all_ok: bool = vps.size() > 4 and vps.size() == gi.get_pass_count()
	for vp: SubViewport in vps:
		if vp == null or not is_instance_valid(vp):
			all_ok = false
			continue
		if vp.render_target_update_mode != want:
			all_ok = false
	t.ok(all_ok, msg)
