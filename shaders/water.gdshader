shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, shadows_disabled;
// A water volume seen through the glass front of the diorama (hazards.gd draws a front face and
// a deeper back face). The surface is a wavy line that moves with TIME; caustics drift with the
// current. Colours come from the style's zone.* keys.

uniform vec4 body_color : source_color = vec4(0.1, 0.4, 0.7, 0.4);
uniform vec4 surface_color : source_color = vec4(0.7, 0.9, 1.0, 1.0);
uniform float surface_y = 0.0;     // world-space y (m) of the still water line
uniform vec2 flow = vec2(0.0);     // caustic drift direction
uniform float emission = 0.3;
uniform float depth_mul = 1.0;     // the back face is denser
uniform float wave = 0.025;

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
	float w = wave * sin(wp.x * 9.0 + TIME * 2.2) + wave * 0.6 * sin(wp.x * 17.0 - TIME * 3.1);
	float depth = surface_y + w - wp.y;          // > 0 under the water line
	if (depth < 0.0) discard;
	vec2 uv = wp.xy * 3.0 - flow * TIME * 3.0;
	// caustics: thin bright ridges where two drifting noise fields cross their mid level
	float n = noise(uv) * 0.6 + noise(uv * 2.1 + vec2(3.1, 7.7) + TIME * 0.3) * 0.4;
	float caustic = (1.0 - smoothstep(0.0, 0.05, abs(n - 0.5))) * exp(-depth * 1.5);
	float foam = (1.0 - smoothstep(0.0, 0.03, depth)) / depth_mul;   // the back face's line is faint
	vec3 col = mix(body_color.rgb / depth_mul, surface_color.rgb, clamp(foam + caustic * 0.3, 0.0, 1.0));
	ALBEDO = col;
	ROUGHNESS = 0.1;
	SPECULAR = 0.8;
	EMISSION = col * (emission + foam * 1.5 + caustic * 0.2);
	ALPHA = clamp(body_color.a * depth_mul + foam * 0.5 + depth * 0.08, 0.0, 0.9);
}
