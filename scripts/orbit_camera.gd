class_name OrbitCamera
extends Camera3D
## Map-style camera that circles a point on the ground (the pivot).
##   Right-drag: orbit     Middle-drag: pan      Wheel: zoom toward the cursor
##   Trackpad (macOS): pinch or two-finger scroll up and down to zoom
##   T: top-down on/off    Home: show the whole map

const MIN_DISTANCE := 6.0
const GROUND_CLEARANCE := 2.0   ## Keeps the camera above the hills (m).
const ORBIT_SPEED := 0.006      ## Radians per pixel dragged.
const SPIN_SPEED := TAU / 60.0   ## Automatic rotation: once around a minute.
const ZOOM_STEP := 0.85
const PANEL_WIDTH_PX := 340.0   ## The view is centerd in the space beside the panel.

signal top_down_changed(enabled: bool)
signal spinning_changed(on: bool)

var terrain: Terrain
var pivot := Vector3.ZERO
var yaw := 0.0                  ## 0 = looking north.
var pitch := deg_to_rad(-38.0)  ## Negative = looking down.
var distance := 1000.0
var top_down := false

## Turns the map clockwise by itself.
var spinning := false:
	set(on):
		if on and top_down:
			set_top_down(false)  # that view always has north at the top
		spinning = on
		spinning_changed.emit(on)

var _orbiting := false
var _panning := false


## Points the camera at the whole map.
func frame_map() -> void:
	if not _has_terrain():
		return
	pivot = Vector3(0, terrain.data.get_height(0, 0), 0)
	yaw = deg_to_rad(25.0)
	pitch = deg_to_rad(-38.0)
	distance = _extent() * 1.35
	_apply()


func set_top_down(enabled: bool) -> void:
	if top_down == enabled:
		return
	top_down = enabled
	_orbiting = false
	if enabled and spinning:
		spinning = false
	_apply()
	top_down_changed.emit(enabled)


## The current view as plain numbers, for saving.
func view_state() -> Dictionary:
	return {"x": pivot.x, "y": pivot.y, "z": pivot.z, "yaw": yaw, "pitch": pitch, "distance": distance, "top_down": top_down}


## Goes back to a saved view. Anything missing or out of range is put right.
func restore_view(saved: Dictionary) -> void:
	for key: String in ["x", "y", "z", "yaw", "pitch", "distance"]:
		if not saved.get(key) is float or not is_finite(saved[key]):
			return
	pivot = Vector3.ZERO
	_move_pivot(Vector3(saved["x"], saved["y"], saved["z"]))
	yaw = wrapf(saved["yaw"], -PI, PI)
	pitch = clampf(saved["pitch"], deg_to_rad(-89.0), deg_to_rad(-3.0))
	distance = clampf(saved["distance"], MIN_DISTANCE, _extent() * 2.5)
	set_top_down(saved.get("top_down") == true)
	_apply()


## Centers the view on a spot, moving in close enough to see around it.
func look_at_spot(x: float, z: float) -> void:
	pivot = Vector3(x, terrain.data.get_height(x, z), z)
	distance = minf(distance, 8000.0)
	_apply()


## Meters of ground covered by one screen pixel at the pivot. Also used for
## the on-screen scale bar.
func meters_per_pixel() -> float:
	return 2.0 * distance * tan(deg_to_rad(fov) * 0.5) / get_viewport().get_visible_rect().size.y


## Ground position under a screen point, or Vector3.INF if it misses the map.
func ground_under(screen: Vector2) -> Vector3:
	if not _has_terrain():
		return Vector3.INF
	var hit := terrain.data.ray_hit(project_ray_origin(screen), project_ray_normal(screen), far)
	return hit if hit.is_finite() else Vector3.INF


func _process(delta: float) -> void:
	# Waits while the view is being turned by hand or someone is walking.
	if spinning and not _orbiting and current and _has_terrain():
		yaw = wrapf(yaw + SPIN_SPEED * delta, -PI, PI)
		_apply()


