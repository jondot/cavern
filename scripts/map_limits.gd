class_name MapLimits
## Hard limits for cavern-map/1 data. Maps arrive from untrusted places (FETCH MAPS from any web
## server, a host streaming its map to every client, files dropped into user://maps), so before a
## map reaches the physics engine or CSG we bound everything that costs memory or CPU: raw bytes
## before JSON parsing, polygon / point / pad / crate counts, string lengths, and numbers (finite,
## in range). App.validate_map() calls check() first; the shape checks there stay as they were.
##
## Prior art: OWASP input-validation rules for untrusted documents (bound the raw size before
## decoding, cap collection sizes and nesting, allow-list types, reject non-finite numbers), and
## Godot's own HTTPRequest.body_size_limit for the download itself. Limits are ~20-50x the largest
## built-in map (30 KB, 60 solids, 141 points per polygon, 1215 points in total).
## https://cheatsheetseries.owasp.org/cheatsheets/Input_Validation_Cheat_Sheet.html

const MAX_BYTES := 1 << 20        # 1 MiB of JSON text, checked before parsing
const MAX_SIZE := 20000.0         # map width / height in px
const MIN_SIZE := 200.0
const MAX_SOLIDS := 2000
const MAX_POLY_POINTS := 4000     # points in one solid / edge
const MAX_TOTAL_POINTS := 60000   # all solids, and separately all edges
const MAX_EDGES := 2000
const MAX_PADS := 64
const MAX_CRATES := 256
const MAX_INDEX_MAPS := 200       # entries read from one downloaded index.json
const MAX_ID := 64
const MAX_NAME := 64
const MAX_TEXT := 600             # description
const COORD_MARGIN := 2000.0      # points may lie this far outside [0, size]


static func text_ok(text: String) -> bool:
	## cheap size gate for map JSON before JSON.parse_string
	return text.length() <= MAX_BYTES


static func file_ok(path: String) -> bool:
	## size gate for a map file on disk, before reading it
	var f := FileAccess.open(path, FileAccess.READ)
	return f != null and f.get_length() <= MAX_BYTES


static func check(d: Dictionary) -> String:
	## "" when the map is within limits, else a short reason (for logs and tests)
	for k in ["id", "name", "description", "style", "author", "format"]:
		if d.has(k) and not (d[k] is String):
			return "%s must be text" % k
	if str(d.get("id", "")).length() > MAX_ID or str(d.get("id", "")).strip_edges() == "":
		return "bad id"
	if str(d.get("name", "")).length() > MAX_NAME or str(d.get("style", "")).length() > MAX_ID \
			or str(d.get("author", "")).length() > MAX_NAME:
		return "name too long"
	if str(d.get("description", "")).length() > MAX_TEXT:
		return "description too long"
	if d.has("version") and not _num(d["version"], 0, 1e6):
		return "bad version"
	if d.has("players"):
		var pl = d["players"]
		if not (pl is Array) or pl.size() != 2 or not _num(pl[0], 1, 16) or not _num(pl[1], 1, 16):
			return "bad players"
	if d.has("physics"):
		var ph = d["physics"]
		if not (ph is Dictionary):
			return "bad physics"
		if ph.has("gravity") and not _num(ph["gravity"], -2000, 2000):
			return "bad gravity"
		if ph.has("linear_damp") and not _num(ph["linear_damp"], 0, 20):
			return "bad linear_damp"
	var sz = d.get("size")
	if not (sz is Array) or sz.size() != 2 or not _num(sz[0], MIN_SIZE, MAX_SIZE) or not _num(sz[1], MIN_SIZE, MAX_SIZE):
		return "bad size"
	var lo := -COORD_MARGIN
	var hi := Vector2(float(sz[0]), float(sz[1])) + Vector2.ONE * COORD_MARGIN

	var solids = d.get("solids")
	if not (solids is Array) or solids.size() > MAX_SOLIDS:
		return "too many solids"
	var total := 0
	for s in solids:
		var r := _points(s, lo, hi)
		if r < 0:
			return "bad solid"
		total += r
	if total > MAX_TOTAL_POINTS:
		return "too many points"

	if d.has("edges"):
		var edges = d["edges"]
		if not (edges is Array) or edges.size() > MAX_EDGES:
			return "too many edges"
		total = 0
		for e in edges:
			if not (e is Dictionary) or (e.has("closed") and not (e["closed"] is bool)):
				return "bad edge"
			var r := _points(e.get("points"), lo, hi)
			if r < 2:
				return "bad edge"
			total += r
		if total > MAX_TOTAL_POINTS:
			return "too many edge points"

	var pads = d.get("pads")
	if not (pads is Array) or pads.size() > MAX_PADS:
		return "too many pads"
	for p in pads:
		if not (p is Dictionary) or not _pos(p.get("pos"), lo, hi):
			return "bad pad"
		if p.has("width") and not _num(p["width"], 10, 2000): return "bad pad width"
		if p.has("home") and not _num(p["home"], -1, 63): return "bad pad home"
		if p.has("stock") and not _num(p["stock"], 0, 99): return "bad pad stock"
		if p.has("kind") and not (p["kind"] is String): return "bad pad kind"

	if d.has("crates"):
		var crates = d["crates"]
		if not (crates is Array) or crates.size() > MAX_CRATES:
			return "too many crates"
		for c in crates:
			if not (c is Dictionary) or not _pos(c.get("pos"), lo, hi):
				return "bad crate"
			if c.has("respawn") and not _num(c["respawn"], 0, 3600): return "bad crate respawn"
	return ""


static func _num(v: Variant, lo: float, hi: float) -> bool:
	## JSON numbers arrive as float; "1e999" parses to inf, which must never reach physics
	if not (v is float or v is int):
		return false
	var f := float(v)
	return is_finite(f) and f >= lo and f <= hi


static func _pos(v: Variant, lo: float, hi: Vector2) -> bool:
	return v is Array and v.size() == 2 and _num(v[0], lo, hi.x) and _num(v[1], lo, hi.y)


static func _points(v: Variant, lo: float, hi: Vector2) -> int:
	## flat [x0, y0, x1, y1, ...] list: number of points, or -1 when malformed / out of bounds
	if not (v is Array) or v.size() % 2 or v.size() > MAX_POLY_POINTS * 2:
		return -1
	for i in range(0, v.size(), 2):
		if not _num(v[i], lo, hi.x) or not _num(v[i + 1], lo, hi.y):
			return -1
	return v.size() / 2
