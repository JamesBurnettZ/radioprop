// The radio and terrain model behind the coverage planner.
//
// Arithmetic is in double precision. Points on the map (Vector2, Vector3) and
// stored grids are 32-bit floats. Meters, MHz, dBm and dB throughout.
//
// The classes are what the Godot scripts see. Only what they need is bound;
// everything else is plain C++ and leaves no names in the finished DLL.
// Defining RADIOPROP_TEST_API also binds the inner functions, for tests/run_tests.gd.
// Never ship a build made with it.
#pragma once

#include <godot_cpp/classes/array_mesh.hpp>
#include <godot_cpp/classes/object.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/typed_array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <atomic>
#include <cmath>
#include <cstdint>
#include <limits>
#include <vector>

using namespace godot;

// --- Numbers ---------------------------------------------------------------

constexpr double kPi = 3.1415926535897932384626433833;
constexpr double kTau = 2.0 * kPi;
constexpr double kInf = std::numeric_limits<double>::infinity();
constexpr double kNan = std::numeric_limits<double>::quiet_NaN();
constexpr double kMetersPerMile = 1609.344;
constexpr double kMetersPerFoot = 0.3048;

inline double maxf(double a, double b) { return a > b ? a : b; }
inline double minf(double a, double b) { return a < b ? a : b; }
inline double clampd(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }
inline int64_t maxi(int64_t a, int64_t b) { return a > b ? a : b; }
inline int64_t mini(int64_t a, int64_t b) { return a < b ? a : b; }
inline int64_t clampl(int64_t v, int64_t lo, int64_t hi) { return v < lo ? lo : (v > hi ? hi : v); }
inline double mix(double a, double b, double t) { return a + (b - a) * t; }
inline double radians(double degrees) { return degrees * (kPi / 180.0); }
inline Vector2 toward(double angle) { return Vector2(::cosf((float)angle), ::sinf((float)angle)); }

// --- Radio math (propagation) ----------------------------------------------

namespace prop {
// Effective earth radius. Air bends radio waves slightly downward, so they
// travel as if the earth were 4/3 of its true size (ITU-R P.834 / P.530).
constexpr double kEffectiveRadius = 6371000.0 * 4.0 / 3.0;

double log10(double x);
double watts_to_dbm(double watts);
double free_space_loss(double d_m, double f_mhz);
double two_ray_crossover(double h1, double h2, double f_mhz);
double two_ray_loss(double d_m, double h1, double h2, double f_mhz);
double knife_edge_loss(double v);
double fresnel_radius(double d1_m, double d2_m, double f_mhz);
double radio_horizon(double h1, double h2);
double earth_bulge(double d1_m, double d2_m);
double itm_weight(double d_m);
double eirp(double tx_dbm, double gain_dbi, double feed_loss_db, double body_loss_db);
double received(double eirp_dbm, double path_loss_db, double extra_loss_db, double rx_gain_dbi, double rx_feed_db, double rx_body_db);
} // namespace prop

class Propagation : public RefCounted {
	GDCLASS(Propagation, RefCounted)
protected:
	static void _bind_methods();
};

// --- Line of sight -----------------------------------------------------------

struct Sight {
	int status = 0;
	int worst_index = 1;      // tightest profile point
	double worst_ratio = 0;   // clearance there in Fresnel radii, negative = blocked
	double above_line_m = 0;  // how far the ground there sticks up past the line
	double v = 0;             // knife-edge parameter
	double angle_a = 0;       // radians above horizontal at which the signal leaves
	double angle_b = 0;
	Dictionary to_dictionary() const;
};

class LineOfSight : public RefCounted {
	GDCLASS(LineOfSight, RefCounted)
protected:
	static void _bind_methods();

public:
	enum Status { CLEAR, PARTIAL, BLOCKED };
	static Sight look(const float *heights, int count, double step_m, double h_a, double h_b, double f_mhz);
	static Dictionary analyse(const PackedFloat32Array &heights, double step_m, double h_a, double h_b, double f_mhz);
	static TypedArray<String> status_names();
};
VARIANT_ENUM_CAST(LineOfSight::Status);

// --- Antennas, cable and rules ------------------------------------------------

// The radio service in use. GMRS is the default.
enum BandIndex { kBand2m, kBand70cm, kBandGmrs, kBands };
double band_mhz(int64_t band); // a typical frequency in it

