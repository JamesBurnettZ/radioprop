// The elevation grid, the woods on it, and practice terrain.
#include "bind.hpp"

#include <godot_cpp/classes/fast_noise_lite.hpp>

#include <algorithm>

// --- TerrainData -------------------------------------------------------------

Ref<TerrainData> TerrainData::create(const PackedFloat32Array &p_heights, int64_t p_nx, int64_t p_nz, double p_cell_m) {
	if (p_nx < 2 || p_nz < 2 || !(p_cell_m > 0.0) || p_heights.size() != p_nx * p_nz) {
		UtilityFunctions::push_error("Bad terrain grid.");
		return Ref<TerrainData>();
	}
	Ref<TerrainData> t;
	t.instantiate();
	t->heights = p_heights;
	t->nx = p_nx;
	t->nz = p_nz;
	t->cell_m = p_cell_m;
	float lo = INFINITY, hi = -INFINITY;
	const float *from = p_heights.ptr();
	for (int64_t k = 0; k < p_heights.size(); k++) {
		lo = from[k] < lo ? from[k] : lo;
		hi = from[k] > hi ? from[k] : hi;
	}
	t->min_m = lo;
	t->max_m = hi;
	return t;
}

// A w x h block of samples taking every stride-th one from column i0, row j0,
// times scale. Samples past the edge repeat the edge. terrain.gd draws and
// collides with these, so they are always real samples, never blends.
PackedFloat32Array TerrainData::grid(int64_t i0, int64_t j0, int64_t w, int64_t h, int64_t stride, double scale) const {
	PackedFloat32Array out;
	if (w < 1 || h < 1 || stride < 1 || heights.is_empty()) {
		return out;
	}
	out.resize(w * h);
	float *to = out.ptrw();
	const float *from = heights.ptr();
	for (int64_t j = 0; j < h; j++) {
		const float *row = from + clampl(j0 + j * stride, 0, nz - 1) * nx;
		for (int64_t i = 0; i < w; i++) {
			to[j * w + i] = (float)(row[clampl(i0 + i * stride, 0, nx - 1)] * scale);
		}
	}
	return out;
}

// Where a ray first meets the ground, or Vector3(INF, INF, INF) if it misses the
// map. Steps half a grid square at a time, then narrows down the crossing.
Vector3 TerrainData::ray_hit(const Vector3 &from, const Vector3 &direction, double length) const {
	const Vector3 miss(INFINITY, INFINITY, INFINITY);
	const Vector3 d = direction.normalized();
	if (heights.is_empty() || d.is_zero_approx()) {
		return miss;
	}
	const Vector2 half = size_m() * (real_t)0.5;
	// Only the part of the ray inside the box that holds the land.
	double t0 = 0.0, t1 = length;
	const double lo[3] = { -half.x, min_m - 1.0, -half.y }, hi[3] = { half.x, max_m + 1.0, half.y };
	for (int axis = 0; axis < 3; axis++) {
		const double o = from[axis], v = d[axis];
		if (std::fabs(v) < 1e-12) {
			if (o < lo[axis] || o > hi[axis]) {
				return miss;
			}
			continue;
		}
		double a = (lo[axis] - o) / v, b = (hi[axis] - o) / v;
		if (a > b) {
			std::swap(a, b);
		}
		t0 = maxf(t0, a);
		t1 = minf(t1, b);
	}
	if (t0 > t1) {
		return miss;
	}
	const auto above = [&](double t) {
		const Vector3 p = from + d * (real_t)t;
		return p.y - get_height(p.x, p.z);
	};
	const double step = cell_m * 0.5;
	double before = t0;
	if (above(before) <= 0.0) {
		return from + d * (real_t)before;
	}
	for (double t = t0 + step;; t += step) {
		const double at = minf(t, t1);
		if (above(at) <= 0.0) {
			double a = before, b = at;
			for (int k = 0; k < 30; k++) {
				const double m = (a + b) * 0.5;
				(above(m) > 0.0 ? a : b) = m;
			}
			return from + d * (real_t)b;
		}
		if (at >= t1) {
			return miss;
		}
		before = at;
	}
}

