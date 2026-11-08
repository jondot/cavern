extends Node
## Autoload `Sound`: audio buses, music and sound effects. Everything here is Godot's audio engine:
##
## - Buses (built in code): Master (hard limiter) <- Music, SFX, UI. The SFX bus carries the
##   current style's reverb + low-pass (`audio.*` in styles/*.json), so the same sounds feel like a
##   cavern in Umbra and a cardboard diorama in Papercraft. UI is dry.
## - Music: each folder under audio/music/ is a set (synth = the default synthwave, luminara...).
##   A set is one AudioStreamPlaylist of its .ogg files, shuffled, looping and crossfading track
##   into track, so it plays on and on without an audible loop point. The style's `audio.music`
##   names its set; changing to a style with another set crossfades between two players.
## - Effects: audio/sfx.json maps an event name to files; each event is an AudioStreamRandomizer
##   (random file + pitch). World sounds are AudioStreamPlayer3D in the shared 3D world, so every
##   split-screen camera hears them from its own position (each cell viewport is a 3D listener).

const SFX_DIR := "res://audio/sfx/"
const MUSIC_DIR := "res://audio/music/"
const MUSIC_DEFAULT := "synth"   # the set for styles without `audio.music`
const MUSIC_FADE := 5.0          # s of overlap between one track and the next
const MUSIC_SWITCH := 2.5        # s of crossfade when a style change swaps the set
const MUSIC_SILENT_DB := -60.0
const MUSIC_DB := -7.0           # the tracks are mastered to -16 LUFS; sit them well under the effects

var events := {}                 # name -> {stream: AudioStreamRandomizer, bus, max, loop}
var _active := {}                # name -> number playing now (caps machine-gun spam)
var played := {}                 # name -> times started (tests read this)
var _music: AudioStreamPlayer    # the player of the current set
var _music_old: AudioStreamPlayer # the other one: fades the previous set out
var music_set := ""              # folder name under audio/music/ playing now
var music_tracks: Array[String] = []   # its track names
var _playlists := {}             # set name -> AudioStreamPlaylist (built on first use)
var _music_tween: Tween
var _ui: Array[AudioStreamPlayer] = []
var _last_focus_t := 0
var _quitting := false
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
	play_music(str(a.get("music", MUSIC_DEFAULT)))


# ---------------------------------------------------------------- music

func _build_music() -> void:
	_music = _music_player("Music")
	_music_old = _music_player("MusicOld")


func _music_player(n: String) -> AudioStreamPlayer:
	var p := AudioStreamPlayer.new()
	p.name = n
	p.bus = "Music"
	p.volume_db = MUSIC_DB
	add_child(p)
	return p


func music_sets() -> PackedStringArray:
	## folders under audio/music/ that hold tracks
	var out := PackedStringArray()
	for f in ResourceLoader.list_directory(MUSIC_DIR):
		if f.ends_with("/") and not _set_tracks(f.trim_suffix("/")).is_empty():
			out.append(f.trim_suffix("/"))
	return out


func _set_tracks(set_name: String) -> Array[String]:
	var out: Array[String] = []
	for f in ResourceLoader.list_directory(MUSIC_DIR + set_name + "/"):
		if f.get_extension() == "ogg" and out.size() < AudioStreamPlaylist.MAX_STREAMS:
			out.append(f.get_basename())
	return out


func _playlist(set_name: String) -> AudioStreamPlaylist:
	if _playlists.has(set_name):
		return _playlists[set_name]
	var tracks := _set_tracks(set_name)
	if tracks.is_empty():
		return null
	var pl := AudioStreamPlaylist.new()
	pl.stream_count = tracks.size()
	for i in tracks.size():
		var st := load(MUSIC_DIR + set_name + "/" + tracks[i] + ".ogg") as AudioStreamOggVorbis
		st.loop = false              # the playlist moves on; a looping track would never end
		# The playlist starts the next track once this one's beats are used up, and fades the old
		# one out under it for fade_time. Without beats it waits for the very end (a hard cut),
		# so count in 1 s "beats" and hand over MUSIC_FADE seconds early: a real crossfade.
		st.bpm = 60.0
		st.beat_count = maxi(1, int(st.get_length() - MUSIC_FADE))
		pl.set_list_stream(i, st)
	pl.shuffle = true                # a new order every lap
	pl.loop = true
	pl.fade_time = MUSIC_FADE
	pl.set_meta("tracks", tracks)
	_playlists[set_name] = pl
	return pl


func play_music(set_name: String) -> void:
	## Switch to a music set (a folder under audio/music/). Unknown or empty sets mean the default.
	## Same set: nothing happens, the current track plays on. Another set: the two players
	## crossfade over MUSIC_SWITCH seconds (a Tween on their volumes; the mixer does the rest).
	if _quitting or _music == null:
		return
	if _playlist(set_name) == null:
		set_name = MUSIC_DEFAULT
	var pl := _playlist(set_name)
	if set_name == music_set or pl == null:
		return
	var first := music_set == ""
	music_set = set_name
	music_tracks.assign(pl.get_meta("tracks"))
	if _music_tween:
		_music_tween.kill()
	# switching back while the previous set is still fading out: bring it back, don't restart it
	var resume := _music_old.playing and _music_old.stream == pl
	var t := _music
	_music = _music_old
	_music_old = t
	if not resume:
		_music.stream = pl
		_music.volume_db = MUSIC_DB if first else MUSIC_SILENT_DB
		_music.play()
	if first:
		return
	_music_tween = create_tween().set_parallel().set_ignore_time_scale()
	_music_tween.tween_property(_music, "volume_db", MUSIC_DB, MUSIC_SWITCH) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_OUT)
	_music_tween.tween_property(_music_old, "volume_db", MUSIC_SILENT_DB, MUSIC_SWITCH) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN)
	_music_tween.chain().tween_callback(_music_old.stop)


func quit(code := 0) -> void:
	## Quit via here: streams still playing when the engine shuts down are reported as leaked, so
	## stop everything and let the audio server drop its playbacks for a few frames first.
	## Nothing may start meanwhile: refuse new sounds and freeze the game (ships restart loops).
	if _quitting:
		return
	_quitting = true
	Release.end_session()   # [release] a clean exit: no "closed by surprise" note next time
	get_tree().paused = true
	if _music_tween:
		_music_tween.kill()
	_music.stop()
	_music_old.stop()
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
	if _quitting or e.is_empty() or _active.get(ev, 0) >= e["max"]:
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
