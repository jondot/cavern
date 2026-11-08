class_name Ui
## Shared look for menus and in-game overlays: one Theme built from the current style's `ui.*`
## colours, plus small widget helpers. Everything is regular Godot Control nodes, so mouse,
## keyboard (arrows / Enter / Esc) and gamepad (d-pad / A / B) focus navigation come for free.

static var _theme: Theme
static var _fonts := {}


static func font(weight := 500) -> Font:
	## Fredoka (rounded, friendly; fonts/Fredoka.ttf, OFL) at a weight 300-700; symbols fall back to system fonts
	if not _fonts.has(weight):
		var fv := FontVariation.new()
		fv.base_font = load("res://fonts/Fredoka.ttf")
		fv.variation_opentype = {TextServerManager.get_primary_interface().name_to_tag("wght"): weight}
		var sym := SystemFont.new()
		sym.font_names = PackedStringArray(["DejaVu Sans", "Segoe UI Symbol", "Apple Symbols", "Noto Sans Symbols 2", "sans-serif"])
		fv.fallbacks = [sym]
		_fonts[weight] = fv
	return _fonts[weight]


static func theme() -> Theme:
	if _theme == null:
		_theme = Theme.new()
		_theme.default_font = font(500)
		_theme.default_font_size = 19
		restyle()
	return _theme


static func restyle() -> void:
	## re-colour the shared theme for the style on screen (App.style_changed)
	var th := theme()
	th.default_font_size = roundi(19 * Access.text_scale())   # "Words size" (access.gd); overrides: Access.scale_text
	var fg := App.col("ui.fg", Color.WHITE)
	var bg := App.col("ui.bg", Color(0.05, 0.05, 0.08))
	var accent := App.col("ui.accent", fg)
	var panel := App.col("ui.panel", Color(bg, 0.82))
	th.set_stylebox("panel", "PanelContainer", box(panel, Color(accent, 0.45), 2, 20))
	th.set_stylebox("normal", "Button", box(Color(fg, 0.08), Color(fg, 0.2), 2, 12))
	th.set_stylebox("hover", "Button", box(Color(accent, 0.25), Color(accent, 0.8), 2, 12))
	th.set_stylebox("focus", "Button", box(Color(0, 0, 0, 0), accent, 3, 12))
	th.set_stylebox("pressed", "Button", box(Color(accent, 0.45), accent, 2, 12))
	th.set_stylebox("hover_pressed", "Button", box(Color(accent, 0.55), accent, 2, 12))
	th.set_stylebox("disabled", "Button", box(Color(bg, 0.2), Color(fg, 0.08), 1, 12))
	th.set_stylebox("panel", "ScrollContainer", StyleBoxEmpty.new())
	th.set_stylebox("slider", "HSlider", box(Color(fg, 0.15), Color(0, 0, 0, 0), 0, 4))
	th.set_stylebox("grabber_area", "HSlider", box(Color(accent, 0.8), Color(0, 0, 0, 0), 0, 4))
	th.set_stylebox("grabber_area_highlight", "HSlider", box(accent, Color(0, 0, 0, 0), 0, 4))
	for t in ["OptionButton"]:
		th.set_stylebox("normal", t, box(Color(bg, 0.5), Color(fg, 0.25), 1, 6))
		th.set_stylebox("hover", t, box(Color(accent, 0.18), Color(accent, 0.7), 1, 6))
		th.set_stylebox("focus", t, box(Color(0, 0, 0, 0), accent, 2, 6))
		th.set_stylebox("pressed", t, box(Color(accent, 0.3), accent, 1, 6))
	th.set_stylebox("normal", "LineEdit", box(Color(bg, 0.6), Color(fg, 0.25), 1, 6))
	th.set_stylebox("focus", "LineEdit", box(Color(0, 0, 0, 0), accent, 2, 6))
	th.set_stylebox("panel", "PopupMenu", box(Color(bg, 0.96), Color(accent, 0.5), 1, 6))
	for t in ["Label", "Button", "OptionButton", "LineEdit", "CheckButton", "PopupMenu", "SpinBox"]:
		th.set_color("font_color", t, fg)
	th.set_color("font_hover_pressed_color", "Button", fg)
	for t in ["Button", "OptionButton", "CheckButton"]:
		th.set_color("font_hover_color", t, accent.lightened(0.3))
		th.set_color("font_focus_color", t, accent.lightened(0.3))
		th.set_color("font_pressed_color", t, fg)
	th.set_color("font_hover_color", "PopupMenu", accent.lightened(0.3))
	th.set_stylebox("hover", "PopupMenu", box(Color(accent, 0.25), Color(0, 0, 0, 0), 0, 4))


