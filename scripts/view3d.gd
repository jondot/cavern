class_name View3D
extends SubViewportContainer
## A 3D view (match cell, menu preview) that renders at the screen's real pixels.
##
## The project stretches the UI with `canvas_items` from a 1280x720 base, so a stretched
## SubViewportContainer gets a SubViewport sized in *base* units: at 2560x1440 full screen every
## cell rendered at half resolution and was scaled up (blurry). Here the container is made
## `pixel_scale` times bigger and drawn at 1/`pixel_scale`, so one viewport pixel = one screen pixel.
## The Resolution setting (`render_scale`) then lowers the 3D resolution with the engine's own
## upscaler (FSR 1 on Forward+, bilinear on the Compatibility renderer).

var vp := SubViewport.new()


func _init() -> void:
	stretch = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(vp)


func _ready() -> void:
	get_parent().resized.connect(fit)
	get_tree().root.size_changed.connect(fit)
	App.display_changed.connect(apply_settings)
	App.style_changed.connect(apply_settings)   # quality changes come through here
	apply_settings()
	fit()


static func pixel_scale(node: Node) -> float:
	## Screen pixels per UI unit (1 in a 1280-wide window, 2 at 2560 full screen).
	var vis := node.get_viewport().get_visible_rect().size
	var win := Vector2(node.get_window().size)
	if vis.x <= 0.0 or vis.y <= 0.0 or win.x <= 0.0:
		return 1.0
	return clampf(minf(win.x / vis.x, win.y / vis.y), 0.25, 8.0)


func fit() -> void:
	var parent := get_parent() as Control
	if parent == null:
		return
	var s := pixel_scale(self)
	var px := Vector2i((parent.size * s).round())
	if px.x < 2 or px.y < 2:
		return
	position = Vector2.ZERO
	scale = Vector2.ONE / s
	size = Vector2(px)
	vp.size = px


func apply_settings() -> void:
	var rs := clampf(float(App.settings.get("render_scale", 1.0)), 0.25, 1.0)
	vp.scaling_3d_scale = rs
	var gl := RenderingServer.get_current_rendering_method() == "gl_compatibility"
	vp.scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR if rs < 1.0 and not gl else Viewport.SCALING_3D_MODE_BILINEAR
	vp.msaa_3d = Viewport.MSAA_2X if Look.high_quality() else Viewport.MSAA_DISABLED
