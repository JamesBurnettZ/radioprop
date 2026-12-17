// Links between stations, the coverage map and the RF bubbles.
#include "bind.hpp"

#include <godot_cpp/classes/worker_thread_pool.hpp>

#include <algorithm>
#include <cstring>

static PackedFloat32Array packed(const float *from, size_t count) {
	PackedFloat32Array out;
	out.resize(count);
	if (count > 0) {
		memcpy(out.ptrw(), from, count * sizeof(float));
	}
	return out;
}

// --- LinkBudget --------------------------------------------------------------

constexpr double kTownRadius = 300.0; // how far around an antenna to look for buildings

Ref<LinkBudget> LinkBudget::create(const Ref<TerrainData> &p_terrain, const Ref<Vegetation> &p_veg, const Ref<EnvSettings> &p_env) {
	Ref<LinkBudget> b;
	ERR_FAIL_COND_V(p_terrain.is_null() || p_veg.is_null() || p_env.is_null(), b);
	b.instantiate();
	b->terrain = p_terrain;
	b->veg = p_veg;
	b->env = p_env->copy();
	b->f_mhz = b->env->f_mhz();
	b->group = b->env->group();
	b->duplex = b->env->through_repeater();
	b->sensitivity = b->env->effective_sensitivity();
	b->short_margin = b->confidence_margin();
	return b;
}

// The short-path model has no statistics of its own. To honour the confidence
// setting, it borrows the extra loss ITM adds over its own median on a gently
// rolling path (about 30 m between hill and dip).
double LinkBudget::confidence_margin() const {
	float h[101];
	for (int i = 0; i < 101; i++) {
		h[i] = (float)(15.0 + 15.0 * std::sin(i * 0.5));
	}
	return ItmBridge::loss(h, 101, 50.0, 1.5, 1.5, f_mhz, **env, env->percent) - ItmBridge::loss(h, 101, 50.0, 1.5, 1.5, f_mhz, **env, Vector3(50, 50, 50));
}

// Everything about the path between two antennas that does not depend on the
// radios. h_a, h_b: antenna heights above ground. max_points limits the detail.
void LinkBudget::path(const Vector2 &a, Vector2 b, double h_a, double h_b, int64_t max_points, PathResult &r) const {
	const double apart = a.distance_to(b);
	const double d = maxf(apart, 1.0);
	if (apart < 1.0) {
		b = a + Vector2(1, 0);
	}
	const double detail = (double)clampl((int64_t)std::ceil(d / terrain->cell_m), 16, max_points);
	const double step = terrain->profile(a, b, maxf(d / detail, 0.01), r.heights);
	const float *heights = r.heights.data();
	const int count = (int)r.heights.size();
	const Sight los = LineOfSight::look(heights, count, step, h_a, h_b, f_mhz);

	// Straight-line distance, which matters when one end is far above the other.
	const double rise = heights[count - 1] + h_b - heights[0] - h_a;
	const double free_space = prop::free_space_loss(std::sqrt(d * d + rise * rise), f_mhz);
	const double weight = prop::itm_weight(d);
	double basic = 0.0;
	if (weight < 1.0) {
		// Short path: ground reflection, or diffraction over a hill if that is worse.
		const double over_hill = los.status == LineOfSight::BLOCKED ? free_space + prop::knife_edge_loss(los.v) : 0.0;
		const double near = maxf(prop::two_ray_loss(d, h_a, h_b, f_mhz), over_hill);
		basic += (1.0 - weight) * (maxf(near, free_space) + short_margin);
	}
	if (weight > 0.0) {
		double itm = ItmBridge::loss(heights, count, step, h_a, h_b, f_mhz, **env, env->percent);
		if (std::isnan(itm)) { // ITM refused this geometry: fall back to one sharp hilltop
			itm = free_space + prop::knife_edge_loss(los.v) + short_margin;
		}
		basic += weight * itm;
	}
	r.vegetation = veg->path_loss(a, b, heights, count, step, h_a, h_b, f_mhz, los.v, env->vegetation, env->stand(), r.vegetation_m);
	r.distance_m = d;
	r.step_m = step;
	r.los = los;
	r.free_space = free_space;
	r.basic_loss = basic;
}

static Dictionary describe(const PathResult &r) {
	Dictionary d;
	d["distance_m"] = r.distance_m;
	d["heights"] = packed(r.heights.data(), r.heights.size());
	d["step_m"] = r.step_m;
	d["los"] = r.los.to_dictionary();
	d["free_space"] = r.free_space;
	d["basic_loss"] = r.basic_loss;
	d["vegetation"] = r.vegetation;
	d["vegetation_m"] = r.vegetation_m;
	return d;
}

Dictionary LinkBudget::path_bind(const Vector2 &a, const Vector2 &b, double h_a, double h_b, int64_t max_points) const {
	PathResult r;
	path(a, b, h_a, h_b, max_points, r);
	return describe(r);
}

