class_name GI
extends Node
## 2D global illumination with radiance cascades for QUIETLOOM.
##
## Adds bounced light (colour bleed, soft fill from bright emitters) on top of the world's
## direct lighting. The world SubViewport stays the direct-lit source of truth; this module
## never writes into it. Instead it renders, every frame and in this order:
##   1. a quarter-resolution occluder map (white = blocks light) and emitter map built from
##      the per-frame submissions,
##   2. a jump-flooding distance field of the occluder map,
##   3. K radiance-cascade levels coarse -> fine: each probe traces its interval with sphere
##      tracing against the distance field, samples the lit world texture / emitter map at
##      the first hit or interval end (soft-clamped HDR firefly limit, optional 4-tap endpoint
##      AA for RT/PATH), and, if unblocked, adds the two child angular bins of the
##      already-rendered coarser level,
##   4. a raw scalar irradiance collapse (angular average of the finest cascade) and a temporal
##      resolve pass that blends it with reprojected history (component-wise camera transform,
##      3x3 neighborhood clamp + disocclusion confidence) into ping-pong irradiance targets;
##      history is reset on build/quality/mode/resize/re-enable/teardown, emitter or falloff
##      changes, explicit reset and large camera jumps/teleports,
##   5. a multiply-blend overlay above the world display in the root viewport.
## All helper viewports live under world_viewport's parent so that they render AFTER the
## world viewport and BEFORE the root viewport in the same frame (Godot draws siblings in
## tree order and parents after children). This keeps the GI same-frame: the temporal target,
## irradiance collapse and cascades render before the overlay reads the new resolved texture in
## the same frame. When disabled every helper viewport is UPDATE_DISABLED and the overlay is
## hidden: zero cost.

const SHADER_DIR := "res://src/gfx/shaders/"

const QUALITY_OFF := 0
const QUALITY_LOW := 1
const QUALITY_HIGH := 2
## Software 2D ray-traced / path-traced lighting modes (radiance cascades with finer probes,
## more cascade levels and denser angular sampling).
const QUALITY_RT := 3
const QUALITY_PATH := 4
const QUALITY_MAX := 4

## base: level-0 probe spacing in view pixels; levels: number of cascades;
## r0: length of the level-0 ray interval in view pixels (doubles each level);
## df_scale: distance-field resolution relative to the world viewport;
## endpoint_aa: 1.0 = 4-tap screen-space AA on scene hit/endpoint samples (RT/PATH).
const QUALITY_CFG := {
	QUALITY_LOW: {"base": 8.0, "levels": 4, "r0": 32.0, "df_scale": 0.125, "hit_frac": 1.1, "min_frac": 0.4, "endpoint_aa": 0.0},
	QUALITY_HIGH: {"base": 4.0, "levels": 6, "r0": 16.0, "df_scale": 0.25, "hit_frac": 0.9, "min_frac": 0.35, "endpoint_aa": 0.0},
	QUALITY_RT: {"base": 3.0, "levels": 7, "r0": 12.0, "df_scale": 0.25, "hit_frac": 0.85, "min_frac": 0.3, "endpoint_aa": 1.0},
	QUALITY_PATH: {"base": 2.5, "levels": 7, "r0": 10.0, "df_scale": 0.375, "hit_frac": 0.8, "min_frac": 0.28, "endpoint_aa": 1.0},
}
## Temporal irradiance resolve per quality: hist = history blend weight (0 = none),
## spatial = mix toward a mild 3x3 Gaussian of this tick's irradiance (0 = off).
const TEMPORAL_CFG := {
	QUALITY_LOW: {"hist": 0.0, "spatial": 0.0},
	QUALITY_HIGH: {"hist": 0.65, "spatial": 0.0},
	QUALITY_RT: {"hist": 0.82, "spatial": 0.35},
	QUALITY_PATH: {"hist": 0.88, "spatial": 0.35},
}
## Soft luminance clamp applied to scene/emitter radiance in the cascade trace shader:
## values below the knee pass through untouched, extreme HDR fireflies compress towards max.
const RADIANCE_SOFT_KNEE := 2.0
const RADIANCE_SOFT_MAX := 6.0
## Temporal history reset thresholds: a tick whose camera cut/teleport shifts the view by more than
## this fraction of the larger view dimension, or changes zoom by more than this ratio, drops
## history instead of smearing the old room across the new view.
const TEMPORAL_MAX_SHIFT_FRAC := 0.20
const TEMPORAL_MAX_ZOOM_RATIO := 1.18
const N0 := 8                 # angular bins at level 0 (doubles every level)
const OCCL_SCALE := 0.25      # occluder / emitter map resolution relative to the world viewport
const OCCL_GROW_VIEW_PX := 2.0  # grow occluders by half an occluder-map texel so thin walls survive
## Cap GI's radiance cascade updates to 60 Hz in windowed mode; intermediate high-FPS frames
## reuse the latest resolved irradiance buffer with exact camera reprojection (zero lag).
const GI_MAX_HZ := 60.0

## Master switch. false = fully off, zero per-frame cost (all passes disabled, overlay hidden).
var enabled: bool = true:
	set(v):
		if enabled == v:
			return
		enabled = v
		_on_props_changed()
## 0 = off, 1 = low, 2 = high, 3 = software ray-traced, 4 = software path-traced.
var quality: int = QUALITY_HIGH:
	set(v):
		var q: int = clampi(v, QUALITY_OFF, QUALITY_MAX)
		if quality == q:
			return
		quality = q
		_on_props_changed()

## Bounce strength: overlay brightens by (1 + strength * irradiance).
var strength: float = 0.38
## Upper clamp of the multiply factor (limits glow blowouts around very bright emitters).
var max_boost: float = 1.9
## View-pixel scale attenuating radiance sampled at the open end of unblocked rays (0 = off).
var falloff_scale: float = 500.0
## When true, setup() and the "settings_changed" event sync enabled/quality from the Settings autoload.
var follow_settings: bool = true

