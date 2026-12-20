class_name UIPanel
extends CanvasLayer
## Lays out everything on screen. It only emits signals; main.gd does the work.

signal terrain_requested(options: Dictionary)
signal dem_chosen(json_path: String)
signal tiles_chosen(paths: PackedStringArray)
signal overlay_toggled(param: StringName, enabled: bool)
signal top_down_toggled(enabled: bool)
signal spin_pressed
signal fly_pressed
signal hide_gps_toggled
signal reset_view_pressed
signal place_toggled(enabled: bool)
signal place_repeater_toggled(enabled: bool)
signal simulate_pressed
signal view_from_here_pressed
signal follow_pressed
signal delete_pressed
signal view_changed          ## Any purely visual option changed.
signal coverage_setup_changed
signal csv_path_chosen(path: String)
signal reset_confirmed
signal show_all_pressed
signal bubbles_toggled(labels: Array, on: bool)  ## Show or hide these stations' bubbles.
signal gps_dropped(lat: float, lon: float, text: String, what: PinKind)
signal forget_away_pressed     ## Delete the stations that are not on this map.
signal pin_action(index: int, action: StringName)  ## go, person, repeater or remove

enum Source { FLAT, MOUNTAINOUS, REAL }
enum PinKind { PIN, PERSON, REPEATER }
enum CoverageMode { OFF, SIGNAL, SIGHT }

const RESULTS_HEIGHT := 270.0

const SAMPLE_DEM := "res://data/augusta_va.json"
const HOW_TO_DOWNLOAD := "On the USGS site: zoom to your area, tick Elevation Products (3DEP), then 1/3 arc-second DEM (or 1 arc-second), press Search Products, and download one GeoTIFF. Several results for the same tile are just different years: take the newest. Open the file here and the whole tile loads, every sample of it. If your area crosses a tile edge, download the neighbors too and select them together."
const DOWNLOAD_URL := "https://apps.nationalmap.gov/downloader/"
const SIZES_MI: Array[int] = [3, 6, 12, 25]
const RADII_MI: Array[int] = [3, 6, 12, 25, 0]  ## 0 = whole map.
const GRIDS: Array[int] = [64, 128, 192, 256, 384]

var overlay := MapOverlay.new()
var environment := EnvironmentPanel.new()
var station := StationPanel.new()
var results := ResultsPanel.new()
var hud := Hud.new()
var methods := MethodsPage.new()

# View options, read by main.gd.
var coverage_mode := CoverageMode.SIGNAL
var coverage_station := 0    ## 0 = strongest of all, else station number.
var coverage_opacity := 0.65
var hatch := true
var radius_mi := 12
var grid := 128
var receiver_type := Regulations.Radio.HANDHELD
var show_patterns := true
var pattern_lines := false
var bubble_opacity := 0.15
var hide_gps := true         ## Keeps coordinates off the screen, for videos and demos.
var pattern_reach := true    ## Bubbles show calculated reach, not just antenna shape.
var pattern_size_m := 600.0
var show_fresnel := false

var _source: OptionButton
var _size: OptionButton
var _seed: SpinBox
var _relief: UiKit.SliderRow
var _procedural_box := VBoxContainer.new()
var _mountain_box := VBoxContainer.new()
var _real_box := VBoxContainer.new()
var _info := UiKit.note()
var _cursor := Label.new()
var _status := Label.new()
var _top_down: CheckButton
var _open_dialog := FileDialog.new()
var _save_dialog := FileDialog.new()
var _loading := PanelContainer.new()
var _loading_title := Label.new()
var _loading_bar := ProgressBar.new()
var _loading_detail := Label.new()
var _welcome := PanelContainer.new()
var spot_problem := Callable()  ## Set by main.gd: (lat, lon) -> what is wrong, or "".
var _reset_dialog := ConfirmationDialog.new()
var _view_controls := {}  ## Name -> control on the View tab, for saving.
var _gps_dialog := ConfirmationDialog.new()
var _gps_text := LineEdit.new()
var _gps_name := LineEdit.new()
var _gps_kind: OptionButton
var _gps_note := UiKit.note()
var _focus_off: Button
var _heat_button: Button
var _spin: Button
var _fly: Button
var _colors: OptionButton
var _last_colors := CoverageMode.SIGNAL  ## What "Show heat map" goes back to.
var _bubble_list := HFlowContainer.new()
var _pin_box := VBoxContainer.new()
var _away_box := VBoxContainer.new()
var _away_note := UiKit.note()
var _side: PanelContainer
var _tabs := TabContainer.new()
var _toolbar := HBoxContainer.new()
var _place: Button
var _place_repeater: Button
var _simulate: Button
var _person_buttons: Array[Button] = []
var _progress := ProgressBar.new()
var _stale := PanelContainer.new()
var _legend := PanelContainer.new()
var _legend_text := RichTextLabel.new()
var _coverage_pick: OptionButton


