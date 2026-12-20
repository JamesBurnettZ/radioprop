class_name Flyer
extends Node3D
## A camera that flies low over the land. Nobody on the map is moved.
##   Tour: back and forth between the ends of a link, forever, 15 ft up.
##   Free: W A S D. It holds the elevation it started from, and only rises where
##   the ground is in the way.

signal changed  ## Started, stopped, or switched between tour and free.

const CLEARANCE_M := 6.0     ## Height kept above ground that is in the way.
const TOUR_HEIGHT_M := 15.0 * Units.METERS_PER_FOOT
const LEAST_M := 3.0         ## Never closer to the ground than this.
const COMFORT := 6.0         ## Up and down acceleration aimed for, m/s2.
const LAG_S := 0.4           ## How softly the height follows.
const TOUR_S := 90.0         ## Time for one crossing at the usual speed.
const TOUR_SPEED := 60.0     ## m/s, the most a tour starts at. Faster gets bumpy this low.
const FREE_SPEED := 45.0     ## m/s, about 100 mph.
const TURN_SPEED := 1.6      ## Radians per second at the ends.

var terrain: Terrain
var camera := Camera3D.new()
var active := false
var title := ""              ## Such as "A - D", for a tour.
var hold_m := 0.0            ## The elevation to keep in free flight.
var speed := FREE_SPEED      ## m/s, set with + and - or the mouse wheel.
var velocity := Vector2.ZERO ## World x, z.

var _stops := PackedVector3Array()  ## The antennas. Empty when flying free.
var _next := 1
var _step := 1
var _yaw := 0.0              ## Travel direction on a tour, else where the camera looks.
var _look := Vector2.ZERO    ## Extra turn from the mouse on a tour, and pitch.


func _ready() -> void:
	camera.near = 0.3
	camera.far = 200000.0
	camera.fov = 75.0
	add_child(camera)


func touring() -> bool:
	return not _stops.is_empty()


## Flies between these antennas and back.
func start_tour(stops: PackedVector3Array, name_of_link: String) -> void:
	var length := 0.0
	for k in range(1, stops.size()):
		length += _flat(stops[k]).distance_to(_flat(stops[k - 1]))
	_stops = stops
	_next = 1
	_step = 1
	title = name_of_link
	speed = clampf(length / TOUR_S, 15.0, TOUR_SPEED)
	_yaw = _toward(_flat(stops[1]) - _flat(stops[0]))
	_look = Vector2(0.0, -0.08)
	_begin(stops[0])


## yaw and pitch are in radians, like the camera's own.
func start_free(from: Vector3, yaw: float, pitch: float) -> void:
	_stops = PackedVector3Array()
	speed = FREE_SPEED
	_yaw = yaw
	_look = Vector2(0.0, pitch)
	_begin(from)


func stop() -> void:
	if not active:
		return
	active = false
	capture_mouse(false)
	changed.emit()


func capture_mouse(on: bool) -> void:
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if on else Input.MOUSE_MODE_VISIBLE


func ground_m() -> float:
	return terrain.data.get_height(camera.position.x, camera.position.z)


## Compass bearing the camera looks at, in degrees.
func heading() -> float:
	return wrapf(-rad_to_deg(camera.rotation.y), 0.0, 360.0)


func _begin(from: Vector3) -> void:
	hold_m = from.y
	velocity = Vector2.ZERO
	active = true
	camera.position = from
	camera.position.y = follow_height(_flat(from)) if touring() else maxf(hold_m, ground_m() + LEAST_M)
	camera.rotation = Vector3(_look.y, _yaw + _look.x, 0.0)
	camera.make_current()
	capture_mouse(true)
	changed.emit()


func _unhandled_input(event: InputEvent) -> void:
	if not active:
		return
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		_look.x = wrapf(_look.x - event.relative.x * FirstPersonController.LOOK_SPEED, -PI, PI)
		_look.y = clampf(_look.y - event.relative.y * FirstPersonController.LOOK_SPEED, -1.5, 1.5)
	elif event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			_change_speed(1.2)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_change_speed(1.0 / 1.2)
		elif event.button_index == MOUSE_BUTTON_LEFT:
			capture_mouse(true)
	elif event is InputEventPanGesture:  # two fingers on a Mac trackpad, like the wheel
		_change_speed(pow(1.2, clampf(-event.delta.y, -3.0, 3.0)))
	elif event is InputEventMagnifyGesture and event.factor > 0.0:
		_change_speed(event.factor)
	elif event is InputEventKey and event.pressed and event.keycode in [KEY_EQUAL, KEY_PLUS, KEY_KP_ADD]:
		_change_speed(1.1)  # repeats while held
	elif event is InputEventKey and event.pressed and event.keycode in [KEY_MINUS, KEY_UNDERSCORE, KEY_KP_SUBTRACT]:
		_change_speed(1.0 / 1.1)
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_TAB:
		capture_mouse(Input.mouse_mode != Input.MOUSE_MODE_CAPTURED)
		get_viewport().set_input_as_handled()


func _change_speed(factor: float) -> void:
	speed = clampf(speed * factor, 4.0, 450.0)


func _process(delta: float) -> void:
	if not active or terrain == null or terrain.data == null:
		return
	var keys := Vector2(float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
			float(Input.is_physical_key_pressed(KEY_W)) - float(Input.is_physical_key_pressed(KEY_S)))
	advance(minf(delta, 0.1), keys.limit_length())


