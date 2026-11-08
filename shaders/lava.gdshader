shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, shadows_disabled, unshaded, fog_disabled;
// Molten rock: slow-flowing emissive noise with a dark crust and a bright churning surface line.
// Colours come from the style's zone.lava / zone.lava_glow; hazards.gd adds the light and embers.

uniform vec4 body_color : source_color = vec4(0.9, 0.25, 0.05, 1.0);
uniform vec4 glow_color : source_color = vec4(1.0, 0.7, 0.2, 1.0);
uniform float surface_y = 0.0;
uniform float emission = 3.0;
uniform float depth_mul = 1.0;

varying vec3 wp;

float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1, 0)), u.x), mix(hash(i + vec2(0, 1)), hash(i + vec2(1, 1)), u.x), u.y);
}

void vertex() {
	wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float w = 0.03 * sin(wp.x * 6.0 + TIME * 1.3) + 0.015 * sin(wp.x * 15.0 - TIME * 2.0);
	float depth = surface_y + w - wp.y;
	if (depth < 0.0) discard;
	vec2 uv = wp.xy * 2.2 + vec2(TIME * 0.05, TIME * 0.12);
	float n = noise(uv) * 0.6 + noise(uv * 2.7 - TIME * 0.1) * 0.4;
	float crust = smoothstep(0.45, 0.7, n);
	float edge = 1.0 - smoothstep(0.0, 0.05, depth);
	vec3 hot = mix(body_color.rgb, glow_color.rgb, clamp(1.0 - crust + edge, 0.0, 1.0));
	vec3 col = mix(hot, body_color.rgb * 0.25, crust * 0.7);
	float e = emission * (0.6 + 0.4 * (1.0 - crust) + edge * 1.5) / depth_mul;
	ALBEDO = col * e;
	ALPHA = clamp(0.88 * depth_mul, 0.0, 0.97);
}
