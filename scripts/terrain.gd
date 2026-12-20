class_name Terrain
extends StaticBody3D
## Shows a TerrainData grid and gives it a physics surface.
##
## A whole USGS tile holds about 90 million samples, far more than a graphics
## card should draw at once. So the land is drawn in two layers:
##   - the overview: the whole map, taking every few samples;
##   - the detail patch: a square around where the camera looks, sharper the
##     closer the camera is, down to every sample. The overview leaves a hole
##     where it is.
## Calculations never use these layers: they read TerrainData, which keeps every
## sample.
##
## Drawing: one small flat tile is reused many times, and the shader lifts each
## corner to the right height by reading a height texture. That is far quicker
## than building a million-triangle mesh in script, and tiles that are off
## screen are skipped automatically.
##
## Physics: the ground is solid only in patches, made where someone stands or
## walks (ensure_ground). Clicks find the ground with TerrainData.ray_hit().

const TILE := 64              ## Grid squares along one side of a tile.
const SKIRT_DEPTH_M := 60.0   ## How far the cut edge of the map extends down.
const OVERVIEW_SIDE := 1537   ## Most samples along one side of the overview.
const DETAIL_SIDE := 1025     ## Samples along one side of the detail patch.
const DETAIL_VIEWS := 3.0     ## The patch is about this many view distances across.
const GROUND_PATCH := 257     ## Samples along one side of a physics patch.
const GROUND_MARGIN := 32     ## Samples kept solid around anyone's feet.
const MAX_GROUND_PATCHES := 64
## Uniforms that differ between the two layers; the rest are copied across.
const OWN_UNIFORMS: Array[StringName] = [&"height_map", &"cell_m", &"origin", &"hole"]

var data: TerrainData
## The overview's material. Settings made here reach the detail patch as well.
var material := ShaderMaterial.new()
var detail_material := ShaderMaterial.new()
var overview_stride := 1      ## The overview takes every this many samples.
var detail_stride := 0        ## The detail patch's, or 0 when there is none.

var _overview := Node3D.new()
var _detail := Node3D.new()
var _tile_mesh: ArrayMesh
var _detail_origin := Vector2i(-1, -1)  ## Grid column and row of its first sample.
var _detail_size := Vector2i.ZERO       ## Its samples across and down.
var _shared: Array[StringName] = []
var _ground := {}                       ## Vector2i patch -> CollisionShape3D
var _ground_order: Array[Vector2i] = [] ## Least recently used first.


func _ready() -> void:
	material.shader = preload("res://shaders/terrain.gdshader")
	detail_material.shader = material.shader
	for u: Dictionary in material.shader.get_shader_uniform_list():
		if not StringName(u["name"]) in OWN_UNIFORMS:
			_shared.append(StringName(u["name"]))
	_tile_mesh = _build_tile_mesh()
	add_child(_overview)
	add_child(_detail)


## Replaces whatever terrain is showing.
func show_terrain(new_data: TerrainData) -> void:
	data = new_data
	for key: Vector2i in _ground:
		_ground[key].free()
	_ground.clear()
	_ground_order.clear()
	for layer: Node3D in [_overview, _detail]:
		for child in layer.get_children():
			child.free()
	detail_stride = 0
	_detail_origin = Vector2i(-1, -1)
	material.set_shader_parameter(&"hole", Vector4(1, 1, 0, 0))
	material.set_shader_parameter(&"elevation_min", data.min_m)
	material.set_shader_parameter(&"elevation_max", data.max_m)
	material.set_shader_parameter(&"contour_interval", contour_interval())
	_build_overview()


## Turns a map layer drawn by the shader on or off, e.g. &"show_contours".
func set_overlay(param: StringName, enabled: bool) -> void:
	material.set_shader_parameter(param, enabled)


## A round contour spacing that gives at most 25 lines over the relief.
func contour_interval() -> float:
	for step: float in [5.0, 10.0, 20.0, 50.0, 100.0, 200.0]:  # feet
		if Units.to_feet(data.max_m - data.min_m) / step <= 25.0:
			return step * Units.METERS_PER_FOOT
	return 500.0 * Units.METERS_PER_FOOT


## Meters between the samples drawn near the camera now.
func drawn_spacing_m() -> float:
	return data.cell_m * (detail_stride if detail_stride > 0 else overview_stride)