func _ready() -> void:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = UiKit.theme()
	add_child(root)
	for layer: Control in [overlay, hud]:
		layer.set_anchors_preset(Control.PRESET_FULL_RECT)
		layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		root.add_child(layer)
	hud.visible = false
	_build_side(root)
	_build_top(root)
	_build_legend(root)
	_spin = UiKit.button("▶ Rotate", func() -> void: spin_pressed.emit(), "Turns the map clockwise, once around a minute. You can still zoom, pan and turn it yourself.")
	_spin.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_spin.offset_left = -108  # centered under the compass
	_spin.offset_right = -12
	_spin.offset_top = 112
	root.add_child(_spin)
	_fly = UiKit.button("▶ Fly", func() -> void: fly_pressed.emit(), "Flies 15 ft up along the link picked in the link table, back and forth. Take over any time with W A S D. With no link, you fly freely.")
	_fly.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_fly.offset_left = -108
	_fly.offset_right = -12
	_fly.offset_top = 146
	root.add_child(_fly)
	results.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	results.offset_left = 12
	results.offset_right = -12
	results.offset_top = -RESULTS_HEIGHT - 12
	results.offset_bottom = -12
	results.visible = false
	results.export_pressed.connect(func() -> void: _save_dialog.popup_centered_ratio(0.6))
	# The side panel shortens to make room for the results.
	results.visibility_changed.connect(func() -> void:
		var used := RESULTS_HEIGHT + 8.0 if results.visible else 0.0
		_side.offset_bottom = -12.0 - used
		overlay.bottom_inset = used)
	root.add_child(results)
	_build_loading(root)
	_build_welcome(root)
	_build_dialogs()
	add_child(methods)
	_refresh_source()


# --- Calls from main.gd ---------------------------------------------------

func terrain_options() -> Dictionary:
	return {
		"source": _source.selected,
		"size_m": SIZES_MI[_size.selected] * Units.METERS_PER_MILE,
		"seed": int(_seed.value),
		"relief_m": _relief.slide.value * Units.METERS_PER_FOOT,
	}


func show_terrain_info(t: TerrainData, contour_m: float) -> void:
	var s := t.size_m() / Units.METERS_PER_MILE
	var text := "%s\nMap size: %.1f x %.1f mi\n" % [t.title, s.x, s.y]
	if not t.geo.is_empty() and not hide_gps:
		text += "Center: %s\n" % Gps.describe(t.geo["lat"], t.geo["lon"])
	text += "Elevation: %s to %s (relief %s)\n" % [Units.feet(t.min_m), Units.feet(t.max_m), Units.feet(t.max_m - t.min_m)]
	text += "Elevation sample every %s" % Units.feet(t.cell_m)
	if t.max_m - t.min_m > 1.0:
		text += "\nContour lines every %s" % Units.feet(contour_m)
	_info.text = text


func set_cursor_text(text: String) -> void:
	_cursor.text = text


func set_status(message: String, is_error: bool = false) -> void:
	_status.text = message
	_status.visible = not message.is_empty()
	_status.modulate = Color(1.0, 0.6, 0.5) if is_error else Color(0.75, 0.85, 1.0)


func set_spinning(on: bool) -> void:
	_spin.text = "■ Stop" if on else "▶ Rotate"


func set_top_down(enabled: bool) -> void:
	_top_down.set_pressed_no_signal(enabled)


func set_placing(person: bool, repeater: bool) -> void:
	_place.set_pressed_no_signal(person)
	_place_repeater.set_pressed_no_signal(repeater)


func set_progress(fraction: float) -> void:
	_progress.visible = fraction >= 0.0
	_progress.value = fraction * 100.0
	_simulate.disabled = fraction >= 0.0


func set_stale(on: bool) -> void:
	_stale.visible = on


func show_person(person: Person, switch_tab: bool) -> void:
	station.edit(person)
	for b in _person_buttons:
		b.disabled = person == null
	if switch_tab and person != null:
		_tabs.current_tab = 2


func set_first_person(on: bool) -> void:
	hud.visible = on
	_side.visible = not on
	_toolbar.visible = not on
	_spin.visible = not on
	_fly.visible = not on
	_legend.visible = false if on else _legend.has_meta(&"ready")
	if on:
		results.visible = false