// Loss from surroundings for the whole path (dB). The published street-level
// correction describes a path, not an end, so when both ends are in town the larger
// one is used once. Vehicle and building losses apply at each end.
double LinkBudget::clutter(const StationConfig &a, const StationConfig &b, double d_m) const {
	double street = 0.0, enclosed = 0.0;
	for (const StationConfig *s : { &a, &b }) {
		if (s->clutter_override) {
			enclosed += s->clutter_db;
			continue;
		}
		const int64_t kind = surroundings_of(*s);
		double loss = EnvSettings::street_loss_db(kind, s->antenna_agl(), f_mhz, d_m / 1000.0);
		// The published loss is for a whole town. Where the land cover map chose the
		// surroundings, count only as much as there is town around.
		if (loss > 0.0 && s->surroundings == EnvSettings::AREA && mapped_town(*s)) {
			loss *= veg->built_up_share(s->position.x, s->position.y, kTownRadius);
		}
		street = maxf(street, loss);
		enclosed += env->enclosure_loss_db(kind);
	}
	return street + enclosed;
}

bool LinkBudget::mapped_town(const StationConfig &s) const {
	if (!veg->from_survey) {
		return false;
	}
	const int64_t kind = veg->cover_at(s.position.x, s.position.y);
	return kind == Vegetation::SUBURBAN || kind == Vegetation::URBAN;
}

int64_t LinkBudget::surroundings_of(const StationConfig &s) const {
	if (s.surroundings != EnvSettings::AREA) {
		return s.surroundings;
	}
	if (mapped_town(s)) { // real land cover knows where the towns are
		return veg->cover_at(s.position.x, s.position.y) == Vegetation::URBAN ? EnvSettings::URBAN : EnvSettings::SUBURBAN;
	}
	return env->area;
}

static String verdict(double margin) {
	return margin >= EnvSettings::kUsable ? "Good" : (margin >= EnvSettings::kMarginal ? "Marginal" : "No contact");
}

// A link is as good as its weaker direction, but say so if one direction works.
static String link_verdict(const Dictionary &r) {
	if ((double)r["margin"] < EnvSettings::kMarginal) {
		if ((double)r["margin_ab"] >= EnvSettings::kMarginal) {
			return vformat("Only %s to %s", r["a"], r["b"]);
		}
		if ((double)r["margin_ba"] >= EnvSettings::kMarginal) {
			return vformat("Only %s to %s", r["b"], r["a"]);
		}
	}
	return verdict(r["margin"]);
}

// The biggest thing hurting the link beyond plain distance.
static const char *dominant_loss(const PathResult &r, double clutter_db, double feed_db) {
	const struct {
		const char *name;
		double loss;
	} causes[] = {
		{ r.los.status == LineOfSight::BLOCKED ? "Hills in the way" : "Low antennas", r.basic_loss - r.free_space },
		{ "Trees", r.vegetation },
		{ "Buildings or vehicle", clutter_db },
		{ "Cable and connectors", feed_db },
	};
	const char *worst = "Distance";
	double most = 6.0; // below this, distance alone explains it
	for (const auto &c : causes) {
		if (c.loss > most) {
			most = c.loss;
			worst = c.name;
		}
	}
	return worst;
}

// Signal in both directions between two stations, with a full breakdown.
Dictionary LinkBudget::link(const Ref<StationConfig> &p_a, const Ref<StationConfig> &p_b, int64_t max_points) const {
	ERR_FAIL_COND_V(p_a.is_null() || p_b.is_null(), Dictionary());
	const StationConfig &a = **p_a, &b = **p_b;
	PathResult r;
	path(a.position, b.position, a.antenna_agl(), b.antenna_agl(), max_points, r);
	const Vector2 flat = (b.position - a.position).normalized();
	const double gain_a = a.gain_toward(flat, r.los.angle_a);
	const double gain_b = b.gain_toward(-flat, r.los.angle_b);
	const double clutter_db = clutter(a, b, r.distance_m);
	const double extra = r.vegetation + clutter_db;
	const double feed_a = a.feed_loss_db(), feed_b = b.feed_loss_db();
	const double body_a = a.body_loss(), body_b = b.body_loss();
	const double tx_a = a.tx_dbm(group), tx_b = b.tx_dbm(group);
	const double at_b = prop::received(prop::eirp(tx_a, gain_a, feed_a, body_a), r.basic_loss, extra, gain_b, feed_b, body_b);
	const double at_a = prop::received(prop::eirp(tx_b, gain_b, feed_b, body_b), r.basic_loss, extra, gain_a, feed_a, body_a);
	Dictionary d = describe(r);
	d["a"] = a.label;
	d["b"] = b.label;
	d["pos_a"] = a.position;
	d["pos_b"] = b.position;
	d["h_a"] = a.antenna_agl();
	d["h_b"] = b.antenna_agl();
	d["gain_a"] = gain_a;
	d["gain_b"] = gain_b;
	d["tx_a"] = tx_a;
	d["tx_b"] = tx_b;
	d["feed"] = feed_a + feed_b;
	d["body"] = body_a + body_b;
	d["clutter"] = clutter_db;
	d["dbm_at_b"] = at_b;
	d["dbm_at_a"] = at_a;
	d["margin_ab"] = at_b - sensitivity;
	d["margin_ba"] = at_a - sensitivity;
	d["margin"] = minf(at_b - sensitivity, at_a - sensitivity);
	d["verdict"] = link_verdict(d);
	d["cause"] = String(dominant_loss(r, clutter_db, feed_a + feed_b));
	return d;
}