func _process(_delta: float) -> void:
	if data == null:
		return
	for param in _shared:
		detail_material.set_shader_parameter(param, material.get_shader_parameter(param))
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	if camera is OrbitCamera:
		var orbit := camera as OrbitCamera
		update_detail(Vector2(orbit.pivot.x, orbit.pivot.z), orbit.distance)
	else:  # walking or flying: what matters is how high up the eye is
		var at := camera.global_position
		update_detail(Vector2(at.x, at.z), maxf(at.y - data.get_height(at.x, at.z), 150.0))


## Keeps the detail patch around focus (world x, z), sharp enough for a view
## from reach meters away. Does nothing while the patch still suits.
func update_detail(focus: Vector2, reach: float) -> void:
	var stride := detail_stride
	var across := (DETAIL_SIDE - 1) * data.cell_m * stride
	# A new spacing only when the current one is clearly too fine or too coarse.
	if stride == 0 or across < 2.0 * DETAIL_VIEWS / 3.0 * reach or (stride > 1 and across > 3.0 * DETAIL_VIEWS * reach):
		stride = 1
		while (DETAIL_SIDE - 1) * data.cell_m * stride < DETAIL_VIEWS * reach:
			stride *= 2
	if stride >= overview_stride:  # the overview is already this sharp
		if detail_stride != 0:
			_drop_detail()
		return
	# Grid position of the focus, and the patch's first sample with it in the middle.
	var g := focus / data.cell_m + Vector2(data.nx - 1, data.nz - 1) * 0.5
	var span := (DETAIL_SIDE - 1) * stride
	var snap := stride * 16
	var start := Vector2i(
		clampi(int(round((g.x - span * 0.5) / snap)) * snap, 0, maxi(data.nx - 1 - span, 0)),
		clampi(int(round((g.y - span * 0.5) / snap)) * snap, 0, maxi(data.nz - 1 - span, 0)))
	if stride == detail_stride:
		var center := Vector2(_detail_origin) + Vector2(_detail_size - Vector2i.ONE) * stride * 0.5
		if absf(g.x - center.x) < span * 0.25 and absf(g.y - center.y) < span * 0.25:
			return
	_build_detail(start, stride)


func _build_overview() -> void:
	overview_stride = maxi(1, ceili(float(maxi(data.nx, data.nz) - 1) / (OVERVIEW_SIDE - 1)))
	# Overshoots the last sample by less than one stride, which repeats the edge.
	var size := Vector2i(ceili(float(data.nx - 1) / overview_stride) + 1, ceili(float(data.nz - 1) / overview_stride) + 1)
	var heights := data.grid(0, 0, size.x, size.y, overview_stride, 1.0)
	_layer(_overview, material, heights, size, overview_stride, Vector2i.ZERO)
	_add_skirt(heights, size)


func _build_detail(start: Vector2i, stride: int) -> void:
	var size := Vector2i(mini(DETAIL_SIDE, (data.nx - 1 - start.x) / stride + 1), mini(DETAIL_SIDE, (data.nz - 1 - start.y) / stride + 1))
	for child in _detail.get_children():
		child.free()
	_layer(_detail, detail_material, data.grid(start.x, start.y, size.x, size.y, stride, 1.0), size, stride, start)
	detail_stride = stride
	_detail_origin = start
	_detail_size = size
	# The overview stays one of its own squares under the patch's edge, so no
	# gap opens where the two meet.
	var a := _world(start) + Vector2.ONE * data.cell_m * overview_stride
	var b := _world(start + (size - Vector2i.ONE) * stride) - Vector2.ONE * data.cell_m * overview_stride
	material.set_shader_parameter(&"hole", Vector4(a.x, a.y, b.x, b.y))


func _drop_detail() -> void:
	for child in _detail.get_children():
		child.free()
	detail_stride = 0
	_detail_origin = Vector2i(-1, -1)
	material.set_shader_parameter(&"hole", Vector4(1, 1, 0, 0))


## World x, z of a grid sample.
func _world(sample: Vector2i) -> Vector2:
	return (Vector2(sample) - Vector2(data.nx - 1, data.nz - 1) * 0.5) * data.cell_m