func show_coverage(heat: Heatmap) -> void:
	_coverage_pick.clear()
	if heat == null or heat.dbm.is_empty():
		_legend.remove_meta(&"ready")
		_legend.visible = false
		return
	_coverage_pick.add_item("Strongest of all")
	for text in heat.names:
		_coverage_pick.add_item(text)
	coverage_station = mini(coverage_station, heat.names.size())
	_coverage_pick.select(coverage_station)
	_legend.set_meta(&"ready", true)
	_legend.visible = not hud.visible
	update_legend(heat)


func update_legend(heat: Heatmap) -> void:
	var s := heat.budget.sensitivity
	var text := ""
	if coverage_mode == CoverageMode.OFF:
		text = "Heat map hidden"
	elif coverage_mode == CoverageMode.SIGHT:
		text = "[color=#4dbff2]■[/color] Clear view\n[color=#8c9ef2]■[/color] View, Fresnel zone clipped\n[color=#6b5f78]■[/color] In a terrain shadow"
	else:
		text = "[color=#2ecc70]■[/color] Strong: above %.0f dBm\n" % (s + EnvSettings.strong_db())
		text += "[color=#f2d940]■[/color] Usable: above %.0f dBm\n" % (s + EnvSettings.usable_db())
		text += "[color=#f28026]■[/color] Marginal: above %.0f dBm\n" % (s + EnvSettings.marginal_db())
		text += "[color=#6b5f78]■[/color] None\nStriped: no line of sight"
		if coverage_station > 0:
			text += "\nUsable or better: %.0f%% of the area" % heat.percent_covered(coverage_station - 1, EnvSettings.usable_db())
	if coverage_mode != CoverageMode.OFF:
		text += ("\nSent from: %s, %s up" if coverage_station > heat.stations.size() else "\nHeard on: %s, %s up") % [Regulations.radio_names()[heat.receiver.radio].to_lower(), Units.feet_inches(heat.receiver.antenna_height_m)]
	if show_patterns and pattern_reach:
		if heat.budget.duplex:
			text += "\n[b]Bubbles:[/b] if the repeater is inside A's bubble, it can hear A. Everyone inside the repeater's bubble then hears A."
		else:
			text += "\n[b]Bubbles:[/b] if B is inside A's bubble, B can hear A. To talk both ways, each must be inside the other's."
	_legend_text.text = text


# --- Layout ---------------------------------------------------------------

func _build_side(root: Control) -> void:
	_side = PanelContainer.new()
	_side.set_anchors_and_offsets_preset(Control.PRESET_LEFT_WIDE)
	_side.offset_left = 12
	_side.offset_top = 12
	_side.offset_right = 360
	_side.offset_bottom = -12
	root.add_child(_side)
	var column := VBoxContainer.new()
	_side.add_child(UiKit.pad(column, 8))
	_tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tabs.get_tab_bar().focus_mode = Control.FOCUS_NONE
	column.add_child(_tabs)
	_tab("Terrain", _build_terrain())
	_tab("Area", environment)
	_tab("Station", station, station.title)
	var view_tab := _build_view()
	_find_view_controls(view_tab)
	_tab("View", view_tab)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.visible = false
	column.add_child(_status)
	_cursor.add_theme_font_size_override("font_size", 13)
	_cursor.text = "\n"
	column.add_child(_cursor)


## pinned, if given, stays in view above the part that scrolls.
func _tab(title: String, content: Control, pinned: Control = null) -> void:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	var padded := UiKit.pad(content, 8)
	padded.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(padded)
	var page: Control = scroll
	if pinned != null:
		page = VBoxContainer.new()
		page.add_child(UiKit.pad(pinned, 8))
		scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		page.add_child(scroll)
	page.name = title
	_tabs.add_child(page)


