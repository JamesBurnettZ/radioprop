extends SceneTree
## Automated checks. From the project folder:
##   godot --headless --path . --import          (first time only)
##   godot --headless --path . -s tests/run_tests.gd
## They need a test build of the native library; see native/BUILD.md.

var _failures := 0


## A crashed test stops quietly, so every engine or script error is counted too.
class ErrorCounter extends Logger:
	var count := 0

	func _log_error(_function: String, _file: String, _line: int, _code: String, _rationale: String,
			_editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
		if error_type != ERROR_TYPE_WARNING:
			count += 1


var _errors := ErrorCounter.new()


func _initialize() -> void:
	OS.add_logger(_errors)
	seed(12345)
	_test_height_sampling()
	_test_profile()
	_test_generator()
	_test_sample_dem()
	_test_bad_files()
	_test_direct_import()
	_test_gps()
	_test_memory()
	_test_country_roads()
	await _test_flight()
	_test_free_space_and_two_ray()
	_test_antennas()
	_test_cable()
	_test_fresnel_and_horizon()
	_test_vegetation()
	_test_itm()
	_test_regulations()
	_test_bands()
	_test_clutter_and_noise()
	_test_links()
	_test_reach()
	_test_repeater()
	await _test_collision(TerrainGenerator.mountainous(20000.0, 7, 400.0))
	await _test_collision(_bumpy(130, 75, 12.5))  # not square, odd tile sizes
	await _test_falling_body()
	_test_detail_levels()
	await _test_trackpad()
	_check(_errors.count == 0, "no script or engine errors (%d)" % _errors.count)
	print("\n%s" % ("ALL TESTS PASSED" if _failures == 0 else "%d CHECK(S) FAILED" % _failures))
	quit(0 if _failures == 0 else 1)


func _check(ok: bool, what: String) -> void:
	print("  %s  %s" % ["ok  " if ok else "FAIL", what])
	if not ok:
		_failures += 1


func _bumpy(nx: int, nz: int, cell: float) -> TerrainData:
	var h := PackedFloat32Array()
	for k in nx * nz:
		h.append(1600.0 + randf() * cell * 0.4)
	return TerrainData.create(h, nx, nz, cell)


func _test_height_sampling() -> void:
	print("Height sampling")
	# 2 x 2 grid, 10 m apart: NW 0, NE 10, SW 20, SE 50.
	var t := TerrainData.create(PackedFloat32Array([0, 10, 20, 50]), 2, 2, 10.0)
	_check(t.get_height(-5, -5) == 0.0, "row 0, column 0 is the north-west corner")
	_check(t.get_height(5, -5) == 10.0, "+X is east")
	_check(t.get_height(-5, 5) == 20.0, "+Z is south")
	_check(t.get_height(0, 0) == 15.0, "center lies on the NE-SW split line")
	_check(t.get_height(99, 99) == 50.0, "off-map positions use the edge")
	_check(t.contains(5, 5) and not t.contains(5.1, 0), "contains() knows the map edge")


func _test_profile() -> void:
	print("Path profile")
	var t := TerrainData.create(PackedFloat32Array([0, 100, 0, 100]), 2, 2, 1000.0)
	var p := t.sample_profile(Vector2(-500, 0), Vector2(500, 0), 30.0)
	var h: PackedFloat32Array = p["heights"]
	_check(h.size() == 35 and absf(p["step_m"] * 34.0 - 1000.0) < 0.001, "even steps no longer than asked, exact total length")
	_check(is_zero_approx(h[0]) and is_equal_approx(h[34], 100.0) and is_equal_approx(h[17], 50.0), "a steady slope stays a straight line")


func _test_generator() -> void:
	print("Procedural terrain")
	var flat := TerrainGenerator.flat(20000.0)
	_check(flat.min_m == 0.0 and flat.max_m == 0.0 and flat.size_m() == Vector2(20000, 20000), "flat is level and the right size")
	var a := TerrainGenerator.mountainous(20000.0, 7, 400.0)
	_check(a.heights == TerrainGenerator.mountainous(20000.0, 7, 400.0).heights, "same seed gives the same land")
	_check(a.heights != TerrainGenerator.mountainous(20000.0, 8, 400.0).heights, "another seed gives different land")
	_check(absf(a.max_m - a.min_m - 400.0) < 0.01, "relief is as requested (%.2f m)" % (a.max_m - a.min_m))


func _test_sample_dem() -> void:
	print("Real elevation data (Augusta County sample)")
	var start := Time.get_ticks_msec()
	var r := TerrainLoader.load_json("res://data/augusta_va.json")
	_check(not r.has("error"), "loads in %d ms %s" % [Time.get_ticks_msec() - start, r.get("error", "")])
	if r.has("error"):
		return
	var t: TerrainData = r["terrain"]
	var meta: Dictionary = JSON.parse_string(FileAccess.get_file_as_string("res://data/augusta_va.json"))
	_check(absf(t.min_m - meta["elevation_min_m"]) < 0.01 and absf(t.max_m - meta["elevation_max_m"]) < 0.01, "full 16-bit range is recovered")
	var steps := {}
	for h in t.heights:
		steps[h] = true
	_check(steps.size() > 10000, "%d distinct heights (an 8-bit load would give 256)" % steps.size())
	var b: Dictionary = meta["bounds"]
	var half := t.size_m() * 0.5
	var north := t.to_lat_lon(0, -half.y)
	var east := t.to_lat_lon(half.x, 0)
	_check(absf(north.x - b["north"]) < 0.0001 and absf(east.y - b["east"]) < 0.0001, "latitude/longitude readout agrees with the converter")
	# Reference corner computed with PROJ (azimuthal equidistant, WGS84).
	var corner := TerrainData.offset_to_lat_lon(38.18, -79.1414, 36000, -36000)
	_check(absf(corner[0] - 38.5035920) < 0.00003 and absf(corner[1] + 78.7286913) < 0.00003, "map corner is within 3 m of PROJ")
	_check(t.outlines.size() == 3, "county and city borders are loaded")
	var veg := Vegetation.surveyed(t)
	_check(veg.percent_woods() > 50.0 and veg.percent_woods() < 80.0, "land cover shows %.0f%% woods" % veg.percent_woods())


func _test_direct_import() -> void:
	print("Opening downloaded tiles directly")
	# A made-up SRTM tile, N38W080, whose height rises 1 m per sample eastward.
	var path := "user://N38W080.hgt"
	var raw := PackedByteArray()
	raw.resize(1201 * 1201 * 2)
	for row in 1201:
		for column in 1201:
			var at := (row * 1201 + column) * 2
			raw[at] = column >> 8
			raw[at + 1] = column & 255
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(raw)
	file.close()
	var seen := DemImport.inspect(PackedStringArray([path]))
	_check(seen.has("middle") and seen["middle"].is_equal_approx(Vector2(38.5, -79.5)), "opens an SRTM .hgt file %s" % seen.get("error", ""))
	_near(DemImport.height_at(path, 38.5, -79.5), 600.0, 0.001, "middle of the tile (m)")
	_near(DemImport.height_at(path, 38.25, -79.75), 300.0, 0.001, "a quarter of the way east (m)")
	_check(is_nan(DemImport.height_at(path, 39.5, -79.5)), "outside the tile there is no height")
	var start := Time.get_ticks_msec()
	var r := DemImport.build(PackedStringArray([path]))
	_check(r.has("terrain") and absf((r["terrain"] as TerrainData).get_height(0, 0) - 600.0) < 0.01,
			"builds a map of the whole tile in %d ms %s" % [Time.get_ticks_msec() - start, r.get("error", "")])
	_near(DemImport.progress(), 1.0, 0.0, "progress ends at 1")
	if r.has("terrain"):
		var t: TerrainData = r["terrain"]
		# 1201 samples a side is 3 arc-seconds: north-south on the ellipsoid at 38.5 N.
		_near(t.cell_m, 92.50, 0.05, "keeps every sample: spacing (m)")
		var half := t.size_m() * 0.5
		var ne := t.to_lat_lon(half.x, -half.y)
		var sw := t.to_lat_lon(-half.x, half.y)
		_check(ne.x <= 39.0 and ne.y <= -79.0 and sw.x >= 38.0 and sw.y >= -80.0, "the map lies inside the tile")
		_check(ne.x > 38.99 and sw.x < 38.01 and ne.y > -79.02 and sw.y < -79.98, "and fills nearly all of it")
		_check(not t.title.contains("filled in"), "no part of it is made up")
		var east := t.to_lat_lon(half.x * 0.5, 0)
		_near(t.get_height(half.x * 0.5, 0), (east.y + 80.0) * 1200.0, 0.05, "height a quarter of the way in matches the file (m)")
	var small := DemImport.build(PackedStringArray([path]), 100000)
	_check(small.has("terrain") and small["terrain"].nx * small["terrain"].nz <= 100000, "a sample limit widens the spacing to fit")
	# A second tile with a one-degree gap between them.
	var apart := "user://N40W080.hgt"
	file = FileAccess.open(apart, FileAccess.WRITE)
	file.store_buffer(raw)
	file.close()
	_check(DemImport.build(PackedStringArray([path, apart])).has("error"), "tiles that do not touch report an error")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(apart))
	_check(DemImport.inspect(PackedStringArray(["res://data/augusta_va.png"])).has("error"), "a file that is not elevation data reports an error")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _test_gps() -> void:
	print("GPS coordinates")
	for text: String in ["38.1496, -79.0717", "38.1496,-79.0717", "  (38.1496, -79.0717) ", "38.1496 -79.0717", "38.1496° N, 79.0717° W",
			"79.0717 W, 38.1496 N", "Lat: 38.1496 Lon: -79.0717", "38°08'58.56\"N 79°04'18.12\"W", "38° 8′ 58.56″ N, 79° 4′ 18.12″ W",
			"N 38 08.976 W 079 04.302", "38-08-58.56N 79-04-18.12W", "38.1496, −79.0717",
			"https://www.google.com/maps/@38.1496,-79.0717,15z", "https://www.google.com/maps?q=38.1496%2C-79.0717",
			"https://www.google.com/maps/place/X/@38.2,-79.1,17z/data=!3m1!8m2!3d38.1496!4d-79.0717",
			"https://maps.apple.com/?ll=38.1496,-79.0717&z=14", "https://www.openstreetmap.org/#map=15/38.1496/-79.0717",
			"https://www.google.com/maps/search/38.1496,+-79.0717"]:
		var got := Gps.parse(text)
		_check(not got.has("error") and absf(got["lat"] - 38.1496) < 1e-6 and absf(got["lon"] + 79.0717) < 1e-6, "reads %s" % text)
	for text: String in ["", "hello", "38.1", "95.0, -79.0", "38 75.0 N 79 04.3 W", "38.1 N, 79.0 N", "https://maps.app.goo.gl/abc123"]:
		_check(Gps.parse(text).has("error"), "refuses \"%s\"" % text)
	var t := TerrainGenerator.flat(72000.0)
	t.geo = {"lat": 38.18, "lon": -79.1414}
	var worst := 0.0
	for k in 200:
		var p := Vector2(randf_range(-36000, 36000), randf_range(-36000, 36000))
		var ll := TerrainData.offset_to_lat_lon(38.18, -79.1414, p.x, p.y)
		worst = maxf(worst, t.from_lat_lon(ll[0], ll[1]).distance_to(p))
	_check(worst < 0.05, "GPS to map and back agrees (worst %.4f m)" % worst)


