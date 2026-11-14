extends Control
## Per-viewport HUD: hull / fuel bars, ammo, missiles, supply status, missile-lock warning, scoreboard.

var game: Node
var ship_name := ""
var label_idx := 0
var message := ""
var font: Font
var _shown_hp := {}   # ship name -> health the bar's "just lost" part is easing down from


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["JetBrains Mono", "Menlo", "SF Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
	sf.fallbacks = [Ui.font(500)]   # letters a mono font lacks (Hebrew, accents): Heebo (ui.gd, l10n.gd)
	font = sf


func _process(_d: float) -> void:
	queue_redraw()


func _draw() -> void:
	var hc := App.col("hud", Color.WHITE)
	var bg := App.col("hud_bg", Color(0, 0, 0, 0.5))
	var ship: Node = game.get_ship(ship_name) if ship_name != "" else null

	var ts := Access.hud_scale()   # "Words size" (access.gd): the panels scale from their corner
	if label_idx < game.cameras.size():
		_ship_bars(game.cameras[label_idx])
	if ship and ship.alive and Access.helper(ship.local_index, "help_aim") and label_idx < game.cameras.size():
		Access.draw_aim(self, game.cameras[label_idx], Access.trajectory(game, ship, game.BULLET_SPEED), App.ship_color(ship.slot))
	if ship:
		draw_set_transform(Vector2.ZERO, 0.0, Vector2(ts, ts))
		var x := 14.0
		var y := 14.0
		draw_rect(Rect2(x - 6, y - 6, 268, 54), bg)
		var sc := App.ship_color(ship.slot)
		draw_rect(Rect2(x, y, 10, 40), sc)
		_num_badge(Vector2(x + 5, y + 20), ship.slot, 9.0)   # pilot number: colour is never the only cue
		draw_string(font, Vector2(x + 18, y + 12), "%s · %s" % [ship.pilot.to_upper(), tr(ArsenalScript.hull(ship.hull)["name"]).to_upper()], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, hc)
		_bar(Vector2(x + 18, y + 18), tr("HULL"), ship.health / 100.0, hc)
		_bar(Vector2(x + 18, y + 30), tr("FUEL"), ship.fuel / 100.0, hc)
		draw_string(font, Vector2(x + 180, y + 12), "K%d D%d" % [ship.kills, ship.deaths], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, hc)
		var warn := Color(1, 0.3, 0.2)
		var blink := Access.blink(250)   # gentle flashing: warnings stay on
		var ammo_c := hc if ship.ammo > 10 or blink else warn
		draw_string(font, Vector2(x + 180, y + 27), tr("AMMO %02d") % ship.ammo if ship.ammo > 0 else tr("NO AMMO"), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, ammo_c)
		var mx: int = ship.missiles_max
		draw_string(font, Vector2(x + 180, y + 40), tr("MSL") + " " + "▲".repeat(ship.missiles) + "·".repeat(maxi(0, mx - ship.missiles)), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hc)
		var by := y + 54 + _power_badge(ship, Vector2(x - 6, y + 54), hc, bg)
		_curse_badge(ship, Vector2(x - 6, by), hc, bg)
		draw_set_transform(Vector2.ZERO)
		game.modes.draw_hud(self, ship)     # race / cargo / teams panel, goal arrow, callouts
		if game.mission:
			game.mission.draw_hud(self, ship)   # mission goal panel, tutorial prompts
		if ship.landed and game.level:
			_center_at(_supply_text(ship), 13, hc, size.y - 24)
		if not ship.alive:
			_center(tr("WRECKED"), 22, hc)
		elif ship.alive:
			_missile_warning(ship, warn)

	if label_idx == 0:
		# scoreboard
		var ships: Array = game.all_ships()
		draw_set_transform(Vector2(size.x * (1.0 - ts), 0.0), 0.0, Vector2(ts, ts))
		var y2 := 18.0
		for s in ships:
			var t: String = game.modes.score_text(s)   # kills, laps or pods
			_num_badge(Vector2(size.x - 124, y2 - 4.5), s.slot, 6.5)
			draw_string(font, Vector2(size.x - 114, y2), t, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, hc)
			y2 += 15
		var goal: String = game.modes.goal_text()
		if goal != "":
			draw_string(font, Vector2(size.x - 128, y2 + 2), goal, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, hc * Color(1, 1, 1, 0.7))
		draw_set_transform(Vector2(size.x, size.y) * (1.0 - ts), 0.0, Vector2(ts, ts))
		var hint := tr("F1-F5 / TAB look: %s   ESC pause") % App.style()["name"]
		var hw := font.get_string_size(hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 11).x
		draw_string(font, Vector2(size.x - hw - 14, size.y - 10), hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hc * Color(1, 1, 1, 0.7))
		draw_set_transform(Vector2.ZERO)

	var b: String = game.banner()
	if b != "":
		_banner(tr(b), 76 if b != "GO!" else 60, App.col("ui.accent", hc), size.y / 2 - 30)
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
		kind = "shield"; line = tr("SHIELD %.1fs") % ship.shield_t; frac = ship.shield_t / ship.SHIELD_TIME
	elif ship.chute:
		kind = "parachute"; line = tr("PARACHUTE OPEN")
	elif ship.power != "":
		kind = ship.power
		var key := App.key_name(ship.local_index, App.ACTIONS.find("power")) if ship.local_index >= 0 else "?"
		line = tr("%s  · press %s") % [tr(POWER_NAMES.get(kind, kind.to_upper())), key]
		if ship.power_uses > 1:
			line = tr("%s ×%d  · press %s") % [tr(POWER_NAMES.get(kind, kind.to_upper())), ship.power_uses, key]
	if kind == "":
		return 0.0
	_badge(p, kind, line, frac, hc, bg)
	return 38.0


func _curse_badge(ship: Node, p: Vector2, hc: Color, bg: Color) -> void:
	## a silly mystery-crate effect and how long it still lasts
	if ship.curse == "" or not ship.alive:
		return
	var line := "%s  %.0fs" % [tr(ArsenalScript.CURSE_NAMES.get(ship.curse, ship.curse.to_upper())), ceilf(ship.curse_t)]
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
			"fuel": parts.append(tr("REFUEL"))
			"repair": parts.append(tr("REPAIR"))
			"ammo": parts.append(tr("REARM %d/%d") % [ship.ammo, ship.ammo_max])
			"missiles":
				if pad["stock"] < 0: parts.append(tr("MISSILES"))
				elif pad["stock"] == 0: parts.append(tr("DEPOT EMPTY"))
				else: parts.append(tr("MISSILES (%d in depot)") % pad["stock"])
	return " · ".join(parts)


func _missile_warning(ship: Node, warn: Color) -> void:
	## a missile has a lock on us: flash a warning and point at each one from the screen centre
	var ms: Array = game.missiles_tracking(ship.name)
	if ms.is_empty():
		return
	if Access.blink(180):
		_center_at(tr("▲ MISSILE LOCK ▲"), 16, warn, 86.0)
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


func _num_badge(c: Vector2, slot: int, r: float) -> void:
	## a round badge in the pilot's colour with their number on it
	var col := App.ship_color(slot)
	draw_circle(c, r + 1.0, Color(0, 0, 0, 0.6))
	draw_circle(c, r, col)
	var fs := int(r * 1.5)
	var t := str(slot + 1)
	var w := Ui.font(700).get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	draw_string(Ui.font(700), c + Vector2(-w / 2.0, fs * 0.36), t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Access.number_color(col))


func _banner(t: String, sz: int, c: Color, y: float) -> void:
	## the countdown / GO in the menus' heavy letter-spaced caps (the title face's 1 reads as I),
	## with a soft dark edge so it reads on any rock
	sz = roundi(sz * Access.hud_scale())
	var f := Ui.caps(700, 6.0)
	var w := f.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
	var at := Vector2((size.x - w) / 2, y)
	draw_string_outline(f, at, t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, 10, Color(0, 0, 0, 0.35))
	draw_string(f, at, t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, c)


func _center_at(t: String, sz: int, c: Color, y: float) -> void:
	if t == "":
		return
	sz = roundi(sz * Access.hud_scale())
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
	sz = roundi(sz * Access.hud_scale())
	var w := font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz).x
	draw_string(font, Vector2((size.x - w) / 2, size.y / 2), t, HORIZONTAL_ALIGNMENT_LEFT, -1, sz, c)


