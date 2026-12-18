extends Node
## A match. Owns the shared physics world, split-screen viewports, networking
## (Godot high-level multiplayer over ENet) and the game rules.
##
## Authority model: the host (or the single machine in local play) simulates
## everything. Clients send input bits, receive replicated ships through
## MultiplayerSpawner/MultiplayerSynchronizer, and run cosmetic projectiles.

signal quit_to_menu

const LevelScript := preload("res://scripts/level.gd")
const ShipScript := preload("res://scripts/ship.gd")
const ProjectileScript := preload("res://scripts/projectile.gd")
const HudScript := preload("res://scripts/hud.gd")
const MinimapScript := preload("res://scripts/minimap.gd")
const StageScript := preload("res://scripts/stage.gd")
const ArsenalScript := preload("res://scripts/arsenal.gd")   # special weapons, mystery crates, hulls
const ModesScript := preload("res://scripts/modes.gd")
const BotScript := preload("res://scripts/bot.gd")
const LanScript := preload("res://scripts/lan.gd")      # LAN lobby: hosts answer "any games here?"

const BULLET_SPEED := 640.0
const MISSILE_LAUNCH := 120.0    # px/s kick off the rail; the motor does the rest
const MISSILE_RADIUS := 95.0     # blast radius, px
const MISSILE_DAMAGE := 80.0     # at the centre of the blast, falls off linearly
const MISSILE_RANGE := 1500.0    # seeker range, px
const MAX_PEERS := 7
const CARVE_SCALE := 0.55        # a missile blast digs a hole this fraction of its radius (breakable.gd)

var demo := false
var modes: Node                  # modes.gd: game mode + rules (dogfight / teams / race / cargo)
var mission: Node                # missions.gd: tutorial / mission controller (local only, else null)
var level: Node2D
var gravity := 150.0

var world: Node2D
var ships_root: Node2D
var proj_root: Node2D
var fx_root: Node2D
var spawner: MultiplayerSpawner
var screen: Control
var cells: Array[Control] = []
var viewports: Array[SubViewport] = []
var cameras: Array[Camera3D] = []
var cam_focus: Array[Vector2] = []     # smoothed camera target per cell, px
var sim_view: SubViewport               # hosts the 2D simulation world; never rendered
var world3d := World3D.new()            # what every split-screen cell looks at
var stage: Node3D
var _overview_env := Environment.new()      # the whole-map cell sits further back:
var _overview_attrs := CameraAttributesPractical.new()   # its own fog distances, no DOF
var _overview_dist := 20.0
var huds: Array = []
var posts: Array[ColorRect] = []
var local_count := 1
var arsenal: Node              # Game/Arsenal: special weapons (same path on every peer for its RPCs)

var _inputs := {}        # host: ship name -> input bits
var _in_queues := {}     # host: remote ship name -> Netplay.InputQueue (one input per tick, jitter absorbed)
var bots := {}           # host: ship name -> bot brain (bot.gd) of each computer pilot
var _demo_brains := {}   # --demo: brains flying our own ships (any peer)
const BOT_LI := 8        # computer pilots are host ships Ship_1_<8+i>: no screen, no keyboard
var _next_slot := 0
var _next_bid := 1
var _projectiles := {}   # bid -> node
var _shake := 0.0

# match flow (host decides, clients mirror via _net_match): countdown -> play -> over -> (rematch)
const COUNTDOWN := 3.0
var match_state := "wait"       # wait (client before the host's word) | countdown | play | over
var state_t := 0.0              # countdown: seconds left; play: seconds since GO
var score_limit := 0            # kills to win, 0 = free play
var winner := ""
var overlay: CanvasLayer
var pause_ui: PanelContainer
var results_ui: PanelContainer
var _results_list: VBoxContainer
var _results_title: Label
var _rematch_btn: Button
var _restart_btn: Button
var tunnel: RefCounted          # IrohTunnel (native add-on): internet play by invite, no port forwarding
var _tunnel_port := 0           # client: the local end of the tunnel ENet talks to
var _tunnel_shown := ""         # the last tunnel state told to the players
var _invite_btn: Button


