extends Node2D
## Builds a playable level from map JSON (format cavern-map/1).
## Physics: StaticBody2D + CollisionPolygon2D (engine decomposes concave shapes).
## Visuals: Polygon2D fill with rock shader, Line2D edges, pads, background.

const ROCK_SHADER := preload("res://shaders/rock.gdshader")
const BG_SHADER := preload("res://shaders/bg.gdshader")
const LAYER_TERRAIN := 1

var data: Dictionary
var size := Vector2(2000, 1500)
var pads: Array[Dictionary] = []   # {pos: Vector2, width: float, home: int}

var _rock_mat := ShaderMaterial.new()
var _bg_mat := ShaderMaterial.new()
var _bg: ColorRect
var _edges: Array[Line2D] = []
var _pad_nodes: Array[Node2D] = []


func build(map: Dictionary) -> void:
	data = map
	size = Vector2(map["size"][0], map["size"][1])
	_rock_mat.shader = ROCK_SHADER
	_bg_mat.shader = BG_SHADER

	_bg = ColorRect.new()
	_bg.position = Vector2(-1000, -1000)
	_bg.size = size + Vector2(2000, 2000)
	_bg.material = _bg_mat
	_bg.z_index = -10
	add_child(_bg)

	var body := StaticBody2D.new()
	body.name = "Terrain"
	body.collision_layer = LAYER_TERRAIN
	body.collision_mask = 0
	body.physics_material_override = PhysicsMaterial.new()
	body.physics_material_override.bounce = 0.25
	body.physics_material_override.friction = 0.6
	add_child(body)

	for flat in map["solids"]:
		var pts := _to_points(flat)
		if pts.size() < 3:
			continue
		var cp := CollisionPolygon2D.new()
		cp.polygon = pts
		cp.build_mode = CollisionPolygon2D.BUILD_SOLIDS
		body.add_child(cp)
		var poly := Polygon2D.new()
		poly.polygon = pts
		poly.material = _rock_mat
		poly.antialiased = false
		add_child(poly)

	for e in map.get("edges", []):
		var ln := Line2D.new()
		ln.points = _to_points(e["points"])
		ln.closed = e.get("closed", true)
		ln.joint_mode = Line2D.LINE_JOINT_ROUND
		ln.z_index = 1
		add_child(ln)
		_edges.append(ln)

	for p in map["pads"]:
		var pad := {"pos": Vector2(p["pos"][0], p["pos"][1]), "width": float(p.get("width", 110)), "home": int(p.get("home", -1))}
		pads.append(pad)
		var n := Node2D.new()
		n.position = pad["pos"]
		n.z_index = 2
		n.set_meta("pad", pad)
		n.draw.connect(_draw_pad.bind(n))
		add_child(n)
		_pad_nodes.append(n)

	App.style_changed.connect(apply_style)
	apply_style()


func apply_style() -> void:
	_rock_mat.set_shader_parameter("fill_a", App.col("rock.a"))
	_rock_mat.set_shader_parameter("fill_b", App.col("rock.b"))
	_rock_mat.set_shader_parameter("line_c", App.col("rock.line"))
	_rock_mat.set_shader_parameter("pattern", int(App.num("rock.pattern")))
	_rock_mat.set_shader_parameter("scale", App.num("rock.scale", 1.0))
	_bg_mat.set_shader_parameter("top", App.col("bg.top"))
	_bg_mat.set_shader_parameter("bottom", App.col("bg.bottom"))
	_bg_mat.set_shader_parameter("grid_color", App.col("bg.grid_color"))
	_bg_mat.set_shader_parameter("stars", App.num("bg.stars"))
	_bg_mat.set_shader_parameter("grid", App.num("bg.grid"))
	_bg_mat.set_shader_parameter("map_size", size)
	var w := App.num("edge.width", 2.0)
	for ln in _edges:
		ln.default_color = App.col("edge.color")
		ln.width = w
		ln.visible = w > 0.0
	for n in _pad_nodes:
		n.queue_redraw()


func _draw_pad(n: Node2D) -> void:
	var pad: Dictionary = n.get_meta("pad")
	var w: float = pad["width"]
	var c := App.col("pad")
	n.draw_rect(Rect2(-w / 2, -2, w, 6), c)
	if pad["home"] >= 0:
		var hc := App.ship_color(pad["home"])
		for i in 5:
			var x := -w / 2 + (i + 0.5) * w / 5
			n.draw_rect(Rect2(x - 4, -8, 8, 4), hc)
	else:
		# neutral refuel pad: hazard stripes
		for i in int(w / 12):
			n.draw_line(Vector2(-w / 2 + i * 12, 4), Vector2(-w / 2 + i * 12 + 6, -2), c.darkened(0.4), 2)


func home_pad(slot: int) -> Dictionary:
	for p in pads:
		if p["home"] == slot:
			return p
	var homes := pads.filter(func(p): return p["home"] >= 0)
	if homes.is_empty():
		homes = pads
	return homes[slot % homes.size()]


func pad_under(pos: Vector2, half_width: float) -> Dictionary:
	for p in pads:
		var pp: Vector2 = p["pos"]
		if absf(pos.x - pp.x) < p["width"] / 2 - half_width * 0.5 and pos.y < pp.y and pp.y - pos.y < 24:
			return p
	return {}


static func _to_points(flat: Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	for i in range(0, flat.size() - 1, 2):
		out.append(Vector2(flat[i], flat[i + 1]))
	return out