class AntennaPattern : public RefCounted {
	GDCLASS(AntennaPattern, RefCounted)
protected:
	static void _bind_methods();

public:
	enum GroundPlane { PRESENT, ABSENT, VEHICLE_ROOF };
	struct Type {
		const char *name;
		double length_m, gain_dbi;
		bool needs_plane;
	};
	// GMRS has the first six. The same number means the same design in every band.
	static constexpr int kTypes = 8, kGmrsTypes = 6;
	static int count(int64_t band) { return band == kBandGmrs ? kGmrsTypes : kTypes; }
	static const Type &type(int64_t band, int64_t index);

	static double directivity(double n);
	static double solve_n(double gain_dbi);
	static double relative_power(double theta, double n, double uptilt);
	static double pattern_db(const Vector3 &axis, const Vector3 &direction, double n, double uptilt);

	static TypedArray<Dictionary> types(int64_t band);
	static TypedArray<String> ground_plane_names();
	static double dbd_to_dbi(double dbd) { return dbd + 2.15; }
	static double dbi_to_dbd(double dbi) { return dbi - 2.15; }
	static Ref<ArrayMesh> build_mesh(double n, double uptilt, bool lines_only);
};
VARIANT_ENUM_CAST(AntennaPattern::GroundPlane);

class Cable : public RefCounted {
	GDCLASS(Cable, RefCounted)
protected:
	static void _bind_methods();

public:
	static constexpr int kTypes = 8;
	static double loss_db(int64_t type, double length_ft, int64_t connectors, int64_t band);
	static double percent_delivered(double loss_db);
	static TypedArray<String> names();
	static TypedArray<double> table();
	static double get_db_per_100ft(int64_t type, int64_t band);
	static void set_db_per_100ft(int64_t type, double db, int64_t band);
	static void reset_table();
};

class Regulations : public RefCounted {
	GDCLASS(Regulations, RefCounted)
protected:
	static void _bind_methods();

public:
	enum Band { BAND_2M, BAND_70CM, BAND_GMRS };
	// HAM_REPEATER: everyone talks through a repeater on an amateur band.
	enum Group { MAIN_462, INTERSTITIAL_462, INTERSTITIAL_467, MAIN_467, HAM_SIMPLEX, HAM_REPEATER };
	enum Radio { HANDHELD, MOBILE, BASE, FIXED, REPEATER };
	static constexpr int kChannels = 30;
	static int channel_group(int64_t index);
	static double channel_mhz(int64_t index); // where everyone listens
	static const char *radio_name(int64_t radio);

	static TypedArray<Dictionary> channels();
	static TypedArray<String> radio_names();
	static TypedArray<String> band_names();
	static Vector2 band_edges(int64_t band);
	static String note(int64_t band);
	static String frequency_note(int64_t band, double mhz, bool through_repeater);
	static int64_t partner(int64_t index, bool want_repeater);
	static bool may_transmit(int64_t group, int64_t radio);
	static double max_watts(int64_t group, int64_t radio, double net_gain_dbd);
	static String describe(int64_t group, int64_t radio);
};
VARIANT_ENUM_CAST(Regulations::Band);
VARIANT_ENUM_CAST(Regulations::Group);
VARIANT_ENUM_CAST(Regulations::Radio);

// --- Settings ----------------------------------------------------------------

#define FIELD(type, name, initial)                        \
public:                                                   \
	type name = initial;                                  \
	void set_##name(type p_value) { name = p_value; }     \
	type get_##name() const { return name; }

// Settings that apply to the whole map, plus the clutter and noise tables.
class EnvSettings : public RefCounted {
	GDCLASS(EnvSettings, RefCounted)
protected:
	static void _bind_methods();

public:
	enum Surroundings { AREA, OPEN, SUBURBAN, URBAN, VEHICLE, BUILDING };
	enum NoiseLevel { NOISE_NONE, NOISE_RURAL, NOISE_SUBURBAN, NOISE_URBAN };
	// Link margin (dB) at which each color tier starts.
	static constexpr double kStrong = 20.0, kUsable = 6.0, kMarginal = 0.0;