// Every link worth showing. On a plain channel: each pair of people. On a repeater
// channel: each pair talking through the best repeater, then each person's own link
// to each repeater. first_only: only links of stations[0].
TypedArray<Dictionary> LinkBudget::network(const TypedArray<StationConfig> &stations, int64_t max_points, bool first_only) const {
	TypedArray<Dictionary> found;
	std::vector<Ref<StationConfig>> people, repeaters;
	for (int64_t k = 0; k < stations.size(); k++) {
		const Ref<StationConfig> s = stations[k];
		ERR_FAIL_COND_V(s.is_null(), found);
		(s->is_repeater() ? repeaters : people).push_back(s);
	}
	if (stations.is_empty()) {
		return found;
	}
	const Ref<StationConfig> first = stations[0];
	if (first_only && first->is_repeater()) {
		// Looking out from a repeater: what it hears from each person.
		for (const auto &p : people) {
			if (duplex) {
				found.push_back(link(first, p, max_points));
			}
		}
		return found;
	}
	std::vector<std::vector<Dictionary>> hops(people.size()); // each person's links to each repeater
	if (duplex) {
		for (size_t i = 0; i < people.size(); i++) {
			for (const auto &r : repeaters) {
				hops[i].push_back(link(people[i], r, max_points));
			}
		}
	}
	const size_t shown = first_only ? std::min<size_t>(people.size(), 1) : people.size();
	for (size_t i = 0; i < shown; i++) {
		for (size_t j = i + 1; j < people.size(); j++) {
			const Dictionary direct = link(people[i], people[j], max_points);
			found.push_back(duplex ? through_repeater(direct, hops[i], hops[j]) : direct);
		}
	}
	for (size_t i = 0; i < shown; i++) {
		for (const Dictionary &hop : hops[i]) {
			found.push_back(hop);
		}
	}
	return found;
}

// A to B by way of a repeater: each direction is only as good as its weaker hop.
// Distance and path stay those of the direct line. "direct" keeps the result the
// pair would get on the same channel without a repeater.
Dictionary LinkBudget::through_repeater(const Dictionary &direct, const std::vector<Dictionary> &legs_a, const std::vector<Dictionary> &legs_b) {
	Dictionary r = direct.duplicate();
	r["direct"] = direct;
	r["via"] = "";
	for (const char *key : { "dbm_at_a", "dbm_at_b", "margin_ab", "margin_ba", "margin" }) {
		r[key] = -kInf;
	}
	r["cause"] = "No repeater";
	double best = -kInf;
	bool any = false;
	for (size_t k = 0; k < legs_a.size(); k++) {
		const Dictionary &a = legs_a[k]; // person to repeater is "ab"
		const Dictionary &b = legs_b[k];
		const double there = minf(a["margin_ab"], b["margin_ba"]);
		const double back = minf(b["margin_ab"], a["margin_ba"]);
		if (any && minf(there, back) <= best) {
			continue;
		}
		any = true;
		best = minf(there, back);
		r["via"] = a["b"];
		r["dbm_at_b"] = b["dbm_at_a"];
		r["dbm_at_a"] = a["dbm_at_a"];
		r["margin_ab"] = there;
		r["margin_ba"] = back;
		r["margin"] = best;
		r["cause"] = vformat("Weak hop: %s - %s", (double)a["margin"] < (double)b["margin"] ? a["a"] : b["a"], a["b"]);
	}
	r["verdict"] = link_verdict(r);
	return r;
}

// Color for a link margin. Same tiers as the coverage map.
Color LinkBudget::tier_color(double margin) {
	if (margin >= EnvSettings::kStrong) {
		return Color(0.18, 0.80, 0.44);
	}
	if (margin >= EnvSettings::kUsable) {
		return Color(0.95, 0.85, 0.25);
	}
	if (margin >= EnvSettings::kMarginal) {
		return Color(0.95, 0.50, 0.15);
	}
	return Color(0.85, 0.22, 0.25);
}

// Signal (dBm) from tx at a receiver placed on the map, for the coverage grid.
float LinkBudget::coverage_point(const StationConfig &tx, const StationConfig &here, int64_t max_points, PathResult &r, int &out_status) const {
	path(tx.position, here.position, tx.antenna_agl(), here.antenna_agl(), max_points, r);
	const Vector2 flat = (here.position - tx.position).normalized();
	out_status = r.los.status;
	return (float)prop::received(
			prop::eirp(tx.tx_dbm(group), tx.gain_toward(flat, r.los.angle_a), tx.feed_loss_db(), tx.body_loss()),
			r.basic_loss, r.vegetation + clutter(tx, here, r.distance_m),
			here.gain_toward(-flat, r.los.angle_b), here.feed_loss_db(), here.body_loss());
}

