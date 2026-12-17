extends Node
## Renders the level-picker pictures: every built-in map, built in 3D exactly as in a match
## (its own style, rock, props, pads, crates, hazards), framed whole from far back, saved to
## `maps/thumbs/<id>-v<version>.webp`. MapThumb shows these; maps without one are drawn from JSON.
## Needs a display: `./run.sh thumbs` (xvfb on Linux). Env THUMB_ONLY=<id> renders one map.

const LevelScript := preload("res://scripts/level.gd")
const StageScript := preload("res://scripts/stage.gd")
const LONG := 520   # px on the long side; the picture has the map's own shape (no empty space around it)
const FOV := 30.0

var vp: SubViewport
var stage: Node3D
var cam: Camera3D


func _ready() -> void:
	var main := get_parent()
	if main.current:
		main.current.queue_free()   # the menu's own preview would only cost time
		main.current = null
	App.settings["quality"] = "high"
	vp = SubViewport.new()
	vp.own_world_3d = true
	vp.msaa_3d = Viewport.MSAA_4X
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(vp)
	stage = StageScript.new()
	vp.add_child(stage)
	cam = Camera3D.new()
	cam.fov = FOV
	vp.add_child(cam)
	cam.make_current()
	_run.call_deferred()


func _run() -> void:
	var dir := OS.get_environment("THUMB_DIR") if OS.get_environment("THUMB_DIR") != "" else ProjectSettings.globalize_path("res://maps/thumbs")
	DirAccess.make_dir_recursive_absolute(dir)
	var only := OS.get_environment("THUMB_ONLY")
	var n := 0
	for m in App.maps.duplicate():
		if not str(m["path"]).begins_with("res://") or (only != "" and m["id"] != only):
			continue
		var d = JSON.parse_string(FileAccess.get_file_as_string(m["path"]))
		if not App.validate_map(d):
			continue
		await _render(d, "%s/%s-v%d.webp" % [dir, d["id"], int(d.get("version", 1))])
		n += 1
	print("THUMBS ", n)
	Sound.quit()


func _render(d: Dictionary, path: String) -> void:
	var i := App.style_id_index(str(d.get("style", "")))
	App.set_style(i if i >= 0 else App.style_id_index(App.MAIN_STYLE))
	var level: Node = LevelScript.new()
	level.foreground = false   # layers in front of the plane would hide the cave from this far back
	vp.add_child(level)
	level.build(d)
	stage.build(level.size)
	# frame the whole map; the style's fog and light are set for this distance, not the match's
	var sz: Vector2 = level.size
	var aspect := clampf(sz.x / sz.y, 0.35, 3.0)
	vp.size = Vector2i(LONG, roundi(LONG / aspect)) if aspect >= 1.0 else Vector2i(roundi(LONG * aspect), LONG)
	var ext := maxf(sz.y, sz.x / aspect) * Look.K
	var dist := ext / 2.0 / tan(deg_to_rad(FOV / 2.0))
	cam.far = dist + 80.0
	cam.position = Look.to3(sz / 2.0) + Vector3(0, 0, dist)
	cam.look_at(Look.to3(sz / 2.0), Vector3.UP)
	for _f in 8:
		await get_tree().process_frame
	Look.configure_environment(stage.env, stage.attrs, dist)
	stage.key.directional_shadow_max_distance = dist + 30.0
	# volumetric fog builds up from the camera: thin it so the haze in front of the cave stays as thick as in play
	stage.env.volumetric_fog_enabled = false
	await get_tree().create_timer(0.8).timeout
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	img.resize(img.get_width() * 3 / 4, img.get_height() * 3 / 4, Image.INTERPOLATE_LANCZOS)   # rendered big for clean edges
	img.save_webp(path, true, 0.82)
	print("thumb ", path)
	level.queue_free()
	await get_tree().process_frame
