class_name CameraRig
extends Camera2D
## World camera inside Game.world_viewport. Follows a target from _process using the target's
## render-interpolated transform (never sets simulated transforms, never rotates).
##
## Physics interpolation note (Godot 4.8): Node2D has no get_global_transform_interpolated() (the
## engine interpolates 2D canvas items in the renderer), so this rig samples the target's global
## transform each physics tick and interpolates between the last two samples with
## Engine.get_physics_interpolation_fraction() in _process. If the engine ever exposes
## get_global_transform_interpolated() on the target, it is used directly.
##
## Zoom is chosen from the target's radius and the player mode, smoothed; the mouse wheel nudges
## it within limits. Trauma-based screen shake is applied through `offset`, so the camera is always
## exactly centred again once the trauma has decayed (~0.6 s).

## 2.5D oblique projection: when Settings.view_25d is on the world is foreshortened vertically
## (like a top-down camera tilted toward the player) instead of straight overhead. Mouse/world
## conversions already use the non-uniform camera zoom component-wise.
const TILT_Y_25D := 0.78
const PILOT_ZOOM_SMALL := 1.00      # small ship in pilot mode (was 0.75; tiny on 1600x900)
const PILOT_ZOOM_HUGE := 0.40       # huge ship in pilot mode
const ON_FOOT_ZOOM := 3.20          # on foot inside a vessel (was 2.6; starter interior read small)
const SURFACE_ZOOM := 3.2           # on foot outside on a planet surface
const EVA_ZOOM := 1.35              # zero-g spacewalk: ship + character both visible
const SMALL_RADIUS := 120.0         # world px: half-diagonal of a small ship
const HUGE_RADIUS := 900.0          # world px: half-diagonal of a huge ship
const ZOOM_MIN := 0.20
const ZOOM_MAX := 3.60
## On foot INSIDE a vessel the camera can zoom in much further to inspect doors, bunks, medbeds,
## consoles and crew. Dynamic zoom also eases in while standing still and widens a little while
## walking, so details are readable at rest and navigation stays comfortable in motion.
const ZOOM_MAX_INTERIOR := 9.00
const INTERIOR_ZOOM_REST := 1.16    # standing still: 3.2 * 1.16 = 3.71x close-up
const INTERIOR_ZOOM_MOVE := 0.88    # walking: slightly wider to see the room layout
const INTERIOR_IDLE_DELAY := 0.45   # seconds standing still before the close-up eases in
const INTERIOR_ZOOM_SMOOTH := 2.6
const ZOOM_SMOOTH := 4.5            # exponential rate, 1/s
const ZOOM_STEP := 1.12             # wheel nudge multiplier
const ZOOM_STEP_INTERIOR := 1.18    # wheel nudge multiplier on foot inside a vessel
const ZOOM_BIAS_MIN := 0.55
const ZOOM_BIAS_MAX := 1.80
const ZOOM_BIAS_INTERIOR_MIN := 0.55
const ZOOM_BIAS_INTERIOR_MAX := 2.80  # 3.2 * 2.8 = ~9.0x max interior close-up

const LOOKAHEAD_TIME := 0.26        # seconds of velocity projected ahead
const LOOKAHEAD_MAX := 150.0        # world px
const LOOKAHEAD_SMOOTH := 3.5       # exponential rate, 1/s

const TRAUMA_DECAY := 1.0 / 0.6     # full trauma fades out in ~0.6 s
const MAX_SHAKE_OFFSET := 34.0      # world px at full trauma
const NOISE_SPEED := 26.0
const NOISE_FREQ := 0.9

## Contextual zoom goal set by the player (0 = no context, use the ship-size base zoom).
## In atmosphere the player asks for ~1.15-1.27; deep space resets it to 0.
var zoom_context: float = 0.0

var _target: Node2D = null
var _radius: float = SMALL_RADIUS
var _has_target: bool = false
var _zoom_bias: float = 1.0
var _zoom_bias_interior: float = 1.0
var _interior_dyn: float = 1.0
var _interior_idle: float = 0.0
var _zoom_current: float = PILOT_ZOOM_SMALL
var _lookahead: Vector2 = Vector2.ZERO
var _last_focus: Vector2 = Vector2.ZERO
var _last_focus_valid: bool = false
var _prev_xf: Transform2D = Transform2D.IDENTITY
var _curr_xf: Transform2D = Transform2D.IDENTITY
var _has_xf: bool = false
var _trauma: float = 0.0
var _shake_time: float = 0.0
var _noise: FastNoiseLite = null

