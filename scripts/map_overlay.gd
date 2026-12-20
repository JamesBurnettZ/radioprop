class_name MapOverlay
extends Control
## Flat drawing on top of the 3D view: name tags, link lines, the radio horizon
## ring, borders, the scale bar and the north arrow. Drawn this way they stay
## readable at any zoom and show through hills.

const MAX_BAR_PX := 220.0
const LINK_DARKEN := 0.55
const BLOCKED_COLOR := Color(0.95, 0.2, 0.2)

var orbit: OrbitCamera
var people: Array[Person] = []
var selected: Person
var walking := false           ## True in first- and third-person views.
var bottom_inset := 0.0         ## Space taken by the results panel.
var viewer: Person              ## Person whose eyes we look through, if any.
var links: Array[Dictionary] = []
var stale := false
var show_links := true
var pins: Array[Dictionary] = []     ## GPS pins on this map: "name" and "at" (x, z).
var bubbles: Array[Dictionary] = []  ## "loop" (ground points) and "color" of each RF bubble.
var show_horizon := false
var show_borders := true
var show_elevation := true      ## Ground elevation beside tags and pins, and at obstructions.
var horizon_receiver_m := 1.4   ## Antenna height assumed at the far end.
var chosen_link := -1
var focused := false            ## Show only the chosen link, its people and their bubbles.

var _camera: Camera3D
var _ring := PackedVector3Array()
var _ring_key := ""
var _drawn: Array = []          ## What the last drawing depended on.


## Draws again only when something moved or was switched. Otherwise the whole
## window would be redrawn nonstop, which keeps the graphics card busy for
## nothing. New links, bubbles, pins and colors: main.gd calls queue_redraw().
func _process(_delta: float) -> void:
	var view := get_viewport().get_camera_3d()
	if view == null:
		return
	var now := [view.global_transform, view.get_camera_projection(), size, selected, viewer, walking, bottom_inset,
			stale, show_links, show_horizon, show_borders, show_elevation, horizon_receiver_m, chosen_link, focused]
	for p in people:
		now.append(p.position)
	if now != _drawn:
		_drawn = now
		queue_redraw()


func _draw() -> void:
	_camera = get_viewport().get_camera_3d()
	if _camera == null or orbit == null or orbit.terrain == null or orbit.terrain.data == null:
		return
	if show_borders and not walking:
		_draw_borders()
	if show_horizon and selected != null and not walking:
		_draw_horizon()
	for b in bubbles:
		var loop: PackedVector3Array = b["loop"]
		for k in range(1, loop.size()):
			_line3(loop[k - 1], loop[k], Color(0, 0, 0, 0.55 * b["color"].a), 7.0)  # dark edge, to stand out
		for k in range(1, loop.size()):
			_line3(loop[k - 1], loop[k], b["color"], 3.5)
	if show_links:
		for k in links.size():
			if link_shown(k) and not links[k].has("via"):  # repeater pairs show as their two hops
				_draw_link(links[k], k == chosen_link or _hop_of_chosen(links[k]))
	for pin in pins:
		_draw_pin(pin)
	for p in people:
		if p != viewer:
			_draw_tag(p)
	if not walking:
		_draw_scale_bar()
		_draw_north_arrow()


## The person whose tag or body is under the mouse, or null.
func person_at(mouse: Vector2) -> Person:
	var best: Person = null
	var nearest := 18.0
	for p in people:
		for point: Vector3 in [p.position + Vector3.UP * 2.1, p.position + Vector3.UP * 0.9]:
			var at := _to_screen(point)
			var offset := Vector2(0, -14) if point.y > p.position.y + 1.0 else Vector2.ZERO
			if at.is_finite() and (at + offset).distance_to(mouse) < nearest:
				nearest = (at + offset).distance_to(mouse)
				best = p
	return best


## Index of the link line under the mouse, or -1.
func link_at(mouse: Vector2) -> int:
	if not show_links:
		return -1
	for k in links.size():
		if links[k].has("via") or not link_shown(k):
			continue
		var ends := _clip(link_end(links[k], "a"), link_end(links[k], "b"))
		if ends.size() == 2 and Geometry2D.get_closest_point_to_segment(mouse, ends[0], ends[1]).distance_to(mouse) < 7.0:
			return k
	return -1