func _ready() -> void:
	local_count = clampi(int(App.settings["local_players"]), 1, App.MAX_LOCAL)
	if App.mode == "client":
		local_count = clampi(local_count, 1, 2)
	if App.mode == "local" and App.test_map != "":
		local_count = 1          # level editor "Test fly": one pilot
	if App.mode == "local" and not App.mission.is_empty():
		local_count = Missions.pilots()   # missions: solo or 2-pilot co-op
	_build_views()
	App.pads.pad_lost.connect(_on_pad_lost)
	arsenal = ArsenalScript.new()
	arsenal.name = "Arsenal"
	arsenal.game = self
	add_child(arsenal)
	modes = ModesScript.new()        # before the map loads: on_map() reads its mode data
	modes.name = "Modes"
	modes.game = self
	add_child(modes)
	if App.mode == "local" and not App.mission.is_empty():   # a mission sets the mode before the map loads
		mission = Missions.new()
		mission.name = "Mission"
		mission.game = self
		add_child(mission)
		mission.setup(App.mission)

	spawner = MultiplayerSpawner.new()
	spawner.name = "Spawner"
	spawner.spawn_function = _spawn_ship
	add_child(spawner)
	spawner.spawn_path = spawner.get_path_to(ships_root)

	App.style_changed.connect(_restyle)
	_restyle.call_deferred()
	_build_overlays()
	score_limit = int(App.settings.get("score_limit", 0))
	Access.apply_speed()      # "Game speed" helper: local matches only, online always 100 %
	Access.reset_taps()

	match App.mode:
		"local":
			multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
			if App.test_map != "":   # level editor "Test fly": the map being made, free play
				score_limit = 0
			_load_map_text(App.test_map if App.test_map != "" else (mission.map_text() if mission else App.map_text(App.settings["map_id"])))
			for i in local_count:
				_host_add_player(1, i, "P%d" % (i + 1))
			if mission:
				mission.start()            # its own robots, free play
			else:
				_add_bots()
			_begin_round()
		"host":
			var peer = ClassDB.instantiate(&"ENetMultiplayerPeer")   # [release] web builds have no ENet class
			var err: int = peer.create_server(int(App.settings["port"]), MAX_PEERS) if peer else ERR_UNAVAILABLE
			if err != OK:
				_fail(tr("Could not host on port %s (%s)") % [App.settings["port"], error_string(err)])
				return
			multiplayer.multiplayer_peer = peer
			multiplayer.peer_connected.connect(_on_peer_connected)
			multiplayer.peer_disconnected.connect(_on_peer_disconnected)
			_load_map_text(App.map_text(App.settings["map_id"]))
			for i in local_count:
				_host_add_player(1, i, "H%d" % (i + 1))
			_add_bots()
			_begin_round()
			add_child(LanScript.new().advertise(self))   # friends on the same network see this game listed
			_set_message(tr("HOSTING :%s — waiting for pilots") % App.settings["port"], 3.0)
			if Release.internet_available():
				tunnel = ClassDB.instantiate(&"IrohTunnel")
				tunnel.host(int(App.settings["port"]))
		"client":
			var address := str(App.settings["address"])
			if Release.internet_available():
				tunnel = ClassDB.instantiate(&"IrohTunnel")
				if tunnel.parse_invite(address) != "":
					_tunnel_port = tunnel.join(address)   # a local port; packets wait there until the tunnel is up
					_connect_enet("127.0.0.1", _tunnel_port)
					_set_message(tr("FINDING YOUR FRIEND'S GAME…"), 0.0)
					return
				tunnel = null
			_connect_enet(address, int(App.settings["port"]))


func _connect_enet(address: String, port: int) -> void:
	var peer = ClassDB.instantiate(&"ENetMultiplayerPeer")
	var err: int = peer.create_client(address, port) if peer else ERR_UNAVAILABLE
	if err != OK:
		_fail(tr("Could not connect (%s)") % error_string(err))
		return
	if _tunnel_port:
		peer.get_peer(1).set_timeout(0, 20000, 40000)   # finding the host can take a while
	multiplayer.multiplayer_peer = peer
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(func(): _fail(tr("Connection failed")))
	multiplayer.server_disconnected.connect(func():
		_fail(tr("Host left"))
		set_process(false)            # the peer is closed: stop polling it
		set_physics_process(false))
	if _tunnel_port == 0:
		_set_message(tr("CONNECTING to %s:%s") % [address, port], 0.0)


func _poll_tunnel() -> void:
	## the tunnel works in its own threads; we look at it a few times a second
	if tunnel == null or Engine.get_process_frames() % 10 != 0:
		return
	var st: Dictionary = tunnel.status()
	var shown := str(st["state"])
	if shown == _tunnel_shown:
		return
	_tunnel_shown = shown
	match st["state"]:
		"online":   # host: the invite exists now
			_copy_invite()
		"failed":
			if App.mode == "client":
				_fail(str(st["error"]))
			else:
				_set_message(tr("Internet invites are off: %s") % st["error"], 6.0)
	if _invite_btn:
		_invite_btn.visible = tunnel.invite() != ""


func _copy_invite() -> void:
	## the invite is three words: say them, or paste them (they're on the clipboard too)
	var words: String = tunnel.invite()
	DisplayServer.clipboard_set(words)
	print("invite: ", words)   # the log has it too
	_set_message(tr("INVITE: %s — friends type these words to join") % words.to_upper(), 20.0)
	if _invite_btn:
		_invite_btn.text = tr("INVITE: %s (copy)") % words.to_upper()


# ------------------------------------------------------------------ views

func _build_views() -> void:
	# The simulation (physics bodies, game nodes) lives in a SubViewport that is never drawn.
	# Its nodes carry 3D visuals that register in `world3d`, which every cell renders.
	sim_view = SubViewport.new()
	sim_view.name = "Sim"
	sim_view.size = Vector2i(2, 2)
	sim_view.render_target_update_mode = SubViewport.UPDATE_DISABLED
	sim_view.world_3d = world3d
	add_child(sim_view)
	world = Node2D.new()
	world.name = "World"
	sim_view.add_child(world)
	ships_root = Node2D.new(); ships_root.name = "Ships"
	proj_root = Node2D.new(); proj_root.name = "Projectiles"
	fx_root = Node2D.new(); fx_root.name = "Fx"
	world.add_child(ships_root)
	world.add_child(proj_root)
	world.add_child(fx_root)
	stage = StageScript.new()
	stage.name = "Stage"
	sim_view.add_child(stage)

	screen = Control.new()
	screen.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(screen)
	var grid := GridContainer.new()
	grid.set_anchors_preset(Control.PRESET_FULL_RECT)
	grid.columns = 1 if local_count == 1 else 2
	grid.add_theme_constant_override("h_separation", 3)
	grid.add_theme_constant_override("v_separation", 3)
	screen.add_child(grid)

	var n_cells := local_count if local_count != 3 else 4   # 3 players: 4th cell is a map overview
	for i in n_cells:
		var cell := Control.new()
		cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		cell.size_flags_vertical = Control.SIZE_EXPAND_FILL
		cell.clip_contents = true
		grid.add_child(cell)
		var svc := View3D.new()                  # renders at real screen pixels (view3d.gd)
		cell.add_child(svc)
		var vp := svc.vp
		vp.world_3d = world3d                   # every split-screen view looks into the same world
		vp.screen_space_aa = Viewport.SCREEN_SPACE_AA_FXAA
		vp.audio_listener_enable_3d = i < local_count   # each pilot hears the world from their camera
		var cam := Camera3D.new()
		cam.near = 0.1
		cam.far = 80.0
		if i >= local_count:
			cam.attributes = _overview_attrs
			cam.environment = _overview_env
		vp.add_child(cam)
		cam.make_current()
		var bb := BackBufferCopy.new()            # fresh screen copy for this cell's post pass
		bb.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
		cell.add_child(bb)
		var pr := Post.make_rect()
		cell.add_child(pr)
		posts.append(pr)
		var hud: Control = HudScript.new()
		hud.game = self
		hud.label_idx = i
		hud.set_anchors_preset(Control.PRESET_FULL_RECT)
		cell.add_child(hud)
		if i < local_count:
			hud.ship_name = _ship_name(multiplayer.get_unique_id() if App.mode != "client" else 0, i)
			var mm: Control = MinimapScript.new()
			mm.game = self
			mm.hud = hud
			cell.add_child(mm)
		cells.append(cell); viewports.append(vp); cameras.append(cam); huds.append(hud)
		cam_focus.append(Vector2(-1, -1))


