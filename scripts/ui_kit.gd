class_name UiKit
extends RefCounted
## Small builders shared by the panels, so every control looks and acts alike.


const ACCENT := Color(0.36, 0.74, 1.0)


## Near-solid panels and buttons, so text stays readable over bright maps.
static func theme() -> Theme:
	var t := Theme.new()
	var panel := _flat(Color(0.12, 0.135, 0.155, 0.96), 5, 0)
	for kind: String in ["PanelContainer", "TabContainer"]:
		t.set_stylebox("panel", kind, panel)
	for kind: String in ["Button", "OptionButton"]:
		t.set_stylebox("normal", kind, _flat(Color(0.22, 0.25, 0.29), 4, 7))
		t.set_stylebox("hover", kind, _flat(Color(0.29, 0.33, 0.38), 4, 7))
		t.set_stylebox("pressed", kind, _flat(Color(0.16, 0.42, 0.62), 4, 7))
		t.set_stylebox("disabled", kind, _flat(Color(0.16, 0.18, 0.2, 0.9), 4, 7))
	return t


static func _flat(color: Color, radius: int, side_margin: int) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(radius)
	box.content_margin_left = side_margin
	box.content_margin_right = side_margin
	box.content_margin_top = side_margin * 0.5
	box.content_margin_bottom = side_margin * 0.5
	return box


static func pad(content: Control, amount: int) -> MarginContainer:
	var margin := MarginContainer.new()
	for side: String in ["left", "right", "top", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, amount)
	margin.add_child(content)
	return margin


## The title bar of a section: a colored band across the panel, so it is plain
## where one group of settings ends and the next begins.
static func heading(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", 18)
	label.add_theme_color_override("font_color", Color(0.93, 0.97, 1.0))
	label.add_theme_stylebox_override("normal", _bar(ACCENT))
	return label


static func _bar(edge: Color) -> StyleBoxFlat:
	var bar := _flat(Color(0.15, 0.29, 0.41), 3, 10)
	bar.border_color = edge
	bar.border_width_left = 5
	return bar


## Recolors the edge of a section title, to match a station.
static func tint(title: Label, edge: Color) -> void:
	title.add_theme_stylebox_override("normal", _bar(edge))


## Starts a new section: some space, then its title bar.
static func section(box: Container, text: String) -> Label:
	if box.get_child_count() > 0:
		var gap := Control.new()
		gap.custom_minimum_size.y = 8
		box.add_child(gap)
	var title := heading(text)
	box.add_child(title)
	return title


static func note(text: String = "") -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", 13)
	label.modulate = Color(1, 1, 1, 0.75)
	label.custom_minimum_size.x = 280
	return label


static func button(text: String, action: Callable, tip: String = "") -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.focus_mode = Control.FOCUS_NONE
	b.pressed.connect(action)
	return b


static func row(text: String, control: Control, tip: String = "") -> HBoxContainer:
	var box := HBoxContainer.new()
	var label := Label.new()
	label.text = text
	label.custom_minimum_size.x = 105
	label.tooltip_text = tip
	label.mouse_filter = Control.MOUSE_FILTER_STOP
	control.tooltip_text = tip
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(label)
	box.add_child(control)
	return box


static func options(names: Array, selected: int, action: Callable) -> OptionButton:
	var o := OptionButton.new()
	for n: String in names:
		o.add_item(n)
	o.select(selected)
	o.focus_mode = Control.FOCUS_NONE
	o.clip_text = true
	o.fit_to_longest_item = false
	o.item_selected.connect(action)
	return o


static func toggle(text: String, on: bool, action: Callable, tip: String = "") -> CheckButton:
	var t := CheckButton.new()
	t.text = text
	t.tooltip_text = tip
	t.focus_mode = Control.FOCUS_NONE
	t.button_pressed = on
	t.toggled.connect(action)
	return t


static func number(low: float, high: float, step: float, value: float, action: Callable) -> SpinBox:
	var s := SpinBox.new()
	s.min_value = low
	s.max_value = high
	s.step = step
	s.value = value
	s.value_changed.connect(action)
	return s


## A slider with a caption that shows its value. Use slide.set_value_no_signal()
## and then refresh_caption() to change it from code.
class SliderRow extends VBoxContainer:
	var slide := HSlider.new()
	var caption := Label.new()
	var template: String
	var feet := false  ## Slides in feet, while show_value() takes meters.

	func _init(p_template: String, low: float, high: float, step: float, value: float, action: Callable, tip: String) -> void:
		template = p_template
		add_theme_constant_override("separation", 0)
		slide.min_value = low
		slide.max_value = high
		slide.step = step
		slide.value = value
		slide.focus_mode = Control.FOCUS_NONE
		slide.scrollable = false  # the wheel scrolls the panel instead
		slide.tooltip_text = tip
		caption.tooltip_text = tip
		caption.mouse_filter = Control.MOUSE_FILTER_STOP
		slide.value_changed.connect(func(v: float) -> void:
			refresh_caption()
			action.call(v))
		add_child(caption)
		add_child(slide)
		refresh_caption()

	func refresh_caption() -> void:
		caption.text = template % (Units.feet_inches(slide.value * Units.METERS_PER_FOOT) if feet else slide.value)

	func show_value(v: float) -> void:
		slide.set_value_no_signal(Units.to_feet(v) if feet else v)
		refresh_caption()


## A slider in feet, moving an inch at a time unless told otherwise. The template
## holds one %s. value_m and what action receives are in meters.
static func feet_slider(template: String, low_ft: float, high_ft: float, value_m: float, action: Callable, tip: String = "", step_ft: float = 1.0 / 12.0) -> SliderRow:
	var s := SliderRow.new(template, low_ft, high_ft, step_ft, Units.to_feet(value_m), func(v: float) -> void: action.call(v * Units.METERS_PER_FOOT), tip)
	s.feet = true
	s.refresh_caption()
	return s


static func slider(template: String, low: float, high: float, step: float, value: float, action: Callable, tip: String = "") -> SliderRow:
	return SliderRow.new(template, low, high, step, value, action, tip)
