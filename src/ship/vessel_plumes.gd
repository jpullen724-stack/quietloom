class_name VesselPlumes
extends Node2D
## Engine plumes drawn behind the hull for firing thrusters, scaled by thrust level.
## Reads the vessel's packed thruster arrays (no Dictionary lookups) so 2000-thruster ships redraw fast.

var vessel: Vessel = null

func _init() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS

## True when the current thrust input is served only by omni RCS quads (no active directional
## thruster points along the request). Pure RCS reverse/strafe/diagonal translation draws small
## manoeuvring puffs instead of full directional engine plumes.
func _rcs_only_maneuver(ti: Vector2) -> bool:
	if vessel == null or vessel.design == null or ti.length_squared() < 0.0025:
		return false
	var saw_active := false
	var n: int = vessel._thr_u.size()
	for i in n:
		if vessel._thr_lvl[i] <= 0.01:
			continue
		saw_active = true
		if vessel._thr_omni[i] != 0:
			continue
		if ti.x * vessel._thr_dx[i] + ti.y * vessel._thr_dy[i] > 0.05:
			return false
	return saw_active

func _draw_rcs_puffs(ti: Vector2, my: float, _mirror_y: float = 0.0) -> void:
	if vessel == null or vessel.design == null:
		return
	var mag := clampf(ti.length(), 0.0, 1.0)
	if mag < 0.05:
		return
	# Work directly in final vessel-local visual coordinates (hull reflection already applied to
	# the force vector's Y component); the hull bounds rectangle is symmetric around centreline.
	var force_vis := Vector2(ti.x, ti.y * my)
	if force_vis.length_squared() < 0.000001:
		return
	var exhaust: Vector2 = -force_vis.normalized()
	var rect: Rect2 = vessel._hull_bounds_px
	if rect.size.x <= 0.0 or rect.size.y <= 0.0:
		var bounds: Rect2i = vessel.design.bounds()
		if bounds.size.x <= 0 or bounds.size.y <= 0:
			return
		var part := float(C.PART)
		rect = Rect2(Vector2(bounds.position) * part, Vector2(bounds.size) * part)
	var half := rect.size * 0.5
	var center := rect.get_center()
	var tx := half.x / maxf(absf(exhaust.x), 0.0001)
	var ty := half.y / maxf(absf(exhaust.y), 0.0001)
	var base := center + exhaust * maxf(minf(tx, ty) - 1.0, 0.0)
	var perp := Vector2(-exhaust.y, exhaust.x)
	var span := maxf(absf(perp.x) * half.x + absf(perp.y) * half.y, 1.0)
	var col_outer := Color(0.52, 0.80, 1.0, 0.55 + 0.30 * mag)
	var col_core := Color(0.90, 0.98, 1.0, 0.72 + 0.22 * mag)
	var jet_len := 6.0 + 12.0 * mag
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	for s: float in [-1.0, 1.0]:
		var nozzle := base + perp * span * 0.58 * s
		var w := 2.2 + 1.2 * mag
		draw_colored_polygon(PackedVector2Array([
			nozzle + perp * w, nozzle - perp * w, nozzle + exhaust * jet_len
		]), col_outer)
		var wc := w * 0.45
		draw_colored_polygon(PackedVector2Array([
			nozzle + perp * wc, nozzle - perp * wc, nozzle + exhaust * jet_len * 0.55
		]), col_core)
		draw_circle(nozzle, 1.5, col_core)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)

