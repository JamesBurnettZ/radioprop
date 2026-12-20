// Reading elevation files and pasted coordinates, and remembering settings.
#include "bind.hpp"

#include <godot_cpp/classes/class_db_singleton.hpp>
#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/json.hpp>
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/classes/reg_ex.hpp>
#include <godot_cpp/classes/reg_ex_match.hpp>

#include <cstring>
#include <memory>
#include <string>
#include <thread>
#include <unordered_map>

static Dictionary failed(const String &message) {
	Dictionary d;
	d["error"] = message;
	return d;
}

static bool is_float(const Variant &v) { return v.get_type() == Variant::FLOAT; }

// --- Prepared maps -----------------------------------------------------------
//
// Real elevation data prepared by tools/dem_to_heightmap.py: a 16-bit grayscale
// PNG of heights plus a JSON file describing size and range.
//
// Why not Image.load()? Godot turns 16-bit PNGs into 8-bit, leaving only 256
// height steps (about 4 m each over 1000 m of relief), which would invent terraces
// that block radio paths. decode() keeps all 65536 steps.

// Returns {"terrain": TerrainData} or {"error": String}. Safe off the main thread.
Dictionary TerrainLoader::load_json(const String &json_path) {
	const String text = FileAccess::get_file_as_string(json_path);
	if (text.is_empty()) {
		return failed(vformat("Could not read %s", json_path));
	}
	Ref<JSON> json;
	json.instantiate();
	if (json->parse(text) != OK || json->get_data().get_type() != Variant::DICTIONARY) {
		return failed("That file is not valid JSON.");
	}
	const Dictionary meta = json->get_data();
	if (meta.get("format", "").stringify() != "gmrs-heightmap") {
		return failed("That JSON was not made by tools/dem_to_heightmap.py.");
	}
	for (const char *key : { "cell_size_m", "elevation_min_m", "elevation_max_m" }) {
		if (!is_float(meta.get(key, Variant()))) {
			return failed(vformat("The JSON is missing the number \"%s\".", key));
		}
	}
	const double cell = meta["cell_size_m"], lo = meta["elevation_min_m"], hi = meta["elevation_max_m"];
	if (cell <= 0.0 || hi < lo) {
		return failed("The JSON has an impossible cell size or elevation range.");
	}

	// Only the file name is used, so the PNG must sit beside its JSON.
	const String folder = json_path.get_base_dir();
	const String png_path = folder.path_join(meta.get("heightmap", "").stringify().get_file());
	const PackedByteArray bytes = FileAccess::get_file_as_bytes(png_path);
	if (bytes.is_empty()) {
		return failed(vformat("Could not read the heightmap image %s", png_path));
	}
	int64_t width = 0, height = 0;
	std::vector<uint16_t> raw;
	const String problem = decode(bytes, width, height, raw);
	if (!problem.is_empty()) {
		return failed(problem);
	}

	// Stored value 0 means the lowest elevation and 65535 the highest.
	PackedFloat32Array h;
	h.resize(raw.size());
	float *to = h.ptrw();
	const double meters_per_step = (hi - lo) / 65535.0;
	for (size_t k = 0; k < raw.size(); k++) {
		to[k] = (float)(lo + raw[k] * meters_per_step);
	}

	Ref<TerrainData> t = TerrainData::create(h, width, height, cell);
	if (t.is_null()) {
		return failed("The heightmap PNG is damaged.");
	}
	t->title = meta.get("name", json_path.get_file().get_basename()).stringify();
	const Variant center = meta.get("center", Variant());
	if (center.get_type() == Variant::DICTIONARY) {
		const Dictionary c = center;
		if (is_float(c.get("lat", Variant())) && is_float(c.get("lon", Variant()))) {
			t->geo = c;
		}
	}
	const Variant outlines = meta.get("outlines_m", Array());
	if (outlines.get_type() == Variant::ARRAY) {
		const Array rings = outlines;
		for (int64_t r = 0; r < rings.size(); r++) {
			const Array ring = rings[r];
			PackedVector2Array points;
			for (int64_t k = 0; k < ring.size(); k++) {
				const Array p = ring[k];
				if (p.size() >= 2) {
					points.push_back(Vector2((double)p[0], -(double)p[1])); // file has meters north; -Z is north
				}
			}
			t->outlines.push_back(points);
		}
	}

	// Optional land cover: an ordinary 8-bit PNG of NLCD class numbers.
	if (meta.has("landcover")) {
		Ref<Image> cover;
		cover.instantiate();
		const String cover_path = folder.path_join(Variant(meta["landcover"]).stringify().get_file());
		if (cover->load_png_from_buffer(FileAccess::get_file_as_bytes(cover_path)) != OK || cover->get_width() != t->nx || cover->get_height() != t->nz) {
			return failed("The land cover image is missing or is not the same size as the heightmap.");
		}
		cover->convert(Image::FORMAT_L8);
		t->landcover = cover->get_data();
	}
	Dictionary result;
	result["terrain"] = t;
	return result;
}

static uint32_t u32(const uint8_t *b) { return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3]; }