bool TerrainData::contains(double x, double z) const {
	const Vector2 half = size_m() * (real_t)0.5;
	return std::fabs(x) <= half.x && std::fabs(z) <= half.y;
}

// Ground elevation (m) at a world position. Positions off the map use the nearest
// edge value.
//
// Each grid square is drawn and collided with as two flat triangles, split along
// the line from its north-east to its south-west corner (the split that Godot's
// Jolt height-map shape uses). Using the same triangles here means the number
// matches the surface people stand on. tests/run_tests.gd checks this.
double TerrainData::get_height(double x, double z) const {
	if (heights.is_empty()) {
		return 0.0;
	}
	const float *h = heights.ptr();
	const double gx = clampd(x / cell_m + (nx - 1) * 0.5, 0.0, (double)(nx - 1));
	const double gz = clampd(z / cell_m + (nz - 1) * 0.5, 0.0, (double)(nz - 1));
	const int64_t i = mini((int64_t)gx, nx - 2);
	const int64_t j = mini((int64_t)gz, nz - 2);
	const double u = gx - i; // 0 at the west side of the square, 1 at the east side
	const double v = gz - j; // 0 at the north side, 1 at the south side
	const float *row = h + j * nx + i;
	const double ne = row[1], sw = row[nx];
	if (u + v <= 1.0) {
		const double nw = row[0];
		return nw + (ne - nw) * u + (sw - nw) * v;
	}
	const double se = row[nx + 1];
	return se + (sw - se) * (1.0 - u) + (ne - se) * (1.0 - v);
}

// Evenly spaced ground elevations from a to b, both ends included. The spacing is
// at most max_step_m. Returns the spacing.
double TerrainData::profile(const Vector2 &a, const Vector2 &b, double max_step_m, std::vector<float> &out) const {
	const double length = a.distance_to(b);
	const int64_t intervals = maxi(1, (int64_t)std::ceil(length / max_step_m));
	out.resize(intervals + 1);
	for (int64_t k = 0; k <= intervals; k++) {
		const Vector2 p = a.lerp(b, (real_t)((double)k / intervals));
		out[k] = (float)get_height(p.x, p.y);
	}
	return length / intervals;
}

static PackedFloat32Array packed(const std::vector<float> &v) {
	PackedFloat32Array out;
	out.resize(v.size());
	if (!v.empty()) {
		memcpy(out.ptrw(), v.data(), v.size() * sizeof(float));
	}
	return out;
}

Dictionary TerrainData::sample_profile(const Vector2 &a, const Vector2 &b, double max_step_m) const {
	std::vector<float> h;
	Dictionary d;
	d["step_m"] = profile(a, b, max_step_m, h);
	d["heights"] = packed(h);
	return d;
}

// Latitude and longitude of a world position, for real terrain only, as
// Vector2(latitude, longitude) in degrees.
Vector2 TerrainData::to_lat_lon(double x, double z) const {
	double lat, lon;
	locate(geo["lat"], geo["lon"], x, z, lat, lon);
	return Vector2(lat, lon);
}

// The reverse: world x, z of a latitude and longitude. Starts at the center and
// keeps correcting by how far off locate() says it still is.
Vector2 TerrainData::from_lat_lon(double lat, double lon) const {
	constexpr double METERS_PER_DEGREE = 111320.0;
	const double lat0 = geo["lat"], lon0 = geo["lon"];
	Vector2 at;
	for (int k = 0; k < 12; k++) {
		double got_lat, got_lon;
		locate(lat0, lon0, at.x, at.y, got_lat, got_lon);
		at.x = (real_t)((double)at.x + (lon - got_lon) * METERS_PER_DEGREE * std::cos(radians(lat)));
		at.y = (real_t)((double)at.y - (lat - got_lat) * METERS_PER_DEGREE);
	}
	return at;
}

