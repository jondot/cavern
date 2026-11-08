extends Control
## Per-viewport HUD: hull / fuel bars, ammo, missiles, supply status, missile-lock warning, scoreboard.

var game: Node
var ship_name := ""
var label_idx := 0
var message := ""
var font: Font


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["JetBrains Mono", "Menlo", "SF Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
	font = sf


func _process(_d: float) -> void:
	queue_redraw()


func _draw() -> void:
	var hc := App.col("hud", Color.WHITE)
	var bg := App.col("hud_bg", Color(0, 0, 0, 0.5))
	var ship: Node = game.get_ship(ship_name) if ship_name != "" else null

	if ship:
		var x := 14.0
		var y := 14.0
		draw_rect(Rect2(x - 6, y - 6, 268, 54), bg)
		var sc := App.ship_color(ship.slot)
		draw_rect(Rect2(x, y, 10, 40), sc)
		draw_string(font, Vector2(x + 18, y + 12), "%s · %s" % [ship.pilot.to_upper(), ArsenalScript.hull(ship.hull)["name"].to_upper()], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, hc)
		_bar(Vector2(x + 18, y + 18), "HULL", ship.health / 100.0, hc)
		_bar(Vector2(x + 18, y + 30), "FUEL", ship.fuel / 100.0, hc)
		draw_string(font, Vector2(x + 180, y + 12), "K%d D%d" % [ship.kills, ship.deaths], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, hc)
		var warn := Color(1, 0.3, 0.2)
		var blink := int(Time.get_ticks_msec() / 250) % 2 == 0
		var ammo_c := hc if ship.ammo > 10 or blink else warn
		draw_string(font, Vector2(x + 180, y + 27), "AMMO %02d" % ship.ammo if ship.ammo > 0 else "NO AMMO", HORIZONTAL_ALIGNMENT_LEFT, -1, 11, ammo_c)
		var mx: int = ship.missiles_max
		draw_string(font, Vector2(x + 180, y + 40), "MSL " + "▲".repeat(ship.missiles) + "·".repeat(maxi(0, mx - ship.missiles)), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hc)
		var by := y + 54 + _power_badge(ship, Vector2(x - 6, y + 54), hc, bg)
		_curse_badge(ship, Vector2(x - 6, by), hc, bg)
		game.modes.draw_hud(self, ship)     # race / cargo / teams panel, goal arrow, callouts
		if game.mission:
			game.mission.draw_hud(self, ship)   # mission goal panel, tutorial prompts
		if ship.landed and game.level:
			_center_at(_supply_text(ship), 13, hc, size.y - 24)
		if not ship.alive:
			_center("WRECKED", 22, hc)
		elif ship.alive:
			_missile_warning(ship, warn)

	if label_idx == 0:
		# scoreboard
		var ships: Array = game.all_ships()
		var y2 := 18.0
		for s in ships:
			var t: String = game.modes.score_text(s)   # kills, laps or pods
			draw_rect(Rect2(size.x - 128, y2 - 9, 8, 8), App.ship_color(s.slot))
			draw_string(font, Vector2(size.x - 114, y2), t, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, hc)
			y2 += 15
		var goal: String = game.modes.goal_text()
		if goal != "":
			draw_string(font, Vector2(size.x - 128, y2 + 2), goal, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, hc * Color(1, 1, 1, 0.7))
		var hint := "F1-F5 / TAB look: %s   ESC pause" % App.style()["name"]
		var hw := font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
		draw_string(font, Vector2(size.x - hw - 14, size.y - 10), hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hc * Color(1, 1, 1, 0.7))

	var b: String = game.banner()
	if b != "":
		var big := 72 if b != "GO!" else 56
		_center_at(b, big, App.col("ui.accent", hc), size.y / 2 - 30)
	if message != "":
		_center(message, 18, hc)


const ArsenalScript := preload("res://scripts/arsenal.gd")
const POWER_NAMES := ArsenalScript.SPECIAL_NAMES

func _power_badge(ship: Node, p: Vector2, hc: Color, bg: Color) -> float:
	## the held power-up (with its key), or the one running right now
	var kind := ""
	var line := ""
	var frac := -1.0
	if ship.shield_t > 0.0:
		kind = "shield"; line = "SHIELD %.1fs" % ship.shield_t; frac = ship.shield_t / ship.SHIELD_TIME
	elif ship.chute:
		kind = "parachute"; line = "PARACHUTE OPEN"
	elif ship.power != "":
		kind = ship.power
		var key := App.key_name(ship.local_index, App.ACTIONS.find("power")) if ship.local_index >= 0 else "?"
		line = "%s  · press %s" % [POWER_NAMES.get(kind, kind.to_upper()), key]
		if ship.power_uses > 1:
			line = "%s ×%d  · press %s" % [POWER_NAMES.get(kind, kind.to_upper()), ship.power_uses, key]
	if kind == "":
		return 0.0
	_badge(p, kind, line, frac, hc, bg)
	return 38.0


func _curse_badge(ship: Node, p: Vector2, hc: Color, bg: Color) -> void:
	## a silly mystery-crate effect and how long it still lasts
	if ship.curse == "" or not ship.alive:
		return
	var line := "%s  %.0fs" % [ArsenalScript.CURSE_NAMES.get(ship.curse, ship.curse.to_upper()), ceilf(ship.curse_t)]
	_badge(p, ship.curse, line, ship.curse_t / ArsenalScript.CURSE_TIME, hc, bg)


func _badge(p: Vector2, kind: String, line: String, frac: float, hc: Color, bg: Color) -> void:
	var col := Look.kind_color(kind)
	draw_rect(Rect2(p, Vector2(268, 34)), bg)
	draw_rect(Rect2(p + Vector2(6, 4), Vector2(26, 26)), col.darkened(0.35))
	draw_texture_rect(Look.icon(kind), Rect2(p + Vector2(8, 6), Vector2(22, 22)), false, Color.WHITE)
	draw_string(font, p + Vector2(40, 15), line, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, hc)
	if frac >= 0.0:
		var r := Rect2(p + Vector2(40, 21), Vector2(214, 6))
		draw_rect(r, col * Color(1, 1, 1, 0.25))
		r.size.x *= clampf(frac, 0.0, 1.0)
		draw_rect(r, col)


func _supply_text(ship: Node) -> String:
	var pad: Dictionary = game.level.pad_under(ship.position, 11.0)
	if pad.is_empty():
		return ""
	var parts := []
	for svc in pad["services"]:
		match svc:
			"fuel": parts.append("REFUEL")
			"repair": parts.append("REPAIR")
			"ammo": parts.append("REARM %d/%d" % [ship.ammo, ship.ammo_max])
			"missiles":
				if pad["stock"] < 0: parts.append("MISSILES")
				elif pad["stock"] == 0: parts.append("DEPOT EMPTY")
				else: parts.append("MISSILES (%d in depot)" % pad["stock"])
	return " · ".join(parts)


func _missile_warning(ship: Node, warn: Color) -> void:
	## a missile has a lock on us: flash a warning and point at each one from the screen centre
	var ms: Array = game.missiles_tracking(ship.name)
	if ms.is_empty():
		return
	if int(Time.get_ticks_msec() / 180) % 2 == 0:
		_center_at("▲ MISSILE LOCK ▲", 16, warn, 86.0)
	var c := size / 2.0
	var r := minf(size.x, size.y) * 0.5 - 46.0
	for m in ms:
		var to: Vector2 = m.position - ship.position
		var dir := to.normalized()
		var near := clampf(1.0 - to.length() / 900.0, 0.15, 1.0)
		var tip := c + dir * r
		var side := dir.orthogonal() * 9.0
		var col := Color(warn, 0.45 + 0.55 * near)
		draw_colored_polygon(PackedVector2Array([tip + dir * 14.0, tip + side, tip - side]), col)
		draw_string(font, tip - dir * 18.0 - Vector2(10, -4), "%d" % int(to.length() / 10.0), HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)


func _center_at(t: String, sz: int, c: Color, y: float) -> void:
	if t == "":
		return
	var w := font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
	draw_string(font, Vector2((size.x - w) / 2, y), t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, c)


func _bar(p: Vector2, label: String, v: float, c: Color) -> void:
	draw_string(font, p + Vector2(0, 9), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, c)
	var r := Rect2(p + Vector2(36, 1), Vector2(110, 8))
	draw_rect(r, c * Color(1, 1, 1, 0.25))
	var fill := c if v > 0.25 else Color(1, 0.25, 0.2)
	r.size.x *= clampf(v, 0.0, 1.0)
	draw_rect(r, fill)


func _center(t: String, sz: int, c: Color) -> void:
	var w := font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
	draw_string(font, Vector2((size.x - w) / 2, size.y / 2), t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, c)
