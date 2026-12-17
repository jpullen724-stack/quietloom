class_name VesselPlumes
extends Node2D
## Engine plumes drawn behind the hull for firing thrusters, scaled by thrust level.
## Reads the vessel's packed thruster arrays (no Dictionary lookups) so 2000-thruster ships redraw fast.

var vessel: Vessel = null

func _init() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS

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
	var n: int = vessel._thr_u.size()
	var tx: PackedFloat32Array = vessel._thr_x
	var ty: PackedFloat32Array = vessel._thr_y
	var dx: PackedFloat32Array = vessel._thr_dx
	var dy: PackedFloat32Array = vessel._thr_dy
	var lv: PackedFloat32Array = vessel._thr_lvl
	var alpha_col := Color(1.0, 1.0, 1.0, 0.85)
	if has_tex:
		var pts := PackedVector2Array()
		var cols := PackedColorArray()
		var uvs := PackedVector2Array()
		var idx := PackedInt32Array()
		var qn := 0
		for i in n:
			var lvl: float = lv[i]
			if lvl <= 0.01:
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
			pts.append(Vector2(px - perp_x, (py - perp_y) * my))
			pts.append(Vector2(end_x - perp_x, (end_y - perp_y) * my))
			pts.append(Vector2(end_x + perp_x, (end_y + perp_y) * my))
			pts.append(Vector2(px + perp_x, (py + perp_y) * my))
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
		return
	draw_set_transform(Vector2.ZERO, 0.0, Vector2(1.0, my))
	for i in n:
		var lvl: float = lv[i]
		if lvl <= 0.01:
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
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