var _world_vp: SubViewport = null
var _camera: Camera2D = null
var _host: Node = null
var _pass_root: Node = null
var _overlay: ColorRect = null
var _overlay_mat: ShaderMaterial = null
var _overlay_layer: CanvasLayer = null
var _overlay_layer_owned: bool = false

var _built: bool = false
var _built_quality: int = -1
var _built_size: Vector2i = Vector2i.ZERO
var _active: bool = false
var _pre_connected: bool = false
var _settings_cb: Callable
var _perf_cb: Callable

# Last uniform values pushed to the shaders; unchanged values are not re-sent every frame.
var _last_view_size: Vector2i = Vector2i.ZERO
var _last_em_val: float = -1.0
var _last_falloff: float = -1.0
var _last_strength: float = -1.0
var _last_max_boost: float = -1.0

# --- per-frame submissions -------------------------------------------------------------
var _rect_xf: Array[Transform2D] = []
var _rect_rect: Array[Rect2] = []
var _tex_xf: Array[Transform2D] = []
var _tex_rect: Array[Rect2] = []
var _tex_tex: Array[Texture2D] = []
var _em_pos: PackedVector2Array = PackedVector2Array()
var _em_radius: PackedFloat32Array = PackedFloat32Array()
var _em_color: PackedColorArray = PackedColorArray()

# --- built GPU-side objects ------------------------------------------------------------
var _white_tex: Texture2D = null
var _grad_tex: Texture2D = null
var _occ_vp: SubViewport = null
var _occ_proxy: OccluderProxy = null
var _em_vp: SubViewport = null
var _em_proxy: EmitterProxy = null
var _jfa_vps: Array[SubViewport] = []
var _level_vps: Array[SubViewport] = []
var _level_mats: Array[ShaderMaterial] = []
var _irr_raw_vp: SubViewport = null
var _irr_raw_mat: ShaderMaterial = null
var _irr_vps: Array[SubViewport] = []
var _irr_mats: Array[ShaderMaterial] = []
var _irr_vp: SubViewport = null        # alias to the latest resolved output viewport
var _irr_cur: int = -1                  # index of the latest resolved output in _irr_vps
var _temporal_hist_weight: float = 0.0
var _temporal_spatial: float = 0.0
var _history_valid: bool = false
var _history_reset_count: int = 0
var _prev_tick_ct: Transform2D = Transform2D.IDENTITY
var _has_prev_tick_ct: bool = false
var _occ_size: Vector2i = Vector2i.ZERO
var _df_size: Vector2i = Vector2i.ZERO
var _grid0: Vector2i = Vector2i.ZERO
var _base: float = 4.0
var _levels: int = 6
var _em_update_on: bool = false
var _cur_zoom: Vector2 = Vector2.ONE
var _gi_accum: float = 0.0
var _gi_dirty: bool = true
var _step_frame: bool = true
var _last_uv_scale: Vector2 = Vector2.ONE
var _last_uv_offset: Vector2 = Vector2.ZERO


# =========================================================================================
# Public API
# =========================================================================================

## Binds the module to the world viewport and its camera. GI must already be a child of
## world_viewport (or about to be added to the tree).
func setup(world_viewport: SubViewport, camera: Camera2D) -> void:
	if world_viewport != _world_vp or camera != _camera:
		_teardown()
		_world_vp = world_viewport
		_camera = camera
	if is_inside_tree():
		_sync_settings()
		_on_props_changed()


## World transform + local rect that blocks light. Valid for this frame only.
func add_occluder_rect(xf: Transform2D, rect: Rect2) -> void:
	if not _wants_active() or rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	_rect_xf.append(xf)
	_rect_rect.append(rect)


## World transform + local rect of a texture whose red channel > 0.5 blocks light.
## Valid for this frame only.
func add_occluder_tex(xf: Transform2D, rect: Rect2, tex: Texture2D) -> void:
	if not _wants_active() or tex == null or rect.size.x <= 0.0 or rect.size.y <= 0.0:
		return
	_tex_xf.append(xf)
	_tex_rect.append(rect)
	_tex_tex.append(tex)


## Explicit glow source: adds a soft disc of `color` (HDR values allowed) of the given radius
## (world px) to the radiance field rays can reach. Valid for this frame only.
func add_emitter(pos: Vector2, radius: float, color: Color) -> void:
	if not _wants_active() or radius <= 0.0:
		return
	_em_pos.append(pos)
	_em_radius.append(radius)
	_em_color.append(color)


## Clears the per-frame occluder and emitter submissions. Call once per frame before submitting.
func clear_frame() -> void:
	_rect_xf.clear()
	_rect_rect.clear()
	_tex_xf.clear()
	_tex_rect.clear()
	_tex_tex.clear()
	_em_pos.clear()
	_em_radius.clear()
	_em_color.clear()


## Reads the Settings autoload ("gi" toggle, gfx_preset) into enabled/quality.
func sync_settings() -> void:
	_sync_settings()

## Applies the adaptive performance tier (Settings.get_perf_tier()) to a requested quality:
## tier 0 keeps it, tier 1 caps at QUALITY_LOW, tier >= 2 turns GI off (zero per-frame cost).
static func perf_adjusted_quality(q: int, tier: int) -> int:
	if q <= QUALITY_OFF:
		return QUALITY_OFF
	if tier >= 2:
		return QUALITY_OFF
	if tier == 1:
		return mini(q, QUALITY_LOW)
	return q


# --- introspection helpers (tests, tooling, bench) -------------------------------------

func is_active() -> bool:
	return _active

func is_built() -> bool:
	return _built

func get_built_quality() -> int:
	return _built_quality

func get_occluder_count() -> int:
	return _rect_rect.size() + _tex_rect.size()

func get_emitter_count() -> int:
	return _em_pos.size()