func _process(delta: float) -> void:
	_poll_tunnel()
	var me := multiplayer.get_unique_id()
	if match_state == "countdown":
		var before := ceili(state_t)
		state_t = maxf(0.0, state_t - delta)
		if ceili(state_t) != before:
			Sound.play("count" if state_t > 0.0 else "go")
	elif match_state == "play":
		state_t += delta
	_shake = maxf(0.0, _shake - delta * 18.0)
	_lock_warning(delta)
	var pitch := deg_to_rad(App.num("camera.pitch", 0.0))
	var dist := Look.cam_distance()
	for i in cameras.size():
		var cam := cameras[i]
		var vs: Vector2 = cells[i].size   # layout units: the same framing at any screen resolution
		if vs.y <= 0.0:
			continue
		var aspect := vs.x / vs.y
		var target := cam_focus[i]
		var view_h: float
		var d := dist
		if i >= local_count:
			# overview camera: the whole map, from further back so the lens stays sane
			if not level:
				continue
			target = level.size / 2
			view_h = maxf(level.size.y, level.size.x / aspect) * 1.04
			d = view_h * Look.K / (2.0 * tan(deg_to_rad(30.0)))
			if absf(d - _overview_dist) > 0.01:
				_overview_dist = d
				_restyle()
		else:
			huds[i].ship_name = _ship_name(me, i)
			var s := get_ship(huds[i].ship_name)
			# same framing as the old 2D zoom: ~480-640 px of cave tall, scaled by cell height
			view_h = vs.y / clampf(vs.y / 640.0, 0.75, 1.6) * App.num("camera.zoom", 1.0)
			if s:
				var lead: Vector2 = s.linear_velocity * 0.25 if s.authority or s.predicted else Vector2.ZERO
				var want: Vector2 = s.position + lead
				target = want if target.x < 0.0 else target.lerp(want, 1.0 - exp(-7.0 * delta))
			if level:
				# keep the view inside the map, like Camera2D limits did
				var half := Vector2(view_h * aspect, view_h) / 2.0
				target.x = clampf(target.x, half.x, maxf(half.x, level.size.x - half.x))
				target.y = clampf(target.y, half.y, maxf(half.y, level.size.y - half.y))
			cam_focus[i] = target
		if target.x < 0.0:
			continue
		# fixed distance per style (fog / DOF are distances), framing via field of view
		cam.fov = rad_to_deg(2.0 * atan(view_h * Look.K / (2.0 * d)))
		var shake := Vector3(randf_range(-1, 1), randf_range(-1, 1), 0.0) * _shake * Look.K
		var look_at_p := Look.to3(target)
		cam.position = look_at_p + Vector3(0.0, sin(pitch) * d, cos(pitch) * d) + shake
		cam.look_at(look_at_p + shake, Vector3.UP)


var _warn_t := 0.0

func _lock_warning(delta: float) -> void:
	## beeps while a missile is locked on one of our ships, faster the closer it gets
	_warn_t -= delta
	if _warn_t > 0.0:
		return
	var nearest := INF
	for i in local_count:
		var s := get_ship(_ship_name(multiplayer.get_unique_id(), i))
		if s and s.alive:
			for m in missiles_tracking(s.name):
				nearest = minf(nearest, m.position.distance_to(s.position))
	if nearest < INF:
		Sound.play("lock_warning")
		_warn_t = clampf(nearest / 900.0, 0.12, 0.6)


func _unhandled_input(e: InputEvent) -> void:
	if e.is_action_pressed("pause") and not results_ui.visible:
		set_paused(true)
		get_viewport().set_input_as_handled()


func _exit_tree() -> void:
	Access.reset_speed()


func leave() -> void:
	Access.reset_speed()
	get_tree().paused = false
	Sound.muffle_music(false)
	if multiplayer.multiplayer_peer:
		multiplayer.multiplayer_peer.close()
	if tunnel:
		tunnel.stop()
	quit_to_menu.emit()


func _quit_to_menu() -> void:
	App.test_map = ""          # editor Test fly: skip the editor, go to the menu
	leave()


func _set_message(t: String, secs: float) -> void:
	for h in huds:
		h.message = t
	if secs > 0.0:
		get_tree().create_timer(secs).timeout.connect(func():
			for h in huds:
				if h.message == t: h.message = "")


func _fail(t: String) -> void:
	push_warning(t)
	_set_message(tr("%s  —  ESC for menu") % t, 0.0)


func _restyle() -> void:
	Ui.restyle()
	for p in posts:
		Post.apply(p)
	Look.configure_environment(_overview_env, _overview_attrs, _overview_dist)
	_overview_attrs.dof_blur_far_enabled = false
	_overview_attrs.dof_blur_near_enabled = false


# ------------------------------------------------------------------ map

