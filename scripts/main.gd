extends Node3D
## Connects everything: terrain, people, panels, the simulation and the views.
## Slow work runs on worker threads so the window keeps responding.

const COLORS: Array[Color] = [
	Color(0.26, 0.65, 0.96), Color(1.0, 0.6, 0.2), Color(0.72, 0.5, 0.95), Color(0.95, 0.4, 0.6),
	Color(0.3, 0.8, 0.75), Color(0.9, 0.85, 0.35), Color(0.6, 0.75, 0.35), Color(0.85, 0.85, 0.9)]
const REPEATER_COLOR := Color(1.0, 0.25, 0.8)
const DRAG_START_PX := 6.0
const LIVE_INTERVAL_S := 0.14   ## Live readings while walking: about 7 a second.
const SHELL_SIZE_M := 5.0       ## Pattern radius around the eye in first person.

enum Vision { OFF, MY_COVERAGE, WHAT_I_HEAR }

@onready var terrain: Terrain = $Terrain
@onready var camera: OrbitCamera = $OrbitCamera
@onready var ui: UIPanel = $UIPanel

var people: Array[Person] = []
var selected: Person
var veg: Vegetation
var heat: Heatmap               ## Finished coverage, or null.
var links: Array[Dictionary] = []
var walker := FirstPersonController.new()
var flyer := Flyer.new()
var _took_off: Person           ## Whose view the flight started from, if any.
var _took_off_behind := false
var _flight_heat := false      ## Heat map while flying. Off at first: it hides the hills.
var trees := Trees.new()
var vision := Vision.OFF
var shell := false              ## Pattern shell in first person.

var _task := -1                 ## Terrain worker, or -1.
var _task_began := 0            ## When it started, in ms.
var _queued := {}               ## Latest map asked for meanwhile.
var _loading := {}              ## Map being loaded now. See _load_map().
var _map := {}                  ## Map on screen.
var _focus_key := ""            ## The link being shown on its own.
var _recalled := {}             ## Saved view, until the first map is ready.
var _away: Array[Dictionary] = []  ## Saved stations whose GPS position is not on this map.
var _waiting := {}              ## Saved people, until there is a map to put them on.
var _hide_table := false        ## The link table was closed last time.
var _notice := ""               ## Shown once the next map is ready.
var _remembering := true
var _save_timer := Timer.new()
var _running: Heatmap           ## Coverage being worked out now.
var _running_reach: Reach
var _everyone: Array[StationConfig] = []  ## Stations in the running simulation.
var pins: Array[Dictionary] = []  ## GPS pins: name, lat, lon. Kept when the map changes.
var _reach: Reach               ## Finished reach, matching heat.
var _bubbles := Node3D.new()
var _link_task := -1
var _new_links: Array[Dictionary] = []
var _live_task := -1
var _live_links: Array[Dictionary] = []
var _live_pending: Array[Dictionary] = []  ## Being filled by the worker.
var _live_wait := 0.0
var _stale := false
var _changed_while_running := false
var _placing := false
var _placing_repeater := false
var _press_at := Vector2.INF
var _press_person: Person
var _dragging := false
var _wood_timer := Timer.new()
var _fresnel := Node3D.new()


func _ready() -> void:
	camera.terrain = terrain
	for node: Node in [walker, flyer, trees, _fresnel, _bubbles, _wood_timer, _save_timer]:
		add_child(node)
	_wood_timer.one_shot = true
	_wood_timer.wait_time = 0.25
	_wood_timer.timeout.connect(_rebuild_woods)
	ui.overlay.orbit = camera
	ui.overlay.people = people

	ui.terrain_requested.connect(_on_terrain_requested)
	ui.dem_chosen.connect(func(path: String) -> void: _start({"kind": "json", "path": path}))
	ui.tiles_chosen.connect(func(paths: PackedStringArray) -> void:
		_start({"kind": "tiles", "paths": Array(paths)}))
	ui.overlay_toggled.connect(terrain.set_overlay)
	ui.top_down_toggled.connect(camera.set_top_down)
	ui.reset_view_pressed.connect(camera.frame_map)
	camera.top_down_changed.connect(ui.set_top_down)
	ui.hide_gps_toggled.connect(func() -> void:
		if terrain.data != null:
			ui.show_terrain_info(terrain.data, terrain.contour_interval())
			_refresh_pins())
	ui.spin_pressed.connect(func() -> void: camera.spinning = not camera.spinning)
	camera.spinning_changed.connect(ui.set_spinning)
	ui.place_toggled.connect(func(on: bool) -> void: _set_placing(on))
	ui.place_repeater_toggled.connect(func(on: bool) -> void: _set_placing(false, on))
	ui.simulate_pressed.connect(simulate)
	ui.view_from_here_pressed.connect(func() -> void: _enter(false))
	ui.follow_pressed.connect(func() -> void: _enter(true))
	ui.delete_pressed.connect(_delete_selected)
	ui.view_changed.connect(_refresh_visuals)
	ui.coverage_setup_changed.connect(_mark_stale)
	ui.csv_path_chosen.connect(_export)
	ui.spot_problem = _spot_problem
	ui.gps_dropped.connect(_on_gps_dropped)
	ui.pin_action.connect(_on_pin_action)
	ui.forget_away_pressed.connect(func() -> void:
		_away.clear()
		_show_away()
		_save())
	ui.environment.changed.connect(_mark_stale)
	ui.environment.woodland_changed.connect(func() -> void:
		_mark_stale()
		_wood_timer.start())
	ui.station.band_changed.connect(_on_band)
	ui.station.channel_changed.connect(_on_channel)
	ui.station.frequency_changed.connect(_on_frequency)
	ui.station.through_changed.connect(_talk_through)
	ui.station.changed.connect(_on_station_changed)
	ui.station.platform_changed.connect(func() -> void: selected.drop_at(selected.position.x, selected.position.z))
	ui.station.cable_table_changed.connect(_refresh_visuals)
	ui.station.bubble_toggled.connect(func() -> void:
		_set_focus(false)
		ui.show_bubble_list(people)
		_refresh_visuals())
	ui.bubbles_toggled.connect(_on_bubbles_toggled)
	ui.results.link_chosen.connect(_choose_link)
	ui.results.link_clicked.connect(_on_link_clicked)
	ui.results.show_all_pressed.connect(_set_focus.bind(false))
	ui.show_all_pressed.connect(_set_focus.bind(false))
	flyer.terrain = terrain
	ui.hud.flyer = flyer
	ui.hud.fov_changed.connect(func(v: float) -> void:
		walker.camera.fov = v
		flyer.camera.fov = v)
	flyer.changed.connect(_on_view_changed)
	ui.fly_pressed.connect(_fly)
	walker.view_changed.connect(_on_view_changed)
	ui.reset_confirmed.connect(_reset)
	_save_timer.wait_time = 20.0  # so that little is lost if the PC crashes
	_save_timer.timeout.connect(_save)
	_save_timer.start()
	if "--selfcheck" in OS.get_cmdline_user_args():
		_remembering = false
		_self_check()
		_start({"kind": "made", "source": UIPanel.Source.MOUNTAINOUS, "size_m": 12.0 * Units.METERS_PER_MILE, "seed": 7, "relief_m": 400.0})
		return
	_recall()


