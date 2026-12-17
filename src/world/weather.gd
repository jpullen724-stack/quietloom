class_name Weather
extends Node
## Per-planet weather state machine (data/weather.json) + screen-space overlay canvas.
## The Weather node is a child of Planet; it is ticked from Planet.tick(delta) and draws an
## overlay CanvasLayer that follows the viewport. No overlay is shown in orbit mode.

const MAX_PARTICLES := 220
const DURATION_MIN := 40.0
const DURATION_MAX := 120.0
const FADE_SECONDS := 3.0
const RAMP_SECONDS := 2.5

class OverlayCanvas extends Node2D:
	var weather: Weather = null

	func _process(delta: float) -> void:
		if weather != null:
			weather.process_overlay(delta)

	func _draw() -> void:
		if weather != null:
			weather.paint_overlay(self)

var planet: Planet = null
var current_id: String = "clear"
var previous_id: String = "clear"
var intensity: float = 0.0
var fade: float = 1.0
var time_left: float = 80.0
var time_scale: float = 1.0
var weights: Dictionary = {}
var defs: Dictionary = {}
var rng: RandomNumberGenerator = RandomNumberGenerator.new()
var overlay: CanvasLayer = null
var canvas: OverlayCanvas = null

var _prev_intensity: float = 0.0
var _flash: float = 0.0
var _lightning_timer: float = 0.0
var _bolt_pts: PackedVector2Array = PackedVector2Array()
var _bolt_life: float = 0.0
var _wind_phase: float = 0.0
var _particle_scale: float = 1.0
var _part: PackedFloat32Array = PackedFloat32Array()
var _anim_time: float = 0.0
var _active_count: int = 0

func setup(p_planet: Planet, p_seed: int) -> void:
	planet = p_planet
	defs = DB.table("weather")
	if not (defs is Dictionary):
		defs = {}
	var w_v: Variant = planet.biome.get("weather", {})
	weights = {}
	if w_v is Dictionary and not (w_v as Dictionary).is_empty():
		weights = (w_v as Dictionary).duplicate()
	else:
		weights = {"clear": 1}
	rng.seed = TerrainGen.hash_int(p_seed, 0x77, 13)
	overlay = CanvasLayer.new()
	overlay.name = "WeatherOverlay"
	overlay.layer = 6
	add_child(overlay)
	canvas = OverlayCanvas.new()
	canvas.weather = self
	canvas.name = "WeatherCanvas"
	overlay.add_child(canvas)
	current_id = "clear"
	previous_id = "clear"
	intensity = 0.0
	_prev_intensity = 0.0
	fade = 1.0
	time_left = rng.randf_range(DURATION_MIN, DURATION_MAX)
	_wind_phase = rng.randf_range(0.0, TAU)
	_init_particles()

func _init_particles() -> void:
	_part.resize(MAX_PARTICLES * 4)
	for i in MAX_PARTICLES:
		_part[i * 4] = rng.randf()
		_part[i * 4 + 1] = rng.randf()
		_part[i * 4 + 2] = rng.randf_range(0.7, 1.35)
		_part[i * 4 + 3] = rng.randf_range(0.6, 1.4)

func definition(id: String) -> Dictionary:
	var d_v: Variant = defs.get(id, null)
	if d_v is Dictionary:
		return d_v
	var c_v: Variant = defs.get("clear", {})
	return c_v if c_v is Dictionary else {}

## Jumps straight to a weather state (used by events/tests). `seconds <= 0` picks a random
## duration in 40..120 s.
func force_weather(id: String, seconds: float = -1.0) -> void:
	if id != "clear" and not defs.has(id):
		return
	_prev_intensity = 0.0 if current_id == "clear" else intensity
	previous_id = current_id
	var prev_id := current_id
	current_id = id
	intensity = 0.0
	fade = 0.0
	time_left = seconds if seconds > 0.0 else rng.randf_range(DURATION_MIN, DURATION_MAX)
	if id != prev_id and id != "clear":
		var wdef := definition(id)
		Ev.emit("weather_changed", {
			"planet": planet, "id": id, "name": str(wdef.get("name", id)),
			"desc": str(wdef.get("desc", "")),
			"hull": wdef.get("hull", {}), "hazard": wdef.get("hazard", {}),
		})