void LinkBudget::_bind_methods() {
	STATIC(LinkBudget, create, "terrain", "veg", "env");
	STATIC(LinkBudget, tier_color, "margin");
	ClassDB::bind_method(D_METHOD("get_veg"), &LinkBudget::get_veg);
	ClassDB::bind_method(D_METHOD("get_env"), &LinkBudget::get_env);
	ClassDB::bind_method(D_METHOD("get_f_mhz"), &LinkBudget::get_f_mhz);
	ClassDB::bind_method(D_METHOD("get_group"), &LinkBudget::get_group);
	ClassDB::bind_method(D_METHOD("get_sensitivity"), &LinkBudget::get_sensitivity);
	ClassDB::bind_method(D_METHOD("get_duplex"), &LinkBudget::get_duplex);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "veg", PROPERTY_HINT_RESOURCE_TYPE, "Vegetation", PROPERTY_USAGE_NONE, "Vegetation"), "", "get_veg");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "env", PROPERTY_HINT_RESOURCE_TYPE, "EnvSettings", PROPERTY_USAGE_NONE, "EnvSettings"), "", "get_env");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "f_mhz"), "", "get_f_mhz");
	ADD_PROPERTY(PropertyInfo(Variant::INT, "group"), "", "get_group");
	ADD_PROPERTY(PropertyInfo(Variant::FLOAT, "sensitivity"), "", "get_sensitivity");
	ADD_PROPERTY(PropertyInfo(Variant::BOOL, "duplex"), "", "get_duplex");
	ClassDB::bind_method(D_METHOD("network", "stations", "max_points", "first_only"), &LinkBudget::network, DEFVAL(1500), DEFVAL(false));
#ifdef RADIOPROP_TEST_API
	ClassDB::bind_method(D_METHOD("link", "a", "b", "max_points"), &LinkBudget::link, DEFVAL(1500));
	ClassDB::bind_method(D_METHOD("path", "a", "b", "h_a", "h_b", "max_points"), &LinkBudget::path_bind);
	ClassDB::bind_method(D_METHOD("clutter", "a", "b", "d_m"), &LinkBudget::clutter_bind);
	ClassDB::bind_method(D_METHOD("surroundings_of", "station"), &LinkBudget::surroundings_of_bind);
#endif
}

// --- CoverageJob -------------------------------------------------------------

void CoverageJob::begin(int64_t pieces, const char *what) {
	total = pieces;
	sources.clear();
	for (int64_t k = 0; k < stations.size(); k++) {
		sources.push_back(stations[k]);
	}
	if (total > 0) {
		task = WorkerThreadPool::get_singleton()->add_native_group_task(&CoverageJob::run, this, (int)total, -1, false, what);
	}
}

// Runs on a worker thread. Each call writes only its own slot.
void CoverageJob::run(void *self, uint32_t index) {
	CoverageJob *job = static_cast<CoverageJob *>(self);
	if (!job->cancelled) {
		job->work(index);
	}
}

double CoverageJob::progress() const {
	return task == -1 ? 1.0 : (double)WorkerThreadPool::get_singleton()->get_group_processed_element_count(task) / total;
}

bool CoverageJob::done() const { return task == -1 || WorkerThreadPool::get_singleton()->is_group_task_completed(task); }

void CoverageJob::wait() {
	if (task != -1) {
		WorkerThreadPool::get_singleton()->wait_for_group_task_completion(task);
		task = -1;
	}
}

void CoverageJob::cancel() {
	cancelled = true;
	wait();
}

CoverageJob::~CoverageJob() {}

void CoverageJob::_bind_methods() {
	ClassDB::bind_method(D_METHOD("progress"), &CoverageJob::progress);
	ClassDB::bind_method(D_METHOD("done"), &CoverageJob::done);
	ClassDB::bind_method(D_METHOD("cancel"), &CoverageJob::cancel);
	ClassDB::bind_method(D_METHOD("get_budget"), &CoverageJob::get_budget);
	ClassDB::bind_method(D_METHOD("get_stations"), &CoverageJob::get_stations);
	ClassDB::bind_method(D_METHOD("get_receiver"), &CoverageJob::get_receiver);
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "budget", PROPERTY_HINT_RESOURCE_TYPE, "LinkBudget", PROPERTY_USAGE_NONE, "LinkBudget"), "", "get_budget");
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "stations", PROPERTY_HINT_ARRAY_TYPE, "StationConfig", PROPERTY_USAGE_NONE), "", "get_stations");
	ADD_PROPERTY(PropertyInfo(Variant::OBJECT, "receiver", PROPERTY_HINT_RESOURCE_TYPE, "StationConfig", PROPERTY_USAGE_NONE, "StationConfig"), "", "get_receiver");
}