## One moment of flight. keys: x = right, y = forward.
func advance(delta: float, keys: Vector2) -> void:
	if touring() and keys != Vector2.ZERO:  # the user takes over, right here
		_stops = PackedVector3Array()
		hold_m = camera.position.y
		_yaw += _look.x
		_look.x = 0.0
		changed.emit()
	if touring():
		_follow_tour(delta)
	else:
		var want := keys.rotated(_yaw + _look.x) * speed
		velocity = velocity.lerp(Vector2(want.x, -want.y), 1.0 - exp(-delta / 0.35))
		if velocity.length() < 0.5:
			velocity = Vector2.ZERO
	var half := terrain.data.size_m() * 0.5 - Vector2.ONE * 2.0
	var here := Vector2(camera.position.x, camera.position.z)
	var there := (here + velocity * delta).clamp(-half, half)
	var y: float
	if touring():
		y = follow_height(there)
	else:  # aim a little ahead, to make up for following softly
		y = lerpf(camera.position.y, glide_height(there + velocity * LAG_S, velocity), 1.0 - exp(-delta / LAG_S))
	camera.position = Vector3(there.x, maxf(y, terrain.data.get_height(there.x, there.y) + LEAST_M), there.y)
	camera.rotation = Vector3(_look.y, _yaw + _look.x, 0.0)


func _follow_tour(delta: float) -> void:
	var here := Vector2(camera.position.x, camera.position.z)
	var to := _flat(_stops[_next]) - here
	if to.length() < 1.0:  # arrived: carry on, or turn round at the last stop
		if _next + _step < 0 or _next + _step >= _stops.size():
			_step = -_step
		_next += _step
		to = _flat(_stops[_next]) - here
	var target := _toward(to)
	_yaw = rotate_toward(_yaw, target, TURN_SPEED * delta)
	var lined_up := absf(angle_difference(_yaw, target)) < 0.05
	var pull := speed / 3.0  # three seconds to get up to speed or stop
	var want := minf(speed, sqrt(2.0 * pull * to.length())) if lined_up else 0.0
	var now := minf(move_toward(velocity.length(), want, pull * delta), want)
	velocity = to.normalized() * minf(now, to.length() / delta)


## The height to fly at on a tour: TOUR_HEIGHT_M over the ground. Averaged over
## a fraction of a second of flight, to take the jolts out of the bumps.
func follow_height(at: Vector2) -> float:
	var back := clampi(_next - _step, 0, _stops.size() - 1)
	var along := (_flat(_stops[_next]) - _flat(_stops[back])).normalized() * clampf(speed * 0.4, 10.0, 25.0)
	var total := 0.0
	var weights := 0.0
	for k in range(-6, 7):
		var p := at + along * (k / 6.0)
		if terrain.data.contains(p.x, p.y):
			var weight := 7.0 - absf(k)
			total += terrain.data.get_height(p.x, p.y) * weight
			weights += weight
	var ground := terrain.data.get_height(at.x, at.y)
	return maxf(total / weights if weights > 0.0 else ground, ground - TOUR_HEIGHT_M + LEAST_M) + TOUR_HEIGHT_M


## How far the ground here sticks up past the straight line between the two
## antennas (m). Negative when it is below. The curve of the earth counts.
func above_line_m() -> float:
	var a := _stops[clampi(_next - _step, 0, _stops.size() - 1)]
	var b := _stops[_next]
	var here := Vector2(camera.position.x, camera.position.z)
	var d1 := _flat(a).distance_to(here)
	var d2 := _flat(b).distance_to(here)
	var line := lerpf(a.y, b.y, d1 / maxf(d1 + d2, 0.01)) - Propagation.earth_bulge(d1, d2)
	return ground_m() - line


static func _flat(v: Vector3) -> Vector2:
	return Vector2(v.x, v.z)


## The height to fly at over a spot: the held elevation, or higher where the
## ground needs it. Each piece of ground along the way pushes up a rounded
## hump, wider at higher speed, so the climb starts early. Averaging over the
## second before and after rounds off the dips between humps too.
func glide_height(at: Vector2, moving: Vector2) -> float:
	var v := moving.length()
	var ground := terrain.data.get_height(at.x, at.y) + CLEARANCE_M
	if v < 0.5:
		return maxf(hold_m, ground)
	var along := moving / v
	var bend := maxf(v * v / COMFORT, 60.0)
	var reach := sqrt(2.0 * bend * maxf(terrain.data.max_m + CLEARANCE_M - hold_m, 0.0))
	# The ground along the way, sampled once. Index 0 is `span` steps behind.
	var step := maxf(minf(terrain.data.cell_m * 0.5, v / 4.0), (reach + v) / 120.0)
	var wide := int(v / step)
	var span := wide + int(reach / step) + 1
	var heights := PackedFloat32Array()
	for k in range(-span, span + 1):
		var p := at + along * (k * step)
		heights.append(terrain.data.get_height(p.x, p.y) + CLEARANCE_M if terrain.data.contains(p.x, p.y) else -INF)
	var total := 0.0
	var jump := maxi(1, int(ceilf(wide / 4.0)))
	var count := 0
	for c in range(-wide, wide + 1, jump):
		var height := hold_m
		for k in heights.size():
			if heights[k] > height:  # most ground is below the held elevation
				var s := (k - span - c) * step
				height = maxf(height, heights[k] - s * s / (2.0 * bend))
		total += height
		count += 1
	# Averaging shaves a little off the top of a hump. Never below what is needed.
	return maxf(total / count, ground)


static func _toward(d: Vector2) -> float:
	return atan2(-d.x, -d.y)