func _test_flight() -> void:
	print("Low flight")
	await process_frame
	var terrain := Terrain.new()
	root.add_child(terrain)
	terrain.show_terrain(TerrainLoader.load_json("res://data/augusta_va.json")["terrain"])
	var flyer := Flyer.new()
	flyer.terrain = terrain
	root.add_child(flyer)
	var t := terrain.data
	for ends: Array in [[Vector2(3000, -5900), Vector2(3200, 4600)], [Vector2(-9000, -9000), Vector2(6000, 3000)]]:
		var a: Vector2 = ends[0]
		var b: Vector2 = ends[1]
		var h_b := t.get_height(b.x, b.y) + 1.7
		flyer.start_tour(PackedVector3Array([Vector3(a.x, t.get_height(a.x, a.y) + 6.0, a.y), Vector3(b.x, h_b, b.y)]), "A - B")
		var lowest := INF
		var highest := 0.0
		var near_15 := 0
		var blocked := -INF
		var turns := PackedVector2Array()
		var last_speed := 0.0
		var roughest := 0.0
		var ys := PackedFloat32Array()
		for k in 60 * 1100:
			flyer.advance(1.0 / 60.0, Vector2.ZERO)
			var p := flyer.camera.position
			lowest = minf(lowest, p.y - t.get_height(p.x, p.z))
			var up := p.y - t.get_height(p.x, p.z)
			highest = maxf(highest, up)
			near_15 += int(absf(Units.to_feet(up) - 15.0) <= 2.0)
			blocked = maxf(blocked, flyer.above_line_m())
			if flyer.velocity.length() < 0.5 and last_speed >= 0.5:
				turns.append(Vector2(p.x, p.z))
			last_speed = flyer.velocity.length()
			ys.append(p.y)
		for k in range(12, ys.size() - 12):
			roughest = maxf(roughest, absf(ys[k + 12] - 2.0 * ys[k] + ys[k - 12]) / 0.04)
		_check(lowest >= Flyer.LEAST_M - 0.01, "never closer than %.1f m to the ground" % lowest)
		_check(Units.to_feet(lowest) > 9.8 and Units.to_feet(highest) < 25.0 and near_15 > 60 * 1100 * 0.9, "stays %.1f to %.1f ft up, within 2 ft of 15 for %.1f%% of the time" % [Units.to_feet(lowest), Units.to_feet(highest), near_15 / 660.0])
		var profile := t.sample_profile(a, b, 20.0)
		var los := LineOfSight.analyse(profile["heights"], profile["step_m"], 6.0, 1.7, 462.6)
		# At the link table's tightest spot, both must give the same figure.
		var spot := a.lerp(b, los["worst_index"] * profile["step_m"] / a.distance_to(b))
		flyer.camera.position = Vector3(spot.x, 0.0, spot.y)
		_check(absf(flyer.above_line_m() - los["above_line_m"]) < 0.1 and blocked >= los["above_line_m"] - 1.0, "ground %.1f m over the line, as in the link table" % flyer.above_line_m())
		_check(turns.size() >= 3 and turns[0].distance_to(b) < 2.0 and turns[1].distance_to(a) < 2.0 and turns[2].distance_to(b) < 2.0, "goes A to B, back to A, and round again (%d ends reached)" % turns.size())
		_check(roughest < 90.0, "roughest bump %.1f m/s2" % roughest)
	flyer.start_free(Vector3(0, t.get_height(0, 0) + 2.0, 0), 0.0, 0.0)
	for k in 120:
		flyer.advance(1.0 / 60.0, Vector2(0, 1))
	_check(flyer.camera.position.z < -50.0 and absf(flyer.camera.position.x) < 1.0, "W flies the way the camera looks")
	for k in 60 * 400:
		flyer.speed = 200.0
		flyer.advance(1.0 / 60.0, Vector2(0, 1))
	_check(t.contains(flyer.camera.position.x, flyer.camera.position.z), "stops at the edge of the map")
	flyer.stop()
	flyer.free()
	terrain.free()