	FIELD(int64_t, band, kBandGmrs)
	FIELD(int64_t, channel, 16) // GMRS only. Ch 17, 462.6 MHz
	FIELD(double, mhz_2m, 146.52)  // the national calling frequencies
	FIELD(double, mhz_70cm, 446.0)
	FIELD(bool, ham_repeater, false) // talk through a repeater on an amateur band
	FIELD(double, foliage_pct, 40.0)
	FIELD(int64_t, tree_count, 1000)
	FIELD(int64_t, vegetation, 2) // index into Vegetation's presets
	FIELD(int64_t, area, OPEN)
	FIELD(int64_t, noise, NOISE_RURAL)
	FIELD(Vector3, percent, Vector3(50, 50, 90))
	FIELD(double, sensitivity_dbm, -115.0)
	FIELD(double, permittivity, 15.0)
	FIELD(double, conductivity, 0.005)
	FIELD(double, refractivity, 301.0)
	FIELD(int64_t, climate, 5)
	FIELD(double, vehicle_loss_db, 8.0) // typical assumption; not from a standard

	Ref<EnvSettings> copy() const;
	double f_mhz() const; // where everyone listens
	int64_t group() const;
	bool through_repeater() const { return group() == Regulations::MAIN_467 || group() == Regulations::HAM_REPEATER; }
	double stand() const;
	double effective_sensitivity() const;
	double enclosure_loss_db(int64_t kind) const;
	static double noise_rise_db(int64_t kind, double f);
	static double street_loss_db(int64_t kind, double h_agl, double f, double d_km);

	static Dictionary limits();
	static TypedArray<String> surroundings_names();
	static TypedArray<String> noise_names();
	static TypedArray<Dictionary> confidence_presets();
	static double strong_db() { return kStrong; }
	static double usable_db() { return kUsable; }
	static double marginal_db() { return kMarginal; }
};
VARIANT_ENUM_CAST(EnvSettings::Surroundings);
VARIANT_ENUM_CAST(EnvSettings::NoiseLevel);

// One person's radio, antenna, cable and surroundings.
class StationConfig : public RefCounted {
	GDCLASS(StationConfig, RefCounted)
protected:
	static void _bind_methods();

public:
	// Filters that let a repeater send and receive at once cost some signal each
	// way. Typical assumption.
	static constexpr double kDuplexer = 1.5;

	FIELD(String, label, "A")
	FIELD(Color, color, Color(1, 1, 1))
	FIELD(int64_t, radio, Regulations::HANDHELD)
	FIELD(double, watts, 5.0)
	FIELD(int64_t, antenna, 0)
	FIELD(bool, gain_override, false)
	FIELD(double, gain_dbi, -2.0) // used only when gain_override is on
	FIELD(int64_t, ground_plane, AntennaPattern::ABSENT)
	FIELD(double, antenna_height_m, 1.4) // above the person's feet
	FIELD(double, tilt_deg, 0.0)         // leans toward the way the person faces
	FIELD(double, heading_deg, 0.0)      // 0 = north, 90 = east
	FIELD(int64_t, cable, 0)
	FIELD(double, cable_ft, 0.0)
	FIELD(int64_t, connectors, 0)
	FIELD(int64_t, surroundings, EnvSettings::AREA)
	FIELD(bool, clutter_override, false)
	FIELD(double, clutter_db, 0.0)   // used only when clutter_override is on
	FIELD(double, body_loss_db, 3.0) // handhelds only
	FIELD(double, eye_height_m, 1.6)
	FIELD(bool, show_bubble, true)  // for looks only
	FIELD(double, platform_m, 0.0)  // height of a tower or rooftop underfoot
	// Filled in when a snapshot is taken for a calculation. Not saved.
	FIELD(Vector2, position, Vector2()) // world x, z
	FIELD(double, lift_m, 0.0)          // feet above ground (platform or a jump)
	FIELD(double, pattern_n, 0.0)
	FIELD(int64_t, band, kBandGmrs) // follows EnvSettings; change it with use_band()

	Ref<StationConfig> copy() const;
	void apply_defaults(int64_t kind);
	void use_band(int64_t to);
	bool lacks_plane() const;
	double peak_gain_dbi() const;
	double uptilt() const;
	double feed_loss_db() const;
	bool is_repeater() const { return radio == Regulations::REPEATER; }
	double body_loss() const;
	bool has_outside_antenna() const;
	double antenna_agl() const { return lift_m + antenna_height_m; }
	Vector3 facing() const;
	Vector3 axis() const;
	double gain_toward(const Vector2 &flat_direction, double elevation) const;
	void solve_pattern() { pattern_n = AntennaPattern::solve_n(peak_gain_dbi()); }
	double max_watts(int64_t group) const;
	double tx_dbm(int64_t group) const;