func _next_weather() -> void:
	var keys: Array = weights.keys()
	var total := 0.0
	for k_v: Variant in keys:
		var k := str(k_v)
		if k != current_id or keys.size() == 1:
			total += maxf(float(weights[k_v]), 0.0)
	if total <= 0.0:
		total = 0.0
		for k_v: Variant in keys:
			total += maxf(float(weights[k_v]), 0.0)
	var roll := rng.randf() * total
	var pick: String = str(keys[0]) if not keys.is_empty() else "clear"
	for k_v: Variant in keys:
		var k := str(k_v)
		if k == current_id and keys.size() > 1:
			continue
		roll -= maxf(float(weights[k_v]), 0.0)
		if roll <= 0.0:
			pick = k
			break
	force_weather(pick)

func tick(delta: float) -> void:
	if delta <= 0.0:
		return
	var dt := delta * time_scale
	time_left -= dt
	if time_left <= 0.0:
		_next_weather()
	var target := 0.0 if current_id == "clear" else 1.0
	intensity = move_toward(intensity, target, dt / RAMP_SECONDS)
	fade = minf(1.0, fade + dt / FADE_SECONDS)
	if fade >= 1.0:
		previous_id = current_id
		_prev_intensity = 0.0
	var d := definition(current_id)
	var lt_v: Variant = d.get("lightning", {})
	if lt_v is Dictionary:
		var lt: Dictionary = lt_v
		var rate := float(lt.get("rate", 0.0)) * clampf(intensity, 0.0, 1.0)
		if rate > 0.0:
			_lightning_timer -= dt
			if _lightning_timer <= 0.0:
				_lightning_timer = rng.randf_range(0.5, 1.2) / maxf(rate, 0.05)
				_flash = 1.0
				_make_bolt()
				_on_lightning()
	if _flash > 0.0:
		var decay_f := 0.16
		var lt2_v: Variant = d.get("lightning", {})
		if lt2_v is Dictionary:
			decay_f = maxf(float((lt2_v as Dictionary).get("flash", 0.16)), 0.04)
		_flash = maxf(0.0, _flash - dt / decay_f)
	if _bolt_life > 0.0:
		_bolt_life = maxf(0.0, _bolt_life - dt)
	_wind_phase += dt * 0.35
	_anim_time += dt

func _make_bolt() -> void:
	_bolt_pts = PackedVector2Array()
	var x := rng.randf_range(0.15, 0.85)
	var y := 0.0
	_bolt_pts.append(Vector2(x, 0.0))
	while y < rng.randf_range(0.45, 0.78):
		y += rng.randf_range(0.07, 0.14)
		x += rng.randf_range(-0.06, 0.06)
		_bolt_pts.append(Vector2(clampf(x, 0.05, 0.95), y))
	_bolt_life = 0.24

func _on_lightning() -> void:
	Ev.emit("weather_lightning", {"planet": planet, "id": current_id})
	var center := planet.center if planet != null else Vector2.ZERO
	if is_instance_valid(Game.camera):
		center = Game.camera.get_screen_center_position()
	if is_instance_valid(Game.fx) and Game.fx.is_inside_tree() and Game.fx.has_method("flash"):
		var p := Vector2(center.x + rng.randf_range(-500.0, 500.0), center.y - 240.0)
		Game.fx.flash(p, 1500.0, Color(0.8, 0.86, 1.0), 1.8, 0.25)
	if has_node("/root/Sfx"):
		Sfx.play("explode_l", 0.4, 0.55)

# --- queries used by Planet -----------------------------------------------------------------

func visibility_tint() -> Color:
	var k := clampf(intensity, 0.0, 1.0)
	if current_id == "clear" or k <= 0.001:
		return Color(1.0, 1.0, 1.0)
	var d := definition(current_id)
	var vis_v: Variant = d.get("visibility", {})
	if not (vis_v is Dictionary):
		return Color(1.0, 1.0, 1.0)
	var tv: Variant = (vis_v as Dictionary).get("tint", [1.0, 1.0, 1.0])
	if not (tv is Array) or (tv as Array).size() < 3:
		return Color(1.0, 1.0, 1.0)
	var tint_col := Color(float(tv[0]), float(tv[1]), float(tv[2]))
	return Color(1.0, 1.0, 1.0).lerp(tint_col, k)

