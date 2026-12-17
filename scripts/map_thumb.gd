class_name MapThumb
extends Control
## A little picture of a level for the level picker: the cave drawn from the map JSON's
## polygons in the colours of the level's own style, with its pads marked. Built-in levels have a
## real 3D picture instead (`maps/thumbs/<id>-v<version>.webp`, made by `./run.sh thumbs`).

const THUMBS := "res://maps/thumbs/%s-v%d.webp"

const HazardsScript := preload("res://scripts/hazards.gd")

var map: Dictionary
var _style: Dictionary
var _shot: Texture2D   # the rendered picture, when this exact map version has one


func setup(d: Dictionary) -> void:
	map = d
	var i := App.style_id_index(str(d.get("style", "")))
	_style = App.styles[i] if i >= 0 else App.style()
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS   # the picture is drawn ~3x smaller
	_shot = null
	if d.get("id") is String and str(d["id"]).is_valid_filename():
		var p := THUMBS % [d["id"], int(d.get("version", 1))]
		if ResourceLoader.exists(p):
			_shot = load(p)
	queue_redraw()


func _col(path: String, fallback: Color) -> Color:
	var v: Variant = _style
	for k in path.split("."):
		if not (v is Dictionary and v.has(k)):
			return fallback
		v = v[k]
	return Color.from_string(str(v), fallback)


func _draw() -> void:
	if map.is_empty() or size.x <= 0.0:
		return
	var top := _col("backdrop.top", Color(0.3, 0.4, 0.5))
	var bottom := _col("backdrop.bottom", Color(0.05, 0.05, 0.1))
	var r := Rect2(Vector2.ZERO, size)
	draw_polygon(PackedVector2Array([r.position, Vector2(r.end.x, 0), r.end, Vector2(0, r.end.y)]),
		PackedColorArray([top, top, bottom, bottom]))
	if _shot:   # the picture keeps its shape: fills the tile, cropping at most a little of a very tall or wide cave
		var ts := _shot.get_size()
		var k := minf(maxf(size.x / ts.x, size.y / ts.y), minf(size.x / ts.x, size.y / ts.y) * 1.3)
		var dst := Rect2((size - ts * k) / 2.0, ts * k)
		var vis := dst.intersection(Rect2(Vector2.ZERO, size))
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.02, 0.02, 0.03))
		draw_texture_rect_region(_shot, vis, Rect2((vis.position - dst.position) / k, vis.size / k))
		return
	var msz := Vector2(float(map["size"][0]), float(map["size"][1]))
	var sc := minf(size.x / msz.x, size.y / msz.y)
	var off := (size - msz * sc) / 2.0
	var xf := Transform2D(0.0, Vector2(sc, sc), 0.0, off)
	draw_set_transform_matrix(xf)
	var rock := _col("rock.cap", Color(0.2, 0.2, 0.25)).lerp(_col("rock.wall", Color.GRAY), 0.4)
	HazardsScript.draw_zones(self, map, _col)   # water / lava / wind, under the rock
	for s in map.get("solids", []):
		var pts := PackedVector2Array()
		for k in range(0, s.size() - 1, 2):
			pts.append(Vector2(float(s[k]), float(s[k + 1])))
		if pts.size() >= 3:
			_fill(pts, rock)
	var rim := _col("rock.rim_color", Color.WHITE)
	for e in map.get("edges", []):
		var pts := PackedVector2Array()
		var a: Array = e.get("points", [])
		for k in range(0, a.size() - 1, 2):
			pts.append(Vector2(float(a[k]), float(a[k + 1])))
		if e.get("closed", false) and pts.size() > 2:
			pts.append(pts[0])
		if pts.size() >= 2:
			draw_polyline(pts, Color(rim, 0.8), 1.5 / sc)
	var ships: Array = _style.get("ships", ["#ffffff"])
	for p in map.get("pads", []):
		var home := int(p.get("home", -1))
		var kind := str(p.get("kind", "home" if home >= 0 else "fuel"))
		var c: Color
		match kind:
			"home": c = Color.from_string(str(ships[home % ships.size()]), Color.WHITE)
			"ammo": c = _col("pad.ammo", Color(1, 0.8, 0.3))
			"missiles": c = _col("pad.missiles", Color(1, 0.4, 0.6))
			_: c = _col("pad.neutral", Color(0.6, 1, 0.8))
		var w := maxf(float(p.get("width", 100)), 7.0 / sc)
		var pos := Vector2(float(p["pos"][0]), float(p["pos"][1]))
		draw_rect(Rect2(pos - Vector2(w / 2.0, 3.0 / sc), Vector2(w, 6.0 / sc)), c)
	for cr in map.get("crates", []):   # power-up crates as small squares in their kind's colour
		var cc := _col("pad." + str(cr.get("kind", "")), Color(1, 1, 1))
		var cpos := Vector2(float(cr["pos"][0]), float(cr["pos"][1]) - 15.0)
		var hs := 5.0 / sc
		draw_rect(Rect2(cpos - Vector2(hs, hs), Vector2(hs * 2.0, hs * 2.0)), cc)
	HazardsScript.draw_static(self, map, _col, 1.0 / sc)   # gates, switches, turrets
	draw_set_transform_matrix(Transform2D.IDENTITY)


func _fill(pts: PackedVector2Array, c: Color) -> void:
	## a solid from a downloaded map may be a ring that touches or crosses itself, which the canvas
	## can't triangulate ("Invalid polygon data"): draw its convex pieces instead, or skip it
	if not Geometry2D.triangulate_polygon(pts).is_empty():
		draw_colored_polygon(pts, c)
		return
	for q in Geometry2D.decompose_polygon_in_convex(pts):
		if q.size() >= 3 and not Geometry2D.triangulate_polygon(q).is_empty():
			draw_colored_polygon(q, c)