# --- Remembering between runs ----------------------------------------------

## Opens what was on screen last time. With nothing saved there is no map until
## one is loaded.
func _recall() -> void:
	var saved := AppMemory.recall() if _remembering else {}
	pins = AppMemory.usable_pins(saved.get("pins"))
	if saved.get("cables") is Array and saved["cables"].size() == Cable.names().size():
		for k in Cable.names().size():
			if saved["cables"][k] is float:
				Cable.set_db_per_100ft(k, clampf(saved["cables"][k], 0.0, 40.0), Regulations.Band.BAND_GMRS)
	if saved.get("area") is Dictionary:
		ui.environment.restore(saved["area"])
		ui.station.show_band(ui.environment.env)
	if saved.get("people") is Array and not saved["people"].is_empty():
		_waiting = saved
	if saved.get("away") is Array:
		for data: Variant in saved["away"]:
			if _is_station(data) and _has_gps(data):
				_away.append(data)
	if saved.get("field_of_view") is float:
		ui.hud.field_of_view = saved["field_of_view"]
	if _is_map(saved.get("map")):
		_recalled = saved
		_start(saved["map"])
	else:
		ui.show_welcome(true)


func _save() -> void:
	if not _remembering or terrain.data == null or not _recalled.is_empty() or not _waiting.is_empty():
		return
	var kept := pins.map(func(p: Dictionary) -> Dictionary: return {"name": p["name"], "lat": p["lat"], "lon": p["lon"]})
	AppMemory.remember({
		"version": 2, "pins": kept, "map": _map, "camera": camera.view_state(), "view": ui.view_settings(),
		"people": people.map(_person_data), "away": _away, "area": AppMemory.to_data(ui.environment.env), "cables": Cable.table(),
		"selected": selected.config.label if selected != null else "", "tab": ui.tab, "field_of_view": ui.hud.field_of_view,
		"simulated": heat != null or _running != null, "table_open": ui.results.visible or (_running != null and not _hide_table), "coverage_of": ui.coverage_station,
		"only_link": _focus_key if ui.overlay.focused else "",
	})


func _person_data(p: Person) -> Dictionary:
	var data := {"x": p.position.x, "z": p.position.z, "look_deg": p.look_deg, "radio": AppMemory.to_data(p.config)}
	if not terrain.data.geo.is_empty():
		# Not to_lat_lon(), which rounds to about a foot.
		var at := TerrainData.offset_to_lat_lon(terrain.data.geo["lat"], terrain.data.geo["lon"], p.position.x, p.position.z)
		data.merge({"lat": at[0], "lon": at[1]})
	elif p.home.size() == 2 and p.home_spot.distance_to(Vector2(p.position.x, p.position.z)) < 1.0:
		data.merge({"lat": p.home[0], "lon": p.home[1]})
	return data


static func _is_station(data: Variant) -> bool:
	return data is Dictionary and data.get("radio") is Dictionary and data.get("x") is float and data.get("z") is float


static func _has_gps(data: Dictionary) -> bool:
	return data.get("lat") is float and data.get("lon") is float


## Where a saved station belongs on this map. Its GPS position decides. Only with
## no GPS position, or on a made-up map, does it go by its place on the old map.
## INF if it is not on this map.
func _spot_for(data: Dictionary) -> Vector2:
	if terrain.data.geo.is_empty() or not _has_gps(data):
		return Vector2(data["x"], data["z"])
	return terrain.data.from_lat_lon(data["lat"], data["lon"]) if _on_map(data["lat"], data["lon"]) else Vector2.INF


## Remembers the real position through made-up maps.
static func _set_home(p: Person, data: Dictionary) -> void:
	p.home = PackedFloat64Array([data["lat"], data["lon"]]) if _has_gps(data) else PackedFloat64Array()
	p.home_spot = Vector2(p.position.x, p.position.z)


## Puts a saved station aside until a map that covers it is loaded.
func _send_away(data: Dictionary) -> void:
	# Through text, so that it looks just as it would coming from the file.
	_away.append(JSON.parse_string(JSON.stringify(data, "", true, true)))


## After a new map: "was" holds each station as it stood on the old one.
func _move_to_new_map(was: Array) -> void:
	var here := people.duplicate()
	for k in here.size():
		var p: Person = here[k]
		var at := _spot_for(was[k])
		if at.is_finite():
			p.drop_at(at.x, at.y)
			_set_home(p, was[k])
			continue
		_send_away(was[k])
		people.erase(p)
		if p == selected:
			select(null)
		p.queue_free()
	ui.show_bubble_list(people)


## Brings back stations that this map covers.
func _bring_back() -> void:
	if not terrain.data.geo.is_empty():
		var before := selected
		var tab := ui.tab
		for data: Dictionary in _away.duplicate():
			var at := _spot_for(data)
			if at.is_finite():
				_away.erase(data)
				_restore_station(data, at)
		select(before)
		ui.tab = tab
		ui.show_bubble_list(people)
	_show_away()


func _show_away() -> void:
	ui.show_away(_away.map(func(data: Dictionary) -> String: return str(data["radio"].get("label", "?"))))


