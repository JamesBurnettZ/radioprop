// Radio math, antennas, cable, FCC rules and the settings that go with them.
#include "bind.hpp"

#include <godot_cpp/classes/file_access.hpp>

static TypedArray<String> strings(std::initializer_list<const char *> list) {
	TypedArray<String> out;
	for (const char *s : list) {
		out.push_back(String(s));
	}
	return out;
}

static Array range_of(double low, double high) {
	Array a;
	a.push_back(low);
	a.push_back(high);
	return a;
}

// --- Propagation -------------------------------------------------------------

namespace prop {

// ITM is specified for paths longer than 1 km. Below the start only the
// short-path model is used, above the end only ITM, with a smooth mix between,
// so ITM is never asked about a path it was not designed for.
constexpr double kBlendStart = 1000.0;
constexpr double kBlendEnd = 2000.0;

double log10(double x) { return std::log(x) / std::log(10.0); }

double watts_to_dbm(double watts) { return watts > 0.0 ? 10.0 * log10(watts * 1000.0) : -kInf; }

static double wavelength(double f_mhz) { return 299792458.0 / (f_mhz * 1e6); }

// Free-space basic transmission loss, ITU-R P.525: 20 log10(4 pi d / lambda).
double free_space_loss(double d_m, double f_mhz) {
	return 20.0 * log10(4.0 * kPi * maxf(d_m, 1.0) / wavelength(f_mhz));
}

// Beyond this distance the wave reflected off flat ground partly cancels the
// direct wave and signals fall twice as fast (T. Rappaport, "Wireless
// Communications", ch. 4; the formula is 4 pi h1 h2 / lambda).
double two_ray_crossover(double h1, double h2, double f_mhz) { return 4.0 * kPi * h1 * h2 / wavelength(f_mhz); }

// Free space before the crossover and 40 log10(d) - 20 log10(h1 h2) after it;
// the two meet exactly there. The rapid ripples of the exact solution are
// smoothed over on purpose.
double two_ray_loss(double d_m, double h1, double h2, double f_mhz) {
	const double plane_earth = 40.0 * log10(maxf(d_m, 1.0)) - 20.0 * log10(h1 * h2);
	return maxf(free_space_loss(d_m, f_mhz), plane_earth);
}

// Loss over a single sharp obstacle, ITU-R P.526 equation (31), as a function of
// the dimensionless v. v = 0 means the line just grazes the top (6 dB).
double knife_edge_loss(double v) {
	if (v <= -0.78) {
		return 0.0;
	}
	return 6.9 + 20.0 * log10(std::sqrt((v - 0.1) * (v - 0.1) + 1.0) + v - 0.1);
}

// First Fresnel zone radius at a point d1 from one end and d2 from the other:
// 17.3 * sqrt(d1 d2 / (f_GHz (d1 + d2))), with d1 and d2 in km.
double fresnel_radius(double d1_m, double d2_m, double f_mhz) {
	const double d1 = d1_m / 1000.0, d2 = d2_m / 1000.0;
	return 17.3 * std::sqrt(d1 * d2 / (f_mhz / 1000.0 * (d1 + d2)));
}

// How far apart two antennas can see each other over a smooth 4/3 earth (m).
double radio_horizon(double h1, double h2) { return 4120.0 * (std::sqrt(maxf(h1, 0.0)) + std::sqrt(maxf(h2, 0.0))); }

// How far the earth's surface rises above a straight chord between the ends.
double earth_bulge(double d1_m, double d2_m) { return d1_m * d2_m / (2.0 * kEffectiveRadius); }

// Share of the answer taken from ITM: 0 up to 1 km, 1 from 2 km.
double itm_weight(double d_m) { return Math::smoothstep(kBlendStart, kBlendEnd, d_m); }

// EIRP = transmitter power + antenna gain - feed line losses (- body loss).
double eirp(double tx_dbm, double gain_dbi, double feed_loss_db, double body_loss_db) {
	return tx_dbm + gain_dbi - feed_loss_db - body_loss_db;
}

double received(double eirp_dbm, double path_loss_db, double extra_loss_db, double rx_gain_dbi, double rx_feed_db, double rx_body_db) {
	return eirp_dbm - path_loss_db - extra_loss_db + rx_gain_dbi - rx_feed_db - rx_body_db;
}

} // namespace prop

void Propagation::_bind_methods() {
	ClassDB::bind_static_method("Propagation", D_METHOD("fresnel_radius", "d1_m", "d2_m", "f_mhz"), &prop::fresnel_radius);
	ClassDB::bind_static_method("Propagation", D_METHOD("radio_horizon", "h1", "h2"), &prop::radio_horizon);
	ClassDB::bind_static_method("Propagation", D_METHOD("earth_bulge", "d1_m", "d2_m"), &prop::earth_bulge);
	ClassDB::bind_static_method("Propagation", D_METHOD("eirp", "tx_dbm", "gain_dbi", "feed_loss_db", "body_loss_db"), &prop::eirp);
#ifdef RADIOPROP_TEST_API
	ClassDB::bind_static_method("Propagation", D_METHOD("log10", "x"), &prop::log10);
	ClassDB::bind_static_method("Propagation", D_METHOD("watts_to_dbm", "watts"), &prop::watts_to_dbm);
	ClassDB::bind_static_method("Propagation", D_METHOD("free_space_loss", "d_m", "f_mhz"), &prop::free_space_loss);
	ClassDB::bind_static_method("Propagation", D_METHOD("two_ray_crossover", "h1", "h2", "f_mhz"), &prop::two_ray_crossover);
	ClassDB::bind_static_method("Propagation", D_METHOD("two_ray_loss", "d_m", "h1", "h2", "f_mhz"), &prop::two_ray_loss);
	ClassDB::bind_static_method("Propagation", D_METHOD("knife_edge_loss", "v"), &prop::knife_edge_loss);
#endif
}

// --- Line of sight -----------------------------------------------------------
//
// The straight line between the antennas is compared with the ground, raised by
// the bulge of a 4/3-radius earth. A link is CLEAR when at least 60% of the first
// Fresnel zone is free (ITU-R P.530), PARTIAL when the line itself is free but
// the zone is pinched, BLOCKED when ground crosses the line.

