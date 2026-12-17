class_name ProfileViewer
extends Control
## Side view of one link: ground, trees, the straight line between antennas,
## the first Fresnel zone, and the loss budget. The ground is drawn with the
## bulge of the 4/3-radius earth added, so the radio path is a straight line.

const LEFT := 52.0
const RIGHT := 262.0
const TOP := 24.0
const BOTTOM := 30.0

var link := {}
var veg: Vegetation
var trees_on := true
var f_mhz := 462.6
var direct_only := false  ## The pair really talks through a repeater.

var _y_low := 0.0
var _y_high := 1.0


func show_link(p_link: Dictionary, p_veg: Vegetation, p_trees_on: bool, p_f_mhz: float) -> void:
	direct_only = p_link.has("direct")
	link = p_link.get("direct", p_link)
	veg = p_veg
	trees_on = p_trees_on
	f_mhz = p_f_mhz
	queue_redraw()


func _draw() -> void:
	var font := get_theme_default_font()
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.07, 0.09, 0.11))
	if link.is_empty():
		draw_string(font, Vector2(20, 40), "Click a link in the table, or a line on the map, to see its path.", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color(1, 1, 1, 0.6))
		return
	var h: PackedFloat32Array = link["heights"]
	var last := h.size() - 1
	var total: float = link["distance_m"]
	var step: float = link["step_m"]
	var ya: float = h[0] + link["h_a"]
	var yb: float = h[last] + link["h_b"]

	# Everything in meters first: ground with earth bulge, then the zone edges.
	var ground := PackedFloat32Array()
	var upper := PackedFloat32Array()
	var lower := PackedFloat32Array()
	_y_low = minf(ya, yb)
	_y_high = maxf(ya, yb)
	for i in last + 1:
		var d1 := i * step
		var d2 := maxf(total - d1, 0.0)
		ground.append(h[i] + Propagation.earth_bulge(d1, d2))
		var axis := lerpf(ya, yb, float(i) / last)
		var r := Propagation.fresnel_radius(d1, d2, f_mhz)
		upper.append(axis + r)
		lower.append(axis - r)
		_y_low = minf(_y_low, minf(ground[i], axis - r))
		_y_high = maxf(_y_high, maxf(ground[i] + Vegetation.canopy_height_m(), axis + r))
	var margin := maxf((_y_high - _y_low) * 0.06, 4.0)
	_y_low -= margin
	_y_high += margin

	for k in 5:
		var y := lerpf(_y_low, _y_high, k / 4.0)
		draw_line(Vector2(LEFT, _py(y)), Vector2(size.x - RIGHT, _py(y)), Color(1, 1, 1, 0.08))
		draw_string(font, Vector2(0, _py(y) + 5), Units.feet(y), HORIZONTAL_ALIGNMENT_RIGHT, LEFT - 6, 12, Color(1, 1, 1, 0.7))
		var x := k / 4.0
		draw_string(font, Vector2(_px(x) - 40, size.y - 8), Units.distance(total * x), HORIZONTAL_ALIGNMENT_CENTER, 80, 12, Color(1, 1, 1, 0.7))

	for i in last:  # first Fresnel zone
		_quad(i, last, lower, upper, Color(0.3, 0.65, 1.0, 0.16))
	if trees_on:
		var a: Vector2 = link["pos_a"]
		var b: Vector2 = link["pos_b"]
		for i in last:
			var p := a.lerp(b, (i + 0.5) / last)
			if veg.cover_at(p.x, p.y) == Vegetation.Cover.WOODS:
				_column(i, last, ground[i], ground[i + 1], Vegetation.canopy_height_m(), Color(0.24, 0.5, 0.22, 0.9))
	for i in last:
		_column(i, last, _y_low, _y_low, 0.0, Color(0.45, 0.36, 0.25), ground[i], ground[i + 1])
	var pa := Vector2(_px(0.0), _py(ya))
	var pb := Vector2(_px(1.0), _py(yb))
	draw_line(Vector2(pa.x, _py(ground[0])), pa, Color.WHITE, 2.0)
	draw_line(Vector2(pb.x, _py(ground[last])), pb, Color.WHITE, 2.0)
	var los: Dictionary = link["los"]
	var blocked: bool = los["status"] == LineOfSight.Status.BLOCKED
	draw_dashed_line(pa, pb, Color(1.0, 0.85, 0.3), 1.5, 7.0, true, true)
	if blocked:
		var i: int = los["worst_index"]
		var mark := Vector2(_px(float(i) / last), _py(ground[i]))
		draw_line(mark + Vector2(-6, -6), mark + Vector2(6, 6), Color(0.95, 0.25, 0.25), 3.0, true)
		draw_line(mark + Vector2(-6, 6), mark + Vector2(6, -6), Color(0.95, 0.25, 0.25), 3.0, true)
	var sight := "clear line of sight"
	if blocked:
		sight = "blocked %s out by %s" % [Units.distance(los["worst_index"] * step), Units.feet(los["above_line_m"])]
	elif los["status"] == LineOfSight.Status.PARTIAL:
		sight = "clear line, Fresnel zone clipped"
	draw_string(font, Vector2(LEFT, 17), "%s to %s%s: %s" % [link["a"], link["b"], " without repeater" if direct_only else "", sight], HORIZONTAL_ALIGNMENT_LEFT, size.x - RIGHT - LEFT, 13)
	_draw_budget(font)


