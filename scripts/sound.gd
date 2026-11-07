extends Node
## Autoload `Sound`: audio buses, music and sound effects. Everything here is Godot's audio engine:
##
## - Buses (built in code): Master (hard limiter) <- Music, SFX, UI. The SFX bus carries the
##   current style's reverb + low-pass (`audio.*` in styles/*.json), so the same sounds feel like a
##   cavern in Umbra and a cardboard diorama in Papercraft. UI is dry.
## - Music: one AudioStreamInteractive holding every style's track; switching style crossfades.
## - Effects: audio/sfx.json maps an event name to files; each event is an AudioStreamRandomizer
##   (random file + pitch). World sounds are AudioStreamPlayer3D in the shared 3D world, so every
##   split-screen camera hears them from its own position (each cell viewport is a 3D listener).

const SFX_DIR := "res://audio/sfx/"
const MUSIC_DIR := "res://audio/music/"
const FADE_BEATS := 4.0          # music crossfade, in beats at MUSIC_BPM
const MUSIC_BPM := 120.0         # nominal: only used to time the crossfade (4 beats = 2 s)

var events := {}                 # name -> {stream: AudioStreamRandomizer, bus, max, loop}
var _active := {}                # name -> number playing now (caps machine-gun spam)
var played := {}                 # name -> times started (tests read this)
var _music: AudioStreamPlayer
var _music_clips := {}           # track id -> clip index
var _ui: Array[AudioStreamPlayer] = []
var _last_focus_t := 0
var _bus := {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS     # menus make noise while the game is paused
	_build_buses()
	_load_events()
	_build_music()
	apply_volumes()
	App.style_changed.connect(_on_style)
	_on_style()
	# every button in the game clicks, and moving focus ticks: one hook instead of one per widget
	get_tree().node_added.connect(_on_node_added)
	get_viewport().gui_focus_changed.connect(_on_focus)
	get_tree().auto_accept_quit = false     # closing the window goes through quit() too


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit()


# ---------------------------------------------------------------- buses

func _build_buses() -> void:
	for n in ["Music", "SFX", "UI"]:
		if AudioServer.get_bus_index(n) < 0:
			AudioServer.add_bus()
			var i := AudioServer.bus_count - 1
			AudioServer.set_bus_name(i, n)
			AudioServer.set_bus_send(i, "Master")
		_bus[n] = AudioServer.get_bus_index(n)
	_bus["Master"] = 0
	var lim := AudioEffectHardLimiter.new()
	lim.ceiling_db = -0.5
	AudioServer.add_bus_effect(0, lim)
	AudioServer.add_bus_effect(_bus["SFX"], AudioEffectReverb.new())       # effect 0
	AudioServer.add_bus_effect(_bus["SFX"], AudioEffectLowPassFilter.new()) # effect 1
	var muffle := AudioEffectLowPassFilter.new()                            # pause muffles the music
	muffle.cutoff_hz = 900.0
	AudioServer.add_bus_effect(_bus["Music"], muffle)
	AudioServer.set_bus_effect_enabled(_bus["Music"], 0, false)


func apply_volumes() -> void:
	for pair in [["Master", "vol_master"], ["Music", "vol_music"], ["SFX", "vol_sfx"], ["UI", "vol_sfx"]]:
		var v := clampf(float(App.settings.get(pair[1], 1.0)), 0.0, 1.0)
		AudioServer.set_bus_volume_db(_bus[pair[0]], linear_to_db(v))
		AudioServer.set_bus_mute(_bus[pair[0]], v <= 0.001)


func _on_style() -> void:
	var a: Dictionary = App.style().get("audio", {})
	var rv := AudioServer.get_bus_effect(_bus["SFX"], 0) as AudioEffectReverb
	var r: Dictionary = a.get("reverb", {})
	rv.room_size = float(r.get("room_size", 0.5))
	rv.damping = float(r.get("damping", 0.5))
	rv.wet = float(r.get("wet", 0.15))
	rv.dry = 1.0
	rv.predelay_msec = float(r.get("predelay_msec", 40))
	var lp := AudioServer.get_bus_effect(_bus["SFX"], 1) as AudioEffectLowPassFilter
	lp.cutoff_hz = float(a.get("lowpass_hz", 20000))
	AudioServer.set_bus_effect_enabled(_bus["SFX"], 1, lp.cutoff_hz < 19000.0)
	music(str(a.get("music", "")))


# ---------------------------------------------------------------- music

func _build_music() -> void:
	var inter := AudioStreamInteractive.new()
	var ids := []
	for s in App.styles:
		var id := str(s.get("audio", {}).get("music", ""))
		if id != "" and not id in ids and ResourceLoader.exists(MUSIC_DIR + id + ".ogg"):
			ids.append(id)
	inter.clip_count = maxi(1, ids.size())
	for i in ids.size():
		var st := load(MUSIC_DIR + ids[i] + ".ogg") as AudioStreamOggVorbis
		st.loop = true
		st.bpm = MUSIC_BPM
		inter.set_clip_name(i, ids[i])
		inter.set_clip_stream(i, st)
		_music_clips[ids[i]] = i
	inter.add_transition(AudioStreamInteractive.CLIP_ANY, AudioStreamInteractive.CLIP_ANY,
		AudioStreamInteractive.TRANSITION_FROM_TIME_IMMEDIATE, AudioStreamInteractive.TRANSITION_TO_TIME_START,
		AudioStreamInteractive.FADE_CROSS, FADE_BEATS)
	_music = AudioStreamPlayer.new()
	_music.name = "Music"
	_music.bus = "Music"
	_music.stream = inter
	add_child(_music)


func music(id: String) -> void:
	## crossfade to a track (a style's `audio.music`); unknown ids keep the current one
	if not _music_clips.has(id):
		return
	var clip: int = _music_clips[id]
	if not _music.playing:
		(_music.stream as AudioStreamInteractive).initial_clip = clip
		_music.play()
		return
	var pb := _music.get_stream_playback() as AudioStreamPlaybackInteractive
	if pb and pb.get_current_clip_index() != clip:
		pb.switch_to_clip(clip)


func current_music() -> String:
	var pb := _music.get_stream_playback() as AudioStreamPlaybackInteractive if _music.playing else null
	return str((_music.stream as AudioStreamInteractive).get_clip_name(pb.get_current_clip_index())) if pb else ""


func quit(code := 0) -> void:
	## Quit via here: streams still playing when the engine shuts down are reported as leaked, so
	## stop everything and let the audio server drop its playbacks for a few frames first.
	_music.stop()
	for p in _ui:
		p.stop()
	for n in get_tree().get_nodes_in_group(&"sound"):
		n.stop()
	# real time, not frames: headless frames are sub-millisecond and the mixer runs on its own clock
	await get_tree().create_timer(0.1, true, false, true).timeout
	get_tree().quit(code)


func muffle_music(on: bool) -> void:
	AudioServer.set_bus_effect_enabled(_bus["Music"], 0, on)


# ---------------------------------------------------------------- effects

func _load_events() -> void:
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://audio/sfx.json"))
	if not d is Dictionary:
		push_error("audio/sfx.json missing or invalid")
		return
	for ev in d.get("events", {}):
		var e: Dictionary = d["events"][ev]
		var rnd := AudioStreamRandomizer.new()
		rnd.playback_mode = AudioStreamRandomizer.PLAYBACK_RANDOM_NO_REPEATS
		var pitch: Array = e.get("pitch", [1.0, 1.0])
		# the randomizer varies pitch around 1.0 by a factor; the base pitch goes on the player
		var base := (float(pitch[0]) + float(pitch[1])) * 0.5
		rnd.random_pitch = maxf(1.0, float(pitch[1]) / base)
		for f in e.get("files", []):
			var path: String = SFX_DIR + str(f) + ".ogg"
			if not ResourceLoader.exists(path):
				push_warning("missing sound " + path)
				continue
			var st := load(path) as AudioStreamOggVorbis
			if e.get("loop", false):
				st = st.duplicate() as AudioStreamOggVorbis
				st.loop = true
			rnd.add_stream(-1, st)
		events[ev] = {"stream": rnd, "db": float(e.get("db", 0.0)), "pitch": base,
			"bus": str(e.get("bus", "SFX")), "max": int(e.get("max", 4)), "loop": e.get("loop", false)}
	for i in 4:
		var p := AudioStreamPlayer.new()
		p.bus = "UI"
		add_child(p)
		_ui.append(p)


func play(ev: String, at = null, parent: Node = null, gain_db := 0.0) -> void:
	## One-shot. With `at` (2D play-plane px) and a `parent` inside the shared 3D world it is
	## positional; otherwise it plays flat (UI, warnings, countdown).
	var e: Dictionary = events.get(ev, {})
	if e.is_empty() or _active.get(ev, 0) >= e["max"]:
		return
	played[ev] = played.get(ev, 0) + 1
	if at is Vector2 and parent and parent.is_inside_tree():
		var p := AudioStreamPlayer3D.new()
		p.add_to_group(&"sound")
		_setup_3d(p, e, gain_db)
		p.position = Look.to3(at)
		parent.add_child(p)
		_track(ev, p)
		p.play()
		return
	for p in _ui:
		if not p.playing:
			p.stream = e["stream"]
			p.volume_db = e["db"] + gain_db
			p.pitch_scale = e["pitch"]
			p.bus = e["bus"]
			p.play()
			return


func make_loop(ev: String) -> AudioStreamPlayer3D:
	## A positional looping player (engine hum, missile motor); the caller owns and drives it.
	var e: Dictionary = events.get(ev, {})
	var p := AudioStreamPlayer3D.new()
	p.add_to_group(&"sound")
	if not e.is_empty():
		_setup_3d(p, e, 0.0)
	return p


func event_db(ev: String) -> float:
	return float(events.get(ev, {}).get("db", 0.0))


func _setup_3d(p: AudioStreamPlayer3D, e: Dictionary, gain_db: float) -> void:
	p.stream = e["stream"]
	p.bus = e["bus"]
	p.volume_db = e["db"] + gain_db
	p.pitch_scale = e["pitch"]
	# distances in metres (K = 0.01 m/px): full volume within a screen, gone ~2 screens away
	p.attenuation_model = AudioStreamPlayer3D.ATTENUATION_INVERSE_DISTANCE
	p.unit_size = 6.0
	p.max_distance = 22.0
	p.panning_strength = 0.6
	p.doppler_tracking = AudioStreamPlayer3D.DOPPLER_TRACKING_DISABLED


func _track(ev: String, p: AudioStreamPlayer3D) -> void:
	_active[ev] = _active.get(ev, 0) + 1
	p.finished.connect(p.queue_free)
	p.tree_exited.connect(_untrack.bind(ev))


func _untrack(ev: String) -> void:
	_active[ev] = maxi(0, _active.get(ev, 0) - 1)


# ---------------------------------------------------------------- UI

func _on_node_added(n: Node) -> void:
	if n is BaseButton and not n.has_meta("silent"):
		(n as BaseButton).pressed.connect(_on_press.bind(n))
	elif n is Slider:
		(n as Slider).value_changed.connect(_on_slide)


func _on_press(b: BaseButton) -> void:
	_last_focus_t = Time.get_ticks_msec()
	# "‹ BACK" buttons (every page's way out) get the back sound
	play("ui_back" if b is Button and (b as Button).text.begins_with("‹") else "ui_press")


func _on_slide(_v: float) -> void:
	play("ui_move")


func _on_focus(_c: Control) -> void:
	# skip the focus jump that follows a press (page change), only tick on navigation
	if Time.get_ticks_msec() - _last_focus_t > 120:
		play("ui_move")