func _init() -> void:
	# Drive the camera from _process (idle) every rendered frame; keep it out of physics
	# interpolation so Camera2D does not force itself into physics process mode.
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	process_callback = Camera2D.CAMERA2D_PROCESS_IDLE
	anchor_mode = Camera2D.ANCHOR_MODE_DRAG_CENTER
	process_priority = -100

func _ready() -> void:
	enabled = true
	rotation = 0.0
	ignore_rotation = true
	position_smoothing_enabled = false
	offset = Vector2.ZERO
	_zoom_current = clampf(_zoom_current, ZOOM_MIN, ZOOM_MAX)
	zoom = _zoom_vec(_zoom_current)
	_noise = FastNoiseLite.new()
	_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
	_noise.seed = 0x51A4E
	_noise.frequency = NOISE_FREQ
	make_current()

# --- target / zoom --------------------------------------------------------------------------

## Sets the node to follow. `radius` is the target's visual half-diagonal in world px; pass a
## negative value to derive it from a vessel's bounds automatically.
func set_target(node: Node2D, radius: float = -1.0) -> void:
	if _target != null and is_instance_valid(_target):
		if _target.tree_exiting.is_connected(_on_target_tree_exiting):
			_target.tree_exiting.disconnect(_on_target_tree_exiting)
	var had := _has_target
	_target = node
	_has_target = node != null and is_instance_valid(node)
	_lookahead = Vector2.ZERO
	_last_focus_valid = false
	_has_xf = false
	if not _has_target:
		_target = null
		return
	_target.tree_exiting.connect(_on_target_tree_exiting)
	if radius >= 0.0:
		_radius = radius
	else:
		_radius = _radius_of(_target)
	if _target.is_inside_tree():
		_prev_xf = _target.global_transform
		_curr_xf = _prev_xf
		_has_xf = true
	if not had:
		_zoom_current = _goal_zoom()
		zoom = _zoom_vec(_zoom_current)
		_position_on_target_now()

func get_target() -> Node2D:
	return _target

## Sets the contextual zoom goal (absolute zoom; pass <= 0 to fall back to the ship-size base
## zoom). The rig smooths toward it like any other goal; the wheel nudge still multiplies it.
func set_zoom_goal(zoom: float) -> void:
	zoom_context = zoom if zoom > 0.0 else 0.0

## Current zoom goal including the wheel nudge (clamped).
func zoom_goal() -> float:
	return _goal_zoom()

func radius() -> float:
	return _radius

## View centre for the frame that is about to be rendered (camera never rotates).
func view_center() -> Vector2:
	return global_position + offset

## True when the camera follows the player on foot inside a vessel interior.
func is_interior_view() -> bool:
	if Game.player_mode != C.PM_ON_FOOT:
		return false
	if not _has_target or _target == null or not is_instance_valid(_target):
		return false
	if not (_target is Character):
		return false
	var ch := _target as Character
	return ch.vessel != null and is_instance_valid(ch.vessel)

## True when the camera follows the player on a zero-g spacewalk outside their vessel.
func is_eva_view() -> bool:
	if Game.player_mode != C.PM_ON_FOOT:
		return false
	if not _has_target or _target == null or not is_instance_valid(_target):
		return false
	if not (_target is Character) or (_target as Character).vessel != null:
		return false
	var pv: Variant = Game.player
	if pv == null or not is_instance_valid(pv) or not (pv is Player):
		return false
	var of_v: Variant = (pv as Player).get("onfoot")
	if of_v is OnFootPlayer and is_instance_valid(of_v):
		return (of_v as OnFootPlayer).is_eva_outside()
	return false

## Mouse wheel nudge: dir > 0 zooms in, dir < 0 zooms out.
func nudge_zoom(dir: int) -> void:
	if is_interior_view():
		if dir > 0:
			_zoom_bias_interior = clampf(_zoom_bias_interior * ZOOM_STEP_INTERIOR, ZOOM_BIAS_INTERIOR_MIN, ZOOM_BIAS_INTERIOR_MAX)
		elif dir < 0:
			_zoom_bias_interior = clampf(_zoom_bias_interior / ZOOM_STEP_INTERIOR, ZOOM_BIAS_INTERIOR_MIN, ZOOM_BIAS_INTERIOR_MAX)
		return
	if dir > 0:
		_zoom_bias = clampf(_zoom_bias * ZOOM_STEP, ZOOM_BIAS_MIN, ZOOM_BIAS_MAX)
	elif dir < 0:
		_zoom_bias = clampf(_zoom_bias / ZOOM_STEP, ZOOM_BIAS_MIN, ZOOM_BIAS_MAX)