func _build_terrain() -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	_source = UiKit.options(["Flat", "Mountainous", "Real elevation data"], Source.REAL, func(i: int) -> void:
		_refresh_source()
		if i == Source.REAL:
			open_files()
		else:
			_request())
	UiKit.section(box, "Map source")
	box.add_child(UiKit.row("Source", _source))

	_size = UiKit.options(SIZES_MI.map(func(mi: int) -> String: return "%d x %d miles" % [mi, mi]), 2, func(_i: int) -> void: _request())
	_procedural_box.add_child(UiKit.row("Map size", _size))
	_seed = UiKit.number(0, 999999, 1, 7, func(_v: float) -> void: pass)
	_mountain_box.add_child(UiKit.row("Seed", _seed, "The same seed always makes the same land, so you can share it."))
	_relief = UiKit.slider("Relief: %d ft", 150, floorf(Units.to_feet(TerrainGenerator.max_relief_m()) / 10.0) * 10.0, 10, 1310, func(_v: float) -> void: pass,
			"Height from the lowest valley to the highest peak. Press Regenerate to apply.")
	_mountain_box.add_child(_relief)
	var buttons := HBoxContainer.new()
	buttons.add_child(UiKit.button("Regenerate", _request))
	buttons.add_child(UiKit.button("Random seed", func() -> void:
		_seed.value = randi_range(0, 999999)
		_request()))
	_mountain_box.add_child(buttons)
	_procedural_box.add_child(_mountain_box)
	box.add_child(_procedural_box)

	_real_box.add_child(UiKit.button("Load sample: Augusta County, Virginia", func() -> void: dem_chosen.emit(SAMPLE_DEM)))
	_real_box.add_child(UiKit.button("Get elevation data (opens browser)", func() -> void: OS.shell_open(DOWNLOAD_URL), DOWNLOAD_URL))
	_real_box.add_child(UiKit.button("Open elevation file...", open_files,
			"GeoTIFF (.tif) from USGS, SRTM (.hgt), or a .json made by tools/dem_to_heightmap.py"))
	_real_box.add_child(UiKit.note(HOW_TO_DOWNLOAD))
	box.add_child(_real_box)
	UiKit.section(box, "This map")
	box.add_child(_info)
	_away_note.modulate = Color(1.0, 0.85, 0.55)
	_away_box.add_child(_away_note)
	_away_box.add_child(UiKit.button("Delete those stations", func() -> void: forget_away_pressed.emit()))
	_away_box.hide()
	box.add_child(_away_box)
	UiKit.section(box, "GPS pins")
	box.add_child(UiKit.button("Drop GPS pin...", open_gps))
	box.add_child(_pin_box)
	UiKit.section(box, "Saving and reset")
	box.add_child(UiKit.button("Reset...", func() -> void: _reset_dialog.popup_centered(Vector2i(420, 190)), "Clears everything the app remembers and starts fresh."))
	box.add_child(UiKit.note("Everything is saved by itself and comes back next time: stations, repeaters, radios, pins, the map and all settings."))
	return box


func _build_view() -> Control:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	UiKit.section(box, "Map")
	_top_down = UiKit.toggle("Top-down (T)", false, func(on: bool) -> void: top_down_toggled.emit(on))
	box.add_child(_top_down)
	box.add_child(UiKit.toggle("Hide GPS coordinates", hide_gps, func(on: bool) -> void:
		hide_gps = on
		_mask_gps_fields()
		hide_gps_toggled.emit(), "For videos and demos. Pin names and the map itself still show."))
	box.add_child(UiKit.button("Show whole map (Home)", func() -> void: reset_view_pressed.emit()))
	for item: Array in [["Contour lines", &"show_contours"], ["Woods, towns and water", &"show_cover"]]:
		box.add_child(UiKit.toggle(item[0], true, func(on: bool) -> void: overlay_toggled.emit(item[1], on)))
	box.add_child(UiKit.toggle("1 mile grid", true, func(on: bool) -> void: overlay_toggled.emit(&"show_grid", on), "Every fifth line is heavier."))
	box.add_child(UiKit.toggle("Borders", true, func(on: bool) -> void: overlay.show_borders = on))
	box.add_child(UiKit.toggle("Elevations on tags and obstructions", true, func(on: bool) -> void: overlay.show_elevation = on,
			"Ground elevation beside stations and pins, and at the top of a hill that blocks a link."))
	box.add_child(UiKit.toggle("Line of sight (link lines)", true, func(on: bool) -> void: overlay.show_links = on))
	box.add_child(UiKit.toggle("Radio horizon of selected station", false, func(on: bool) -> void: overlay.show_horizon = on,
			"How far this antenna could see over a perfectly smooth earth."))
	box.add_child(UiKit.toggle("Fresnel zones", false, func(on: bool) -> void:
		show_fresnel = on
		view_changed.emit(), "The football-shaped space around a link that should be kept clear."))

	UiKit.section(box, "RF bubbles")
	box.add_child(UiKit.toggle("Show", show_patterns, func(on: bool) -> void:
		show_patterns = on
		view_changed.emit()))
	box.add_child(_bubble_list)
	show_bubble_list([])
	box.add_child(UiKit.toggle("Wireframe", pattern_lines, func(on: bool) -> void:
		pattern_lines = on
		view_changed.emit()))
	box.add_child(UiKit.slider("Bubble opacity: %d%%", 0, 80, 1, bubble_opacity * 100.0, func(v: float) -> void:
		bubble_opacity = v / 100.0
		view_changed.emit(), "How solid the bubbles look. Higher is easier to see, but tints the coverage colors underneath. The outline always shows."))
	var size_row := UiKit.slider("Drawn size at 50 W: %d ft", 20, 10000, 20, Units.to_feet(pattern_size_m), func(v: float) -> void:
		pattern_size_m = v * Units.METERS_PER_FOOT
		view_changed.emit(), "For looks only: the shape is the point, not the edge. More gain flattens the shape. More power makes it bigger.")
	size_row.visible = not pattern_reach
	box.add_child(UiKit.row("Shows", UiKit.options(["Real reach", "Antenna shape"], 0 if pattern_reach else 1, func(i: int) -> void:
		pattern_reach = i == 0
		size_row.visible = not pattern_reach
		view_changed.emit()), "Real reach: anyone inside A's bubble can hear A. Needs a simulation. Antenna shape: only which way the antenna sends; its size means nothing."))
	box.add_child(size_row)

	UiKit.section(box, "Coverage map")
	_colors = UiKit.options(["Off", "Signal level", "Line of sight only"], coverage_mode, func(i: int) -> void:
		coverage_mode = i as CoverageMode
		if coverage_mode != CoverageMode.OFF:
			_last_colors = coverage_mode
		_heat_button.text = "Show heat map" if coverage_mode == CoverageMode.OFF else "Hide heat map"
		view_changed.emit())
	box.add_child(UiKit.row("Colors", _colors))
	box.add_child(UiKit.toggle("Stripe areas without line of sight", hatch, func(on: bool) -> void:
		hatch = on
		view_changed.emit()))
	box.add_child(UiKit.slider("Opacity: %.2f", 0.1, 1.0, 0.05, coverage_opacity, func(v: float) -> void:
		coverage_opacity = v
		view_changed.emit()))
	box.add_child(UiKit.row("Area", UiKit.options(RADII_MI.map(func(mi: int) -> String: return "%d mi around stations" % mi if mi > 0 else "Whole map"), 2, func(i: int) -> void:
		radius_mi = RADII_MI[i]
		coverage_setup_changed.emit())))
	box.add_child(UiKit.row("Detail", UiKit.options(GRIDS.map(func(n: int) -> String: return "%d x %d" % [n, n]), 1, func(i: int) -> void:
		grid = GRIDS[i]
		coverage_setup_changed.emit()), "More squares take longer."))
	box.add_child(UiKit.row("Heard on", UiKit.options(["Handheld", "Mobile", "Base"], 0, func(i: int) -> void:
		receiver_type = i as Regulations.Radio
		coverage_setup_changed.emit()), "The radio assumed at every square of the map."))
	return box