func get_level_count() -> int:
	return _levels if _built else 0

func get_pass_count() -> int:
	if not _built:
		return 0
	# 2 maps + JFA chain + cascade levels + raw irradiance collapse + 2 temporal ping-pong targets
	# (only the active temporal target renders per windowed tick; the other holds history)
	return 2 + _jfa_vps.size() + _level_vps.size() + 3

## All helper SubViewports that make up the GI pass chain (occluders, emitters, distance field,
## cascade levels, raw irradiance and both temporal ping-pong irradiance targets).
func get_pass_viewports() -> Array[SubViewport]:
	var out: Array[SubViewport] = []
	if not _built:
		return out
	if _occ_vp != null and is_instance_valid(_occ_vp):
		out.append(_occ_vp)
	if _em_vp != null and is_instance_valid(_em_vp):
		out.append(_em_vp)
	for vp: SubViewport in _jfa_vps:
		if vp != null and is_instance_valid(vp):
			out.append(vp)
	for vp: SubViewport in _level_vps:
		if vp != null and is_instance_valid(vp):
			out.append(vp)
	if _irr_raw_vp != null and is_instance_valid(_irr_raw_vp):
		out.append(_irr_raw_vp)
	for vp: SubViewport in _irr_vps:
		if vp != null and is_instance_valid(vp):
			out.append(vp)
	return out

func get_irradiance_size() -> Vector2i:
	return _grid0 if _built else Vector2i.ZERO

func get_overlay() -> ColorRect:
	return _overlay

## True while a previous resolved irradiance frame is available for temporal reprojection.
func is_history_valid() -> bool:
	return _history_valid

## Monotonic count of temporal history invalidations (builds, mode/quality/resize rebuilds,
## re-enable, explicit reset, emitter/falloff changes, cuts/teleports). Tests use deltas.
func get_history_reset_count() -> int:
	return _history_reset_count

## Drops temporal irradiance history so the next GI tick outputs the current frame unblended
## (e.g. after an external warp/teleport that the camera-jump heuristic might not catch).
func reset_history() -> void:
	_invalidate_history()

## Exact axis-aligned map from current view pixels to previous view pixels:
##   old_px = scale * cur_px + offset
## computed from the two world-view canvas transforms. Handles the angled 2.5D camera's
## non-uniform zoom component-wise. valid=false if either transform has rotation/skew, a
## non-positive/degenerate scale, or is non-invertible.
static func compute_reprojection(old_ct: Transform2D, new_ct: Transform2D, view_size: Vector2) -> Dictionary:
	if absf(new_ct.determinant()) < 0.0000001:
		return {"valid": false, "scale": Vector2.ONE, "offset": Vector2.ZERO}
	var rel: Transform2D = old_ct * new_ct.affine_inverse()
	var eps: float = 0.0001
	var sx: float = rel.x.x
	var sy: float = rel.y.y
	var valid: bool = true
	if absf(rel.x.y) > eps or absf(rel.y.x) > eps:
		valid = false
	if sx <= 0.000001 or sy <= 0.000001:
		valid = false
	if view_size.x <= 0.0 or view_size.y <= 0.0:
		valid = false
	if not valid:
		return {"valid": false, "scale": Vector2.ONE, "offset": Vector2.ZERO}
	return {"valid": true, "scale": Vector2(sx, sy), "offset": rel.origin}

## True when a GI tick should drop temporal history instead of reprojecting it: invalid transform
## (rotation/skew/collapse), a large zoom cut, or a large view shift (teleport / room cut).
static func temporal_should_reset(old_ct: Transform2D, new_ct: Transform2D, view_size: Vector2) -> bool:
	var r: Dictionary = compute_reprojection(old_ct, new_ct, view_size)
	if not bool(r["valid"]):
		return true
	var s: Vector2 = r["scale"]
	if s.x > TEMPORAL_MAX_ZOOM_RATIO or s.y > TEMPORAL_MAX_ZOOM_RATIO \
			or s.x < 1.0 / TEMPORAL_MAX_ZOOM_RATIO or s.y < 1.0 / TEMPORAL_MAX_ZOOM_RATIO:
		return true
	var off: Vector2 = r["offset"]
	# Shift of the view centre in view pixels (offset is the shift of the top-left corner).
	var center_shift := Vector2(
		off.x + (s.x - 1.0) * view_size.x * 0.5,
		off.y + (s.y - 1.0) * view_size.y * 0.5)
	var limit: float = maxf(view_size.x, view_size.y) * TEMPORAL_MAX_SHIFT_FRAC
	return absf(center_shift.x) > limit or absf(center_shift.y) > limit


# =========================================================================================
# Node lifecycle
# =========================================================================================

func _ready() -> void:
	_settings_cb = Callable(self, "_sync_settings")
	_perf_cb = Callable(self, "_on_perf_tier_changed")
	if has_node("/root/Ev"):
		Ev.on("settings_changed", _settings_cb)
		Ev.on("perf_tier_changed", _perf_cb)
	_sync_settings()
	_on_props_changed()


func _exit_tree() -> void:
	if _settings_cb.is_valid() and has_node("/root/Ev"):
		Ev.off("settings_changed", _settings_cb)
	if _perf_cb.is_valid() and has_node("/root/Ev"):
		Ev.off("perf_tier_changed", _perf_cb)
	_teardown()
	_set_active(false)


func _on_perf_tier_changed(_data: Dictionary = {}) -> void:
	if follow_settings and is_inside_tree():
		_sync_settings()


## True when GI will re-render its cascade passes on this frame (used by GIBridge to skip
## redundant per-frame GDScript submission scans between 60 Hz GI ticks at high FPS).
func wants_feed() -> bool:
	return _active and _step_frame