Sight LineOfSight::look(const float *heights, int count, double step_m, double h_a, double h_b, double f_mhz) {
	Sight s;
	const int last = count - 1;
	const double total = last * step_m;
	const double y_a = heights[0] + h_a;
	const double y_b = heights[last] + h_b;
	const double slope = (y_b - y_a) / total;
	const double two_re = 2.0 * prop::kEffectiveRadius;
	// Fresnel radius squared = k * d1 * d2, with k collected outside the loop.
	const double r_mid = prop::fresnel_radius(total * 0.5, total * 0.5, f_mhz);
	const double k = r_mid * r_mid / (total * total * 0.25);

	double worst_gap = 0.0;
	double steep_a = slope - total / two_re;
	double steep_b = -slope - total / two_re;
	s.worst_ratio = kInf;
	for (int i = 1; i < last; i++) {
		const double d1 = i * step_m;
		const double d2 = total - d1;
		const double ground = heights[i];
		const double gap = y_a + slope * d1 - ground - d1 * d2 / two_re;
		const double ratio = gap / std::sqrt(k * d1 * d2);
		if (ratio < s.worst_ratio) {
			s.worst_ratio = ratio;
			s.worst_index = i;
			worst_gap = gap;
		}
		steep_a = maxf(steep_a, (ground - y_a) / d1 - d1 / two_re);
		steep_b = maxf(steep_b, (ground - y_b) / d2 - d2 / two_re);
	}
	s.status = s.worst_ratio < 0.0 ? BLOCKED : (s.worst_ratio < 0.6 ? PARTIAL : CLEAR);
	s.above_line_m = maxf(-worst_gap, 0.0);
	// In the first Fresnel zone's own units, v = -sqrt(2) * clearance ratio.
	s.v = -std::sqrt(2.0) * s.worst_ratio;
	s.angle_a = std::atan(steep_a);
	s.angle_b = std::atan(steep_b);
	return s;
}

Dictionary Sight::to_dictionary() const {
	Dictionary d;
	d["status"] = status;
	d["worst_index"] = worst_index;
	d["worst_ratio"] = worst_ratio;
	d["above_line_m"] = above_line_m;
	d["v"] = v;
	d["angle_a"] = angle_a;
	d["angle_b"] = angle_b;
	return d;
}

Dictionary LineOfSight::analyse(const PackedFloat32Array &heights, double step_m, double h_a, double h_b, double f_mhz) {
	if (heights.size() < 2) {
		return Dictionary();
	}
	return look(heights.ptr(), (int)heights.size(), step_m, h_a, h_b, f_mhz).to_dictionary();
}

TypedArray<String> LineOfSight::status_names() { return strings({ "Clear", "Partial", "Blocked" }); }

void LineOfSight::_bind_methods() {
	BIND_ENUM_CONSTANT(CLEAR);
	BIND_ENUM_CONSTANT(PARTIAL);
	BIND_ENUM_CONSTANT(BLOCKED);
	STATIC(LineOfSight, status_names);
#ifdef RADIOPROP_TEST_API
	STATIC(LineOfSight, analyse, "heights", "step_m", "h_a", "h_b", "f_mhz");
#endif
}

// --- Antennas ----------------------------------------------------------------
//
// Pattern: r(theta) = sin(theta)^n, theta measured from the antenna's axis.
// Directivity: D = 2 / integral 0..pi of sin(theta)^(n+1) d(theta) (the textbook
// definition for a pattern that is the same all the way round; see Balanis,
// "Antenna Theory", ch. 2). In that formula r is relative POWER density, so in
// decibels the pattern is 10*log10(r). Check: a short dipole has n = 2, giving
// D = 1.5 = 1.76 dBi.
//
// n is found numerically so that D matches the antenna's gain. No shape has a
// directivity below 0 dBi, so an antenna rated lower than that (a rubber duck)
// gets n = 0 and the rest of the shortfall is treated as heat lost in the antenna.

double band_mhz(int64_t band) { return band == kBand2m ? 146.0 : (band == kBand70cm ? 446.0 : 462.6); }

// Typical physical lengths and gains. needs_plane marks designs that use the
// ground plane as the missing half of the antenna. Antennas for 2 meters are about
// three times as long; a rubber duck there is far too short to work well.
static const AntennaPattern::Type kAntennas[kBands][AntennaPattern::kTypes] = {
	{ // 2 meter
			{ "Stubby / rubber duck", 0.17, -5.0, false },
			{ "1/4 wave", 0.49, 2.0, true },
			{ "1/2 wave", 0.99, 2.15, false },
			{ "5/8 wave", 1.22, 3.5, true },
			{ "Collinear", 3.1, 6.0, false },
			{ "High-gain collinear", 5.1, 8.0, false },
			{ "J-pole", 1.48, 2.15, false },
			{ "Dual-band mobile whip", 0.97, 2.15, false } },
	{ // 70 cm
			{ "Stubby / rubber duck", 0.08, -2.0, false },
			{ "1/4 wave", 0.16, 2.0, true },
			{ "1/2 wave", 0.32, 2.15, false },
			{ "5/8 wave", 0.40, 3.5, true },
			{ "Collinear", 1.0, 6.0, false },
			{ "High-gain collinear", 2.0, 9.0, false },
			{ "J-pole", 0.49, 2.15, false },
			{ "Dual-band mobile whip", 0.97, 5.0, false } },
	{ // GMRS
			{ "Stubby / rubber duck", 0.08, -2.0, false },
			{ "1/4 wave", 0.16, 2.0, true },
			{ "1/2 wave", 0.32, 2.15, false },
			{ "5/8 wave", 0.40, 3.5, true },
			{ "Collinear", 1.0, 6.0, false },
			{ "High-gain collinear", 2.0, 9.0, false } },
};

// Simplified ground plane effects (assumptions, not from a standard). Without its
// ground plane such an antenna loses a few dB. A car roof is a small plane, which
// lifts the strongest direction a little above the horizon.
constexpr double kNoPlaneLoss = 3.0;
constexpr double kRoofUptiltDeg = 5.0;
// Real antennas never go completely silent in their weakest direction.
constexpr double kDeepestNull = -25.0;

const AntennaPattern::Type &AntennaPattern::type(int64_t band, int64_t index) {
	band = clampl(band, 0, kBands - 1);
	return kAntennas[band][clampl(index, 0, count(band) - 1)];
}

// Directivity (a plain ratio, not dB) of the sin^n pattern, by Simpson's rule.
double AntennaPattern::directivity(double n) {
	constexpr int STEPS = 400;
	const double h = kPi / STEPS;
	double sum = 0.0;
	for (int i = 1; i < STEPS; i++) { // both end points contribute zero
		sum += (i % 2 == 1 ? 4.0 : 2.0) * std::pow(std::sin(i * h), n + 1.0);
	}
	return 2.0 / (sum * h / 3.0);
}

// The n whose directivity equals this gain. Bisection: keep halving the range
// that must contain the answer. Works because D always rises with n.
double AntennaPattern::solve_n(double gain_dbi) {
	const double target = std::pow(10.0, gain_dbi / 10.0);
	if (target <= 1.0) {
		return 0.0;
	}
	double lo = 0.0, hi = 1000.0;
	for (int k = 0; k < 45; k++) {
		const double mid = (lo + hi) * 0.5;
		(directivity(mid) < target ? lo : hi) = mid;
	}
	return (lo + hi) * 0.5;
}