func reset_zoom_nudge() -> void:
	_zoom_bias = 1.0
	_zoom_bias_interior = 1.0

func _radius_of(node: Node2D) -> float:
	if node is Vessel:
		var v := node as Vessel
		if v.design != null:
			var bounds: Rect2i = v.design.bounds()
			if bounds.size.x > 0 and bounds.size.y > 0:
				var w := float(bounds.size.x * C.PART)
				var h := float(bounds.size.y * C.PART)
				return 0.5 * sqrt(w * w + h * h)
	return SMALL_RADIUS

func _base_zoom() -> float:
	var mode: int = Game.player_mode
	if mode == C.PM_ON_FOOT:
		if _target is Character and (_target as Character).vessel == null:
			if is_eva_view():
				return EVA_ZOOM
			return SURFACE_ZOOM
		return ON_FOOT_ZOOM
	if zoom_context > 0.0:
		return zoom_context
	var t := clampf((_radius - SMALL_RADIUS) / (HUGE_RADIUS - SMALL_RADIUS), 0.0, 1.0)
	return lerpf(PILOT_ZOOM_SMALL, PILOT_ZOOM_HUGE, t)

func _goal_zoom() -> float:
	if is_interior_view():
		return clampf(ON_FOOT_ZOOM * _zoom_bias_interior * _interior_dyn, ZOOM_MIN, ZOOM_MAX_INTERIOR)
	return clampf(_base_zoom() * _zoom_bias, ZOOM_MIN, ZOOM_MAX)

# --- shake ----------------------------------------------------------------------------------

## Adds trauma (0..1); shake magnitude scales with trauma squared.
func add_trauma(amount: float) -> void:
	if amount <= 0.0:
		return
	_trauma = clampf(_trauma + amount, 0.0, 1.0)

func trauma() -> float:
	return _trauma

func shake_offset_level() -> float:
	var scale := clampf(float(Settings.get_value("screen_shake")), 0.0, 2.0)
	return _trauma * _trauma * MAX_SHAKE_OFFSET * scale

# --- physics sampling / frame update --------------------------------------------------------

func _physics_process(_delta: float) -> void:
	if not _has_target or _target == null or not is_instance_valid(_target):
		return
	if not _target.is_inside_tree():
		return
	if _has_xf:
		_prev_xf = _curr_xf
	else:
		_prev_xf = _target.global_transform
		_has_xf = true
	_curr_xf = _target.global_transform

func _process(delta: float) -> void:
	if delta > 0.0:
		_follow(delta)
		_update_zoom(delta)
		_update_shake(delta)
	rotation = 0.0

func _on_target_tree_exiting() -> void:
	# The followed node is leaving the tree (freed, or briefly reparented across a dock door);
	# stop following it and drop the connection so the same node can be followed again later.
	if _target != null and is_instance_valid(_target) and _target.tree_exiting.is_connected(_on_target_tree_exiting):
		_target.tree_exiting.disconnect(_on_target_tree_exiting)
	_target = null
	_has_target = false
	_lookahead = Vector2.ZERO
	_last_focus_valid = false
	_has_xf = false

## Render-interpolated global transform of the target for this frame.
func _interpolated_xf() -> Transform2D:
	if _target.has_method("get_global_transform_interpolated"):
		var v: Variant = _target.call("get_global_transform_interpolated")
		if v is Transform2D:
			return v as Transform2D
	if _has_xf:
		var f := clampf(Engine.get_physics_interpolation_fraction(), 0.0, 1.0)
		return _prev_xf.interpolate_with(_curr_xf, f)
	if _target.is_inside_tree():
		return _target.global_transform
	return Transform2D.IDENTITY

func _focus_from_xf(xf: Transform2D) -> Vector2:
	if _target is Vessel:
		var v := _target as Vessel
		var com_v: Variant = v.stats.get("com", null)
		if com_v is Vector2:
			return xf * (com_v as Vector2)
	return xf.origin

