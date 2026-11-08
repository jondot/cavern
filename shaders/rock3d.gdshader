shader_type spatial;
// Extruded cave rock. Every look is uniforms from the style JSON:
// cap (face toward camera) vs wall (tunnel sides), procedural world-space noise,
// strata bands, a seam grid (voxel blocks / hull panels / cut paper), bump, rim light,
// and a depth fade toward a colour for parallax layers.

uniform vec4 cap : source_color = vec4(0.5, 0.5, 0.5, 1.0);
uniform vec4 cap_b : source_color = vec4(0.3, 0.3, 0.3, 1.0);
uniform vec4 wall : source_color = vec4(0.5, 0.5, 0.5, 1.0);
uniform vec4 wall_b : source_color = vec4(0.3, 0.3, 0.3, 1.0);
uniform float noise_scale = 3.0;
uniform float bump = 0.4;
uniform float rough = 0.85;
uniform float metal = 0.0;
uniform float strata = 0.0;
uniform float grid = 0.0;
uniform float grid_size = 0.25;
uniform float grid_width = 0.035; // half-width of a seam, as a fraction of a block
uniform vec4 grid_color : source_color = vec4(1.0);
uniform float grid_emission = 0.0;
uniform float rim = 0.0;
uniform vec4 rim_color : source_color = vec4(1.0);
uniform float emission = 0.0;
uniform float depth_fade = 0.0;
uniform vec4 fade_color : source_color = vec4(0.0, 0.0, 0.0, 1.0);
// optional extras (0 = off, so styles opt in): glowing veins on the faces toward the camera,
// moss on upward-facing tunnel floors, a tint on downward-facing ceilings
uniform float veins = 0.0;
uniform vec4 vein_color : source_color = vec4(0.4, 1.0, 0.9, 1.0);
uniform float vein_scale = 1.5;
uniform float vein_width = 0.06;
uniform float vein_emission = 1.0;
uniform float moss = 0.0;
uniform vec4 moss_color : source_color = vec4(0.2, 0.5, 0.35, 1.0);
uniform float moss_emission = 0.0;
uniform float under = 0.0;
uniform vec4 under_color : source_color = vec4(0.0, 0.0, 0.0, 1.0);

varying vec3 wp;
varying vec3 wn;

void vertex() {
	wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wn = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

float hash(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float noise(vec3 x) {
	vec3 i = floor(x);
	vec3 f = fract(x);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash(i), hash(i + vec3(1, 0, 0)), f.x),
	               mix(hash(i + vec3(0, 1, 0)), hash(i + vec3(1, 1, 0)), f.x), f.y),
	           mix(mix(hash(i + vec3(0, 0, 1)), hash(i + vec3(1, 0, 1)), f.x),
	               mix(hash(i + vec3(0, 1, 1)), hash(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

float fbm(vec3 p) {
	float v = 0.0, a = 0.5;
	for (int i = 0; i < 4; i++) { v += a * noise(p); p = p * 2.03 + vec3(1.7, 9.2, 3.1); a *= 0.5; }
	return v;
}

float field(vec3 p) {
	float n = fbm(p * noise_scale);
	if (strata > 0.0) {
		float s = sin((p.y + n * 0.35) * 18.0) * 0.5 + 0.5;
		n = mix(n, s * 0.7 + n * 0.3, strata);
	}
	return n;
}

void fragment() {
	float capness = smoothstep(0.55, 0.95, wn.z);
	float n = field(wp);

	vec3 cap_c = mix(cap_b.rgb, cap.rgb, n);
	vec3 wall_c = mix(wall_b.rgb, wall.rgb, n);
	vec3 col = mix(wall_c, cap_c, capness);

	// moss on floors (walls facing up), shade under ceilings
	float mossy = 0.0;
	if (moss > 0.0) {
		float up = smoothstep(0.15, 0.7, wn.y) * (1.0 - capness);
		mossy = up * smoothstep(0.3, 0.55, noise(wp * noise_scale * 2.7 + vec3(3.1)) * 0.6 + n * 0.5) * moss;
		col = mix(col, moss_color.rgb * (0.8 + 0.4 * n), mossy);
	}
	if (under > 0.0) {
		float dn = smoothstep(0.15, 0.7, -wn.y) * (1.0 - capness);
		col = mix(col, under_color.rgb, dn * under);
	}
	float vein = 0.0;
	if (veins > 0.0) {
		vec3 vp = wp * vein_scale;
		float r = 1.0 - abs(2.0 * fbm(vp) - 1.0);
		float aa = fwidth(r) * 1.2 + 0.001;
		vein = smoothstep(1.0 - vein_width - aa, 1.0 - vein_width * 0.3, r);
		vein *= smoothstep(0.42, 0.62, noise(vp * 0.45 + vec3(7.3, 1.1, 4.2)));   // broken, not a net
		vein *= veins * (0.75 + 0.25 * sin(TIME * 0.7 + wp.x * 1.3 + wp.y * 0.9));
		col = mix(col, vein_color.rgb, vein * 0.6);
	}

	// seam grid, triplanar so caps and tunnel walls share one lattice
	float seam = 0.0;
	if (grid > 0.0) {
		vec3 g = abs(fract(wp / grid_size) - 0.5);
		vec3 w = abs(wn);
		w /= (w.x + w.y + w.z);
		float d = w.z * max(g.x, g.y) + w.x * max(g.y, g.z) + w.y * max(g.x, g.z);
		float aa = fwidth(d) * 1.5;
		seam = smoothstep(0.5 - grid_width - aa, 0.5 - grid_width, d) * grid;
		// per-block shade variation (voxels / panels)
		float cell = hash(floor(wp / grid_size));
		col *= 0.82 + 0.36 * cell * grid;
		col = mix(col, grid_color.rgb, seam);
	}

	// bump from the noise gradient (world space -> view space)
	if (bump > 0.0) {
		float e = 0.02;
		vec3 gr = vec3(field(wp + vec3(e, 0, 0)) - n, field(wp + vec3(0, e, 0)) - n, field(wp + vec3(0, 0, e)) - n) / e;
		gr -= wn * dot(gr, wn);
		vec3 nw = normalize(wn - gr * bump * 0.08);
		NORMAL = normalize((VIEW_MATRIX * vec4(nw, 0.0)).xyz);
	}

	float fade = clamp(depth_fade, 0.0, 1.0);
	ALBEDO = mix(col, fade_color.rgb, fade);
	ROUGHNESS = rough;
	METALLIC = metal;
	vec3 em = grid_color.rgb * seam * grid_emission + col * emission
		+ vein_color.rgb * vein * vein_emission + moss_color.rgb * mossy * moss_emission;
	if (rim > 0.0) {
		float fr = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
		em += rim_color.rgb * fr * rim;
	}
	EMISSION = mix(em, fade_color.rgb * emission, fade);
}