// Relative power density, 0..1, at an angle from the antenna's axis.
double AntennaPattern::relative_power(double theta, double n, double uptilt) {
	return n <= 0.0 ? 1.0 : std::pow(std::sin(clampd(theta + uptilt, 0.0, kPi)), n);
}

// Pattern loss (0 or negative, dB) toward a direction. Both are unit vectors.
double AntennaPattern::pattern_db(const Vector3 &axis, const Vector3 &direction, double n, double uptilt) {
	const double theta = std::acos(clampd(axis.dot(direction), -1.0, 1.0));
	return maxf(10.0 * std::log(maxf(relative_power(theta, n, uptilt), 1e-9)) / std::log(10.0), kDeepestNull);
}

TypedArray<Dictionary> AntennaPattern::types(int64_t band) {
	TypedArray<Dictionary> out;
	for (int k = 0; k < count(band); k++) {
		const Type &t = type(band, k);
		Dictionary d;
		d["name"] = String(t.name);
		d["length_m"] = t.length_m;
		d["gain_dbi"] = t.gain_dbi;
		d["needs_plane"] = t.needs_plane;
		out.push_back(d);
	}
	return out;
}

TypedArray<String> AntennaPattern::ground_plane_names() { return strings({ "Present", "Absent", "Vehicle roof" }); }

static void add_indices(PackedInt32Array &to, std::initializer_list<int32_t> list) {
	for (int32_t i : list) {
		to.push_back(i);
	}
}

// The pattern as a surface of revolution with a greatest radius of 1.
Ref<ArrayMesh> AntennaPattern::build_mesh(double n, double uptilt, bool lines_only) {
	constexpr int RINGS = 48, SEGMENTS = 48;
	PackedVector3Array verts, normals;
	for (int i = 0; i <= RINGS; i++) {
		const double theta = kPi * i / RINGS;
		const double r = relative_power(theta, n, uptilt);
		for (int j = 0; j <= SEGMENTS; j++) {
			const double phi = kTau * j / SEGMENTS;
			const Vector3 dir(std::sin(theta) * std::cos(phi), std::cos(theta), std::sin(theta) * std::sin(phi));
			verts.push_back(dir * (real_t)r);
			normals.push_back(dir);
		}
	}
	PackedInt32Array indices;
	const int side = SEGMENTS + 1;
	for (int i = 0; i < RINGS; i++) {
		for (int j = 0; j < SEGMENTS; j++) {
			const int a = i * side + j;
			if (!lines_only) {
				add_indices(indices, { a, a + 1, a + side, a + 1, a + side + 1, a + side });
				continue;
			}
			if (i % 3 == 0) {
				add_indices(indices, { a, a + 1 });
			}
			if (j % 4 == 0) {
				add_indices(indices, { a, a + side });
			}
		}
	}
	return make_mesh(verts, &normals, indices, lines_only);
}

Ref<ArrayMesh> make_mesh(const PackedVector3Array &verts, const PackedVector3Array *normals, const PackedInt32Array &indices, bool lines_only) {
	Array arrays;
	arrays.resize(Mesh::ARRAY_MAX);
	arrays[Mesh::ARRAY_VERTEX] = verts;
	if (normals) {
		arrays[Mesh::ARRAY_NORMAL] = *normals;
	}
	arrays[Mesh::ARRAY_INDEX] = indices;
	Ref<ArrayMesh> mesh;
	mesh.instantiate();
	mesh->add_surface_from_arrays(lines_only ? Mesh::PRIMITIVE_LINES : Mesh::PRIMITIVE_TRIANGLES, arrays);
	return mesh;
}

void AntennaPattern::_bind_methods() {
	BIND_ENUM_CONSTANT(PRESENT);
	BIND_ENUM_CONSTANT(ABSENT);
	BIND_ENUM_CONSTANT(VEHICLE_ROOF);
	STATIC(AntennaPattern, types, "band");
	STATIC(AntennaPattern, ground_plane_names);
	STATIC(AntennaPattern, dbd_to_dbi, "dbd");
	STATIC(AntennaPattern, dbi_to_dbd, "dbi");
	STATIC(AntennaPattern, solve_n, "gain_dbi");
	STATIC(AntennaPattern, build_mesh, "n", "uptilt", "lines_only");
#ifdef RADIOPROP_TEST_API
	STATIC(AntennaPattern, directivity, "n");
#endif
}

// --- Cable -------------------------------------------------------------------
//
// Typical dB per 100 ft near 462 MHz. Check the manufacturer's datasheet; the
// table can be edited in the app. Loss in a cable grows with the square root of
// frequency (skin effect), which is how the table is carried over to other bands.

static const double kTypicalCable[Cable::kTypes] = { 0.0, 12.0, 7.0, 5.0, 3.5, 4.7, 2.7, 1.7 };
static double cable_table[Cable::kTypes] = { 0.0, 12.0, 7.0, 5.0, 3.5, 4.7, 2.7, 1.7 };
constexpr double kPerConnector = 0.2;

// Total feed line loss in dB. Loss in dB grows in proportion to length.
static double cable_scale(int64_t band) { return std::sqrt(band_mhz(band) / band_mhz(kBandGmrs)); }

double Cable::loss_db(int64_t type, double length_ft, int64_t connectors, int64_t band) {
	return get_db_per_100ft(type, band) * length_ft / 100.0 + connectors * kPerConnector;
}

// Share of the power that comes out of the far end, in percent.
double Cable::percent_delivered(double loss_db) { return 100.0 * std::pow(10.0, -loss_db / 10.0); }

TypedArray<String> Cable::names() {
	return strings({ "None", "RG-174", "RG-58", "RG-8X", "RG-213", "LMR-240", "LMR-400", "LMR-600" });
}

TypedArray<double> Cable::table() {
	TypedArray<double> out;
	for (double v : cable_table) {
		out.push_back(v);
	}
	return out;
}

double Cable::get_db_per_100ft(int64_t type, int64_t band) { return cable_table[clampl(type, 0, kTypes - 1)] * cable_scale(band); }

void Cable::set_db_per_100ft(int64_t type, double db, int64_t band) { cable_table[clampl(type, 0, kTypes - 1)] = db / cable_scale(band); }

void Cable::reset_table() {
	for (int k = 0; k < kTypes; k++) {
		cable_table[k] = kTypicalCable[k];
	}
}