func _restore_station(data: Dictionary, at: Vector2) -> void:
	var radio: Dictionary = data["radio"]
	var p := add_person(at.x, at.y, radio.get("radio") == float(Regulations.Radio.REPEATER))
	var given := p.config.label
	AppMemory.apply_data(p.config, radio, StationConfig.limits())
	p.config.use_band(ui.environment.env.band)
	if p.config.label.is_empty() or people.any(func(q: Person) -> bool: return q != p and q.config.label == p.config.label):
		p.config.label = given
	if data.get("look_deg") is float:
		p.look_deg = wrapf(data["look_deg"], 0.0, 360.0)
	p.refresh()
	p.stand_at(at.x, at.y)
	_set_home(p, data)


## Puts saved people back where they stood, with their radios.
func _restore_people(saved: Dictionary) -> void:
	for data: Variant in saved["people"]:
		if not _is_station(data):
			continue
		var at := _spot_for(data)
		if at.is_finite():
			_restore_station(data, at)
		else:
			_send_away(data)
	ui.show_bubble_list(people)
	var chosen: Person = null
	for p in people:
		if p.config.label == saved.get("selected"):
			chosen = p
	select(chosen)
	_wood_timer.start()  # trees near the people


## Runs the last simulation again, since results are not kept in the file.
func _repeat_simulation(saved: Dictionary) -> void:
	if saved.get("coverage_of") is float:
		ui.coverage_station = maxi(int(saved["coverage_of"]), 0)
	if saved.get("only_link") is String and not saved["only_link"].is_empty():
		_focus_key = saved["only_link"]
		_set_focus(true)
	_hide_table = saved.get("table_open") == false
	simulate()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and is_node_ready():
		_save()


## Back to how the app was when first opened.
func _reset() -> void:
	_remembering = false  # nothing may be written again before the restart
	AppMemory.forget()
	Cable.reset_table()
	Input.set_default_cursor_shape(Input.CURSOR_ARROW)
	get_tree().reload_current_scene()


## Is this a complete description of a map? The file could have been edited.
static func _is_map(m: Variant) -> bool:
	if not m is Dictionary:
		return false
	match m.get("kind"):
		"json":  # not the sample older versions opened by themselves, which is gone
			return m.get("path") is String and not m["path"].begins_with("res://")
		"tiles":  # older versions also saved a center and size; the whole tile loads now
			return m.get("paths") is Array and not m["paths"].is_empty() and m["paths"].all(func(p: Variant) -> bool: return p is String)
		"made":
			return m.get("source") in [0.0, 1.0] and m.get("size_m") is float and m["size_m"] >= 1000.0 and m["size_m"] <= 100000.0 \
					and m.get("seed") is float and m.get("relief_m") is float
	return false


## Run the finished program with  -- --selfcheck  to confirm that its data files
## and the ITM library came along. It uses practice terrain, the same every time. Prints the outcome, saves a picture (not with
## --headless), quits.
func _self_check() -> void:
	var worst := 0.0
	for c in ItmBridge.run_validation():
		worst = maxf(worst, absf(c["got"] - c["expected"]))
	print("ITM largest difference from NTIA: %.4f dB" % worst)
	while terrain.data == null:
		await get_tree().process_frame
	print("Map: %s, %.0f%% woods" % [terrain.data.title, veg.percent_woods()])
	for spot: Vector2 in [Vector2(-6000, -4000), Vector2(5000, 2000)]:
		add_person(spot.x, spot.y).config.apply_defaults(Regulations.Radio.BASE)
	await get_tree().create_timer(3.0).timeout
	simulate()
	while _running != null:
		await get_tree().process_frame
	print("Link: %s" % ", ".join(ResultsPanel.row_text(links[0])))
	await get_tree().create_timer(0.3).timeout
	if DisplayServer.get_name() != "headless":  # nothing is drawn with --headless
		get_viewport().get_texture().get_image().save_png("user://selfcheck.png")
	get_tree().quit()


# --- Terrain ---------------------------------------------------------------

func _on_terrain_requested(o: Dictionary) -> void:
	_start({"kind": "made", "source": o["source"], "size_m": o["size_m"], "seed": o.get("seed", 0), "relief_m": o.get("relief_m", TerrainGenerator.max_relief_m())})


## Makes the terrain for a map description. Slow: runs on a worker thread.
static func _load_map(m: Dictionary) -> Dictionary:
	match m["kind"]:
		"json":
			return TerrainLoader.load_json(m["path"])
		"tiles":
			return DemImport.build(PackedStringArray(m["paths"]))
	if int(m["source"]) == UIPanel.Source.FLAT:
		return {"terrain": TerrainGenerator.flat(m["size_m"])}
	return {"terrain": TerrainGenerator.mountainous(m["size_m"], int(m["seed"]), m["relief_m"])}


func _start(map: Dictionary) -> void:
	if _task != -1:
		_queued = map
		return
	_loading = map
	_task_began = Time.get_ticks_msec()
	ui.set_status("")
	_show_loading()
	var foliage := ui.environment.env.foliage_pct
	_task = WorkerThreadPool.add_task(func() -> void:
		var result := _load_map(map)
		if result.has("terrain"):
			result["veg"] = _make_woods(result["terrain"], foliage)
		_finish_terrain.call_deferred(result))


static func _make_woods(t: TerrainData, foliage: float) -> Vegetation:
	return Vegetation.procedural(t, foliage) if t.landcover.is_empty() else Vegetation.surveyed(t)


## The loading box: how far along, and roughly how long is left.
func _show_loading() -> void:
	if _loading.get("kind") != "tiles":
		ui.show_loading("Preparing terrain", -1.0, "")
		return
	var paths: Array = _loading["paths"]
	var title := "Loading %s" % (paths[0].get_file() if paths.size() == 1 else "%d elevation files" % paths.size())
	var done := DemImport.progress()
	var seconds := (Time.get_ticks_msec() - _task_began) / 1000.0
	if done >= 1.0:
		ui.show_loading(title, 1.0, "Preparing the map...")
	elif done < 0.03 or seconds < 1.0:
		ui.show_loading(title, done, "Reading every elevation sample...")
	else:
		var left := seconds * (1.0 - done) / done
		ui.show_loading(title, done, "About %d seconds left" % maxi(ceili(left), 1) if left < 90.0 else "About %d minutes left" % ceili(left / 60.0))


