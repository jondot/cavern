shader_type spatial;
render_mode unshaded, shadows_disabled;
// Far cave wall / sky behind everything: vertical gradient, drifting clouds or mist,
// twinkling points (stars, spores, distant lamps). Fog still applies, which is what
// sells the depth.

uniform vec4 top : source_color = vec4(0.0, 0.0, 0.05, 1.0);
uniform vec4 bottom : source_color = vec4(0.05, 0.0, 0.1, 1.0);
uniform vec4 cloud_color : source_color = vec4(1.0);
uniform float clouds = 0.0;
uniform float stars = 0.0;
uniform float energy = 1.0;
uniform vec2 span = vec2(-40.0, 10.0); // world y of bottom / top edge

varying vec3 wp;

void vertex() { wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; }

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), f.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), f.x), f.y);
}
float fbm(vec2 p) { float v = 0.0, a = 0.5; for (int i = 0; i < 5; i++) { v += a * noise(p); p *= 2.07; a *= 0.5; } return v; }

void fragment() {
	float t = clamp((wp.y - span.x) / (span.y - span.x), 0.0, 1.0);
	vec3 c = mix(bottom.rgb, top.rgb, t);
	if (clouds > 0.0) {
		float n = fbm(wp.xy * 0.18 + vec2(TIME * 0.015, 0.0));
		n = smoothstep(0.45, 0.85, n);
		c = mix(c, cloud_color.rgb, n * clouds);
	}
	if (stars > 0.0) {
		vec2 cell = floor(wp.xy * 6.0);
		float h = hash(cell);
		if (h > 1.0 - 0.01 * stars) {
			vec2 f = fract(wp.xy * 6.0) - 0.5;
			float d = 1.0 - smoothstep(0.0, 0.18, length(f));
			c += cloud_color.rgb * d * (0.6 + 0.4 * sin(TIME * 2.0 + h * 50.0)) * 2.0;
		}
	}
	ALBEDO = c * energy;
}
