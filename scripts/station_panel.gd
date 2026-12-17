class_name StationPanel
extends VBoxContainer
## The band everyone uses, and the selected station's radio, antenna, cable and
## surroundings.

signal changed                ## A setting of the selected station changed.
signal band_changed(band: int)
signal channel_changed(index: int)        ## GMRS
signal frequency_changed(mhz: float)      ## Amateur bands
signal through_changed(on: bool)          ## Talk through a repeater
signal platform_changed       ## Needs the station to be set down again.
signal bubble_toggled
signal cable_table_changed

var person: Person
var group: Regulations.Group = Regulations.Group.MAIN_462

var _loading := false
var _body := VBoxContainer.new()
var _env := EnvSettings.new()
var _empty := UiKit.note("Press Place station (P), then click the map. Click a station to select it.")
var title := UiKit.heading("")  ## Which station this is. ui_panel.gd keeps it above the scrolling part.
var _band: OptionButton
var _band_note := UiKit.note()
var _channel: OptionButton
var _channel_row: Control
var _mhz: SpinBox
var _mhz_row: Control
var _mhz_note := UiKit.note()
var _through: CheckButton
var _radio: OptionButton
var _radio_row: Control
var _watts: UiKit.SliderRow
var _rule := UiKit.note()
var _antenna: OptionButton
var _override: CheckButton
var _gain: UiKit.SliderRow
var _gain_note := UiKit.note()
var _plane: OptionButton
var _height: UiKit.SliderRow
var _tilt: UiKit.SliderRow
var _platform: UiKit.SliderRow
var _cable: OptionButton
var _cable_db: SpinBox
var _length: UiKit.SliderRow
var _connectors: SpinBox
var _cable_note := UiKit.note()
var _around: OptionButton
var _clutter_on: CheckButton
var _bubble: CheckButton
var _clutter: UiKit.SliderRow
var _body_loss: UiKit.SliderRow
var _eye: UiKit.SliderRow
var _summary := UiKit.note()


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	UiKit.section(self, "Band and channel (everyone)")
	_band = UiKit.options(Regulations.band_names(), _env.band, func(i: int) -> void: band_changed.emit(i))
	add_child(UiKit.row("Band", _band, "Everyone uses the same band. Antennas, cable loss, trees, noise and the rules all follow it."))
	var names := Regulations.channels().map(func(c: Dictionary) -> String: return "%s   %.4f%s MHz" % [c["name"], c["mhz"], " / %.4f" % c["tx_mhz"] if c.has("tx_mhz") else ""])
	_channel = UiKit.options(names, _env.channel, func(i: int) -> void: channel_changed.emit(i))
	_channel_row = UiKit.row("Channel", _channel)
	add_child(_channel_row)
	_mhz = UiKit.number(0, 1000, 0.0025, 0, func(v: float) -> void:
		if not _loading:
			frequency_changed.emit(v))
	_mhz.suffix = "MHz"
	_mhz_row = UiKit.row("Frequency", _mhz, "Where everyone listens.")
	add_child(_mhz_row)
	_through = UiKit.toggle("Talk through a repeater", false, func(on: bool) -> void:
		through_changed.emit(on),
			"Everyone talks through a repeater instead of directly. On GMRS this switches between a channel and its repeater pair, such as 17 and 17R.")
	add_child(_through)
	add_child(_mhz_note)
	add_child(_band_note)
	add_child(_empty)
	_body.add_theme_constant_override("separation", 8)
	add_child(_body)

	_body.add_child(Control.new())  # so that the title gets space above it
	UiKit.section(_body, "Radio")
	_radio = UiKit.options(Regulations.radio_names().slice(0, Regulations.Radio.REPEATER), 0, func(i: int) -> void:
		person.config.apply_defaults(i as Regulations.Radio)
		edit(person)
		changed.emit())
	_radio_row = UiKit.row("Radio type", _radio, "Choosing a type also fills in typical antenna and cable settings for it.")
	_body.add_child(_radio_row)
	_bubble = UiKit.toggle("Show RF bubble", true, func(on: bool) -> void:
		if not _loading:
			person.config.show_bubble = on
			bubble_toggled.emit(), "The View tab has the same switch for everyone.")
	_body.add_child(_bubble)
	_watts = _slide("Power: %.1f W", 0.1, 50, 0.1, func(v: float) -> void: person.config.watts = v, "Transmitter output. The legal limit for this channel and radio type is applied for you.")
	_body.add_child(_rule)

	UiKit.section(_body, "Antenna")
	_antenna = _choose("Type", AntennaPattern.types(_env.band).map(func(a: Dictionary) -> String: return a["name"]), func(i: int) -> void: person.config.antenna = i, "Typical lengths and gains for the band in use. Check the maker's figures for a real antenna.")
	_plane = _choose("Ground plane", AntennaPattern.ground_plane_names(), func(i: int) -> void: person.config.ground_plane = i as AntennaPattern.GroundPlane,
			"Metal under the antenna. 1/4 and 5/8 wave antennas need one: without it this app takes off 3 dB (an assumption). A vehicle roof tips the pattern up slightly.")
	_override = UiKit.toggle("Set gain myself", false, func(on: bool) -> void:
		if not _loading:
			person.config.gain_dbi = AntennaPattern.types(_env.band)[person.config.antenna]["gain_dbi"]
			person.config.gain_override = on
			_apply())
	_body.add_child(_override)
	_gain = _slide("Gain: %.1f dBi", -8, 12, 0.1, func(v: float) -> void: person.config.gain_dbi = v, "Manufacturer gain claims vary, and are often optimistic. Check whether they mean dBi or dBd.")
	_body.add_child(_gain_note)
	_height = _feet("Antenna height: %s up", 1.5, 50, func(v: float) -> void: person.config.antenna_height_m = v, "Height is usually the cheapest way to get more range.")
	_tilt = _slide("Tilt: %d degrees forward", 0, 30, 1, func(v: float) -> void: person.config.tilt_deg = v, "Leans the antenna the way the operator faces. High-gain antennas suffer most from tilt.")
	_platform = UiKit.feet_slider("Standing on: %s tower or roof", 0, 200, 0, func(v: float) -> void:
		if not _loading:
			person.config.platform_m = v
			_apply()
			platform_changed.emit(), "Puts the station on a platform. Its height adds to the antenna height. 0 = on the ground.", 1.0)
	_body.add_child(_platform)

	UiKit.section(_body, "Cable")
	_cable = _choose("Type", Cable.names(), func(i: int) -> void: person.config.cable = i, "")
	_cable_db = UiKit.number(0, 40, 0.1, 0, func(v: float) -> void:
		if not _loading:
			Cable.set_db_per_100ft(person.config.cable, v, _env.band)
			_apply()
			cable_table_changed.emit())
	_body.add_child(UiKit.row("dB per 100 ft", _cable_db, "Loss on the band in use. Lower bands lose less in the same cable. Values are typical and should be checked against the manufacturer's datasheet. Editing this changes the cable type for everyone."))
	_length = _slide("Length: %d ft", 0, 150, 1, func(v: float) -> void: person.config.cable_ft = v, "")
	_connectors = UiKit.number(0, 10, 1, 0, func(v: float) -> void:
		if not _loading:
			person.config.connectors = int(v)
			_apply())
	_body.add_child(UiKit.row("Connectors", _connectors, "About 0.2 dB each."))
	_body.add_child(_cable_note)

	UiKit.section(_body, "Surroundings")
	_around = _choose("Where", EnvSettings.surroundings_names(), func(i: int) -> void: person.config.surroundings = i as EnvSettings.Surroundings, "Typical assumptions; real places vary a lot.")
	_clutter_on = UiKit.toggle("Set this loss myself", false, func(on: bool) -> void:
		if not _loading:
			person.config.clutter_override = on
			_apply())
	_body.add_child(_clutter_on)
	_clutter = _slide("Loss from surroundings: %.0f dB", 0, 40, 1, func(v: float) -> void: person.config.clutter_db = v, "Typical assumption. Replaces the built-in value for this station.")
	_body_loss = _slide("Body loss: %.1f dB", 0, 20, 0.5, func(v: float) -> void: person.config.body_loss_db = v, "A handheld next to a body loses signal in every direction the body blocks. About 3 dB is a common average.")
	_eye = _feet("Eye height: %s", 4, 6.5, func(v: float) -> void: person.config.eye_height_m = v, "Only affects the first-person camera.")

	UiKit.section(_body, "Radiated power")
	_body.add_child(_summary)
	UiKit.section(_body, "dBd to dBi")
	var dbd := UiKit.number(-10, 20, 0.01, 0, Callable(self, "_ignore"))
	var dbi := UiKit.number(-10, 25, 0.01, 2.15, Callable(self, "_ignore"))
	dbd.value_changed.connect(func(v: float) -> void: dbi.set_value_no_signal(AntennaPattern.dbd_to_dbi(v)))
	dbi.value_changed.connect(func(v: float) -> void: dbd.set_value_no_signal(AntennaPattern.dbi_to_dbd(v)))
	var pair := HBoxContainer.new()
	for item: Array in [[dbd, "dBd ="], [dbi, "dBi"]]:
		var unit := Label.new()
		unit.text = item[1]
		pair.add_child(item[0])
		pair.add_child(unit)
	_body.add_child(pair)
	_body.add_child(UiKit.note("dBi compares with a perfect round radiator, dBd with a dipole. The same antenna reads 2.15 higher in dBi."))
	show_band(_env)