func _finish_terrain(result: Dictionary) -> void:
	WorkerThreadPool.wait_for_task_completion(_task)
	_task = -1
	ui.hide_loading()
	if not _queued.is_empty():
		var next := _queued
		_queued = {}
		_recalled = {}
		_start(next)
		return
	if result.has("error"):
		if not _recalled.is_empty():  # last time's file was moved or deleted
			_recalled = {}
			ui.set_status("The map from last time could not be opened. " + result["error"], true)
			if terrain.data == null:
				ui.show_welcome(true)
			return
		ui.set_status(result["error"], true)
		if terrain.data == null:
			ui.show_welcome(true)
		return
	var fell_back := not _notice.is_empty()
	ui.show_welcome(false)
	ui.set_status(_notice, true)
	_notice = ""
	_map = _loading
	ui.show_source(_map)
	_cancel_simulation()
	walker.leave()
	flyer.stop()
	heat = null
	_reach = null
	links = []
	_stale = false
	var was := people.map(_person_data)  # while the old map can still say where they are
	terrain.show_terrain(result["terrain"])
	camera.frame_map()
	ui.show_terrain_info(terrain.data, terrain.contour_interval())
	_use_woods(result["veg"])
	_refresh_pins()
	_move_to_new_map(was)
	_show_results()
	if not _recalled.is_empty():
		var saved := _recalled
		_recalled = {}
		if saved.get("view") is Dictionary:
			ui.restore_view_settings(saved["view"])
		if saved.get("camera") is Dictionary:
			camera.restore_view(saved["camera"])
	if not _waiting.is_empty():
		var saved := _waiting
		_waiting = {}
		_restore_people(saved)
		if saved.get("tab") is float:
			ui.tab = int(saved["tab"])
		if saved.get("simulated") == true and not people.is_empty() and not fell_back:
			_repeat_simulation(saved)
	_bring_back()
	_save()


func _rebuild_woods() -> void:
	if terrain.data == null or veg == null:
		return
	if not veg.from_survey:
		_use_woods(_make_woods(terrain.data, ui.environment.env.foliage_pct))
	else:
		_plant_trees()


func _use_woods(new_veg: Vegetation) -> void:
	veg = new_veg
	var image := Image.create_from_data(veg.nx, veg.nz, false, Image.FORMAT_R8, veg.cover)
	terrain.material.set_shader_parameter(&"cover_map", ImageTexture.create_from_image(image))
	terrain.material.set_shader_parameter(&"map_size", terrain.data.size_m())
	ui.environment.show_woodland(veg)
	_plant_trees()


func _plant_trees() -> void:
	var near: Array[Vector2] = []
	for p in people:
		near.append(Vector2(p.position.x, p.position.z))
	trees.plant(terrain.data, veg, ui.environment.env, near)


# --- GPS pins ---------------------------------------------------------------

## Why something cannot be put at these coordinates, or "".
func _spot_problem(lat: float, lon: float) -> String:
	if terrain.data == null:
		return "There is no map yet. Load elevation data in the Terrain tab first." if _task == -1 else "Wait for the map to load."
	if terrain.data.geo.is_empty():
		return "This map is made up, so it has no GPS coordinates. Load real elevation data first."
	if _on_map(lat, lon):
		return ""
	if _on_map(lat, -lon):
		return "That is off this map. Is a minus sign missing? Longitudes west of Greenwich are negative."
	if absf(lon) <= 90.0 and _on_map(lon, lat):
		return "That is off this map. Latitude comes first, then longitude."
	return "That is outside this map. To use it, load elevation data for that area in the Terrain tab."


func _on_map(lat: float, lon: float) -> bool:
	var geo := terrain.data.geo
	if absf(lat - geo["lat"]) > 5.0 or absf(lon - geo["lon"]) > 5.0:
		return false  # far away, where the conversion is not meant to work
	var at := terrain.data.from_lat_lon(lat, lon)
	return terrain.data.contains(at.x, at.y)


func _on_gps_dropped(lat: float, lon: float, text: String, what: UIPanel.PinKind) -> void:
	if not _spot_problem(lat, lon).is_empty():
		return
	var at := terrain.data.from_lat_lon(lat, lon)
	match what:
		UIPanel.PinKind.PERSON:
			add_person(at.x, at.y)
		UIPanel.PinKind.REPEATER:
			add_repeater(at.x, at.y)
	if what == UIPanel.PinKind.PIN or not text.is_empty():
		pins.append({"name": text if not text.is_empty() else "Pin %d" % (pins.size() + 1), "lat": lat, "lon": lon})
		_refresh_pins()
	camera.look_at_spot(at.x, at.y)
	_save()


func _on_pin_action(index: int, action: StringName) -> void:
	var pin := pins[index]
	if action == &"remove":
		pins.remove_at(index)
		_refresh_pins()
		_save()
		return
	var at := terrain.data.from_lat_lon(pin["lat"], pin["lon"])
	match action:
		&"go":
			camera.look_at_spot(at.x, at.y)
		&"person":
			add_person(at.x, at.y)
		&"repeater":
			add_repeater(at.x, at.y)


func _refresh_pins() -> void:
	ui.overlay.pins = []
	for pin in pins:
		pin["away"] = terrain.data.geo.is_empty() or not _on_map(pin["lat"], pin["lon"])
		if not pin["away"]:
			ui.overlay.pins.append({"name": pin["name"], "at": terrain.data.from_lat_lon(pin["lat"], pin["lon"])})
	ui.overlay.queue_redraw()
	ui.show_pins(pins)


# --- People ----------------------------------------------------------------

func add_person(x: float, z: float, repeater: bool = false) -> Person:
	var p := Person.new()
	p.terrain = terrain
	var used := people.map(func(q: Person) -> String: return q.config.label)
	used.append_array(_away.map(func(data: Dictionary) -> String: return str(data["radio"].get("label", ""))))
	var k := 0
	while (("R%d" % (k + 1)) if repeater else _label(k)) in used:
		k += 1
	p.config.label = ("R%d" % (k + 1)) if repeater else _label(k)
	p.config.color = REPEATER_COLOR if repeater else COLORS[k % COLORS.size()]
	p.config.use_band(ui.environment.env.band)
	if repeater:
		p.config.apply_defaults(Regulations.Radio.REPEATER)
	add_child(p)
	people.append(p)
	ui.show_bubble_list(people)
	p.drop_at(x, z)
	p.landed.connect(_on_landed)
	_mark_stale()
	select(p, true)
	return p