func _draw_budget(font: Font) -> void:
	var x := size.x - RIGHT + 16.0
	var y := 18.0
	var terrain_loss: float = link["basic_loss"] - link["free_space"]
	var lines := [
		["Budget, %s to %s" % [link["a"], link["b"]], "dB"],
		["Transmitter power", link["tx_a"]],
		["Antenna gain, %s" % link["a"], link["gain_a"]],
		["Antenna gain, %s" % link["b"], link["gain_b"]],
		["Cable and connectors", -link["feed"]],
		["Body loss", -link["body"]],
		["Distance (free space)", -link["free_space"]],
		["Terrain and variability", -terrain_loss],
		["Trees (%s of canopy)" % Units.feet(link["vegetation_m"]), -link["vegetation"]],
		["Surroundings", -link["clutter"]],
		["Signal at %s (dBm)" % link["b"], link["dbm_at_b"]],
		["Link margin", link["margin_ab"]],
	]
	var pitch := minf((size.y - 24.0) / lines.size(), 20.0)
	for k in lines.size():
		var strong := k == 0 or k >= lines.size() - 2
		var ink := Color.WHITE if strong else Color(1, 1, 1, 0.78)
		if k == lines.size() - 1:
			ink = LinkBudget.tier_color(link["margin_ab"])
		if k == lines.size() - 2:
			draw_line(Vector2(x, y - 13), Vector2(size.x - 12, y - 13), Color(1, 1, 1, 0.35))
		draw_string(font, Vector2(x, y), lines[k][0], HORIZONTAL_ALIGNMENT_LEFT, 190, 13, ink)
		var value: Variant = lines[k][1]
		draw_string(font, Vector2(size.x - 76, y), value if value is String else _signed(value), HORIZONTAL_ALIGNMENT_RIGHT, 62, 13, ink)
		y += pitch


static func _signed(v: float) -> String:
	return "%+.1f" % (v if absf(v) >= 0.05 else 0.0) if is_finite(v) else "off"


func _px(fraction: float) -> float:
	return lerpf(LEFT, size.x - RIGHT, fraction)


func _py(meters: float) -> float:
	return lerpf(size.y - BOTTOM, TOP, (meters - _y_low) / (_y_high - _y_low))


func _quad(i: int, last: int, low: PackedFloat32Array, high: PackedFloat32Array, color: Color) -> void:
	_column(i, last, low[i], low[i + 1], 0.0, color, high[i], high[i + 1])


## Fills between two sloping lines over one profile interval. Uses a primitive
## because it accepts shapes that shrink to nothing.
func _column(i: int, last: int, low_a: float, low_b: float, thickness: float, color: Color, high_a: float = NAN, high_b: float = NAN) -> void:
	if is_nan(high_a):
		high_a = low_a + thickness
		high_b = low_b + thickness
	var x0 := _px(float(i) / last)
	var x1 := _px(float(i + 1) / last)
	draw_primitive(PackedVector2Array([Vector2(x0, _py(low_a)), Vector2(x1, _py(low_b)), Vector2(x1, _py(high_b)), Vector2(x0, _py(high_a))]),
			PackedColorArray([color, color, color, color]), PackedVector2Array())