func _load_map_text(text: String) -> void:
	var d = JSON.parse_string(text)
	if not App.validate_map(d):
		_fail(tr("Map failed validation"))
		return
	App.use_map(d)   # the level's own style, unless the player forced one in the menu
	if level:
		level.queue_free()
	level = LevelScript.new()
	level.name = "Level"
	world.add_child(level)
	world.move_child(level, 0)
	level.build(d)
	level.hazards.game = self   # turrets, gates and lava act on the host (hazards.gd)
	stage.build(level.size)
	gravity = float(d.get("physics", {}).get("gravity", 150.0))
	var space := world.get_world_2d().space
	PhysicsServer2D.area_set_param(space, PhysicsServer2D.AREA_PARAM_GRAVITY, gravity)
	PhysicsServer2D.area_set_param(space, PhysicsServer2D.AREA_PARAM_LINEAR_DAMP, float(d.get("physics", {}).get("linear_damp", 0.1)))
	modes.on_map(d)                  # checkpoints / pod + the gravity & drag rules


# ------------------------------------------------------------------ ships

static func _ship_name(peer: int, li: int) -> String:
	return "Ship_%d_%d" % [peer, li]


func _host_add_player(peer: int, li: int, pilot: String, hull := "") -> void:
	if hull == "" and peer == multiplayer.get_unique_id():   # our own pilots: the hull picked in the menu
		hull = str(App.hull_for(li))
	var d := {"name": _ship_name(peer, li), "peer": peer, "li": li, "slot": _next_slot, "pilot": pilot,
		"hull": ArsenalScript.hull_id(hull)}   # replicated with the spawn, so every peer builds the same hull
	if peer == multiplayer.get_unique_id() and li < BOT_LI:
		d["assist"] = Access.spawn_helpers(li)   # flying helpers: our own pilots, local matches only (access.gd)
	_next_slot += 1
	spawner.spawn(d)


func _add_bots() -> void:
	## computer pilots from the menu / --bots=N --bot_level=easy|normal|hard
	var lvl := BotScript.level_name(App.settings.get("bot_level", "normal"))
	for i in clampi(int(App.settings.get("bots", 0)), 0, App.MAX_BOTS):
		add_bot(lvl)


func add_bot(lvl := "normal") -> RefCounted:
	## host: spawn one more computer pilot; returns its brain (see bot.gd for the steering API)
	var i := 0
	while get_ship(_ship_name(1, BOT_LI + i)) or bots.has(_ship_name(1, BOT_LI + i)):
		i += 1
	var n := _ship_name(1, BOT_LI + i)
	var brain := BotScript.new(self, n, lvl)
	brain.bullet_speed = BULLET_SPEED
	bots[n] = brain
	_host_add_player(1, BOT_LI + i, BotScript.NAMES[(i + _next_slot) % BotScript.NAMES.size()])
	return brain


func _spawn_ship(d: Dictionary) -> Node:
	var s: RigidBody2D = ShipScript.new()
	s.setup(d, self, multiplayer.is_server())
	if level:
		s.place(level.home_pad(d["slot"])["pos"] + Vector2(0, -12))
	return s


func get_ship(n: String) -> Node:
	return ships_root.get_node_or_null(n) if ships_root else null


func all_ships() -> Array:
	return ships_root.get_children() if ships_root else []


func _physics_process(_d: float) -> void:
	var me := multiplayer.get_unique_id()
	var connected := multiplayer.multiplayer_peer != null and multiplayer.multiplayer_peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED
	for li in local_count:
		var n := _ship_name(me, li)
		var bits := _demo_bits(get_ship(n)) if demo else App.read_input_bits(li)
		if pause_ui.visible:
			bits = 0                     # online the match runs on while our menu is open
		_dry_fire_click(n, bits)
		if multiplayer.is_server():
			_inputs[n] = bits
		elif connected:
			_net_input.rpc_id(1, n, bits, Engine.get_physics_frames())
			var own := get_ship(n)       # netplay: our own ship flies here at once (ship.gd predicted)
			if own:
				own.input_bits = bits if match_state == "play" else 0
				own.input_seq = Engine.get_physics_frames()
	if multiplayer.is_server():
		for n in _in_queues:             # netplay: remote pilots' inputs, one per tick, numbered
			_inputs[n] = _in_queues[n].pop()
			if get_ship(n):
				get_ship(n).input_seq = _in_queues[n].seq
		for n in bots:                   # computer pilots press the same input bits a human would
			_inputs[n] = bots[n].tick(_d)
		if match_state == "countdown" and state_t <= 0.0:
			_set_state("play")
		for s in all_ships():
			s.input_bits = modes.filter_bits(s, _inputs.get(s.name, 0)) if match_state == "play" else 0   # rules: guns off
		if level:
			for i in level.regrow_depots(_d):
				_net_stock.rpc(i, level.pads[i]["stock"])
			_host_crates(_d)
	if "--trace" in OS.get_cmdline_user_args() and Engine.get_physics_frames() % 60 == 0:
		var parts := []
		for s in all_ships():
			parts.append("%s(%d,%d hp%d f%d a%d m%d k%d d%d %s)" % [s.name, s.position.x, s.position.y, s.health, s.fuel, s.ammo, s.missiles, s.kills, s.deaths, "L" if s.landed else ""])
		var msl := 0
		var locked := 0
		for p in _projectiles.values():
			if is_instance_valid(p) and p.kind == "missile":
				msl += 1
				if p.target_name != "": locked += 1
		print("[t%d peer%d] %s proj=%d msl=%d lock=%d %s" % [Engine.get_physics_frames() / 60, me, match_state, proj_root.get_child_count(), msl, locked, " ".join(parts) + modes.trace_text()])