func _test_country_roads() -> void:
	print("Country roads are not towns")
	var t := TerrainGenerator.flat(8000.0)
	var cover := PackedByteArray()
	cover.resize(t.nx * t.nz)
	cover.fill(81)  # pasture
	@warning_ignore("integer_division")
	var mid := t.nx / 2
	for j in t.nz:
		cover[j * t.nx + mid] = 22  # a paved road running north to south
		for i in mid / 2:
			cover[j * t.nx + i] = 22  # a suburb covering the west
	t.landcover = cover
	var budget := LinkBudget.create(t, Vegetation.surveyed(t), EnvSettings.new())
	var a := StationConfig.new()
	var b := StationConfig.new()
	b.position = Vector2(3000, 1500)  # in the pasture
	a.position = Vector2(-3200, 0)
	var suburb := budget.clutter(a, b, 5000.0)
	a.position = Vector2((mid + 0.5 - t.nx * 0.5) * t.cell_m, 0)
	var road := budget.clutter(a, b, 5000.0)
	_check(budget.surroundings_of(a) == EnvSettings.Surroundings.SUBURBAN and road > 0.0 and road < suburb * 0.35, "a road costs %.1f dB, a suburb %.1f dB" % [road, suburb])
	a.surroundings = EnvSettings.Surroundings.SUBURBAN
	_near(budget.clutter(a, b, 5000.0), suburb, 0.01, "choosing Suburban by hand gives the full loss (dB)")
	_near(a.body_loss(), 3.0, 0.0, "handheld in the hand (dB)")
	a.ground_plane = AntennaPattern.GroundPlane.VEHICLE_ROOF
	_near(a.body_loss(), 0.0, 0.0, "handheld on a car antenna (dB)")


func _test_memory() -> void:
	print("Remembering between runs")
	const MEMORY := "user://test_memory.json"
	AppMemory.set_path(MEMORY)
	AppMemory.forget()
	_check(AppMemory.recall().is_empty(), "nothing at first")
	_check(AppMemory.remember({"pins": [{"name": "Home \"1\"", "lat": 38.14961234567, "lon": -79.07171234567}]}), "writes")
	var pins := AppMemory.usable_pins(AppMemory.recall().get("pins"))
	_check(pins.size() == 1 and pins[0]["lat"] == 38.14961234567 and pins[0]["name"] == "Home \"1\"", "reads back exactly")
	_check(AppMemory.remember({"pins": []}) and AppMemory.recall()["pins"].is_empty(), "replaces the old file")
	_check(AppMemory.usable_pins([{"lat": "x"}, 5, {"lat": 100.0, "lon": 0.0}, {"lat": 1.0, "lon": 2.0}]).size() == 1, "skips damaged pins")
	for pair: Array in [[StationConfig.new(), StationConfig.new(), StationConfig.limits()], [EnvSettings.new(), EnvSettings.new(), EnvSettings.limits()]]:
		var before: Object = pair[0]
		for key: String in pair[2]:  # a value unlike the default in every setting
			var low: float = pair[2][key][0]
			var high: float = pair[2][key][1]
			var odd := low + (high - low) * 0.37
			before.set(key, int(high) if before.get(key) is int else (Vector3(odd, 20, 30) if before.get(key) is Vector3 else odd))
		AppMemory.remember({"it": AppMemory.to_data(before)})
		AppMemory.apply_data(pair[1], AppMemory.recall()["it"], pair[2])
		var wrong := []
		for key: String in pair[2]:
			if str(before.get(key)) != str(pair[1].get(key)):
				wrong.append(key)
		_check(wrong.is_empty(), "%d settings come back unchanged %s" % [pair[2].size(), wrong if not wrong.is_empty() else ""])
	var safe := StationConfig.new()
	AppMemory.apply_data(safe, {"antenna": 99.0, "watts": "lots", "cable": -4.0, "color": "zzz"}, StationConfig.limits())
	_check(safe.antenna == AntennaPattern.types(Regulations.Band.BAND_2M).size() - 1 and safe.watts == 5.0 and safe.cable == 0, "impossible settings are put right")
	var file := FileAccess.open(MEMORY, FileAccess.WRITE)
	file.store_string("{ broken")
	file.close()
	_check(AppMemory.recall().is_empty(), "ignores a damaged file")
	AppMemory.forget()
	_check(not FileAccess.file_exists(MEMORY), "forgets")