// --- Heatmap -----------------------------------------------------------------
//
// The signal from every transmitter at every square of a coverage grid.

void Heatmap::start(const Ref<LinkBudget> &p_budget, const TypedArray<StationConfig> &p_stations, const Ref<StationConfig> &p_receiver, const Rect2 &p_area, int64_t grid) {
	ERR_FAIL_COND(task != -1 || p_budget.is_null() || p_receiver.is_null() || grid < 1);
	budget = p_budget;
	stations = p_stations;
	receiver = p_receiver;
	area = p_area;
	const double cell = maxf(area.size.x, area.size.y) / grid;
	columns = maxi(1, std::llround(area.size.x / cell));
	rows = maxi(1, std::llround(area.size.y / cell));
	raw_dbm.assign(stations.size() * rows * columns, -300.0f);
	raw_status.assign(stations.size() * rows * columns, 0);
	begin(stations.size() * rows, "Coverage map");
}

Vector2 Heatmap::square_center(int64_t column, int64_t row) const {
	return area.position + Vector2((column + 0.5) / columns, (row + 0.5) / rows) * area.size;
}

void Heatmap::work(uint32_t index) {
	const StationConfig &station = **sources[index / rows];
	const int64_t row = index % rows;
	const Ref<StationConfig> here = receiver->copy();
	PathResult scratch;
	for (int64_t x = 0; x < columns; x++) {
		here->position = square_center(x, row);
		int sight = 0;
		const float signal = budget->coverage_point(station, **here, kProfilePoints, scratch, sight);
		raw_dbm[index * columns + x] = (float)maxf(signal, -300.0);
		raw_status[index * columns + x] = (uint8_t)sight;
	}
}

// Collects the results into one grid per transmitter. Call once, after done().
void Heatmap::finish() {
	wait();
	if (cancelled) {
		return;
	}
	const size_t squares = rows * columns;
	for (int64_t s = 0; s < stations.size(); s++) {
		dbm.push_back(packed(raw_dbm.data() + s * squares, squares));
		PackedByteArray sight;
		sight.resize(squares);
		memcpy(sight.ptrw(), raw_status.data() + s * squares, squares);
		status.push_back(sight);
		names.push_back(vformat("From %s", sources[s]->label));
	}
	raw_dbm = std::vector<float>();
	raw_status = std::vector<uint8_t>();
}

// On a repeater channel only repeaters are measured, because theirs is the only
// signal anyone hears. This adds a layer for each person: the coverage of every
// repeater they can reach, or nothing. "Into" layers show where the typical radio
// could reach the repeater from. The path is the same both ways, so that differs
// only by the two transmitter powers.
void Heatmap::add_people(const TypedArray<StationConfig> &everyone, const TypedArray<Dictionary> &links) {
	const auto source_of = [&](const String &label) {
		for (int64_t k = stations.size() - 1; k >= 0; k--) {
			if (sources[k]->label == label) {
				return k;
			}
		}
		return (int64_t)-1;
	};
	const int64_t squares = columns * rows;
	TypedArray<PackedFloat32Array> new_dbm;
	TypedArray<PackedByteArray> new_status;
	names.clear();
	for (int64_t e = 0; e < everyone.size(); e++) {
		const Ref<StationConfig> s = everyone[e];
		if (s->is_repeater()) {
			const int64_t from = source_of(s->label);
			ERR_FAIL_COND(from < 0);
			names.push_back(vformat("From %s", s->label));
			new_dbm.push_back(dbm[from]);
			new_status.push_back(status[from]);
			continue;
		}
		names.push_back(vformat("From %s (repeated)", s->label));
		PackedFloat32Array level;
		level.resize(squares);
		level.fill(-300.0);
		PackedByteArray sight;
		sight.resize(squares);
		sight.fill(LineOfSight::BLOCKED);
		float *l = level.ptrw();
		uint8_t *g = sight.ptrw();
		for (int64_t n = 0; n < links.size(); n++) {
			const Dictionary link = links[n];
			const int64_t from = source_of(link["b"]);
			if (from < 0 || String(link["a"]) != s->label || (double)link["margin_ab"] < EnvSettings::kMarginal) {
				continue;
			}
			const PackedFloat32Array other = dbm[from];
			const PackedByteArray other_sight = status[from];
			const float *o = other.ptr();
			const uint8_t *os = other_sight.ptr();
			for (int64_t k = 0; k < squares; k++) {
				if (o[k] > l[k]) {
					l[k] = o[k];
					g[k] = os[k];
				}
			}
		}
		new_dbm.push_back(level);
		new_status.push_back(sight);
	}
	for (int64_t k = 0; k < stations.size(); k++) {
		const double shift = receiver->tx_dbm(budget->group) - sources[k]->tx_dbm(budget->group);
		PackedFloat32Array level = dbm[k];
		float *l = level.ptrw();
		for (int64_t q = 0; q < level.size(); q++) {
			l[q] = (float)(l[q] + shift);
		}
		new_dbm.push_back(level);
		new_status.push_back(status[k]);
		names.push_back(vformat("Into %s, from a %s", sources[k]->label, String(Regulations::radio_name(receiver->radio)).to_lower()));
	}
	stations = everyone;
	sources.clear();
	for (int64_t k = 0; k < everyone.size(); k++) {
		sources.push_back(everyone[k]);
	}
	dbm = new_dbm;
	status = new_status;
}