func _draw() -> void:
	if vessel == null or vessel.design == null:
		return
	var has_tex: bool = Art.has("fx_plume")
	var plume_tex: Texture2D = null
	if has_tex:
		plume_tex = Art.tex("fx_plume")
		if plume_tex == null:
			has_tex = false
	# Plumes mirror with the rest of the exterior when the hull heads left (the raw
	# RenderingServer triangle batch bypasses draw_set_transform, so vertices are mirrored here).
	var grot: float = vessel.global_transform.get_rotation() if vessel.is_inside_tree() else vessel.rotation
	var my: float = -1.0 if VesselHull.is_mirrored_rotation(grot) else 1.0
	var mirror_y: float = VesselHull.mirror_center_y(vessel)
	var oy: float = 2.0 * mirror_y if my < 0.0 else 0.0
	var n: int = vessel._thr_u.size()
	var tx: PackedFloat32Array = vessel._thr_x
	var ty: PackedFloat32Array = vessel._thr_y
	var dx: PackedFloat32Array = vessel._thr_dx
	var dy: PackedFloat32Array = vessel._thr_dy
	var lv: PackedFloat32Array = vessel._thr_lvl
	var tv: Variant = vessel.control.get("thrust", Vector2.ZERO)
	var ti: Vector2 = tv if tv is Vector2 else Vector2.ZERO
	# Brake overrides the thrust request in Vessel._integrate_forces (opposite local velocity), so
	# mirror that here before deciding whether RCS puffs should replace directional engine plumes.
	if bool(vessel.control.get("brake", false)):
		var loc_vel: Vector2 = vessel.linear_velocity.rotated(-vessel.global_transform.get_rotation())
		if loc_vel.length() > 0.5:
			ti = -loc_vel.normalized() * clampf(loc_vel.length() / 20.0, 0.0, 1.0)
		else:
			ti = Vector2.ZERO
	var rcs_only := _rcs_only_maneuver(ti)
	var alpha_col := Color(1.0, 1.0, 1.0, 0.85)
	if has_tex:
		var pts := PackedVector2Array()
		var cols := PackedColorArray()
		var uvs := PackedVector2Array()
		var idx := PackedInt32Array()
		var qn := 0
		for i in n:
			var lvl: float = lv[i]
			if lvl <= 0.01 or rcs_only:
				continue
			var l := lvl if lvl < 1.6 else 1.6
			var bx := -dx[i]
			var by := -dy[i]
			var px := tx[i]
			var py := ty[i]
			var length := 14.0 + 34.0 * l
			var hh := (12.0 + 14.0 * l) * 0.5
			var perp_x := -by * hh
			var perp_y := bx * hh
			var end_x := px + bx * length
			var end_y := py + by * length
			var v0 := qn * 4
			pts.append(Vector2(px - perp_x, oy + (py - perp_y) * my))
			pts.append(Vector2(end_x - perp_x, oy + (end_y - perp_y) * my))
			pts.append(Vector2(end_x + perp_x, oy + (end_y + perp_y) * my))
			pts.append(Vector2(px + perp_x, oy + (py + perp_y) * my))
			cols.append(alpha_col)
			cols.append(alpha_col)
			cols.append(alpha_col)
			cols.append(alpha_col)
			uvs.append(Vector2(0.0, 0.0))
			uvs.append(Vector2(1.0, 0.0))
			uvs.append(Vector2(1.0, 1.0))
			uvs.append(Vector2(0.0, 1.0))
			idx.append(v0)
			idx.append(v0 + 1)
			idx.append(v0 + 2)
			idx.append(v0)
			idx.append(v0 + 2)
			idx.append(v0 + 3)
			qn += 1
		if qn > 0:
			RenderingServer.canvas_item_add_triangle_array(
				get_canvas_item(), idx, pts, cols, uvs,
				PackedInt32Array(), PackedFloat32Array(), plume_tex.get_rid())
		if rcs_only:
			_draw_rcs_puffs(ti, my, mirror_y)
		return
	draw_set_transform(Vector2(0.0, oy), 0.0, Vector2(1.0, my))
	for i in n:
		var lvl: float = lv[i]
		if lvl <= 0.01 or rcs_only:
			continue
		var l := lvl if lvl < 1.6 else 1.6
		var ddx: float = dx[i]
		var ddy: float = dy[i]
		var bx := -ddx
		var by := -ddy
		var px := tx[i]
		var py := ty[i]
		var perp_x := -by
		var perp_y := bx
		var length2 := 8.0 + 26.0 * l
		var wid := 3.5 + 4.5 * l
		var basex := px + bx * 10.0
		var basey := py + by * 10.0
		var tri := PackedVector2Array([
			Vector2(basex + perp_x * wid, basey + perp_y * wid),
			Vector2(basex - perp_x * wid, basey - perp_y * wid),
			Vector2(basex + bx * length2, basey + by * length2)])
		draw_colored_polygon(tri, Color(1.0, 0.55, 0.22, 0.78))
		var tri2 := PackedVector2Array([
			Vector2(basex + perp_x * wid * 0.5, basey + perp_y * wid * 0.5),
			Vector2(basex - perp_x * wid * 0.5, basey - perp_y * wid * 0.5),
			Vector2(basex + bx * length2 * 0.6, basey + by * length2 * 0.6)])
		draw_colored_polygon(tri2, Color(1.0, 0.9, 0.65, 0.85))
	if rcs_only:
		_draw_rcs_puffs(ti, my, mirror_y)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
