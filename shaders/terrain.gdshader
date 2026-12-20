shader_type spatial;
// VERTEX and NORMAL are in world space (meters), not relative to the tile.
render_mode world_vertex_coords, cull_back, specular_disabled;

// One layer of the land: the whole map coarsely, or a sharp patch where the
// camera is. Sample (0, 0) of height_map is at world x, z = origin, and samples
// are cell_m apart.
uniform sampler2D height_map : filter_nearest, repeat_disable;
uniform float cell_m = 10.0;
uniform vec2 origin = vec2(0.0);
// Left out: the area the sharp patch draws instead (x0, z0, x1, z1).
uniform vec4 hole = vec4(1.0, 1.0, 0.0, 0.0);
uniform float elevation_min = 0.0;
uniform float elevation_max = 1.0;
uniform float contour_interval = 20.0;
uniform bool show_contours = true;
uniform bool show_grid = true;
uniform float grid_m = 1609.344;  // one mile; a heavier line every fifth

// Land cover classes from vegetation.gd: 1 woods, 2 suburban, 3 urban, 4 water.
uniform sampler2D cover_map : filter_nearest, repeat_disable;
uniform vec2 map_size = vec2(1.0);
uniform bool show_cover = true;

// Coverage overlay: signal in dBm and line-of-sight status per grid square.
uniform int coverage_mode = 0;  // 0 off, 1 signal level, 2 line of sight only
uniform sampler2D coverage_dbm : filter_linear, repeat_disable;
uniform sampler2D coverage_los : filter_nearest, repeat_disable;
uniform vec4 coverage_area = vec4(0.0, 0.0, 1.0, 1.0);  // x, z, width, depth
uniform float sensitivity = -115.0;
uniform vec3 tier_margins = vec3(20.0, 6.0, 0.0);       // strong, usable, marginal
uniform float coverage_opacity = 0.65;
uniform bool hatch_shadow = true;
uniform float coverage_fade = 1.0;                      // dims stale results

varying vec3 ground;

float height_at(ivec2 p) {
	return texelFetch(height_map, p, 0).r;
}

void vertex() {
	// Which grid sample is this corner? Corners past the edge of the map are
	// pulled back onto it, which folds away the unused part of edge tiles.
	ivec2 last = textureSize(height_map, 0) - 1;
	ivec2 p = clamp(ivec2(round((VERTEX.xz - origin) / cell_m)), ivec2(0), last);
	VERTEX.xz = origin + vec2(p) * cell_m;
	VERTEX.y = height_at(p);
	// Slope from the neighboring samples on each side.
	ivec2 a = max(p - ivec2(1), ivec2(0));
	ivec2 b = min(p + ivec2(1), last);
	float slope_x = (height_at(ivec2(b.x, p.y)) - height_at(ivec2(a.x, p.y))) / (float(b.x - a.x) * cell_m);
	float slope_z = (height_at(ivec2(p.x, b.y)) - height_at(ivec2(p.x, a.y))) / (float(b.y - a.y) * cell_m);
	NORMAL = normalize(vec3(-slope_x, 1.0, -slope_z));
	ground = VERTEX;
}

// 1 on a line at every multiple of `spacing`, 0 elsewhere. Lines stay `width`
// pixels wide and fade out where they would crowd together.
float line(float value, float spacing, float width) {
	float v = value / spacing;
	float per_pixel = max(fwidth(v), 1e-6);
	float to_line = abs(fract(v - 0.5) - 0.5) / per_pixel;
	return (1.0 - smoothstep(width * 0.5, width * 0.5 + 1.0, to_line)) * (1.0 - smoothstep(0.05, 0.14, per_pixel));
}

void fragment() {
	if (ground.x > hole.x && ground.x < hole.z && ground.z > hole.y && ground.z < hole.w) {
		discard;
	}
	// Map-style colors: green lowland, tan slopes, pale summits.
	float range = elevation_max - elevation_min;
	float t = range > 1.0 ? (ground.y - elevation_min) / range : 0.12;
	vec3 color = mix(vec3(0.17, 0.30, 0.15), vec3(0.38, 0.44, 0.22), smoothstep(0.0, 0.35, t));
	color = mix(color, vec3(0.50, 0.42, 0.28), smoothstep(0.3, 0.65, t));
	color = mix(color, vec3(0.74, 0.71, 0.66), smoothstep(0.65, 1.0, t));
	if (show_cover) {
		int kind = int(round(texture(cover_map, ground.xz / map_size + 0.5).r * 255.0));
		if (kind == 1) {
			color = mix(color, vec3(0.10, 0.22, 0.11), 0.6);
		} else if (kind == 2) {
			color = mix(color, vec3(0.62, 0.50, 0.50), 0.6);
		} else if (kind == 3) {
			color = mix(color, vec3(0.62, 0.36, 0.36), 0.75);
		} else if (kind == 4) {
			color = vec3(0.20, 0.36, 0.55);
		}
	}

	if (coverage_mode > 0) {
		vec2 uv = (ground.xz - coverage_area.xy) / coverage_area.zw;
		if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0) {
			float margin = texture(coverage_dbm, uv).r - sensitivity;
			float status = texture(coverage_los, uv).r * 255.0;  // 0 clear, 1 partial, 2 blocked
			vec3 tier;
			float strength = coverage_opacity * coverage_fade;
			if (coverage_mode == 2) {
				tier = status < 0.5 ? vec3(0.30, 0.75, 0.95) : (status < 1.5 ? vec3(0.55, 0.62, 0.95) : vec3(0.12, 0.10, 0.16));
			} else if (margin >= tier_margins.x) {
				tier = vec3(0.18, 0.80, 0.44);
			} else if (margin >= tier_margins.y) {
				tier = vec3(0.95, 0.85, 0.25);
			} else if (margin >= tier_margins.z) {
				tier = vec3(0.95, 0.50, 0.15);
			} else {
				tier = vec3(0.16, 0.12, 0.18);
				strength *= 0.75;
			}
			// Diagonal stripes: no line of sight, so any signal here got
			// around a hill. Their width is fixed on screen.
			if (coverage_mode == 1 && hatch_shadow && status > 1.5 && margin >= tier_margins.z) {
				float stripe = step(0.5, fract((FRAGCOORD.x + FRAGCOORD.y) / 9.0));
				tier *= mix(1.0, 0.72, stripe);
			}
			color = mix(color, tier, strength);
		}
	}

	if (show_contours && range > 1.0) {
		color = mix(color, vec3(0.16, 0.10, 0.05), 0.40 * line(ground.y, contour_interval, 1.0));
		color = mix(color, vec3(0.16, 0.10, 0.05), 0.45 * line(ground.y, contour_interval * 5.0, 1.6));
	}
	if (show_grid) {
		float unit = max(line(ground.x, grid_m, 1.0), line(ground.z, grid_m, 1.0));
		float fifth = max(line(ground.x, grid_m * 5.0, 2.0), line(ground.z, grid_m * 5.0, 2.0));
		color = mix(color, vec3(0.92, 0.96, 1.0), max(0.22 * unit, 0.4 * fifth));
	}
	ALBEDO = pow(color, vec3(2.2));  // the colors above are sRGB; lighting needs linear
	ROUGHNESS = 1.0;
}
