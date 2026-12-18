extends Control
## "Make a level": a kid-friendly cave editor that writes cavern-map/1 JSON (the model is CaveDoc).
##
## Prior art (what was taken from where):
##  - Worms Armageddon map editor, https://worms2d.info/Map_Editor_Guide : terrain is painted, not
##    built from shapes; one mouse button adds land, the other removes it; a few brush sizes.
##    -> Dig / Fill share one round brush, right-click does the opposite, S/M/L/XL brush pills.
##  - Super Mario Maker course maker, https://www.mariowiki.com/Course_Maker and
##    https://www.shacknews.com/article/112653/how-to-grab-copy-undo-delete-in-super-mario-maker-2-course-maker :
##    a small palette of big tool buttons, an undo that always works, tap to place / drag to move /
##    eraser, and one button to play the level right now and come back.  -> tool bar, Undo/Redo,
##    Move/Delete, TEST FLY that returns to the editor with everything kept.
##  - LittleBigPlanet "Popit" create mode (https://en.wikipedia.org/wiki/LittleBigPlanet_(2008_video_game)):
##    objects come from a goodies palette; gamepad-first with a cursor. -> the THINGS table in
##    CaveDoc builds the palette; a stick-driven cursor with A = use, B = opposite.
##  - Godot docs, BitMap / Geometry2D (https://docs.godotengine.org/en/stable/classes/class_bitmap.html,
##    https://docs.godotengine.org/en/stable/classes/class_geometry2d.html): opaque_to_polygons, grow_mask,
##    intersect/clip_polygons; holes come back clockwise. tools/gen_maps.py: tiles + hole splitting + check.
##  - Tiled's object layers (https://doc.mapeditor.org/en/stable/manual/objects/): Rectangle, Point and
##    Insert Tile tools each make one kind of object; rectangles are dragged out corner to corner and
##    resized by a corner handle; object-reference properties are drawn as arrows from one object to the
##    other. -> Area = drag a box (corner handle resizes), Race ring = a point with a size, the ring order
##    drawn as numbered arrows (dashed back to ring 1), a gate drawn wired to its switch.
##  - LittleBigPlanet's switches and wires (https://littlebigplanet.fandom.com/wiki/Switches): a switch is
##    placed separately and a visible wire shows what it opens. -> Gate tool: drag the bar wall to wall,
##    then click where its switch goes; a dashed wire joins them.
##  - Gravity Force 2 / Luola (water, turrets, doors) via scripts/hazards.gd's notes; Celeste-style
##    community editors (Ahorn / Lönn) keep entity handles small and draggable on top of the tiles.
##    -> every gate end, switch and area corner is its own handle under the Move tool and in place.
## Everything is engine UI (Ui helpers), drawn with CanvasItem draw calls + one shader for smooth rock.

signal back_requested
signal test_requested

const ROCK_SHADER := """
shader_type canvas_item;
uniform vec4 fill_col : source_color;
uniform vec4 rim_col : source_color;
void fragment() {
	float r = texture(TEXTURE, UV).r;          // bilinear L8 rock mask: 0.5 = the cave wall
	float w = max(fwidth(r), 0.01);
	float a = smoothstep(0.5 - w, 0.5 + w, r);
	float rim = 1.0 - smoothstep(0.9 - w, 0.9 + w, r);
	float px = 1.0 / max(length(fwidth(UV * vec2(textureSize(TEXTURE, 0)))), 1e-4);  // screen px per cell
	float hatch = step(0.5, fract((FRAGCOORD.x + FRAGCOORD.y) / 14.0)) * 0.12;      // so rock reads as solid
	vec3 c = fill_col.rgb * (1.0 - hatch);
	COLOR = vec4(mix(c, rim_col.rgb, rim * 0.8 * clamp(px / 2.0, 0.0, 1.0)), a * fill_col.a);
}
"""
const POCKET_SHADER := """
shader_type canvas_item;
uniform vec4 tint : source_color;
void fragment() { COLOR = vec4(tint.rgb, texture(TEXTURE, UV).r * tint.a); }
"""
const BRUSHES := [24.0, 48.0, 80.0, 130.0]
const BRUSH_NAMES := ["S", "M", "L", "XL"]
const GRAVITY := [60.0, 110.0, 150.0, 200.0]
const GRAVITY_NAMES := ["Moon", "Light", "Normal", "Heavy"]  # i18n
const DRAG := [0.04, 0.12, 0.3]
const DRAG_NAMES := ["Slippy", "Normal", "Thick"]  # i18n
const SIZES := [Vector2(2000, 1400), Vector2(2800, 1800), Vector2(3600, 2400)]
const SIZE_NAMES := ["Small", "Medium", "Big"]  # i18n
const SNAP := 32.0
const UNDO_MAX := 40

# kept across Test fly (the editor node is freed while the match runs)
static var session: CaveDoc
static var undo_stack: Array = []
static var redo_stack: Array = []
static var saved_path := ""
static var dirty := false

var start_copy := ""           # main.gd --editor=<map id>: start as a copy of that level
var doc: CaveDoc
var tools: Array = []          # [{id, label, thing?}]
var tool := "dig"
var tool_kind := {}            # thing id -> kind new ones get
var brush := 1
var grid := false
var zoom := 0.3
var selected := -1
var check_res := {}
var _task := -1
var _task_out := {}
var _check_at := 0.0
var _paint := 0                # 0 none, 1 primary (left / A), 2 secondary (right / B)
var _last_w := Vector2.ZERO
var _drag := -1
var _handle := "pos"           # which part of _drag is being dragged (CaveDoc.handle_at), or "new" for a fresh area / gate
var _grab := Vector2.ZERO      # cursor - item pos at the start of a whole-item drag (big areas don't jump)
var _anchor := Vector2.ZERO    # where a new area / gate drag started
var _switch_for := -1          # a gate waiting for its switch to be clicked in
var _pan_drag := false
var cursor := Vector2.ZERO     # canvas-local, mouse or gamepad
var _t := 0.0

var canvas: Control
var view: Node2D
var rock_sprite: Sprite2D
var pocket_sprite: Sprite2D
var overlay: Node2D
var rock_tex: ImageTexture
var pocket_tex: ImageTexture
var tool_buttons := {}
var brush_pills: Container
var grid_btn: Button
var name_edit: LineEdit
var desc_edit: LineEdit
var style_pills: Container
var grav_pills: Container
var drag_pills: Container
var break_pills: Container
var sel_box: VBoxContainer
var check_box: VBoxContainer
var hint: Label
var toast: Label
var start_panel: Control
var dialog: Control


func _ready() -> void:
	_fit()
	get_viewport().size_changed.connect(_fit)
	theme = Ui.theme()
	tools = [{"id": "dig", "label": "◯  Dig"}, {"id": "fill", "label": "●  Fill"}]  # i18n
	for t in CaveDoc.things():
		tools.append({"id": t["id"], "label": t["label"], "thing": t})
		tool_kind[t["id"]] = t["kinds"][0]
	tools.append({"id": "move", "label": "✥  Move"})  # i18n
	tools.append({"id": "delete", "label": "✕  Delete"})  # i18n
	_build()
	App.style_changed.connect(_restyle)
	if start_copy != "":
		_start_from_map(start_copy)
	elif session:
		_set_doc(session, false)
	else:
		_set_doc(CaveDoc.empty_box(SIZES[1]), true)   # behind the start page until a template is picked
		session = null
		_show_start()


func _fit() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size


# ------------------------------------------------------------------ layout

func _panel(margin := 10) -> PanelContainer:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", Ui.box(App.col("ui.panel", Color(App.col("ui.bg", Color.BLACK), 0.82)), Color(App.col("ui.fg", Color.WHITE), 0.10), 1, margin))
	return p