	static Dictionary limits();
	static double duplexer_db() { return kDuplexer; }
};

// --- Land --------------------------------------------------------------------

// The elevation grid, held in memory, plus fast ways to sample it. This is the
// single source of truth for "how high is the ground here?": the mesh, the
// physics collision and the radio path profiles all use it.
//
// World axes: 1 Godot unit = 1 meter, +X = east, -Z = north, +Y = up. The middle
// of the map is x = 0, z = 0. Row 0 of the grid is the NORTH edge, column 0 the
// WEST edge.
class TerrainData : public RefCounted {
	GDCLASS(TerrainData, RefCounted)
protected:
	static void _bind_methods();

	FIELD(PackedFloat32Array, heights, PackedFloat32Array())
	FIELD(int64_t, nx, 0) // samples west to east
	FIELD(int64_t, nz, 0) // samples north to south
	FIELD(double, cell_m, 1.0)
	FIELD(double, min_m, 0.0)
	FIELD(double, max_m, 0.0)
	FIELD(String, title, "Terrain")
	FIELD(Dictionary, geo, Dictionary())                   // {"lat", "lon"} of the center, or empty
	FIELD(PackedByteArray, landcover, PackedByteArray())   // NLCD class per sample, or empty
	FIELD(TypedArray<PackedVector2Array>, outlines, TypedArray<PackedVector2Array>()) // border lines, world x, z

	static Ref<TerrainData> create(const PackedFloat32Array &p_heights, int64_t p_nx, int64_t p_nz, double p_cell_m);
	Vector2 size_m() const { return Vector2(nx - 1, nz - 1) * (real_t)cell_m; }
	PackedFloat32Array grid(int64_t i0, int64_t j0, int64_t w, int64_t h, int64_t stride, double scale) const;
	Vector3 ray_hit(const Vector3 &from, const Vector3 &direction, double length) const;
	bool contains(double x, double z) const;
	double get_height(double x, double z) const;
	double profile(const Vector2 &a, const Vector2 &b, double max_step_m, std::vector<float> &out) const;
	Dictionary sample_profile(const Vector2 &a, const Vector2 &b, double max_step_m) const;
	Vector2 to_lat_lon(double x, double z) const;
	Vector2 from_lat_lon(double lat, double lon) const;
	static void locate(double lat_deg, double lon_deg, double x, double z, double &out_lat, double &out_lon);
	static PackedFloat64Array offset_to_lat_lon(double lat_deg, double lon_deg, double x, double z);
};

// Where the woods are, and how much signal they cost.
class Vegetation : public RefCounted {
	GDCLASS(Vegetation, RefCounted)
protected:
	static void _bind_methods();

public:
	enum Cover { OPEN, WOODS, SUBURBAN, URBAN, WATER };
	static constexpr double kCanopy = 15.0; // mean tree height quoted with the P.833 data
	static constexpr int kPresets = 4;

	FIELD(PackedByteArray, cover, PackedByteArray()) // one Cover per grid square, row by row
	FIELD(int64_t, nx, 0)
	FIELD(int64_t, nz, 0)
	FIELD(double, cell_m, 1.0)
	FIELD(bool, from_survey, false) // true when it came from real land cover data

	static Ref<Vegetation> procedural(const Ref<TerrainData> &terrain, double foliage_pct);
	static Ref<Vegetation> surveyed(const Ref<TerrainData> &terrain);
	int64_t cover_at(double x, double z) const;
	double built_up_share(double x, double z, double radius_m) const;
	double percent_woods() const;
	static double p833_loss(double d_m, double gamma, double am);
	double path_loss(const Vector2 &a, const Vector2 &b, const float *heights, int count, double step_m, double h_a, double h_b,
			double f_mhz, double terrain_v, int64_t preset, double stand, double &out_length) const;
	Dictionary path_loss_bind(const Vector2 &a, const Vector2 &b, const PackedFloat32Array &heights, double step_m, double h_a,
			double h_b, double f_mhz, double terrain_v, int64_t preset, double stand) const;

	static TypedArray<Dictionary> presets();
	static double canopy_height_m() { return kCanopy; }
};
VARIANT_ENUM_CAST(Vegetation::Cover);

