class_name VesselHull
extends Node2D
## Draws every ship part in one _draw() pass (no node per part).
## Static per-part data (rect, texture, source region) comes from vessel._vis_x / _vis_y / _vis_w /
## _vis_h / _vis_uid and the vessel's cached part textures, so a redraw does no database lookups.
##
## Presentation follows Nimbatus: the whole vessel is backed by one merged ink silhouette
## (ShipSilhouette) so modules read as a single chunky machine with a bold dark contour.
## With Settings.view_25d enabled the silhouette also casts a soft world-space shadow and a solid
## extruded sidewall (graded depth slices ending in a lighter bevel lip), making ships/stations
## read as thick 2.5D objects even with GI/glow/shadows and normal-map lighting off.
##
## Exterior visuals (hull, glow, plumes) are mirror-rendered across the vessel's local X axis
## whenever the hull points left on screen (cos(global_rotation) < 0) so ships flying backwards or
## sideways stay upright instead of appearing upside-down. Physics/collision are untouched.
## Weapon parts rotate around their centre to the vessel meta "turret_aim_local" angle computed by
## WeaponController, matching the actual fired direction in both mirrored and normal orientations.

const AIM_META := "turret_aim_local"
const INK_COLOR := Color(0.018, 0.022, 0.040, 0.98)
## Extrusion depth in world space (toward bottom-right, away from the top-left key light). Chosen
## large enough to read clearly on a 32 px part grid without any post-processing.
const EXTRUDE_WORLD := Vector2(8.5, 10.5)
## Soft multi-step cast shadow: [world offset, alpha], drawn far-to-near. Five closely spaced
## steps give a smooth penumbra (no hard stair-step banding) and a clearly darker core.
const SHADOW_STEPS: Array = [
	[Vector2(25.0, 30.0), 0.08],
	[Vector2(20.5, 24.5), 0.12],
	[Vector2(16.5, 19.5), 0.15],
	[Vector2(13.0, 15.5), 0.18],
	[Vector2(10.0, 12.0), 0.20],
]
## Extruded side-wall slices: [fraction of EXTRUDE_WORLD, color], drawn far-to-near. The last slice
## is the lighter bevel lip that catches the key light just under the ink contour; earlier slices
## fall off into the darker steel-blue lower wall, and an ink underlay at 1.0 keeps the outer
## contour crisp. Colours stay light enough to read against dark space even with GI/glow off.
const WALL_STEPS: Array = [
	[0.90, Color(0.115, 0.145, 0.215, 0.97)],
	[0.75, Color(0.150, 0.190, 0.275, 0.97)],
	[0.60, Color(0.190, 0.240, 0.340, 0.97)],
	[0.46, Color(0.245, 0.305, 0.420, 0.97)],
	[0.35, Color(0.320, 0.395, 0.530, 0.97)],
	[0.26, Color(0.480, 0.570, 0.700, 0.97)],
]

var vessel: Vessel = null
var _drawn_grot: float = INF
var _drawn_mirror: bool = false

func _init() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS

func _ready() -> void:
	# Rotating the vessel changes the counter-rotated world-space shadow/extrusion offsets and the
	# left-heading mirror state, so re-record the draw commands when the global rotation changes
	# (translation-only changes are ignored).
	set_notify_transform(true)
	_drawn_grot = _current_grot()
	_drawn_mirror = is_mirrored_rotation(_drawn_grot)

func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		var grot: float = _current_grot()
		var mir: bool = is_mirrored_rotation(grot)
		if not is_finite(_drawn_grot) or mir != _drawn_mirror or absf(angle_difference(_drawn_grot, grot)) > 0.002:
			_drawn_grot = grot
			_drawn_mirror = mir
			queue_redraw()

func _current_grot() -> float:
	if vessel == null or not is_instance_valid(vessel):
		return 0.0
	if vessel.is_inside_tree():
		return vessel.global_transform.get_rotation()
	return vessel.rotation

## True when the exterior should be mirror-rendered across the vessel's local X axis: the hull is
## pointing left on screen (cos(global_rotation) < 0). Mirrors the whole look only, never physics.
static func is_mirrored_rotation(global_rot: float) -> bool:
	return cos(global_rot) < 0.0