func _build() -> void:
	var bg := ColorRect.new()
	bg.color = App.col("ui.bg", Color(0.05, 0.05, 0.08))
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.name = "Bg"
	add_child(bg)
	var root := VBoxContainer.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.add_theme_constant_override("separation", 6)
	add_child(root)

	# top bar
	var top := _panel(8)
	root.add_child(top)
	var tb := HBoxContainer.new()
	tb.add_theme_constant_override("separation", 8)
	top.add_child(tb)
	tb.add_child(Ui.button("‹  BACK", _on_back))
	tb.add_child(Ui.button("NEW", _show_start))
	var t := Ui.heading("Make a level", 24)
	tb.add_child(t)
	toast = Ui.label("", 16, 0.9)
	toast.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	toast.clip_text = true
	tb.add_child(toast)
	tb.add_child(Ui.button("CHECK", func(): _run_check(true)))
	tb.add_child(Ui.button("TEST FLY", test_fly))
	tb.add_child(Ui.button("SAVE", func(): save_level(false)))
	tb.add_child(Ui.button("SHARE", share))

	var mid := HBoxContainer.new()
	mid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	mid.add_theme_constant_override("separation", 6)
	root.add_child(mid)

	# tools
	var left := _panel(8)
	left.custom_minimum_size.x = 206
	mid.add_child(left)
	var lsc := ScrollContainer.new()     # 11 tools + brush + undo don't fit a 720 px window otherwise
	lsc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lsc.follow_focus = true
	left.add_child(lsc)
	var lv := VBoxContainer.new()
	lv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lv.add_theme_constant_override("separation", 4)
	lsc.add_child(lv)
	lv.add_child(Ui.label("Tools", 15, 0.7))
	var g := ButtonGroup.new()
	for td in tools:
		var b := Button.new()
		b.toggle_mode = true
		b.button_group = g
		b.custom_minimum_size.y = 36
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.clip_text = true
		b.add_theme_font_size_override("font_size", 15)
		var id: String = td["id"]
		b.pressed.connect(func(): _pick_tool(id, true))
		tool_buttons[id] = b
		lv.add_child(b)
	lv.add_child(Ui.label("Brush", 15, 0.7))
	brush_pills = Ui.pills(BRUSH_NAMES, brush, _set_brush, 32.0, true)
	lv.add_child(brush_pills)
	var ur := HBoxContainer.new()
	ur.add_child(Ui.button("↶ Undo", undo))
	ur.add_child(Ui.button("↷ Redo", redo))
	lv.add_child(ur)
	grid_btn = Button.new()
	grid_btn.toggle_mode = true
	grid_btn.text = "#  Grid"
	grid_btn.toggled.connect(_set_grid)
	lv.add_child(grid_btn)

	# the cave
	canvas = Control.new()
	canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	canvas.clip_contents = true
	canvas.focus_mode = Control.FOCUS_NONE
	canvas.mouse_filter = Control.MOUSE_FILTER_STOP
	canvas.draw.connect(_draw_backdrop)
	canvas.gui_input.connect(_canvas_input)
	canvas.mouse_exited.connect(func(): _paint = 0)
	mid.add_child(canvas)
	view = Node2D.new()
	canvas.add_child(view)
	rock_sprite = Sprite2D.new()
	rock_sprite.centered = false
	rock_sprite.scale = Vector2(CaveDoc.CELL, CaveDoc.CELL)
	rock_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR
	var sm := ShaderMaterial.new()
	sm.shader = Shader.new()
	sm.shader.code = ROCK_SHADER
	rock_sprite.material = sm
	view.add_child(rock_sprite)
	pocket_sprite = Sprite2D.new()
	pocket_sprite.centered = false
	pocket_sprite.scale = rock_sprite.scale
	pocket_sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
	var pm := ShaderMaterial.new()
	pm.shader = Shader.new()
	pm.shader.code = POCKET_SHADER
	pm.set_shader_parameter("tint", Color(1.0, 0.55, 0.1, 0.65))
	pocket_sprite.material = pm
	view.add_child(pocket_sprite)
	overlay = Node2D.new()
	overlay.draw.connect(_draw_overlay)
	view.add_child(overlay)

	# level settings, selection, checklist
	var right := _panel(10)
	right.custom_minimum_size.x = 330
	mid.add_child(right)
	var sc := ScrollContainer.new()
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.follow_focus = true
	right.add_child(sc)
	var rv := VBoxContainer.new()
	rv.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rv.add_theme_constant_override("separation", 6)
	sc.add_child(rv)
	rv.add_child(Ui.label("Name", 15, 0.7))
	name_edit = LineEdit.new()
	name_edit.max_length = 40
	name_edit.text_changed.connect(_set_text.bind("name"))
	rv.add_child(name_edit)
	rv.add_child(HSeparator.new())
	sel_box = VBoxContainer.new()
	sel_box.add_theme_constant_override("separation", 6)
	rv.add_child(sel_box)
	rv.add_child(HSeparator.new())
	rv.add_child(Ui.heading("Checklist", 20))
	check_box = VBoxContainer.new()
	check_box.add_theme_constant_override("separation", 4)
	rv.add_child(check_box)
	rv.add_child(HSeparator.new())
	rv.add_child(Ui.heading("About the level", 20))
	rv.add_child(Ui.label("World look", 15, 0.7))
	var snames := []
	for s in App.styles:
		snames.append(str(s.get("name", s["id"])))
	style_pills = Ui.pills(snames, 0, _pick_style, 60.0, true)
	rv.add_child(style_pills)
	rv.add_child(Ui.label("Gravity", 15, 0.7))
	grav_pills = Ui.pills(GRAVITY_NAMES, 2, func(i): _set_meta("gravity", GRAVITY[i]), 60.0, true)
	rv.add_child(grav_pills)
	rv.add_child(Ui.label("Air", 15, 0.7))
	drag_pills = Ui.pills(DRAG_NAMES, 1, func(i): _set_meta("linear_damp", DRAG[i]), 60.0, true)
	rv.add_child(drag_pills)
	rv.add_child(Ui.label("Can blasts break the rock?", 15, 0.7))
	break_pills = Ui.pills(["Yes", "No"], 0, func(i): _set_meta("destructible", i == 0), 60.0, true)
	rv.add_child(break_pills)
	rv.add_child(Ui.label("What's special about it?", 15, 0.7))
	desc_edit = LineEdit.new()
	desc_edit.max_length = 120
	desc_edit.placeholder_text = "e.g. A long tunnel race"
	desc_edit.text_changed.connect(_set_text.bind("description"))
	rv.add_child(desc_edit)

	hint = Ui.label("", 15, 0.85)
	hint.clip_text = true
	var hp := _panel(6)
	hp.add_child(hint)
	root.add_child(hp)
	_restyle()


func _restyle() -> void:
	if not is_instance_valid(canvas):
		return
	var cap := App.col("rock.cap", Color(0.2, 0.2, 0.25))
	var fill := cap.lerp(App.col("rock.wall", Color.GRAY), 0.4)
	fill.a = 1.0
	# rock must stand out from the sky behind it even where a style keeps them close: push it away
	var sky := App.col("backdrop.top", Color.GRAY).lerp(App.col("backdrop.bottom", Color.BLACK), 0.5)
	var gap := fill.get_luminance() - sky.get_luminance()
	if absf(gap) < 0.3:
		fill = fill.darkened(0.6) if gap <= 0.0 or sky.get_luminance() > 0.5 else fill.lightened(0.5)
	(rock_sprite.material as ShaderMaterial).set_shader_parameter("fill_col", fill)
	(rock_sprite.material as ShaderMaterial).set_shader_parameter("rim_col", App.col("rock.rim_color", Color.WHITE).lerp(fill, 0.35))
	(get_node("Bg") as ColorRect).color = App.col("ui.bg", Color(0.05, 0.05, 0.08))
	canvas.queue_redraw()
	overlay.queue_redraw()


# ------------------------------------------------------------------ the level

func _set_doc(d: CaveDoc, fresh: bool) -> void:
	doc = d
	session = d
	if fresh:
		undo_stack.clear()
		redo_stack.clear()
		saved_path = ""
		dirty = false
		if doc.meta["style"] == "":
			doc.meta["style"] = str(App.style()["id"])
	selected = -1
	_sync_ui()
	_refresh_rock()
	_fit_view.call_deferred()
	_pick_tool(tool, false)
	_queue_check(0.0)