void Cable::_bind_methods() {
	STATIC(Cable, names);
	STATIC(Cable, table);
	STATIC(Cable, get_db_per_100ft, "type", "band");
	STATIC(Cable, set_db_per_100ft, "type", "db", "band");
	STATIC(Cable, reset_table);
	STATIC(Cable, percent_delivered, "loss_db");
#ifdef RADIOPROP_TEST_API
	STATIC(Cable, loss_db, "type", "length_ft", "connectors", "band");
#endif
}

// --- FCC rules ---------------------------------------------------------------
//
// Sources: 47 CFR 95.1763 (channels) and 47 CFR 95.1767 (power limits), read from
// eCFR.gov as of 2026-12-14. Check current FCC rules; regulations change.
// Amateur bands: 47 CFR 97.301(a) (band edges, ITU Region 2), 97.205(b) (where
// repeaters may work) and 97.313 (power), read from eCFR.gov on 2026-12-17.

static const char *const kRadioNames[] = { "Handheld", "Mobile", "Base", "Fixed", "Repeater" };

// The FCC sets no separate main-channel limit for handhelds. 5 W is what
// handhelds are typically built to.
constexpr double kHandheldTypicalW = 5.0;
// The amateur limit, 1500 W, is far above ordinary radios, so these are only where
// the power slider stops.
constexpr double kHamHandheldW = 10.0;
constexpr double kHamMostW = 100.0;

TypedArray<String> Regulations::band_names() { return strings({ "2 Meter", "70 CM", "GMRS" }); }

// Lowest and highest frequency (MHz).
Vector2 Regulations::band_edges(int64_t band) {
	return band == kBand2m ? Vector2(144, 148) : (band == kBand70cm ? Vector2(420, 450) : Vector2(462.55f, 467.725f));
}

int Regulations::channel_group(int64_t i) {
	return i < 7 ? INTERSTITIAL_462 : (i < 14 ? INTERSTITIAL_467 : (i < 22 ? MAIN_462 : MAIN_467));
}

double Regulations::channel_mhz(int64_t i) {
	i = clampl(i, 0, kChannels - 1);
	if (i < 7) {
		return 462.5625 + i * 0.025;
	}
	if (i < 14) {
		return 467.5625 + (i - 7) * 0.025;
	}
	return 462.55 + (i < 22 ? i - 14 : i - 22) * 0.025;
}

const char *Regulations::radio_name(int64_t radio) { return kRadioNames[clampl(radio, 0, REPEATER)]; }

// All 30 channels as {"name", "mhz", "group"}. The "R" channels are pairs: people
// transmit on tx_mhz, 5 MHz up, and the repeater repeats them on mhz, where
// everyone listens. Their group, MAIN_467, is what people transmit on.
TypedArray<Dictionary> Regulations::channels() {
	TypedArray<Dictionary> list;
	for (int64_t i = 0; i < kChannels; i++) {
		Dictionary c;
		const int group = channel_group(i);
		c["name"] = group == MAIN_467 ? vformat("Ch %dR", i - 7) : vformat("Ch %d", i + 1);
		c["mhz"] = channel_mhz(i);
		if (group == MAIN_467) {
			c["tx_mhz"] = 467.55 + (i - 22) * 0.025;
		}
		c["group"] = group;
		list.push_back(c);
	}
	return list;
}

TypedArray<String> Regulations::radio_names() { return strings({ "Handheld", "Mobile", "Base", "Fixed", "Repeater" }); }

String Regulations::note(int64_t band) {
	const String check = "Check current FCC rules; regulations change.";
	if (band == kBand2m) {
		return "Needs an amateur (ham) license. " + check;
	}
	if (band == kBand70cm) {
		return "Needs an amateur (ham) license. Near some military sites the limit is 50 W (97.313(f)). " + check;
	}
	return check;
}

// Help for the frequency box on the amateur bands.
String Regulations::frequency_note(int64_t band, double mhz, bool through_repeater) {
	if (!through_repeater) {
		return vformat("Talking directly. The national calling frequency is %s MHz.", band == kBand2m ? "146.520" : "446.000");
	}
	static const double closed[][2] = { { 144.0, 144.5 }, { 145.5, 146.0 }, { 431.0, 433.0 }, { 435.0, 438.0 } };
	for (const auto &c : closed) {
		if (mhz > c[0] && mhz < c[1]) {
			return "Repeaters may not work on this frequency (97.205(b)).";
		}
	}
	return vformat("Enter the repeater's output, where everyone listens. You transmit on its input, usually %s MHz away.", band == kBand2m ? "0.6" : "5");
}

// The repeater channel that goes with a channel, or the plain one that goes with
// a repeater channel. Channels with no partner lead to 17 and 17R.
int64_t Regulations::partner(int64_t index, bool want_repeater) {
	return (want_repeater ? 22 : 14) + (index >= 14 ? (index - 14) % 8 : 2);
}

// May this kind of station use this group of channels (95.1763)?
bool Regulations::may_transmit(int64_t group, int64_t radio) {
	switch (group) {
		case INTERSTITIAL_462:
			return radio != FIXED && radio != REPEATER;
		case INTERSTITIAL_467:
			return radio == HANDHELD;
		case HAM_REPEATER:
			return true;
		case MAIN_467:
			// A repeater listens here and transmits on the paired 462 channel. A
			// home station talking through one counts as a "control station".
			return true;
	}
	return radio != REPEATER;
}

// Highest transmitter output (W) allowed. Interstitial limits are on ERP (power
// after cable loss and antenna gain over a dipole), so a better antenna means less
// transmitter power. net_gain_dbd = gain in dBd - cable loss in dB.
double Regulations::max_watts(int64_t group, int64_t radio, double net_gain_dbd) {
	if (!may_transmit(group, radio)) {
		return 0.0;
	}
	if (group == HAM_SIMPLEX || group == HAM_REPEATER) {
		return radio == HANDHELD ? kHamHandheldW : kHamMostW;
	}
	const double typical = radio == HANDHELD ? kHandheldTypicalW : 50.0;
	switch (group) {
		case INTERSTITIAL_462:
			return minf(typical, 5.0 / std::pow(10.0, net_gain_dbd / 10.0));
		case INTERSTITIAL_467:
			return minf(typical, 0.5 / std::pow(10.0, net_gain_dbd / 10.0));
	}
	return radio == FIXED ? 15.0 : typical;
}