func _build_top(root: Control) -> void:
	var column := VBoxContainer.new()
	column.set_anchors_and_offsets_preset(Control.PRESET_TOP_WIDE)
	column.offset_left = 372
	column.offset_right = -120
	column.offset_top = 12
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.alignment = BoxContainer.ALIGNMENT_BEGIN
	root.add_child(column)
	_toolbar.alignment = BoxContainer.ALIGNMENT_CENTER
	_toolbar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(_toolbar)
	_place = UiKit.button("Place station (P)", func() -> void: pass, "Then click the map. Press P or Esc to stop.")
	_place.toggle_mode = true
	_place.toggled.connect(func(on: bool) -> void: place_toggled.emit(on))
	_toolbar.add_child(_place)
	_place_repeater = UiKit.button("Place repeater", func() -> void: pass, "Then click the map. High ground works best.")
	_place_repeater.toggle_mode = true
	_place_repeater.toggled.connect(func(on: bool) -> void: place_repeater_toggled.emit(on))
	_toolbar.add_child(_place_repeater)
	_toolbar.add_child(UiKit.button("Drop GPS pin", open_gps, "Paste coordinates from Google Maps or another mapping tool."))
	_person_buttons = [
		UiKit.button("View from here (F)", func() -> void: view_from_here_pressed.emit()),
		UiKit.button("Follow", func() -> void: follow_pressed.emit()),
		UiKit.button("Delete (Del)", func() -> void: delete_pressed.emit()),
	]
	for b in _person_buttons:
		b.disabled = true
		_toolbar.add_child(b)
	_simulate = UiKit.button("Simulate", func() -> void: simulate_pressed.emit())
	_simulate.add_theme_color_override("font_color", Color(0.45, 1.0, 0.6))
	_toolbar.add_child(_simulate)
	_toolbar.add_child(UiKit.button("Methods", func() -> void: methods.open(), "Models used, sources and limits."))
	_progress.custom_minimum_size = Vector2(130, 0)
	_progress.visible = false
	_progress.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	column.add_child(_progress)

	var notice := Label.new()
	notice.text = "Results are estimates, not guarantees. Real-world range will differ."
	notice.add_theme_color_override("font_color", Color(1.0, 0.87, 0.5))
	notice.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	notice.add_theme_constant_override("outline_size", 6)
	notice.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	notice.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(notice)

	_stale.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_stale.visible = false
	var row := HBoxContainer.new()
	var text := Label.new()
	text.text = "Something changed, so these results are out of date (stale)."
	text.add_theme_color_override("font_color", Color(1.0, 0.75, 0.35))
	row.add_child(text)
	row.add_child(UiKit.button("Re-simulate", func() -> void: simulate_pressed.emit()))
	_stale.add_child(UiKit.pad(row, 5))
	column.add_child(_stale)