func _host_crates(delta: float) -> void:
	## a live ship touching a crate takes it if it can use it; taken crates come back after `respawn` s
	if not modes.rule("crates"):        # rules: crates off
		return
	for c in level.crates:
		if not c["present"] or match_state != "play":
			continue
		for b in level.crate_touching(c["idx"]):
			if b.get("alive") and b.take_crate(c["kind"]):
				level.set_crate(c["idx"], false)
				_net_crate.rpc(c["idx"], false)
				break
	for i in level.tick_crates(delta):
		_net_crate.rpc(i, true)


@rpc("authority", "call_remote", "reliable")
func _net_crate(idx: int, present: bool) -> void:
	if level:
		level.set_crate(idx, present)


var _prev_bits := {}

func _dry_fire_click(n: String, bits: int) -> void:
	var pressed: int = bits & ~int(_prev_bits.get(n, 0))
	_prev_bits[n] = bits
	var s := get_ship(n)
	if not s or not s.alive or match_state != "play":
		return
	if (pressed & 8 and s.ammo <= 0) or (pressed & 16 and s.missiles <= 0):   # bits as in ship.gd: 8 fire, 16 missile
		Sound.play("dry_fire", s.position, fx_root)


func _demo_bits(s: Node) -> int:
	## --demo / screenshot runs: our own ships are flown by bot brains (also on a client)
	if s == null:
		return 0
	if not _demo_brains.has(s.name):
		_demo_brains[s.name] = BotScript.new(self, s.name, BotScript.level_name(App.settings.get("bot_level", "normal")))
		_demo_brains[s.name].bullet_speed = BULLET_SPEED
	return _demo_brains[s.name].tick(get_physics_process_delta_time())


# ------------------------------------------------------------------ weapons (host)

func server_fire(ship: RigidBody2D, kind: String) -> void:
	var dir := Vector2.UP.rotated(ship.rotation)
	var speed := BULLET_SPEED if kind == "bullet" else MISSILE_LAUNCH
	var pos := ship.position + dir * (17.0 if kind == "bullet" else 20.0)
	var vel: Vector2 = ship.linear_velocity + dir * speed
	var bid := _next_bid
	_next_bid += 1
	var p := _spawn_projectile(bid, kind, pos, vel, ship.slot, true)
	p.add_collision_exception_with(ship)
	# Newton's third law: recoil from the projectile's momentum
	ship.apply_central_impulse(-dir * speed * p.mass)
	var tname := ""
	if kind == "missile":
		# lock at launch: the enemy closest to the nose, in range and in line of sight
		var t: Node = missile_seek(pos, dir.angle(), 1.25, ship.slot)
		p.lock(t)
		tname = p.target_name
	_net_projectile.rpc(bid, kind, pos, vel, ship.slot, tname)


func missile_seek(from: Vector2, heading: float, cone: float, shooter_slot: int) -> Node:
	var best: Node = null
	var best_score := INF
	for s in all_ships():
		if not s.alive or s.slot == shooter_slot or modes.same_team(s.slot, shooter_slot):   # no locks on team mates
			continue
		var to: Vector2 = s.position - from
		var d := to.length()
		var off := absf(angle_difference(heading, to.angle()))
		if d > MISSILE_RANGE or off > cone or not line_of_sight(from, s.position):
			continue
		var score := d * (1.0 + off)          # prefer close and dead ahead
		if score < best_score:
			best_score = score
			best = s
	return best


func line_of_sight(a: Vector2, b: Vector2) -> bool:
	var q := PhysicsRayQueryParameters2D.create(a, b, 1)   # terrain only
	return world.get_world_2d().direct_space_state.intersect_ray(q).is_empty()


func send_missile_state(p: RigidBody2D) -> void:
	if multiplayer.multiplayer_peer is OfflineMultiplayerPeer:
		return
	_net_missile.rpc(p.bid, p.position, p.linear_velocity, p.heading, p.target_name)


func missiles() -> Array:
	var out := []
	for p in _projectiles.values():
		if is_instance_valid(p) and p.kind == "missile":
			out.append(p)
	return out


func missiles_tracking(ship_name: String) -> Array:
	## missiles currently locked on this ship (host and clients both know: see _net_missile)
	var out := []
	for p in _projectiles.values():
		if is_instance_valid(p) and p.kind == "missile" and p.target_name == ship_name:
			out.append(p)
	return out


func _spawn_projectile(bid: int, kind: String, pos: Vector2, vel: Vector2, slot: int, auth: bool) -> RigidBody2D:
	var p: RigidBody2D = ProjectileScript.new()
	p.setup(kind, bid, pos, vel, slot, auth, self)
	proj_root.add_child(p)
	_projectiles[bid] = p
	Sound.play({"bullet": "cannon", "missile": "missile_launch", "mine": "mine_drop", "bomb": "bomb_launch"}.get(kind, "cannon"), pos, fx_root)
	for s in all_ships():   # the shooter's controller kicks a little (pads.gd)
		if s.slot == slot:
			var k: Array = {"bullet": [0.25, 0.0, 0.06], "missile": [0.5, 0.45, 0.2], "bomb": [0.4, 0.5, 0.18]}.get(kind, [0.2, 0.1, 0.08])
			s.rumble(k[0], k[1], k[2])
	return p


func server_projectile_hit(p: RigidBody2D, body: Node) -> void:
	if p.is_queued_for_deletion():
		return
	if body.has_method("damage"):
		if p.kind == "bullet":
			body.damage(p.dmg, p.shooter_slot)
			server_projectile_end(p, false)
		else:
			server_projectile_end(p, true)
	else:
		server_projectile_end(p, p.kind == "missile")   # missiles detonate on rock too


func server_projectile_end(p: RigidBody2D, explode: bool) -> void:
	if p.is_queued_for_deletion():
		return
	var pos := p.position
	if explode:
		_explode(pos, p.shooter_slot, p.blast_radius, p.blast_damage, p.kind == "bomb")
	_end_projectile_local(p.bid, pos, explode)
	_net_projectile_end.rpc(p.bid, pos, explode)


