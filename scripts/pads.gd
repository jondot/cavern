class_name Pads
extends Node
## Which controller drives which pilot (node `App/Pads`, built by App).
##
## - Controllers are handed to pilots in the order they show up (1st -> pilot 1 ...). The level page's
##   "Controllers" row lets each pilot press A on their own pad to take a seat instead (menu.gd).
## - A pilot remembers their pad by its GUID: when it drops out (a Bluetooth pad going to sleep) the seat
##   waits for it, and a local match pauses until it's back. A different pad turned on then takes the empty seat.
## - The keyboard keys always work for every pilot as well; a pilot without a pad just has "Keys".
## - `rumble()` = Input.start_joy_vibration on the pilot's pad (setting `rumble`).
## Godot's own joypad mapping (SDL controller database) lines up Xbox, PlayStation, Switch and most
## other pads by button position, so A/B/X/Y here mean "bottom/right/left/top" on every brand.

signal changed
signal pad_lost(pilot: int)

var device: Array[int] = []     # pilot -> joypad device id, -1 = no pad (keys only)
var guid: Array[String] = []    # pilot -> the pad they had, so it gets its seat back after a reconnect
var _toast: Label
var _toast_tw: Tween


func _init() -> void:
	name = "Pads"
	process_mode = Node.PROCESS_MODE_ALWAYS   # the pause menu still hears pads come and go
	for i in App.MAX_LOCAL:
		device.append(-1)
		guid.append("")
	for dev in Input.get_connected_joypads():
		_seat(dev, false)


func _ready() -> void:
	Input.joy_connection_changed.connect(_on_joy)


func pilot_of(dev: int) -> int:
	return device.find(dev)


func assign(pilot: int, dev: int) -> void:
	## give `dev` (-1 = keys only) to `pilot`; whoever had it gets the pilot's old pad (a swap)
	if pilot < 0 or pilot >= device.size():
		return
	var other := device.find(dev) if dev >= 0 else -1
	if other >= 0 and other != pilot:
		device[other] = device[pilot]
		guid[other] = guid[pilot]
	device[pilot] = dev
	guid[pilot] = _guid(dev)
	App.setup_input()
	changed.emit()


func label(pilot: int) -> String:
	## short words for a pilot's controller (menu buttons)
	if device[pilot] < 0:
		return tr("Off") if guid[pilot] != "" else tr("Keys")
	return brand(_name(device[pilot]))


static func brand(joy_name: String) -> String:
	var n := joy_name.to_lower()
	for k in [["xbox", "Xbox"], ["xinput", "Xbox"], ["dualsense", "PlayStation"], ["dualshock", "PlayStation"],
			["playstation", "PlayStation"], ["ps4", "PlayStation"], ["ps5", "PlayStation"], ["switch", "Switch"],
			["joy-con", "Switch"], ["8bitdo", "8BitDo"], ["steam", "Steam"]]:   # brand names: not translated
		if n.contains(k[0]):
			return k[1]
	return App.tr("Pad")


static func _guid(dev: int) -> String:
	return Input.get_joy_guid(dev) if Input.get_connected_joypads().has(dev) else ""


static func _name(dev: int) -> String:
	return Input.get_joy_name(dev) if Input.get_connected_joypads().has(dev) else ""


func rumble(pilot: int, weak: float, strong: float, secs: float) -> void:
	if pilot < 0 or pilot >= device.size() or device[pilot] < 0 or not App.settings.get("rumble", true):
		return
	Input.start_joy_vibration(device[pilot], clampf(weak, 0.0, 1.0), clampf(strong, 0.0, 1.0), secs)


func _seat(dev: int, tell: bool) -> int:
	## a pad turned up: its own seat if it had one, else a seat whose pad went away, else the first free one
	if device.has(dev):
		return device.find(dev)
	var g := _guid(dev)
	var p := -1
	for i in device.size():   # several identical pads share a GUID: any waiting seat of that GUID will do
		if device[i] < 0 and guid[i] != "" and guid[i] == g:
			p = i
			break
	if p < 0:
		for i in device.size():
			if device[i] < 0 and guid[i] != "":
				p = i
				break
	if p < 0:
		p = device.find(-1)
	if p < 0:
		return -1
	device[p] = dev
	guid[p] = g
	if tell:
		say(App.tr("Pilot %d: %s controller ready") % [p + 1, brand(_name(dev))])
	return p


func _on_joy(dev: int, connected: bool) -> void:
	if connected:
		_seat(dev, true)
	else:
		var p := device.find(dev)
		if p < 0:
			return
		device[p] = -1   # the seat keeps `guid`: the same pad gets it back
		say(App.tr("Pilot %d's controller went off. Turn it on to carry on.") % (p + 1))
		pad_lost.emit(p)
	App.setup_input()
	changed.emit()


func say(text: String) -> void:
	## a short note at the bottom of the screen, over menus and matches
	if _toast == null:
		var layer := CanvasLayer.new()
		layer.layer = 90
		add_child(layer)
		_toast = Ui.label("", 18)
		_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_toast.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
		_toast.add_theme_constant_override("outline_size", 6)
		_toast.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
		_toast.offset_left = -480.0
		_toast.offset_right = 480.0
		_toast.offset_top = -96.0
		_toast.offset_bottom = -60.0
		_toast.mouse_filter = Control.MOUSE_FILTER_IGNORE
		layer.add_child(_toast)
	print("PADS ", text)
	_toast.text = text
	_toast.modulate.a = 1.0
	if _toast_tw:
		_toast_tw.kill()
	_toast_tw = create_tween()
	_toast_tw.tween_interval(3.5)
	_toast_tw.tween_property(_toast, "modulate:a", 0.0, 0.6)
