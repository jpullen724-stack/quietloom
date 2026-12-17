extends Node2D
## Procedural world-space docking collar/gangway drawn between the two open dock doors of a
## clamped pair. Owned by Boarding: `sync(entries)` creates/updates/removes one lightweight Link
## child per active dock link (keyed by vessels + clamp/target cell), placing each at the seam
## between the two hulls with +X along the docking normal (leader clamp -> target cell).
## Each Link redraws its small frame/energy-bridge at ~20 Hz (pulse), so the visual is cheap and
## removed automatically when the link goes away (undock / abort / vessel freed).

const LINK_REDRAW_INTERVAL := 0.05

class Link extends Node2D:
	var is_station: bool = false
	var age: float = 0.0
	var _t: float = 0.0
	var _redraw_acc: float = 0.0

	func _init() -> void:
		texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		modulate = Color(1.0, 1.0, 1.0, 0.0)

	func _process(delta: float) -> void:
		age += delta
		_t += delta
		var k: float = clampf(age / 0.24, 0.0, 1.0)
		modulate.a = k
		var s: float = lerpf(0.88, 1.0, 1.0 - pow(1.0 - k, 3.0))
		scale = Vector2(s, s)
		_redraw_acc += delta
		if _redraw_acc >= LINK_REDRAW_INTERVAL:
			_redraw_acc = 0.0
			queue_redraw()

	func _draw() -> void:
		var pulse: float = 0.5 + 0.5 * sin(_t * 4.4)
		var accent := Color(0.36, 0.92, 0.86, 1.0) if is_station else Color(1.0, 0.78, 0.38, 1.0)
		var amber := Color(1.0, 0.74, 0.32, 1.0)
		var steel := Color(0.115, 0.135, 0.175, 0.97)
		var steel_dark := Color(0.045, 0.055, 0.075, 0.96)
		# Seam-local frame: x in [-13, 13] across the two 8px door bands, opening y in [-8, 8].
		# Backing plate behind the collar frame (keeps the connection readable over bright hulls).
		draw_rect(Rect2(-13.5, -15.0, 27.0, 30.0), Color(0.015, 0.02, 0.03, 0.72), true)
		# Energy floor in the doorway opening.
		draw_rect(Rect2(-10.0, -8.5, 20.0, 17.0), Color(accent.r, accent.g, accent.b, 0.11 + 0.07 * pulse), true)
		draw_rect(Rect2(-10.0, -8.5, 20.0, 17.0), Color(accent.r, accent.g, accent.b, 0.45 + 0.25 * pulse), false, 1.0)
		# Moving guide pips along the walkway centre so the eye reads "walk through here".
		for i in 3:
			var px: float = fposmod(_t * 9.0 + float(i) * 6.8, 20.0) - 10.0
			var pa: float = 0.35 + 0.45 * pulse
			draw_circle(Vector2(px, 0.0), 1.15, Color(accent.r, accent.g, accent.b, pa))
		# Glowing seam where the two open dock doors meet.
		draw_line(Vector2(0.0, -8.5), Vector2(0.0, 8.5), Color(accent.r, accent.g, accent.b, 0.35 + 0.45 * pulse), 1.4, true)
		# Side rails (clamp-arm / gangway frame) top and bottom.
		for sgn: float in [-1.0, 1.0]:
			var ry: float = 9.0 if sgn > 0.0 else -14.6
			draw_rect(Rect2(-13.0, ry, 26.0, 5.6), steel, true)
			draw_rect(Rect2(-13.0, ry, 26.0, 1.2), steel_dark, true)
			var ly: float = (ry + 2.8) if sgn > 0.0 else (ry + 4.4)
			draw_line(Vector2(-11.8, ly), Vector2(11.8, ly), Color(accent.r, accent.g, accent.b, 0.55 + 0.35 * pulse), 1.1, true)
			# Hazard ticks on the rails.
			for tx: float in [-8.0, -4.0, 0.0, 4.0, 8.0]:
				draw_line(Vector2(tx - 1.4, ly + 1.6 * sgn), Vector2(tx + 1.4, ly - 0.6 * sgn), Color(amber.r, amber.g, amber.b, 0.36), 1.0, true)
		# End caps clamping the two door frames together.
		draw_rect(Rect2(-13.0, -15.0, 3.6, 30.0), steel, true)
		draw_rect(Rect2(9.4, -15.0, 3.6, 30.0), steel, true)
		draw_line(Vector2(-9.4, -8.5), Vector2(-9.4, 8.5), Color(accent.r, accent.g, accent.b, 0.55 + 0.3 * pulse), 1.3, true)
		draw_line(Vector2(9.4, -8.5), Vector2(9.4, 8.5), Color(accent.r, accent.g, accent.b, 0.55 + 0.3 * pulse), 1.3, true)
		# Clamp latch lights at the four corners + centre strobes.
		var lc := Color(amber.r, amber.g, amber.b, 0.55 + 0.45 * pulse)
		for lx: float in [-11.2, 11.2]:
			for ly2: float in [-11.2, 11.2]:
				draw_circle(Vector2(lx, ly2), 1.8, Color(0.02, 0.03, 0.04, 0.9))
				draw_circle(Vector2(lx, ly2), 1.25, lc)
		# Directional hatch arrows on the outer edges pointing into the opening.
		for sgn2: float in [-1.0, 1.0]:
			var base_y: float = sgn2 * 16.4
			var tip_y: float = sgn2 * 13.9
			var col_a := Color(accent.r, accent.g, accent.b, 0.65 + 0.3 * pulse)
			for ax: float in [-4.5, 4.5]:
				draw_colored_polygon(PackedVector2Array([
					Vector2(ax, tip_y),
					Vector2(ax - 3.0, base_y),
					Vector2(ax + 3.0, base_y),
				]), col_a)

var _links: Dictionary = {}   # String key -> Link

## Reconciles active links with `entries` (Array of {key, pos: Vector2, rot: float, station: bool}).
func sync(entries: Array) -> void:
	var seen: Dictionary = {}
	for e_v: Variant in entries:
		if not (e_v is Dictionary):
			continue
		var e: Dictionary = e_v
		var key := str(e.get("key", ""))
		if key == "":
			continue
		seen[key] = true
		var link_v: Variant = _links.get(key, null)
		var link: Link = null
		if link_v != null and is_instance_valid(link_v) and link_v is Link:
			link = link_v as Link
		if link == null:
			link = Link.new()
			link.is_station = bool(e.get("station", false))
			add_child(link)
			_links[key] = link
		link.position = e.get("pos", Vector2.ZERO) as Vector2
		link.rotation = float(e.get("rot", 0.0))
	for key_v: Variant in _links.keys():
		if seen.has(key_v):
			continue
		var lv: Variant = _links.get(key_v, null)
		_links.erase(key_v)
		if lv != null and is_instance_valid(lv) and lv is Node:
			(lv as Node).queue_free()
	visible = not _links.is_empty()

func link_count() -> int:
	return _links.size()

func link_positions() -> Array[Vector2]:
	var out: Array[Vector2] = []
	for lv: Variant in _links.values():
		if lv != null and is_instance_valid(lv) and lv is Link:
			out.append((lv as Link).global_position)
	return out

func clear_all() -> void:
	for lv: Variant in _links.values():
		if lv != null and is_instance_valid(lv) and lv is Node:
			(lv as Node).queue_free()
	_links.clear()
	visible = false
