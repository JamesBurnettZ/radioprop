class_name EnvironmentPanel
extends VBoxContainer
## Settings that apply to the whole map.

signal changed
signal woodland_changed

const PERCENT_NAMES: Array[String] = ["Time", "Location", "Situation"]

var env := EnvSettings.new()

var _foliage: UiKit.SliderRow
var _foliage_note := UiKit.note()
var _noise_note := UiKit.note()
var _confidence: OptionButton
var _percent: Array[UiKit.SliderRow] = []
var _advanced := VBoxContainer.new()


func _ready() -> void:
	add_theme_constant_override("separation", 8)
	UiKit.section(self, "Trees")
	_foliage = UiKit.slider("Foliage density: %d%% of land wooded", 0, 100, 5, env.foliage_pct, func(v: float) -> void:
		env.foliage_pct = v
		woodland_changed.emit())
	add_child(_foliage)
	add_child(UiKit.slider("Tree count: %d", 0, 2000, 50, env.tree_count, func(v: float) -> void:
		env.tree_count = int(v)
		woodland_changed.emit(),
		"Trees drawn on the map; each stands for many real ones. Below 1000 the woods are treated as thinned out, and block less signal."))
	add_child(_foliage_note)
	var names := Vegetation.presets().map(func(p: Dictionary) -> String: return p["name"])
	add_child(UiKit.row("Vegetation", UiKit.options(names, env.vegetation, func(i: int) -> void:
		env.vegetation = i
		woodland_changed.emit()), "How thick the woods are. Values come from ITU-R P.833; see the Methods page."))

	UiKit.section(self, "Surroundings and noise")
	add_child(UiKit.row("Area", UiKit.options(EnvSettings.surroundings_names().slice(1), env.area - 1, func(i: int) -> void:
		env.area = (i + 1) as EnvSettings.Surroundings
		changed.emit()), "What is around the antennas, unless a station has its own setting. On maps with real land cover, towns override this. Typical assumptions."))
	add_child(UiKit.row("Radio noise", UiKit.options(EnvSettings.noise_names(), env.noise, func(i: int) -> void:
		env.noise = i as EnvSettings.NoiseLevel
		show_noise()
		changed.emit()), "Man-made noise: power lines, engines, chargers, LED lights and computers all leak radio noise. In busy places it can drown out signals the receiver could otherwise hear."))
	add_child(_noise_note)
	add_child(UiKit.slider("Receiver sensitivity: %d dBm", -125, -95, 1, env.sensitivity_dbm, func(v: float) -> void:
		env.sensitivity_dbm = v
		show_noise()
		changed.emit(),
		"The weakest signal the radio can still turn into understandable audio. More negative = more sensitive."))

	UiKit.section(self, "Confidence")
	_confidence = UiKit.options(EnvSettings.confidence_presets().map(func(p: Dictionary) -> String: return p["name"]), _matching_preset(), _on_confidence)
	add_child(UiKit.row("Show", _confidence, "Signals vary from minute to minute and spot to spot. Typical shows what happens about half the time. Conservative shows what you can count on."))
	for k in 3:
		var slide := UiKit.slider(PERCENT_NAMES[k] + ": %d%%", 10, 95, 5, env.percent[k], func(v: float) -> void:
			env.percent[k] = v
			_confidence.select(3)
			changed.emit(),
			["Share of the time the signal is at least this good.", "Share of spots near each place where it is at least this good.", "Confidence that the model is not too optimistic for this kind of path."][k])
		_percent.append(slide)
		add_child(slide)

	UiKit.section(self, "Advanced")
	_advanced.visible = false
	add_child(UiKit.toggle("Show ground and climate settings", false, func(on: bool) -> void: _advanced.visible = on))
	add_child(_advanced)
	_advanced.add_child(UiKit.row("Permittivity", UiKit.number(1, 100, 1, env.permittivity, func(v: float) -> void:
		env.permittivity = v
		changed.emit()), "Relative permittivity of the ground. Average ground is 15."))
	_advanced.add_child(UiKit.row("Conductivity", UiKit.number(0.001, 5, 0.001, env.conductivity, func(v: float) -> void:
		env.conductivity = v
		changed.emit()), "Ground conductivity in S/m. Average ground is 0.005."))
	_advanced.add_child(UiKit.row("Refractivity", UiKit.number(250, 400, 1, env.refractivity, func(v: float) -> void:
		env.refractivity = v
		changed.emit()), "Surface refractivity in N-units. 301 is typical."))
	_advanced.add_child(UiKit.row("Climate", UiKit.options(ItmBridge.climates(), env.climate - 1, func(i: int) -> void:
		env.climate = i + 1
		changed.emit())))
	_advanced.add_child(UiKit.row("Vehicle loss", UiKit.number(0, 30, 1, env.vehicle_loss_db, func(v: float) -> void:
		env.vehicle_loss_db = v
		changed.emit()), "Loss in dB when the antenna is inside a vehicle. Typical assumption."))
	show_noise()


## Puts saved settings back and builds the controls again to match.
func restore(saved: Dictionary) -> void:
	AppMemory.apply_data(env, saved, EnvSettings.limits())
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_foliage_note = UiKit.note()
	_noise_note = UiKit.note()
	_advanced = VBoxContainer.new()
	_percent.clear()
	_ready()


func _matching_preset() -> int:
	for k in 3:
		if env.percent.is_equal_approx(EnvSettings.confidence_presets()[k]["percent"]):
			return k
	return 3


func show_woodland(veg: Vegetation) -> void:
	_foliage.slide.editable = not veg.from_survey
	_foliage.modulate.a = 0.45 if veg.from_survey else 1.0
	_foliage_note.text = "%s%.0f%% of the map is wooded." % ["Using real land cover (NLCD) for this map. " if veg.from_survey else "", veg.percent_woods()]


## Noise depends on the frequency too, so main.gd calls this when that changes.
func show_noise() -> void:
	var rise := EnvSettings.noise_rise_db(env.noise, env.f_mhz())
	_noise_note.text = "Noise raises the weakest usable signal by %.1f dB, to %.0f dBm. Assumption based on ITU-R P.372." % [rise, env.effective_sensitivity()]


func _on_confidence(index: int) -> void:
	if index == 3:
		return
	env.percent = EnvSettings.confidence_presets()[index]["percent"]
	for k in 3:
		_percent[k].show_value(env.percent[k])
	changed.emit()