## Shows the band and channel everyone is on.
func show_band(env: EnvSettings) -> void:
	_env = env
	_loading = true
	group = env.group()
	var gmrs := env.band == Regulations.Band.BAND_GMRS
	_band.select(env.band)
	_band_note.text = Regulations.note(env.band)
	_channel_row.visible = gmrs
	_channel.select(env.channel)
	_mhz_row.visible = not gmrs
	_mhz_note.visible = not gmrs
	if not gmrs:
		var edges := Regulations.band_edges(env.band)
		_mhz.min_value = edges.x
		_mhz.max_value = edges.y
		_mhz.value = env.f_mhz()
		_mhz_note.text = Regulations.frequency_note(env.band, env.f_mhz(), env.through_repeater())
	_through.set_pressed_no_signal(env.through_repeater())
	_antenna.clear()
	for a in AntennaPattern.types(env.band):
		_antenna.add_item("%s (%s)" % [a["name"], Units.feet_inches(a["length_m"])])
	_loading = false
	edit(person)


## Shows a station's settings, or the hint when none is selected.
func edit(who: Person) -> void:
	person = who
	_empty.visible = who == null
	_body.visible = who != null
	if who == null:
		title.text = "No station selected"
		UiKit.tint(title, UiKit.ACCENT)
		return
	_loading = true
	var c := who.config
	title.text = ("Repeater %s" if c.is_repeater() else "Station %s") % c.label
	UiKit.tint(title, c.color)
	_radio_row.visible = not c.is_repeater()
	_platform.visible = not c.is_repeater()
	_eye.visible = not c.is_repeater()
	if not c.is_repeater():
		_radio.select(c.radio)
	_height.slide.max_value = 200.0 if c.is_repeater() else 50.0
	_antenna.select(c.antenna)
	_plane.select(c.ground_plane)
	_override.button_pressed = c.gain_override
	_height.show_value(c.antenna_height_m)
	_tilt.show_value(c.tilt_deg)
	_platform.show_value(c.platform_m)
	_cable.select(c.cable)
	_length.show_value(c.cable_ft)
	_connectors.value = c.connectors
	_around.select(c.surroundings)
	_clutter_on.button_pressed = c.clutter_override
	_bubble.button_pressed = c.show_bubble
	_clutter.show_value(c.clutter_db)
	_body_loss.show_value(c.body_loss_db)
	_eye.show_value(c.eye_height_m)
	_loading = false
	refresh()


