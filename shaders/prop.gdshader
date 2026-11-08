shader_type spatial;
render_mode cull_disabled;
// Cave props (scripts/props.gd): MultiMesh instances of small procedural meshes.
// Vertex colour r = height along the prop (0 base .. 1 tip), g = glow mask.
// INSTANCE_CUSTOM: r = sway phase, g = tint variation. Everything else is style data.

uniform vec4 body : source_color = vec4(0.2, 0.4, 0.3, 1.0);
uniform vec4 tip : source_color = vec4(0.4, 0.8, 0.6, 1.0);
uniform vec4 glow : source_color = vec4(1.0);
uniform float emission = 0.0;   // glow-masked parts (caps, bulbs, crystals)
uniform float tip_glow = 0.0;   // body->tip gradient lit up (grass tips)
uniform float sway = 0.05;      // wind, in prop heights
uniform float rough = 0.7;

varying float v_h;
varying float v_g;
varying float v_var;

void vertex() {
	v_h = COLOR.r;
	v_g = COLOR.g;
	v_var = INSTANCE_CUSTOM.g;
	float ph = INSTANCE_CUSTOM.r * 6.2831;
	float h = abs(VERTEX.y);
	float w = sin(TIME * 1.1 + ph) * 0.7 + sin(TIME * 2.3 + ph * 1.7) * 0.3;
	VERTEX.x += w * sway * h * h;
	VERTEX.z += cos(TIME * 0.9 + ph) * sway * 0.4 * h * h;
}

void fragment() {
	vec3 c = mix(body.rgb, tip.rgb, v_h) * (0.85 + 0.3 * v_var);
	ALBEDO = c;
	ROUGHNESS = rough;
	float pulse = 0.85 + 0.15 * sin(TIME * 1.7 + v_var * 12.0);
	EMISSION = glow.rgb * emission * v_g * pulse + tip.rgb * tip_glow * v_h * v_h;
}