// Share of the map (percent) where the margin reaches a given level.
double Heatmap::percent_covered(int64_t station, double min_margin) const {
	ERR_FAIL_INDEX_V(station, dbm.size(), 0.0);
	const double need = budget->sensitivity + min_margin;
	const PackedFloat32Array grid = dbm[station];
	const float *g = grid.ptr();
	int64_t count = 0;
	for (int64_t k = 0; k < grid.size(); k++) {
		count += g[k] >= need;
	}
	return 100.0 * count / maxi(grid.size(), 1);
}

// The strongest signal from any transmitter at each square.
Dictionary Heatmap::strongest() const {
	Dictionary d;
	ERR_FAIL_COND_V(dbm.is_empty(), d);
	PackedFloat32Array best = dbm[0];
	PackedByteArray best_status = status[0];
	float *b = best.ptrw();
	uint8_t *bs = best_status.ptrw();
	for (int64_t s = 1; s < dbm.size(); s++) {
		const PackedFloat32Array other = dbm[s];
		const PackedByteArray other_status = status[s];
		const float *o = other.ptr();
		const uint8_t *os = other_status.ptr();
		for (int64_t k = 0; k < best.size(); k++) {
			if (o[k] > b[k]) {
				b[k] = o[k];
				bs[k] = os[k];
			}
		}
	}
	d["dbm"] = best;
	d["status"] = best_status;
	return d;
}

String Heatmap::to_csv(const Ref<TerrainData> &terrain) const {
	ERR_FAIL_COND_V(terrain.is_null(), String());
	const TypedArray<String> sights = LineOfSight::status_names();
	const bool located = !terrain->geo.is_empty();
	PackedStringArray lines;
	lines.push_back("station,east_miles,north_miles,latitude,longitude,signal_dbm,link_margin_db,line_of_sight");
	for (int64_t s = 0; s < stations.size(); s++) {
		const PackedFloat32Array grid = dbm[s];
		const PackedByteArray sight = status[s];
		for (int64_t y = 0; y < rows; y++) {
			for (int64_t x = 0; x < columns; x++) {
				const Vector2 p = square_center(x, y);
				String where = ",";
				if (located) {
					const Vector2 ll = terrain->to_lat_lon(p.x, p.y);
					where = vformat("%.5f,%.5f", ll.x, ll.y);
				}
				const int64_t k = y * columns + x;
				lines.push_back(vformat("%s,%.3f,%.3f,%s,%.1f,%.1f,%s", sources[s]->label, p.x / kMetersPerMile, -p.y / kMetersPerMile, where,
						grid[k], grid[k] - budget->sensitivity, sights[sight[k]]));
			}
		}
	}
	return String("\n").join(lines) + "\n";
}

void Heatmap::_bind_methods() {
	BIND_AS(Heatmap, Variant::RECT2, area, PROPERTY_USAGE_NONE);
	BIND_AS(Heatmap, Variant::INT, columns, PROPERTY_USAGE_NONE);
	BIND_AS(Heatmap, Variant::INT, rows, PROPERTY_USAGE_NONE);
	BIND_AS(Heatmap, Variant::ARRAY, dbm, PROPERTY_USAGE_NONE);
	BIND_AS(Heatmap, Variant::ARRAY, status, PROPERTY_USAGE_NONE);
	BIND_AS(Heatmap, Variant::PACKED_STRING_ARRAY, names, PROPERTY_USAGE_NONE);
	ClassDB::bind_method(D_METHOD("start", "budget", "stations", "receiver", "area", "grid"), &Heatmap::start);
	ClassDB::bind_method(D_METHOD("finish"), &Heatmap::finish);
	ClassDB::bind_method(D_METHOD("add_people", "everyone", "links"), &Heatmap::add_people);
	ClassDB::bind_method(D_METHOD("percent_covered", "station", "min_margin"), &Heatmap::percent_covered);
	ClassDB::bind_method(D_METHOD("strongest"), &Heatmap::strongest);
	ClassDB::bind_method(D_METHOD("to_csv", "terrain"), &Heatmap::to_csv);
}

// --- Reach -------------------------------------------------------------------
//
// How far each transmitter really carries in every direction, and the "RF bubble"
// built from it. The rule the bubble follows:
//
//     If B is inside A's bubble, B can hear A.
//
// Away from other people, the edge is the farthest spot that hears enough signal on
// the typical receiver, where at least half the spots closer in do too. Hills make
// real coverage patchy, so one edge is a summary; the coverage map has the detail.
// Toward each other person the edge is moved, if needed, to agree with the link
// table, which knows that person's own radio.

