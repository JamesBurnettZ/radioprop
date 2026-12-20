class_name Person
extends CharacterBody3D
## Someone with a radio. Falls under gravity, rests on the ground (or on a
## platform), and can be walked around by FirstPersonController.

signal landed

const GRAVITY := 9.8
const DROP_HEIGHT_M := 20.0
const HOLD_HEIGHT_M := 12.0
const WALK_SPEED := 1.4     ## m/s, an ordinary walking pace.
const JUMP_SPEED := 2.8     ## m/s, rises about 0.4 m.
const MAX_SLIDE_S := 3.0    ## After this long on a steep slope, dig in.
const EDGE_MARGIN_M := 1.0

var config := StationConfig.new()
var terrain: Terrain
## Where this station really is, [latitude, longitude], while a made-up map without
## GPS is loaded. Holds only as long as it still stands at home_spot.
var home := PackedFloat64Array()
var home_spot := Vector2.INF
var controlled := false     ## True while someone is walking this person.
var held := false           ## True while being dragged.
var settled := false
var walk_input := Vector2.ZERO  ## x = right, y = forward, at most 1 long.
var jump := false
var look_deg := 0.0         ## View direction from a repeater.

var model := PersonModel.new()
var pattern := MeshInstance3D.new()
var beam := MeshInstance3D.new()

var _platform := StaticBody3D.new()
var _platform_shape := BoxShape3D.new()
var _platform_mesh := BoxMesh.new()
var _touch_time := 0.0
var _pattern_key := ""
var _pattern_n := 0.0


func _ready() -> void:
	collision_layer = 2
	collision_mask = 1
	floor_max_angle = deg_to_rad(50.0)
	floor_snap_length = 0.5
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.3
	capsule.height = 1.8
	var shape := CollisionShape3D.new()
	shape.shape = capsule
	shape.position.y = 0.9
	add_child(shape)
	add_child(model)

	pattern.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(pattern)

	var column := CylinderMesh.new()
	column.top_radius = 3.0
	column.bottom_radius = 3.0
	column.height = 400.0
	column.cap_top = false
	column.cap_bottom = false
	beam.mesh = column
	beam.position.y = 200.0
	beam.visible = false
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	beam.material_override = glow(Color.WHITE)
	(beam.material_override as StandardMaterial3D).no_depth_test = true
	add_child(beam)

	# The platform stays where it was built when the person moves.
	_platform.top_level = true
	var block := CollisionShape3D.new()
	block.shape = _platform_shape
	_platform.add_child(block)
	var look := MeshInstance3D.new()
	look.mesh = _platform_mesh
	var paint := StandardMaterial3D.new()
	paint.albedo_color = Color(0.55, 0.53, 0.5)
	look.material_override = paint
	_platform.add_child(look)
	add_child(_platform)
	refresh()


## Drops the person from 20 m above the ground (or platform) at this spot.
func drop_at(x: float, z: float) -> void:
	var spot := _inside_map(Vector3(x, 0, z))
	terrain.ensure_ground(spot.x, spot.z)
	_build_platform(spot)
	position = Vector3(spot.x, terrain.data.get_height(spot.x, spot.z) + config.platform_m + DROP_HEIGHT_M, spot.z)
	velocity = Vector3.ZERO
	settled = false
	held = false
	_touch_time = 0.0


## Stands the person here at once, as when reopening the app.
func stand_at(x: float, z: float) -> void:
	drop_at(x, z)
	position.y -= DROP_HEIGHT_M
	settled = true


## Carries the person above a spot while being dragged.
func hold_at(x: float, z: float) -> void:
	var spot := _inside_map(Vector3(x, 0, z))
	held = true
	settled = false
	velocity = Vector3.ZERO
	_platform.visible = false
	position = Vector3(spot.x, terrain.data.get_height(spot.x, spot.z) + HOLD_HEIGHT_M, spot.z)


## Applies config changes to the model and the pattern.
func refresh() -> void:
	model.rebuild(config)
	model.rotation.y = -deg_to_rad(config.heading_deg)
	update_pattern_direction()


func update_pattern_direction() -> void:
	var up := config.axis()
	var side := up.cross(Vector3.FORWARD if absf(up.z) < 0.9 else Vector3.RIGHT).normalized()
	pattern.basis = Basis(side, up, side.cross(up)).scaled_local(Vector3.ONE * pattern.get_meta(&"size", 1.0))
	pattern.position = Vector3.UP * config.antenna_height_m


## Draws the radiation pattern. size_m is the radius for a 50 W signal at the
## antenna. Antenna gain sets the SHAPE. The power that reaches the antenna
## sets the SIZE, by the fourth root, because over ground range grows roughly
## with the fourth root of power.
func show_pattern(shown: bool, lines_only: bool, size_m: float, power_dbm: float, opacity: float) -> void:
	pattern.visible = shown and is_finite(power_dbm)
	if not pattern.visible:
		return
	var key := "%.3f %.2f %s %s" % [pattern_n(), config.uptilt(), lines_only, config.color.to_html()]
	if key != _pattern_key:
		_pattern_key = key
		pattern.mesh = AntennaPattern.build_mesh(pattern_n(), config.uptilt(), lines_only)
		pattern.material_override = glow(config.color)
	(pattern.material_override as StandardMaterial3D).albedo_color = Color(config.color, opacity)
	pattern.set_meta(&"size", size_m * pow(10.0, (power_dbm - 47.0) / 40.0))
	update_pattern_direction()