func _sync_ui() -> void:
	name_edit.text = str(doc.meta["name"])
	desc_edit.text = str(doc.meta["description"])
	var si := App.style_id_index(str(doc.meta["style"]))
	if si >= 0:
		Ui.set_pill(style_pills, si)
		App.set_style(si)
	Ui.set_pill(grav_pills, _nearest(GRAVITY, float(doc.meta["gravity"])))
	Ui.set_pill(drag_pills, _nearest(DRAG, float(doc.meta["linear_damp"])))
	Ui.set_pill(break_pills, 0 if bool(doc.meta.get("destructible", true)) else 1)
	_build_sel()


static func _nearest(vals: Array, v: float) -> int:
	var best := 0
	for i in vals.size():
		if absf(vals[i] - v) < absf(vals[best] - v):
			best = i
	return best


func _pick_style(i: int) -> void:
	_set_meta("style", str(App.styles[i]["id"]))
	App.set_style(i)


func _set_meta(k: String, v: Variant) -> void:
	_push_undo()
	doc.meta[k] = v


func _refresh_rock() -> void:
	var img := doc.rock.convert_to_image()
	if rock_tex and rock_tex.get_size() == Vector2(img.get_size()):
		rock_tex.update(img)
	else:
		rock_tex = ImageTexture.create_from_image(img)
		rock_sprite.texture = rock_tex
	overlay.queue_redraw()


func _fit_view() -> void:
	var cs := canvas.size
	if cs.x < 10.0:
		return
	zoom = minf(cs.x / doc.size.x, cs.y / doc.size.y) * 0.96
	view.scale = Vector2(zoom, zoom)
	view.position = (cs - doc.size * zoom) / 2.0
	cursor = cs / 2.0
	canvas.queue_redraw()


func _push_undo() -> void:
	undo_stack.append(doc.snapshot())
	if undo_stack.size() > UNDO_MAX:
		undo_stack.pop_front()
	redo_stack.clear()
	dirty = true


func undo() -> void:
	if undo_stack.is_empty():
		_say(tr("Nothing to undo"))
		return
	redo_stack.append(doc.snapshot())
	doc.restore(undo_stack.pop_back())
	_after_restore()


func redo() -> void:
	if redo_stack.is_empty():
		_say(tr("Nothing to redo"))
		return
	undo_stack.append(doc.snapshot())
	doc.restore(redo_stack.pop_back())
	_after_restore()


func _after_restore() -> void:
	selected = -1
	dirty = true
	_sync_ui()
	_refresh_rock()
	_queue_check(0.0)


func _changed() -> void:
	dirty = true
	_refresh_rock()
	_queue_check(0.5)


# ------------------------------------------------------------------ tools

func _pick_tool(id: String, from_button: bool) -> void:
	var t := CaveDoc.thing(id)
	if from_button and id == tool and not t.is_empty():
		# pressing a thing tool again cycles what it puts down
		var ks: Array = t["kinds"]
		tool_kind[id] = ks[(ks.find(tool_kind[id]) + 1) % ks.size()]
	if id != tool:
		_switch_for = -1
	tool = id
	for td in tools:
		var b: Button = tool_buttons[td["id"]]
		b.set_pressed_no_signal(td["id"] == tool)
		if td.has("thing") and td["thing"]["kinds"].size() == 1:
			b.text = "%s  %s" % [td["thing"].get("glyph", "•"), tr(td["label"])]
		elif td.has("thing"):
			b.text = "%s  %s: %s" % [td["thing"].get("glyph", "•"), tr(td["label"]), tr(td["thing"]["names"][tool_kind[td["id"]]])]
		else:
			b.text = td["label"]
	_build_sel()
	_update_hint()
	overlay.queue_redraw()


func _cycle_tool(step: int) -> void:
	var i := 0
	for k in tools.size():
		if tools[k]["id"] == tool:
			i = k
	_pick_tool(tools[wrapi(i + step, 0, tools.size())]["id"], false)


func _cycle_kind() -> void:
	if selected >= 0:
		var it := doc.items[selected]
		var ks: Array = CaveDoc.thing(it["thing"])["kinds"]
		_set_kind(selected, ks[(ks.find(it["kind"]) + 1) % ks.size()])
	elif not CaveDoc.thing(tool).is_empty():
		_pick_tool(tool, true)


func _update_hint() -> void:
	var h := ""
	match tool:
		"dig": h = tr("Drag to dig out air. Right-click fills rock back in. [ ] = brush size")
		"fill": h = tr("Click and drag to add rock. Right-click digs.")
		"move": h = tr("Drag anything to move it (gate ends, switches and area corners too). Drag empty space to look around.")
		"delete": h = tr("Click a thing to take it away.")
		"pod": h = tr("Click a floor to put the cargo pod there (only one). Pilots carry it home.")
		"checkpoint": h = tr("Click in the air to add the next race ring. 3 or more make a race! Right-click takes one away.")
		"zone": h = tr("Drag a box to fill it with %s (click the tool again to change). Drag its corner to resize.") % L10n.lower(tr(str(CaveDoc.thing("zone")["names"].get(tool_kind.get("zone", "water"), "Water"))))
		"turret": h = tr("Click next to a wall: the turret sticks to it and looks out.")
		"gate": h = tr("Drag from wall to wall for the gate, then click where its switch goes. Shoot the switch to open it!")
		_: h = tr("Click to put down a %s (click the tool again to change it). Right-click takes it away.") % L10n.lower(tr(str(CaveDoc.thing(tool)["names"].get(tool_kind.get(tool, ""), ""))))
	if _switch_for >= 0:
		h = tr("Now click where the gate's switch goes (a ship must be able to shoot it).")
	hint.text = h + tr("   •   Wheel: zoom   •   Middle drag: look around")
	if not Input.get_connected_joypads().is_empty():
		hint.text = "Stick: move   A: use   B: opposite   LB/RB: tool   Y: change   X: undo   Triggers: zoom   Start: menus"
	hint.tooltip_text = "Keys: 1-6 tools, Ctrl+Z undo, Ctrl+Y redo, G grid, Ctrl+S save. Gamepad: left stick = cursor, A = use, B = opposite, LB/RB = tool, Y = change kind, X = undo, right stick = look, triggers = zoom, Start = menus"


func _canvas_input(e: InputEvent) -> void:
	if e is InputEventMouseMotion:
		cursor = e.position
		if _pan_drag:
			view.position += e.relative
			canvas.queue_redraw()
		_drag_or_paint()
		overlay.queue_redraw()
	elif e is InputEventMouseButton:
		cursor = e.position
		if e.pressed:
			get_viewport().gui_release_focus()
		if e.button_index == MOUSE_BUTTON_WHEEL_UP and e.pressed:
			_zoom_at(e.position, 1.15)
		elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN and e.pressed:
			_zoom_at(e.position, 1.0 / 1.15)
		elif e.button_index == MOUSE_BUTTON_MIDDLE:
			_pan_drag = e.pressed
		elif e.button_index == MOUSE_BUTTON_LEFT or e.button_index == MOUSE_BUTTON_RIGHT:
			if e.pressed:
				_press(1 if e.button_index == MOUSE_BUTTON_LEFT else 2)
			else:
				_release()


func _world(p: Vector2) -> Vector2:
	return (p - view.position) / zoom


func _snapped_world(p: Vector2) -> Vector2:
	var w := _world(p)
	return w.snapped(Vector2(SNAP, SNAP)) if grid else w


func _zoom_at(p: Vector2, f: float) -> void:
	var w := _world(p)
	zoom = clampf(zoom * f, 0.08, 2.5)
	view.scale = Vector2(zoom, zoom)
	view.position = p - w * zoom
	canvas.queue_redraw()