// Position x meters east and z meters south of a map center. Uses the WGS84
// ellipsoid's radii of curvature plus the bend of east-west lines away from a
// parallel, which is good to a few meters over a 72 km map.
void TerrainData::locate(double lat_deg, double lon_deg, double x, double z, double &out_lat, double &out_lon) {
	constexpr double E2 = 0.00669437999; // first eccentricity squared
	constexpr double A = 6378137.0;      // equatorial radius, m
	const double lat0 = radians(lat_deg);
	const double w0 = 1.0 - E2 * std::sin(lat0) * std::sin(lat0);
	const double north_radius = A * (1.0 - E2) / (w0 * std::sqrt(w0));
	const double east_radius = A / std::sqrt(w0);
	const double lat = lat0 - z / north_radius - x * x * std::tan(lat0) / (2.0 * north_radius * east_radius);
	const double lon = radians(lon_deg) + x / (east_radius * std::cos(lat));
	out_lat = lat * (180.0 / kPi);
	out_lon = lon * (180.0 / kPi);
}

// As [latitude, longitude] with full precision.
PackedFloat64Array TerrainData::offset_to_lat_lon(double lat_deg, double lon_deg, double x, double z) {
	double lat, lon;
	locate(lat_deg, lon_deg, x, z, lat, lon);
	PackedFloat64Array out;
	out.push_back(lat);
	out.push_back(lon);
	return out;
}

void TerrainData::_bind_methods() {
	BIND(TerrainData, Variant::PACKED_FLOAT32_ARRAY, heights);
	BIND(TerrainData, Variant::INT, nx);
	BIND(TerrainData, Variant::INT, nz);
	BIND(TerrainData, Variant::FLOAT, cell_m);
	BIND(TerrainData, Variant::FLOAT, min_m);
	BIND(TerrainData, Variant::FLOAT, max_m);
	BIND(TerrainData, Variant::STRING, title);
	BIND(TerrainData, Variant::DICTIONARY, geo);
	BIND(TerrainData, Variant::PACKED_BYTE_ARRAY, landcover);
	BIND(TerrainData, Variant::ARRAY, outlines);
	ClassDB::bind_method(D_METHOD("grid", "i0", "j0", "w", "h", "stride", "scale"), &TerrainData::grid);
	ClassDB::bind_method(D_METHOD("ray_hit", "from", "direction", "length"), &TerrainData::ray_hit);
	ClassDB::bind_method(D_METHOD("size_m"), &TerrainData::size_m);
	ClassDB::bind_method(D_METHOD("contains", "x", "z"), &TerrainData::contains);
	ClassDB::bind_method(D_METHOD("get_height", "x", "z"), &TerrainData::get_height);
	ClassDB::bind_method(D_METHOD("to_lat_lon", "x", "z"), &TerrainData::to_lat_lon);
	ClassDB::bind_method(D_METHOD("from_lat_lon", "lat", "lon"), &TerrainData::from_lat_lon);
	STATIC(TerrainData, offset_to_lat_lon, "lat_deg", "lon_deg", "x", "z");
#ifdef RADIOPROP_TEST_API
	STATIC(TerrainData, create, "heights", "nx", "nz", "cell_m");
	ClassDB::bind_method(D_METHOD("sample_profile", "a", "b", "max_step_m"), &TerrainData::sample_profile);
#endif
}

