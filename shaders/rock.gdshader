shader_type canvas_item;
// Rock fill. Pattern is picked per style:
// 0 flat, 1 Amiga strata+dither, 2 ink hatching, 3 synth grid, 4 phosphor banding

uniform vec4 fill_a : source_color = vec4(0.5, 0.35, 0.2, 1.0);
uniform vec4 fill_b : source_color = vec4(0.25, 0.15, 0.08, 1.0);
uniform vec4 line_c : source_color = vec4(1.0);
uniform int pattern = 0;
uniform float scale = 1.0;
varying vec2 wpos;

void vertex() { wpos = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy; }

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float vnoise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) { float v = 0.0, a = 0.5; for (int i = 0; i < 4; i++) { v += a * vnoise(p); p *= 2.03; a *= 0.5; } return v; }

void fragment() {
	vec2 p = wpos / scale;
	vec3 c = fill_a.rgb;
	if (pattern == 1) {
		float n = fbm(p * 0.012 + vec2(0.0, p.y * 0.004)) + 0.25 * sin(p.y * 0.05 + fbm(p * 0.02) * 6.0);
		vec2 cell = floor(p / 3.0);
		float d = hash(cell) * 0.25;
		float t = clamp(n + d - 0.15, 0.0, 1.0);
		t = floor(t * 4.0) / 3.0;
		c = mix(fill_b.rgb, fill_a.rgb, t);
	} else if (pattern == 2) {
		float h = abs(fract((p.x + p.y) / 9.0) - 0.5);
		float n = fbm(p * 0.01);
		c = fill_a.rgb;
		if (h < 0.07 && n > 0.45) c = line_c.rgb;
	} else if (pattern == 3) {
		vec2 g = abs(fract(p / 48.0) - 0.5);
		float l = step(0.47, max(g.x, g.y));
		c = mix(fill_a.rgb, fill_b.rgb, fbm(p * 0.005));
		c = mix(c, line_c.rgb * 0.5, l * 0.6);
	} else if (pattern == 4) {
		float n = fbm(p * 0.015);
		c = mix(fill_b.rgb, fill_a.rgb, step(0.5, fract(p.y / 6.0)) * n);
	}
	COLOR = vec4(c, 1.0);
}