// Decodes a 16-bit, single-channel, non-interlaced PNG. Returns what went wrong,
// or an empty text. Format reference: https://www.w3.org/TR/png/
String TerrainLoader::decode(const PackedByteArray &bytes, int64_t &width, int64_t &height, std::vector<uint16_t> &values) {
	static const uint8_t SIGNATURE[8] = { 137, 80, 78, 71, 13, 10, 26, 10 };
	constexpr int64_t MAX_SIDE = 4097;
	const uint8_t *b = bytes.ptr();
	const int64_t size = bytes.size();
	if (size < 33 || memcmp(b, SIGNATURE, 8) != 0) {
		return "The heightmap is not a PNG image.";
	}
	width = u32(b + 16);
	height = u32(b + 20);
	if (b[24] != 16 || b[25] != 0 || b[28] != 0) {
		return "The heightmap must be a 16-bit grayscale, non-interlaced PNG.";
	}
	if (width < 2 || height < 2 || width > MAX_SIDE || height > MAX_SIDE) {
		return vformat("Heightmap is %d x %d; each side must be 2 to %d.", width, height, MAX_SIDE);
	}

	// A PNG is a list of chunks: length, 4-letter type, data, checksum. The pixels
	// are the IDAT chunks joined together and zlib-compressed.
	PackedByteArray joined;
	int64_t pos = 8;
	while (pos + 12 <= size) {
		const int64_t length = u32(b + pos);
		if (pos + 12 + length > size) {
			return "The heightmap PNG is cut short.";
		}
		if (memcmp(b + pos + 4, "IDAT", 4) == 0) {
			joined.append_array(bytes.slice(pos + 8, pos + 8 + length));
		} else if (memcmp(b + pos + 4, "IEND", 4) == 0) {
			break;
		}
		pos += 12 + length;
	}
	if (joined.is_empty()) {
		return "The heightmap PNG has no pixels.";
	}

	const int64_t stride = width * 2;               // bytes per row of pixels
	const int64_t expected = (stride + 1) * height; // each row starts with a filter byte
	PackedByteArray data = joined.decompress(expected, FileAccess::COMPRESSION_DEFLATE);
	if (data.size() != expected) {
		return "The heightmap PNG is damaged.";
	}

	// Undo the per-row filter. Each byte was stored as a difference from its
	// neighbors: a = pixel to the left, b = pixel above, c = above-left.
	values.resize(width * height);
	uint8_t *d = data.ptrw();
	const std::vector<uint8_t> zeros(stride, 0);
	const uint8_t *prev = zeros.data();
	for (int64_t y = 0; y < height; y++) {
		const uint8_t filter = d[y * (stride + 1)];
		uint8_t *row = d + y * (stride + 1) + 1;
		if (filter > 4) {
			return "The heightmap PNG is damaged (unknown row filter).";
		}
		for (int64_t i = 0; filter != 0 && i < stride; i++) {
			const int left = i >= 2 ? row[i - 2] : 0;
			const int up = prev[i];
			const int corner = i >= 2 ? prev[i - 2] : 0;
			int add = 0;
			if (filter == 1) {
				add = left;
			} else if (filter == 2) {
				add = up;
			} else if (filter == 3) {
				add = (left + up) >> 1;
			} else {
				// Paeth predictor: whichever of a, b, c is closest to a+b-c.
				const int pa = std::abs(up - corner), pb = std::abs(left - corner), pc = std::abs(left + up - 2 * corner);
				add = (pa <= pb && pa <= pc) ? left : (pb <= pc ? up : corner);
			}
			row[i] = (uint8_t)(row[i] + add);
		}
		for (int64_t x = 0; x < width; x++) {
			values[y * width + x] = (uint16_t)((row[x * 2] << 8) | row[x * 2 + 1]);
		}
		prev = row;
	}
	return String();
}

Dictionary TerrainLoader::decode_png16(const PackedByteArray &bytes) {
	int64_t width = 0, height = 0;
	std::vector<uint16_t> raw;
	const String problem = decode(bytes, width, height, raw);
	if (!problem.is_empty()) {
		return failed(problem);
	}
	Dictionary d;
	d["width"] = width;
	d["height"] = height;
	return d;
}

void TerrainLoader::_bind_methods() {
	STATIC(TerrainLoader, load_json, "json_path");
#ifdef RADIOPROP_TEST_API
	STATIC(TerrainLoader, decode_png16, "bytes");
#endif
}

// --- Downloaded tiles --------------------------------------------------------
//
// Opens downloaded elevation tiles directly, with no Python needed:
//   - USGS 3DEP 1 and 1/3 arc-second GeoTIFF (.tif)
//   - SRTM .hgt
// Several tiles can be opened together when an area crosses a tile edge. Only the
// parts of each file that are needed are read.
//
// Other formats (for example 1-meter lidar tiles, which use meters instead of
// degrees) need tools/dem_to_heightmap.py.

// TIFF 6.0 LZW (variable 9-12 bit codes, most significant bit first).
static bool unpack_lzw(const uint8_t *in, size_t in_size, std::vector<uint8_t> &out, size_t want) {
	struct Entry {
		int prev;
		int length;
		uint8_t first, last;
	};
	std::vector<Entry> table(4097);
	for (int i = 0; i < 256; i++) {
		table[i] = { -1, 1, (uint8_t)i, (uint8_t)i };
	}
	int next = 258, width = 9, old = -1;
	uint32_t buffer = 0;
	int bits = 0;
	size_t pos = 0;
	out.clear();
	out.reserve(want);
	while (out.size() < want) {
		while (bits < width) {
			if (pos >= in_size) {
				return false;
			}
			buffer = (buffer << 8) | in[pos++];
			bits += 8;
		}
		const int code = (buffer >> (bits - width)) & ((1 << width) - 1);
		bits -= width;
		if (code == 257) {
			break; // end of data
		}
		if (code == 256) { // start again with an empty table
			next = 258;
			width = 9;
			old = -1;
			continue;
		}
		if (code > next || (code >= 256 && code < 258) || (old < 0 && code > 255)) {
			return false;
		}
		if (old >= 0 && next < 4096) {
			const uint8_t first = code == next ? table[old].first : table[code].first;
			table[next] = { old, table[old].length + 1, table[old].first, first };
			next++;
		} else if (code >= next) {
			return false;
		}
		const size_t at = out.size();
		const int length = table[code].length;
		out.resize(at + length);
		for (int c = code, i = length - 1; i >= 0; i--) {
			out[at + i] = table[c].last;
			c = table[c].prev;
		}
		old = code;
		if (next + 1 >= (1 << width) && width < 12) {
			width++;
		}
	}
	if (out.size() < want) {
		return false;
	}
	out.resize(want);
	return true;
}