String Regulations::describe(int64_t group, int64_t radio) {
	if (!may_transmit(group, radio)) {
		if (radio == REPEATER && group == HAM_SIMPLEX) {
			return "Off: turn on Talk through a repeater, above, to use it.";
		}
		if (radio == REPEATER) {
			return "Off: a repeater only works on the repeater channels, 15R to 22R. Pick one above.";
		}
		return vformat("A %s station may not transmit on this channel (95.1763). It can still listen.", String(radio_name(radio)).to_lower());
	}
	if (group == HAM_SIMPLEX || group == HAM_REPEATER) {
		String text = radio == HANDHELD ? "Slider stops at 10 W, about the most a handheld puts out." : "Slider stops at 100 W, about the most an ordinary radio puts out.";
		text += " The legal limit is 1,500 W (97.313(b)).";
		if (group == HAM_REPEATER && radio != REPEATER) {
			text += " You transmit on the repeater's input and hear its output.";
		}
		return text;
	}
	if (group == INTERSTITIAL_462) {
		return "Limit: 5 W ERP (95.1767(b)). Antenna gain and cable loss count toward ERP.";
	}
	if (group == INTERSTITIAL_467) {
		return "Limit: 0.5 W ERP, handhelds only (95.1767(c)). Antenna gain counts toward ERP.";
	}
	if (radio == REPEATER) {
		return "Limit: 50 W transmitter output (95.1767(a)(1)). Hears people on 467 MHz and repeats them on 462 MHz at the same time.";
	}
	String text = radio == FIXED ? "Limit: 15 W transmitter output for fixed stations (95.1767(a)(2))." : "Limit: 50 W transmitter output (95.1767(a)(1)).";
	if (radio == HANDHELD) {
		text = "Capped at 5 W, the usual maximum for handhelds.";
	}
	if (group == MAIN_467) {
		text += " You transmit on 467 MHz and hear the repeater on 462 MHz.";
	}
	return text;
}

void Regulations::_bind_methods() {
	BIND_ENUM_CONSTANT(BAND_2M);
	BIND_ENUM_CONSTANT(BAND_70CM);
	BIND_ENUM_CONSTANT(BAND_GMRS);
	BIND_ENUM_CONSTANT(HAM_SIMPLEX);
	BIND_ENUM_CONSTANT(HAM_REPEATER);
	BIND_ENUM_CONSTANT(MAIN_462);
	BIND_ENUM_CONSTANT(INTERSTITIAL_462);
	BIND_ENUM_CONSTANT(INTERSTITIAL_467);
	BIND_ENUM_CONSTANT(MAIN_467);
	BIND_ENUM_CONSTANT(HANDHELD);
	BIND_ENUM_CONSTANT(MOBILE);
	BIND_ENUM_CONSTANT(BASE);
	BIND_ENUM_CONSTANT(FIXED);
	BIND_ENUM_CONSTANT(REPEATER);
	STATIC(Regulations, channels);
	STATIC(Regulations, radio_names);
	STATIC(Regulations, band_names);
	STATIC(Regulations, band_edges, "band");
	STATIC(Regulations, note, "band");
	STATIC(Regulations, frequency_note, "band", "mhz", "through_repeater");
	STATIC(Regulations, partner, "index", "want_repeater");
	STATIC(Regulations, describe, "group", "radio");
#ifdef RADIOPROP_TEST_API
	STATIC(Regulations, max_watts, "group", "radio", "net_gain_dbd");
#endif
}

// --- Map-wide settings -------------------------------------------------------

Ref<EnvSettings> EnvSettings::copy() const {
	Ref<EnvSettings> e;
	e.instantiate();
	e->band = band;
	e->channel = channel;
	e->mhz_2m = mhz_2m;
	e->mhz_70cm = mhz_70cm;
	e->ham_repeater = ham_repeater;
	e->foliage_pct = foliage_pct;
	e->tree_count = tree_count;
	e->vegetation = vegetation;
	e->area = area;
	e->noise = noise;
	e->percent = percent;
	e->sensitivity_dbm = sensitivity_dbm;
	e->permittivity = permittivity;
	e->conductivity = conductivity;
	e->refractivity = refractivity;
	e->climate = climate;
	e->vehicle_loss_db = vehicle_loss_db;
	return e;
}

double EnvSettings::f_mhz() const {
	return band == kBand2m ? mhz_2m : (band == kBand70cm ? mhz_70cm : Regulations::channel_mhz(channel));
}

// Which set of rules applies to what people transmit on.
int64_t EnvSettings::group() const {
	if (band == kBandGmrs) {
		return Regulations::channel_group(channel);
	}
	return ham_repeater ? Regulations::HAM_REPEATER : Regulations::HAM_SIMPLEX;
}

// How much of the mapped woodland is really filled with trees.
double EnvSettings::stand() const { return clampd(tree_count / 1000.0, 0.0, 1.0); }

// Weakest usable signal after local radio noise is taken into account.
double EnvSettings::effective_sensitivity() const { return sensitivity_dbm + noise_rise_db(noise, f_mhz()); }

// How much man-made noise raises the receiver's noise floor (dB).
//
// ITU-R P.372-18 section 6 and Table 1: median noise figure Fam = c - d log10(f)
// with d = 27.7 and c = 76.8 (city), 72.5 (residential), 67.2 (rural). The table
// covers 0.3 to 250 MHz: good for 2 meters, an extrapolation at 450 MHz. Medians
// are nearly zero up there; what spoils reception is the noisy moments, so the
// upper-decile time variation of Table 2 is added (11.0 / 10.6 / 9.2 dB). That
// noise is then combined with the receiver's own, assuming a 6 dB receiver noise
// figure.
double EnvSettings::noise_rise_db(int64_t kind, double f) {
	if (kind < NOISE_RURAL || kind > NOISE_URBAN) {
		return 0.0;
	}
	static const double medians[] = { 0.0, 67.2, 72.5, 76.8 };
	static const double deciles[] = { 0.0, 9.2, 10.6, 11.0 };
	const double external = std::pow(10.0, (medians[kind] - 27.7 * prop::log10(f) + deciles[kind]) / 10.0);
	const double own = std::pow(10.0, 6.0 / 10.0);
	return maxf(0.0, 10.0 * prop::log10((external - 1.0 + own) / own));
}

// Loss from buildings around an outdoor antenna (dB).
//
// Urban: the urban factor made for use with Longley-Rice, 16.5 + 15 log10(f/100)
// - 0.12 d, d in km (A. Longley, "Radio Propagation in Urban Areas", OT Report
// 78-144, 1978). Suburban: the same less Hata's suburban correction,
// 2 (log10(f/28))^2 + 5.4 (M. Hata, IEEE Trans. Veh. Tech. VT-29, 1980). Those are
// for an antenna about 1.5 m up. The loss is reduced in a straight line to zero as
// the antenna rises to the roof height given in ITU-R P.2108-2 (10 m suburban,
// 15 m urban); that taper is this app's simplification.
double EnvSettings::street_loss_db(int64_t kind, double h_agl, double f, double d_km) {
	if (kind != SUBURBAN && kind != URBAN) {
		return 0.0;
	}
	double full = 16.5 + 15.0 * prop::log10(f / 100.0) - 0.12 * d_km;
	double roof = 15.0;
	if (kind == SUBURBAN) {
		full -= 2.0 * std::pow(prop::log10(f / 28.0), 2.0) + 5.4;
		roof = 10.0;
	}
	return maxf(full, 0.0) * clampd((roof - h_agl) / (roof - 1.5), 0.0, 1.0);
}