func _process(delta: float) -> void:
	if _world_vp == null or not is_instance_valid(_world_vp):
		return
	if _camera == null or not is_instance_valid(_camera):
		return
	if not is_inside_tree() or not _world_vp.is_inside_tree():
		return
	if not _built:
		if enabled and quality > QUALITY_OFF:
			_on_props_changed()
		return
	if _built_size != _world_vp.size or _host != _world_vp.get_parent():
		_on_props_changed()
		if not _built:
			return
	if _active:
		if DisplayServer.get_name() == "headless":
			_step_frame = true
			_occ_proxy.queue_redraw()
			_em_proxy.queue_redraw()
			return
		var interval: float = 1.0 / GI_MAX_HZ
		_gi_accum += delta
		if _gi_dirty or _gi_accum >= interval:
			_gi_dirty = false
			if _gi_accum >= interval:
				_gi_accum = fmod(_gi_accum, interval)
			_step_frame = true
			_occ_proxy.queue_redraw()
			_em_proxy.queue_redraw()
		else:
			_step_frame = false


# =========================================================================================
# State handling
# =========================================================================================

func _wants_active() -> bool:
	return enabled and quality > QUALITY_OFF


## Connected to Ev "settings_changed" (which passes one Dictionary argument) and called with no
## arguments from setup()/sync_settings(); the optional parameter makes both call shapes valid.
func _sync_settings(_data: Dictionary = {}) -> void:
	if not follow_settings or not is_inside_tree():
		return
	var settings: Node = get_node_or_null("/root/Settings")
	if settings == null:
		return
	var mapped: int = QUALITY_OFF
	if bool(settings.get_value("gi")):
		if bool(settings.get_value("path_tracing")):
			mapped = QUALITY_PATH
		elif bool(settings.get_value("ray_tracing")):
			mapped = QUALITY_RT
		else:
			var preset: String = str(settings.get_value("gfx_preset"))
			match preset:
				"Ultra":
					mapped = QUALITY_HIGH
				"Low", "Medium", "High", "Custom":
					mapped = QUALITY_LOW
				_:
					mapped = QUALITY_LOW
	var tier: int = int(settings.get_perf_tier()) if settings.has_method("get_perf_tier") else 0
	var want_q: int = perf_adjusted_quality(mapped, tier)
	enabled = want_q != QUALITY_OFF
	quality = want_q


func _on_props_changed() -> void:
	if not is_inside_tree() or _world_vp == null or not is_instance_valid(_world_vp) \
			or not _world_vp.is_inside_tree() or _camera == null or not is_instance_valid(_camera):
		_set_active(false)
		return
	var host: Node = _world_vp.get_parent()
	if host == null:
		_set_active(false)
		return
	var size: Vector2i = _world_vp.size
	if size.x < 8 or size.y < 8:
		_set_active(false)
		return
	if _wants_active():
		if not _built or _built_quality != quality or _built_size != size or _host != host:
			_teardown()
			_build(host, quality, size)
		_set_active(true)
	else:
		_set_active(false)
		if _built and (_built_size != size or _host != host):
			_teardown()


func _set_active(on: bool) -> void:
	var next_active: bool = on and _built
	var changed: bool = next_active != _active
	_active = next_active
	if changed:
		_gi_dirty = true
		_gi_accum = 0.0
		_step_frame = _active
		_irr_cur = -1
		_has_prev_tick_ct = false
		_invalidate_history()
	if _built:
		var mode: int = SubViewport.UPDATE_ALWAYS if _active else SubViewport.UPDATE_DISABLED
		_set_all_vp_modes(mode)
		_em_update_on = _active
		if _overlay != null and is_instance_valid(_overlay):
			_overlay.visible = _active
	if _active:
		if not _pre_connected:
			RenderingServer.frame_pre_draw.connect(_on_frame_pre_draw)
			_pre_connected = true
	elif _pre_connected:
		RenderingServer.frame_pre_draw.disconnect(_on_frame_pre_draw)
		_pre_connected = false


func _invalidate_history() -> void:
	_history_valid = false
	_history_reset_count += 1


func _set_all_vp_modes(mode: int) -> void:
	if _occ_vp != null and is_instance_valid(_occ_vp):
		_occ_vp.render_target_update_mode = mode
	if _em_vp != null and is_instance_valid(_em_vp):
		_em_vp.render_target_update_mode = mode
	for vp: SubViewport in _jfa_vps:
		if is_instance_valid(vp):
			vp.render_target_update_mode = mode
	for vp: SubViewport in _level_vps:
		if is_instance_valid(vp):
			vp.render_target_update_mode = mode
	if _irr_raw_vp != null and is_instance_valid(_irr_raw_vp):
		_irr_raw_vp.render_target_update_mode = mode
	for vp: SubViewport in _irr_vps:
		if is_instance_valid(vp):
			vp.render_target_update_mode = mode


func _apply_overlay_reproj(scale: Vector2, offset_uv: Vector2) -> void:
	if _overlay_mat == null:
		return
	if scale != _last_uv_scale:
		_overlay_mat.set_shader_parameter("uv_scale", scale)
		_last_uv_scale = scale
	if offset_uv != _last_uv_offset:
		_overlay_mat.set_shader_parameter("uv_offset", offset_uv)
		_last_uv_offset = offset_uv


## Intermediate high-FPS frame: skip all GI SubViewport passes and reproject the overlay UVs
## with the exact last-tick -> current-frame camera transform (component-wise zoom + offset).
## If the camera jumped/cut between ticks, hide the stale map this frame and force a fresh tick.
func _apply_intermediate_reprojection(world_ct: Transform2D, view_size: Vector2) -> void:
	if not _has_prev_tick_ct or _overlay_mat == null:
		_gi_dirty = true
		if _overlay != null and is_instance_valid(_overlay):
			_overlay.visible = false
		return
	var r: Dictionary = compute_reprojection(_prev_tick_ct, world_ct, view_size)
	var stale: bool = not bool(r["valid"]) \
		or temporal_should_reset(_prev_tick_ct, world_ct, view_size)
	if stale:
		_gi_dirty = true
		_invalidate_history()
		if _overlay != null and is_instance_valid(_overlay):
			_overlay.visible = false
		return
	if _overlay != null and is_instance_valid(_overlay) and not _overlay.visible:
		_overlay.visible = true
	var scale: Vector2 = r["scale"]
	var off: Vector2 = r["offset"]
	_apply_overlay_reproj(scale, Vector2(off.x / view_size.x, off.y / view_size.y))