// Turns one little-endian, single-band TIFF tile into heights.
// compression: 1 = none, 5 = LZW (deflate is unpacked by Godot beforehand).
// predictor: 1 none, 2 integer differencing, 3 floating point differencing.
// Returns an empty list if the tile is damaged or of an unsupported kind.
static std::vector<float> decode_tile(const PackedByteArray &bytes, int64_t compression, int64_t predictor, int64_t w, int64_t h, int64_t bits, int64_t format) {
	std::vector<float> result;
	const bool is_float32 = format == 3 && bits == 32;
	const bool is_int16 = (format == 1 || format == 2) && bits == 16;
	if (w <= 0 || h <= 0 || w > 65536 || h > 65536 || w * h > 100000000 || !(is_float32 || is_int16)) {
		return result;
	}
	const size_t bpp = bits / 8, stride = w * bpp, want = stride * h;
	std::vector<uint8_t> data;
	if (compression == 5) {
		if (!unpack_lzw(bytes.ptr(), bytes.size(), data, want)) {
			return result;
		}
	} else if (compression == 1 && (size_t)bytes.size() >= want) {
		data.assign(bytes.ptr(), bytes.ptr() + want);
	} else {
		return result;
	}
	if (predictor == 3 && is_float32) {
		// Each row holds all the high bytes first, then the next bytes..., stored
		// as differences (Adobe Photoshop TIFF Technical Note 3).
		std::vector<uint8_t> row(stride);
		for (int64_t y = 0; y < h; y++) {
			uint8_t *r = data.data() + y * stride;
			for (size_t i = 1; i < stride; i++) {
				r[i] += r[i - 1];
			}
			memcpy(row.data(), r, stride);
			for (int64_t x = 0; x < w; x++) {
				for (size_t b = 0; b < bpp; b++) {
					r[x * bpp + b] = row[(bpp - 1 - b) * w + x];
				}
			}
		}
	} else if (predictor == 2) {
		for (int64_t y = 0; y < h; y++) {
			uint8_t *r = data.data() + y * stride;
			for (int64_t x = 1; x < w; x++) {
				if (bpp == 2) {
					uint16_t a, b;
					memcpy(&a, r + (x - 1) * 2, 2);
					memcpy(&b, r + x * 2, 2);
					b += a;
					memcpy(r + x * 2, &b, 2);
				} else {
					uint32_t a, b;
					memcpy(&a, r + (x - 1) * 4, 4);
					memcpy(&b, r + x * 4, 4);
					b += a;
					memcpy(r + x * 4, &b, 4);
				}
			}
		}
	} else if (predictor != 1) {
		return result;
	}
	result.resize(w * h);
	for (int64_t i = 0; i < w * h; i++) {
		if (is_float32) {
			memcpy(&result[i], data.data() + i * 4, 4);
		} else {
			uint16_t v;
			memcpy(&v, data.data() + i * 2, 2);
			result[i] = format == 2 ? (float)(int16_t)v : (float)v;
		}
	}
	return result;
}

namespace {

typedef std::vector<double> Values;

// One open tile. Column and row 0 is the north-west sample.
struct Tile {
	Ref<FileAccess> file;
	int64_t width = 0, height = 0;
	double west = 0, north = 0;         // position of the first sample
	double step_lon = 0, step_lat = 0;  // degrees between samples, both positive
	String error;
	// Compressed blocks (GeoTIFF). HGT files use one block per row.
	int64_t block_w = 1, block_h = 1;
	Values offsets, counts;
	int64_t compression = 1, predictor = 1, bits = 16, format = 2;
	bool is_hgt = false;
	std::unordered_map<int64_t, std::vector<float>> cache;
	int64_t last_id = -1;               // the block used last, found without the map
	const std::vector<float> *last = nullptr;

	std::vector<float> read_block(int64_t id) {
		if (is_hgt) { // plain big-endian 16-bit numbers
			file->seek(id * width * 2);
			PackedByteArray raw = file->get_buffer(width * 2);
			uint8_t *b = raw.ptrw();
			for (int64_t k = 0; k + 1 < raw.size(); k += 2) {
				std::swap(b[k], b[k + 1]);
			}
			return decode_tile(raw, 1, 1, width, 1, 16, 2);
		}
		if (id >= (int64_t)offsets.size() || id >= (int64_t)counts.size() || counts[id] <= 0 || offsets[id] + counts[id] > (double)file->get_length()) {
			return {};
		}
		file->seek((uint64_t)offsets[id]);
		PackedByteArray bytes = file->get_buffer((int64_t)counts[id]);
		int64_t method = compression;
		if (method == 8 || method == 32946) {
			if (block_w > 65536 || block_h > 65536 || block_w * block_h > 100000000) {
				return {};
			}
			bytes = bytes.decompress(block_w * block_h * bits / 8, FileAccess::COMPRESSION_DEFLATE);
			method = 1;
		}
		return decode_tile(bytes, method, predictor, block_w, block_h, bits, format);
	}