static func box(fill: Color, border: Color, bw: int, margin: int) -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = fill
	b.border_color = border
	b.set_border_width_all(bw)
	b.set_corner_radius_all(maxi(6, margin))
	b.set_content_margin_all(margin)
	b.content_margin_top = margin * 0.6
	b.content_margin_bottom = margin * 0.6
	return b


static func button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.pressed.connect(cb)
	return b


static func label(text: String, size := 15, alpha := 1.0, wrap := false) -> Label:
	var l := Label.new()
	l.text = text
	if wrap:   # only for paragraphs: a wrapping label in a grid collapses to one letter per line
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	if size != 15:
		l.add_theme_font_size_override("font_size", size)
	if alpha < 1.0:
		l.modulate = Color(1, 1, 1, alpha)
	return l


static func row(text: String, ctl: Control, label_w := 190.0) -> HBoxContainer:
	var h := HBoxContainer.new()
	var l := Label.new()
	l.text = text
	l.custom_minimum_size.x = label_w
	h.add_child(l)
	ctl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(ctl)
	return h


static func choice(items: Array, selected: int, cb: Callable) -> OptionButton:
	var o := OptionButton.new()
	for it in items:
		o.add_item(str(it))
	o.selected = clampi(selected, 0, items.size() - 1)
	o.item_selected.connect(cb)
	return o


static func slider(value: float, cb: Callable) -> HSlider:
	## 0..1 slider (volumes)
	var sl := HSlider.new()
	sl.min_value = 0.0
	sl.max_value = 1.0
	sl.step = 0.05
	sl.value = value
	sl.custom_minimum_size.y = 28
	sl.focus_mode = Control.FOCUS_ALL
	sl.value_changed.connect(cb)
	return sl


static func big_button(title: String, hint: String, cb: Callable) -> Button:
	## a chunky two-line button: big title, small friendly hint underneath
	var b := Button.new()
	b.custom_minimum_size.y = 66 if hint != "" else 54
	b.pressed.connect(cb)
	var v := VBoxContainer.new()
	v.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 0)
	v.offset_left = 20
	v.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_theme_constant_override("separation", -2)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var t := label(title, 26)
	t.add_theme_font_override("font", font(650))
	v.add_child(t)
	if hint != "":
		v.add_child(label(hint, 15, 0.75))
	for c in v.get_children():
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(v)
	b.set_meta("title", title)
	return b


static func pills(items: Array, selected: int, cb: Callable, min_w := 64.0, flow := false) -> Container:
	## a row of big toggle buttons, exactly one lit (kid-friendly replacement for dropdowns);
	## `flow` wraps onto more lines when they don't fit
	var h: Container = HFlowContainer.new() if flow else HBoxContainer.new()
	h.add_theme_constant_override("separation", 8)
	h.add_theme_constant_override("h_separation", 8)
	h.add_theme_constant_override("v_separation", 8)
	var g := ButtonGroup.new()
	for i in items.size():
		var b := Button.new()
		b.text = str(items[i])
		b.toggle_mode = true
		b.button_group = g
		b.custom_minimum_size = Vector2(min_w, 44)
		b.alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.button_pressed = i == selected
		b.pressed.connect(func(): cb.call(i))
		h.add_child(b)
	return h


static func set_pill(row: Container, i: int) -> void:
	for j in row.get_child_count():
		(row.get_child(j) as Button).set_pressed_no_signal(j == i)


static func heading(text: String, size := 24) -> Label:
	var l := label(text, size)
	l.add_theme_font_override("font", font(650))
	return l


static func first_focus(root: Node) -> void:
	## give keyboard / gamepad focus to the first focusable control under root
	for c in root.find_children("*", "Control", true, false):
		var ctl := c as Control
		if ctl.focus_mode == Control.FOCUS_ALL and ctl.is_visible_in_tree() and not (ctl is Button and ctl.disabled):
			ctl.grab_focus.call_deferred()
			return