## Whether the 2.5D extruded depth pass is enabled (Settings "view_25d"; on by default).
static func depth_enabled() -> bool:
	if Settings != null:
		var d25: Variant = Settings.get_value("view_25d")
		if d25 != null:
			return bool(d25)
	return true

## Screen-angle of a baked weapon sprite's barrel at build rotation `part_rot` (art points +X at
## rot 0, matching C.facing(rot) = Vector2.RIGHT.rotated(rot * PI/2)).
static func weapon_base_angle(part_rot: int) -> float:
	return float(posmod(part_rot, 4)) * PI * 0.5

## Rotation delta to apply around the part centre to a baked weapon sprite so its barrel points
## along `aim_local` (unmirrored vessel-local angle from WeaponController.local_aim_angle). When the
## hull is mirror-rendered the target angle is negated as well, so after the mirror transform the
## sprite still points at the real world-space aim target.
static func weapon_draw_delta(part_rot: int, aim_local: float, mirrored: bool = false) -> float:
	var target: float = -aim_local if mirrored else aim_local
	return angle_difference(weapon_base_angle(part_rot), target)

## Vessel-local offset (in unmirrored model coordinates, the frame this node draws in) that renders
## as `world_offset` in world space for the given hull rotation and mirror state. Keeps the 2.5D
## shadow/extrusion light direction fixed on screen while the ship spins or flips.
static func model_offset_for_world(world_offset: Vector2, global_rot: float, mirrored: bool) -> Vector2:
	var o: Vector2 = world_offset.rotated(-global_rot)
	if mirrored:
		o.y = -o.y
	return o

## Vessel-local Y coordinate of the hull's longitudinal centreline (design bounds middle row).
## Mirroring must reflect around this line, not around local y=0 (the design's top edge), or the
## whole ship jumps off the camera when it flips to face left.
static func mirror_center_y(v: Vessel) -> float:
	if v == null or not is_instance_valid(v) or v.design == null:
		return 0.0
	# Reads the bounds cached once per rebuild: calling design.bounds() from every _draw would
	# rescan thousands of parts per frame on large vessels.
	var cached: Rect2 = v._hull_bounds_px
	if cached.size.y > 0.0:
		return cached.position.y + cached.size.y * 0.5
	var b: Rect2i = v.design.bounds()
	if b.size.y <= 0:
		return 0.0
	return (float(b.position.y) + float(b.size.y) * 0.5) * float(C.PART)

## Transform triple for draw_set_transform() when a weapon sprite centred on `center` (unmirrored
## model coordinates) is rotated by `delta` while the exterior mirror state is `mirrored`.
## `mirror_y` is the longitudinal centreline from mirror_center_y() (0 keeps the old origin pivot).
static func sprite_draw_transform(center: Vector2, delta: float, mirrored: bool, mirror_y: float = 0.0) -> Dictionary:
	if mirrored:
		return {"position": Vector2(center.x, 2.0 * mirror_y - center.y), "rotation": -delta, "scale": Vector2(1.0, -1.0)}
	return {"position": center, "rotation": delta, "scale": Vector2.ONE}

## Vessel meta "turret_aim_local" ({uid: local angle}) as a Dictionary ({} when absent/invalid).
static func turret_aim_map(v: Vessel) -> Dictionary:
	if v == null or not v.has_meta(AIM_META):
		return {}
	var mv: Variant = v.get_meta(AIM_META)
	if mv is Dictionary:
		return mv as Dictionary
	return {}

## Build rotation (0..3) of a placed part; 0 for missing parts/designs.
static func part_rot_for(v: Vessel, uid: int) -> int:
	if v == null or v.design == null or not v.design.parts.has(uid):
		return 0
	var p: Dictionary = v.design.parts[uid]
	return posmod(int(p.get("rot", 0)), 4)