func link_shown(k: int) -> bool:
	return not focused or k == chosen_link or _hop_of_chosen(links[k])


## Labels at the ends of the chosen link, with its repeater if it uses one.
func chosen_people() -> Array:
	if chosen_link < 0 or chosen_link >= links.size():
		return []
	var r := links[chosen_link]
	return [r["a"], r["b"], r.get("via", "")]


## Is this hop part of the repeater pair picked in the table?
func _hop_of_chosen(hop: Dictionary) -> bool:
	if chosen_link < 0 or chosen_link >= links.size() or not links[chosen_link].has("via"):
		return false
	var pair := links[chosen_link]
	return hop["b"] == pair["via"] and hop["a"] in [pair["a"], pair["b"]]


func link_end(link: Dictionary, which: String) -> Vector3:
	var p: Vector2 = link["pos_" + which]
	return Vector3(p.x, orbit.terrain.data.get_height(p.x, p.y) + link["h_" + which], p.y)


func _to_screen(point: Vector3) -> Vector2:
	if _camera == null or _camera.is_position_behind(point):
		return Vector2.INF
	return _camera.unproject_position(point)


## Shapes millions of pixels away cannot be drawn, so leave them out.
func _near_window(at: Vector2) -> bool:
	return at.is_finite() and Rect2(Vector2.ZERO, size).grow(400.0).has_point(at)


## A 3D line as two screen points, cut where it passes behind the camera.
func _clip(a: Vector3, b: Vector3) -> PackedVector2Array:
	var plane := Plane(-_camera.global_basis.z, _camera.global_position - _camera.global_basis.z * _camera.near * 1.1)
	var da := plane.distance_to(a)
	var db := plane.distance_to(b)
	if da <= 0.0 and db <= 0.0:
		return PackedVector2Array()
	if da < 0.0:
		a = a.lerp(b, da / (da - db))
	elif db < 0.0:
		b = b.lerp(a, db / (db - da))
	return PackedVector2Array([_camera.unproject_position(a), _camera.unproject_position(b)])


func _line3(a: Vector3, b: Vector3, color: Color, width: float, dashed: bool = false) -> void:
	var s := _clip(a, b)
	if s.size() < 2 or not s[0].is_finite() or not s[1].is_finite():
		return
	# Long lines seen close up can reach millions of pixels; trim them.
	var view := Rect2(Vector2.ZERO, size).grow(50.0)
	if not view.has_point(s[0]) or not view.has_point(s[1]):
		var kept := _trim(s[0], s[1], view)
		if kept.is_empty():
			return
		s = kept
	if dashed:
		draw_dashed_line(s[0], s[1], color, width, 9.0, true, true)
	else:
		draw_line(s[0], s[1], color, width, true)


func _trim(a: Vector2, b: Vector2, view: Rect2) -> PackedVector2Array:
	var lo := 0.0
	var hi := 1.0
	var d := b - a
	for axis in 2:
		if is_zero_approx(d[axis]):
			if a[axis] < view.position[axis] or a[axis] > view.end[axis]:
				return PackedVector2Array()
			continue
		var t1 := (view.position[axis] - a[axis]) / d[axis]
		var t2 := (view.end[axis] - a[axis]) / d[axis]
		lo = maxf(lo, minf(t1, t2))
		hi = minf(hi, maxf(t1, t2))
	return PackedVector2Array() if lo >= hi else PackedVector2Array([a + d * lo, a + d * hi])


