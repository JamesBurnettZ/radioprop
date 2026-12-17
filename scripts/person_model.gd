class_name PersonModel
extends Node3D
## Simple figure made of boxes and spheres, 1.8 m tall, facing -Z. Shows the
## kind of antenna in use and swings its legs when walking.

var _legs: Array[Node3D] = []
var _arm: Node3D
var _paint: StandardMaterial3D
var _phase := 0.0


func rebuild(config: StationConfig) -> void:
	for child in get_children():
		child.free()
	_legs.clear()
	if config.is_repeater():
		_build_repeater(config)
		return
	_paint = _material(config.color)
	var skin := _material(Color(0.93, 0.76, 0.62))
	var trousers := _material(Color(0.2, 0.23, 0.3))
	var metal := _material(Color(0.12, 0.12, 0.13))

	_box(self, Vector3(0.44, 0.62, 0.25), Vector3(0, 1.14, 0), _paint)
	var head := SphereMesh.new()
	head.radius = 0.14
	head.height = 0.3
	_part(self, head, Vector3(0, 1.64, 0), skin)
	_box(self, Vector3(0.05, 0.06, 0.08), Vector3(0, 1.63, -0.16), skin)  # nose: shows facing
	for side: float in [-1.0, 1.0]:
		var hip := _joint(Vector3(0.12 * side, 0.84, 0))
		_box(hip, Vector3(0.17, 0.84, 0.19), Vector3(0, -0.42, 0), trousers)
		_legs.append(hip)
	var left := _joint(Vector3(-0.29, 1.42, 0))
	_box(left, Vector3(0.12, 0.6, 0.14), Vector3(0, -0.3, 0), _paint)
	_arm = _joint(Vector3(0.29, 1.42, 0))
	_box(_arm, Vector3(0.12, 0.32, 0.14), Vector3(0, -0.16, 0), _paint)

	var height := config.antenna_height_m
	var length: float = AntennaPattern.types(config.band)[config.antenna]["length_m"]
	match config.radio:
		Regulations.Radio.HANDHELD:
			# Forearm raised in front, holding a radio at antenna height.
			_box(_arm, Vector3(0.1, 0.1, 0.34), Vector3(0, -0.3, -0.16), _paint)
			_box(self, Vector3(0.07, 0.15, 0.04), Vector3(0.29, height - 0.08, -0.36), metal)
			_antenna(Vector3(0.29, height, -0.36), length, 0.012, config, metal)
		Regulations.Radio.MOBILE:
			var car := _material(config.color.darkened(0.35))
			_box(self, Vector3(1.8, 0.65, 4.2), Vector3(1.9, 0.65, 0), car)
			_box(self, Vector3(1.6, 0.55, 2.2), Vector3(1.9, 1.22, 0.2), _material(Color(0.25, 0.3, 0.36)))
			for x: float in [1.1, 2.7]:
				for z: float in [-1.3, 1.3]:
					_box(self, Vector3(0.22, 0.6, 0.6), Vector3(x, 0.3, z), metal)
			if height > 1.6:
				_rod(self, Vector3(1.9, 1.5, 0.2), height - 1.5, 0.02, metal)
			_antenna(Vector3(1.9, height, 0.2), length, 0.012, config, metal)
		_:
			var pole := _material(Color(0.62, 0.64, 0.67))
			_rod(self, Vector3(1.0, 0, 0), height, 0.05, pole)
			_antenna(Vector3(1.0, height, 0), length, 0.03, config, _material(Color(0.95, 0.95, 0.95)))


## An equipment cabinet beside a mast.
func _build_repeater(config: StationConfig) -> void:
	var steel := _material(Color(0.62, 0.64, 0.67))
	_box(self, Vector3(1.4, 1.8, 1.0), Vector3(-1.2, 0.9, 0), _material(config.color.darkened(0.2)))
	for x: float in [-0.35, 0.35]:
		for z: float in [-0.35, 0.35]:
			_rod(self, Vector3(x, 0, z), config.antenna_height_m, 0.05, steel)
	for k in int(config.antenna_height_m):
		_box(self, Vector3(0.75, 0.05, 0.75), Vector3(0, k + 1.0, 0), steel)
	_antenna(Vector3(0, config.antenna_height_m, 0), AntennaPattern.types(config.band)[config.antenna]["length_m"], 0.05, config, _material(Color(0.95, 0.95, 0.95)))


## speed in m/s; call every frame while the person can move.
func animate(delta: float, speed: float) -> void:
	_phase += delta * speed * 4.0
	var swing := sin(_phase) * clampf(speed * 0.35, 0.0, 0.7)
	if _legs.size() == 2:
		_legs[0].rotation.x = swing
		_legs[1].rotation.x = -swing


func _antenna(base: Vector3, length: float, radius: float, config: StationConfig, material: Material) -> void:
	# Pattern and link math treat the base of the antenna as its position.
	var pivot := _joint(base)
	pivot.rotation.x = -deg_to_rad(config.tilt_deg)  # leans the way the person faces
	_rod(pivot, Vector3.ZERO, length, radius, material)


func _joint(at: Vector3) -> Node3D:
	var node := Node3D.new()
	node.position = at
	add_child(node)
	return node


func _box(parent: Node3D, dimensions: Vector3, at: Vector3, material: Material) -> void:
	var mesh := BoxMesh.new()
	mesh.size = dimensions
	_part(parent, mesh, at, material)


func _rod(parent: Node3D, base: Vector3, length: float, radius: float, material: Material) -> void:
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = length
	mesh.radial_segments = 8
	_part(parent, mesh, base + Vector3.UP * length * 0.5, material)


func _part(parent: Node3D, mesh: Mesh, at: Vector3, material: Material) -> void:
	var part := MeshInstance3D.new()
	part.mesh = mesh
	part.position = at
	part.material_override = material
	parent.add_child(part)


## A second, faint pass ignores depth, so people behind a hill still show as a
## ghostly outline.
func _material(color: Color) -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.albedo_color = color
	m.roughness = 0.9
	var ghost := StandardMaterial3D.new()
	ghost.albedo_color = Color(color.lightened(0.4), 0.13)
	ghost.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ghost.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ghost.no_depth_test = true
	m.next_pass = ghost
	return m
