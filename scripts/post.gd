class_name Post
## Builds/updates the style-driven post-processing material.

const SHADER := preload("res://shaders/post.gdshader")


static func make_rect() -> ColorRect:
	var r := ColorRect.new()
	r.set_anchors_preset(Control.PRESET_FULL_RECT)
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var m := ShaderMaterial.new()
	m.shader = SHADER
	r.material = m
	r.resized.connect(func(): m.set_shader_parameter("rect_px", r.size))
	return r


static func apply(r: ColorRect, for_menu := false) -> void:
	var m: ShaderMaterial = r.material
	# menus keep the mood (scanlines, tint, curvature) but skip resolution-eating effects
	m.set_shader_parameter("pixel_size", 1.0 if for_menu else App.num("post.pixel", 1.0))
	m.set_shader_parameter("levels", 0.0 if for_menu else App.num("post.levels", 0.0))
	m.set_shader_parameter("scan", App.num("post.scan", 0.0) * (0.5 if for_menu else 1.0))
	m.set_shader_parameter("curve", App.num("post.curve", 0.0))
	m.set_shader_parameter("vignette", App.num("post.vignette", 0.0))
	m.set_shader_parameter("bloom", App.num("post.bloom", 0.0) * (0.5 if for_menu else 1.0))
	m.set_shader_parameter("chroma", App.num("post.chroma", 0.0))
	m.set_shader_parameter("mono", App.num("post.mono", 0.0))
	m.set_shader_parameter("mono_color", App.col("post.mono_color", Color.WHITE))
	m.set_shader_parameter("grain", App.num("post.grain", 0.0))
	m.set_shader_parameter("rect_px", r.size)