func _position_on_target_now() -> void:
	if not _has_target or _target == null or not is_instance_valid(_target):
		return
	var focus := _focus_from_xf(_interpolated_xf())
	_last_focus = focus
	_last_focus_valid = true
	global_position = focus

func _target_velocity(focus: Vector2, delta: float) -> Vector2:
	if _target is RigidBody2D:
		return (_target as RigidBody2D).linear_velocity
	if _last_focus_valid and delta > 0.0:
		return ((focus - _last_focus) / delta).limit_length(3000.0)
	return Vector2.ZERO

func _follow(delta: float) -> void:
	if not _has_target or _target == null or not is_instance_valid(_target) or not _target.is_inside_tree():
		_has_target = false
		_target = null
		_lookahead = Vector2.ZERO
		_last_focus_valid = false
		_has_xf = false
		return
	var focus := _focus_from_xf(_interpolated_xf())
	var vel := _target_velocity(focus, delta)
	_last_focus = focus
	_last_focus_valid = true
	# Slight velocity lookahead so the ship sits a little behind its direction of travel.
	var goal := (vel * LOOKAHEAD_TIME).limit_length(LOOKAHEAD_MAX)
	_lookahead = _lookahead.lerp(goal, 1.0 - exp(-LOOKAHEAD_SMOOTH * delta))
	global_position = focus + _lookahead

func _update_zoom(delta: float) -> void:
	if not _has_target:
		return
	var interior := is_interior_view()
	if interior:
		# Dynamic zoom: ease in for a close look while standing still, ease back out while walking.
		var sp := 0.0
		if _target is Character:
			sp = (_target as Character).vel.length()
		if sp > 8.0:
			_interior_idle = 0.0
		else:
			_interior_idle += delta
		var dyn_goal := 1.0
		if sp > 8.0:
			dyn_goal = INTERIOR_ZOOM_MOVE
		elif _interior_idle >= INTERIOR_IDLE_DELAY:
			dyn_goal = INTERIOR_ZOOM_REST
		_interior_dyn = lerpf(_interior_dyn, dyn_goal, 1.0 - exp(-INTERIOR_ZOOM_SMOOTH * delta))
	else:
		_interior_dyn = 1.0
		_interior_idle = 0.0
	var goal := _goal_zoom()
	_zoom_current = lerpf(_zoom_current, goal, 1.0 - exp(-ZOOM_SMOOTH * delta))
	_zoom_current = clampf(_zoom_current, ZOOM_MIN, ZOOM_MAX_INTERIOR if interior else ZOOM_MAX)
	zoom = _zoom_vec(_zoom_current)

## Vertical foreshortening factor for the current view mode (1.0 = straight overhead top-down,
## TILT_Y_25D = angled 2.5D oblique view). Read from Settings.view_25d so the toggle is live.
static func tilt_y() -> float:
	if Settings != null:
		var d25: Variant = Settings.get_value("view_25d")
		if d25 != null and not bool(d25):
			return 1.0
	return TILT_Y_25D

## Tilt used for the current view mode: angled 2.5D oblique while piloting in space/flight, but
## straight top-down uniform zoom on foot (interior, EVA, surface) so rooms, tiles and characters
## stay square and the walking camera reads cleanly.
func _view_tilt_y() -> float:
	if Game.player_mode == C.PM_ON_FOOT:
		return 1.0
	return tilt_y()

## Camera2D zoom vector for a scalar zoom level, including the 2.5D vertical tilt (pilot only).
func _zoom_vec(z: float) -> Vector2:
	return Vector2(z, z * _view_tilt_y())

func _update_shake(delta: float) -> void:
	if _trauma > 0.0:
		_trauma = maxf(0.0, _trauma - TRAUMA_DECAY * delta)
		_shake_time += delta
	if _trauma <= 0.0:
		offset = Vector2.ZERO
		return
	var mag := shake_offset_level()
	if mag <= 0.001:
		offset = Vector2.ZERO
		return
	if _noise == null:
		_noise = FastNoiseLite.new()
		_noise.noise_type = FastNoiseLite.TYPE_SIMPLEX_SMOOTH
		_noise.seed = 0x51A4E
		_noise.frequency = NOISE_FREQ
	var t := _shake_time * NOISE_SPEED
	var nx := _noise.get_noise_2d(t, 0.0)
	var ny := _noise.get_noise_2d(t, 137.0)
	offset = Vector2(nx, ny) * mag