// Loss getting into the thing the antenna is inside (dB). Buildings: median entry
// loss for a traditional building, ITU-R P.2109-2 eq. for L_h with r = 12.64,
// s = 3.72, t = 0.96. Modern insulated buildings can be near 30 dB.
double EnvSettings::enclosure_loss_db(int64_t kind) const {
	if (kind == VEHICLE) {
		return vehicle_loss_db;
	}
	if (kind == BUILDING) {
		const double lf = prop::log10(f_mhz() / 1000.0);
		return 12.64 + 3.72 * lf + 0.96 * lf * lf;
	}
	return 0.0;
}

// Allowed values, for settings read back from a file.
Dictionary EnvSettings::limits() {
	Dictionary d;
	d["band"] = range_of(0, kBands - 1);
	d["channel"] = range_of(0, Regulations::kChannels - 1);
	d["mhz_2m"] = range_of(144, 148);
	d["mhz_70cm"] = range_of(420, 450);
	d["foliage_pct"] = range_of(0, 100);
	d["tree_count"] = range_of(0, 2000);
	d["vegetation"] = range_of(0, Vegetation::kPresets - 1);
	d["area"] = range_of(1, BUILDING);
	d["noise"] = range_of(0, NOISE_URBAN);
	d["percent"] = range_of(10, 95);
	d["sensitivity_dbm"] = range_of(-125, -95);
	d["permittivity"] = range_of(1, 100);
	d["conductivity"] = range_of(0.001, 5);
	d["refractivity"] = range_of(250, 400);
	d["climate"] = range_of(1, ItmBridge::kClimates);
	d["vehicle_loss_db"] = range_of(0, 30);
	return d;
}

TypedArray<String> EnvSettings::surroundings_names() {
	return strings({ "Same as area setting", "Open", "Suburban", "Urban", "Inside a vehicle", "Inside a building" });
}

TypedArray<String> EnvSettings::noise_names() { return strings({ "None (lab conditions)", "Rural", "Suburban", "Urban" }); }

// Percent (time, location, situation). "50 / 50 / 90" means: at half of the times
// and half of the spots, with 90% confidence that the model is not being too
// optimistic about this kind of path.
TypedArray<Dictionary> EnvSettings::confidence_presets() {
	static const struct {
		const char *name;
		int time, location, situation;
	} presets[] = {
		{ "Typical (50 / 50 / 90)", 50, 50, 90 },
		{ "Conservative (90 / 90 / 90)", 90, 90, 90 },
		{ "Median (50 / 50 / 50)", 50, 50, 50 },
		{ "Custom", 50, 50, 90 },
	};
	TypedArray<Dictionary> out;
	for (const auto &p : presets) {
		Dictionary d;
		d["name"] = String(p.name);
		d["percent"] = Vector3(p.time, p.location, p.situation);
		out.push_back(d);
	}
	return out;
}

void EnvSettings::_bind_methods() {
	BIND_ENUM_CONSTANT(AREA);
	BIND_ENUM_CONSTANT(OPEN);
	BIND_ENUM_CONSTANT(SUBURBAN);
	BIND_ENUM_CONSTANT(URBAN);
	BIND_ENUM_CONSTANT(VEHICLE);
	BIND_ENUM_CONSTANT(BUILDING);
	BIND_ENUM_CONSTANT(NOISE_NONE);
	BIND_ENUM_CONSTANT(NOISE_RURAL);
	BIND_ENUM_CONSTANT(NOISE_SUBURBAN);
	BIND_ENUM_CONSTANT(NOISE_URBAN);
	BIND(EnvSettings, Variant::INT, band);
	BIND(EnvSettings, Variant::INT, channel);
	BIND(EnvSettings, Variant::FLOAT, mhz_2m);
	BIND(EnvSettings, Variant::FLOAT, mhz_70cm);
	BIND(EnvSettings, Variant::BOOL, ham_repeater);
	BIND(EnvSettings, Variant::FLOAT, foliage_pct);
	BIND(EnvSettings, Variant::INT, tree_count);
	BIND(EnvSettings, Variant::INT, vegetation);
	BIND(EnvSettings, Variant::INT, area);
	BIND(EnvSettings, Variant::INT, noise);
	BIND(EnvSettings, Variant::VECTOR3, percent);
	BIND(EnvSettings, Variant::FLOAT, sensitivity_dbm);
	BIND(EnvSettings, Variant::FLOAT, permittivity);
	BIND(EnvSettings, Variant::FLOAT, conductivity);
	BIND(EnvSettings, Variant::FLOAT, refractivity);
	BIND(EnvSettings, Variant::INT, climate);
	BIND(EnvSettings, Variant::FLOAT, vehicle_loss_db);
	ClassDB::bind_method(D_METHOD("f_mhz"), &EnvSettings::f_mhz);
	ClassDB::bind_method(D_METHOD("group"), &EnvSettings::group);
	ClassDB::bind_method(D_METHOD("through_repeater"), &EnvSettings::through_repeater);
	ClassDB::bind_method(D_METHOD("effective_sensitivity"), &EnvSettings::effective_sensitivity);
	STATIC(EnvSettings, noise_rise_db, "kind", "f");
	STATIC(EnvSettings, limits);
	STATIC(EnvSettings, surroundings_names);
	STATIC(EnvSettings, noise_names);
	STATIC(EnvSettings, confidence_presets);
	STATIC(EnvSettings, strong_db);
	STATIC(EnvSettings, usable_db);
	STATIC(EnvSettings, marginal_db);
#ifdef RADIOPROP_TEST_API
	ClassDB::bind_method(D_METHOD("enclosure_loss_db", "kind"), &EnvSettings::enclosure_loss_db);
	STATIC(EnvSettings, street_loss_db, "kind", "h_agl", "f", "d_km");
#endif
}

// --- One station -------------------------------------------------------------

Ref<StationConfig> StationConfig::copy() const {
	Ref<StationConfig> s;
	s.instantiate();
	s->label = label;
	s->color = color;
	s->radio = radio;
	s->watts = watts;
	s->antenna = antenna;
	s->gain_override = gain_override;
	s->gain_dbi = gain_dbi;
	s->ground_plane = ground_plane;
	s->antenna_height_m = antenna_height_m;
	s->tilt_deg = tilt_deg;
	s->heading_deg = heading_deg;
	s->cable = cable;
	s->cable_ft = cable_ft;
	s->connectors = connectors;
	s->surroundings = surroundings;
	s->clutter_override = clutter_override;
	s->clutter_db = clutter_db;
	s->body_loss_db = body_loss_db;
	s->eye_height_m = eye_height_m;
	s->show_bubble = show_bubble;
	s->platform_m = platform_m;
	s->position = position;
	s->lift_m = lift_m;
	s->pattern_n = pattern_n;
	s->band = band;
	return s;
}