## Begins a GI tick: configures the temporal irradiance ping-pong target (current raw map +
## reprojected previous resolved map, or history_valid=0 after resets), points the overlay at the
## new target, and keeps only that target viewport rendering in windowed mode.
func _begin_gi_tick(world_ct: Transform2D, view_size: Vector2, headless: bool) -> void:
	var scale := Vector2.ONE
	var offset := Vector2.ZERO
	if _has_prev_tick_ct:
		if _history_valid and temporal_should_reset(_prev_tick_ct, world_ct, view_size):
			_invalidate_history()
		var r: Dictionary = compute_reprojection(_prev_tick_ct, world_ct, view_size)
		if bool(r["valid"]):
			scale = r["scale"]
			offset = r["offset"]
		else:
			_invalidate_history()
	else:
		_invalidate_history()
	_prev_tick_ct = world_ct
	_has_prev_tick_ct = true

	var target: int = 0 if _irr_cur < 0 else (1 - _irr_cur)
	var hist_idx: int = _irr_cur
	var use_hist: bool = _history_valid and hist_idx >= 0
	var tmat: ShaderMaterial = _irr_mats[target]
	tmat.set_shader_parameter("cur_tex", _irr_raw_vp.get_texture())
	if use_hist:
		tmat.set_shader_parameter("hist_tex", _irr_vps[hist_idx].get_texture())
		tmat.set_shader_parameter("history_valid", 1.0)
	else:
		tmat.set_shader_parameter("hist_tex", _irr_raw_vp.get_texture())
		tmat.set_shader_parameter("history_valid", 0.0)
	tmat.set_shader_parameter("reproj_scale", scale)
	tmat.set_shader_parameter("reproj_offset", offset)
	if not headless:
		for i: int in _irr_vps.size():
			_irr_vps[i].render_target_update_mode = SubViewport.UPDATE_ONCE if i == target else SubViewport.UPDATE_DISABLED
	if _overlay_mat != null:
		_overlay_mat.set_shader_parameter("irr_tex", _irr_vps[target].get_texture())
	_irr_cur = target
	_irr_vp = _irr_vps[target]
	_history_valid = true


## Called by RenderingServer right before the frame is rendered: after all _process calls
## (so the camera has its final transform and all submissions are in) and before any
## viewport is drawn. Camera-derived transforms and uniforms are written here.
func _on_frame_pre_draw() -> void:
	if not _built or not _active:
		return
	if _camera == null or not is_instance_valid(_camera) or _world_vp == null or not is_instance_valid(_world_vp):
		return
	var size: Vector2i = _world_vp.size
	if size != _built_size or size.x <= 0 or size.y <= 0:
		return
	var w: float = float(size.x)
	var h: float = float(size.y)
	var view_size := Vector2(w, h)
	# The world viewport's own canvas transform is the exact world -> view transform the
	# world is being rendered with this frame (it already includes camera smoothing,
	# limits, offset, physics interpolation and zoom + 2.5D vertical foreshortening).
	var world_ct: Transform2D = _world_vp.canvas_transform
	var headless: bool = DisplayServer.get_name() == "headless"
	if not headless:
		if not _step_frame:
			_apply_intermediate_reprojection(world_ct, view_size)
			return
		# Active 60 Hz GI tick: schedule a single render pass on each helper viewport.
		_apply_overlay_reproj(Vector2.ONE, Vector2.ZERO)
		_set_all_vp_modes(SubViewport.UPDATE_ONCE)
		var has_em_now: bool = _em_pos.size() > 0
		if not has_em_now and _em_vp != null and is_instance_valid(_em_vp):
			_em_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
		if _overlay != null and is_instance_valid(_overlay):
			_overlay.visible = true

	var zoom: Vector2 = world_ct.get_scale()
	_cur_zoom = Vector2(maxf(absf(zoom.x), 0.0001), maxf(absf(zoom.y), 0.0001))
	var qx: float = float(_occ_size.x) / w
	var qy: float = float(_occ_size.y) / h
	var ct: Transform2D = Transform2D(0.0, Vector2(qx, qy), 0.0, Vector2.ZERO) * world_ct
	_occ_vp.canvas_transform = ct
	_em_vp.canvas_transform = ct

	var has_em: bool = _em_pos.size() > 0
	var em_val: float = 1.0 if has_em else 0.0
	var size_changed: bool = size != _last_view_size
	if size_changed or em_val != _last_em_val or falloff_scale != _last_falloff:
		# Emitter presence or falloff changes alter the lighting field discontinuously enough that
		# stale temporal history is not useful: drop it (mode/resize rebuilds already reset).
		if not size_changed and (em_val != _last_em_val or falloff_scale != _last_falloff):
			_invalidate_history()
		for k: int in _levels:
			var mat: ShaderMaterial = _level_mats[k]
			if size_changed:
				mat.set_shader_parameter("view_size", view_size)
			if size_changed or em_val != _last_em_val:
				mat.set_shader_parameter("em_has", em_val)
			if size_changed or falloff_scale != _last_falloff:
				mat.set_shader_parameter("end_falloff", falloff_scale)
		_last_view_size = size
		_last_em_val = em_val
		_last_falloff = falloff_scale
	if _overlay_mat != null and (strength != _last_strength or max_boost != _last_max_boost):
		_overlay_mat.set_shader_parameter("strength", strength)
		_overlay_mat.set_shader_parameter("max_boost", max_boost)
		_last_strength = strength
		_last_max_boost = max_boost

	# Temporal irradiance resolve target + overlay irr_tex swap (same-frame: the target viewport
	# renders before the root overlay reads it).
	_begin_gi_tick(world_ct, view_size, headless)

	if headless:
		var want_em_update: bool = has_em
		if want_em_update != _em_update_on:
			_em_update_on = want_em_update
			_em_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if want_em_update else SubViewport.UPDATE_DISABLED