func _press(button: int) -> void:
	if dialog or (start_panel and start_panel.visible):
		return
	var w := _snapped_world(cursor)
	var hh := doc.handle_at(_world(cursor), 12.0 / zoom * 0.5 + 6.0)
	var hit := int(hh.get("item", -1))
	if _switch_for >= 0 and button == 1 and _switch_for < doc.items.size():
		# second step of the Gate tool: this click places the switch
		_push_undo()
		doc.move_handle(_switch_for, "switch", w)
		doc.seat(doc.items[_switch_for])
		_select(_switch_for)
		_switch_for = -1
		_update_hint()
		_changed()
		Sound.play("dock")
		return
	_switch_for = -1
	match tool:
		"dig", "fill":
			_push_undo()
			_paint = button
			_last_w = w
			doc.stamp(w, BRUSHES[brush], (tool == "fill") == (button == 1))
			_changed()
		"move":
			if hit >= 0 and button == 1:
				_start_drag(hit, str(hh["handle"]))
			else:
				_pan_drag = true
		"delete":
			if hit >= 0:
				_remove(hit)
		_:
			if button == 2:
				if hit >= 0:
					_remove(hit)
			elif hit >= 0 and doc.items[hit]["thing"] == tool:
				_start_drag(hit, str(hh["handle"]))
			else:
				_push_undo()
				var pl := CaveDoc.place_of(tool)
				if pl == "area" or pl == "link":
					# drag out a box / a gate bar; the press point is one corner / end
					var it := doc.add_item(tool, tool_kind[tool], w, false)
					if pl == "area":
						it["poly"] = CaveDoc._rect_poly(Rect2(w, Vector2.ZERO))
					else:
						it["a"] = w
						it["b"] = w
					_anchor = w
					_drag = doc.items.size() - 1
					_handle = "new"
				else:
					doc.add_item(tool, tool_kind[tool], w)
					Sound.play("dock")
				_select(doc.items.size() - 1)
				_changed()


func _start_drag(k: int, handle: String) -> void:
	_push_undo()
	_select(k)
	_drag = k
	_handle = handle
	_grab = _world(cursor) - doc.items[k]["pos"]


func _drag_or_paint() -> void:
	if _drag >= 0 and _drag < doc.items.size():
		var w := _snapped_world(cursor)
		var it := doc.items[_drag]
		if _handle == "new" and it.has("poly"):
			it["poly"] = CaveDoc._rect_poly(Rect2(_anchor, w - _anchor).abs())
			it["pos"] = CaveDoc._bbox(it["poly"]).get_center()
		elif _handle == "new":
			doc.move_handle(_drag, "b", w)
		elif _handle == "pos":
			doc.move_handle(_drag, "pos", w - _grab)
		else:
			doc.move_handle(_drag, _handle, w)
		overlay.queue_redraw()
	elif _paint > 0:
		var w := _snapped_world(cursor)
		if w.distance_to(_last_w) > 2.0:
			doc.stroke(_last_w, w, BRUSHES[brush], (tool == "fill") == (_paint == 1))
			_last_w = w
			_changed()


func _release() -> void:
	if _drag >= 0 and _drag < doc.items.size():
		var it := doc.items[_drag]
		if _handle == "new":
			var small: bool = (CaveDoc._bbox(it["poly"]).size.length() < 40.0) if it.has("poly") else (it["a"].distance_to(it["b"]) < 30.0)
			if small:            # just a click: a ready-made one round the spot
				if it.has("poly"):
					it["poly"] = CaveDoc._rect_poly(Rect2(_anchor - Vector2(160, 100), Vector2(320, 200)))
				else:
					it["a"] = _anchor - Vector2(100, 0)
					it["b"] = _anchor + Vector2(100, 0)
			if it["thing"] == "gate":
				var mid: Vector2 = (it["a"] + it["b"]) / 2.0
				it["switch"] = mid + (it["b"] - it["a"]).normalized().orthogonal() * 140.0
				_switch_for = _drag
				_update_hint()
			Sound.play("dock")
		doc.seat(it)
		_changed()
		_build_sel()
	_drag = -1
	_handle = "pos"
	_paint = 0
	_pan_drag = false


func _remove(k: int) -> void:
	_push_undo()
	doc.items.remove_at(k)
	selected = -1
	_switch_for = -1
	_build_sel()
	_changed()


func _select(k: int) -> void:
	selected = k
	_build_sel()
	overlay.queue_redraw()


func _set_kind(k: int, kind: String) -> void:
	_push_undo()
	var it := doc.items[k]
	var was: String = it["kind"]
	it["kind"] = "-"
	if kind == "home" and was != "home":
		it["home"] = doc.free_home_slot()      # the first pilot without a home
	it["kind"] = kind
	tool_kind[it["thing"]] = kind
	_pick_tool(tool, false)
	_changed()


func _set_prop(k: int, key: String, v: Variant) -> void:
	_push_undo()
	doc.items[k][key] = v
	if key == "width" or key == "radius":
		doc.seat(doc.items[k])
	_build_sel()
	_changed()


func _reorder(k: int, step: int) -> void:
	## race rings: fly this one sooner / later
	_push_undo()
	selected = doc.reorder(k, step)
	_build_sel()
	_changed()


const NOTES := {  # i18n
	"pod": "Pilots pick it up and fly it to their home pad.",
	"turret": "It sticks to the nearest wall and shoots at everyone it sees.",
	"gate": "Drag its ends into the rock, and the round switch to where a ship can shoot it.",
	"zone": "Drag the box to move it, its bottom-right corner to resize it.",
}


func _build_sel() -> void:
	## the "Selected" box: whatever is selected, generically from its THINGS row
	if not is_instance_valid(sel_box):
		return
	for c in sel_box.get_children():
		c.queue_free()
	if selected < 0 or selected >= doc.items.size():
		var t := CaveDoc.thing(tool)
		if t.is_empty():
			sel_box.add_child(Ui.label("Tap a thing to change it.", 15, 0.75))
			return
		if t["kinds"].size() < 2:
			sel_box.add_child(Ui.label(NOTES.get(t["id"], "Click in the cave to put one down."), 15, 0.75, true))
			return
		sel_box.add_child(Ui.heading(tr("Next %s will be:") % L10n.lower(tr(t["label"])), 18))
		var names := []
		for kd in t["kinds"]:
			names.append(t["names"][kd])
		var tid: String = t["id"]
		sel_box.add_child(Ui.pills(names, t["kinds"].find(tool_kind[tid]), func(i): _set_tool_kind(tid, t["kinds"][i]), 60.0, true))
		return
	var it := doc.items[selected]
	var th := CaveDoc.thing(it["thing"])
	var k := selected
	sel_box.add_child(Ui.heading(tr("This %s") % (L10n.lower(tr(th["label"])) if th["kinds"].size() > 1 else doc.describe(k)), 18))
	if th["kinds"].size() > 1:
		var names := []
		for kd in th["kinds"]:
			names.append(th["names"][kd])
		sel_box.add_child(Ui.pills(names, th["kinds"].find(it["kind"]), func(i): _set_kind(k, th["kinds"][i]), 60.0, true))
	if NOTES.has(it["thing"]):
		sel_box.add_child(Ui.label(NOTES[it["thing"]], 14, 0.7, true))
	for pr in th["props"]:
		if not CaveDoc.prop_applies(pr, it["kind"]):
			continue
		sel_box.add_child(Ui.label(pr["label"], 15, 0.7))
		var vals: Array = pr["values"]
		var cur := vals.find(it.get(pr["key"], th["defaults"].get(pr["key"])))
		if cur < 0 and vals[0] is float:
			cur = _nearest(vals, float(it.get(pr["key"], 0)))
		var key: String = pr["key"]
		sel_box.add_child(Ui.pills(pr["names"], cur, func(i): _set_prop(k, key, vals[i]), 44.0, true))
	if it["thing"] == "checkpoint":   # ring order: numbered arrows on the map, changed here
		sel_box.add_child(Ui.label(tr("Ring %d of %d in the race") % [doc.order_of(k), doc.count_of("checkpoint")], 15, 0.7))
		var row := HBoxContainer.new()
		row.add_child(Ui.button("◀  Sooner", func(): _reorder(k, -1)))
		row.add_child(Ui.button("Later  ▶", func(): _reorder(k, 1)))
		sel_box.add_child(row)
	sel_box.add_child(Ui.button("✕  Take it away", func(): _remove(k)))