class TerrainGenerator : public RefCounted {
	GDCLASS(TerrainGenerator, RefCounted)
protected:
	static void _bind_methods();

public:
	static constexpr double kMaxRelief = 400.0;
	static Ref<TerrainData> flat(double size_m);
	static Ref<TerrainData> mountainous(double size_m, int64_t terrain_seed, double relief_m);
	static double max_relief_m() { return kMaxRelief; }
};

// --- Files and text ----------------------------------------------------------

class TerrainLoader : public RefCounted {
	GDCLASS(TerrainLoader, RefCounted)
protected:
	static void _bind_methods();

public:
	static Dictionary load_json(const String &json_path);
	static String decode(const PackedByteArray &bytes, int64_t &width, int64_t &height, std::vector<uint16_t> &values);
	static Dictionary decode_png16(const PackedByteArray &bytes);
};

class DemImport : public RefCounted {
	GDCLASS(DemImport, RefCounted)
protected:
	static void _bind_methods();

public:
	static Dictionary inspect(const PackedStringArray &paths);
	// About 480 MB of heights: one 1/3 arc-second USGS tile fits whole.
	static constexpr int64_t kMaxSamples = 120000000;
	static Dictionary build(const PackedStringArray &paths, int64_t max_samples = kMaxSamples);
	static double progress();
	static double height_at(const String &path, double lat, double lon);
};

class Gps : public RefCounted {
	GDCLASS(Gps, RefCounted)
protected:
	static void _bind_methods();

public:
	static Dictionary parse(const String &text);
	static String describe(double lat, double lon);
};

class AppMemory : public RefCounted {
	GDCLASS(AppMemory, RefCounted)
protected:
	static void _bind_methods();

public:
	static Dictionary recall();
	static bool remember(const Dictionary &data);
	static void forget();
	static void set_path(const String &path);
	static Dictionary to_data(Object *from);
	static void apply_data(Object *to, const Dictionary &data, const Dictionary &limits);
	static TypedArray<Dictionary> usable_pins(const Variant &saved);
};

// Door to the official NTIA/ITS Irregular Terrain Model (Longley-Rice) v1.4,
// https://github.com/NTIA/itm, compiled unmodified from native/itm.
class ItmBridge : public RefCounted {
	GDCLASS(ItmBridge, RefCounted)
protected:
	static void _bind_methods();

public:
	static constexpr int kClimates = 7;
	static double loss(const float *heights, int count, double step_m, double h_a, double h_b, double f_mhz,
			const EnvSettings &env, const Vector3 &percent);
	static TypedArray<String> climates();
	static TypedArray<Dictionary> run_validation();
};

// --- Links and coverage ------------------------------------------------------

struct PathResult {
	double distance_m = 0, step_m = 0, free_space = 0, basic_loss = 0, vegetation = 0, vegetation_m = 0;
	std::vector<float> heights;
	Sight los;
};

// Combines every model into "how strong is A's signal at B?". Create one on the
// main thread, then call its functions from any thread. It holds its own copy of
// the settings, and treats the terrain as read-only.
class LinkBudget : public RefCounted {
	GDCLASS(LinkBudget, RefCounted)
protected:
	static void _bind_methods();

public:
	Ref<TerrainData> terrain;
	Ref<Vegetation> veg;
	Ref<EnvSettings> env;
	double f_mhz = 462.6;
	int64_t group = 0;
	double sensitivity = -115.0; // including the effect of local noise, dBm
	bool duplex = false;         // true on a repeater channel

	static Ref<LinkBudget> create(const Ref<TerrainData> &terrain, const Ref<Vegetation> &veg, const Ref<EnvSettings> &env);
	Ref<Vegetation> get_veg() const { return veg; }
	Ref<EnvSettings> get_env() const { return env; }
	double get_f_mhz() const { return f_mhz; }
	int64_t get_group() const { return group; }
	double get_sensitivity() const { return sensitivity; }
	bool get_duplex() const { return duplex; }