# =========================================================================================
# Build / teardown
# =========================================================================================

func _teardown() -> void:
	if _pre_connected:
		RenderingServer.frame_pre_draw.disconnect(_on_frame_pre_draw)
		_pre_connected = false
	# Stop all work before detaching: the nodes are freed at the end of the frame, and must
	# not render (or throw errors during a tree teardown) in the meantime.
	_set_all_vp_modes(SubViewport.UPDATE_DISABLED)
	if _overlay != null and is_instance_valid(_overlay):
		_overlay.visible = false
		_overlay.queue_free()
	_overlay = null
	_overlay_mat = null
	if _overlay_layer_owned and _overlay_layer != null and is_instance_valid(_overlay_layer):
		_overlay_layer.queue_free()
	_overlay_layer = null
	_overlay_layer_owned = false
	if _pass_root != null and is_instance_valid(_pass_root):
		_pass_root.queue_free()
	_pass_root = null
	_occ_proxy = null
	_em_proxy = null
	_occ_vp = null
	_em_vp = null
	_irr_vp = null
	_irr_raw_vp = null
	_irr_raw_mat = null
	_irr_vps.clear()
	_irr_mats.clear()
	_irr_cur = -1
	_jfa_vps.clear()
	_level_vps.clear()
	_level_mats.clear()
	_built = false
	_built_quality = -1
	_built_size = Vector2i.ZERO
	_host = null
	_active = false
	_em_update_on = false
	_history_valid = false
	_has_prev_tick_ct = false
	_prev_tick_ct = Transform2D.IDENTITY
	_last_view_size = Vector2i.ZERO
	_last_em_val = -1.0
	_last_falloff = -1.0
	_last_strength = -1.0
	_last_max_boost = -1.0
	_last_uv_scale = Vector2.ONE
	_last_uv_offset = Vector2.ZERO