func _unhandled_input(event: InputEvent) -> void:
	if not _has_terrain():
		return
	if event is InputEventMouseButton and event.pressed:
		match event.button_index:
			MOUSE_BUTTON_RIGHT:
				_orbiting = not top_down
			MOUSE_BUTTON_MIDDLE:
				_panning = true
			MOUSE_BUTTON_WHEEL_UP:
				_zoom(ZOOM_STEP, event.position)
			MOUSE_BUTTON_WHEEL_DOWN:
				_zoom(1.0 / ZOOM_STEP, event.position)
	# A Mac trackpad (or Magic Mouse) sends gestures, not wheel clicks.
	elif event is InputEventMagnifyGesture and event.factor > 0.0:
		_zoom(1.0 / event.factor, event.position)  # pinching out (factor > 1) moves in
	elif event is InputEventPanGesture and absf(event.delta.y) > absf(event.delta.x):
		# Scrolling up gives a negative delta, as a wheel turned up: move in.
		# One unit of delta is about one wheel click.
		_zoom(pow(ZOOM_STEP, clampf(-event.delta.y, -3.0, 3.0)), event.position)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_T:
			set_top_down(not top_down)
		elif event.keycode == KEY_HOME:
			frame_map()


# Dragging is followed here rather than in _unhandled_input so that it carries
# on, and always ends, when the mouse passes over a UI panel.
func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton and not event.pressed:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			_orbiting = false
		elif event.button_index == MOUSE_BUTTON_MIDDLE:
			_panning = false
	elif event is InputEventMouseMotion:
		if _orbiting:
			yaw = wrapf(yaw - event.relative.x * ORBIT_SPEED, -PI, PI)
			pitch = clampf(pitch - event.relative.y * ORBIT_SPEED, deg_to_rad(-89.0), deg_to_rad(-3.0))
			_apply()
		elif _panning:
			var heading := 0.0 if top_down else yaw
			var move := Vector3(-event.relative.x, 0, -event.relative.y) * meters_per_pixel()
			# Follow the rise and fall of the land while sliding across it.
			var before := terrain.data.get_height(pivot.x, pivot.z)
			_move_pivot(move.rotated(Vector3.UP, heading))
			pivot.y += terrain.data.get_height(pivot.x, pivot.z) - before
			_apply()


func _zoom(factor: float, cursor: Vector2) -> void:
	var old := distance
	distance = clampf(distance * factor, MIN_DISTANCE, _extent() * 2.5)
	# Slide toward the ground under the cursor so that spot stays put.
	var hit := ground_under(cursor)
	if hit.is_finite():
		_move_pivot((hit - pivot) * (1.0 - distance / old))
	_apply()


func _move_pivot(offset: Vector3) -> void:
	var half := terrain.data.size_m() * 0.5
	pivot.x = clampf(pivot.x + offset.x, -half.x, half.x)
	pivot.y = clampf(pivot.y + offset.y, terrain.data.min_m, terrain.data.max_m)
	pivot.z = clampf(pivot.z + offset.z, -half.y, half.y)


func _has_terrain() -> bool:
	return terrain != null and terrain.data != null


func _extent() -> float:
	var s := terrain.data.size_m()
	return maxf(s.x, s.y)


func _apply() -> void:
	if not _has_terrain():
		return
	h_offset = -0.5 * PANEL_WIDTH_PX * meters_per_pixel()
	if top_down:
		projection = PROJECTION_ORTHOGONAL
		size = 2.0 * distance * tan(deg_to_rad(fov) * 0.5)
		rotation = Vector3(-PI / 2.0, 0, 0)  # straight down, north at the top
		position = Vector3(pivot.x, terrain.data.max_m + 500.0, pivot.z)
		near = 1.0
		far = terrain.data.max_m - terrain.data.min_m + 1000.0
		return
	projection = PROJECTION_PERSPECTIVE
	rotation = Vector3(pitch, yaw, 0)
	position = pivot + basis.z * distance
	position.y = maxf(position.y, terrain.data.get_height(position.x, position.z) + GROUND_CLEARANCE)
	near = clampf(distance * 0.001, 0.05, 10.0)
	far = distance + _extent() * 3.0