func _test_bad_files() -> void:
	print("Bad input")
	_check(TerrainLoader.load_json("res://nope.json").has("error"), "missing file reports an error")
	_check(TerrainLoader.decode_png16(PackedByteArray([1, 2, 3])).has("error"), "a non-PNG reports an error")
	var eight_bit := Image.create(4, 4, false, Image.FORMAT_L8).save_png_to_buffer()
	_check(TerrainLoader.decode_png16(eight_bit).has("error"), "an 8-bit PNG reports an error")


func _near(got: float, want: float, tolerance: float, what: String) -> void:
	_check(absf(got - want) <= tolerance, "%s: %.3f (expected %.3f)" % [what, got, want])


func _test_free_space_and_two_ray() -> void:
	print("Free space and two-ray")
	# Textbook form: 32.45 + 20 log10(km) + 20 log10(MHz).
	_near(Propagation.free_space_loss(1000.0, 462.6), 85.75, 0.02, "free space, 1 km at 462.6 MHz (dB)")
	_near(Propagation.free_space_loss(10000.0, 100.0), 92.45, 0.02, "free space, 10 km at 100 MHz (dB)")
	var cross := Propagation.two_ray_crossover(10.0, 1.5, 462.6)
	_near(cross, 4.0 * PI * 15.0 / 0.648, 0.5, "two-ray crossover, 10 m and 1.5 m (m)")
	_near(Propagation.two_ray_loss(cross, 10, 1.5, 462.6), Propagation.free_space_loss(cross, 462.6), 0.01, "both models agree at the crossover (dB)")
	_near(Propagation.two_ray_loss(cross * 0.5, 10, 1.5, 462.6), Propagation.free_space_loss(cross * 0.5, 462.6), 0.001, "closer in, it is free space (dB)")
	_near(Propagation.two_ray_loss(cross * 20.0, 10, 1.5, 462.6) - Propagation.two_ray_loss(cross * 10.0, 10, 1.5, 462.6), 12.04, 0.01, "farther out, doubling distance costs 12 dB")
	_near(Propagation.knife_edge_loss(0.0), 6.03, 0.02, "knife edge, grazing (dB)")
	_near(Propagation.watts_to_dbm(5.0), 36.99, 0.01, "5 W in dBm")


func _test_antennas() -> void:
	print("Antenna patterns")
	_near(AntennaPattern.directivity(0.0), 1.0, 0.001, "n = 0 radiates equally everywhere")
	_near(AntennaPattern.directivity(2.0), 1.5, 0.0001, "n = 2 is the short dipole")
	for gain: float in [2.0, 2.15, 6.0, 9.0, 12.0]:
		var n := AntennaPattern.solve_n(gain)
		_near(10.0 * Propagation.log10(AntennaPattern.directivity(n)), gain, 0.001, "solved n = %.2f gives the asked gain (dBi)" % n)
	_check(AntennaPattern.solve_n(-2.0) == 0.0, "below 0 dBi the shape stays round")
	_near(AntennaPattern.dbd_to_dbi(0.0), 2.15, 0.0, "0 dBd in dBi")
	var s := StationConfig.new()
	s.antenna = 5
	s.solve_pattern()
	_near(s.gain_toward(Vector2(1, 0), 0.0), 9.0, 0.01, "full gain at the horizon")
	s.tilt_deg = 20.0
	s.heading_deg = 90.0
	_check(s.gain_toward(Vector2(1, 0), 0.0) < 5.0 and s.gain_toward(Vector2(0, 1), 0.0) > 8.9, "tilting east costs gain east, not south")


func _test_cable() -> void:
	print("Cable")
	var loss := Cable.loss_db(2, 50.0, 0, Regulations.Band.BAND_GMRS)
	_near(loss, 3.5, 0.001, "50 ft of RG-58 (dB)")
	_near(Cable.percent_delivered(loss), 44.67, 0.01, "power reaching the antenna (%)")
	_near(Cable.loss_db(6, 100.0, 2, Regulations.Band.BAND_GMRS), 3.1, 0.001, "100 ft of LMR-400 and two connectors (dB)")


func _test_fresnel_and_horizon() -> void:
	print("Fresnel zone and horizon")
	_near(Propagation.fresnel_radius(5000, 5000, 462.6), 40.2, 0.1, "radius midway on 10 km (m)")
	_near(Propagation.radio_horizon(1.5, 1.5) / 1000.0, 10.09, 0.01, "horizon, 1.5 m to 1.5 m (km)")
	_near(Propagation.radio_horizon(10.0, 1.5) / 1000.0, 18.07, 0.01, "horizon, 10 m to 1.5 m (km)")
	# The same answers must come out of the profile test on flat ground.
	for heights: Array in [[1.5, 1.5], [10.0, 1.5]]:
		var lost := 0.0
		for d in range(5000, 30000, 50):
			var h := PackedFloat32Array()
			h.resize(201)
			if LineOfSight.analyse(h, d / 200.0, heights[0], heights[1], 462.6)["status"] == LineOfSight.Status.BLOCKED:
				lost = d
				break
		_near(lost / 1000.0, Propagation.radio_horizon(heights[0], heights[1]) / 1000.0, 0.15, "flat ground line of sight ends (km), %s m antennas" % str(heights))
	var hill := PackedFloat32Array()
	hill.resize(101)
	hill[40] = 60.0
	var los := LineOfSight.analyse(hill, 50.0, 10, 10, 462.6)
	_check(los["status"] == LineOfSight.Status.BLOCKED and los["worst_index"] == 40, "finds the blocking hill")
	_near(los["above_line_m"], 50.35, 0.1, "height of the hill above the line (m)")
	hill[40] = 0.0
	_check(LineOfSight.analyse(hill, 50.0, 60, 60, 462.6)["status"] == LineOfSight.Status.CLEAR, "tall masts are clear")
	_check(LineOfSight.analyse(hill, 50.0, 10, 10, 462.6)["status"] == LineOfSight.Status.PARTIAL, "low masts clip the Fresnel zone")


