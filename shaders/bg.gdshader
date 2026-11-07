shader_type canvas_item;
// Cave air: vertical gradient + optional stars/dust + optional perspective-free grid.

uniform vec4 top : source_color = vec4(0.0, 0.0, 0.1, 1.0);
uniform vec4 bottom : source_color = vec4(0.1, 0.0, 0.2, 1.0);
uniform vec4 grid_color : source_color = vec4(1.0, 0.2, 0.6, 1.0);
uniform float stars = 0.0;
uniform float grid = 0.0;
uniform vec2 map_size = vec2(2000.0, 1500.0);
varying vec2 wpos;

void vertex() { wpos = (MODEL_MATRIX * vec4(VERTEX, 0.0, 1.0)).xy; }
float hash(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }

void fragment() {
	float t = clamp(wpos.y / map_size.y, 0.0, 1.0);
	vec3 c = mix(top.rgb, bottom.rgb, t);
	if (stars > 0.0) {
		vec2 cell = floor(wpos / 6.0);
		float h = hash(cell);
		if (h > 1.0 - 0.004 * stars) c += vec3(0.6 + 0.4 * sin(TIME * 2.0 + h * 50.0)) * 0.7;
	}
	if (grid > 0.0) {
		vec2 g = abs(fract(wpos / 64.0) - 0.5);
		float l = smoothstep(0.46, 0.5, max(g.x, g.y));
		c = mix(c, grid_color.rgb, l * grid * (0.25 + 0.75 * t));
	}
	COLOR = vec4(c, 1.0);
}