func _build_legend(root: Control) -> void:
	_legend.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	_legend.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	_legend.offset_top = 186
	_legend.offset_right = -12
	_legend.offset_left = -262
	_legend.visible = false
	root.add_child(_legend)
	var box := VBoxContainer.new()
	_legend.add_child(UiKit.pad(box, 8))
	_coverage_pick = UiKit.options([], -1, func(i: int) -> void:
		coverage_station = i
		view_changed.emit())
	box.add_child(_coverage_pick)
	_legend_text.bbcode_enabled = true
	_legend_text.fit_content = true
	_legend_text.scroll_active = false
	_legend_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_legend_text.add_theme_font_size_override("normal_font_size", 14)
	_legend_text.custom_minimum_size.x = 232
	box.add_child(_legend_text)
	_focus_off = UiKit.button("Show all links", func() -> void: show_all_pressed.emit(), "Only one link is showing now.")
	_focus_off.hide()
	box.add_child(_focus_off)
	box.add_child(UiKit.button("Show link table", func() -> void: results.show()))
	# Works the Colors menu on the View tab, so the two always agree.
	_heat_button = UiKit.button("Hide heat map", func() -> void:
		var mode := _last_colors if coverage_mode == CoverageMode.OFF else CoverageMode.OFF
		_colors.select(mode)
		_colors.item_selected.emit(mode), "Shows or hides the coverage colors on the ground.")
	box.add_child(_heat_button)


## Opens the box for pasting coordinates.
func open_gps() -> void:
	_gps_text.text = ""
	_gps_name.text = ""
	_gps_kind.select(PinKind.PIN)
	_check_gps("")
	_gps_dialog.popup_centered(Vector2i(460, 250))
	_gps_text.grab_focus()


func _build_gps_dialog() -> void:
	_gps_dialog.title = "Drop GPS pin"
	_gps_dialog.ok_button_text = "Drop"
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	box.add_child(UiKit.note("In Google Maps, right-click a spot and click the numbers at the top to copy them. Then paste here. Degrees, minutes and seconds and full map links work too."))
	_gps_text.placeholder_text = "38.1496, -79.0717"
	_gps_text.text_changed.connect(_check_gps)
	box.add_child(UiKit.row("Coordinates", _gps_text))
	_gps_name.placeholder_text = "Optional"
	_gps_name.max_length = 30
	box.add_child(UiKit.row("Name", _gps_name))
	_gps_kind = UiKit.options(["Pin only", "A station", "A repeater"], 0, func(_i: int) -> void: pass)
	box.add_child(UiKit.row("Put here", _gps_kind))
	box.add_child(_gps_note)
	_gps_dialog.add_child(box)
	_gps_dialog.register_text_enter(_gps_text)
	_gps_dialog.register_text_enter(_gps_name)
	_gps_dialog.confirmed.connect(func() -> void:
		var found := Gps.parse(_gps_text.text)
		if not _gps_dialog.get_ok_button().disabled and not found.has("error"):
			gps_dropped.emit(found["lat"], found["lon"], _gps_name.text.strip_edges(), _gps_kind.selected as PinKind))
	add_child(_gps_dialog)


## Dots instead of numbers wherever coordinates are typed in.
func _mask_gps_fields() -> void:
	_gps_text.secret = hide_gps


## Says how the pasted text was understood, before anything is dropped.
func _check_gps(text: String) -> void:
	var found := Gps.parse(text)
	var problem: String = found.get("error", "")
	if problem.is_empty():
		problem = spot_problem.call(found["lat"], found["lon"])
	_gps_note.text = problem if not problem.is_empty() else "Coordinates read, and on this map." if hide_gps else "Reads as %s" % Gps.describe(found["lat"], found["lon"])
	_gps_note.modulate = Color(1.0, 0.7, 0.55) if not problem.is_empty() and not text.is_empty() else Color.WHITE
	_gps_dialog.get_ok_button().disabled = not problem.is_empty()


func set_focused(on: bool) -> void:
	_focus_off.visible = on