func _test_vegetation() -> void:
	print("Vegetation (ITU-R P.833)")
	_near(Vegetation.p833_loss(10.0, 0.12, 18.0), 18.0 * (1.0 - exp(-1.2 / 18.0)), 0.0001, "10 m of mixed woodland (dB)")
	_near(Vegetation.p833_loss(1.0, 0.12, 18.0), 0.12, 0.001, "starts at gamma per meter")
	_near(Vegetation.p833_loss(5000.0, 0.12, 18.0), 18.0, 0.001, "levels off at Am")
	var flat := TerrainGenerator.flat(10000.0)
	for pct: float in [0.0, 30.0, 100.0]:
		_near(Vegetation.procedural(flat, pct).percent_woods(), pct, 0.2, "foliage slider sets the wooded share (%)")
	var woods := Vegetation.procedural(flat, 100.0)
	var h := PackedFloat32Array()
	h.resize(101)
	var low := woods.path_loss(Vector2(-1000, 0), Vector2(1000, 0), h, 20.0, 1.5, 1.5, 462.6, 0.0, 2, 1.0)
	var high := woods.path_loss(Vector2(-1000, 0), Vector2(1000, 0), h, 20.0, 40.0, 40.0, 462.6, -5.0, 2, 1.0)
	_near(low["length_m"], 2000.0, 1.0, "low antennas look through all the trees (m)")
	_check(low["loss"] > 10.0 and low["loss"] <= 18.0 and high["loss"] == 0.0, "low path pays (%.1f dB), path above the trees does not" % low["loss"])


func _test_itm() -> void:
	print("ITM against the NTIA examples")
	for c in ItmBridge.run_validation():
		_near(c["got"], c["expected"], 0.01, "%.1f km at %.0f MHz (dB)" % [c["km"], c["f_mhz"]])


func _test_regulations() -> void:
	print("FCC limits")
	var list := Regulations.channels()
	_check(list.size() == 30, "30 channels")
	_near(list[EnvSettings.new().channel]["mhz"], 462.6, 0.0001, "default channel (MHz)")
	_near(list[7]["mhz"], 467.5625, 0.0001, "channel 8 (MHz)")
	_near(Regulations.max_watts(Regulations.Group.MAIN_462, Regulations.Radio.MOBILE, 3.0), 50.0, 0.0, "main channel mobile (W)")
	_near(Regulations.max_watts(Regulations.Group.MAIN_462, Regulations.Radio.FIXED, 3.0), 15.0, 0.0, "main channel fixed (W)")
	_near(Regulations.max_watts(Regulations.Group.INTERSTITIAL_467, Regulations.Radio.HANDHELD, 0.0), 0.5, 0.0001, "467 interstitial handheld (W)")
	_near(Regulations.max_watts(Regulations.Group.INTERSTITIAL_462, Regulations.Radio.BASE, 3.0103), 2.5, 0.001, "3 dBd of gain halves the 5 W ERP allowance (W)")
	_check(Regulations.max_watts(Regulations.Group.INTERSTITIAL_467, Regulations.Radio.MOBILE, 0.0) == 0.0 and Regulations.max_watts(Regulations.Group.INTERSTITIAL_462, Regulations.Radio.FIXED, 0.0) == 0.0, "stations not allowed on a channel get no power")
	_check(Regulations.max_watts(Regulations.Group.MAIN_467, Regulations.Radio.REPEATER, 0.0) == 50.0 and Regulations.max_watts(Regulations.Group.MAIN_462, Regulations.Radio.REPEATER, 0.0) == 0.0, "a repeater works on repeater channels only")
	_near(list[24]["tx_mhz"] - list[24]["mhz"], 5.0, 0.0001, "17R transmits 5 MHz up")
	_check(Regulations.partner(16, true) == 24 and Regulations.partner(24, false) == 16 and Regulations.partner(3, true) == 24, "17 pairs with 17R")