// --- Vegetation --------------------------------------------------------------
//
// Loss model: ITU-R P.833-10 (09/2021) section 2.1, equation (1):
//     Aev = Am * (1 - exp(-d * gamma / Am))
// d = meters of path inside the canopy, gamma = dB per meter for the first few
// meters, Am = the most the woods can ever add.
//
// gamma and Am for each preset:
// - Mixed woodland is P.833-10 Table 1 as published: 466.475 MHz, mixed
//   coniferous-deciduous forest near St. Petersburg, 0.12 dB/m and 18.0 dB.
//   (Figure 2, vertical polarization, also reads 0.12 dB/m at 462 MHz.)
// - Light foliage: P.833 says trees in leaf have about 20% more dB/m than leafless
//   ones, and reports a 2 dB seasonal change in Am at 900 MHz. So
//   0.12 / 1.2 = 0.10 dB/m and 18 - 2 = 16 dB.
// - Dense summer woodland: the same gamma with Am one standard deviation higher.
//   P.833 quotes 8.7 dB for the Mulhouse measurements: 18 + 8.7 = 26.7.
// Those hold near 466 MHz, and are used as they are from 400 MHz up. Table 1 also
// gives 0.04 dB/m and 9.4 dB for the same forest at 105.9 MHz (measured with
// horizontal polarization). For 2 meters, gamma and Am are read off a straight line
// between the two frequencies on logarithmic scales.

static const struct {
	const char *name;
	double gamma, am;
} kWoods[Vegetation::kPresets] = {
	{ "Bare (no trees)", 0.0, 0.0 },
	{ "Light foliage / leafless", 0.10, 16.0 },
	{ "Mixed woodland", 0.12, 18.0 },
	{ "Dense summer woodland", 0.12, 26.7 },
};

TypedArray<Dictionary> Vegetation::presets() {
	TypedArray<Dictionary> out;
	for (const auto &p : kWoods) {
		Dictionary d;
		d["name"] = String(p.name);
		out.push_back(d);
	}
	return out;
}

static void woods_at(double f_mhz, int64_t preset, double &gamma, double &am) {
	const auto &p = kWoods[clampl(preset, 0, Vegetation::kPresets - 1)];
	gamma = p.gamma;
	am = p.am;
	if (f_mhz < 400.0) {
		const double t = std::log(466.475 / maxf(f_mhz, 105.9)) / std::log(466.475 / 105.9);
		gamma *= std::pow(0.04 / 0.12, t);
		am *= std::pow(9.4 / 18.0, t);
	}
}

double Vegetation::p833_loss(double d_m, double gamma, double am) {
	if (am <= 0.0 || gamma <= 0.0 || d_m <= 0.0) {
		return 0.0;
	}
	return am * (1.0 - std::exp(-d_m * gamma / am));
}

// NLCD class codes (https://www.mrlc.gov/data/legends/) to Cover.
static uint8_t nlcd_to_cover(int code) {
	switch (code) {
		case 41: case 42: case 43: case 90:
			return Vegetation::WOODS;
		case 22: case 23:
			return Vegetation::SUBURBAN;
		case 24:
			return Vegetation::URBAN;
		case 11:
			return Vegetation::WATER;
	}
	return Vegetation::OPEN;
}

// Invents patches of woodland covering foliage_pct percent of the map.
Ref<Vegetation> Vegetation::procedural(const Ref<TerrainData> &terrain, double foliage_pct) {
	Ref<Vegetation> veg;
	ERR_FAIL_COND_V(terrain.is_null(), veg);
	veg.instantiate();
	const Vector2 size = terrain->size_m();
	// Squares of about 50 m or less: 512 a side, more on a big map.
	const double side = clampd(std::ceil(maxf(size.x, size.y) / 50.0), 512.0, 2048.0);
	veg->cell_m = maxf(size.x, size.y) / side;
	veg->nx = maxi(1, std::llround((double)size.x / veg->cell_m));
	veg->nz = maxi(1, std::llround((double)size.y / veg->cell_m));
	const int64_t count = veg->nx * veg->nz;
	veg->cover.resize(count);
	uint8_t *cover = veg->cover.ptrw();
	std::fill(cover, cover + count, (uint8_t)OPEN);
	if (foliage_pct <= 0.0) {
		return veg;
	}
	Ref<FastNoiseLite> noise;
	noise.instantiate();
	noise->set_seed(4021);
	noise->set_frequency(1.0 / 900.0); // patches a few hundred meters across
	noise->set_fractal_octaves(4);
	std::vector<float> values(count);
	for (int64_t j = 0; j < veg->nz; j++) {
		for (int64_t i = 0; i < veg->nx; i++) {
			values[j * veg->nx + i] = (float)noise->get_noise_2d(i * veg->cell_m, j * veg->cell_m);
		}
	}
	// Pick the cut-off that leaves exactly the requested share above it.
	std::vector<float> ranked = values;
	std::sort(ranked.begin(), ranked.end());
	const float cut = ranked[clampl((int64_t)(count * (1.0 - foliage_pct / 100.0)), 0, count - 1)];
	for (int64_t k = 0; k < count; k++) {
		if (values[k] >= cut) {
			cover[k] = WOODS;
		}
	}
	return veg;
}