## Tiles that draw a size.x by size.y block of samples, stride apart, whose first
## sample is grid sample start.
func _layer(parent: Node3D, mat: ShaderMaterial, heights: PackedFloat32Array, size: Vector2i, stride: int, start: Vector2i) -> void:
	var image := Image.create_from_data(size.x, size.y, false, Image.FORMAT_RF, heights.to_byte_array())
	var cell := data.cell_m * stride
	var origin := _world(start)
	mat.set_shader_parameter(&"height_map", ImageTexture.create_from_image(image))
	mat.set_shader_parameter(&"cell_m", cell)
	mat.set_shader_parameter(&"origin", origin)
	for tz in ceili(float(size.y - 1) / TILE):
		for tx in ceili(float(size.x - 1) / TILE):
			var tile := MeshInstance3D.new()
			tile.mesh = _tile_mesh
			tile.material_override = mat
			tile.position = Vector3(origin.x + tx * TILE * cell, 0.0, origin.y + tz * TILE * cell)
			tile.scale = Vector3(cell, 1.0, cell)
			# The engine only knows about the flat tile, so tell it the true
			# height range or it would hide tiles that are still on screen.
			tile.custom_aabb = AABB(Vector3(0, data.min_m - 1.0, 0), Vector3(TILE, data.max_m - data.min_m + 2.0, TILE))
			parent.add_child(tile)


## Makes the ground solid around world x, z, for someone standing or walking
## there. Cheap when it already is.
func ensure_ground(x: float, z: float) -> void:
	if data == null:
		return
	var g := Vector2(x, z) / data.cell_m + Vector2(data.nx - 1, data.nz - 1) * 0.5
	var step := GROUND_PATCH - 1
	var top := Vector2i(maxi((data.nx - 2) / step, 0), maxi((data.nz - 2) / step, 0))
	var lo := Vector2i(clampi(floori((g.x - GROUND_MARGIN) / step), 0, top.x), clampi(floori((g.y - GROUND_MARGIN) / step), 0, top.y))
	var hi := Vector2i(clampi(floori((g.x + GROUND_MARGIN) / step), 0, top.x), clampi(floori((g.y + GROUND_MARGIN) / step), 0, top.y))
	for pj in range(lo.y, hi.y + 1):
		for pi in range(lo.x, hi.x + 1):
			_ground_patch(Vector2i(pi, pj))


func _ground_patch(key: Vector2i) -> void:
	if _ground.has(key):
		if _ground_order.back() != key:
			_ground_order.erase(key)
			_ground_order.append(key)
		return
	var step := GROUND_PATCH - 1
	var start := key * step
	var size := Vector2i(mini(GROUND_PATCH, data.nx - start.x), mini(GROUND_PATCH, data.nz - start.y))
	# HeightMapShape3D always puts its samples 1 unit apart. Scaling the shape
	# by the cell size spreads them out properly, but also stretches heights,
	# so it is given heights already divided by the cell size.
	var shape := HeightMapShape3D.new()
	shape.map_width = size.x
	shape.map_depth = size.y
	shape.map_data = data.grid(start.x, start.y, size.x, size.y, 1, 1.0 / data.cell_m)
	var holder := CollisionShape3D.new()
	holder.shape = shape
	holder.scale = Vector3.ONE * data.cell_m
	# The shape is centered on its middle sample.
	var middle := _world(start) + Vector2(size - Vector2i.ONE) * data.cell_m * 0.5
	holder.position = Vector3(middle.x, 0.0, middle.y)
	add_child(holder)
	_ground[key] = holder
	_ground_order.append(key)
	while _ground_order.size() > MAX_GROUND_PATCHES:
		var old: Vector2i = _ground_order.pop_front()
		_ground[old].queue_free()
		_ground.erase(old)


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


## Side walls around the map, so the edge looks like a cut block of land. Built
## from the overview's samples.
func _add_skirt(heights: PackedFloat32Array, size: Vector2i) -> void:
	var edge: Array[Vector2i] = []
	for i in size.x - 1:
		edge.append(Vector2i(i, 0))
	for j in size.y - 1:
		edge.append(Vector2i(size.x - 1, j))
	for i in range(size.x - 1, 0, -1):
		edge.append(Vector2i(i, size.y - 1))
	for j in range(size.y - 1, -1, -1):
		edge.append(Vector2i(0, j))

	var cell := data.cell_m * overview_stride
	var origin := _world(Vector2i.ZERO)
	var bottom := data.min_m - SKIRT_DEPTH_M
	var verts := PackedVector3Array()
	var indices := PackedInt32Array()
	for k in edge.size():
		var p := edge[k]
		var x := origin.x + p.x * cell
		var z := origin.y + p.y * cell
		verts.append(Vector3(x, heights[p.y * size.x + p.x], z))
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
	_overview.add_child(skirt)


func _mesh(verts: PackedVector3Array, indices: PackedInt32Array) -> ArrayMesh:
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