## 2 meter and 70 cm, against published figures and hand arithmetic.
func _test_bands() -> void:
	print("Bands")
	var env := EnvSettings.new()
	_check(env.band == Regulations.Band.BAND_GMRS and env.f_mhz() == 462.6, "GMRS is the default")
	for kind in 5:
		var s := StationConfig.new()
		s.apply_defaults(kind)
		_check(s.watts == 5.0, "%s starts at 5 W" % Regulations.radio_names()[kind])
	env.band = Regulations.Band.BAND_2M
	_near(env.f_mhz(), 146.52, 0.00001, "2 meter default (MHz)")
	_check(env.group() == Regulations.Group.HAM_SIMPLEX and not env.through_repeater(), "2 meters starts without a repeater")
	env.ham_repeater = true
	var small := TerrainGenerator.flat(4000.0)
	var ham := LinkBudget.create(small, Vegetation.procedural(small, 0.0), env)
	_check(env.through_repeater() and ham.duplex and ham.f_mhz == 146.52 and ham.group == Regulations.Group.HAM_REPEATER, "calculations use the band")
	env.band = Regulations.Band.BAND_GMRS
	_check(not env.through_repeater() and env.f_mhz() == 462.6, "amateur settings do not touch GMRS")
	_near(Propagation.free_space_loss(1000.0, 146.52), 75.77, 0.02, "free space, 1 km at 146.52 MHz (dB)")
	for band in 3:
		var mhz: float = [146.52, 446.0, 462.6][band]
		var list := AntennaPattern.types(band)
		_check(list.size() == [8, 8, 6][band], "%s has its own antennas" % Regulations.band_names()[band])
		_near(list[1]["length_m"], 299.79 / mhz / 4.0 * 0.95, 0.01, "quarter wave is a quarter wave long (m)")
		for a in list:
			# A long antenna's gain is about 2 x length / wavelength. The ground plane mirrors
			# it, which doubles the length. Allow 2 dB, as ratings are optimistic.
			var long: float = maxf(a["length_m"] * (2.0 if a["needs_plane"] else 1.0), 0.5 * 299.79 / mhz)
			_check(a["gain_dbi"] <= 10.0 * Propagation.log10(2.0 * long * mhz / 299.79) + 2.2, "%s: %.1f dBi fits its length" % [a["name"], a["gain_dbi"]])
	var s := StationConfig.new()
	s.use_band(Regulations.Band.BAND_2M)
	s.antenna = 6
	s.use_band(Regulations.Band.BAND_70CM)
	_check(s.antenna == 6, "a J-pole stays a J-pole on 70 cm")
	s.use_band(Regulations.Band.BAND_GMRS)
	_check(s.antenna == 2, "and becomes a 1/2 wave on GMRS")
	# Times Microwave lists LMR-400 at 1.5 dB per 100 ft at 150 MHz.
	_near(Cable.get_db_per_100ft(6, Regulations.Band.BAND_2M), 1.5, 0.05, "100 ft of LMR-400 on 2 meters (dB)")
	Cable.set_db_per_100ft(6, 1.6, Regulations.Band.BAND_2M)
	_near(Cable.get_db_per_100ft(6, Regulations.Band.BAND_2M), 1.6, 0.000001, "an edited loss reads back on its own band (dB)")
	Cable.reset_table()
	_check(Regulations.max_watts(Regulations.Group.HAM_SIMPLEX, Regulations.Radio.REPEATER, 0.0) == 0.0 and Regulations.max_watts(Regulations.Group.HAM_REPEATER, Regulations.Radio.REPEATER, 0.0) == 100.0, "amateur repeaters need repeater use turned on")
	_check("97.205" in Regulations.frequency_note(Regulations.Band.BAND_2M, 145.6, true) and not "97.205" in Regulations.frequency_note(Regulations.Band.BAND_2M, 146.94, true), "warns where repeaters may not work")
	# The same woods at the two frequencies of P.833-10 Table 1, deep inside.
	var t := TerrainGenerator.flat(4000.0)
	var woods := Vegetation.procedural(t, 100.0)
	var h := PackedFloat32Array()
	h.resize(101)
	var deep := func(mhz: float) -> float: return woods.path_loss(Vector2(-1000, 0), Vector2(1000, 0), h, 20.0, 1.5, 1.5, mhz, -5.0, 2, 1.0)["loss"]
	print("    woods, 2 km at low height: %.2f dB at 105.9, %.2f at 146.5, %.2f at 466.5 MHz" % [deep.call(105.9), deep.call(146.52), deep.call(466.475)])
	_near(deep.call(105.9), 9.4, 0.01, "deep woods at 105.9 MHz, from Table 1 (dB)")
	_check(deep.call(105.9) < deep.call(146.52) and deep.call(146.52) < deep.call(466.475), "woods cost less on lower bands")
	# A whole link: same spot, same 5 W, quarter waves at both ends.
	var flat := TerrainGenerator.flat(40000.0)
	var got := {}
	for band: int in [Regulations.Band.BAND_2M, Regulations.Band.BAND_GMRS]:
		env.band = band
		env.ham_repeater = false
		var ends: Array[StationConfig] = []
		for x in 2:
			var e := StationConfig.new()
			e.use_band(band)
			e.antenna = 2
			e.antenna_height_m = 10.0
			e.position = Vector2(x * 500.0, 0)
			e.solve_pattern()
			ends.append(e)
		got[band] = LinkBudget.create(flat, Vegetation.procedural(flat, 0.0), env).link(ends[0], ends[1])
	_near(got[Regulations.Band.BAND_GMRS]["free_space"] - got[Regulations.Band.BAND_2M]["free_space"], 9.99, 0.01, "2 meters loses 10 dB less in free space (dB)")


func _test_clutter_and_noise() -> void:
	print("Surroundings and noise")
	_near(EnvSettings.street_loss_db(EnvSettings.Surroundings.URBAN, 1.5, 462.6, 0.0), 26.48, 0.02, "urban, street level (dB)")
	_near(EnvSettings.street_loss_db(EnvSettings.Surroundings.SUBURBAN, 1.5, 462.6, 0.0), 18.11, 0.03, "suburban, street level (dB)")
	_near(EnvSettings.street_loss_db(EnvSettings.Surroundings.URBAN, 20.0, 462.6, 0.0), 0.0, 0.0, "urban, above the roofs (dB)")
	_near(EnvSettings.new().enclosure_loss_db(EnvSettings.Surroundings.BUILDING), 11.5, 0.05, "inside a traditional building (dB)")
	var rise: Array[float] = []
	for kind in 4:
		rise.append(EnvSettings.noise_rise_db(kind, 462.6))
	_check(rise[0] == 0.0 and rise[1] < rise[2] and rise[2] < rise[3] and rise[3] < 12.0, "noise rises from rural to urban %s dB" % str(rise.map(func(r: float) -> String: return "%.1f" % r)))


func _test_links() -> void:
	print("Whole links")
	var flat := TerrainGenerator.flat(40000.0)
	var env := EnvSettings.new()
	env.percent = Vector3(50, 50, 50)
	var budget := LinkBudget.create(flat, Vegetation.procedural(flat, 0.0), env)
	var worst := 0.0
	var last := budget.path(Vector2.ZERO, Vector2(700, 0), 1.5, 1.5, 500)["basic_loss"] as float
	for d in range(710, 2600, 10):
		var loss: float = budget.path(Vector2.ZERO, Vector2(d, 0), 1.5, 1.5, 500)["basic_loss"]
		worst = maxf(worst, absf(loss - last))
		last = loss
	_check(worst < 0.5, "no jump where the short model hands over to ITM (largest 10 m step %.2f dB)" % worst)

	var a := StationConfig.new()
	a.apply_defaults(Regulations.Radio.BASE)
	a.watts = 50.0
	var b := StationConfig.new()
	b.position = Vector2(6000, 0)
	a.solve_pattern()
	b.solve_pattern()
	var r := budget.link(a, b)
	# Add the budget up by hand from its published parts.
	var by_hand: float = 46.99 + 6.0 - 1.75 - r["basic_loss"] - 2.0 - 3.0
	_near(r["dbm_at_b"], by_hand, 0.05, "base to handheld, 6 km, adds up (dBm)")
	_near(r["dbm_at_b"] - r["dbm_at_a"], 10.0, 0.01, "50 W out beats 5 W back by 10 dB")
	env.percent = Vector3(90, 90, 90)
	var careful := LinkBudget.create(flat, Vegetation.procedural(flat, 0.0), env).link(a, b)
	_check(careful["dbm_at_b"] < r["dbm_at_b"] - 3.0, "the conservative setting predicts less (%.1f vs %.1f dBm)" % [careful["dbm_at_b"], r["dbm_at_b"]])
	b.position = Vector2(600, 0)
	var near_typical := budget.link(a, b)
	var near_careful := LinkBudget.create(flat, Vegetation.procedural(flat, 0.0), env).link(a, b)
	_check(near_careful["dbm_at_b"] < near_typical["dbm_at_b"] - 3.0, "also on paths under 1 km")


