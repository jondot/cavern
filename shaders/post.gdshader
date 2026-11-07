shader_type canvas_item;
// Full-screen post stack, driven entirely by style JSON:
// pixelate -> chroma -> bloom -> palette quantize -> mono -> scanlines -> curvature -> vignette -> grain

uniform sampler2D screen_tex : hint_screen_texture, filter_linear, repeat_disable;
uniform float pixel_size = 1.0;
uniform float levels = 0.0;
uniform float scan = 0.0;
uniform float curve = 0.0;
uniform float vignette = 0.0;
uniform float bloom = 0.0;
uniform float chroma = 0.0;
uniform float mono = 0.0;
uniform vec4 mono_color : source_color = vec4(1.0);
uniform float grain = 0.0;
uniform vec2 rect_px = vec2(1280.0, 720.0); // size of this post rect in screen pixels

const float BAYER[16] = float[](0.,8.,2.,10.,12.,4.,14.,6.,3.,11.,1.,9.,15.,7.,13.,5.);

vec2 warp(vec2 uv) {
	vec2 c = uv * 2.0 - 1.0;
	c *= 1.0 + curve * dot(c.yx, c.yx) * 0.5;
	return c * 0.5 + 0.5;
}

float hash(vec2 p) { return fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453); }

void fragment() {
	vec2 res = 1.0 / SCREEN_PIXEL_SIZE;
	vec2 luv = curve > 0.0 ? warp(UV) : UV;   // local to this rect (one CRT per split-screen cell)
	vec2 uv = SCREEN_UV + (luv - UV) * rect_px * SCREEN_PIXEL_SIZE;
	if (luv.x < 0.0 || luv.y < 0.0 || luv.x > 1.0 || luv.y > 1.0) {
		COLOR = vec4(0.0, 0.0, 0.0, 1.0);
	} else {
		vec2 px = uv * res;
		vec2 suv = uv;
		if (pixel_size > 1.0) {
			px = (floor(px / pixel_size) + 0.5) * pixel_size;
			suv = px / res;
		}
		vec3 c;
		if (chroma > 0.0) {
			vec2 d = (luv - 0.5) * chroma;
			c = vec3(texture(screen_tex, suv + d).r, texture(screen_tex, suv).g, texture(screen_tex, suv - d).b);
		} else {
			c = texture(screen_tex, suv).rgb;
		}
		if (bloom > 0.0) {
			vec3 acc = vec3(0.0);
			for (int i = 0; i < 12; i++) {
				float a = float(i) * 0.5236;
				vec2 o = vec2(cos(a), sin(a)) * SCREEN_PIXEL_SIZE;
				acc += max(texture(screen_tex, suv + o * 3.0).rgb - 0.35, 0.0);
				acc += max(texture(screen_tex, suv + o * 9.0).rgb - 0.35, 0.0) * 0.7;
				acc += max(texture(screen_tex, suv + o * 20.0).rgb - 0.35, 0.0) * 0.4;
			}
			c += acc / 12.0 * bloom;
		}
		if (levels > 1.0) {
			ivec2 b = ivec2(mod(floor(px / max(pixel_size, 1.0)), 4.0));
			float th = (BAYER[b.y * 4 + b.x] / 16.0 - 0.5) / levels;
			c = floor((c + th) * levels + 0.5) / levels;
		}
		if (mono > 0.0) {
			float l = dot(c, vec3(0.3, 0.59, 0.11));
			c = mix(c, mono_color.rgb * l * 1.6, mono);
		}
		if (scan > 0.0) {
			float s = 0.5 + 0.5 * sin(SCREEN_UV.y * res.y * 3.14159);
			c *= 1.0 - scan * (1.0 - s);
		}
		if (vignette > 0.0) {
			vec2 v = luv - 0.5;
			c *= 1.0 - vignette * dot(v, v) * 2.5;
		}
		if (grain > 0.0) {
			c += (hash(px + fract(TIME) * 100.0) - 0.5) * grain;
		}
		COLOR = vec4(c, 1.0);
	}
}