func _explode(pos: Vector2, slot: int, radius := MISSILE_RADIUS, dmg := MISSILE_DAMAGE, carve_rock := false) -> void:
	# physics-engine query for everything in the blast radius
	var q := PhysicsShapeQueryParameters2D.new()
	var c := CircleShape2D.new()
	c.radius = radius
	q.shape = c
	q.transform = Transform2D(0.0, pos)
	q.collision_mask = 2 | 4
	for hit in world.get_world_2d().direct_space_state.intersect_shape(q, 32):
		var b: Node = hit["collider"]
		if b is RigidBody2D:
			var d: Vector2 = b.global_position - pos
			var f := clampf(1.0 - d.length() / radius, 0.0, 1.0)
			b.apply_central_impulse(d.normalized() * 420.0 * f * b.mass)
			if b.has_method("damage"):
				b.damage(dmg * minf(1.0, f * 1.25), slot)
	carve(pos, radius * CARVE_SCALE)   # and the rock gives way (breakable walls)
	if level:
		level.hazards.blast(pos, radius, dmg, slot)   # turrets and gate switches are static bodies


# ------------------------------------------------------------------ breakable walls (host decides)

var _carves: Array = []   # host: every carve this round as [pos, radius, seed], replayed to late joiners

func carve(pos: Vector2, radius: float) -> void:
	## Host API: blow a rough hole of `radius` px into the rock at `pos` (bombs, blasts...). Rock under
	## pads and crates, the map frame and the map's `unbreakable` shapes never go. Every peer applies the
	## same (pos, radius, seed), in the same order, so the cave stays identical everywhere.
	if not multiplayer.is_server() or not level or not level.breakable.enabled or radius <= 0.0:
		return
	var seed := randi()
	_carves.append([pos, radius, seed])
	_apply_carve.call_deferred(pos, radius, seed)   # never edit collision inside a physics callback
	if not (multiplayer.multiplayer_peer is OfflineMultiplayerPeer):
		_net_carve.rpc(pos, radius, seed)


func _apply_carve(pos: Vector2, radius: float, seed: int) -> void:
	if level:
		level.breakable.carve(pos, radius, seed)
		level.set_meta("bot_nav_changed", Time.get_ticks_msec())   # bots re-plan on the new rock


@rpc("authority", "call_remote", "reliable")
func _net_carve(pos: Vector2, radius: float, seed: int) -> void:
	_apply_carve(pos, radius, seed)


@rpc("authority", "call_remote", "reliable")
func _net_carves(list: Array) -> void:
	## late joiner: replay the round's carves, in order, on the freshly loaded map
	for c in list:
		if c is Array and c.size() == 3:
			_apply_carve(Vector2(c[0]), float(c[1]), int(c[2]))


@rpc("authority", "call_remote", "reliable")
func _net_terrain_reset() -> void:
	if level:
		level.breakable.reset()
		level.set_meta("bot_nav_changed", Time.get_ticks_msec())


func server_take_missile(pad: Dictionary) -> bool:
	if not level.take_missile(pad):
		return false
	if pad["stock"] >= 0:
		_net_stock.rpc(pad["idx"], pad["stock"])
	return true


func on_ship_died(ship: Node, killer_slot: int) -> void:
	if killer_slot >= 0 and not modes.same_team(killer_slot, ship.slot):   # team kills don't score
		for s in all_ships():
			if s.slot == killer_slot:
				s.kills += 1
	_fx(ship.position, true)
	_net_fx.rpc(ship.position, true)
	modes.on_ship_died(ship, killer_slot)   # drops the pod; team win check
	if match_state == "play" and score_limit > 0 and modes.kills_win():
		for s in all_ships():
			if s.kills >= score_limit:
				_end_match(s)
				break


func _end_projectile_local(bid: int, pos: Vector2, explode: bool) -> void:
	var p = _projectiles.get(bid)
	_projectiles.erase(bid)
	if p and is_instance_valid(p):
		p.detach_trail(fx_root)
		p.queue_free()
	_fx(pos, explode)


func _fx(pos: Vector2, big: bool) -> void:
	Fx.burst(fx_root, pos, big, gravity)
	if big:
		Sound.play("explosion", pos, fx_root)
		Sound.play("explosion_crunch", pos, fx_root)
	else:
		Sound.play("ricochet", pos, fx_root)
	if big:
		for i in local_count:
			if cam_focus[i].distance_to(pos) < 700.0 and App.settings.get("shake", true):
				_shake = maxf(_shake, 9.0)


# ------------------------------------------------------------------ net: host side

func _on_peer_connected(id: int) -> void:
	pass  # wait for the client to announce itself with _rq_join


func _on_peer_disconnected(id: int) -> void:
	for s in all_ships():
		if s.owner_peer == id:
			_in_queues.erase(s.name)
			s.queue_free()


@rpc("any_peer", "call_remote", "reliable")
func _rq_join(count: int, pilot: String, hulls: Array) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	_net_map.rpc_id(id, App.map_text(App.settings["map_id"]))
	if not _carves.is_empty():
		_net_carves.rpc_id(id, _carves)     # the cave as it is now, not as it was loaded
	for pad in level.pads:
		if pad["stock"] >= 0:
			_net_stock.rpc_id(id, pad["idx"], pad["stock"])
	for c in level.crates:
		if not c["present"]:
			_net_crate.rpc_id(id, c["idx"], false)
	modes.sync_peer(id)                 # mode, rules, race / cargo progress
	level.hazards.sync_to(id)   # turrets that are down, gates that are open
	_net_match.rpc_id(id, match_state, state_t, score_limit, winner)
	for li in clampi(count, 1, 2):
		_host_add_player(id, li, "%s%d" % [pilot.left(6), li + 1], ArsenalScript.hull_id(hulls[li] if li < hulls.size() else ""))
	_set_message(tr("%s joined") % pilot, 2.0)