	double sample(int64_t column, int64_t row) {
		column = clampl(column, 0, width - 1);
		row = clampl(row, 0, height - 1);
		const int64_t across = (width + block_w - 1) / block_w;
		const int64_t id = (row / block_h) * across + column / block_w;
		if (id != last_id) {
			auto found = cache.find(id);
			if (found == cache.end()) {
				found = cache.emplace(id, read_block(id)).first;
			}
			last_id = id;
			last = &found->second;
		}
		const std::vector<float> &block = *last;
		if (block.empty()) {
			error = "Part of an elevation file is damaged or uses an unsupported format.";
			return kNan;
		}
		const double v = block[(row % block_h) * block_w + column % block_w];
		return v > -500.0 && v < 9000.0 ? v : kNan; // outside this range means "no data"
	}

	// Lets go of the blocks above this row, which a north-to-south pass no
	// longer needs, so a whole tile never sits in memory twice.
	void forget_above(int64_t row) {
		const int64_t across = (width + block_w - 1) / block_w;
		const int64_t first_kept = maxi(row, 0) / block_h * across;
		for (auto it = cache.begin(); it != cache.end();) {
			it = it->first < first_kept ? cache.erase(it) : std::next(it);
		}
		last_id = -1;
		last = nullptr;
	}

	// Height at a latitude and longitude, mixing the four nearest samples. NaN
	// outside the tile or next to missing data.
	double height_at(double lat, double lon) {
		const double x = (lon - west) / step_lon;
		const double y = (north - lat) / step_lat;
		if (!(x >= -0.5 && y >= -0.5 && x <= width - 0.5 && y <= height - 0.5)) {
			return kNan;
		}
		const int64_t i = (int64_t)std::floor(x), j = (int64_t)std::floor(y);
		const double u = x - i, v = y - j;
		return mix(mix(sample(i, j), sample(i + 1, j), u), mix(sample(i, j + 1), sample(i + 1, j + 1), u), v);
	}
};

// SRTM: a square of big-endian 16-bit heights. The name gives the south-west
// corner, for example N38W080.hgt.
void open_hgt(Tile &t, const String &path) {
	const Ref<RegExMatch> m = RegEx::create_from_string("^([NSns])(\\d{2})([EWew])(\\d{3})")->search(path.get_file());
	if (m.is_null()) {
		t.error = "SRTM files must keep their original name, such as N38W080.hgt.";
		return;
	}
	const int64_t length = t.file->get_length();
	const int64_t side = (int64_t)std::sqrt((double)(length / 2));
	if (side < 2 || side * side * 2 != length) {
		t.error = "This is not a standard SRTM tile.";
		return;
	}
	const int64_t lat = m->get_string(2).to_int() * (m->get_string(1).to_upper() == "N" ? 1 : -1);
	const int64_t lon = m->get_string(4).to_int() * (m->get_string(3).to_upper() == "E" ? 1 : -1);
	t.is_hgt = true;
	t.width = side;
	t.height = side;
	t.block_w = side;
	t.block_h = 1;
	t.step_lat = 1.0 / (side - 1);
	t.step_lon = t.step_lat;
	t.north = lat + 1.0;
	t.west = lon;
}

Values read_values(FileAccess &f, int type, int64_t count) {
	Values out;
	out.reserve(count);
	for (int64_t k = 0; k < count; k++) {
		switch (type) {
			case 3: out.push_back(f.get_16()); break;
			case 4: out.push_back(f.get_32()); break;
			case 11: out.push_back(f.get_float()); break;
			case 12: out.push_back(f.get_double()); break;
			default: out.push_back(f.get_8());
		}
	}
	return out;
}

// Reads the directory of a little-endian TIFF 6.0 / GeoTIFF 1.1 file.
void open_tiff(Tile &t) {
	FileAccess &f = **t.file;
	const int64_t length = f.get_length();
	if (length < 8 || f.get_16() != 0x4949 || f.get_16() != 42) {
		t.error = "This is not a GeoTIFF the app can read.";
		return;
	}
	f.seek(f.get_32());
	std::unordered_map<int, Values> tags;
	const int entries = f.get_16();
	for (int k = 0; k < entries; k++) {
		const int tag = f.get_16();
		const int type = f.get_16();
		const int64_t count = f.get_32();
		const int64_t next = f.get_position() + 4;
		const int size = type == 1 || type == 2 ? 1 : (type == 3 ? 2 : (type == 4 || type == 11 ? 4 : (type == 12 ? 8 : 0)));
		if (size > 0 && count * size <= length) {
			if (count * size > 4) {
				f.seek(f.get_32());
			}
			tags[tag] = read_values(f, type, count);
		}
		f.seek(next);
	}
	const auto first = [&](int tag, double otherwise) {
		const auto found = tags.find(tag);
		return found == tags.end() || found->second.empty() ? otherwise : found->second[0];
	};

	const Values &geo_keys = tags[34735];
	// 1024, GTModelTypeGeoKey: 2 means latitude/longitude. 1025,
	// GTRasterTypeGeoKey: 2 means pixels are points.
	bool degrees = false, points = false;
	for (size_t k = 4; k + 3 < geo_keys.size(); k += 4) {
		if (geo_keys[k] == 1024) {
			degrees = geo_keys[k + 3] == 2;
		}
		if (geo_keys[k] == 1025 && geo_keys[k + 3] == 2) {
			points = true;
		}
	}
	const Values &scale = tags[33550];
	const Values &tie = tags[33922];
	if (!degrees || scale.size() < 2 || tie.size() < 5) {
		t.error = "This file is not on a latitude/longitude grid. Download the 1 or 1/3 arc-second 3DEP product, or convert this file with tools/dem_to_heightmap.py.";
		return;
	}
	if (first(277, 1) != 1 || first(256, 0) == 0 || first(257, 0) == 0) {
		t.error = "This GeoTIFF is not a single layer of elevations.";
		return;
	}
	t.width = (int64_t)first(256, 0);
	t.height = (int64_t)first(257, 0);
	t.bits = (int64_t)first(258, 1);
	t.format = (int64_t)first(339, 1);
	t.compression = (int64_t)first(259, 1);
	t.predictor = (int64_t)first(317, 1);
	if (tags.find(322) == tags.end()) {
		t.error = "This GeoTIFF is stored in strips. Convert it with tools/dem_to_heightmap.py.";
		return;
	}
	t.block_w = (int64_t)first(322, 0);
	t.block_h = (int64_t)first(323, 0);
	t.offsets = tags[324];
	t.counts = tags[325];
	if (t.width < 2 || t.height < 2 || t.block_w < 1 || t.block_h < 1 || !(scale[0] > 0.0) || !(scale[1] > 0.0)) {
		t.error = "The GeoTIFF's header is damaged.";
		return;
	}
	t.step_lon = scale[0];
	t.step_lat = scale[1];
	// The tie point is the outer corner of a pixel unless the file says its pixels
	// are points. Samples sit at pixel centers.
	const double half = points ? 0.0 : 0.5;
	t.west = tie[3] + (half - tie[0]) * t.step_lon;
	t.north = tie[4] - (half - tie[1]) * t.step_lat;
}

// Opens one file. The result's error is empty when it is usable.
std::unique_ptr<Tile> open_tile(const String &path) {
	std::unique_ptr<Tile> t(new Tile);
	t->file = FileAccess::open(path, FileAccess::READ);
	if (t->file.is_null()) {
		t->error = vformat("Could not open %s.", path.get_file());
	} else if (path.get_extension().to_lower() == "hgt") {
		open_hgt(*t, path);
	} else {
		open_tiff(*t);
	}
	if (!t->error.is_empty()) {
		t->error = vformat("%s: %s", path.get_file(), t->error);
	}
	return t;
}

} // namespace

