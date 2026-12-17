class_name Hud
extends Control
## What you see while looking through a person's eyes: compass, live signal
## readings for everyone else, this person's radio, and warnings.

signal fov_changed(degrees: float)

var person: Person
var links: Array[Dictionary] = []   ## Live links from this person to the others.
var colors := {}                    ## Label -> Color.
var vision_text := ""

var _group := Regulations.Group.MAIN_462
var _radio := Label.new()
var _shadow := Label.new()
var _help := Label.new()
var _fov := HSlider.new()
var field_of_view: float:
	get: return _fov.value
	set(v): _fov.value = v

var flyer: Flyer                    ## Set by main.gd.
var _fov_label := Label.new()


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var box := PanelContainer.new()
	box.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_LEFT, Control.PRESET_MODE_MINSIZE, 14)
	box.grow_vertical = Control.GROW_DIRECTION_BEGIN
	add_child(box)
	var rows := VBoxContainer.new()
	box.add_child(UiKit.pad(rows, 10))
	rows.add_child(_radio)
	_fov_label.text = "Field of view: 75 degrees"
	rows.add_child(_fov_label)
	_fov.min_value = 60
	_fov.max_value = 110
	_fov.value = 75
	_fov.focus_mode = Control.FOCUS_NONE
	_fov.value_changed.connect(func(v: float) -> void:
		_fov_label.text = "Field of view: %d degrees" % int(v)
		fov_changed.emit(v))
	rows.add_child(_fov)

	_outlined(_help, Color(1, 1, 1, 0.85), 14)
	_help.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE, Control.PRESET_MODE_MINSIZE, 40)
	_help.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_help.offset_left = 320
	add_child(_help)

	_outlined(_shadow, Color(1.0, 0.6, 0.45), 18)
	_shadow.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP, Control.PRESET_MODE_MINSIZE, 0)
	_shadow.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_shadow.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_shadow.offset_top = 190
	add_child(_shadow)


func _outlined(label: Label, color: Color, font_size: int) -> void:
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	label.add_theme_constant_override("outline_size", 6)
	label.add_theme_font_size_override("font_size", font_size)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE


## Starts showing this person or repeater (or nobody).
func watch(who: Person, group: Regulations.Group) -> void:
	person = who
	links = []
	if who == null:
		return
	_help.text = "R radio vision   G pattern shell   V behind/eyes   Tab free mouse   Esc exit"
	if not who.config.is_repeater():
		_help.text = "WASD walk   Space jump   " + _help.text
	_help.text = "Shift fly   " + _help.text
	refresh(group)


## Switches to the readings for flying.
func watch_flight(can_tour: bool, can_land: bool) -> void:
	person = null
	links = []
	_help.text = "%s   Mouse look   + / - speed%s%s   Tab free mouse   Esc back to the map" % ["W A S D take over" if flyer.touring() else "W A S D fly",
			"   Space fly the link" if can_tour and not flyer.touring() else "", "   R heat map" + ("   Shift land" if can_land else "")]


func _show_flight() -> void:
	var above := flyer.camera.position.y - flyer.ground_m()
	_radio.text = "%s\n%s above the ground\nSpeed: %d mph" % ["Flying link %s" % flyer.title if flyer.touring() else "Free flight, holding %s elevation" % Units.feet(flyer.hold_m),
			Units.feet(above), roundi(flyer.velocity.length() * 3600.0 / Units.METERS_PER_MILE)]
	if flyer.touring():
		var over := flyer.above_line_m()
		_shadow.text = "Obstacle: the ground here is %s above the line of sight" % Units.feet(over) if over > 0.0 else ""
		return
	var up := flyer.camera.position.y - flyer.hold_m
	_shadow.text = "Obstacle: climbed %s to clear it" % Units.feet(up) if up > 3.0 else ""


func refresh(group: Regulations.Group) -> void:
	_group = group
	var c := person.config
	var lines := PackedStringArray()
	lines.append("%s: %s, %.1f W" % [c.label, Regulations.radio_names()[c.radio], minf(c.watts, c.max_watts(group))])
	lines.append("%s, %.1f dBi, %s up" % [AntennaPattern.types(c.band)[c.antenna]["name"], c.peak_gain_dbi(), Units.feet_inches(person.snapshot().antenna_agl())])
	lines.append("%s, %.0f ft, %.1f dB lost" % [Cable.names()[c.cable], c.cable_ft, c.feed_loss_db()] if c.feed_loss_db() > 0.0 else "No feed cable")
	if not vision_text.is_empty():
		lines.append(vision_text)
	_radio.text = "\n".join(lines)

	var hidden_from := PackedStringArray()
	for r in links:
		if r["los"]["status"] == LineOfSight.Status.BLOCKED and not r.has("via"):
			hidden_from.append(r["b"])
	_shadow.text = "Hills block the view to %s" % ", ".join(hidden_from) if person.config.is_repeater() and not hidden_from.is_empty() else "You are in a line-of-sight shadow from %s" % ", ".join(hidden_from) if not hidden_from.is_empty() else ""


