extends Control
## GTA-style radar in the bottom-left of each pilot's screen: a round, north-up window onto the cave
## centred on your ship. Rock, pads, other pilots and missiles; pilots and your home pad that are
## off the radar stick to its rim so you always know which way to go.
##
## The cave is drawn once (in map pixels) by a Node2D that is only moved and scaled each frame;
## the round shape is the mask node's `clip_children`, no per-frame polygon clipping.

const SCALE := 0.085             # radar px per map px: same zoom whatever the radar size (84 px rim ~ 1000 map px)

var game: Node
var hud: Control                 # whose ship_name we follow
var _r := 70.0
var _mask: Control
var _terrain: Node2D
var _blips: Node2D
var _overlay: Control
var _level: Node
var _rev := -1                   # level.terrain_rev drawn (breakable walls)


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mask = Control.new()
	_mask.clip_children = CanvasItem.CLIP_CHILDREN_AND_DRAW
	_mask.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_mask.draw.connect(_draw_disc)
	add_child(_mask)
	_terrain = Node2D.new()
	_terrain.draw.connect(_draw_terrain)
	_mask.add_child(_terrain)
	_blips = Node2D.new()
	_blips.draw.connect(_draw_blips)
	_mask.add_child(_blips)
	_overlay = Control.new()
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay.draw.connect(_draw_overlay)
	add_child(_overlay)
	App.style_changed.connect(_terrain.queue_redraw)


func _process(_d: float) -> void:
	var cell := get_parent() as Control
	if not cell:
		return
	_r = clampf(minf(cell.size.x, cell.size.y) * 0.13, 48.0, 84.0)
	var d := Vector2(_r, _r) * 2.0
	position = Vector2(16.0, cell.size.y - d.y - 16.0)
	size = d
	_mask.size = d
	_overlay.size = d
	if game.level != _level or (_level and _level.terrain_rev != _rev):
		_level = game.level
		_rev = _level.terrain_rev if _level else -1
		_terrain.queue_redraw()
	var ship: Node = _ship()
	visible = _level != null and ship != null
	if not visible:
		return
	var sc := SCALE
	_terrain.scale = Vector2(sc, sc)
	_terrain.position = Vector2(_r, _r) - ship.position * sc
	_mask.queue_redraw()
	_blips.queue_redraw()
	_overlay.queue_redraw()


func _ship() -> Node:
	return game.get_ship(hud.ship_name) if hud and hud.ship_name != "" else null


func _to_radar(p: Vector2, me: Vector2) -> Vector2:
	return Vector2(_r, _r) + (p - me) * SCALE


func _draw_disc() -> void:
	# the mask: the disc's shape clips the cave and blips drawn under it
	# open air is the light "road" (like streets on a city radar); rock is dark
	var air := Color(0.62, 0.66, 0.72).lerp(App.col("hud", Color.WHITE), 0.25)
	_mask.draw_circle(Vector2(_r, _r), _r, Color(air, 0.72))


func _draw_terrain() -> void:
	if not _level:
		return
	var rock := App.col("hud_bg", Color.BLACK).darkened(0.6)
	rock.a = 0.88
	_level.hazards.draw_zones(_terrain, _level.data, App.col)   # water / lava / wind under the rock
	for poly in _level.solid_polys():
		_terrain.draw_colored_polygon(poly, rock)
	# the world beyond the map is solid too
	var big := 20000.0
	var s: Vector2 = _level.size
	for r in [Rect2(-big, -big, s.x + 2 * big, big), Rect2(-big, s.y, s.x + 2 * big, big),
			Rect2(-big, 0, big, s.y), Rect2(s.x, 0, big, s.y)]:
		_terrain.draw_rect(r, rock)