func hazard_info() -> Dictionary:
	var out := {"type": "none", "intensity": 0.0, "boost": {}}
	if current_id == "clear" or intensity <= 0.02:
		return out
	var d := definition(current_id)
	var k := clampf(intensity, 0.0, 1.0)
	var hz_v: Variant = d.get("hazard", {})
	if hz_v is Dictionary:
		var hz: Dictionary = hz_v
		out["type"] = str(hz.get("type", "none"))
		out["intensity"] = float(hz.get("intensity", 0.0)) * k
	var boost := {}
	var b_v: Variant = d.get("boost", {})
	if b_v is Dictionary:
		for bk_v: Variant in (b_v as Dictionary):
			boost[str(bk_v)] = float((b_v as Dictionary)[bk_v]) * k
	out["boost"] = boost
	return out

func wind_fraction() -> float:
	if intensity <= 0.02:
		return 0.0
	var d := definition(current_id)
	var w_v: Variant = d.get("wind", [0.0, 0.0])
	if not (w_v is Array) or (w_v as Array).size() < 2:
		return 0.0
	return lerpf(float((w_v as Array)[0]), float((w_v as Array)[1]), clampf(intensity, 0.0, 1.0))

func wind_dir() -> Vector2:
	return Vector2(cos(_wind_phase), sin(_wind_phase * 0.63) * 0.45).normalized()

func hull_damage() -> Dictionary:
	if intensity <= 0.6:
		return {}
	var d := definition(current_id)
	var h_v: Variant = d.get("hull", {})
	if not (h_v is Dictionary):
		return {}
	var h: Dictionary = h_v
	var dps := float(h.get("dps", 0.0))
	if dps <= 0.0:
		return {}
	return {"dps": dps, "type": str(h.get("type", "thermal"))}

func flash_amount() -> float:
	return _flash

func _slant(d: Dictionary) -> Vector2:
	var s_v: Variant = d.get("slant", [0.0, 1.0])
	if not (s_v is Array) or (s_v as Array).size() < 2:
		return Vector2(0.0, 1.0)
	var v := Vector2(float((s_v as Array)[0]), float((s_v as Array)[1]))
	if v.length_squared() < 1e-6:
		return Vector2(0.0, 1.0)
	return v.normalized()

# --- overlay --------------------------------------------------------------------------------

func process_overlay(delta: float) -> void:
	if planet == null or not is_instance_valid(planet) or overlay == null or canvas == null:
		return
	var show := planet.view_mode == "surface" and planet.camera_in_range and (intensity > 0.01 or (_prev_intensity * (1.0 - fade)) > 0.01)
	if overlay.visible != show:
		overlay.visible = show
	if not show:
		return
	_particle_scale = clampf(float(Settings.get_value("particles")), 0.0, 1.5)
	_anim_time += delta
	var vp := canvas.get_viewport_rect().size
	if vp.x < 4.0 or vp.y < 4.0:
		return
	var d := definition(current_id)
	_step_particles(d, delta, vp)
	canvas.queue_redraw()

func _step_particles(d: Dictionary, delta: float, vp: Vector2) -> void:
	var kind := str(d.get("kind", "none"))
	if kind == "none" or kind == "fog" or kind == "heat" or kind == "shimmer" or kind == "lightning":
		return
	var speed := float(d.get("speed", 400.0))
	if speed <= 0.0:
		return
	var dir := _slant(d)
	var density := float(d.get("density", 0.5)) * _particle_scale * clampf(intensity, 0.0, 1.0)
	var count := clampi(int(float(MAX_PARTICLES) * density), 0, MAX_PARTICLES)
	if kind == "snow":
		for i in count:
			var b := i * 4
			var sp := _part[b + 2] * speed * 0.08
			_part[b] = fposmod(_part[b] + (dir.x * sp + sin(_anim_time * 1.3 + _part[b + 3] * 9.0) * 0.035) * delta / vp.x, 1.0)
			_part[b + 1] = fposmod(_part[b + 1] + (dir.y * sp + absf(cos(_anim_time * 0.9 + _part[b + 3] * 5.0)) * 0.02) * delta / vp.y, 1.0)
		return
	for i in count:
		var b := i * 4
		var sp := float(_part[b + 2]) * speed
		_part[b] = fposmod(_part[b] + dir.x * sp * delta / vp.x, 1.0)
		_part[b + 1] = fposmod(_part[b + 1] + dir.y * sp * delta / vp.y, 1.0)