// Uses a land cover raster that was loaded with the terrain.
Ref<Vegetation> Vegetation::surveyed(const Ref<TerrainData> &terrain) {
	Ref<Vegetation> veg;
	ERR_FAIL_COND_V(terrain.is_null() || terrain->landcover.size() != terrain->nx * terrain->nz, veg);
	veg.instantiate();
	veg->nx = terrain->nx;
	veg->nz = terrain->nz;
	veg->cell_m = terrain->cell_m;
	veg->from_survey = true;
	veg->cover.resize(terrain->landcover.size());
	const uint8_t *from = terrain->landcover.ptr();
	uint8_t *to = veg->cover.ptrw();
	for (int64_t k = 0; k < veg->cover.size(); k++) {
		to[k] = nlcd_to_cover(from[k]);
	}
	return veg;
}

int64_t Vegetation::cover_at(double x, double z) const {
	if (cover.is_empty()) {
		return OPEN;
	}
	const int64_t i = clampl((int64_t)(x / cell_m + nx * 0.5), 0, nx - 1);
	const int64_t j = clampl((int64_t)(z / cell_m + nz * 0.5), 0, nz - 1);
	return cover.ptr()[j * nx + i];
}

// Share (0..1) of the land within radius_m that is built up. The land cover map
// also marks paved country roads and single farms as "developed", so one square on
// its own does not make a town.
double Vegetation::built_up_share(double x, double z, double radius_m) const {
	const int64_t ci = (int64_t)(x / cell_m + nx * 0.5);
	const int64_t cj = (int64_t)(z / cell_m + nz * 0.5);
	const int64_t r = maxi(1, (int64_t)(radius_m / cell_m));
	const uint8_t *grid = cover.ptr();
	int64_t built = 0, all = 0;
	for (int64_t j = maxi(cj - r, 0); j <= mini(cj + r, nz - 1); j++) {
		for (int64_t i = maxi(ci - r, 0); i <= mini(ci + r, nx - 1); i++) {
			if ((i - ci) * (i - ci) + (j - cj) * (j - cj) <= r * r) {
				all++;
				const uint8_t kind = grid[j * nx + i];
				built += kind == SUBURBAN || kind == URBAN;
			}
		}
	}
	return (double)built / maxi(all, 1);
}

double Vegetation::percent_woods() const { return cover.is_empty() ? 0.0 : 100.0 * cover.count(WOODS) / cover.size(); }