@rpc("any_peer", "call_remote", "unreliable_ordered")
func _net_input(ship: String, bits: int, seq: int) -> void:
	if not multiplayer.is_server():
		return
	var id := multiplayer.get_remote_sender_id()
	if ship.begins_with("Ship_%d_" % id):   # peers may only steer their own ships
		_in_queues.get_or_add(ship, Netplay.InputQueue.new()).push(seq, bits & 63)


# ------------------------------------------------------------------ net: client side

func _on_connected() -> void:
	_set_message(tr("CONNECTED — receiving map"), 0.0)
	_rq_join.rpc_id(1, local_count, str(App.settings["name"]), [App.hull_for(0), App.hull_for(1)])


@rpc("authority", "call_remote", "reliable")
func _net_map(text: String) -> void:
	if not MapLimits.text_ok(text):   # [release] a host can't make us parse a huge blob
		_fail(tr("The host's map is too big"))
		return
	App.save_downloaded_map(text)   # maps travel with the host; cache them
	App.refresh_maps()
	_load_map_text(text)
	_set_message("", 0.0)


@rpc("authority", "call_remote", "unreliable_ordered")
func _net_projectile(bid: int, kind: String, pos: Vector2, vel: Vector2, slot: int, tname: String) -> void:
	for s in all_ships():   # netplay: our own shots leave our predicted ship's nose, not where the host saw it
		if kind == "bullet" and s.slot == slot and s.predicted:
			pos += s.position - s.net_pos
	var p := _spawn_projectile(bid, kind, pos, vel, slot, false)
	p.target_name = tname


@rpc("authority", "call_remote", "unreliable_ordered")
func _net_missile(bid: int, pos: Vector2, vel: Vector2, heading: float, tname: String) -> void:
	var p = _projectiles.get(bid)
	if p and is_instance_valid(p):
		p.net_state(pos, vel, heading, tname)


@rpc("authority", "call_remote", "reliable")
func _net_stock(idx: int, n: int) -> void:
	if level:
		level.set_stock(idx, n)


@rpc("authority", "call_remote", "reliable")
func _net_projectile_end(bid: int, pos: Vector2, explode: bool) -> void:
	_end_projectile_local(bid, pos, explode)


@rpc("authority", "call_remote", "reliable")
func _net_fx(pos: Vector2, big: bool) -> void:
	_fx(pos, big)


# ------------------------------------------------------------------ level hazards (hazards.gd)

func server_env_bullet(pos: Vector2, vel: Vector2, from: PhysicsBody2D) -> void:
	## a turret's shot: an ordinary cannon round with no shooter (slot -1 = no kill credit)
	var bid := _next_bid
	_next_bid += 1
	var p := _spawn_projectile(bid, "bullet", pos, vel, -1, true)
	p.add_collision_exception_with(from)
	_net_projectile.rpc(bid, "bullet", pos, vel, -1, "")


@rpc("authority", "call_remote", "reliable")
func _net_turret(idx: int, alive: bool) -> void:
	if level:
		level.hazards.set_turret(idx, alive)


@rpc("authority", "call_remote", "reliable")
func _net_gate(idx: int, open: bool, t: float) -> void:
	if level:
		level.hazards.set_gate(idx, open, t)


# ------------------------------------------------------------------ match flow

func _begin_round() -> void:
	## host / local: everyone on their pads, 3-2-1, go (demo and screenshot runs skip the count)
	_set_state("play" if demo else "countdown", "")


func _set_state(st: String, win := winner) -> void:
	match_state = st
	winner = win
	state_t = COUNTDOWN if st == "countdown" else 0.0
	if st == "over":
		for s in all_ships():
			s.set_deferred("freeze", true)    # hold the final picture; respawn() unfreezes
	_net_match.rpc(match_state, state_t, score_limit, winner)
	_show_state()


func _end_match(champ: Node) -> void:
	_set_state("over", "%s WINS" % str(champ.pilot).to_upper())


func rematch() -> void:
	## host / local: reset scores, ships, depots and the sky, then count down again
	if not multiplayer.is_server():
		return
	get_tree().paused = false
	for p in _projectiles.values():
		if is_instance_valid(p):
			server_projectile_end(p, false)
	for s in all_ships():
		s.kills = 0
		s.deaths = 0
		s.respawn()
	if level:
		for i in level.reset_depots():
			_net_stock.rpc(i, level.pads[i]["stock"])
		for i in level.reset_crates():
			_net_crate.rpc(i, true)
		if not _carves.is_empty():       # the rock grows back for a fresh round
			_carves.clear()
			level.breakable.reset()
			level.set_meta("bot_nav_changed", Time.get_ticks_msec())
			_net_terrain_reset.rpc()
		level.hazards.reset()
	modes.on_rematch()
	_begin_round()


@rpc("authority", "call_remote", "reliable")
func _net_match(st: String, t: float, limit: int, win: String) -> void:
	match_state = st
	state_t = t
	score_limit = limit
	winner = win
	_show_state()


func _show_state() -> void:
	if match_state == "over":
		set_paused(false)
		if not results_ui.visible:
			Sound.play("match_over")
			modes.on_over()               # save records (each peer keeps its own book)
		_fill_results()
		results_ui.show()
		Ui.first_focus(results_ui)
	else:
		results_ui.hide()
		if match_state == "countdown" and state_t > COUNTDOWN - 0.1:
			Sound.play("count")          # the "3"; the 2, 1 and GO come from _process


func banner() -> String:
	## big centre-screen text for every HUD cell
	match match_state:
		"countdown": return str(ceili(state_t)) if state_t > 0.0 else "GO!"  # i18n
		"play": return "GO!" if state_t < 0.8 else ""
	return ""


func _on_pad_lost(li: int) -> void:
	## a pilot's controller went off (flat battery, Bluetooth sleep): stop and wait for it (pads.gd says so)
	if li < local_count and not demo and match_state == "play" and pause_ui and not pause_ui.visible:
		set_paused(true)