func _draw_blips() -> void:
	var ship: Node = _ship()
	if not ship or not _level:
		return
	var me: Vector2 = ship.position
	for pad in _level.pads:
		var p := _to_radar(pad["pos"], me)
		var w := maxf(float(pad["width"]) * SCALE, 6.0)
		_blips.draw_rect(Rect2(p - Vector2(w / 2.0, 2.0), Vector2(w, 4.0)), _level._pad_color(pad))
	for c in _level.crates:   # crates waiting to be picked up, in their kind's colour
		if c["present"]:
			var cp := _to_radar(c["pos"] - Vector2(0, 15), me)
			_blips.draw_rect(Rect2(cp - Vector2(3.5, 3.5), Vector2(7, 7)), Color(0, 0, 0, 0.7))
			_blips.draw_rect(Rect2(cp - Vector2(2.5, 2.5), Vector2(5, 5)), Look.kind_color(c["kind"]))
	_level.hazards.draw_live(_blips, _to_radar.bind(me))   # turrets, gates, switches
	for m in game.missiles():
		_blips.draw_circle(_to_radar(m.position, me), 2.5, Color(1.0, 0.25, 0.2))
	if game.arsenal:   # mines and bouncy bombs in their pickup colour
		for b in game.arsenal.bodies(["mine", "bomb"]):
			_blips.draw_circle(_to_radar(b.position, me), 2.5, Look.kind_color("mines" if b.kind == "mine" else "bomb"))
	game.modes.minimap_blips(self, _blips, ship)   # race rings, cargo pod


func _draw_overlay() -> void:
	var ship: Node = _ship()
	if not ship:
		return
	var c := Vector2(_r, _r)
	var hc := App.col("hud", Color.WHITE)
	var me: Vector2 = ship.position
	_overlay.draw_arc(c, _r, 0.0, TAU, 64, Color(0, 0, 0, 0.6), 5.0, true)
	_overlay.draw_arc(c, _r - 1.0, 0.0, TAU, 64, Color(hc, 0.85), 2.0, true)
	# home pad: inside it's a pad blip already; outside, a house marker on the rim points home
	var home: Dictionary = _level.home_pad(ship.slot) if _level else {}
	if not home.is_empty():
		var hp := _to_radar(home["pos"], me)
		if hp.distance_to(c) > _r - 6.0:
			var e := c + (hp - c).normalized() * (_r - 6.0)
			_overlay.draw_circle(e, 7.0, Color(0, 0, 0, 0.7))
			_overlay.draw_string(Ui.font(700), e + Vector2(-4.5, 4.5), "H", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, App.ship_color(ship.slot))
	# other pilots: a dot, pinned to the rim when they're out of range
	for s in game.all_ships():
		if s == ship or not s.alive:
			continue
		var p := _to_radar(s.position, me)
		var col := App.ship_color(s.slot)
		if p.distance_to(c) > _r - 5.0:
			var dir := (p - c).normalized()
			var tip := c + dir * (_r - 2.0)
			var side := dir.orthogonal() * 5.0
			_overlay.draw_colored_polygon(PackedVector2Array([tip, tip - dir * 9.0 + side, tip - dir * 9.0 - side]), col)
			p = tip - dir * 17.0
		else:
			_overlay.draw_circle(p, 5.0, Color(0, 0, 0, 0.7))
			_overlay.draw_circle(p, 3.6, col)
			p += Vector2(9.0, 0.0)
		_pilot_number(p, s.slot, col)   # the pilot's number by its dot (access.gd: not colour alone)
	game.modes.minimap_overlay(self, _overlay, ship)   # rim arrow to the next ring / the pod
	# you: an arrow pointing where your nose points
	var fwd := Vector2.UP.rotated(ship.rotation)
	var side2 := fwd.orthogonal()
	var arrow := PackedVector2Array([c + fwd * 9.0, c - fwd * 6.0 + side2 * 6.0, c - fwd * 3.0, c - fwd * 6.0 - side2 * 6.0])
	_overlay.draw_colored_polygon(arrow, App.ship_color(ship.slot))
	_overlay.draw_polyline(arrow + PackedVector2Array([arrow[0]]), Color(1, 1, 1, 0.9), 1.5, true)


func _pilot_number(p: Vector2, slot: int, col: Color) -> void:
	var fs := roundi(11 * Access.hud_scale())
	var t := str(slot + 1)
	var w := Ui.font(700).get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
	var at := p + Vector2(-w / 2.0, fs * 0.36)
	_overlay.draw_string_outline(Ui.font(700), at, t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, 4, Color(0, 0, 0, 0.85))
	_overlay.draw_string(Ui.font(700), at, t, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, col)