## One button per station and repeater, lit while that bubble is shown.
func show_bubble_list(people: Array[Person]) -> void:
	for child in _bubble_list.get_children():
		child.queue_free()
	_bubble_list.visible = not people.is_empty()
	var labels := people.map(func(p: Person) -> String: return p.config.label)
	for p in people:
		var c := p.config
		var b := UiKit.button(c.label, func() -> void: pass, "Show or hide %s's bubble" % c.label)
		b.toggle_mode = true
		b.button_pressed = c.show_bubble
		b.custom_minimum_size.x = 40.0
		for state: String in ["normal", "hover", "pressed", "hover_pressed"]:
			var look := StyleBoxFlat.new()
			var lit := "pressed" in state
			look.bg_color = c.color.darkened(0.15 if "hover" in state else 0.0) if lit else Color(1, 1, 1, 0.12 if state == "hover" else 0.04)
			look.border_color = c.color
			look.set_border_width_all(2)
			look.set_corner_radius_all(4)
			look.set_content_margin_all(5)
			b.add_theme_stylebox_override(state, look)
		for state: String in ["font_pressed_color", "font_hover_pressed_color"]:
			b.add_theme_color_override(state, Color.BLACK)
		b.toggled.connect(func(on: bool) -> void: bubbles_toggled.emit([c.label], on))
		_bubble_list.add_child(b)
	_bubble_list.add_child(UiKit.button("All", func() -> void: bubbles_toggled.emit(labels, true)))
	_bubble_list.add_child(UiKit.button("None", func() -> void: bubbles_toggled.emit(labels, false)))


## Names the stations that were left behind on another map, if any.
func show_away(labels: Array) -> void:
	_away_box.visible = not labels.is_empty()
	_away_note.text = "Placed outside this map, so not shown: %s. They come back when you load a map that covers them." % ", ".join(labels)


## Lists the pins under the button. "away" marks pins that are not on this map.
func show_pins(pins: Array[Dictionary]) -> void:
	for child in _pin_box.get_children():
		child.queue_free()
	for k in pins.size():
		var pin := pins[k]
		_pin_box.add_child(UiKit.note("%s%s\n%s" % [pin["name"], " (not on this map)" if pin["away"] else "", "GPS hidden" if hide_gps else Gps.describe(pin["lat"], pin["lon"])]))
		var buttons := HBoxContainer.new()
		for item: Array in [["Go", &"go"], ["+ Station", &"person"], ["+ Repeater", &"repeater"], ["Remove", &"remove"]]:
			var b := UiKit.button(item[0], func() -> void: pin_action.emit(k, item[1]))
			b.disabled = pin["away"] and item[1] != &"remove"
			buttons.add_child(b)
		_pin_box.add_child(buttons)


# --- Remembering the View tab ----------------------------------------------

## Finds each setting on the View tab and names it by its label.
func _find_view_controls(box: Control) -> void:
	for node in box.get_children():
		if node is UiKit.SliderRow:
			_view_controls[node.template] = node.slide
		elif node is CheckButton and node != _top_down:  # that belongs to the camera
			_view_controls[node.text] = node
		elif node is HBoxContainer and node.get_child_count() == 2 and node.get_child(1) is OptionButton:
			_view_controls[(node.get_child(0) as Label).text] = node.get_child(1)


## Which tab is open, by number.
var tab: int:
	get: return _tabs.current_tab
	set(v): _tabs.current_tab = clampi(v, 0, _tabs.get_tab_count() - 1)


func view_settings() -> Dictionary:
	var settings := {}
	for key: String in _view_controls:
		var c: Control = _view_controls[key]
		settings[key] = c.button_pressed if c is CheckButton else (float(c.selected) if c is OptionButton else c.value)
	return settings


## Sets each control as if the user had, so everything that follows from it
## happens too. Unknown or unsuitable values are skipped.
func restore_view_settings(saved: Dictionary) -> void:
	for key: String in _view_controls:
		var c: Control = _view_controls[key]
		var value: Variant = saved.get(key, saved.get(key.replace("station", "person")))
		if c is CheckButton and value is bool:
			c.button_pressed = value
		elif c is OptionButton and value is float and int(value) >= 0 and int(value) < c.item_count:
			if c.selected != int(value):
				c.select(int(value))
				c.item_selected.emit(int(value))
		elif c is HSlider and value is float:
			c.value = value


## Makes the Terrain tab match the map that was loaded.
func show_source(source: Dictionary) -> void:
	_source.select(source["source"] if source["kind"] == "made" else Source.REAL)
	if source["kind"] == "made":
		for k in SIZES_MI.size():
			if absf(SIZES_MI[k] * Units.METERS_PER_MILE - source["size_m"]) < 1.0:
				_size.select(k)
		_seed.set_value_no_signal(source["seed"])
		_relief.slide.value = Units.to_feet(source["relief_m"])
	_refresh_source()