func _build(host: Node, q: int, size: Vector2i) -> void:
	var cfg: Dictionary = QUALITY_CFG[q]
	_base = float(cfg["base"])
	_levels = int(cfg["levels"])
	var r0: float = float(cfg["r0"])
	var df_scale: float = float(cfg["df_scale"])
	var hit_frac: float = float(cfg["hit_frac"])
	var min_frac: float = float(cfg["min_frac"])
	var w: float = float(size.x)
	var h: float = float(size.y)
	_host = host
	_built_quality = q
	_built_size = size
	_irr_cur = -1
	_has_prev_tick_ct = false
	_prev_tick_ct = Transform2D.IDENTITY
	_invalidate_history()
	_white_tex = _make_white_tex()
	_grad_tex = _make_grad_tex()
	_pass_root = Node.new()
	_pass_root.name = "GI_Passes"
	host.add_child(_pass_root)

	# --- occluder map + emitter map (quarter resolution, same view as the camera) ---
	_occ_size = Vector2i(maxi(1, roundi(w * OCCL_SCALE)), maxi(1, roundi(h * OCCL_SCALE)))

	_occ_vp = _make_vp("GIOccluders", _occ_size)
	_occ_proxy = OccluderProxy.new()
	_occ_proxy.name = "Proxy"
	_occ_proxy.gi = self
	var occ_mat := ShaderMaterial.new()
	occ_mat.shader = load(SHADER_DIR + "occluder_proxy.gdshader") as Shader
	_occ_proxy.material = occ_mat
	_occ_vp.add_child(_occ_proxy)

	_em_vp = _make_vp("GIEmitters", _occ_size)
	_em_proxy = EmitterProxy.new()
	_em_proxy.name = "Proxy"
	_em_proxy.gi = self
	var em_mat := CanvasItemMaterial.new()
	em_mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	em_mat.light_mode = CanvasItemMaterial.LIGHT_MODE_UNSHADED
	_em_proxy.material = em_mat
	_em_vp.add_child(_em_proxy)

	# --- jump-flooding distance field ---
	_df_size = Vector2i(maxi(1, roundi(w * df_scale)), maxi(1, roundi(h * df_scale)))
	var df_texel := Vector2(w / float(_df_size.x), h / float(_df_size.y))
	var max_dim: int = maxi(_df_size.x, _df_size.y)
	var jump: int = 1
	while jump * 2 < max_dim:
		jump = jump << 1
	var steps: Array[int] = []
	var j: int = jump
	while j >= 1:
		steps.append(j)
		j = j >> 1

	var init_vp: SubViewport = _make_vp("GIJfaInit", _df_size)
	var init_mat := ShaderMaterial.new()
	init_mat.shader = load(SHADER_DIR + "jfa_init.gdshader") as Shader
	init_mat.set_shader_parameter("occl_tex", _occ_vp.get_texture())
	init_mat.set_shader_parameter("df_size", Vector2(_df_size))
	init_mat.set_shader_parameter("threshold", 0.35 if _df_size == _occ_size else 0.2)
	_attach_rect(init_vp, init_mat)
	_jfa_vps.append(init_vp)
	var prev_vp: SubViewport = init_vp
	for si: int in steps.size():
		var is_last: bool = si == steps.size() - 1
		var vp: SubViewport = _make_vp("GIJfa%d" % si, _df_size)
		var mat := ShaderMaterial.new()
		mat.shader = load(SHADER_DIR + "jfa_step.gdshader") as Shader
		mat.set_shader_parameter("prev_tex", prev_vp.get_texture())
		mat.set_shader_parameter("df_size", Vector2(_df_size))
		mat.set_shader_parameter("jump", steps[si])
		mat.set_shader_parameter("final_pass", 1.0 if is_last else 0.0)
		mat.set_shader_parameter("df_texel", df_texel)
		_attach_rect(vp, mat)
		_jfa_vps.append(vp)
		prev_vp = vp
	var df_tex: Texture2D = prev_vp.get_texture()

	# --- cascade levels: viewport order coarse -> fine ---
	var scene_tex: Texture2D = _world_vp.get_texture()
	var em_tex: Texture2D = _em_vp.get_texture()
	var k_grids: Array[Vector2i] = []
	for k: int in _levels:
		var s_k: float = _base * pow(2.0, float(k))
		k_grids.append(Vector2i(maxi(1, int(ceil(w / s_k))), maxi(1, int(ceil(h / s_k)))))
	_level_vps.resize(_levels)
	_level_mats.resize(_levels)
	var trace_shader: Shader = load(SHADER_DIR + "trace.gdshader") as Shader
	var hit_eps: float = df_texel.x * hit_frac
	var min_step: float = df_texel.x * min_frac
	for k: int in range(_levels - 1, -1, -1):
		var g: Vector2i = k_grids[k]
		var n_k: int = N0 << k
		var pass_size := Vector2i(g.x * n_k, g.y)
		var vp: SubViewport = _make_vp("GITrace%d" % k, pass_size)
		var mat := ShaderMaterial.new()
		mat.shader = trace_shader
		mat.set_shader_parameter("scene_tex", scene_tex)
		mat.set_shader_parameter("em_tex", em_tex)
		mat.set_shader_parameter("df_tex", df_tex)
		mat.set_shader_parameter("pass_size", Vector2(pass_size))
		mat.set_shader_parameter("texel", _base * pow(2.0, float(k)))
		mat.set_shader_parameter("n_angles", n_k)
		mat.set_shader_parameter("n_child", n_k * 2)
		mat.set_shader_parameter("r_start", 0.0 if k == 0 else r0 * pow(2.0, float(k - 1)))
		mat.set_shader_parameter("r_end", r0 * pow(2.0, float(k)))
		mat.set_shader_parameter("has_child", 1.0 if k < _levels - 1 else 0.0)
		mat.set_shader_parameter("em_has", 0.0)
		mat.set_shader_parameter("view_size", Vector2(w, h))
		mat.set_shader_parameter("hit_eps", hit_eps)
		mat.set_shader_parameter("min_step", min_step)
		mat.set_shader_parameter("end_falloff", falloff_scale)
		mat.set_shader_parameter("endpoint_aa", float(cfg.get("endpoint_aa", 0.0)))
		mat.set_shader_parameter("radiance_knee", RADIANCE_SOFT_KNEE)
		mat.set_shader_parameter("radiance_max", RADIANCE_SOFT_MAX)
		if k < _levels - 1:
			mat.set_shader_parameter("child_tex", _level_vps[k + 1].get_texture())
			var cg: Vector2i = k_grids[k + 1]
			mat.set_shader_parameter("child_size", Vector2(cg.x * (N0 << (k + 1)), cg.y))
		else:
			mat.set_shader_parameter("child_tex", _occ_vp.get_texture())
			mat.set_shader_parameter("child_size", Vector2(1.0, 1.0))
		_attach_rect(vp, mat)
		_level_vps[k] = vp
		_level_mats[k] = mat

	# --- irradiance collapse (raw probe grid) ---
	_grid0 = k_grids[0]
	_irr_raw_vp = _make_vp("GIIrradianceRaw", _grid0)
	_irr_raw_mat = ShaderMaterial.new()
	_irr_raw_mat.shader = load(SHADER_DIR + "irradiance.gdshader") as Shader
	_irr_raw_mat.set_shader_parameter("m0_tex", _level_vps[0].get_texture())
	_irr_raw_mat.set_shader_parameter("m0_size", Vector2(_grid0.x * N0, _grid0.y))
	_irr_raw_mat.set_shader_parameter("irr_size", Vector2(_grid0))
	_attach_rect(_irr_raw_vp, _irr_raw_mat)

	# --- temporal irradiance resolve: ping-pong targets (previous resolved -> next resolved) ---
	var tcfg: Dictionary = TEMPORAL_CFG[q]
	_temporal_hist_weight = float(tcfg["hist"])
	_temporal_spatial = float(tcfg["spatial"])
	var temporal_shader: Shader = load(SHADER_DIR + "temporal_irradiance.gdshader") as Shader
	_irr_vps.clear()
	_irr_mats.clear()
	for i: int in 2:
		var tvp: SubViewport = _make_vp("GIIrradiance%d" % i, _grid0)
		var tmat := ShaderMaterial.new()
		tmat.shader = temporal_shader
		tmat.set_shader_parameter("cur_tex", _irr_raw_vp.get_texture())
		tmat.set_shader_parameter("hist_tex", _irr_raw_vp.get_texture())
		tmat.set_shader_parameter("view_size", Vector2(w, h))
		tmat.set_shader_parameter("irr_size", Vector2(_grid0))
		tmat.set_shader_parameter("probe", Vector2(_base, _base))
		tmat.set_shader_parameter("history_weight", _temporal_hist_weight)
		tmat.set_shader_parameter("spatial_mix", _temporal_spatial)
		tmat.set_shader_parameter("history_valid", 0.0)
		tmat.set_shader_parameter("reproj_scale", Vector2.ONE)
		tmat.set_shader_parameter("reproj_offset", Vector2.ZERO)
		_attach_rect(tvp, tmat)
		_irr_vps.append(tvp)
		_irr_mats.append(tmat)
	_irr_vp = _irr_vps[0]

	# --- multiply overlay in the root viewport, right above the world texture ---
	_build_overlay(host, w, h)

	_built = true