func set_paused(on: bool) -> void:
	if on != pause_ui.visible:
		Sound.play("pause" if on else "resume")
	Sound.muffle_music(on)
	pause_ui.visible = on
	# a local match really stops; online the world keeps going and only our controls go idle
	get_tree().paused = on and App.mode == "local"
	if on:
		_restart_btn.visible = multiplayer.is_server()
		Ui.first_focus(pause_ui)


func _build_overlays() -> void:
	overlay = CanvasLayer.new()
	overlay.layer = 50
	overlay.process_mode = Node.PROCESS_MODE_ALWAYS     # works while the tree is paused
	add_child(overlay)
	var root := Control.new()
	root.theme = Ui.theme()
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	overlay.add_child(root)

	pause_ui = _overlay_panel(root)
	var pv: VBoxContainer = pause_ui.get_child(0)
	var ph := Ui.heading("PAUSED" if App.mode == "local" else "MENU — the match keeps running", 30 if App.mode == "local" else 20)
	ph.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pv.add_child(ph)
	pv.add_child(_overlay_rule())
	pv.add_child(Ui.item("RESUME", func(): set_paused(false)))
	_restart_btn = Ui.item("RESTART MATCH", rematch)
	pv.add_child(_restart_btn)
	_invite_btn = Ui.item("COPY INVITE", _copy_invite)
	_invite_btn.visible = false
	pv.add_child(_invite_btn)
	# a level editor "Test fly" (App.test_map set): leave() goes back to the editor (main.show_menu),
	# and Quit to menu forgets the test map first so it really reaches the menu
	if App.test_map != "":
		pv.add_child(Ui.item("BACK TO THE EDITOR", leave))
	pv.add_child(Ui.item("QUIT TO MENU", _quit_to_menu))
	var ptip := Ui.caption("Esc / Start resumes · F1-F5 or Tab flips the style", 10)
	ptip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pv.add_child(ptip)
	pause_ui.hide()
	Access.scale_text.call_deferred(root)   # words size (access.gd)

	results_ui = _overlay_panel(root)
	var rv: VBoxContainer = results_ui.get_child(0)
	_results_title = Ui.heading("", 30)
	_results_title.add_theme_font_override("font", Ui.caps(600, 5.0))   # pilot names: the title face's 1 reads as I
	_results_title.uppercase = true
	_results_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	rv.add_child(_results_title)
	rv.add_child(_overlay_rule())
	_results_list = VBoxContainer.new()
	_results_list.add_theme_constant_override("separation", 8)
	rv.add_child(_results_list)
	rv.add_child(HSeparator.new())
	_rematch_btn = Ui.item("REMATCH", rematch)
	rv.add_child(_rematch_btn)
	rv.add_child(Ui.item("BACK TO THE EDITOR" if App.test_map != "" else "BACK TO MENU", leave))
	results_ui.hide()


func _overlay_panel(root: Control) -> PanelContainer:
	var dim := ColorRect.new()   # the match steps back behind the panel
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	dim.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dim.color = Color(0, 0, 0, 0.38)
	root.add_child(dim)
	var c := CenterContainer.new()
	c.set_anchors_preset(Control.PRESET_FULL_RECT)
	c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(c)
	var p := PanelContainer.new()
	p.custom_minimum_size.x = 440
	p.process_mode = Node.PROCESS_MODE_ALWAYS
	c.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 6)
	p.add_child(v)
	p.visibility_changed.connect(func(): _overlay_shown(p, c, dim))
	return p


func _overlay_shown(p: Control, c: Control, dim: Control) -> void:
	c.visible = p.visible
	dim.visible = p.visible
	if p.visible:   # a short fade in (the tree may be paused: the overlay always processes)
		Ui.reveal(p.get_child(0))


func _overlay_rule() -> Control:
	var r := Ui.fade_line(App.col("ui.accent", Color.WHITE), 220.0, true)
	var m := MarginContainer.new()   # a little air under the title
	m.add_theme_constant_override("margin_bottom", 6)
	m.add_child(r)
	return m


func _fill_results() -> void:
	_results_title.text = L10n.shown(winner) if winner != "" else "MATCH OVER"   # the host's words, in ours
	_results_title.add_theme_color_override("font_color", App.col("ui.accent", Color.WHITE))
	for c in _results_list.get_children():
		c.queue_free()
	var ships := all_ships()
	ships.sort_custom(modes.results_before)
	var heads: Array = modes.results_heads()   # per mode: kills / race times / pods
	var g := GridContainer.new()
	g.columns = heads.size() + 2
	g.add_theme_constant_override("h_separation", 24)
	for h in ["", "PILOT"] + heads:  # i18n
		g.add_child(Ui.caption(h, 11))
	for i in ships.size():
		var s: Node = ships[i]
		var sw := ColorRect.new()
		sw.color = App.ship_color(s.slot)
		sw.custom_minimum_size = Vector2(20, 20)
		sw.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var num := Ui.label(str(s.slot + 1), 15)   # pilot number on the swatch (access.gd)
		num.add_theme_color_override("font_color", Access.number_color(sw.color))
		num.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		num.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		num.set_anchors_preset(Control.PRESET_FULL_RECT)
		sw.add_child(num)
		g.add_child(sw)
		g.add_child(Ui.label("%d. %s" % [i + 1, s.pilot]))
		for v in modes.results_row(s):
			g.add_child(Ui.label(v))
	_results_list.add_child(g)
	modes.results_extra(_results_list)
	if mission:
		mission.results_extra(_results_list)   # stars, next mission
	Access.scale_text(results_ui)   # words size (access.gd)
	_rematch_btn.visible = multiplayer.is_server()
	if not multiplayer.is_server():
		_results_list.add_child(Ui.caption("Waiting for the host to start a rematch…", 11))
