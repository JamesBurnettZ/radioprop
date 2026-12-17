class_name Trees
extends MultiMeshInstance3D
## Scenery. Trees have no collision, and the signal math does not look at them
## one by one: it uses the woodland areas in Vegetation. Each tree drawn stands
## for many real ones. Most are placed near people, where they can be seen.

const NEAR_SHARE := 0.6
const NEAR_RADIUS_M := 700.0


func _ready() -> void:
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_colors = true
	multimesh.mesh = _tree_mesh()
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var m := StandardMaterial3D.new()
	m.vertex_color_use_as_albedo = true
	m.vertex_color_is_srgb = true
	m.roughness = 1.0
	# Melts away right in front of the camera, for flying through the woods.
	m.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
	m.distance_fade_min_distance = 4.0
	m.distance_fade_max_distance = 16.0
	material_override = m


func plant(terrain: TerrainData, veg: Vegetation, env: EnvSettings, near: Array[Vector2]) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var spots: Array[Vector2] = []
	var half := terrain.size_m() * 0.5
	if env.vegetation != 0:
		var tries := env.tree_count * 12
		while spots.size() < env.tree_count and tries > 0:
			tries -= 1
			var p := Vector2(rng.randf_range(-half.x, half.x), rng.randf_range(-half.y, half.y))
			if not near.is_empty() and spots.size() < env.tree_count * NEAR_SHARE:
				var around := near[spots.size() % near.size()]
				p = around + Vector2.from_angle(rng.randf() * TAU) * sqrt(rng.randf()) * NEAR_RADIUS_M
				if p.distance_to(around) < 5.0:
					continue
			if terrain.contains(p.x, p.y) and veg.cover_at(p.x, p.y) == Vegetation.Cover.WOODS:
				spots.append(p)
	multimesh.instance_count = 0
	multimesh.instance_count = spots.size()
	for k in spots.size():
		var p := spots[k]
		var height := Vegetation.canopy_height_m() * rng.randf_range(0.75, 1.25)
		var basis_k := Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * height)
		multimesh.set_instance_transform(k, Transform3D(basis_k, Vector3(p.x, terrain.get_height(p.x, p.y) - 0.3, p.y)))
		var shade := rng.randf_range(0.75, 1.15)
		var tint := Color(1.5, 1.05, 0.9) if env.vegetation == 1 else Color.WHITE  # browner when leafless
		multimesh.set_instance_color(k, Color(tint.r * shade, tint.g * shade, tint.b * shade))


## One tree, 1 unit tall: a trunk and two rounded crowns.
static func _tree_mesh() -> ArrayMesh:
	var tool := SurfaceTool.new()
	tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var trunk := CylinderMesh.new()
	trunk.top_radius = 0.015
	trunk.bottom_radius = 0.025
	trunk.height = 0.45
	trunk.radial_segments = 6
	trunk.rings = 1
	_append(tool, trunk, Vector3(0, 0.22, 0), Color(0.35, 0.26, 0.18))
	for crown: Array in [[0.25, 0.5, 0.5], [0.18, 0.4, 0.8]]:
		var ball := SphereMesh.new()
		ball.radius = crown[0]
		ball.height = crown[1]
		ball.radial_segments = 8
		ball.rings = 5
		_append(tool, ball, Vector3(0, crown[2], 0), Color(0.20, 0.38, 0.16))
	return tool.commit()


static func _append(tool: SurfaceTool, mesh: PrimitiveMesh, at: Vector3, color: Color) -> void:
	var a := mesh.get_mesh_arrays()
	var verts: PackedVector3Array = a[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = a[Mesh.ARRAY_NORMAL]
	for i: int in a[Mesh.ARRAY_INDEX]:
		tool.set_color(color)
		tool.set_normal(normals[i])
		tool.add_vertex(verts[i] + at)
