extends Node
## Root: owns the post-processing layer and swaps Menu <-> Game.

const MenuScript := preload("res://scripts/menu.gd")
const GameScript := preload("res://scripts/game.gd")
const LevelEditorScript := preload("res://scripts/editor.gd")

var post: ColorRect
var current: Node
var args := {}


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		args[kv[0]] = kv[1] if kv.size() > 1 else "1"
	_build_post()
	App.style_changed.connect(_apply_post)
	_apply_post()

	if args.has("mission"):   # --mission=<id>: play that mission / the tutorial (with --autostart)
		App.mission = Missions.find(args["mission"])
	if args.has("host"):
		start_game("host")
	elif args.has("join"):
		if args["join"] != "1": App.settings["address"] = args["join"]
		start_game("client")
	elif args.has("editor"):   # --editor (start page) or --editor=<map id> (a copy of that level)
		open_editor(args["editor"] if args["editor"] != "1" else "")
	elif args.has("autostart") or args.has("shots"):
		start_game("local")
	else:
		show_menu()

	if args.has("test"):   # --test=res://tests/x.gd: a scripted check that drives the match
		var t: Node = load(args["test"]).new()
		add_child(t)
	if args.has("shots"):
		_take_style_shots(args["shots"])
	if args.has("snap"):   # --snap=file.png: one screenshot of whatever is showing, then quit
		_snap(args["snap"])
	if args.has("fetch") and current.has_method("_download_maps"):
		if args["fetch"] != "1": App.settings["maps_url"] = args["fetch"]
		await current._download_maps()
		print("FETCH: ", current.status.text)
		Sound.quit()
	if args.has("quit_after"):
		get_tree().create_timer(float(args["quit_after"])).timeout.connect(Sound.quit)


func _swap(n: Node) -> void:
	if current:
		remove_child(current)
		current.queue_free()
	current = n
	add_child(n)
	move_child(n, 0)


func show_menu() -> void:
	if App.test_map != "":     # leaving an editor "Test fly" goes back to the editor
		App.test_map = ""
		open_editor()
		return
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	var m: Control = MenuScript.new()
	m.start_requested.connect(start_game)
	m.editor_requested.connect(open_editor)
	_swap(m)
	_apply_post()


func start_game(mode: String) -> void:
	App.mode = mode
	App.save()
	var g: Node = GameScript.new()
	g.name = "Game"            # identical path on every peer: /root/Main/Game
	g.demo = args.has("demo") or args.has("shots")
	g.quit_to_menu.connect(show_menu)
	_swap(g)
	_apply_post()


func open_editor(copy_id := "") -> void:
	## the level editor (editor.gd); copy_id = start as a copy of that map
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	var e: Control = LevelEditorScript.new()
	e.start_copy = copy_id
	e.back_requested.connect(show_menu)
	e.test_requested.connect(start_game.bind("local"))
	_swap(e)
	_apply_post()


func _build_post() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 100
	add_child(layer)
	post = Post.make_rect()
	layer.add_child(post)


func _apply_post() -> void:
	# in a match each split-screen cell runs its own post pass (see game.gd); the menu runs one on its
	# live preview only, under the words (menu.gd)
	post.visible = not (current is GameScript or current is MenuScript)
	Post.apply(post, true)


func _unhandled_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and not e.echo:
		match e.keycode:
			KEY_F1, KEY_F2, KEY_F3, KEY_F4, KEY_F5:
				App.set_style(e.keycode - KEY_F1)
			KEY_TAB:
				App.set_style(App.style_index + 1)
			KEY_F12:
				var p := "user://shot_%d.png" % Time.get_ticks_msec()
				get_viewport().get_texture().get_image().save_png(p)
				print("saved ", ProjectSettings.globalize_path(p))


func _snap(path: String) -> void:
	await get_tree().create_timer(float(args.get("warmup", "4"))).timeout
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png(path)
	print("snap ", path)
	Sound.quit()


func _take_style_shots(dir: String) -> void:
	DirAccess.make_dir_recursive_absolute(dir)
	await get_tree().create_timer(float(args.get("warmup", "4"))).timeout
	for i in App.styles.size():
		App.set_style(i)
		await get_tree().create_timer(1.2).timeout
		await RenderingServer.frame_post_draw
		var img := get_viewport().get_texture().get_image()
		img.save_png("%s/style_%d_%s.png" % [dir, i + 1, App.styles[i]["id"]])
		print("shot ", i)
	Sound.quit()
