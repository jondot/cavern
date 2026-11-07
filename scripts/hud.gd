extends Control
## Per-viewport HUD: hull / fuel bars, ammo, bombs, scoreboard.

var game: Node
var ship_name := ""
var label_idx := 0
var message := ""
var font: Font


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["JetBrains Mono", "Menlo", "SF Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
	sf.antialiasing = TextServer.FONT_ANTIALIASING_NONE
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
		draw_string(font, Vector2(x + 18, y + 12), "%s" % ship.pilot.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 13, hc)
		_bar(Vector2(x + 18, y + 18), "HULL", ship.health / 100.0, hc)
		_bar(Vector2(x + 18, y + 30), "FUEL", ship.fuel / 100.0, hc)
		draw_string(font, Vector2(x + 180, y + 12), "K%d D%d" % [ship.kills, ship.deaths], HORIZONTAL_ALIGNMENT_LEFT, -1, 13, hc)
		draw_string(font, Vector2(x + 180, y + 27), "AMMO %02d" % ship.ammo, HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hc)
		draw_string(font, Vector2(x + 180, y + 40), "BOMB " + "●".repeat(ship.bombs) + "·".repeat(3 - ship.bombs), HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hc)
		if ship.landed:
			draw_string(font, Vector2(size.x / 2 - 40, size.y - 24), "REFUELLING", HORIZONTAL_ALIGNMENT_LEFT, -1, 13, hc)
		if not ship.alive:
			_center("WRECKED", 22, hc)

	if label_idx == 0:
		# scoreboard
		var ships: Array = game.all_ships()
		var y2 := 18.0
		for s in ships:
			var t := "%s  %d" % [s.pilot, s.kills]
			draw_rect(Rect2(size.x - 128, y2 - 9, 8, 8), App.ship_color(s.slot))
			draw_string(font, Vector2(size.x - 114, y2), t, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, hc)
			y2 += 15
		draw_string(font, Vector2(14, size.y - 10), "F1-F5 / TAB style: %s   ESC menu" % App.style()["name"], HORIZONTAL_ALIGNMENT_LEFT, -1, 11, hc * Color(1, 1, 1, 0.7))

	if message != "":
		_center(message, 18, hc)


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