## If B is inside A's bubble, B hears A, and the other way round.
func _test_reach() -> void:
	print("Reach bubbles")
	var receiver := StationConfig.new()
	receiver.solve_pattern()
	var flat := TerrainGenerator.flat(40000.0)
	var budget := LinkBudget.create(flat, Vegetation.procedural(flat, 0.0), EnvSettings.new())
	var one: Array[StationConfig] = [receiver.copy()]
	var reach := Reach.new()
	reach.start(budget, one, receiver)
	reach.finish()
	var r := reach.rays[0][0]
	var there := receiver.copy()
	there.position = Vector2(r * 0.95, 0)
	var inside := budget.link(one[0], there)
	there.position = Vector2(r * 1.08, 0)
	var outside := budget.link(one[0], there)
	_check(inside["margin_ab"] > 0.0 and outside["margin_ab"] < 0.0, "on flat ground the edge (%.0f m) is where the margin runs out" % r)

	var hills := TerrainGenerator.mountainous(20000.0, 7, 400.0)
	budget = LinkBudget.create(hills, Vegetation.procedural(hills, 40.0), EnvSettings.new())
	var heard := 0
	var pairs := 0
	var wrong := 0
	for round_number in 6:
		var group: Array[StationConfig] = []
		for k in 5:
			var s := StationConfig.new()
			s.apply_defaults((k % 3) as Regulations.Radio)
			s.watts = [5.0, 50.0, 50.0][k % 3]
			s.label = String.chr(65 + k)
			s.position = Vector2(randf_range(-6000, 6000), randf_range(-6000, 6000))
			s.solve_pattern()
			group.append(s)
		var links: Array[Dictionary] = []
		for i in 5:
			for j in range(i + 1, 5):
				links.append(budget.link(group[i], group[j]))
		reach = Reach.new()
		reach.start(budget, group, receiver)
		reach.finish()
		for i in 5:
			var loop := PackedVector2Array()
			for p in reach.edge(i, links):
				loop.append(group[i].position + Vector2.from_angle(p.x) * p.y)
			for link in links:
				if not group[i].label in [link["a"], link["b"]]:
					continue
				var sending: bool = link["a"] == group[i].label
				var hears: bool = (link["margin_ab"] if sending else link["margin_ba"]) >= 0.0
				pairs += 1
				heard += int(hears)
				if Geometry2D.is_point_in_polygon(link["pos_b"] if sending else link["pos_a"], loop) != hears:
					wrong += 1
	_check(wrong == 0 and heard > 0 and heard < pairs, "inside the bubble = can hear, for %d pairs (%d hear, %d wrong)" % [pairs, heard, wrong])
	_check(Units.distance(16093.44, 2) == "10.00 mi" and Units.distance(30.48) == "100 ft", "distances read in miles, short ones in feet")
	_check(Units.feet_inches(1.397) == "4 ft 7 in" and Units.feet_inches(0.0762) == "3 in" and Units.feet_inches(1.8288) == "6 ft" and Units.feet_inches(1.8287) == "6 ft", "heights read in feet and inches")
	var row := UiKit.feet_slider("%s", 1.5, 50, 1.8288, func(_m: float) -> void: pass)
	_check(row.caption.text == "6 ft", "sliders in feet take meters")
	row.free()
	# The formulas quoted on the Methods page, rewritten for miles and feet.
	_near(1.41 * (sqrt(33.0) + sqrt(5.0)), Units.to_miles(Propagation.radio_horizon(33.0 * 0.3048, 5.0 * 0.3048)), 0.05, "horizon formula in miles and feet")
	_near(72.0 * sqrt(3.0 * 2.0 / (0.4626 * 5.0)), Units.to_feet(Propagation.fresnel_radius(3.0 * 1609.344, 2.0 * 1609.344, 462.6)), 0.5, "Fresnel formula in miles, feet and GHz")


## Two handhelds behind a ridge, with a repeater on top of it.
func _test_repeater() -> void:
	print("Repeaters")
	var h := PackedFloat32Array()
	for z in 401:
		for x in 401:
			h.append(100.0 + 200.0 * exp(-pow((x - 200) / 20.0, 2.0)))
	var t := TerrainData.create(h, 401, 401, 50.0)
	var env := EnvSettings.new()
	env.channel = 24
	var budget := LinkBudget.create(t, Vegetation.procedural(t, 0.0), env)
	var stations: Array[StationConfig] = []
	for x: float in [-5000.0, 5000.0, 0.0]:
		var s := StationConfig.new()
		s.apply_defaults(Regulations.Radio.HANDHELD if x != 0.0 else Regulations.Radio.REPEATER)
		if s.is_repeater():
			s.watts = 50.0
		s.label = {-5000.0: "A", 5000.0: "B", 0.0: "R1"}[x]
		s.position = Vector2(x, 0)
		s.solve_pattern()
		stations.append(s)
	var net := budget.network(stations)
	_check(net.size() == 3, "one pair and two hops")
	var pair := net[0]
	_check(pair["via"] == "R1" and pair["margin"] > 0.0 and pair["direct"]["margin"] < 0.0, "the repeater connects a pair that cannot talk directly (%.0f dB against %.0f dB)" % [pair["margin"], pair["direct"]["margin"]])
	_near(pair["margin_ab"], minf(net[1]["margin_ab"], net[2]["margin_ba"]), 0.0001, "A to B is as good as its weaker hop (dB)")
	_near(net[1]["margin_ba"] - net[1]["margin_ab"], 10.0, 0.01, "50 W repeater against 5 W handheld (dB)")
	var sources: Array[StationConfig] = [stations[2]]
	var map := Heatmap.new()
	map.start(budget, sources, stations[0].copy(), Rect2(-8000, -8000, 16000, 16000), 16)
	map.finish()
	map.add_people(stations, net)
	_check(map.dbm.size() == 4 and map.dbm[0] == map.dbm[2], "A is heard wherever the repeater is")
	_near(map.dbm[2][5] - map.dbm[3][5], 10.0, 0.01, "reaching the repeater is 10 dB harder than hearing it")
	var top: Array[StationConfig] = [stations[2], stations[0], stations[1]]
	var seen := budget.network(top, 1500, true)
	_check(seen.size() == 2 and seen[0]["a"] == "R1", "looking out from the repeater lists both people")
	_near(seen[0]["margin_ba"], net[1]["margin_ab"], 0.2, "and hears A as well as A's own hop says (dB)")
	stations[0].clutter_override = true
	stations[0].clutter_db = 60.0
	_check(budget.network(stations)[0]["verdict"] == "No contact", "no contact when one person cannot reach the repeater")
	stations.resize(2)
	_check(budget.network(stations)[0]["via"] == "", "no repeater, no link")