## Pattern sharpness, worked out again only when the gain changes.
func pattern_n() -> float:
	if config.get_meta(&"gain", NAN) != config.peak_gain_dbi():
		config.set_meta(&"gain", config.peak_gain_dbi())
		_pattern_n = AntennaPattern.solve_n(config.peak_gain_dbi())
	return _pattern_n


func antenna_position() -> Vector3:
	return position + Vector3.UP * config.antenna_height_m


## A repeater's "eyes" are at its antenna, to see what the antenna sees.
func eye_position() -> Vector3:
	return antenna_position() if config.is_repeater() else position + Vector3.UP * config.eye_height_m


## Which way the view points. Looking around from a repeater must not turn its
## antenna, so it has its own heading.
func view_heading() -> float:
	return look_deg if config.is_repeater() else config.heading_deg


func turn_view(degrees: float) -> void:
	var heading := wrapf(view_heading() + degrees, 0.0, 360.0)
	if config.is_repeater():
		look_deg = heading
	else:
		config.heading_deg = heading


## Copy of the settings with the current position, safe to hand to a thread.
func snapshot() -> StationConfig:
	var s := config.copy()
	s.position = Vector2(position.x, position.z)
	s.pattern_n = pattern_n()
	if settled or controlled:
		s.lift_m = maxf(position.y - terrain.data.get_height(position.x, position.z), 0.0)
	else:  # still in the air: use where they are about to land
		s.lift_m = config.platform_m
	return s


func _physics_process(delta: float) -> void:
	if terrain == null or terrain.data == null or held or (settled and not controlled):
		return
	terrain.ensure_ground(position.x, position.z)
	if not is_on_floor():
		velocity.y -= GRAVITY * delta
	if controlled:
		_walk(delta)
	elif is_on_floor():
		velocity.x = 0.0
		velocity.z = 0.0
	move_and_slide()
	_stay_on_map()

	if not controlled:
		# On a slope too steep to stand on, move_and_slide() lets them slip.
		if is_on_floor() or is_on_wall():
			_touch_time += delta
		if (is_on_floor() and _touch_time > 0.2) or _touch_time > MAX_SLIDE_S:
			settled = true
			velocity = Vector3.ZERO
			landed.emit()


func _walk(delta: float) -> void:
	var heading := deg_to_rad(config.heading_deg)
	var forward := Vector3(sin(heading), 0, -cos(heading))
	var right := Vector3(cos(heading), 0, sin(heading))
	var want := (right * walk_input.x + forward * walk_input.y) * WALK_SPEED
	if is_on_floor():
		velocity.x = move_toward(velocity.x, want.x, 12.0 * delta)
		velocity.z = move_toward(velocity.z, want.z, 12.0 * delta)
		if jump:
			velocity.y = JUMP_SPEED
	jump = false
	model.rotation.y = -heading
	model.animate(delta, Vector2(velocity.x, velocity.z).length())
	update_pattern_direction()


## Never past the map edge, and never under the ground.
func _stay_on_map() -> void:
	var inside := _inside_map(position)
	position.x = inside.x
	position.z = inside.z
	var ground := terrain.data.get_height(position.x, position.z)
	if position.y < ground - 0.5:
		position.y = ground + 0.05
		velocity = Vector3.ZERO


func _inside_map(p: Vector3) -> Vector3:
	var half := terrain.data.size_m() * 0.5 - Vector2.ONE * EDGE_MARGIN_M
	return Vector3(clampf(p.x, -half.x, half.x), p.y, clampf(p.z, -half.y, half.y))


func _build_platform(spot: Vector3) -> void:
	var has := config.platform_m > 0.0
	_platform.visible = has
	_platform.collision_layer = 1 if has else 0
	if not has:
		return
	var ground := terrain.data.get_height(spot.x, spot.z)
	# Reaches a little into the ground so there is no gap on a slope.
	_platform_shape.size = Vector3(8, config.platform_m + 4.0, 8)
	_platform_mesh.size = _platform_shape.size
	_platform.global_position = Vector3(spot.x, ground + config.platform_m * 0.5 - 2.0, spot.z)


static func glow(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	return m


## A column of light over this person, colored by how well they are heard. It
## grows with the viewer's distance so it stays visible, and shows through hills.
func set_beam(shown: bool, color: Color = Color.WHITE, distance_m: float = 0.0) -> void:
	beam.visible = shown
	var grow := maxf(distance_m / 700.0, 0.15)
	beam.scale = Vector3.ONE * grow
	beam.position.y = 200.0 * grow
	(beam.material_override as StandardMaterial3D).albedo_color = Color(color, 0.45)
