extends SceneTree
## Renders icon.svg to PNGs with Godot's own SVG rasteriser (ThorVG):
##   godot --headless --path . --script tools/render_icon.gd -- OUT_DIR
## tools/make_art.sh turns them into icon.ico / splash.png.

func _init() -> void:
	var out: String = OS.get_cmdline_user_args()[0] if OS.get_cmdline_user_args().size() else "."
	var svg := FileAccess.get_file_as_bytes("res://icon.svg")
	for px in [16, 24, 32, 48, 64, 128, 256, 512]:
		var img := Image.new()
		img.load_svg_from_buffer(svg, px / 256.0)
		img.save_png("%s/icon_%d.png" % [out, px])
	quit()