# ------------------------------------------------------------------ input (keys, gamepad)

func _unhandled_input(e: InputEvent) -> void:
	if dialog or (start_panel and start_panel.visible):
		return
	if get_viewport().gui_get_focus_owner() is LineEdit:
		return
	if e is InputEventKey and e.pressed and not e.echo:
		var used := true
		if e.ctrl_pressed or e.meta_pressed:
			match e.keycode:
				KEY_Z:
					if e.shift_pressed: redo()
					else: undo()
				KEY_Y: redo()
				KEY_S: save_level(false)
				_: used = false
		else:
			match e.keycode:
				KEY_BRACKETLEFT: _set_brush(brush - 1)
				KEY_BRACKETRIGHT: _set_brush(brush + 1)
				KEY_G: grid_btn.button_pressed = not grid_btn.button_pressed
				KEY_DELETE, KEY_BACKSPACE:
					if selected >= 0: _remove(selected)
				_:
					if e.keycode >= KEY_1 and e.keycode < KEY_1 + tools.size():
						_pick_tool(tools[e.keycode - KEY_1]["id"], true)
					else:
						used = false
		if used:
			get_viewport().set_input_as_handled()


func _input(e: InputEvent) -> void:
	# mouse clicks on tool buttons shouldn't leave keyboard / gamepad focus on them (A paints)
	if e is InputEventMouseButton and not e.pressed and get_viewport().gui_get_focus_owner() is BaseButton:
		get_viewport().gui_release_focus.call_deferred()
	if not (e is InputEventJoypadButton) or dialog or (start_panel and start_panel.visible):
		return
	var on_ui := get_viewport().gui_get_focus_owner() != null
	if e.button_index == JOY_BUTTON_START and e.pressed:
		if on_ui:
			get_viewport().gui_release_focus()
		else:
			Ui.first_focus(tool_buttons[tools[0]["id"]].get_parent())
		get_viewport().set_input_as_handled()
		return
	if on_ui:
		if e.button_index == JOY_BUTTON_B and e.pressed:
			get_viewport().gui_release_focus()   # B leaves the menus, back to the cave
			get_viewport().set_input_as_handled()
		return
	if e.button_index == JOY_BUTTON_A or e.button_index == JOY_BUTTON_B:
		if e.pressed:
			_press(1 if e.button_index == JOY_BUTTON_A else 2)
		else:
			_release()
	elif e.pressed:
		match e.button_index:
			JOY_BUTTON_LEFT_SHOULDER: _cycle_tool(-1)
			JOY_BUTTON_RIGHT_SHOULDER: _cycle_tool(1)
			JOY_BUTTON_X: undo()
			JOY_BUTTON_Y: _cycle_kind()
			JOY_BUTTON_DPAD_UP: _set_brush(brush + 1)
			JOY_BUTTON_DPAD_DOWN: _set_brush(brush - 1)
			_: return
	get_viewport().set_input_as_handled()


func _set_grid(on: bool) -> void:
	grid = on
	overlay.queue_redraw()


func _set_text(s: String, key: String) -> void:
	doc.meta[key] = s
	dirty = true


func _set_tool_kind(tid: String, kind: String) -> void:
	tool_kind[tid] = kind
	_pick_tool(tool, false)


func _keep_going() -> void:
	start_panel.visible = false
	_set_doc(session, false)


func _save_and_leave() -> void:
	if save_level(false):
		back_requested.emit()


func _set_brush(i: int) -> void:
	brush = clampi(i, 0, BRUSHES.size() - 1)
	Ui.set_pill(brush_pills, brush)
	overlay.queue_redraw()


func _process(dt: float) -> void:
	_t += dt
	if not is_instance_valid(canvas):
		return
	# gamepad: left stick = cursor, right stick = look around, triggers = zoom (only while not in the menus)
	if get_viewport().gui_get_focus_owner() == null and not dialog and not (start_panel and start_panel.visible):
		for dev in Input.get_connected_joypads():
			var l := Vector2(Input.get_joy_axis(dev, JOY_AXIS_LEFT_X), Input.get_joy_axis(dev, JOY_AXIS_LEFT_Y))
			var r := Vector2(Input.get_joy_axis(dev, JOY_AXIS_RIGHT_X), Input.get_joy_axis(dev, JOY_AXIS_RIGHT_Y))
			var z := Input.get_joy_axis(dev, JOY_AXIS_TRIGGER_RIGHT) - Input.get_joy_axis(dev, JOY_AXIS_TRIGGER_LEFT)
			if l.length() > 0.2:
				cursor = (cursor + l * l.length() * 700.0 * dt).clamp(Vector2.ZERO, canvas.size)
				_drag_or_paint()
				overlay.queue_redraw()
			if r.length() > 0.2:
				view.position -= r * 900.0 * dt
				canvas.queue_redraw()
			if absf(z) > 0.2:
				_zoom_at(cursor, 1.0 + z * 1.5 * dt)
	# a fresh check a moment after the last change, on a worker thread
	if _task < 0 and _check_at > 0.0 and _t >= _check_at:
		_check_at = 0.0
		var c := doc.copy()
		var out := {}
		_task_out = out
		_task = WorkerThreadPool.add_task(func(): out["r"] = c.check())
	if _task >= 0 and WorkerThreadPool.is_task_completed(_task):
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1
		if _task_out.has("r") and _check_at == 0.0:
			_apply_check(_task_out["r"])
	if not check_res.is_empty() and not check_res["problems"].is_empty():
		overlay.queue_redraw()   # pulsing rings


func _exit_tree() -> void:
	if _task >= 0:
		WorkerThreadPool.wait_for_task_completion(_task)
		_task = -1


# ------------------------------------------------------------------ flyability

func _queue_check(delay: float) -> void:
	_check_at = _t + maxf(delay, 0.01)


func _run_check(show: bool) -> Dictionary:
	var r := doc.check()
	_check_at = 0.0
	_apply_check(r)
	if show:
		_say(tr("Looks great! Ready to fly.") if r["problems"].is_empty() else (tr("Can be played, with some tips.") if r["ok"] else tr("Something needs fixing first.")))
	return r


func _apply_check(r: Dictionary) -> void:
	check_res = r
	var img := Image.create_from_data(doc.gw, doc.gh, false, Image.FORMAT_L8, r["pockets"])
	if pocket_tex and pocket_tex.get_size() == Vector2(img.get_size()):
		pocket_tex.update(img)
	else:
		pocket_tex = ImageTexture.create_from_image(img)
		pocket_sprite.texture = pocket_tex
	for c in check_box.get_children():
		c.queue_free()
	if r["problems"].is_empty():
		check_box.add_child(Ui.label("✔  Ready to fly!", 17))
	for p in r["problems"]:
		var b := Button.new()
		b.text = ("✖  " if p["level"] == "stop" else "★  ") + str(p["text"])
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size.x = 290
		b.add_theme_font_size_override("font_size", 15)
		if p["level"] == "stop":
			b.add_theme_color_override("font_color", Color(1.0, 0.55, 0.5))
		var pp: Dictionary = p
		b.pressed.connect(func(): _goto_problem(pp))
		check_box.add_child(b)
		if p.has("fix"):
			check_box.add_child(Ui.button("Fix it for me", func(): _fix(pp)))
	overlay.queue_redraw()


func _goto_problem(p: Dictionary) -> void:
	if p.has("pos"):
		view.position = canvas.size / 2.0 - p["pos"] * zoom
		canvas.queue_redraw()
	if p.has("item"):
		_select(int(p["item"]))


func _fix(p: Dictionary) -> void:
	if p.get("fix", "") == "seal" and check_res.has("pockets"):
		_push_undo()
		doc.seal(check_res["pockets"])
		_changed()
		_run_check(false)


# ------------------------------------------------------------------ drawing