func _process(_delta: float) -> void:
	if visible:
		if flyer.active:
			_show_flight()
		queue_redraw()


func _draw() -> void:
	if flyer.active:
		_draw_compass()
	if person == null:
		return
	_draw_compass()
	_draw_signals()


## A strip of bearings, with a colored tick for each other person.
func _draw_compass() -> void:
	var font := get_theme_default_font()
	var width := 560.0
	var left := (size.x - width) * 0.5
	var top := 118.0
	var heading := flyer.heading() if flyer.active else person.view_heading()
	draw_rect(Rect2(left, top, width, 46), Color(0.05, 0.07, 0.09, 0.65))
	for bearing in range(0, 360, 15):
		var offset := wrapf(bearing - heading, -180.0, 180.0)
		if absf(offset) > 60.0:
			continue
		var x := left + width * (0.5 + offset / 120.0)
		var major := bearing % 45 == 0
		draw_line(Vector2(x, top), Vector2(x, top + (12 if major else 7)), Color(1, 1, 1, 0.7), 1.5)
		if major:
			draw_string(font, Vector2(x - 20, top + 27), ["N", "NE", "E", "SE", "S", "SW", "W", "NW"][int(bearing / 45.0)], HORIZONTAL_ALIGNMENT_CENTER, 40, 15)
	for r in links:
		var offset := wrapf(_bearing(r) - heading, -180.0, 180.0)
		var x := left + width * (0.5 + clampf(offset, -59.0, 59.0) / 120.0)
		draw_circle(Vector2(x, top + 37), 8.0, colors.get(r["b"], Color.WHITE))
		draw_string(font, Vector2(x - 10, top + 42), r["b"], HORIZONTAL_ALIGNMENT_CENTER, 20, 13, Color.BLACK)
	var mid := left + width * 0.5
	draw_colored_polygon([Vector2(mid - 6, top - 2), Vector2(mid + 6, top - 2), Vector2(mid, top + 8)], Color(1, 0.85, 0.3))
	draw_string(font, Vector2(mid - 40, top - 8), "%03d°" % (roundi(heading) % 360), HORIZONTAL_ALIGNMENT_CENTER, 80, 15)


static func _bearing(r: Dictionary) -> float:
	var d: Vector2 = r["pos_b"] - r["pos_a"]
	return wrapf(rad_to_deg(atan2(d.x, -d.y)), 0.0, 360.0)


func _draw_signals() -> void:
	var font := get_theme_default_font()
	var w := 290.0
	var x := size.x - w - 14.0
	var y := 118.0
	draw_rect(Rect2(x, y, w, 34 + links.size() * 62), Color(0.05, 0.07, 0.09, 0.7))
	draw_string(font, Vector2(x + 12, y + 22), "What %s hears now" % person.config.label if not links.is_empty() else ("Off: turn on Talk through a repeater" if person.config.is_repeater() and person.config.max_watts(_group) <= 0.0 else "No one else to hear"), HORIZONTAL_ALIGNMENT_LEFT, w - 24, 15)
	y += 34
	for r in links:
		var margin: float = r["margin_ba"]  # the other person's signal arriving here
		var tier := LinkBudget.tier_color(margin)
		draw_circle(Vector2(x + 22, y + 18), 10.0, colors.get(r["b"], Color.WHITE))
		draw_string(font, Vector2(x + 12, y + 23), r["b"], HORIZONTAL_ALIGNMENT_CENTER, 20, 14, Color.BLACK)
		for bar in 5:
			var lit: bool = margin >= [0.0, 6.0, 13.0, 20.0, 30.0][bar]
			var tall := 6.0 + bar * 4.5
			draw_rect(Rect2(x + 42 + bar * 9, y + 28 - tall, 6, tall), tier if lit else Color(1, 1, 1, 0.18))
		var level := "%.0f dBm, %+.0f dB margin" % [r["dbm_at_a"], margin] if is_finite(margin) else ("no repeater" if r.has("via") else "does not transmit here")
		if r.get("via", "") != "" and margin < EnvSettings.marginal_db():
			level = "Not heard. %s" % r["cause"]
		draw_string(font, Vector2(x + 96, y + 17), level, HORIZONTAL_ALIGNMENT_LEFT, w - 100, 14)
		draw_string(font, Vector2(x + 96, y + 36), "%s   %s at %03d°" % ["Through %s" % r["via"] if r.get("via", "") != "" else LineOfSight.status_names()[r["los"]["status"]], Units.distance(r["distance_m"]), roundi(_bearing(r)) % 360], HORIZONTAL_ALIGNMENT_LEFT, w - 100, 14, Color(1, 1, 1, 0.8))
		y += 62