## A repeater is useless on a plain channel, so adding one also moves everyone to
## the repeater channel that goes with theirs.
func add_repeater(x: float, z: float) -> Person:
	var p := add_person(x, z, true)
	var env := ui.environment.env
	if not env.through_repeater():
		_talk_through(true)
		ui.set_status("Everyone is now on %s, to use the repeater." % Regulations.channels()[env.channel]["name"] if env.band == Regulations.Band.BAND_GMRS
				else "Everyone now talks through the repeater. Enter its output frequency on the Station tab.")
	return p


## With no repeater left, nobody would hear anyone on a repeater channel, so go
## back to the plain channel that goes with it. Returns true if it did.
func _leave_empty_repeater_channel() -> bool:
	var env := ui.environment.env
	if not env.through_repeater() or people.any(func(p: Person) -> bool: return p.config.is_repeater()):
		return false
	_talk_through(false)
	ui.set_status("There is no repeater on the map, so everyone is now %stalking directly." % ("on %s, " % Regulations.channels()[env.channel]["name"] if env.band == Regulations.Band.BAND_GMRS else ""))
	return true


## A, B, ... Z, A2, B2, ...
static func _label(k: int) -> String:
	@warning_ignore("integer_division")
	return String.chr(65 + k % 26) + ("" if k < 26 else str(k / 26 + 1))


func select(p: Person, open_tab: bool = false) -> void:
	selected = p
	ui.overlay.selected = p
	ui.show_person(p, open_tab)
	_refresh_visuals()


func _delete_selected() -> void:
	if selected == null or not _on_map_view():
		return
	people.erase(selected)
	ui.show_bubble_list(people)
	selected.queue_free()
	select(null)
	_mark_stale()
	_plant_trees()
	_leave_empty_repeater_channel()
	_save()


func _on_bubbles_toggled(labels: Array, on: bool) -> void:
	_set_focus(false)
	for p in people:
		if p.config.label in labels:
			p.config.show_bubble = on
			if p == selected:
				ui.station.edit(p)
	ui.show_bubble_list(people)
	_refresh_visuals()


func _on_landed() -> void:
	_wood_timer.start()  # move some trees near the newcomer
	_refresh_visuals()
	_save()


func _on_station_changed() -> void:
	selected.refresh()
	_mark_stale()
	_refresh_visuals()


## Moves everyone to another band. Whether they use a repeater carries over.
func _on_band(band: int) -> void:
	var env := ui.environment.env
	var through := env.through_repeater()
	env.band = band
	for p in people:
		p.config.use_band(band)
		p.refresh()
	_talk_through(through)


func _on_channel(index: int) -> void:
	ui.environment.env.channel = index
	_on_frequency_moved()


func _on_frequency(mhz: float) -> void:
	if ui.environment.env.band == Regulations.Band.BAND_2M:
		ui.environment.env.mhz_2m = mhz
	else:
		ui.environment.env.mhz_70cm = mhz
	_on_frequency_moved()


func _talk_through(on: bool) -> void:
	var env := ui.environment.env
	if env.band != Regulations.Band.BAND_GMRS:
		env.ham_repeater = on
	elif env.through_repeater() != on:
		env.channel = Regulations.partner(env.channel, on)
	_on_frequency_moved()


func _on_frequency_moved() -> void:
	ui.station.show_band(ui.environment.env)
	ui.environment.show_noise()
	_mark_stale()
	_refresh_visuals()


# --- Mouse and keyboard ----------------------------------------------------

func _set_placing(on: bool, repeater: bool = false) -> void:
	_placing = on
	_placing_repeater = repeater
	ui.set_placing(on, repeater)
	Input.set_default_cursor_shape(Input.CURSOR_CROSS if on or repeater else Input.CURSOR_ARROW)


func _unhandled_input(event: InputEvent) -> void:
	if terrain.data == null:
		return
	if event is InputEventKey and event.pressed and not event.echo:
		_on_key(event.keycode)
	elif not _on_map_view():
		return
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		get_viewport().gui_release_focus()
		if _placing or _placing_repeater:
			var hit := camera.ground_under(event.position)
			if hit.is_finite() and _placing_repeater:
				add_repeater(hit.x, hit.z)
				_set_placing(false)
			elif hit.is_finite():
				add_person(hit.x, hit.z)
			else:
				ui.set_status("That is off the edge of the map. Click on the terrain.", true)
			return
		_press_at = event.position
		_press_person = ui.overlay.person_at(event.position)
		if _press_person != null:
			select(_press_person, true)
		else:
			var k := ui.overlay.link_at(event.position)
			if k >= 0:
				ui.results.show()
				ui.results.select(k)


# Dragging is followed here so it carries on over panels and always ends.
func _input(event: InputEvent) -> void:
	if _press_person == null or not is_instance_valid(_press_person):
		return
	if event is InputEventMouseMotion:
		if not _dragging and event.position.distance_to(_press_at) > DRAG_START_PX:
			_dragging = true
		if _dragging:
			var hit := camera.ground_under(event.position)
			if hit.is_finite():
				_press_person.hold_at(hit.x, hit.z)
				_mark_stale()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		if _dragging and _press_person.held:
			_press_person.drop_at(_press_person.position.x, _press_person.position.z)
		_dragging = false
		_press_person = null


func _on_key(key: Key) -> void:
	var walking := walker.view != FirstPersonController.View.OFF
	match key:
		KEY_ESCAPE:
			if flyer.active:
				flyer.stop()
			elif walking:
				walker.leave()
			else:
				_set_placing(false)
		KEY_SHIFT:
			if walking:
				_take_off()
			elif flyer.active and _took_off != null:
				_land()
		KEY_SPACE:
			if flyer.active and not flyer.touring():
				_fly_link()
		KEY_F:
			if walking:
				walker.leave()
			elif not flyer.active:
				_enter(false)
		KEY_V:
			if walking:
				walker.enter(walker.person, walker.view == FirstPersonController.View.FIRST)
		KEY_R:
			if walking:
				vision = ((vision + 1) % 3) as Vision
				_refresh_visuals()
			elif flyer.active:
				_flight_heat = not _flight_heat
				_refresh_visuals()
		KEY_G:
			if walking:
				shell = not shell
				_refresh_visuals()
		KEY_P:
			if _on_map_view():
				_set_placing(not _placing)
		KEY_DELETE:
			_delete_selected()