## Solid when clear, dashed when the Fresnel zone is clipped, and broken with a
## red cross in a warning triangle at the obstruction when blocked, with the
## elevation of the ground there.
func _draw_link(link: Dictionary, highlighted: bool) -> void:
	var a := link_end(link, "a")
	var b := link_end(link, "b")
	var los: Dictionary = link["los"]
	# Dark, so the line stands out from the bright coverage colors under it.
	var color := LinkBudget.tier_color(link["margin"]).darkened(LINK_DARKEN)
	color.a = 0.6 if stale else 1.0
	var width := 5.0 if highlighted else 3.5
	if los["status"] != LineOfSight.Status.BLOCKED:
		_line3(a, b, color, width, los["status"] == LineOfSight.Status.PARTIAL)
		return
	var at: float = float(los["worst_index"]) / ((link["heights"] as PackedFloat32Array).size() - 1)
	var cut := a.lerp(b, at)
	var gap := 0.03
	_line3(a, a.lerp(b, maxf(at - gap, 0.0)), color, width, true)
	_line3(a.lerp(b, minf(at + gap, 1.0)), b, color, width, true)
	cut.y += los["above_line_m"]
	var mark := _to_screen(cut)
	if mark.is_finite():
		var red := Color(BLOCKED_COLOR, color.a)
		# A warning sign: white triangle, red rim, red cross, easy to spot on any ground.
		var corners := PackedVector2Array([mark + Vector2(0, -24), mark + Vector2(22, 14), mark + Vector2(-22, 14), mark + Vector2(0, -24)])
		draw_colored_polygon(corners.slice(0, 3), Color(1, 1, 1, 0.92 * color.a))
		draw_polyline(corners, Color(0, 0, 0, 0.8 * color.a), 7.0, true)
		draw_polyline(corners, red, 4.0, true)
		var x := mark + Vector2(0, 3)
		draw_line(x + Vector2(-6, -6), x + Vector2(6, 6), red, 3.5, true)
		draw_line(x + Vector2(-6, 6), x + Vector2(6, -6), red, 3.5, true)
		if show_elevation:
			var ground: float = (link["heights"] as PackedFloat32Array)[los["worst_index"]]
			_text(mark + Vector2(-100, 34), Units.feet(ground), HORIZONTAL_ALIGNMENT_CENTER, 200.0)


func _draw_pin(pin: Dictionary) -> void:
	var p: Vector2 = pin["at"]
	var tip := _to_screen(Vector3(p.x, orbit.terrain.data.get_height(p.x, p.y), p.y))
	if not _near_window(tip):
		return
	var c := tip + Vector2(0, -24)
	for style: Array in [[2.0, Color(0, 0, 0, 0.8)], [0.0, Color(0.92, 0.2, 0.18)]]:
		var r: float = 9.0 + style[0]
		draw_circle(c, r, style[1], true, -1.0, true)
		draw_colored_polygon([c + Vector2(-r * 0.85, 4), c + Vector2(r * 0.85, 4), tip + Vector2(0, style[0])], style[1])
	draw_circle(c, 3.5, Color.WHITE, true, -1.0, true)
	var label: String = pin["name"]
	if show_elevation:
		label += "  " + Units.feet(orbit.terrain.data.get_height(p.x, p.y))
	_text(c + Vector2(14, 5), label, HORIZONTAL_ALIGNMENT_LEFT, 300.0)


func _draw_tag(p: Person) -> void:
	var at := _to_screen(p.position + Vector3.UP * 2.1)
	if not _near_window(at):
		return
	var c := at + Vector2(0, -14)
	if p == selected:
		draw_circle(c, 15.0, Color.WHITE, true, -1.0, true)
	draw_circle(c, 12.5, Color(0, 0, 0, 0.75), true, -1.0, true)
	draw_circle(c, 11.0, p.config.color, true, -1.0, true)
	draw_colored_polygon([c + Vector2(-4, 11), c + Vector2(4, 11), at], p.config.color)
	var ink := Color.BLACK if p.config.color.get_luminance() > 0.35 else Color.WHITE
	draw_string(get_theme_default_font(), c + Vector2(-15, 5.5), p.config.label, HORIZONTAL_ALIGNMENT_CENTER, 30.0, 15, ink)
	if show_elevation:
		_text(c + Vector2(17, 5.5), Units.feet(orbit.terrain.data.get_height(p.position.x, p.position.z)), HORIZONTAL_ALIGNMENT_LEFT, 120.0)