func _build_overlay(host: Node, w: float, h: float) -> void:
	var world_rid: RID = _world_vp.get_texture().get_rid()
	var layer: CanvasLayer = null
	for c: Node in host.get_children():
		if c is CanvasLayer:
			for cc: Node in c.get_children():
				if cc is TextureRect:
					var tr := cc as TextureRect
					if tr.texture != null and tr.texture.get_rid() == world_rid:
						layer = c as CanvasLayer
						break
			if layer != null:
				break
	if layer == null:
		layer = CanvasLayer.new()
		layer.name = "GILayer"
		layer.layer = -5
		host.add_child(layer)
		_overlay_layer_owned = true
	_overlay_layer = layer
	_overlay = ColorRect.new()
	_overlay.name = "GIOverlay"
	_overlay.color = Color.WHITE
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay_mat = ShaderMaterial.new()
	_overlay_mat.shader = load(SHADER_DIR + "composite.gdshader") as Shader
	_overlay_mat.set_shader_parameter("irr_tex", _irr_vps[0].get_texture())
	_overlay_mat.set_shader_parameter("occ_tex", _occ_vp.get_texture())
	_overlay_mat.set_shader_parameter("view_size", Vector2(w, h))
	_overlay_mat.set_shader_parameter("probe", Vector2(_base, _base))
	_overlay_mat.set_shader_parameter("irr_size", Vector2(_grid0))
	_overlay_mat.set_shader_parameter("strength", strength)
	_overlay_mat.set_shader_parameter("max_boost", max_boost)
	_overlay_mat.set_shader_parameter("uv_scale", Vector2.ONE)
	_overlay_mat.set_shader_parameter("uv_offset", Vector2.ZERO)
	_last_uv_scale = Vector2.ONE
	_last_uv_offset = Vector2.ZERO
	_overlay.material = _overlay_mat
	layer.add_child(_overlay)
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)


# =========================================================================================
# Node / texture helpers
# =========================================================================================

func _make_vp(vp_name: String, size: Vector2i) -> SubViewport:
	var vp := SubViewport.new()
	vp.name = vp_name
	vp.size = size
	vp.disable_3d = true
	vp.transparent_bg = false
	vp.handle_input_locally = false
	vp.use_hdr_2d = true
	# Helper passes are data viewports (occluders, distance field, radiance data textures). Give
	# each its own World3D so the game's WorldEnvironment glow (Fx, which lives on the shared
	# World3D) is not post-processed onto them in the GL Compatibility renderer: with glow on,
	# the shared environment turned every HDR helper buffer into a bloomed image and GI output
	# zero light in the real game. Disabling 3D makes the empty private world cost nothing.
	vp.own_world_3d = true
	vp.msaa_2d = Viewport.MSAA_DISABLED
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
	vp.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	_pass_root.add_child(vp)
	return vp


func _attach_rect(vp: SubViewport, mat: ShaderMaterial) -> void:
	var rect := ColorRect.new()
	rect.name = "Pass"
	rect.color = Color.WHITE
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.position = Vector2.ZERO
	rect.size = Vector2(vp.size)
	rect.material = mat
	vp.add_child(rect)


func _make_white_tex() -> Texture2D:
	var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
	img.fill(Color.WHITE)
	return ImageTexture.create_from_image(img)


func _make_grad_tex() -> Texture2D:
	var n: int = 64
	var img := Image.create(n, n, false, Image.FORMAT_RGBA8)
	var c: float = float(n - 1) * 0.5
	for y: int in n:
		for x: int in n:
			var d: float = Vector2(float(x) - c, float(y) - c).length() / c
			var a: float = clampf(1.0 - d, 0.0, 1.0)
			a = a * a * (3.0 - 2.0 * a)
			img.set_pixel(x, y, Color(1.0, 1.0, 1.0, a))
	return ImageTexture.create_from_image(img)


# =========================================================================================
# Draw proxies (live inside the occluder / emitter SubViewports)
# =========================================================================================

class OccluderProxy:
	extends Node2D
	var gi: GI = null

	func _draw() -> void:
		if gi == null or gi._pass_root == null:
			return
		var white: Texture2D = gi._white_tex
		if white == null:
			return
		var zoom: Vector2 = gi._cur_zoom
		var grow := Vector2(
			OCCL_GROW_VIEW_PX / maxf(absf(zoom.x), 0.0001),
			OCCL_GROW_VIEW_PX / maxf(absf(zoom.y), 0.0001))
		var rxf: Array[Transform2D] = gi._rect_xf
		var rr: Array[Rect2] = gi._rect_rect
		for i: int in rr.size():
			var r: Rect2 = rr[i]
			r.position -= grow
			r.size += grow * 2.0
			draw_set_transform_matrix(rxf[i])
			draw_texture_rect(white, r, false, Color.WHITE)
		var txf: Array[Transform2D] = gi._tex_xf
		var tr: Array[Rect2] = gi._tex_rect
		var tt: Array[Texture2D] = gi._tex_tex
		for i: int in tr.size():
			var r: Rect2 = tr[i]
			r.position -= grow
			r.size += grow * 2.0
			draw_set_transform_matrix(txf[i])
			draw_texture_rect(tt[i], r, false, Color.WHITE)
		draw_set_transform_matrix(Transform2D.IDENTITY)


class EmitterProxy:
	extends Node2D
	var gi: GI = null

	func _draw() -> void:
		if gi == null or gi._pass_root == null:
			return
		var grad: Texture2D = gi._grad_tex
		if grad == null:
			return
		var n: int = gi._em_pos.size()
		for i: int in n:
			var r: float = gi._em_radius[i]
			var p: Vector2 = gi._em_pos[i]
			draw_texture_rect(grad, Rect2(p - Vector2(r, r), Vector2(r * 2.0, r * 2.0)), false, gi._em_color[i])