func _enter(third_person: bool) -> void:
	if selected == null:
		ui.set_status("Select a station first.", true)
		return
	_set_placing(false)
	if selected.held:
		selected.drop_at(selected.position.x, selected.position.z)
	walker.enter(selected, third_person)


## True in the ordinary map view: nobody is walking or flying.
func _on_map_view() -> bool:
	return walker.view == FirstPersonController.View.OFF and not flyer.active


## The Fly button: along the chosen link, or freely if there is none.
func _fly() -> void:
	if terrain.data == null:
		return
	_set_placing(false)
	_took_off = null
	if not _fly_link():
		var at := selected.position if selected != null else camera.pivot
		flyer.start_free(Vector3(at.x, terrain.data.get_height(at.x, at.z) + 15.0, at.z), camera.yaw, -0.1)


## Starts the flight along the chosen link, by way of its repeater if it has
## one. Returns false if there is no link to fly.
func _fly_link() -> bool:
	var k := ui.overlay.chosen_link
	if k < 0 or k >= links.size():
		return false
	var r := links[k]
	var stops := PackedVector3Array([ui.overlay.link_end(r, "a")])
	for p in people:
		if p.config.label == r.get("via", ""):
			stops.append(Vector3(p.position.x, terrain.data.get_height(p.position.x, p.position.z) + p.snapshot().antenna_agl(), p.position.z))
	stops.append(ui.overlay.link_end(r, "b"))
	if stops[0].distance_to(stops[-1]) < 5.0:
		return false
	var name_of_link := "%s - %s" % [r["a"], r["b"]] + (" by %s" % r["via"] if stops.size() > 2 else "")
	flyer.start_tour(stops, name_of_link)
	return true


## Shift while walking: the view lifts off and the person stays behind.
func _take_off() -> void:
	var who := walker.person
	var behind := walker.view == FirstPersonController.View.THIRD
	var from := walker.camera.global_position
	var turn := walker.camera.rotation
	walker.leave()
	_took_off = who
	_took_off_behind = behind
	flyer.start_free(from, turn.y, turn.x)


func _land() -> void:
	var who := _took_off
	flyer.stop()
	walker.enter(who, _took_off_behind)


func _on_view_changed() -> void:
	var walking := walker.view != FirstPersonController.View.OFF
	if flyer.active:
		ui.hud.watch_flight(ui.overlay.chosen_link >= 0, _took_off != null)
	else:
		_took_off = null
	var away := walking or flyer.active
	camera.set_process_unhandled_input(not away)
	ui.set_first_person(away)
	ui.overlay.walking = away
	ui.overlay.viewer = walker.person if walker.view == FirstPersonController.View.FIRST else null
	if not flyer.active:
		ui.hud.watch(walker.person, ui.station.group)
	_live_wait = 0.0
	if not walking:
		_live_links = []
		vision = Vision.OFF
	if not away:
		camera.make_current()
		if selected != null:
			select(selected)
	_refresh_visuals()


# --- Simulation ------------------------------------------------------------

func _snapshots() -> Array[StationConfig]:
	var list: Array[StationConfig] = []
	for p in people:
		list.append(p.snapshot())
	return list


func simulate() -> void:
	if _running != null:
		return
	if terrain.data == null or veg == null or people.is_empty():
		ui.set_status("Place at least one station first (P), then simulate.", true)
		return
	if not _wood_timer.is_stopped():
		_wood_timer.stop()
		_rebuild_woods()
	if not _leave_empty_repeater_channel():
		ui.set_status("")
	var budget := LinkBudget.create(terrain.data, veg, ui.environment.env)
	# On a plain channel repeaters are off. On a repeater channel theirs is the
	# only signal that anyone hears.
	var stations := _snapshots()
	var heard: Array[StationConfig] = stations.filter(func(s: StationConfig) -> bool: return s.is_repeater() == budget.duplex)
	if not budget.duplex:
		stations = heard
	if heard.is_empty():
		# A repeater channel without a repeater was dealt with above.
		ui.set_status("A repeater is only used when Talk through a repeater is on. Turn it on in the Station tab.", true)
		return
	_everyone = stations
	_changed_while_running = false

	# The typical radio assumed at every square of the map.
	var receiver := StationConfig.new()
	receiver.use_band(ui.environment.env.band)
	receiver.apply_defaults(ui.receiver_type)
	receiver.solve_pattern()

	_running = Heatmap.new()
	_running.start(budget, heard, receiver, _coverage_area(stations), ui.grid)
	_running_reach = Reach.new()
	_running_reach.start(budget, stations, receiver)
	_new_links = []
	var found := _new_links
	_link_task = WorkerThreadPool.add_task(func() -> void:
		found.append_array(budget.network(stations)))
	ui.set_progress(0.0)


## A rectangle around everyone, widened by the chosen radius, cut to the map.
func _coverage_area(stations: Array[StationConfig]) -> Rect2:
	var size := terrain.data.size_m()
	var whole := Rect2(-size * 0.5, size)
	if ui.radius_mi == 0:
		return whole
	var r := Rect2(stations[0].position, Vector2.ZERO)
	for s in stations:
		r = r.expand(s.position)
	return r.grow(ui.radius_mi * Units.METERS_PER_MILE).intersection(whole)


func _poll_simulation() -> void:
	if _running == null:
		return
	ui.set_progress((_running.progress() + _running_reach.progress()) * 0.5)
	if not _running.done() or not _running_reach.done() or not WorkerThreadPool.is_task_completed(_link_task):
		return
	WorkerThreadPool.wait_for_task_completion(_link_task)
	_link_task = -1
	_running.finish()
	_running_reach.finish()
	heat = _running
	_reach = _running_reach
	_running = null
	_running_reach = null
	links = _new_links
	if heat.budget.duplex:
		heat.add_people(_everyone, links)
	_stale = _changed_while_running
	ui.set_progress(-1.0)
	_show_results()
	ui.results.visible = not links.is_empty() and _on_map_view() and not _hide_table
	_hide_table = false
	_save()


