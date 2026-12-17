class_name VesselGlow
extends Node2D
## Additive emissive pass over the hull (one _draw() pass, skips parts without emissive art).
## Iterates only the parts that actually have an emissive map (vessel._vis_emissive).
## Follows VesselHull exactly: mirrors with a left-heading hull and rotates weapon emissive maps
## around their centre to the vessel's current turret aim metadata.

var vessel: Vessel = null
var _drawn_mirror: bool = false

func _init() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS

func _ready() -> void:
	# Only the mirror flip changes how the glow pass is recorded; rotation alone is fine because
	# the glow has no world-space offsets (the node transform rotates it with the hull).
	set_notify_transform(true)
	_drawn_mirror = _current_mirror()

func _notification(what: int) -> void:
	if what == NOTIFICATION_TRANSFORM_CHANGED:
		var mir: bool = _current_mirror()
		if mir != _drawn_mirror:
			_drawn_mirror = mir
			queue_redraw()

func _current_mirror() -> bool:
	if vessel == null or not is_instance_valid(vessel):
		return false
	var grot: float = vessel.global_transform.get_rotation() if vessel.is_inside_tree() else vessel.rotation
	return VesselHull.is_mirrored_rotation(grot)

func _draw() -> void:
	if vessel == null or vessel.design == null:
		return
	var cache: Array = vessel._vis_cache
	var list: PackedInt32Array = vessel._vis_emissive
	var n: int = list.size()
	var grot: float = vessel.global_transform.get_rotation() if vessel.is_inside_tree() else vessel.rotation
	var mirrored: bool = VesselHull.is_mirrored_rotation(grot)
	_drawn_mirror = mirrored
	var model_scale: Vector2 = Vector2(1.0, -1.0) if mirrored else Vector2.ONE
	var mirror_y: float = VesselHull.mirror_center_y(vessel)
	var root_origin: Vector2 = Vector2(0.0, 2.0 * mirror_y if mirrored else 0.0)
	draw_set_transform(root_origin, 0.0, model_scale)
	var aim_map: Dictionary = VesselHull.turret_aim_map(vessel)
	for k in n:
		var e: Array = cache[list[k]]
		var uid: int = e[0]
		var etex: Texture2D = e[4]
		if etex == null:
			continue
		var hpmax := vessel.part_hp_max(uid)
		var frac := clampf(vessel.part_hp(uid) / hpmax, 0.0, 1.0)
		var alpha := 0.35 + 0.65 * frac
		var tint := Color(1.0, 1.0, 1.0, alpha)
		if vessel.is_part_flashing(uid):
			tint = Color(1.0, 1.0, 1.0, 1.0)
		var aim_v: Variant = aim_map.get(uid) if not aim_map.is_empty() else null
		if aim_v != null:
			var dst: Rect2 = e[2]
			var delta: float = VesselHull.weapon_draw_delta(VesselHull.part_rot_for(vessel, uid), float(aim_v), mirrored)
			var xt: Dictionary = VesselHull.sprite_draw_transform(dst.get_center(), delta, mirrored, mirror_y)
			var xt_pos: Vector2 = xt["position"]
			var xt_scale: Vector2 = xt["scale"]
			draw_set_transform(xt_pos, float(xt["rotation"]), xt_scale)
			draw_texture_rect_region(etex, Rect2(-dst.size * 0.5, dst.size), e[3], tint)
			draw_set_transform(root_origin, 0.0, model_scale)
		else:
			draw_texture_rect_region(etex, e[2], e[3], tint)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