	void path(const Vector2 &a, Vector2 b, double h_a, double h_b, int64_t max_points, PathResult &r) const;
	Dictionary path_bind(const Vector2 &a, const Vector2 &b, double h_a, double h_b, int64_t max_points) const;
	double clutter(const StationConfig &a, const StationConfig &b, double d_m) const;
	double clutter_bind(const Ref<StationConfig> &a, const Ref<StationConfig> &b, double d_m) const { return clutter(**a, **b, d_m); }
	int64_t surroundings_of(const StationConfig &s) const;
	int64_t surroundings_of_bind(const Ref<StationConfig> &s) const { return surroundings_of(**s); }
	Dictionary link(const Ref<StationConfig> &a, const Ref<StationConfig> &b, int64_t max_points) const;
	TypedArray<Dictionary> network(const TypedArray<StationConfig> &stations, int64_t max_points, bool first_only) const;
	float coverage_point(const StationConfig &tx, const StationConfig &here, int64_t max_points, PathResult &scratch, int &out_status) const;
	static Color tier_color(double margin);

private:
	double short_margin = 0.0;
	double confidence_margin() const;
	bool mapped_town(const StationConfig &s) const;
	static Dictionary through_repeater(const Dictionary &direct, const std::vector<Dictionary> &legs_a, const std::vector<Dictionary> &legs_b);
};

// Work shared out over all processor cores: begin(), poll done(), then finish().
class CoverageJob : public RefCounted {
	GDCLASS(CoverageJob, RefCounted)
protected:
	static void _bind_methods();
	virtual void work(uint32_t index) {}
	void begin(int64_t pieces, const char *what);
	void wait();

	int64_t task = -1;
	int64_t total = 0;
	std::atomic<bool> cancelled{ false };
	std::vector<Ref<StationConfig>> sources;

public:
	static constexpr int64_t kProfilePoints = 300; // terrain samples per path

	Ref<LinkBudget> budget;
	TypedArray<StationConfig> stations;
	Ref<StationConfig> receiver; // the typical radio assumed at each spot

	Ref<LinkBudget> get_budget() const { return budget; }
	TypedArray<StationConfig> get_stations() const { return stations; }
	Ref<StationConfig> get_receiver() const { return receiver; }
	double progress() const;
	bool done() const;
	void cancel();
	~CoverageJob();

private:
	static void run(void *self, uint32_t index);
};

class Heatmap : public CoverageJob {
	GDCLASS(Heatmap, CoverageJob)
protected:
	static void _bind_methods();
	void work(uint32_t index) override;

	FIELD(Rect2, area, Rect2()) // world x, z covered
	FIELD(int64_t, columns, 0)
	FIELD(int64_t, rows, 0)
	// Per transmitter, filled in by finish(): signal in dBm and LineOfSight::Status.
	FIELD(TypedArray<PackedFloat32Array>, dbm, TypedArray<PackedFloat32Array>())
	FIELD(TypedArray<PackedByteArray>, status, TypedArray<PackedByteArray>())
	FIELD(PackedStringArray, names, PackedStringArray()) // one per layer, for the picker

	~Heatmap() { cancel(); }
	void start(const Ref<LinkBudget> &p_budget, const TypedArray<StationConfig> &p_stations, const Ref<StationConfig> &p_receiver, const Rect2 &p_area, int64_t grid);
	void finish();
	void add_people(const TypedArray<StationConfig> &everyone, const TypedArray<Dictionary> &links);
	double percent_covered(int64_t station, double min_margin) const;
	Dictionary strongest() const;
	String to_csv(const Ref<TerrainData> &terrain) const;

private:
	Vector2 square_center(int64_t column, int64_t row) const;
	std::vector<float> raw_dbm;
	std::vector<uint8_t> raw_status;
};

class Reach : public CoverageJob {
	GDCLASS(Reach, CoverageJob)
protected:
	static void _bind_methods();
	void work(uint32_t index) override;

public:
	~Reach() { cancel(); }
	void start(const Ref<LinkBudget> &p_budget, const TypedArray<StationConfig> &p_stations, const Ref<StationConfig> &p_receiver);
	void finish();
	TypedArray<PackedFloat32Array> get_rays() const;
	PackedVector2Array edge(int64_t station, const TypedArray<Dictionary> &links) const;
	PackedVector3Array outline(int64_t station, const PackedVector2Array &points) const;
	Ref<ArrayMesh> build_mesh(int64_t station, const PackedVector2Array &points, bool lines_only) const;

private:
	std::vector<double> slots;
	std::vector<std::vector<float>> rays; // per station, reach in m per direction
};

Ref<ArrayMesh> make_mesh(const PackedVector3Array &verts, const PackedVector3Array *normals, const PackedInt32Array &indices, bool lines_only);