func _cancel_simulation() -> void:
	if _running != null:
		_running.cancel()
		_running_reach.cancel()
		_running = null
		_running_reach = null
	if _link_task != -1:
		WorkerThreadPool.wait_for_task_completion(_link_task)
		_link_task = -1
	ui.set_progress(-1.0)


func _show_results() -> void:
	# Stay on the same link after another simulation, if it is still there.
	var kept := _find_link(_focus_key) if ui.overlay.focused else -1
	ui.overlay.links = links
	ui.overlay.chosen_link = -1
	if kept < 0:
		_set_focus(false)
	ui.show_coverage(heat)
	var p := heat.budget.env.percent if heat != null else Vector3.ZERO
	ui.results.show_links(links, _confidence_text(p), heat.budget.f_mhz if heat != null else 0.0)
	ui.results.profile.show_link({}, veg, true, 462.6)
	if links.is_empty():
		ui.results.hide()
	else:
		ui.results.select(maxi(kept, 0))
	ui.set_stale(_stale)
	_refresh_visuals()


static func _confidence_text(p: Vector3) -> String:
	return "%d%% of the time, %d%% of places, %d%% confidence" % [p.x, p.y, p.z]


## Clicking a row shows only that link. Clicking it again shows them all.
func _on_link_clicked(index: int) -> void:
	var key := _link_key(links[index])
	var same := ui.overlay.focused and key == _focus_key
	_focus_key = key
	_set_focus(not same)


func _set_focus(on: bool) -> void:
	if ui.overlay.focused == on and not on:
		return
	ui.overlay.focused = on
	ui.results.set_focused(on)
	ui.set_focused(on)
	_refresh_visuals()


static func _link_key(r: Dictionary) -> String:
	return "%s-%s%s" % [r["a"], r["b"], " by repeater" if r.has("via") else ""]


func _find_link(key: String) -> int:
	for k in links.size():
		if _link_key(links[k]) == key:
			return k
	return -1


## Should this person's bubble be drawn? One link on its own brings its own
## bubbles, whatever is switched on or off.
func _bubble_wanted(label: String) -> bool:
	if ui.overlay.focused:
		return label in ui.overlay.chosen_people()
	return people.any(func(p: Person) -> bool: return p.config.label == label and p.config.show_bubble)


func _choose_link(index: int) -> void:
	ui.overlay.chosen_link = index
	ui.results.profile.show_link(links[index], heat.budget.veg, heat.budget.env.vegetation != 0, heat.budget.f_mhz)


func _mark_stale() -> void:
	_changed_while_running = true
	if heat != null and not _stale:
		_stale = true
		ui.set_stale(true)
		_refresh_visuals()


func _export(path: String) -> void:
	if heat == null:
		return
	var confidence := _confidence_text(heat.budget.env.percent)
	var coverage_path := path.get_basename() + "_coverage.csv"
	for item: Array in [[path, ResultsPanel.to_csv(links, confidence, heat.budget.f_mhz)], [coverage_path, heat.to_csv(terrain.data)]]:
		var file := FileAccess.open(item[0], FileAccess.WRITE)
		if file == null:
			ui.set_status("Could not write %s" % item[0], true)
			return
		file.store_string(item[1])
	ui.set_status("Saved %s and %s" % [path.get_file(), coverage_path.get_file()])


# --- What is drawn ---------------------------------------------------------

func _refresh_visuals() -> void:
	if terrain.data == null:
		return
	var walking := walker.view != FirstPersonController.View.OFF
	ui.overlay.links = links
	ui.overlay.stale = _stale
	ui.overlay.queue_redraw()
	_refresh_coverage(walking)
	_refresh_fresnel()
	_refresh_bubbles(walking or flyer.active)
	var group := ui.station.group
	for p in people:
		var power := p.config.tx_dbm(group) - p.config.feed_loss_db()
		if walking and p == walker.person:
			# Inside its own pattern: a small see-through shell, only if asked.
			p.show_pattern(shell, true, SHELL_SIZE_M, 47.0, 0.55)
		else:
			p.show_pattern(ui.show_patterns and _bubble_wanted(p.config.label) and not ui.pattern_reach and not walking and not flyer.active, ui.pattern_lines, ui.pattern_size_m, power, maxf(ui.bubble_opacity, 0.4) if ui.pattern_lines else ui.bubble_opacity)
		p.set_beam(false)
	_refresh_beams()
	ui.hud.vision_text = ["Radio vision: off (R)", "Radio vision: my coverage", "Radio vision: what I can hear"][vision]
	if vision == Vision.MY_COVERAGE and (heat == null or _walker_map() < 0):
		ui.hud.vision_text += "\nRun Simulate first to see this."
	elif vision == Vision.MY_COVERAGE and _stale:
		ui.hud.vision_text += "\nStale: from the last simulation."


## Which coverage map belongs to the person being walked, or -1.
func _walker_map() -> int:
	if heat != null and walker.person != null:
		for k in heat.stations.size():
			if heat.stations[k].label == walker.person.config.label:
				return k
	return -1


func _refresh_coverage(walking: bool) -> void:
	var m := terrain.material
	var which := ui.coverage_station - 1  # -1 = strongest of all
	var mode: int = ui.coverage_mode
	if walking:
		which = _walker_map()
		mode = UIPanel.CoverageMode.SIGNAL if vision == Vision.MY_COVERAGE and which >= 0 else UIPanel.CoverageMode.OFF
	if flyer.active and not _flight_heat:
		mode = UIPanel.CoverageMode.OFF
	elif flyer.active and mode == UIPanel.CoverageMode.OFF:
		mode = UIPanel.CoverageMode.SIGNAL
	if heat == null or heat.dbm.is_empty() or which >= heat.dbm.size():
		mode = UIPanel.CoverageMode.OFF
	m.set_shader_parameter(&"coverage_mode", mode)
	if mode == UIPanel.CoverageMode.OFF:
		if heat != null and not walking:
			ui.update_legend(heat)
		return
	var layer := heat.strongest() if which < 0 else {"dbm": heat.dbm[which], "status": heat.status[which]}
	var dbm: PackedFloat32Array = layer["dbm"]
	m.set_shader_parameter(&"coverage_dbm", ImageTexture.create_from_image(Image.create_from_data(heat.columns, heat.rows, false, Image.FORMAT_RF, dbm.to_byte_array())))
	m.set_shader_parameter(&"coverage_los", ImageTexture.create_from_image(Image.create_from_data(heat.columns, heat.rows, false, Image.FORMAT_R8, layer["status"])))
	m.set_shader_parameter(&"coverage_area", Vector4(heat.area.position.x, heat.area.position.y, heat.area.size.x, heat.area.size.y))
	m.set_shader_parameter(&"sensitivity", heat.budget.sensitivity)
	m.set_shader_parameter(&"tier_margins", Vector3(EnvSettings.strong_db(), EnvSettings.usable_db(), EnvSettings.marginal_db()))
	m.set_shader_parameter(&"coverage_opacity", ui.coverage_opacity)
	m.set_shader_parameter(&"hatch_shadow", ui.hatch)
	m.set_shader_parameter(&"coverage_fade", 0.55 if _stale else 1.0)
	if not walking:
		ui.update_legend(heat)