constexpr int kRays = 120;         // directions, 3 degrees apart
constexpr int kSteps = 80;         // spots tested along each direction
constexpr int kRings = 12;
constexpr double kBlend = 0.26;    // about 15 degrees: how widely a correction spreads
constexpr double kDent = 0.12;     // about 7 degrees: half-width of the dent in front of someone who cannot hear
constexpr double kDome = 0.08;     // height / reach. For looks only. Low, because a tall
                                   // dome seen at an angle seems to cover people beyond its edge.

void Reach::start(const Ref<LinkBudget> &p_budget, const TypedArray<StationConfig> &p_stations, const Ref<StationConfig> &p_receiver) {
	ERR_FAIL_COND(task != -1 || p_budget.is_null() || p_receiver.is_null());
	budget = p_budget;
	stations = p_stations;
	receiver = p_receiver;
	slots.assign(stations.size() * kRays, 0.0);
	begin(stations.size() * kRays, "Reach");
}

void Reach::work(uint32_t index) {
	const StationConfig &tx = **sources[index / kRays];
	const Vector2 dir = toward(kTau * (index % kRays) / kRays);
	// Distance to the edge of the map.
	const Vector2 half = budget->terrain->size_m() * (real_t)0.5;
	double limit = kInf;
	for (int axis = 0; axis < 2; axis++) {
		if (std::fabs((double)dir[axis]) > 1e-6) {
			const double wall = dir[axis] > 0.0 ? (double)half[axis] : -(double)half[axis];
			limit = minf(limit, (wall - (double)tx.position[axis]) / (double)dir[axis]);
		}
	}
	limit = maxf(limit, 1.0);

	const Ref<StationConfig> here = receiver->copy();
	const double need = budget->sensitivity + EnvSettings::kMarginal;
	PathResult scratch;
	double before = 0.0;
	double heard = 0.0; // meters of this direction where the signal is enough
	double reach = 0.0;
	for (int k = 1; k <= kSteps && !cancelled; k++) {
		const double r = limit * std::pow((double)k / kSteps, 2.0); // finer steps close in
		here->position = tx.position + dir * (real_t)r;
		int sight = 0;
		if (budget->coverage_point(tx, **here, kProfilePoints, scratch, sight) >= need) {
			heard += r - before;
			if (heard >= r * 0.5) {
				reach = r;
			}
		}
		before = r;
	}
	slots[index] = reach;
}

// Evens out single-direction spikes and gaps: first the middle value among the
// neighbors within 12 degrees, then their average.
static std::vector<float> smooth(const double *raw) {
	std::vector<float> middle(kRays), result(kRays);
	for (int k = 0; k < kRays; k++) {
		float near[9];
		for (int d = -4; d <= 4; d++) {
			near[d + 4] = (float)raw[(k + d + kRays) % kRays];
		}
		std::sort(near, near + 9);
		middle[k] = near[4];
	}
	for (int k = 0; k < kRays; k++) {
		double sum = 0.0;
		for (int d = -4; d <= 4; d++) {
			sum += middle[(k + d + kRays) % kRays];
		}
		result[k] = (float)(sum / 9.0);
	}
	return result;
}

void Reach::finish() {
	wait();
	if (cancelled) {
		return;
	}
	for (int64_t s = 0; s < stations.size(); s++) {
		rays.push_back(smooth(slots.data() + s * kRays));
	}
}

TypedArray<PackedFloat32Array> Reach::get_rays() const {
	TypedArray<PackedFloat32Array> out;
	for (const auto &r : rays) {
		out.push_back(packed(r.data(), r.size()));
	}
	return out;
}

