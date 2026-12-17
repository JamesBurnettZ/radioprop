class_name Terrain
extends StaticBody3D
## Shows a TerrainData grid and gives it a physics surface.
##
## Drawing: one small flat tile is reused many times, and the shader lifts each
## corner to the right height by reading a height texture. That is far quicker
## than building a million-triangle mesh in script, and tiles that are off
## screen are skipped automatically.

const TILE := 64            ## Grid squares along one side of a tile.
const SKIRT_DEPTH_M := 60.0 ## How far the cut edge of the map extends down.

var data: TerrainData
var material := ShaderMaterial.new()

var _visuals := Node3D.new()
var _collision := CollisionShape3D.new()
var _tile_mesh: ArrayMesh


func _ready() -> void:
	material.shader = preload("res://shaders/terrain.gdshader")
	_tile_mesh = _build_tile_mesh()
	add_child(_visuals)
	add_child(_collision)


## Replaces whatever terrain is showing.
func show_terrain(new_data: TerrainData) -> void:
	data = new_data
	_update_collision()
	_update_material()
	for child in _visuals.get_children():
		child.free()
	_add_tiles()
	_add_skirt()


## Turns a map layer drawn by the shader on or off, e.g. &"show_contours".
func set_overlay(param: StringName, enabled: bool) -> void:
	material.set_shader_parameter(param, enabled)


## A round contour spacing that gives at most 25 lines over the relief.
func contour_interval() -> float:
	for step: float in [5.0, 10.0, 20.0, 50.0, 100.0, 200.0]:  # feet
		if Units.to_feet(data.max_m - data.min_m) / step <= 25.0:
			return step * Units.METERS_PER_FOOT
	return 500.0 * Units.METERS_PER_FOOT


func _update_collision() -> void:
	# HeightMapShape3D always puts its samples 1 unit apart. Scaling the shape
	# by the cell size spreads them out properly, but also stretches heights,
	# so it is given collision_heights, already divided by the cell size.
	var shape := HeightMapShape3D.new()
	shape.map_width = data.nx
	shape.map_depth = data.nz
	shape.map_data = data.collision_heights
	_collision.shape = shape
	_collision.scale = Vector3.ONE * data.cell_m


func _update_material() -> void:
	var image := Image.create_from_data(data.nx, data.nz, false, Image.FORMAT_RF, data.heights.to_byte_array())
	material.set_shader_parameter(&"height_map", ImageTexture.create_from_image(image))
	material.set_shader_parameter(&"cell_m", data.cell_m)
	material.set_shader_parameter(&"elevation_min", data.min_m)
	material.set_shader_parameter(&"elevation_max", data.max_m)
	material.set_shader_parameter(&"contour_interval", contour_interval())


func _add_tiles() -> void:
	var half := data.size_m() * 0.5
	for tz in ceili(float(data.nz - 1) / TILE):
		for tx in ceili(float(data.nx - 1) / TILE):
			var tile := MeshInstance3D.new()
			tile.mesh = _tile_mesh
			tile.material_override = material
			tile.position = Vector3(tx * TILE * data.cell_m - half.x, 0.0, tz * TILE * data.cell_m - half.y)
			tile.scale = Vector3(data.cell_m, 1.0, data.cell_m)
			# The engine only knows about the flat tile, so tell it the true
			# height range or it would hide tiles that are still on screen.
			tile.custom_aabb = AABB(Vector3(0, data.min_m - 1.0, 0), Vector3(TILE, data.max_m - data.min_m + 2.0, TILE))
			_visuals.add_child(tile)


## A flat TILE x TILE grid, with each square split north-east to south-west to
## match the collision shape and TerrainData.get_height().
func _build_tile_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var indices := PackedInt32Array()
	var side := TILE + 1
	for z in side:
		for x in side:
			verts.append(Vector3(x, 0, z))
	for z in TILE:
		for x in TILE:
			var nw := z * side + x
			indices.append_array([nw, nw + 1, nw + side, nw + 1, nw + side + 1, nw + side])
	return _mesh(verts, indices)


## Side walls around the map, so the edge looks like a cut block of land.
func _add_skirt() -> void:
	var edge: Array[Vector2i] = []
	for i in data.nx - 1:
		edge.append(Vector2i(i, 0))
	for j in data.nz - 1:
		edge.append(Vector2i(data.nx - 1, j))
	for i in range(data.nx - 1, 0, -1):
		edge.append(Vector2i(i, data.nz - 1))
	for j in range(data.nz - 1, -1, -1):
		edge.append(Vector2i(0, j))

	var half := data.size_m() * 0.5
	var bottom := data.min_m - SKIRT_DEPTH_M
	var verts := PackedVector3Array()
	var indices := PackedInt32Array()
	for k in edge.size():
		var p := edge[k]
		var x := p.x * data.cell_m - half.x
		var z := p.y * data.cell_m - half.y
		verts.append(Vector3(x, data.heights[p.y * data.nx + p.x], z))
		verts.append(Vector3(x, bottom, z))
		if k > 0:
			var v := k * 2
			indices.append_array([v - 2, v - 1, v, v, v - 1, v + 1])
	var wall := StandardMaterial3D.new()
	wall.albedo_color = Color(0.33, 0.28, 0.23)
	wall.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	wall.cull_mode = BaseMaterial3D.CULL_DISABLED
	var skirt := MeshInstance3D.new()
	skirt.mesh = _mesh(verts, indices)
	skirt.material_override = wall
	_visuals.add_child(skirt)


func _mesh(verts: PackedVector3Array, indices: PackedInt32Array) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