// Checks the files. Returns {"middle": Vector2(latitude, longitude)} or {"error"}.
Dictionary DemImport::inspect(const PackedStringArray &paths) {
	Vector2 lo(INFINITY, INFINITY), hi(-INFINITY, -INFINITY);
	for (int64_t k = 0; k < paths.size(); k++) {
		const std::unique_ptr<Tile> t = open_tile(paths[k]);
		if (!t->error.is_empty()) {
			return failed(t->error);
		}
		lo = lo.min(Vector2(t->north - t->step_lat * (t->height - 1), t->west));
		hi = hi.max(Vector2(t->north, t->west + t->step_lon * (t->width - 1)));
	}
	Dictionary d;
	d["middle"] = (lo + hi) * (real_t)0.5;
	return d;
}

static std::atomic<int64_t> g_rows_done{ 0 };
static std::atomic<int64_t> g_rows_total{ 0 };

// How far the running build() has got, 0 to 1.
double DemImport::progress() {
	const int64_t total = g_rows_total.load();
	return total > 0 ? minf((double)g_rows_done.load() / total, 1.0) : 0.0;
}

// Turns the whole area of the tiles into a map, keeping every sample: the
// largest rectangle, in meters, that fits inside them. The spacing is that of the
// finest file, unless that would take more than max_samples (several tiles at
// once), when it widens just enough. Returns {"terrain"} or {"error"}. Slow:
// run on a worker thread. It shares the work over the processor's cores.
Dictionary DemImport::build(const PackedStringArray &paths, int64_t max_samples) {
	g_rows_done = 0;
	g_rows_total = 0;
	if (paths.is_empty()) {
		return failed("No files were chosen.");
	}
	double south = kInf, north = -kInf, west = kInf, east = -kInf, finest = kInf;
	for (int64_t k = 0; k < paths.size(); k++) {
		const std::unique_ptr<Tile> t = open_tile(paths[k]);
		if (!t->error.is_empty()) {
			return failed(t->error);
		}
		south = minf(south, t->north - t->step_lat * (t->height - 1));
		north = maxf(north, t->north);
		west = minf(west, t->west);
		east = maxf(east, t->west + t->step_lon * (t->width - 1));
		finest = minf(finest, t->step_lat);
	}
	// The same ellipsoid as TerrainData::locate().
	constexpr double E2 = 0.00669437999, A = 6378137.0;
	const double lat0 = (south + north) * 0.5, lon0 = (west + east) * 0.5;
	const double s0 = std::sin(radians(lat0));
	const double w0 = 1.0 - E2 * s0 * s0;
	const double north_radius = A * (1.0 - E2) / (w0 * std::sqrt(w0));
	const double east_radius = A / std::sqrt(w0);
	// East-west the files are narrowest at the edge farthest from the equator.
	const double far_lat = std::fabs(north) > std::fabs(south) ? north : south;
	const double half_x = radians(east - west) * 0.5 * east_radius * std::cos(radians(far_lat)) - 1.0;
	// A line of constant z curves away from its parallel toward the corners:
	// leave room for that bend at the edge it bends past.
	const double bend = half_x * half_x * std::fabs(std::tan(radians(lat0))) / (2.0 * east_radius); // meters
	const double half_z = radians(north - south) * 0.5 * north_radius - bend - 1.0;
	if (!(half_x > 100.0 && half_z > 100.0)) {
		return failed("The files cover too small an area.");
	}
	double cell = radians(finest) * north_radius;
	int64_t nx = (int64_t)std::floor(2.0 * half_x / cell) + 1;
	int64_t nz = (int64_t)std::floor(2.0 * half_z / cell) + 1;
	max_samples = maxi(max_samples, 4);
	if (nx * nz > max_samples) {
		cell *= std::sqrt((double)nx * nz / max_samples);
	}
	for (;;) {
		nx = (int64_t)std::floor(2.0 * half_x / cell) + 1;
		nz = (int64_t)std::floor(2.0 * half_z / cell) + 1;
		if (nx * nz <= max_samples) {
			break;
		}
		cell *= 1.01;
	}
	g_rows_total = nz;

	PackedFloat32Array heights;
	heights.resize(nx * nz);
	float *h = heights.ptrw();
	const int64_t count = nx * nz;
	const double tan0 = std::tan(radians(lat0));
	const double to_deg = 180.0 / kPi;

	// Each thread takes a band of rows, north to south, with its own open files.
	const int threads = (int)clampl((int64_t)std::thread::hardware_concurrency(), 1, 16);
	std::vector<int64_t> missing(threads, 0);
	std::vector<double> total(threads, 0.0);
	std::vector<String> errors(threads);
	std::vector<std::thread> pool;
	for (int n = 0; n < threads; n++) {
		pool.emplace_back([&, n]() {
			std::vector<std::unique_ptr<Tile>> tiles;
			for (int64_t k = 0; k < paths.size(); k++) {
				tiles.push_back(open_tile(paths[k]));
			}
			const int64_t first = nz * n / threads, last = nz * (n + 1) / threads;
			for (int64_t j = first; j < last; j++) {
				const double z = (j - (nz - 1) * 0.5) * cell;
				const double row_lat = radians(lat0) - z / north_radius;
				// Northmost latitude this row reaches; blocks above it are done with.
				const double top = (row_lat + (tan0 < 0.0 ? -half_x * half_x * tan0 / (2.0 * north_radius * east_radius) : 0.0)) * to_deg;
				for (auto &t : tiles) {
					t->forget_above((int64_t)std::floor((t->north - top) / t->step_lat) - 1);
				}
				float *out = h + j * nx;
				for (int64_t i = 0; i < nx; i++) {
					const double x = (i - (nx - 1) * 0.5) * cell;
					const double lat = row_lat - x * x * tan0 / (2.0 * north_radius * east_radius);
					const double lon = radians(lon0) + x / (east_radius * std::cos(lat));
					double v = kNan;
					for (auto &t : tiles) {
						v = t->height_at(lat * to_deg, lon * to_deg);
						if (!std::isnan(v)) {
							break;
						}
					}
					if (std::isnan(v)) {
						missing[n]++;
					} else {
						total[n] += v;
					}
					out[i] = (float)v;
				}
				g_rows_done++;
			}
			for (auto &t : tiles) {
				if (!t->error.is_empty()) {
					errors[n] = t->error;
				}
			}
		});
	}
	for (auto &t : pool) {
		t.join();
	}
	int64_t missed = 0;
	double sum = 0.0;
	for (int n = 0; n < threads; n++) {
		if (!errors[n].is_empty()) {
			return failed(errors[n]);
		}
		missed += missing[n];
		sum += total[n];
	}
	if (missed > count * 0.2) {
		return failed(vformat("%d%% of the area is not in the file(s). Choose tiles that touch each other.",
				(int64_t)std::llround(100.0 * missed / count)));
	}
	if (missed > 0) {
		// Copies the nearest known height to the west, else the one above.
		const float average = (float)(sum / (count - missed));
		for (int64_t k = 0; k < count; k++) {
			if (std::isnan(h[k])) {
				h[k] = k % nx > 0 ? h[k - 1] : (k >= nx ? h[k - nx] : average);
			}
		}
	}
	Ref<TerrainData> terrain = TerrainData::create(heights, nx, nz, cell);
	if (terrain.is_null()) {
		return failed("The map size must be above zero.");
	}
	terrain->title = paths.size() == 1 ? paths[0].get_file() : vformat("%d elevation files", paths.size());
	if (missed > 0) {
		terrain->title += vformat(" (%.1f%% filled in)", maxf(100.0 * missed / count, 0.1));
	}
	Dictionary geo;
	geo["lat"] = lat0;
	geo["lon"] = lon0;
	terrain->geo = geo;
	Dictionary d;
	d["terrain"] = terrain;
	return d;
}