// Moves to another band. An antenna with no match there becomes a 1/2 wave, which
// a J-pole or dual-band whip mostly resembles.
void StationConfig::use_band(int64_t to) {
	band = clampl(to, 0, kBands - 1);
	if (antenna >= AntennaPattern::count(band)) {
		antenna = 2;
	}
}

// Sensible starting values when the radio type changes. Every radio starts at 5 W.
void StationConfig::apply_defaults(int64_t kind) {
	radio = kind;
	watts = 5.0;
	gain_override = false;
	tilt_deg = 0.0;
	switch (kind) {
		case Regulations::HANDHELD:
			antenna = 0;
			ground_plane = AntennaPattern::ABSENT;
			antenna_height_m = 4.6 * kMetersPerFoot;
			cable = 0;
			cable_ft = 0.0;
			connectors = 0;
			break;
		case Regulations::MOBILE:
			antenna = 1;
			ground_plane = AntennaPattern::VEHICLE_ROOF;
			antenna_height_m = 6.0 * kMetersPerFoot;
			cable = 2;
			cable_ft = 15.0;
			connectors = 1;
			break;
		case Regulations::REPEATER:
			antenna = 4;
			ground_plane = AntennaPattern::PRESENT;
			antenna_height_m = 66.0 * kMetersPerFoot;
			cable = 6;
			cable_ft = 80.0;
			connectors = 2;
			break;
		default:
			antenna = 4;
			ground_plane = AntennaPattern::PRESENT;
			antenna_height_m = 33.0 * kMetersPerFoot;
			cable = 6;
			cable_ft = 50.0;
			connectors = 2;
	}
}

bool StationConfig::lacks_plane() const {
	return AntennaPattern::type(band, antenna).needs_plane && ground_plane == AntennaPattern::ABSENT;
}

// Gain in the strongest direction.
double StationConfig::peak_gain_dbi() const {
	return (gain_override ? gain_dbi : AntennaPattern::type(band, antenna).gain_dbi) - (lacks_plane() ? kNoPlaneLoss : 0.0);
}

double StationConfig::uptilt() const {
	const bool on_roof = AntennaPattern::type(band, antenna).needs_plane && ground_plane == AntennaPattern::VEHICLE_ROOF;
	return on_roof ? radians(kRoofUptiltDeg) : 0.0;
}

double StationConfig::feed_loss_db() const { return Cable::loss_db(cable, cable_ft, connectors, band) + (is_repeater() ? kDuplexer : 0.0); }

double StationConfig::body_loss() const { return radio == Regulations::HANDHELD && !has_outside_antenna() ? body_loss_db : 0.0; }

// A handheld plugged into a car or mast antenna: nobody is holding the antenna.
bool StationConfig::has_outside_antenna() const { return cable_ft > 0.0 || ground_plane == AntennaPattern::VEHICLE_ROOF; }

Vector3 StationConfig::facing() const {
	const double h = radians(heading_deg);
	return Vector3(std::sin(h), 0, -std::cos(h));
}

// Unit vector along the antenna.
Vector3 StationConfig::axis() const {
	const double t = radians(tilt_deg);
	return Vector3(0, 1, 0) * (real_t)std::cos(t) + facing() * (real_t)std::sin(t);
}

// Gain toward a horizontal direction at an angle above the horizon. Call
// solve_pattern() first.
double StationConfig::gain_toward(const Vector2 &flat_direction, double elevation) const {
	const Vector3 flat(flat_direction.x, 0, flat_direction.y);
	const Vector3 dir = flat * (real_t)std::cos(elevation) + Vector3(0, 1, 0) * (real_t)std::sin(elevation);
	return peak_gain_dbi() + AntennaPattern::pattern_db(axis(), dir, pattern_n, uptilt());
}

double StationConfig::max_watts(int64_t group) const {
	return Regulations::max_watts(group, radio, AntennaPattern::dbi_to_dbd(peak_gain_dbi()) - feed_loss_db());
}

// Transmitter output after the legal cap, dBm. -INF if it may not transmit.
double StationConfig::tx_dbm(int64_t group) const { return prop::watts_to_dbm(minf(watts, max_watts(group))); }

// Allowed values, for settings read back from a file.
Dictionary StationConfig::limits() {
	Dictionary d;
	d["radio"] = range_of(0, Regulations::REPEATER);
	d["watts"] = range_of(0.1, 100);
	d["antenna"] = range_of(0, AntennaPattern::kTypes - 1);
	d["gain_dbi"] = range_of(-8, 12);
	d["ground_plane"] = range_of(0, 2);
	d["antenna_height_m"] = range_of(0.4, 61);
	d["tilt_deg"] = range_of(0, 30);
	d["heading_deg"] = range_of(0, 360);
	d["cable"] = range_of(0, Cable::kTypes - 1);
	d["cable_ft"] = range_of(0, 150);
	d["connectors"] = range_of(0, 10);
	d["surroundings"] = range_of(0, EnvSettings::BUILDING);
	d["clutter_db"] = range_of(0, 40);
	d["body_loss_db"] = range_of(0, 20);
	d["eye_height_m"] = range_of(0.5, 2.5);
	d["platform_m"] = range_of(0, 61);
	return d;
}

