shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;
// Soft light shaft (scripts/props.gd): an additive quad behind the play plane, soft at the sides
// and both ends, with slow drifting streaks. The rock in front masks it naturally.

uniform vec4 color : source_color = vec4(1.0);
uniform float alpha = 0.1;
instance uniform float phase = 0.0;

void fragment() {
	float x = UV.x;
	float side = smoothstep(0.0, 0.4, x) * smoothstep(1.0, 0.6, x);
	float ends = smoothstep(0.0, 0.3, UV.y) * smoothstep(1.0, 0.45, UV.y);
	float t = TIME * 0.15 + phase * 10.0;
	float streak = 0.55 + 0.25 * sin(x * 19.0 + t) + 0.2 * sin(x * 7.0 - t * 1.3 + phase * 4.0);
	float breathe = 0.8 + 0.2 * sin(TIME * 0.4 + phase * 6.2831);
	ALBEDO = color.rgb;
	ALPHA = clamp(alpha * side * ends * streak * breathe, 0.0, 1.0);
}