double DemImport::height_at(const String &path, double lat, double lon) { return open_tile(path)->height_at(lat, lon); }

void DemImport::_bind_methods() {
	STATIC(DemImport, inspect, "paths");
	ClassDB::bind_static_method("DemImport", D_METHOD("build", "paths", "max_samples"), &DemImport::build, DEFVAL(kMaxSamples));
	STATIC(DemImport, progress);
#ifdef RADIOPROP_TEST_API
	STATIC(DemImport, height_at, "path", "lat", "lon");
#endif
}

// --- Pasted coordinates ------------------------------------------------------
//
// Understands:
//   38.1496, -79.0717            38.1496 N, 79.0717 W
//   38 deg 08'58.6"N 79 deg 04'18.1"W    38 08.976 N, 79 04.302 W
//   full links from Google Maps, Apple Maps and OpenStreetMap

static Dictionary checked(double lat, double lon) {
	if (std::fabs(lat) > 90.0 || std::fabs(lon) > 180.0) {
		return failed("Latitude goes up to 90 and longitude up to 180. Latitude comes first.");
	}
	Dictionary d;
	d["lat"] = lat;
	d["lon"] = lon;
	return d;
}

static Dictionary from_link(const String &link) {
	const String n = "([-+]?\\d{1,3}(?:\\.\\d+)?)";
	const String patterns[] = {
		"!3d" + n + "!4d" + n,               // Google: the place itself
		"[?&]mlat=" + n + "&mlon=" + n,      // OpenStreetMap marker
		"[=/@:]" + n + ",[\\s+]*" + n,       // ?q=, ?ll=, /@ and /search/
		"#map=[\\d.]+/" + n + "/" + n,
	};
	for (const String &pattern : patterns) {
		const Ref<RegExMatch> m = RegEx::create_from_string(pattern)->search(link);
		if (m.is_valid()) {
			return checked(m->get_string(1).to_float(), m->get_string(2).to_float());
		}
	}
	return failed("That link has no coordinates in it. In Google Maps, right-click the spot and click the numbers to copy them.");
}