// Extra loss from trees along a path.
//
// Adds up the path length where the straight line runs below the tree tops, then
// takes the smaller of going THROUGH the trees (P.833) and going OVER them (one
// knife edge at tree-top height, ITU-R P.526, counting only what the trees add
// beyond the terrain, which is already in the path loss). P.833 tends to
// overestimate on its own because it ignores the way over the top.
// stand: 0..1, how much of the mapped woodland is really filled with trees.
double Vegetation::path_loss(const Vector2 &a, const Vector2 &b, const float *heights, int count, double step_m, double h_a, double h_b,
		double f_mhz, double terrain_v, int64_t preset, double stand, double &out_length) const {
	out_length = 0.0;
	double gamma, am;
	woods_at(f_mhz, preset, gamma, am);
	if (gamma <= 0.0 || stand <= 0.0 || cover.is_empty()) {
		return 0.0;
	}
	const uint8_t *grid = cover.ptr();
	const int last = count - 1;
	const double total = last * step_m;
	const double y_a = heights[0] + h_a;
	const double slope = (heights[last] + h_b - y_a) / total;
	const double two_re = 2.0 * prop::kEffectiveRadius;
	const double r_mid = prop::fresnel_radius(total * 0.5, total * 0.5, f_mhz);
	const double k = r_mid * r_mid / (total * total * 0.25);
	const double gx = a.x / cell_m + nx * 0.5;
	const double gz = a.y / cell_m + nz * 0.5;
	const double dx = ((double)b.x - (double)a.x) / cell_m / last;
	const double dz = ((double)b.y - (double)a.y) / cell_m / last;

	double length = 0.0;
	double lowest = kInf; // clearance over the tree tops, in Fresnel radii
	for (int i = 0; i <= last; i++) {
		const int64_t ci = clampl((int64_t)(gx + dx * i), 0, nx - 1);
		const int64_t cj = clampl((int64_t)(gz + dz * i), 0, nz - 1);
		if (grid[cj * nx + ci] != WOODS) {
			continue;
		}
		const double d1 = i * step_m;
		const double d2 = total - d1;
		const double over_ground = y_a + slope * d1 - heights[i] - d1 * d2 / two_re;
		const bool inner = i > 0 && i < last;
		// Below 0 the line is inside a hill, which the terrain model covers.
		if (over_ground < kCanopy && over_ground >= 0.0) {
			length += inner ? step_m : step_m * 0.5;
		}
		if (inner) {
			lowest = minf(lowest, (over_ground - kCanopy) / std::sqrt(k * d1 * d2));
		}
	}
	length *= stand;
	if (length <= 0.0) {
		return 0.0;
	}
	double through = p833_loss(length, gamma, am);
	if (lowest < kInf) {
		const double over = prop::knife_edge_loss(-std::sqrt(2.0) * lowest) - prop::knife_edge_loss(terrain_v);
		through = minf(through, maxf(over, 0.0));
	}
	out_length = length;
	return through;
}

Dictionary Vegetation::path_loss_bind(const Vector2 &a, const Vector2 &b, const PackedFloat32Array &heights, double step_m, double h_a,
		double h_b, double f_mhz, double terrain_v, int64_t preset, double stand) const {
	double length = 0.0;
	Dictionary d;
	d["loss"] = path_loss(a, b, heights.ptr(), (int)heights.size(), step_m, h_a, h_b, f_mhz, terrain_v, preset, stand, length);
	d["length_m"] = length;
	return d;
}

void Vegetation::_bind_methods() {
	BIND_ENUM_CONSTANT(OPEN);
	BIND_ENUM_CONSTANT(WOODS);
	BIND_ENUM_CONSTANT(SUBURBAN);
	BIND_ENUM_CONSTANT(URBAN);
	BIND_ENUM_CONSTANT(WATER);
	BIND(Vegetation, Variant::PACKED_BYTE_ARRAY, cover);
	BIND(Vegetation, Variant::INT, nx);
	BIND(Vegetation, Variant::INT, nz);
	BIND(Vegetation, Variant::BOOL, from_survey);
	ClassDB::bind_method(D_METHOD("cover_at", "x", "z"), &Vegetation::cover_at);
	ClassDB::bind_method(D_METHOD("percent_woods"), &Vegetation::percent_woods);
	STATIC(Vegetation, procedural, "terrain", "foliage_pct");
	STATIC(Vegetation, surveyed, "terrain");
	STATIC(Vegetation, presets);
	STATIC(Vegetation, canopy_height_m);
#ifdef RADIOPROP_TEST_API
	STATIC(Vegetation, p833_loss, "d_m", "gamma", "am");
	ClassDB::bind_method(D_METHOD("path_loss", "a", "b", "heights", "step_m", "h_a", "h_b", "f_mhz", "terrain_v", "preset", "stand"), &Vegetation::path_loss_bind);
#endif
}