func _draw_backdrop() -> void:
	var r := Rect2(Vector2.ZERO, canvas.size)
	var top := App.col("backdrop.top", Color(0.3, 0.4, 0.5))
	var bottom := App.col("backdrop.bottom", Color(0.05, 0.05, 0.1))
	canvas.draw_rect(r, Color(0, 0, 0))
	var m := Rect2(view.position, doc.size * zoom) if doc else r
	canvas.draw_polygon(PackedVector2Array([m.position, Vector2(m.end.x, m.position.y), m.end, Vector2(m.position.x, m.end.y)]),
		PackedColorArray([top, top, bottom, bottom]))


func _draw_overlay() -> void:
	if not doc:
		return
	var px := 1.0 / zoom          # one screen pixel in world units
	var fg := App.col("ui.fg", Color.WHITE)
	var accent := App.col("ui.accent", fg)
	if grid:
		var gc := Color(fg, 0.12)
		var x := 0.0
		while x <= doc.size.x:
			overlay.draw_line(Vector2(x, 0), Vector2(x, doc.size.y), gc, px)
			x += SNAP * 2.0
		var y := 0.0
		while y <= doc.size.y:
			overlay.draw_line(Vector2(0, y), Vector2(doc.size.x, y), gc, px)
			y += SNAP * 2.0
	overlay.draw_rect(Rect2(Vector2.ZERO, doc.size), Color(fg, 0.25), false, 2.0 * px)
	var f := Ui.font(650)
	var s := maxf(1.0, 0.5 / zoom)   # icons stay readable when zoomed far out
	# areas first (water / wind / lava sit under everything else)
	for k in doc.items.size():
		if doc.items[k]["thing"] == "zone":
			_draw_zone(doc.items[k], k == selected, px, s, f, accent)
	_draw_race(px, s, f)
	for k in doc.items.size():
		var it := doc.items[k]
		var p: Vector2 = it["pos"]
		var col := Look.kind_color(it["kind"], int(it.get("home", -1)))
		var w := doc.item_width(it)
		match it["thing"]:
			"zone", "checkpoint":
				pass                  # drawn above
			"turret":
				_draw_turret(it, k == selected, px, s, accent)
			"gate":
				_draw_gate(it, k == selected or k == _switch_for, px, s, accent)
			"pad":
				overlay.draw_rect(Rect2(p.x - w / 2.0, p.y - 8.0, w, 8.0), col)
				overlay.draw_rect(Rect2(p.x - w / 2.0, p.y - 8.0, w, 8.0), Color(1, 1, 1, 0.6), false, px)
				var ic := Look.icon(CaveDoc.thing("pad")["icon"].get(it["kind"], ""))
				if ic:
					overlay.draw_texture_rect(ic, Rect2(p.x - 18.0 * s, p.y - 12.0 - 36.0 * s, 36.0 * s, 36.0 * s), false, col)
				var tag := ""
				if it["kind"] == "home":
					tag = str(int(it["home"]) + 1)
				elif it["kind"] == "missiles":
					tag = "×%d" % int(it.get("stock", 3))
				if tag != "":
					overlay.draw_string(f, Vector2(p.x + 20.0 * s, p.y - 16.0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, int(26 * s), col)
			_:
				if it["thing"] == "pod":
					col = App.col("pod", App.col("pad.neutral", Color(0.9, 0.8, 0.5)))
				var r := Rect2(p.x - w * s / 2.0, p.y - w * s, w * s, w * s)
				overlay.draw_rect(r, col.darkened(0.55))
				overlay.draw_rect(r, col, false, maxf(2.0, px))
				var ic := Look.icon(CaveDoc.thing(it["thing"])["icon"].get(it["kind"], ""))
				if ic:
					overlay.draw_texture_rect(ic, r.grow(-4.0), false, col)
		if k == selected and CaveDoc.place_of(it["thing"]) == "floor":
			overlay.draw_rect(Rect2(p.x - w / 2.0, p.y - maxf(w, 50.0), w, maxf(w, 50.0) + 4.0).grow(10.0), accent, false, 3.0 * px)
	# problems: pulsing rings, red = must fix, yellow = tip
	if not check_res.is_empty():
		var pulse := 0.5 + 0.5 * sin(_t * 5.0)
		for pr in check_res["problems"]:
			if pr.has("pos"):
				var c := Color(1.0, 0.3, 0.25) if pr["level"] == "stop" else Color(1.0, 0.8, 0.2)
				overlay.draw_arc(pr["pos"] + Vector2(0, -20), 60.0 + 12.0 * pulse, 0.0, TAU, 40, Color(c, 0.5 + 0.5 * pulse), 4.0 * px)
	# the cursor: brush circle or a ghost of what will be put down
	if canvas.get_global_rect().has_point(canvas.get_global_transform() * cursor) or not Input.get_connected_joypads().is_empty():
		var w := _snapped_world(cursor)
		if _switch_for >= 0 and _switch_for < doc.items.size():
			var g: Dictionary = doc.items[_switch_for]
			overlay.draw_dashed_line(w, (g["a"] + g["b"]) / 2.0, Color(App.col("gate.switch_off", Color.RED), 0.8), 3.0 * px, 14.0 * px)
			overlay.draw_circle(w, CaveDoc.HZ.SWITCH_RADIUS, Color(App.col("gate.switch_off", Color.RED), 0.7))
			return
		match tool:
			"dig", "fill":
				overlay.draw_arc(w, BRUSHES[brush], 0.0, TAU, 48, Color(fg, 0.9), 2.0 * px)
				overlay.draw_arc(w, BRUSHES[brush] + 2.0 * px, 0.0, TAU, 48, Color(0, 0, 0, 0.5), px)
			"move", "delete":
				overlay.draw_circle(w, 6.0 * px, Color(fg, 0.9))
			"checkpoint":
				overlay.draw_arc(w, float(CaveDoc.thing("checkpoint")["defaults"]["radius"]), 0.0, TAU, 48, Color(_ring_col(), 0.5), 4.0 * px)
				overlay.draw_circle(w, 4.0 * px, Color(fg, 0.9))
			"zone":
				var zc := _zone_col(str(tool_kind["zone"]))
				overlay.draw_rect(Rect2(w, Vector2(60, 40) * s), Color(zc, 0.6), false, 2.0 * px)
				overlay.draw_circle(w, 4.0 * px, Color(fg, 0.9))
			"turret":
				overlay.draw_circle(w, CaveDoc.HZ.TURRET_RADIUS, Color(App.col("turret.eye", Color.RED), 0.5))
			"gate":
				overlay.draw_line(w - Vector2(40, 0) * s, w + Vector2(40, 0) * s, Color(App.col("gate.bar", Color(0.9, 0.8, 0.3)), 0.6), 8.0 * px)
				overlay.draw_circle(w, 4.0 * px, Color(fg, 0.9))
			_:
				var t := CaveDoc.thing(tool)
				var kind: String = tool_kind[tool]
				var ic := Look.icon(t["icon"].get(kind, ""))
				if ic:
					overlay.draw_texture_rect(ic, Rect2(w - Vector2(18, 36), Vector2(36, 36)), false, Color(Look.kind_color(kind, doc.free_home_slot()), 0.6))
				overlay.draw_circle(w, 4.0 * px, Color(fg, 0.9))


func _ring_col() -> Color:
	return App.col("checkpoint.ring", App.col("pad.neutral", Color(0.95, 0.9, 0.75)))


func _zone_col(kind: String) -> Color:
	var c := CaveDoc.HZ.zone_color(kind, App.col)
	return Color(c, 1.0)


func _draw_zone(it: Dictionary, sel: bool, px: float, s: float, f: Font, accent: Color) -> void:
	var poly: PackedVector2Array = it["poly"]
	var c := _zone_col(it["kind"])
	if not Geometry2D.triangulate_polygon(poly).is_empty():
		overlay.draw_colored_polygon(poly, Color(c, 0.35))
	var ring := poly.duplicate()
	ring.append(poly[0])
	overlay.draw_polyline(ring, Color(c, 0.9) if not sel else accent, (3.0 if sel else 2.0) * px)
	var bb := CaveDoc._bbox(poly)
	var name: String = tr(CaveDoc.thing("zone")["names"].get(it["kind"], it["kind"]))
	overlay.draw_string(f, bb.position + Vector2(10, 10 + 22 * s), name, HORIZONTAL_ALIGNMENT_LEFT, -1, int(22 * s), Color(c.lightened(0.4), 0.9))
	var fl := CaveDoc.zone_flow(it)
	if fl.length() > 1.0:              # which way it pushes: a row of arrows across the box
		var d := fl.normalized()
		var n := clampi(int(bb.size.length() / 260.0), 1, 6)
		var alen := clampf(fl.length() * 0.5, 30.0, 110.0) * s
		for i in n:
			var m := bb.position + bb.size * Vector2((i + 0.5) / n, 0.5 + (0.18 if i % 2 else -0.18))
			_arrow(m - d * alen / 2.0, m + d * alen / 2.0, Color(c.lightened(0.5), 0.85), 4.0 * px, 14.0 * s)
	if sel:
		overlay.draw_rect(Rect2(bb.end - Vector2(9, 9) * s, Vector2(18, 18) * s), accent)


func _draw_race(px: float, s: float, f: Font) -> void:
	## race rings in order: each one numbered, an arrow to the next, a dashed one back to the start
	var rings := []
	for k in doc.items.size():
		if doc.items[k]["thing"] == "checkpoint":
			rings.append(k)
	var ring := _ring_col()
	var nxt := App.col("checkpoint.next", App.col("ui.accent", Color(1.0, 0.8, 0.2)))
	for i in rings.size():
		var it := doc.items[rings[i]]
		var p: Vector2 = it["pos"]
		var r := float(it.get("radius", 90.0))
		var c := nxt if i == 0 else ring
		overlay.draw_arc(p, r, 0.0, TAU, 56, Color(c, 0.9), (6.0 if rings[i] == selected else 3.5) * maxf(px, 1.0))
		if rings[i] == selected:
			overlay.draw_arc(p, r + 8.0 * px, 0.0, TAU, 56, App.col("ui.accent", Color.WHITE), 2.0 * px)
		var label := str(i + 1)
		var fs := int(34 * s)
		var tw := f.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs)
		overlay.draw_string(f, p + Vector2(-tw.x / 2.0, fs * 0.35), label, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, c)
		if rings.size() < 2:
			continue
		var q: Vector2 = doc.items[rings[(i + 1) % rings.size()]]["pos"]
		var rq := float(doc.items[rings[(i + 1) % rings.size()]].get("radius", 90.0))
		if p.distance_to(q) <= r + rq + 10.0:
			continue
		var d := (q - p).normalized()
		var a := p + d * (r + 6.0)
		var b := q - d * (rq + 6.0)
		if i == rings.size() - 1:     # last -> first: the lap goes round again
			overlay.draw_dashed_line(a, b, Color(ring, 0.5), 3.0 * px, 18.0 * px)
			_arrow(b - d * 1.0, b, Color(ring, 0.5), 3.0 * px, 16.0 * s)
		else:
			_arrow(a, b, Color(ring, 0.8), 3.0 * px, 18.0 * s)