// Degrees, then minutes, then seconds. NaN if those are 60 or more.
static double angle(const PackedStringArray &parts, int64_t from, int64_t to, const String &letter) {
	double value = std::fabs(parts[from].to_float());
	for (int64_t k = from + 1; k < to; k++) {
		const double part = std::fabs(parts[k].to_float());
		if (part >= 60.0) {
			return kNan;
		}
		value += part / std::pow(60.0, (double)(k - from));
	}
	return parts[from].begins_with("-") || letter == "S" || letter == "W" ? -value : value;
}

static PackedStringArray find_all(const char *pattern, const String &text) {
	PackedStringArray out;
	const TypedArray<RegExMatch> found = RegEx::create_from_string(pattern)->search_all(text);
	for (int64_t k = 0; k < found.size(); k++) {
		out.push_back(Ref<RegExMatch>(found[k])->get_string());
	}
	return out;
}

// Returns {"lat", "lon"} in degrees, or {"error"}.
Dictionary Gps::parse(const String &p_text) {
	const String text = p_text.strip_edges();
	if (text.is_empty()) {
		return failed("Paste coordinates, such as 38.1496, -79.0717");
	}
	if (text.contains("://") || text.to_lower().contains("maps.")) {
		return from_link(text.uri_decode());
	}
	const String upper = text.to_upper().replace(String::utf8("\xE2\x88\x92"), "-"); // a typographic minus sign
	// Compass letters standing alone, so that "LAT" and "LON" do not count.
	const PackedStringArray letters = find_all("(?<![A-Z])[NSEW](?![A-Z])", upper);
	// A dash right after a digit separates; it is not a minus sign.
	const PackedStringArray numbers = find_all("(?:(?<![\\d.])-)?\\d+(?:\\.\\d+)?", upper);
	const int64_t n = numbers.size();
	const bool lettered = letters.size() == 2;
	if (!(n == 2 || n == 4 || n == 6) || !(letters.is_empty() || lettered)) {
		return failed("Could not read that. Try the form 38.1496, -79.0717");
	}
	const double first = angle(numbers, 0, n / 2, lettered ? letters[0] : String());
	const double second = angle(numbers, n / 2, n, lettered ? letters[1] : String());
	if (std::isnan(first) || std::isnan(second)) {
		return failed("Minutes and seconds must be below 60.");
	}
	if (lettered) {
		const bool first_is_lat = letters[0] == "N" || letters[0] == "S";
		const bool second_is_lat = letters[1] == "N" || letters[1] == "S";
		if (first_is_lat == second_is_lat) {
			return failed("That needs one N or S value and one E or W value.");
		}
		if (!first_is_lat) {
			return checked(second, first);
		}
	}
	return checked(first, second);
}

// "38.14960 N, 79.07170 W"
String Gps::describe(double lat, double lon) {
	return vformat("%.5f %s, %.5f %s", std::fabs(lat), lat >= 0.0 ? "N" : "S", std::fabs(lon), lon >= 0.0 ? "E" : "W");
}

void Gps::_bind_methods() {
	STATIC(Gps, parse, "text");
	STATIC(Gps, describe, "lat", "lon");
}

// --- Remembering between runs ------------------------------------------------
//
// The small file that remembers everything lives in the app's own data folder, so
// replacing the program keeps it.

static std::string memory_path = "user://memory.json"; // kDefaultMemory, below

static String memory_file() { return String::utf8(memory_path.c_str()); }

static String on_disk(const String &path) { return ProjectSettings::get_singleton()->globalize_path(path); }

void AppMemory::set_path(const String &path) { memory_path = path.utf8().get_data(); }

// The app used to be called "GMRS Coverage Planner", and Godot names the data folder
// after the app. The first time the new name runs, the old file is copied over, once:
// a marker stops it coming back after Reset. The old folder is left as it was.
static const char *kDefaultMemory = "user://memory.json";
static const char *kOldName = "GMRS Coverage Planner";
static const char *kCarriedOver = "user://carried_over.txt";

static void carry_over_old_name() {
	if (memory_path != kDefaultMemory || FileAccess::file_exists(kCarriedOver)) {
		return;
	}
	const String here = on_disk("user://").trim_suffix("/").trim_suffix("\\");
	const String old_file = here.get_base_dir().path_join(kOldName).path_join("memory.json");
	if (!FileAccess::file_exists(String(kDefaultMemory)) && FileAccess::file_exists(old_file)) {
		DirAccess::copy_absolute(old_file, on_disk(kDefaultMemory));
	}
	const Ref<FileAccess> mark = FileAccess::open(kCarriedOver, FileAccess::WRITE);
	if (mark.is_valid()) {
		mark->store_string(String("Settings from ") + kOldName + " were looked for once.\n");
	}
}