## Drops rays on random spots and compares physics with get_height().
func _test_collision(t: TerrainData) -> void:
	print("Collision, %d x %d grid" % [t.nx, t.nz])
	var terrain := Terrain.new()
	root.add_child(terrain)
	terrain.show_terrain(t)
	var half := t.size_m() * 0.499
	var spots := PackedVector2Array()
	for k in 3000:
		spots.append(Vector2(randf_range(-half.x, half.x), randf_range(-half.y, half.y)))
		terrain.ensure_ground(spots[k].x, spots[k].y)
	await physics_frame
	await physics_frame
	var space := root.world_3d.direct_space_state
	var worst := 0.0
	var misses := 0
	var worst_ray := 0.0
	for p in spots:
		var hit := space.intersect_ray(PhysicsRayQueryParameters3D.create(Vector3(p.x, 5000, p.y), Vector3(p.x, -100, p.y)))
		if hit:
			worst = maxf(worst, absf(hit["position"].y - t.get_height(p.x, p.y)))
		else:
			misses += 1
		# A slanted ray, as from the camera.
		var from := Vector3(p.x - 3000.0, t.max_m + 2000.0, p.y + 1500.0)
		var mine := t.ray_hit(from, Vector3(p.x, t.get_height(p.x, p.y), p.y) - from, 1e6)
		worst_ray = maxf(worst_ray, absf(mine.y - t.get_height(mine.x, mine.z)) if mine.is_finite() else INF)
	_check(misses == 0, "3000 rays all hit the ground patches")
	_check(worst < 0.02, "physics and height sampler agree (worst %.1f mm)" % (worst * 1000.0))
	_check(worst_ray < 0.02, "ray_hit lands on the ground (worst %.1f mm)" % (worst_ray * 1000.0))
	_check(not t.ray_hit(Vector3(0, t.max_m + 100.0, 0), Vector3.UP, 1e6).is_finite(), "a ray pointing up misses")
	terrain.free()


## A grid too big to draw whole: the overview thins it out, and the patch where
## the camera looks gets sharper the closer it is.
func _test_detail_levels() -> void:
	print("Drawing a big map")
	var t := _bumpy(4097, 3001, 10.0)
	var g := t.grid(4, 6, 3, 2, 5, 0.5)
	_check(g.size() == 6 and g[0] == t.heights[6 * 4097 + 4] * 0.5 and g[5] == t.heights[11 * 4097 + 14] * 0.5, "grid() takes every stride-th sample, scaled")
	_check(t.grid(4090, 0, 3, 1, 5, 1.0)[2] == t.heights[4096], "and repeats the edge past it")
	var terrain := Terrain.new()
	root.add_child(terrain)
	terrain.show_terrain(t)
	_check(terrain.overview_stride == 3, "the overview takes every 3rd sample (%d)" % terrain.overview_stride)
	terrain.update_detail(Vector2(1000, 2000), 500.0)
	_check(terrain.detail_stride == 1, "close in, the patch has every sample (%d)" % terrain.detail_stride)
	terrain.update_detail(Vector2(1000, 2000), 6000.0)
	_check(terrain.detail_stride == 2, "farther out, every 2nd (%d)" % terrain.detail_stride)
	terrain.update_detail(Vector2(1000, 2000), 20000.0)
	_check(terrain.detail_stride == 0, "from far away the overview is enough")
	terrain.update_detail(Vector2(-19000, 14000), 300.0)
	_check(terrain.detail_stride == 1 and terrain.drawn_spacing_m() == 10.0, "a patch at the map corner works")
	terrain.free()


## A person-sized body dropped 20 m must land on the ground, not go through.
func _test_falling_body() -> void:
	print("Falling bodies")
	var terrain := Terrain.new()
	root.add_child(terrain)
	terrain.show_terrain(TerrainGenerator.mountainous(20000.0, 7, 400.0))
	var bodies: Array[CharacterBody3D] = []
	for k in 25:
		var body := CharacterBody3D.new()
		var shape := CollisionShape3D.new()
		shape.shape = CapsuleShape3D.new()
		(shape.shape as CapsuleShape3D).radius = 0.3
		(shape.shape as CapsuleShape3D).height = 1.8
		shape.position.y = 0.9
		body.add_child(shape)
		root.add_child(body)
		var x := randf_range(-9000, 9000)
		var z := randf_range(-9000, 9000)
		terrain.ensure_ground(x, z)
		body.position = Vector3(x, terrain.data.get_height(x, z) + 20.0, z)
		bodies.append(body)
	for step in 240:
		await physics_frame
		for body in bodies:
			body.velocity.y -= 9.8 / 60.0
			body.move_and_slide()
	var worst := 0.0
	for body in bodies:
		worst = maxf(worst, absf(body.position.y - terrain.data.get_height(body.position.x, body.position.z)))
	_check(worst < 0.25, "25 bodies dropped 20 m rest on the surface (worst gap %.2f m)" % worst)
	for body in bodies:
		body.free()
	terrain.free()


## A Mac trackpad zooms with gestures, not wheel clicks.
func _test_trackpad() -> void:
	print("Trackpad zoom")
	var terrain := Terrain.new()
	root.add_child(terrain)
	terrain.show_terrain(TerrainGenerator.mountainous(20000.0, 7, 400.0))
	var camera := OrbitCamera.new()
	camera.terrain = terrain
	root.add_child(camera)
	camera.make_current()
	camera.frame_map()
	await process_frame
	var middle := Vector2(root.size) * 0.5
	var gesture := func(e: InputEvent) -> float:
		var before := camera.distance
		e.position = middle
		camera._unhandled_input(e)
		return camera.distance / before
	var pinch := InputEventMagnifyGesture.new()
	pinch.factor = 1.25
	_check(gesture.call(pinch) < 0.85, "pinching out moves in")
	pinch.factor = 0.8
	_check(gesture.call(pinch) > 1.15, "pinching in moves out")
	var scroll := InputEventPanGesture.new()
	scroll.delta = Vector2(0.0, -1.0)
	_near(gesture.call(scroll), OrbitCamera.ZOOM_STEP, 0.001, "two fingers up moves in like one wheel click")
	scroll.delta = Vector2(0.0, 1.0)
	_near(gesture.call(scroll), 1.0 / OrbitCamera.ZOOM_STEP, 0.001, "two fingers down moves out")
	camera.free()
	terrain.free()