func _draw_turret(it: Dictionary, sel: bool, px: float, s: float, accent: Color) -> void:
	var p: Vector2 = it["pos"]
	var n := CaveDoc.turret_normal(it)
	var eye := App.col("turret.eye", Color(1, 0.2, 0.2))
	var body := App.col("turret.body", Color(0.35, 0.37, 0.4))
	var rr := CaveDoc.HZ.TURRET_RADIUS * maxf(s * 0.8, 1.0)
	if sel:                            # what it can see
		overlay.draw_arc(p, float(it.get("range", 650.0)), n.angle() - CaveDoc.HZ.TURRET_ARC, n.angle() + CaveDoc.HZ.TURRET_ARC, 48, Color(eye, 0.35), 2.0 * px)
	overlay.draw_line(p, p + n * (CaveDoc.HZ.TURRET_MUZZLE + 6.0) * maxf(s * 0.8, 1.0), body.lightened(0.3), 7.0 * maxf(s * 0.8, 1.0))
	overlay.draw_circle(p, rr, body)
	overlay.draw_circle(p + n * rr * 0.3, rr * 0.45, eye)
	overlay.draw_arc(p, rr, 0.0, TAU, 24, accent if sel else Color(1, 1, 1, 0.6), (3.0 if sel else 1.5) * px)


func _draw_gate(it: Dictionary, sel: bool, px: float, s: float, accent: Color) -> void:
	var a: Vector2 = it["a"]
	var b: Vector2 = it["b"]
	var sw: Vector2 = it["switch"]
	var bar := App.col("gate.bar", Color(0.9, 0.8, 0.3))
	var swc := App.col("gate.switch_off", Color(1, 0.3, 0.2))
	overlay.draw_dashed_line(sw, (a + b) / 2.0, Color(swc, 0.75), 3.0 * px, 14.0 * px)   # the wire
	overlay.draw_line(a, b, bar.darkened(0.3), CaveDoc.HZ.GATE_THICK)
	overlay.draw_line(a, b, bar, CaveDoc.HZ.GATE_THICK * 0.3)
	for e in [a, b]:
		overlay.draw_circle(e, 9.0 * maxf(s * 0.6, 1.0), accent if sel else Color(1, 1, 1, 0.8))
	overlay.draw_circle(sw, CaveDoc.HZ.SWITCH_RADIUS * maxf(s * 0.8, 1.0), bar)
	overlay.draw_circle(sw, CaveDoc.HZ.SWITCH_RADIUS * 0.6 * maxf(s * 0.8, 1.0), swc)
	if sel:
		overlay.draw_arc(sw, CaveDoc.HZ.SWITCH_RADIUS * maxf(s * 0.8, 1.0) + 6.0 * px, 0.0, TAU, 24, accent, 2.0 * px)


func _arrow(a: Vector2, b: Vector2, c: Color, width: float, head: float) -> void:
	overlay.draw_line(a, b, c, width)
	var d := (b - a).normalized()
	if d == Vector2.ZERO:
		return
	var o := d.orthogonal()
	overlay.draw_colored_polygon(PackedVector2Array([b + d * head * 0.3, b - d * head + o * head * 0.6, b - d * head - o * head * 0.6]), c)


# ------------------------------------------------------------------ save / share / test fly

func _say(text: String) -> void:
	toast.text = text
	var tw := create_tween()
	toast.modulate.a = 1.0
	tw.tween_interval(3.0)
	tw.tween_property(toast, "modulate:a", 0.0, 0.6)


func save_level(anyway: bool) -> bool:
	## check first; stop problems ask "Fix it first" / "Save anyway". Returns true when written.
	if not _can_export():
		return false
	var r := _run_check(false)
	if not r["ok"] and not anyway:
		var lines := []
		for p in r["problems"]:
			if p["level"] == "stop" and lines.size() < 3:
				lines.append("• " + str(p["text"]))
		_dialog(tr("Wait a moment!"), tr("Pilots might get stuck in this level:") + "\n" + "\n".join(lines),
			[["FIX IT FIRST", func(): _goto_problem(r["problems"].filter(func(p): return p["level"] == "stop")[0])],
			 ["SAVE ANYWAY", func(): save_level(true)]])  # i18n
		return false
	if doc.meta["id"] == "":
		doc.meta["id"] = "my-%s-%s" % [doc.slug(), String.num_int64(int(Time.get_unix_time_from_system()), 36)]
	doc.meta["version"] = int(doc.meta["version"]) + 1
	var m := doc.to_map()
	if not App.validate_map(m):
		_say(tr("Oops, that level could not be saved"))
		push_error("editor: exported map failed validate_map")
		return false
	DirAccess.make_dir_recursive_absolute(App.USER_MAPS)
	saved_path = "%s/%s.json" % [App.USER_MAPS, m["id"]]
	var fa := FileAccess.open(saved_path, FileAccess.WRITE)
	if fa == null:
		_say(tr("Oops, could not write the file"))
		return false
	fa.store_string(JSON.stringify(m, "\t"))
	fa.close()
	App.refresh_maps()             # shows up in the level picker straight away
	App.set_setting("map_id", m["id"])
	dirty = false
	_say(tr("Saved! \"%s\" is now in the level list.") % m["name"])
	return true