func _draw_borders() -> void:
	var terrain := orbit.terrain.data
	for ring in terrain.outlines:
		for k in range(1, ring.size()):
			var a := ring[k - 1]
			var b := ring[k]
			_line3(Vector3(a.x, terrain.get_height(a.x, a.y) + 5.0, a.y), Vector3(b.x, terrain.get_height(b.x, b.y) + 5.0, b.y), Color(1, 1, 1, 0.8), 2.0)


func _draw_horizon() -> void:
	var agl := selected.snapshot().antenna_agl()
	var radius := Propagation.radio_horizon(agl, horizon_receiver_m)
	var key := "%s %.0f" % [selected.position.snappedf(1.0), radius]
	if key != _ring_key:
		_ring_key = key
		_ring.clear()
		for k in 181:
			var p := Vector2(selected.position.x, selected.position.z) + Vector2.from_angle(TAU * k / 180.0) * radius
			_ring.append(Vector3(p.x, orbit.terrain.data.get_height(p.x, p.y) + 5.0, p.y) if orbit.terrain.data.contains(p.x, p.y) else Vector3.INF)
	for k in range(1, _ring.size()):
		if _ring[k].is_finite() and _ring[k - 1].is_finite():
			_line3(_ring[k - 1], _ring[k], Color(0.45, 0.9, 1.0, 0.9), 2.0)
	for k in _ring.size():
		if _ring[k].is_finite():
			var at := _to_screen(_ring[k])
			if at.is_finite() and Rect2(Vector2(360, 120), size - Vector2(500, 200)).has_point(at):
				_text(at + Vector2(6, -6), "Radio horizon of %s: %s (smooth earth)" % [selected.config.label, Units.distance(radius)], HORIZONTAL_ALIGNMENT_LEFT, 400.0)
				break


func _draw_scale_bar() -> void:
	# Longest round distance (1, 2 or 5 x a power of ten) that fits.
	var mpp := orbit.meters_per_pixel()
	var unit := Units.METERS_PER_MILE
	var unit_name := "mi"
	if MAX_BAR_PX * mpp < unit:  # under a mile
		unit = Units.METERS_PER_FOOT
		unit_name = "ft"
	var limit := MAX_BAR_PX * mpp / unit
	var count := pow(10.0, floorf(log(limit) / log(10.0)))
	for m: float in [5.0, 2.0]:
		if count * m <= limit:
			count *= m
			break
	var meters := count * unit
	var label := "%s %s" % ["%d" % roundi(count) if count >= 1.0 else String.num(count), unit_name]
	if not orbit.top_down:
		label += " (at view center)"
	var b := size - Vector2(24, 24 + bottom_inset)
	var a := b - Vector2(meters / mpp, 0)
	for style: Array in [[Color(0, 0, 0, 0.7), 5.0], [Color.WHITE, 2.0]]:
		draw_line(a, b, style[0], style[1])
		draw_line(a + Vector2(0, -7), a + Vector2(0, 1), style[0], style[1])
		draw_line(b + Vector2(0, -7), b + Vector2(0, 1), style[0], style[1])
	_text(b - Vector2(260, 14), label, HORIZONTAL_ALIGNMENT_RIGHT, 260.0)


func _draw_north_arrow() -> void:
	var c := Vector2(size.x - 60.0, 64.0)
	var north := Vector2.UP.rotated(0.0 if orbit.top_down else orbit.yaw)
	var side := north.orthogonal() * 8.0
	draw_circle(c, 24.0, Color(0.06, 0.08, 0.1, 0.65))
	draw_colored_polygon([c + north * 20.0, c + side, c - side], Color(0.95, 0.35, 0.3))
	draw_colored_polygon([c - north * 20.0, c - side, c + side], Color(0.85, 0.87, 0.9))
	_text(c + north * 36.0 + Vector2(-20, 6), "N", HORIZONTAL_ALIGNMENT_CENTER, 40.0)


func _text(at: Vector2, text: String, align: HorizontalAlignment, width: float, color := Color.WHITE) -> void:
	var font := get_theme_default_font()
	draw_string_outline(font, at, text, align, width, 15, 5, Color(0, 0, 0, 0.8))
	draw_string(font, at, text, align, width, 15, color)
