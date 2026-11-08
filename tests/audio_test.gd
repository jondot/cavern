extends Node
## Headless audio test:  ./run.sh test
## buses + effects are built, every sfx.json event loaded, a shuffled synthwave playlist crossfades track to track,
## a short fight makes the noises it should (counted by Sound.played on every play()), and the music follows
## the style: Luminara plays its own set, other styles the synthwave one, and only a set change crossfades.

var game: Node
var ok := true


func _check(cond: bool, what: String) -> void:
	print("RESULT %s %s" % ["pass" if cond else "FAIL", what])
	ok = ok and cond


func _hold(actions: Array) -> void:
	## press pilot 1's controls the way a player would (the game reads InputMap actions)
	for a in App.ACTIONS:
		if a in actions:
			Input.action_press("p0_" + a)
		else:
			Input.action_release("p0_" + a)


func _ready() -> void:
	await get_tree().create_timer(0.3).timeout
	game = get_node("/root/Main/Game")
	for b in ["Music", "SFX", "UI"]:
		_check(AudioServer.get_bus_index(b) > 0, "bus %s exists" % b)
	_check(AudioServer.get_bus_effect(AudioServer.get_bus_index("SFX"), 0) is AudioEffectReverb, "SFX bus has the style reverb")
	var d = JSON.parse_string(FileAccess.get_file_as_string("res://audio/sfx.json"))
	var missing := []
	for ev in d["events"]:
		var st = Sound.events.get(ev, {}).get("stream")
		if st == null or st.streams_count != d["events"][ev]["files"].size():
			missing.append(ev)
	_check(missing.is_empty(), "all %d sfx events loaded %s" % [d["events"].size(), missing])

	_check(Sound._music.playing, "music is playing")
	_check(App.style()["id"] != "luminara" and Sound.music_set == "synth", "low-g-arena's style plays the synthwave set")
	var pl := Sound._music.stream as AudioStreamPlaylist
	_check(pl.stream_count >= 6 and pl.shuffle and pl.loop and pl.fade_time >= 3.0,
		"synthwave playlist: %d tracks, shuffled, looping, %.0f s crossfade" % [pl.stream_count, pl.fade_time])
	var sets := Sound.music_sets()
	_check("synth" in sets and "luminara" in sets, "music sets found: %s" % [sets])
	for set_name in sets:
		var spl := Sound._playlist(set_name)
		var overlap := spl.shuffle and spl.loop
		for i in spl.stream_count:
			var st := spl.get_list_stream(i) as AudioStreamOggVorbis
			var hand_over := st.beat_count * 60.0 / st.bpm
			# a track must hand over to the next before it ends, or the playlist hard-cuts
			overlap = overlap and not st.loop and hand_over <= st.get_length() - spl.fade_time + 1.0
		_check(overlap, "%s: every one of %d tracks crossfades into the next" % [set_name, spl.stream_count])

	await get_tree().create_timer(3.2).timeout    # countdown
	_check(Sound.played.get("count", 0) == 3 and Sound.played.get("go", 0) == 1, "countdown beeps %s" % Sound.played)
	var a = game.get_ship("Ship_1_0")
	var b = game.get_ship("Ship_1_1")
	_hold(["thrust", "fire"])
	await get_tree().create_timer(0.5).timeout
	_check(a._engine.playing, "engine loop plays while thrusting")
	_check(Sound.played.get("cannon", 0) >= 2, "cannon shots are heard (%d)" % Sound.played.get("cannon", 0))
	_hold(["missile"])
	await get_tree().create_timer(0.3).timeout
	_check(Sound.played.get("missile_launch", 0) >= 1, "missile launch is heard")
	_hold([])
	b.damage(30.0, a.slot)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(Sound.played.get("hull_hit", 0) >= 1, "hull hit is heard")
	b.damage(999.0, a.slot)
	await get_tree().process_frame
	_check(Sound.played.get("explosion", 0) >= 1, "death explosion is heard")
	await get_tree().create_timer(1.0).timeout
	_check(not a._engine.playing, "engine loop stops when thrust is released")
	game.set_paused(true)
	_check(AudioServer.is_bus_effect_enabled(AudioServer.get_bus_index("Music"), 0), "pause muffles the music")
	game.set_paused(false)
	_check(not AudioServer.is_bus_effect_enabled(AudioServer.get_bus_index("Music"), 0), "resume unmuffles")

	await _music_follows_style()

	App.set_setting("vol_music", 0.0)
	_check(AudioServer.is_bus_mute(AudioServer.get_bus_index("Music")), "music volume 0 mutes the bus")
	App.set_setting("vol_music", 0.6)

	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _music_follows_style() -> void:
	var start: int = App.style_index
	var synth_player: AudioStreamPlayer = Sound._music
	App.set_style(App.style_id_index("luminara"))
	_check(Sound.music_set == "luminara", "Luminara picks its own music set")
	var lum: AudioStreamPlaylist = Sound._music.stream
	var names: Array = lum.get_meta("tracks")
	_check(Sound._music.playing and Sound._music != synth_player and names.size() >= 5
		and names.all(func(n: String) -> bool: return n.begins_with("lum-")),
		"Luminara's playlist plays: %s" % [names])
	_check(synth_player.playing, "the synthwave set fades out under it rather than cutting")
	await get_tree().create_timer(Sound.MUSIC_SWITCH + 0.5).timeout
	_check(not synth_player.playing and is_equal_approx(Sound._music.volume_db, Sound.MUSIC_DB),
		"after the crossfade only Luminara's set plays, at full music level")
	var lum_player: AudioStreamPlayer = Sound._music
	App.set_quality(str(App.settings.get("quality", "high")))   # style_changed without a set change
	_check(Sound._music == lum_player and Sound._music.stream == lum and not synth_player.playing,
		"a style_changed that keeps the set doesn't restart the music")
	App.set_style(App.style_id_index("umbra"))
	_check(Sound.music_set == "synth" and Sound._music.playing and Sound._music.stream != lum,
		"another style (Umbra) switches back to the synthwave set")
	var umbra_player: AudioStreamPlayer = Sound._music
	App.set_style(App.style_id_index("papercraft"))
	_check(Sound._music == umbra_player and Sound.music_set == "synth", "Umbra -> Papercraft keeps the synthwave track playing")
	App.set_style(start)
	await get_tree().create_timer(Sound.MUSIC_SWITCH + 0.5).timeout
	_check(not lum_player.playing, "Luminara's set stopped after fading out")