void StationConfig::_bind_methods() {
	BIND(StationConfig, Variant::STRING, label);
	BIND(StationConfig, Variant::COLOR, color);
	BIND(StationConfig, Variant::INT, radio);
	BIND(StationConfig, Variant::FLOAT, watts);
	BIND(StationConfig, Variant::INT, antenna);
	BIND(StationConfig, Variant::BOOL, gain_override);
	BIND(StationConfig, Variant::FLOAT, gain_dbi);
	BIND(StationConfig, Variant::INT, ground_plane);
	BIND(StationConfig, Variant::FLOAT, antenna_height_m);
	BIND(StationConfig, Variant::FLOAT, tilt_deg);
	BIND(StationConfig, Variant::FLOAT, heading_deg);
	BIND(StationConfig, Variant::INT, cable);
	BIND(StationConfig, Variant::FLOAT, cable_ft);
	BIND(StationConfig, Variant::INT, connectors);
	BIND(StationConfig, Variant::INT, surroundings);
	BIND(StationConfig, Variant::BOOL, clutter_override);
	BIND(StationConfig, Variant::FLOAT, clutter_db);
	BIND(StationConfig, Variant::FLOAT, body_loss_db);
	BIND(StationConfig, Variant::FLOAT, eye_height_m);
	BIND(StationConfig, Variant::BOOL, show_bubble);
	BIND(StationConfig, Variant::FLOAT, platform_m);
	BIND_AS(StationConfig, Variant::VECTOR2, position, PROPERTY_USAGE_NONE);
	BIND_AS(StationConfig, Variant::FLOAT, lift_m, PROPERTY_USAGE_NONE);
	BIND_AS(StationConfig, Variant::FLOAT, pattern_n, PROPERTY_USAGE_NONE);
	BIND_AS(StationConfig, Variant::INT, band, PROPERTY_USAGE_NONE);
	ClassDB::bind_method(D_METHOD("use_band", "to"), &StationConfig::use_band);
	ClassDB::bind_method(D_METHOD("copy"), &StationConfig::copy);
	ClassDB::bind_method(D_METHOD("apply_defaults", "kind"), &StationConfig::apply_defaults);
	ClassDB::bind_method(D_METHOD("lacks_plane"), &StationConfig::lacks_plane);
	ClassDB::bind_method(D_METHOD("peak_gain_dbi"), &StationConfig::peak_gain_dbi);
	ClassDB::bind_method(D_METHOD("uptilt"), &StationConfig::uptilt);
	ClassDB::bind_method(D_METHOD("feed_loss_db"), &StationConfig::feed_loss_db);
	ClassDB::bind_method(D_METHOD("is_repeater"), &StationConfig::is_repeater);
	ClassDB::bind_method(D_METHOD("body_loss"), &StationConfig::body_loss);
	ClassDB::bind_method(D_METHOD("has_outside_antenna"), &StationConfig::has_outside_antenna);
	ClassDB::bind_method(D_METHOD("antenna_agl"), &StationConfig::antenna_agl);
	ClassDB::bind_method(D_METHOD("facing"), &StationConfig::facing);
	ClassDB::bind_method(D_METHOD("axis"), &StationConfig::axis);
	ClassDB::bind_method(D_METHOD("solve_pattern"), &StationConfig::solve_pattern);
	ClassDB::bind_method(D_METHOD("max_watts", "group"), &StationConfig::max_watts);
	ClassDB::bind_method(D_METHOD("tx_dbm", "group"), &StationConfig::tx_dbm);
	STATIC(StationConfig, limits);
	STATIC(StationConfig, duplexer_db);
#ifdef RADIOPROP_TEST_API
	ClassDB::bind_method(D_METHOD("gain_toward", "flat_direction", "elevation"), &StationConfig::gain_toward);
#endif
}

// --- NTIA's terrain model ----------------------------------------------------
//
// Reference: G. Hufford, "The ITS Irregular Terrain Model, version 1.2.2: The
// Algorithm", NTIA.

extern "C" int ITM_P2P_TLS(double h_tx__meter, double h_rx__meter, double pfl[], int climate, double N_0, double f__mhz, int pol,
		double epsilon, double sigma, int mdvar, double time, double location, double situation, double *A__db, long *warnings);

// Basic transmission loss in dB. NaN if ITM reports an error. ITM return codes 0
// and 1 are "ok" and "ok, see warnings".
static double run_itm(const float *heights, int n, double step_m, double h_a, double h_b, int climate, double n0, double f_mhz, int pol,
		double epsilon, double sigma, int mdvar, double time, double location, double situation) {
	if (n < 3 || !(step_m > 0)) {
		return kNan;
	}
	// ITM's "PFL" layout: number of intervals, spacing in meters, heights.
	std::vector<double> pfl(n + 2);
	pfl[0] = n - 1;
	pfl[1] = step_m;
	for (int i = 0; i < n; i++) {
		pfl[i + 2] = heights[i];
	}
	double loss = 0;
	long warnings = 0;
	const int code = ITM_P2P_TLS(h_a, h_b, pfl.data(), climate, n0, f_mhz, pol, epsilon, sigma, mdvar, time, location, situation, &loss, &warnings);
	return code == 0 || code == 1 ? loss : kNan;
}

// Point-to-point mode, vertical polarization, in "broadcast" mode of variability:
// time, location and situation percentages are each applied separately, which is
// how the app presents them.
double ItmBridge::loss(const float *heights, int count, double step_m, double h_a, double h_b, double f_mhz, const EnvSettings &env, const Vector3 &percent) {
	// ITM accepts antenna heights from 0.5 to 3000 m.
	return run_itm(heights, count, step_m, clampd(h_a, 0.5, 3000.0), clampd(h_b, 0.5, 3000.0), (int)env.climate, env.refractivity, f_mhz, 1,
			env.permittivity, env.conductivity, 3, percent.x, percent.y, percent.z);
}

TypedArray<String> ItmBridge::climates() {
	return strings({ "Equatorial", "Continental subtropical", "Maritime subtropical", "Desert", "Continental temperate",
			"Maritime temperate, over land", "Maritime temperate, over sea" });
}

// Runs the point-to-point examples published in the NTIA repository (p2p.csv and
// pfls.csv). Returns [{"f_mhz", "km", "expected", "got"}], in dB.
TypedArray<Dictionary> ItmBridge::run_validation() {
	const PackedStringArray cases = FileAccess::get_file_as_string("res://data/itm_validation/p2p.txt").strip_edges().split("\n");
	const PackedStringArray profiles = FileAccess::get_file_as_string("res://data/itm_validation/pfls.txt").strip_edges().split("\n");
	TypedArray<Dictionary> out;
	for (int64_t i = 0; i < profiles.size() && i + 1 < cases.size(); i++) {
		const PackedFloat64Array c = cases[i + 1].split_floats(","); // row 0 is the header
		const PackedFloat64Array p = profiles[i].split_floats(",");
		if (c.size() < 13 || p.size() < 3) {
			continue;
		}
		std::vector<float> heights;
		for (int64_t k = 2; k < p.size() && k < (int64_t)p[0] + 3; k++) {
			heights.push_back((float)p[k]);
		}
		Dictionary d;
		d["f_mhz"] = c[5];
		d["km"] = p[0] * p[1] / 1000.0;
		d["expected"] = c[12];
		d["got"] = run_itm(heights.data(), (int)heights.size(), p[1], c[0], c[1], (int)c[7], c[4], c[5], (int)c[6], c[2], c[3], (int)c[11], c[8], c[9], c[10]);
		out.push_back(d);
	}
	return out;
}

void ItmBridge::_bind_methods() {
	STATIC(ItmBridge, climates);
	STATIC(ItmBridge, run_validation);
}