// What was remembered, or an empty Dictionary if there is nothing usable.
Dictionary AppMemory::recall() {
	carry_over_old_name();
	const String path = memory_file();
	if (!FileAccess::file_exists(path)) {
		return Dictionary();
	}
	Ref<JSON> json;
	json.instantiate();
	if (json->parse(FileAccess::get_file_as_string(path)) != OK || json->get_data().get_type() != Variant::DICTIONARY) {
		return Dictionary();
	}
	return json->get_data();
}

// Writes a new file first and then swaps it in, so a crash or power cut halfway
// cannot damage the old one.
bool AppMemory::remember(const Dictionary &data) {
	const String path = memory_file();
	const Ref<FileAccess> file = FileAccess::open(path + String(".new"), FileAccess::WRITE);
	if (file.is_null()) {
		return false;
	}
	file->store_string(JSON::stringify(data, "\t", true, true));
	file->close();
	return DirAccess::rename_absolute(on_disk(path + String(".new")), on_disk(path)) == OK;
}

void AppMemory::forget() {
	const String path = memory_file();
	if (FileAccess::file_exists(path)) {
		DirAccess::remove_absolute(on_disk(path));
	}
}

// The names of the settings a class wants saved.
static PackedStringArray saved_names(Object *of) {
	PackedStringArray out;
	const TypedArray<Dictionary> list = ClassDBSingleton::get_singleton()->class_get_property_list(of->get_class(), true);
	for (int64_t k = 0; k < list.size(); k++) {
		const Dictionary p = list[k];
		if ((int64_t)p["usage"] & PROPERTY_USAGE_STORAGE) {
			out.push_back(p["name"]);
		}
	}
	return out;
}

// Every saved setting of an EnvSettings or StationConfig, as plain values for JSON.
Dictionary AppMemory::to_data(Object *from) {
	Dictionary data;
	ERR_FAIL_NULL_V(from, data);
	const PackedStringArray names = saved_names(from);
	for (int64_t k = 0; k < names.size(); k++) {
		const Variant value = from->get(names[k]);
		switch (value.get_type()) {
			case Variant::COLOR:
				data[names[k]] = Color(value).to_html();
				break;
			case Variant::VECTOR3: {
				const Vector3 v = value;
				Array list;
				list.push_back(v.x);
				list.push_back(v.y);
				list.push_back(v.z);
				data[names[k]] = list;
			} break;
			case Variant::BOOL:
			case Variant::INT:
			case Variant::FLOAT:
			case Variant::STRING:
				data[names[k]] = value;
				break;
			default:
				break;
		}
	}
	return data;
}

// The reverse. Settings that are missing or of the wrong kind keep their current
// value, and numbers are held within limits {"name": [low, high]}.
void AppMemory::apply_data(Object *to, const Dictionary &data, const Dictionary &limits) {
	ERR_FAIL_NULL(to);
	const PackedStringArray names = saved_names(to);
	for (int64_t k = 0; k < names.size(); k++) {
		const String key = names[k];
		const Variant value = data.get(key, Variant());
		const Variant::Type kind = to->get(key).get_type();
		double low = -kInf, high = kInf;
		if (limits.has(key)) {
			const Array range = limits[key];
			low = range[0];
			high = range[1];
		}
		if (kind == Variant::BOOL || kind == Variant::STRING) {
			if (value.get_type() == kind) {
				to->set(key, value);
			}
		} else if (kind == Variant::INT || kind == Variant::FLOAT) {
			if (is_float(value) && std::isfinite((double)value)) {
				const double held = clampd(value, low, high);
				if (kind == Variant::INT) {
					to->set(key, (int64_t)held);
				} else {
					to->set(key, held);
				}
			}
		} else if (kind == Variant::COLOR) {
			if (value.get_type() == Variant::STRING && Color::html_is_valid(value)) {
				to->set(key, Color::html(value));
			}
		} else if (kind == Variant::VECTOR3 && value.get_type() == Variant::ARRAY) {
			const Array list = value;
			if (list.size() == 3 && is_float(list[0]) && is_float(list[1]) && is_float(list[2])) {
				to->set(key, Vector3((double)list[0], (double)list[1], (double)list[2]).clampf((real_t)low, (real_t)high));
			}
		}
	}
}

// Keeps only pins that make sense, in case the file was edited by hand.
TypedArray<Dictionary> AppMemory::usable_pins(const Variant &saved) {
	TypedArray<Dictionary> pins;
	if (saved.get_type() != Variant::ARRAY) {
		return pins;
	}
	const Array list = saved;
	for (int64_t k = 0; k < list.size(); k++) {
		if (list[k].get_type() != Variant::DICTIONARY) {
			continue;
		}
		const Dictionary pin = list[k];
		const Variant lat = pin.get("lat", Variant()), lon = pin.get("lon", Variant());
		if (is_float(lat) && is_float(lon) && std::fabs((double)lat) <= 90.0 && std::fabs((double)lon) <= 180.0) {
			Dictionary d;
			d["name"] = pin.get("name", "Pin").stringify();
			d["lat"] = lat;
			d["lon"] = lon;
			pins.push_back(d);
		}
	}
	return pins;
}

void AppMemory::_bind_methods() {
	STATIC(AppMemory, recall);
	STATIC(AppMemory, remember, "data");
	STATIC(AppMemory, forget);
	STATIC(AppMemory, to_data, "from");
	STATIC(AppMemory, apply_data, "to", "data", "limits");
	STATIC(AppMemory, usable_pins, "saved");
#ifdef RADIOPROP_TEST_API
	STATIC(AppMemory, set_path, "path");
#endif
}