// The bubble's edge: x = direction (radians), y = distance (m), in order.
PackedVector2Array Reach::edge(int64_t station, const TypedArray<Dictionary> &links) const {
	PackedVector2Array out;
	ERR_FAIL_INDEX_V(station, (int64_t)rays.size(), out);
	const std::vector<float> &reach = rays[station];
	const StationConfig &me = **sources[station];
	struct Other {
		double angle, distance;
		bool hears;
	};
	std::vector<Other> others;
	std::vector<Vector2> points;
	for (int k = 0; k < kRays; k++) {
		points.push_back(Vector2(kTau * k / kRays, reach[k]));
	}
	for (int64_t n = 0; n < links.size(); n++) {
		const Dictionary link = links[n];
		const bool sending = me.label == String(link["a"]);
		if (link.has("via") || (!sending && me.label != String(link["b"]))) {
			continue;
		}
		const Vector2 to = Vector2(sending ? link["pos_b"] : link["pos_a"]) - me.position;
		const double angle = Math::fposmod((double)to.angle(), kTau);
		others.push_back({ angle, to.length(), (double)(sending ? link["margin_ab"] : link["margin_ba"]) >= EnvSettings::kMarginal });
		const double at = angle / kTau * kRays;
		points.push_back(Vector2(angle, mix(reach[(int)at % kRays], reach[((int)at + 1) % kRays], at - std::floor(at))));
	}
	std::sort(points.begin(), points.end()); // by direction
	// Dents first, then bulges, so that a dent never cuts off someone who does hear.
	// The last pass settles each person's own direction exactly.
	std::stable_sort(others.begin(), others.end(), [](const Other &p, const Other &q) { return !p.hears && q.hears; });
	for (const bool exact : { false, true }) {
		for (const Other &o : others) {
			for (Vector2 &p : points) {
				const double off = std::fabs(Math::angle_difference((double)p.x, o.angle));
				if (off >= (exact ? 1e-5 : kBlend)) {
					continue;
				}
				if (o.hears) {
					p.y = maxf(p.y, mix(o.distance * 1.08, p.y, Math::smoothstep(0.0, kBlend, off)));
				} else {
					p.y = minf(p.y, mix(o.distance * 0.85, p.y, Math::smoothstep(kDent, kBlend, off)));
				}
			}
		}
	}
	for (const Vector2 &p : points) {
		out.push_back(p);
	}
	return out;
}

// Where the edge meets the ground, as a closed loop.
PackedVector3Array Reach::outline(int64_t station, const PackedVector2Array &points) const {
	PackedVector3Array loop;
	ERR_FAIL_COND_V(station < 0 || station >= (int64_t)sources.size() || points.is_empty(), loop);
	for (int64_t k = 0; k <= points.size(); k++) {
		const Vector2 p = points[k % points.size()];
		const Vector2 at = sources[station]->position + toward(p.x) * p.y;
		loop.push_back(Vector3(at.x, budget->terrain->get_height(at.x, at.y) + 5.0, at.y));
	}
	return loop;
}

// The bubble in world coordinates. Its edge is the calculated reach. Its upper part
// follows the antenna's pattern: round for low gain, flat for high gain. (Fourth
// root, because ground range grows with about the fourth root of power.)
Ref<ArrayMesh> Reach::build_mesh(int64_t station, const PackedVector2Array &points, bool lines_only) const {
	ERR_FAIL_COND_V(station < 0 || station >= (int64_t)sources.size() || points.is_empty(), Ref<ArrayMesh>());
	const StationConfig &me = **sources[station];
	const TerrainData &land = **budget->terrain;
	const double top = land.get_height(me.position.x, me.position.y) + me.antenna_agl();
	const int count = (int)points.size();
	double mean = 0.0;
	for (int k = 0; k < count; k++) {
		mean += (double)points[k].y / count;
	}
	PackedVector3Array verts;
	PackedInt32Array indices;
	const int side = count + 1;
	for (int i = 0; i <= kRings; i++) {
		const double up = kPi * 0.5 * i / kRings;
		const double size = std::pow(AntennaPattern::relative_power(kPi * 0.5 - up, me.pattern_n, 0.0), 0.25);
		for (int j = 0; j < side; j++) {
			const Vector2 p = points[j % count];
			const Vector2 at = me.position + toward(p.x) * p.y * (real_t)std::cos(up) * (real_t)size;
			const double ground = land.get_height(at.x, at.y);
			verts.push_back(Vector3(at.x, mix(ground, maxf(ground, top), std::sin(up)) + 5.0 + mean * kDome * std::sin(up) * size, at.y));
		}
	}
	const auto add = [&](std::initializer_list<int> list) {
		for (int v : list) {
			indices.push_back(v);
		}
	};
	for (int i = 0; i <= kRings; i++) {
		for (int j = 0; j < side - 1; j++) {
			const int a = i * side + j;
			if (lines_only) {
				if (i % 2 == 0) {
					add({ a, a + 1 });
				}
				if (i < kRings && j % 5 == 0) {
					add({ a, a + side });
				}
			} else if (i < kRings) {
				add({ a, a + 1, a + side, a + 1, a + side + 1, a + side });
			}
		}
	}
	return make_mesh(verts, nullptr, indices, lines_only);
}

void Reach::_bind_methods() {
	ClassDB::bind_method(D_METHOD("start", "budget", "stations", "receiver"), &Reach::start);
	ClassDB::bind_method(D_METHOD("finish"), &Reach::finish);
	ClassDB::bind_method(D_METHOD("edge", "station", "links"), &Reach::edge);
	ClassDB::bind_method(D_METHOD("outline", "station", "points"), &Reach::outline);
	ClassDB::bind_method(D_METHOD("build_mesh", "station", "points", "lines_only"), &Reach::build_mesh);
#ifdef RADIOPROP_TEST_API
	ClassDB::bind_method(D_METHOD("get_rays"), &Reach::get_rays);
	ADD_PROPERTY(PropertyInfo(Variant::ARRAY, "rays", PROPERTY_HINT_NONE, "", PROPERTY_USAGE_NONE), "", "get_rays");
#endif
}