func _draw() -> void:
	if vessel == null or vessel.design == null:
		return
	var d: ShipDesign = vessel.design
	var base := Color.WHITE
	if Art.has_method("paint_color"):
		var pc: Variant = Art.call("paint_color", d.paint)
		if pc is Color:
			base = pc
	var damage_tint := Color(0.3, 0.28, 0.28)
	var cache: Array = vessel._vis_cache
	var n: int = cache.size()
	var depth_on: bool = depth_enabled()
	var grot: float = _current_grot()
	var mirrored: bool = is_mirrored_rotation(grot)
	_drawn_grot = grot
	_drawn_mirror = mirrored
	var model_scale: Vector2 = Vector2(1.0, -1.0) if mirrored else Vector2.ONE
	var mirror_y: float = mirror_center_y(vessel)
	var root_origin: Vector2 = Vector2(0.0, 2.0 * mirror_y if mirrored else 0.0)
	# Everything below is drawn in unmirrored vessel-local model coordinates; this transform
	# reflects the whole exterior around the hull's longitudinal centreline when the ship heads
	# left, so it stays upright without shifting away from the camera focus.
	draw_set_transform(root_origin, 0.0, model_scale)
	# --- Nimbatus-style merged-hull backing pass -------------------------------------------
	var sil_tex: Texture2D = vessel._sil_tex
	var sil_rect: Rect2 = vessel._sil_rect
	if sil_tex != null:
		if depth_on:
			# Soft cast shadow: world-space bottom-right, independent of hull rotation/mirroring.
			for s: Array in SHADOW_STEPS:
				var w_off: Vector2 = s[0]
				var sh: Vector2 = model_offset_for_world(w_off, grot, mirrored)
				draw_texture_rect(sil_tex, Rect2(sil_rect.position + sh, sil_rect.size), false, Color(0.004, 0.006, 0.016, float(s[1])))
			# Solid extruded side wall: ink underlay at the full depth (crisp outer ink edge) then
			# graded slices from the dark lower wall up to the lighter bevel lip just under the
			# hull contour. 12 silhouette quads total including the shadow; no per-part passes.
			var ink_off: Vector2 = model_offset_for_world(EXTRUDE_WORLD, grot, mirrored)
			draw_texture_rect(sil_tex, Rect2(sil_rect.position + ink_off, sil_rect.size), false, INK_COLOR)
			for wstep: Array in WALL_STEPS:
				var frac: float = wstep[0]
				var wcol: Color = wstep[1]
				var ex: Vector2 = model_offset_for_world(EXTRUDE_WORLD * frac, grot, mirrored)
				draw_texture_rect(sil_tex, Rect2(sil_rect.position + ex, sil_rect.size), false, wcol)
		# Bold ink contour around the whole merged hull (always on; it is part of the art style).
		draw_texture_rect(sil_tex, sil_rect, false, INK_COLOR)
	var aim_map: Dictionary = turret_aim_map(vessel)
	for i in n:
		var e: Array = cache[i]
		var uid: int = e[0]
		var tex: Texture2D = e[1]
		if tex == null:
			continue
		var hpmax := vessel.part_hp_max(uid)
		var cur := vessel.part_hp(uid)
		var frac := clampf(cur / hpmax, 0.0, 1.0)
		# Per-part paint (edited in the builder) overrides the ship-level paint when set.
		var part_base := base
		var pp: int = e[5]
		if pp > 0 and Art.has_method("paint_color"):
			var pc2: Variant = Art.call("paint_color", pp)
			if pc2 is Color:
				part_base = pc2
		var tint := part_base.lerp(damage_tint, (1.0 - frac) * 0.85)
		if vessel.is_part_flashing(uid):
			tint = Color(1.0, 1.0, 1.0, 1.0)
		var aim_v: Variant = aim_map.get(uid) if not aim_map.is_empty() else null
		if aim_v != null:
			# Weapon parts pivot around their centre to the current aim (gunner target, mouse or
			# default hull facing) computed by WeaponController from the same direction shots use.
			var dst: Rect2 = e[2]
			var delta: float = weapon_draw_delta(part_rot_for(vessel, uid), float(aim_v), mirrored)
			var xt: Dictionary = sprite_draw_transform(dst.get_center(), delta, mirrored, mirror_y)
			var xt_pos: Vector2 = xt["position"]
			var xt_scale: Vector2 = xt["scale"]
			draw_set_transform(xt_pos, float(xt["rotation"]), xt_scale)
			draw_texture_rect_region(tex, Rect2(-dst.size * 0.5, dst.size), e[3], tint)
			draw_set_transform(root_origin, 0.0, model_scale)
		else:
			draw_texture_rect_region(tex, e[2], e[3], tint)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