## One bubble per person, from the last simulation. With "From A" picked in the
## legend, only A's is drawn.
func _refresh_bubbles(walking: bool) -> void:
	for child in _bubbles.get_children():
		child.queue_free()
	ui.overlay.bubbles = []
	if _reach == null or walking or not ui.show_patterns or not ui.pattern_reach:
		return
	for k in _reach.stations.size():
		var s := _reach.stations[k]
		if not ui.overlay.focused and ui.coverage_station > 0 and ui.coverage_station - 1 != k:
			continue
		if not _bubble_wanted(s.label) or not people.any(func(p: Person) -> bool: return p.config.label == s.label):
			continue
		var points := _reach.edge(k, links)
		var fade := 0.5 if _stale else 1.0
		# The slider sets the see-through skin. Wireframe adds lines on top of it.
		for lines: bool in ([false, true] if ui.pattern_lines else [false]):
			var look := MeshInstance3D.new()
			look.mesh = _reach.build_mesh(k, points, lines)
			look.material_override = Person.glow(Color(s.color, (0.9 if lines else ui.bubble_opacity) * fade))
			look.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			_bubbles.add_child(look)
		ui.overlay.bubbles.append({"loop": _reach.outline(k, points), "color": Color(s.color, fade)})


## First Fresnel zone of each link as a long see-through ellipsoid.
func _refresh_fresnel() -> void:
	for child in _fresnel.get_children():
		child.queue_free()
	if not ui.show_fresnel:
		return
	for k in links.size():
		var r := links[k]
		if r.has("via") or not ui.overlay.link_shown(k):
			continue
		var a := ui.overlay.link_end(r, "a")
		var b := ui.overlay.link_end(r, "b")
		var half := Propagation.fresnel_radius(r["distance_m"] * 0.5, r["distance_m"] * 0.5, heat.budget.f_mhz)
		var along := (b - a).normalized()
		var side := along.cross(Vector3.UP).normalized()
		if side.is_zero_approx():
			side = Vector3.RIGHT
		var zone := MeshInstance3D.new()
		var ball := SphereMesh.new()
		ball.radial_segments = 24
		ball.rings = 48
		zone.mesh = ball  # 1 m across, stretched to fit below
		zone.material_override = Person.glow(Color(0.4, 0.7, 1.0, 0.22))
		zone.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		zone.transform = Transform3D(Basis(side * half * 2.0, along * a.distance_to(b), side.cross(along) * half * 2.0), (a + b) * 0.5)
		_fresnel.add_child(zone)


func _refresh_beams() -> void:
	if vision != Vision.WHAT_I_HEAR:
		return
	for r in _live_links:
		for p in people:
			if p.config.label == r["b"]:
				p.set_beam(true, LinkBudget.tier_color(r["margin_ba"]), r["distance_m"])


# --- Every frame -----------------------------------------------------------

func _process(delta: float) -> void:
	if _task != -1:
		_show_loading()
	_poll_simulation()
	if walker.view != FirstPersonController.View.OFF:
		_update_live(delta)


## Re-reads the links from the walking person to everyone else, off the main
## thread. The coverage map is not recomputed while walking.
func _update_live(delta: float) -> void:
	var who := walker.person
	if Vector2(who.velocity.x, who.velocity.z).length() > 0.1:
		_mark_stale()
	_live_wait -= delta
	if _live_task != -1:
		if not WorkerThreadPool.is_task_completed(_live_task):
			return
		WorkerThreadPool.wait_for_task_completion(_live_task)
		_live_task = -1
		_live_links = _live_pending
		ui.hud.links = _live_links
		for p in people:
			ui.hud.colors[p.config.label] = p.config.color
		_refresh_beams()
		ui.hud.refresh(ui.station.group)
	if _live_wait > 0.0 or veg == null:
		return
	_live_wait = LIVE_INTERVAL_S
	var budget := LinkBudget.create(terrain.data, veg, ui.environment.env)
	var stations: Array[StationConfig] = [who.snapshot()]
	for p in people:
		if p != who:
			stations.append(p.snapshot())
	var found: Array[Dictionary] = []
	_live_pending = found
	_live_task = WorkerThreadPool.add_task(func() -> void:
		found.append_array(budget.network(stations, 600, true)))


func _physics_process(_delta: float) -> void:
	if terrain.data == null or not _on_map_view():
		return
	var hit := camera.ground_under(get_viewport().get_mouse_position())
	if not hit.is_finite():
		ui.set_cursor_text("Cursor: off the map\n")
		return
	var text := "Cursor: %s E, %s N of center\nGround %s" % [Units.distance(hit.x, 2), Units.distance(-hit.z, 2), Units.feet(hit.y)]
	if ui.hide_gps and not terrain.data.geo.is_empty():
		# Miles from the center would give the place away just as well.
		text = "Cursor: GPS hidden\nGround %s" % Units.feet(hit.y)
	elif not terrain.data.geo.is_empty():
		var ll := terrain.data.to_lat_lon(hit.x, hit.z)
		text += "  (%.4f, %.4f)" % [ll.x, ll.y]
	ui.set_cursor_text(text)


func _exit_tree() -> void:
	if _running != null:
		_running.cancel()
		_running_reach.cancel()
	for task in [_task, _link_task, _live_task]:
		if task != -1:
			WorkerThreadPool.wait_for_task_completion(task)
