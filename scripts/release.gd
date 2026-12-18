class_name Release
## Things a shipped build needs that a git checkout doesn't: the version string, whether online
## play exists on this platform, and a crash note ("Cavern closed by surprise last time").
##
## Prior art / why it looks like this:
## - Godot writes its own rotating log files when `debug/file_logging/enable_file_logging` is on
##   (project.godot); we only point players at user://logs, no hand-rolled logger.
##   https://docs.godotengine.org/en/stable/tutorials/scripting/logging.html
## - The "unclean exit" marker is the same idea browsers, Unity (Player.log + "crashed last
##   session" flag) and Sentry's own session tracking use: write a file at start, delete it on a
##   clean quit, and a file that is still there next time means the last run died. One file per
##   process id, so two copies running side by side (./run.sh duo) don't mistake each other for
##   a crash.
## - Crash *reporting* (getsentry/sentry-godot) is the intended upgrade: it's a GDExtension whose
##   not wired in yet; it would
##   be configured through its own project settings, OFF unless a DSN is set.
## - Web builds have no ENet (browsers have no raw UDP sockets; Godot's web platform only offers
##   WebSocket / WebRTC), so online pages are hidden there.
##   https://docs.godotengine.org/en/stable/tutorials/export/exporting_for_web.html

const LOCK_DIR := "user://"
const LOCK_PREFIX := "running-"

static var crashed_last_time := false
static var _lock := ""


static func version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", "dev"))


static func online_available() -> bool:
	## ENet (UDP) multiplayer exists on desktop builds only
	return ClassDB.class_exists(&"ENetMultiplayerPeer") and not OS.has_feature("web")


static func internet_available() -> bool:
	## invites through the internet (no port forwarding) need the cavern_net add-on (iroh)
	return online_available() and ClassDB.class_exists(&"IrohTunnel")


static func begin_session() -> void:
	## called once at startup (App._ready). Leftover lock files of processes that no longer run
	## mean a run that never reached Sound.quit(): a crash, a kill or a power cut.
	if DisplayServer.get_name() == "headless" or OS.has_feature("web"):
		return   # tests and CI get killed by timeouts; browsers just close the tab
	for f in DirAccess.get_files_at(LOCK_DIR):
		if f.begins_with(LOCK_PREFIX) and f.ends_with(".lock"):
			var pid := f.trim_prefix(LOCK_PREFIX).trim_suffix(".lock").to_int()
			if pid > 0 and pid != OS.get_process_id() and not OS.is_process_running(pid):
				crashed_last_time = true
				DirAccess.remove_absolute(LOCK_DIR + f)
	_lock = "%s%s%d.lock" % [LOCK_DIR, LOCK_PREFIX, OS.get_process_id()]
	var fa := FileAccess.open(_lock, FileAccess.WRITE)
	if fa:
		fa.store_string("Cavern %s started %s\n" % [version(), Time.get_datetime_string_from_system()])


static func end_session() -> void:
	## clean quit (Sound.quit): this run did not crash
	if _lock != "" and FileAccess.file_exists(_lock):
		DirAccess.remove_absolute(_lock)
	_lock = ""


static func log_dir() -> String:
	return ProjectSettings.globalize_path("user://logs")


static func crash_note(parent: Control) -> void:
	## a friendly note in the menu corner after an unexpected exit; shown once
	if not crashed_last_time or OS.get_cmdline_user_args().size():
		return   # scripted runs (tests, screenshots) never show it
	crashed_last_time = false
	var panel := PanelContainer.new()
	panel.name = "CrashNote"
	panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_RIGHT, Control.PRESET_MODE_MINSIZE, 24)
	panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	panel.grow_vertical = Control.GROW_DIRECTION_BEGIN
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	panel.add_child(v)
	v.add_child(Ui.heading("Oops! Cavern closed by surprise last time.", 20))
	var l := Ui.label("If it keeps happening, the log files help us find out why.", 15, 0.85)
	v.add_child(l)
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	v.add_child(h)
	if not OS.has_feature("web"):
		var open := Ui.button("OPEN THE LOG FOLDER", func(): OS.shell_open(log_dir()))
		open.alignment = HORIZONTAL_ALIGNMENT_CENTER
		h.add_child(open)
	var ok := Ui.button("OK", panel.queue_free)
	ok.custom_minimum_size.x = 90
	ok.alignment = HORIZONTAL_ALIGNMENT_CENTER
	h.add_child(ok)
	parent.add_child(panel)