// --- Practice terrain --------------------------------------------------------
//
// The same seed, size and relief always produce the same land.

constexpr int kSamples = 513; // grid samples along each side

Ref<TerrainData> TerrainGenerator::flat(double size_m) {
	PackedFloat32Array h;
	h.resize(kSamples * kSamples);
	h.fill(0.0);
	Ref<TerrainData> t = TerrainData::create(h, kSamples, kSamples, size_m / (kSamples - 1));
	if (t.is_valid()) {
		t->title = "Flat";
	}
	return t;
}

// Ridges and valleys built from layered noise, then stretched so that (highest
// point - lowest point) equals relief_m exactly.
Ref<TerrainData> TerrainGenerator::mountainous(double size_m, int64_t terrain_seed, double relief_m) {
	constexpr double VALLEY_FLOOR = 200.0; // elevation of the lowest point
	relief_m = clampd(relief_m, 1.0, kMaxRelief);

	// Long ridge lines. Frequencies are in cycles per meter, so hills keep a
	// realistic size (a few km across) whatever the size of the map.
	Ref<FastNoiseLite> ridges;
	ridges.instantiate();
	ridges->set_seed((int32_t)terrain_seed);
	ridges->set_noise_type(FastNoiseLite::TYPE_SIMPLEX_SMOOTH);
	ridges->set_frequency(1.0 / 7000.0);
	ridges->set_fractal_type(FastNoiseLite::FRACTAL_RIDGED);
	ridges->set_fractal_octaves(5);
	ridges->set_fractal_gain(0.42);

	// Broad swells that make some areas high country and others lowland.
	Ref<FastNoiseLite> swells;
	swells.instantiate();
	swells->set_seed((int32_t)(terrain_seed + 1));
	swells->set_noise_type(FastNoiseLite::TYPE_SIMPLEX_SMOOTH);
	swells->set_frequency(1.0 / 11000.0);
	swells->set_fractal_octaves(3);

	const double cell = size_m / (kSamples - 1);
	PackedFloat32Array heights;
	heights.resize(kSamples * kSamples);
	float *h = heights.ptrw();
	double lo = kInf, hi = -kInf;
	for (int j = 0; j < kSamples; j++) {
		const double z = (j - (kSamples - 1) * 0.5) * cell;
		for (int i = 0; i < kSamples; i++) {
			const double x = (i - (kSamples - 1) * 0.5) * cell;
			const double r = ridges->get_noise_2d(x, z) * 0.5 + 0.5; // about 0..1
			const double s = swells->get_noise_2d(x, z) * 0.5 + 0.5;
			const double value = r * (0.35 + 0.65 * s) + 0.5 * s;
			h[j * kSamples + i] = (float)value;
			lo = minf(lo, value);
			hi = maxf(hi, value);
		}
	}
	for (int k = 0; k < kSamples * kSamples; k++) {
		// The clamp guards against 32-bit rounding in the stored array.
		const double unit = clampd((h[k] - lo) / (hi - lo), 0.0, 1.0);
		// The power widens valley floors and sharpens the high ground.
		h[k] = (float)(VALLEY_FLOOR + relief_m * std::pow(unit, 1.35));
	}
	Ref<TerrainData> t = TerrainData::create(heights, kSamples, kSamples, cell);
	if (t.is_valid()) {
		t->title = vformat("Mountainous (seed %d)", terrain_seed);
	}
	return t;
}

void TerrainGenerator::_bind_methods() {
	STATIC(TerrainGenerator, flat, "size_m");
	STATIC(TerrainGenerator, mountainous, "size_m", "terrain_seed", "relief_m");
	STATIC(TerrainGenerator, max_relief_m);
}