## Recomputes everything that depends on the settings.
func refresh() -> void:
	if person == null:
		return
	_loading = true
	var c := person.config
	var limit := c.max_watts(group)
	_watts.slide.editable = limit > 0.0
	_watts.slide.max_value = maxf(limit, 0.2)
	_watts.show_value(minf(c.watts, limit))
	_rule.text = Regulations.describe(group, c.radio)
	_gain.visible = c.gain_override
	_gain.show_value(c.gain_dbi)
	var gain := c.peak_gain_dbi()
	_gain_note.text = "Gain in use: %.1f dBi = %.1f dBd%s" % [gain, AntennaPattern.dbi_to_dbd(gain), " (no ground plane: -3 dB)" if c.lacks_plane() else ""]
	_cable_db.value = Cable.get_db_per_100ft(c.cable, _env.band)
	_cable_db.editable = c.cable != 0
	_cable_note.text = "Total loss %.1f dB%s: %.0f%% of the power reaches the antenna." % [c.feed_loss_db(),
			" with %.1f dB for the duplexer" % StationConfig.duplexer_db() if c.is_repeater() else "", Cable.percent_delivered(c.feed_loss_db())]
	_clutter.visible = c.clutter_override
	_body_loss.visible = c.radio == Regulations.Radio.HANDHELD and not c.has_outside_antenna()
	var eirp := Propagation.eirp(c.tx_dbm(group), gain, c.feed_loss_db(), c.body_loss())
	if is_finite(eirp):
		var watts := pow(10.0, eirp / 10.0) / 1000.0
		_summary.text = "Radiated power (EIRP): %.1f dBm = %.1f W\nAs ERP: %.1f dBm = %.1f W" % [eirp, watts, eirp - 2.15, watts / pow(10.0, 0.215)]
	else:
		_summary.text = "This station only listens on this channel."
	_loading = false


func _apply() -> void:
	refresh()
	changed.emit()


func _ignore(_value: float) -> void:
	pass


func _slide(template: String, low: float, high: float, step: float, setter: Callable, tip: String) -> UiKit.SliderRow:
	var s := UiKit.slider(template, low, high, step, low, func(v: float) -> void:
		if not _loading and person != null:
			setter.call(v)
			_apply(), tip)
	_body.add_child(s)
	return s


func _feet(template: String, low_ft: float, high_ft: float, setter: Callable, tip: String) -> UiKit.SliderRow:
	var s := UiKit.feet_slider(template, low_ft, high_ft, low_ft * Units.METERS_PER_FOOT, func(meters: float) -> void:
		if not _loading and person != null:
			setter.call(meters)
			_apply(), tip)
	_body.add_child(s)
	return s


func _choose(text: String, names: Array, setter: Callable, tip: String) -> OptionButton:
	var o := UiKit.options(names, 0, func(i: int) -> void:
		setter.call(i)
		_apply())
	_body.add_child(UiKit.row(text, o, tip))
	return o