func paint_overlay(c: Node2D) -> void:
	var vp := c.get_viewport_rect().size
	if vp.x < 4.0 or vp.y < 4.0:
		return
	if intensity > 0.01:
		_paint_kind(c, definition(current_id), intensity, vp)
	if fade < 1.0 and _prev_intensity > 0.01 and previous_id != current_id:
		_paint_kind(c, definition(previous_id), _prev_intensity * (1.0 - fade), vp)
	if _flash > 0.0:
		c.draw_rect(Rect2(Vector2.ZERO, vp), Color(0.84, 0.9, 1.0, 0.4 * _flash))
		if _bolt_life > 0.0 and _bolt_pts.size() >= 2:
			var pts := PackedVector2Array()
			for p: Vector2 in _bolt_pts:
				pts.append(Vector2(p.x * vp.x, p.y * vp.y))
			c.draw_polyline(pts, Color(0.86, 0.92, 1.0, 0.85 * _flash), 3.0)
			c.draw_polyline(pts, Color(1.0, 1.0, 1.0, 0.95 * _flash), 1.2)

func _paint_kind(c: Node2D, d: Dictionary, amount: float, vp: Vector2) -> void:
	if amount <= 0.01:
		return
	var kind := str(d.get("kind", "none"))
	if kind == "none":
		return
	var k := clampf(amount, 0.0, 1.15)
	var col_v: Variant = d.get("color", [1.0, 1.0, 1.0])
	var col := Color(1.0, 1.0, 1.0)
	if col_v is Array and (col_v as Array).size() >= 3:
		col = Color(float((col_v as Array)[0]), float((col_v as Array)[1]), float((col_v as Array)[2]))
	# screen-space visibility tint
	var vis_v: Variant = d.get("visibility", {})
	if vis_v is Dictionary:
		var vis: Dictionary = vis_v
		var va := float(vis.get("alpha", 0.0)) * clampf(k, 0.0, 1.0)
		if va > 0.002:
			var tv: Variant = vis.get("tint", [1.0, 1.0, 1.0])
			var tc := Color(1.0, 1.0, 1.0)
			if tv is Array and (tv as Array).size() >= 3:
				tc = Color(float((tv as Array)[0]), float((tv as Array)[1]), float((tv as Array)[2]))
			c.draw_rect(Rect2(Vector2.ZERO, vp), Color(tc.r, tc.g, tc.b, va))
	var density := float(d.get("density", 0.5)) * _particle_scale * clampf(k, 0.0, 1.0)
	var count := clampi(int(float(MAX_PARTICLES) * density), 0, MAX_PARTICLES)
	var speed := float(d.get("speed", 400.0))
	var dir := _slant(d)
	match kind:
		"rain":
			var slant_len := speed * 0.05
			var lpts := PackedVector2Array()
			lpts.resize(count * 2)
			for i in count:
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y)
				var ln := slant_len * float(_part[b + 3])
				lpts[i * 2] = pos
				lpts[i * 2 + 1] = pos + dir * ln
			if not lpts.is_empty():
				c.draw_multiline(lpts, Color(col.r, col.g, col.b, 0.68 * k), 1.8)
		"acid":
			var slant_len2 := speed * 0.04
			var lpts2 := PackedVector2Array()
			lpts2.resize(count * 2)
			for i in count:
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y)
				var ln := slant_len2 * float(_part[b + 3])
				lpts2[i * 2] = pos
				lpts2[i * 2 + 1] = pos + dir * ln
			if not lpts2.is_empty():
				c.draw_multiline(lpts2, Color(col.r, col.g, col.b, 0.62 * k), 1.6)
			var drop_col := Color(0.92, 1.0, 0.65, 0.55 * k)
			for i in count:
				c.draw_circle(lpts2[i * 2 + 1], 1.2, drop_col)
		"sand":
			var lpts3 := PackedVector2Array()
			lpts3.resize(count * 2)
			for i in count:
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y)
				var ln := speed * 0.05 * float(_part[b + 3])
				lpts3[i * 2] = pos
				lpts3[i * 2 + 1] = pos + dir * ln
			if not lpts3.is_empty():
				c.draw_multiline(lpts3, Color(col.r, col.g, col.b, 0.48 * k), 2.0)
			var puff_col := Color(col.r, col.g * 0.85, col.b * 0.7, 0.08 * k)
			for i in range(0, count, 8):
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y)
				c.draw_circle(pos + Vector2(0.0, sin(_anim_time + i) * 14.0), 9.0 + float(_part[b + 3]) * 5.0, puff_col)
		"snow":
			var snow_col := Color(0.74, 0.86, 1.0, 0.62 * k)
			var lpts4 := PackedVector2Array()
			lpts4.resize(count * 2)
			for i in count:
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y)
				var ln := 6.0 + float(_part[b + 3]) * 14.0
				lpts4[i * 2] = pos - dir * ln
				lpts4[i * 2 + 1] = pos
			if not lpts4.is_empty():
				c.draw_multiline(lpts4, snow_col, 1.4)
			var flake_col := Color(0.97, 0.99, 1.0, 0.88 * k)
			var halo_col := Color(col.r, col.g, col.b, 0.13 * k)
			for i in count:
				var b := i * 4
				var pos := lpts4[i * 2 + 1]
				var r := 1.4 + float(_part[b + 3]) * 2.0
				c.draw_circle(pos, r, flake_col)
				if i & 9 == 0:
					c.draw_circle(pos, r * 2.8, halo_col)
		"ash":
			for i in count:
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y)
				var fl := 0.55 + 0.35 * sin(_anim_time * 2.0 + float(b))
				var r := 1.0 + float(_part[b + 3]) * 1.6
				var cc2 := col
				if i % 9 == 0:
					cc2 = col.lerp(Color(1.0, 0.55, 0.2), 0.8)
					r += 0.8
				c.draw_circle(pos, r, Color(cc2.r, cc2.g, cc2.b, 0.62 * k * fl))
		"spores":
			for i in count:
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y + sin(_anim_time * 0.8 + float(b)) * 10.0)
				var pul := 0.55 + 0.4 * sin(_anim_time * 2.2 + float(b) * 0.7)
				var r := 1.4 + float(_part[b + 3]) * 1.8
				c.draw_circle(pos, r * 2.8, Color(col.r, col.g, col.b, 0.1 * k * pul))
				c.draw_circle(pos, r, Color(col.r, col.g * 1.05, col.b, 0.7 * k * pul))
		"fog":
			var bands := 6
			for i in bands:
				var fi := float(i)
				var y := fposmod(fi / float(bands) + _anim_time * 0.013 * (0.6 + 0.4 * sin(fi * 2.1)), 1.0) * vp.y
				var drift := fposmod(fi * 0.37 + _anim_time * 0.02, 1.6) - 0.3
				c.draw_rect(Rect2(drift * vp.x, y, vp.x * 0.9, vp.y * 0.13), Color(col.r, col.g, col.b, 0.08 * k))
				c.draw_circle(Vector2(fposmod(fi * 0.29 + _anim_time * 0.018, 1.0) * vp.x, y + vp.y * 0.05), vp.y * 0.12, Color(col.r, col.g, col.b, 0.07 * k))
				c.draw_circle(Vector2(fposmod(fi * 0.53 + 0.4 - _anim_time * 0.012, 1.0) * vp.x, y + vp.y * 0.07), vp.y * 0.09, Color(col.r, col.g, col.b, 0.06 * k))
		"heat", "shimmer":
			var rows := 9
			var hue := col if kind == "heat" else Color(0.75, 0.88, 1.0)
			for i in rows:
				var fi := float(i)
				var base_y := (fi + 0.35) / float(rows) * vp.y
				var pts := PackedVector2Array()
				var segs := 28
				for s in segs + 1:
					var fx := float(s) / float(segs)
					var wy := sin(fx * TAU * (1.4 + fi * 0.17) + _anim_time * (1.6 + fi * 0.11) + fi) * (7.0 + fi * 1.2)
					pts.append(Vector2(fx * vp.x, base_y + wy + sin(_anim_time * 0.4 + fi) * 12.0))
				c.draw_polyline(pts, Color(hue.r, hue.g, hue.b, (0.16 if kind == "heat" else 0.12) * k), 2.2)
		"lightning":
			for i in count:
				var b := i * 4
				var pos := Vector2(_part[b] * vp.x, _part[b + 1] * vp.y)
				c.draw_line(pos, pos + Vector2(-3.0, 22.0), Color(col.r, col.g, col.b, 0.35 * k), 1.0)
			# dark charge clouds drifting over the top
			for i in 5:
				var cx := fposmod(float(i) * 0.27 + _anim_time * 0.012, 1.3) * vp.x
				c.draw_circle(Vector2(cx, vp.y * 0.08 + sin(float(i) * 1.7) * 20.0), vp.x * 0.11, Color(0.1, 0.12, 0.2, 0.22 * k))