func _build_dialogs() -> void:
	_reset_dialog.title = "Reset the app?"
	_reset_dialog.ok_button_text = "Reset"
	_reset_dialog.dialog_autowrap = true
	_reset_dialog.dialog_text = "This removes all GPS pins, stations and repeaters, puts every setting and the view back to the start, and loads the Augusta County sample. It cannot be undone. Your own files are not touched."
	_reset_dialog.confirmed.connect(func() -> void: reset_confirmed.emit())
	add_child(_reset_dialog)
	_build_gps_dialog()
	_open_dialog.file_mode = FileDialog.FILE_MODE_OPEN_FILES
	_open_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_open_dialog.use_native_dialog = true
	_open_dialog.filters = PackedStringArray(["*.tif,*.tiff,*.hgt,*.json;Elevation files"])
	_open_dialog.files_selected.connect(choose_files)
	add_child(_open_dialog)

	_save_dialog.file_mode = FileDialog.FILE_MODE_SAVE_FILE
	_save_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_save_dialog.use_native_dialog = true
	_save_dialog.filters = PackedStringArray(["*.csv;CSV table"])
	_save_dialog.current_file = "radio_links.csv"
	_save_dialog.file_selected.connect(func(path: String) -> void: csv_path_chosen.emit(path))
	add_child(_save_dialog)



func open_files() -> void:
	_open_dialog.popup_centered_ratio(0.7)


## Loads the files: a .json as it is, downloaded tiles whole.
func choose_files(paths: PackedStringArray) -> void:
	if paths.is_empty():
		return
	if paths[0].get_extension().to_lower() == "json":
		dem_chosen.emit(paths[0])
		return
	var found := DemImport.inspect(paths)
	if found.has("error"):
		set_status(found["error"], true)
		return
	tiles_chosen.emit(paths)


## The box in the middle of the screen while a map loads. fraction < 0 means
## "busy, but no telling how far along".
func show_loading(title: String, fraction: float, detail: String) -> void:
	_welcome.hide()
	_loading.show()
	_loading_title.text = title
	_loading_bar.indeterminate = fraction < 0.0
	if fraction >= 0.0:
		_loading_bar.value = fraction * 100.0
	_loading_detail.text = detail


func hide_loading() -> void:
	_loading.hide()


## Shown while there is no map at all.
func show_welcome(on: bool) -> void:
	_welcome.visible = on
	if on:
		tab = 0


func _build_loading(root: Control) -> void:
	_loading.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_loading.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_loading.grow_vertical = Control.GROW_DIRECTION_BOTH
	_loading.custom_minimum_size = Vector2(480, 0)
	_loading.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_loading.hide()
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	_loading_title.add_theme_font_size_override("font_size", 20)
	_loading_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(_loading_title)
	_loading_bar.custom_minimum_size = Vector2(440, 26)
	_loading_bar.show_percentage = true
	box.add_child(_loading_bar)
	_loading_detail.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_loading_detail.modulate = Color(0.8, 0.85, 0.95)
	box.add_child(_loading_detail)
	_loading.add_child(UiKit.pad(box, 18))
	root.add_child(_loading)


func _build_welcome(root: Control) -> void:
	_welcome.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_welcome.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_welcome.grow_vertical = Control.GROW_DIRECTION_BOTH
	_welcome.custom_minimum_size = Vector2(520, 0)
	_welcome.hide()
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	var title := Label.new()
	title.text = "Load elevation data to start"
	title.add_theme_font_size_override("font_size", 22)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(title)
	var how := UiKit.note(HOW_TO_DOWNLOAD)
	how.custom_minimum_size.x = 480
	box.add_child(how)
	var open := UiKit.button("Open elevation file...", open_files, "GeoTIFF (.tif) from USGS, SRTM (.hgt), or a .json made by tools/dem_to_heightmap.py")
	open.add_theme_font_size_override("font_size", 18)
	box.add_child(open)
	box.add_child(UiKit.button("Get elevation data (opens browser)", func() -> void: OS.shell_open(DOWNLOAD_URL), DOWNLOAD_URL))
	_welcome.add_child(UiKit.pad(box, 20))
	root.add_child(_welcome)


func _request() -> void:
	_seed.apply()  # accept a number that was typed without pressing Enter
	terrain_requested.emit(terrain_options())


func _refresh_source() -> void:
	_procedural_box.visible = _source.selected != Source.REAL
	_mountain_box.visible = _source.selected == Source.MOUNTAINOUS
	_real_box.visible = _source.selected == Source.REAL