func share() -> void:
	if (saved_path == "" or dirty) and not save_level(false):
		return
	DisplayServer.clipboard_set(doc.to_json())
	_dialog(tr("Share your level"), tr("We copied your level. Paste it into a message to a friend: they copy it and press PASTE under More levels (or drop the level file on the game).\n\nThe file is here:\n%s\n\nWant everyone to fly it? Send it in for the community pack: they get it with GET MORE.") % ProjectSettings.globalize_path(saved_path),
		[["OK", func(): pass], ["SEND IT IN", func(): OS.shell_open(App.COMMUNITY_SUBMIT)]])  # i18n


func _can_export() -> bool:
	if not doc.items.any(func(it): return it["thing"] == "pad"):
		_dialog(tr("No pads yet"), tr("Use the Pad tool to put down a home pad, so your ship has somewhere to start."), [["OK", func(): _pick_tool("pad", false)]])
		return false
	return true


func test_fly() -> void:
	## play the level right now (one pilot, free play); leaving the match comes back here
	if not _can_export():
		return
	var m := doc.to_map()
	if not App.validate_map(m):
		_say(tr("Oops, that level can't be flown"))
		return
	session = doc
	App.test_map = JSON.stringify(m)
	test_requested.emit()


func _on_back() -> void:
	if dirty and not doc.items.is_empty():
		_dialog(tr("Leave the editor?"), tr("Your level isn't saved yet. (It stays here until you quit the game.)"),
			[["SAVE", _save_and_leave],
			 ["‹  LEAVE", func(): back_requested.emit()],
			 ["KEEP MAKING", func(): pass]])  # i18n
	else:
		back_requested.emit()


func _dialog(title: String, text: String, buttons: Array) -> void:
	_close_dialog()
	dialog = ColorRect.new()
	dialog.color = Color(0, 0, 0, 0.55)
	dialog.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(dialog)
	var cc := CenterContainer.new()
	cc.set_anchors_preset(Control.PRESET_FULL_RECT)
	dialog.add_child(cc)
	var p := _panel(22)
	p.custom_minimum_size.x = 560
	cc.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	p.add_child(v)
	v.add_child(Ui.heading(title, 26))
	v.add_child(Ui.label(text, 17, 0.9, true))
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 10)
	v.add_child(h)
	for b in buttons:
		var cb: Callable = b[1]
		h.add_child(Ui.button(b[0], func(): _close_dialog(); cb.call()))
	Ui.first_focus(h)


func _close_dialog() -> void:
	if dialog:
		dialog.queue_free()
		dialog = null


# ------------------------------------------------------------------ start: templates

func _show_start() -> void:
	if start_panel:
		start_panel.queue_free()
	start_panel = ColorRect.new()
	(start_panel as ColorRect).color = Color(App.col("ui.bg", Color.BLACK), 0.92)
	start_panel.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(start_panel)
	var cc := CenterContainer.new()
	cc.set_anchors_preset(Control.PRESET_FULL_RECT)
	start_panel.add_child(cc)
	var p := _panel(22)
	p.custom_minimum_size = Vector2(980, 0)
	cc.add_child(p)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	p.add_child(v)
	v.add_child(Ui.heading("Make a level", 34))
	v.add_child(Ui.label("Dig a cave, put down pads and crates, then fly it!", 17, 0.85))
	var top := HBoxContainer.new()
	top.add_theme_constant_override("separation", 10)
	v.add_child(top)
	var size_i := [1]
	var col1 := VBoxContainer.new()
	col1.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top.add_child(col1)
	col1.add_child(Ui.big_button("EMPTY BOX", "A big empty room to start from", func(): _start_new(CaveDoc.empty_box(SIZES[size_i[0]]))))
	col1.add_child(Ui.big_button("SOLID ROCK", "Dig every tunnel yourself", func(): _start_new(_solid_start(SIZES[size_i[0]]))))
	var szr := HBoxContainer.new()
	szr.add_child(Ui.label("Size  ", 16, 0.8))
	szr.add_child(Ui.pills(SIZE_NAMES, 1, func(i): size_i[0] = i, 80.0))
	col1.add_child(szr)
	if session and session.items.size() > 0:
		var col2 := VBoxContainer.new()
		col2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		top.add_child(col2)
		col2.add_child(Ui.big_button("KEEP GOING", tr("Back to \"%s\"") % session.meta["name"], _keep_going))
		col2.add_child(Ui.big_button("‹  BACK", "To the main menu", func(): back_requested.emit()))
	else:
		var col2 := VBoxContainer.new()
		col2.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		top.add_child(col2)
		col2.add_child(Ui.big_button("‹  BACK", "To the main menu", func(): back_requested.emit()))
	v.add_child(Ui.heading("…or start from a level (✎ = one you made, you change it; the others are copied)", 17))
	var sc := ScrollContainer.new()
	sc.custom_minimum_size = Vector2(0, 300)
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	sc.follow_focus = true
	v.add_child(sc)
	var g := GridContainer.new()
	g.columns = 5
	g.add_theme_constant_override("h_separation", 8)
	g.add_theme_constant_override("v_separation", 8)
	sc.add_child(g)
	var made := App.maps.filter(func(m): return m["source"] == "made")
	var rest := App.maps.filter(func(m): return m["source"] != "made")
	for m in made + rest:
		var d = JSON.parse_string(App.map_text(m["id"]))
		if not App.validate_map(d):
			continue
		var b := Button.new()
		b.custom_minimum_size = Vector2(178, 128)
		var id: String = m["id"]
		b.pressed.connect(func(): _start_from_map(id))
		var th := MapThumb.new()
		th.set_anchors_preset(Control.PRESET_FULL_RECT)
		th.offset_left = 6; th.offset_top = 6; th.offset_right = -6; th.offset_bottom = -28
		th.setup(d)
		b.add_child(th)
		var l := Ui.label(("✎ " if m["source"] == "made" else "") + tr(str(m["name"])), 14)
		l.set_anchors_preset(Control.PRESET_BOTTOM_WIDE)
		l.offset_top = -26; l.offset_left = 8; l.offset_right = -8
		l.clip_text = true
		l.mouse_filter = Control.MOUSE_FILTER_IGNORE
		b.add_child(l)
		g.add_child(b)
	Ui.first_focus(v)


func _solid_start(sz: Vector2) -> CaveDoc:
	var d := CaveDoc.solid(sz)
	d.stamp(Vector2(sz.x * 0.5, sz.y * 0.55), 160.0, false)   # a first room so the pad has air
	d.add_item("pad", "home", Vector2(sz.x * 0.5, sz.y * 0.55 + 100.0))
	return d


func _start_new(d: CaveDoc) -> void:
	d.meta["name"] = "My cave"
	if start_panel:
		start_panel.visible = false
	_set_doc(d, true)
	_say(tr("Dig with the left mouse button. Have fun!"))


func _start_from_map(id: String) -> void:
	var m = JSON.parse_string(App.map_text(id))
	if not App.validate_map(m):
		_say(tr("That level couldn't be opened"))
		return
	var d := CaveDoc.from_map(m)
	var mine := str(m.get("author", "")) == CaveDoc.AUTHOR and App.map_text(id) != "" and _is_user_map(id)
	if mine:
		d.meta["id"] = str(m["id"])            # editing your own level: same id, next version
		d.meta["version"] = int(m.get("version", 1))
	else:
		d.meta["name"] = tr("My %s") % tr(str(m.get("name", "cave")))
	if start_panel:
		start_panel.visible = false
	_set_doc(d, true)
	if mine:
		saved_path = "%s/%s.json" % [App.USER_MAPS, id]
	_say((tr("Changing \"%s\"") if mine else tr("Copied \"%s\". Make it your own!")) % tr(str(m.get("name", id))))


func _is_user_map(id: String) -> bool:
	for m in App.maps:
		if m["id"] == id:
			return str(m["path"]).begins_with(App.USER_MAPS)
	return false
