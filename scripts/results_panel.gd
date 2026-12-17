class_name ResultsPanel
extends PanelContainer
## Table of every pair of stations, with the path profile beside it.

signal link_chosen(index: int)
signal link_clicked(index: int)  ## Clicked in the table, not just selected by the app.
signal show_all_pressed
signal export_pressed

const COLUMNS: Array[String] = ["Link", "Distance", "Signal (dBm)", "Margin (dB)", "Line of sight", "Trees", "Main loss", "Verdict", "No repeater"]
const WIDTHS: Array[int] = [60, 66, 98, 84, 186, 56, 122, 88]
const REPEATER_WIDTHS: Array[int] = [88, 62, 80, 76, 96, 54, 124, 80, 84]

var profile := ProfileViewer.new()

var _table := Tree.new()
var _title := Label.new()
var _show_all: Button
var _split := HBoxContainer.new()
var _links: Array[Dictionary] = []


func _ready() -> void:
	var rows := VBoxContainer.new()
	add_child(UiKit.pad(rows, 8))
	var bar := HBoxContainer.new()
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title.clip_text = true
	bar.add_child(_title)
	_show_all = UiKit.button("Show all links", func() -> void: show_all_pressed.emit())
	_show_all.hide()
	bar.add_child(_show_all)
	bar.add_child(UiKit.button("Export CSV...", func() -> void: export_pressed.emit(), "Saves the link table, and the coverage map beside it."))
	bar.add_child(UiKit.button("Close", hide))
	rows.add_child(bar)

	_split.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rows.add_child(_split)
	_table.columns = COLUMNS.size() - 1
	_table.column_titles_visible = true
	_table.hide_root = true
	_table.select_mode = Tree.SELECT_ROW
	_table.focus_mode = Control.FOCUS_NONE
	_table.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_table.size_flags_stretch_ratio = 1.0
	_table.add_theme_font_size_override("font_size", 13)
	_table.add_theme_font_size_override("title_button_font_size", 12)
	_set_up_columns()
	_table.item_selected.connect(func() -> void: link_chosen.emit(_table.get_selected().get_index()))
	_table.item_mouse_selected.connect(func(_at: Vector2, button: int) -> void:
		if button == MOUSE_BUTTON_LEFT:
			link_clicked.emit(_table.get_selected().get_index()))
	_table.tooltip_text = "Click a link to show only that link and its bubbles. Click it again to show all."
	_split.add_child(_table)
	profile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	profile.size_flags_stretch_ratio = 0.75
	profile.custom_minimum_size.x = 400
	profile.clip_contents = true
	_split.add_child(profile)


func _set_up_columns() -> void:
	for c in _table.columns:
		_table.set_column_title(c, COLUMNS[c])
		_table.set_column_title_alignment(c, HORIZONTAL_ALIGNMENT_LEFT)
		_table.set_column_custom_minimum_width(c, REPEATER_WIDTHS[c] if _table.columns == COLUMNS.size() else WIDTHS[c])
		_table.set_column_expand(c, c in [4, 6])


func show_links(links: Array[Dictionary], confidence: String, f_mhz: float) -> void:
	_links = links
	# The last column compares with no repeater, so it is only for repeater channels.
	_table.columns = COLUMNS.size() if links.any(func(r: Dictionary) -> bool: return r.has("via")) else COLUMNS.size() - 1
	_set_up_columns()
	_title.text = "%.4f MHz, at %s. Estimates, not guarantees." % [f_mhz, confidence]
	_table.clear()
	var root := _table.create_item()
	for r in links:
		var item := _table.create_item(root)
		var cells := row_text(r)
		for c in cells.size():
			item.set_text(c, cells[c])
			item.set_tooltip_text(c, cells[c])
		if r.has("direct"):
			item.set_custom_color(8, LinkBudget.tier_color(r["direct"]["margin"]))
		item.set_custom_color(7, LinkBudget.tier_color(r["margin"]))


func set_focused(on: bool) -> void:
	_show_all.visible = on


func select(index: int) -> void:
	if index >= 0 and index < _links.size():
		_table.get_root().get_child(index).select(0)


static func row_text(r: Dictionary) -> PackedStringArray:
	var los: Dictionary = r["los"]
	var sight: String = LineOfSight.status_names()[los["status"]]
	if los["status"] == LineOfSight.Status.BLOCKED:
		sight += ", %s hill at %s" % [Units.feet(los["above_line_m"]), Units.distance(los["worst_index"] * r["step_m"])]
	var cells := PackedStringArray([
		"%s - %s" % [r["a"], r["b"]] + (" by %s" % r["via"] if r.has("via") else ""),
		Units.distance(r["distance_m"], 2),
		"%s / %s" % [_dbm(r["dbm_at_b"]), _dbm(r["dbm_at_a"])],
		"%s / %s" % [_dbm(r["margin_ab"]), _dbm(r["margin_ba"])],
		sight,
		"%.1f dB" % r["vegetation"],
		r["cause"],
		r["verdict"],
	])
	if r.has("direct"):
		cells[4] = "Direct: " + cells[4].to_lower()
		cells.append(r["direct"]["verdict"])
	return cells


static func _dbm(v: float) -> String:
	return "%.0f" % v if is_finite(v) else "off"


static func to_csv(links: Array[Dictionary], confidence: String, f_mhz: float) -> String:
	var lines := PackedStringArray([
		"# Estimates, not guarantees. Frequency: %.4f MHz. Confidence: %s" % [f_mhz, confidence.replace(",", ";")],
		"from,to,distance_miles,dbm_at_to,dbm_at_from,margin_at_to_db,margin_at_from_db,line_of_sight,obstruction_miles_from_start,obstruction_height_above_line_ft,free_space_db,terrain_db,vegetation_db,surroundings_db,cable_db,main_loss,verdict,via_repeater,verdict_without_repeater"])
	for r in links:
		var los: Dictionary = r["los"]
		var blocked: bool = los["status"] == LineOfSight.Status.BLOCKED
		lines.append(",".join(PackedStringArray([
			r["a"], r["b"], "%.3f" % Units.to_miles(r["distance_m"]),
			_number(r["dbm_at_b"]), _number(r["dbm_at_a"]), _number(r["margin_ab"]), _number(r["margin_ba"]),
			LineOfSight.status_names()[los["status"]],
			"%.3f" % Units.to_miles(los["worst_index"] * r["step_m"]) if blocked else "",
			"%.1f" % Units.to_feet(los["above_line_m"]) if blocked else "",
			_number(r["free_space"]), _number(r["basic_loss"] - r["free_space"]), _number(r["vegetation"]),
			_number(r["clutter"]), _number(r["feed"]), r["cause"], r["verdict"],
			r.get("via", ""), r["direct"]["verdict"] if r.has("direct") else ""])))
	return "\n".join(lines) + "\n"


static func _number(v: float) -> String:
	return "%.1f" % v if is_finite(v) else ""
