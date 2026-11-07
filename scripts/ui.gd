class_name Ui
## Shared look for menus and in-game overlays: one Theme built from the current style's `ui.*`
## colours, plus small widget helpers. Everything is regular Godot Control nodes, so mouse,
## keyboard (arrows / Enter / Esc) and gamepad (d-pad / A / B) focus navigation come for free.

static var _theme: Theme


static func theme() -> Theme:
	if _theme == null:
		_theme = Theme.new()
		var font := SystemFont.new()
		font.font_names = PackedStringArray(["JetBrains Mono", "Menlo", "SF Mono", "Consolas", "DejaVu Sans Mono", "monospace"])
		_theme.default_font = font
		_theme.default_font_size = 15
		restyle()
	return _theme


static func restyle() -> void:
	## re-colour the shared theme for the style on screen (App.style_changed)
	var th := theme()
	var fg := App.col("ui.fg", Color.WHITE)
	var bg := App.col("ui.bg", Color(0.05, 0.05, 0.08))
	var accent := App.col("ui.accent", fg)
	var panel := App.col("ui.panel", Color(bg, 0.82))
	th.set_stylebox("panel", "PanelContainer", box(panel, Color(accent, 0.45), 1, 16))
	th.set_stylebox("normal", "Button", box(Color(bg, 0.35), Color(fg, 0.18), 1, 8))
	th.set_stylebox("hover", "Button", box(Color(accent, 0.22), Color(accent, 0.7), 1, 8))
	th.set_stylebox("focus", "Button", box(Color(0, 0, 0, 0), accent, 2, 8))
	th.set_stylebox("pressed", "Button", box(Color(accent, 0.4), accent, 1, 8))
	th.set_stylebox("disabled", "Button", box(Color(bg, 0.2), Color(fg, 0.08), 1, 8))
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
	b.set_corner_radius_all(4)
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


static func row(text: String, ctl: Control, label_w := 170.0) -> HBoxContainer:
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


static func first_focus(root: Node) -> void:
	## give keyboard / gamepad focus to the first focusable control under root
	for c in root.find_children("*", "Control", true, false):
		var ctl := c as Control
		if ctl.focus_mode == Control.FOCUS_ALL and ctl.is_visible_in_tree() and not (ctl is Button and ctl.disabled):
			ctl.grab_focus.call_deferred()
			return