func _ship_bars(cam: Camera3D) -> void:
	## a small health bar floating over every ship in view
	var px := size / Vector2(cam.get_viewport().get_visible_rect().size)   # screen pixels -> HUD units
	var dt := get_process_delta_time()
	var w := 44.0 * Access.hud_scale()
	var h := 5.0 * Access.hud_scale()
	for s in game.all_ships():
		var key := str(s.name)
		var hp := clampf(s.health / 100.0, 0.0, 1.0)
		var shown: float = maxf(_shown_hp.get(key, hp), hp)
		shown = move_toward(shown, hp, dt * 0.6) if shown - hp < 0.5 else hp   # big jumps = respawn
		_shown_hp[key] = shown
		if not s.alive:
			_shown_hp[key] = 1.0
			continue
		var p3 := Look.to3(s.position + Vector2(0, -34.0 * s.hull_scale))
		if cam.is_position_behind(p3):
			continue
		var c := cam.unproject_position(p3) * px
		if not Rect2(Vector2.ZERO, size).grow(w).has_point(c):
			continue
		var r := Rect2(c - Vector2(w / 2.0, h), Vector2(w, h))
		draw_rect(r.grow(1.5), Color(0, 0, 0, 0.6))
		var col: Color = App.ship_color(s.slot) if hp > 0.3 else Color(1, 0.3, 0.2).lerp(Color(1, 0.85, 0.3), 0.5 if Access.blink(250) else 0.0)
		draw_rect(Rect2(r.position, Vector2(w * shown, h)), Color(1, 1, 1, 0.75))   # just lost
		draw_rect(Rect2(r.position, Vector2(w * hp, h)), col)
		if s.shield_t > 0.0:
			draw_rect(r.grow(2.5), Color(0.5, 0.9, 1.0, 0.9), false, 1.5)
