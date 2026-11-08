class_name Ui
## Shared look for menus and in-game overlays: one Theme built from the current style's `ui.*`
## colours, plus small widget helpers. Everything is regular Godot Control nodes, so mouse,
## keyboard (arrows / Enter / Esc) and gamepad (d-pad / A / B) focus navigation come for free.
##
## The look (owner, 2026-11-08: "too much like a crayon childish thing, make it better"): a quiet,
## grown-up indie-game front end in the manner of Ori, Hollow Knight, Celeste and Inside menus.
## A classical display face for the logo and page titles, a clean sans for everything else,
## letter-spaced small labels, 1 px lines, small corner radii, translucent panels with a soft
## shadow, a glow ring on the focused control and short Tween motion. No emoji-like glyphs.
##
## Fonts (all SIL OFL 1.1, licences in fonts/, credited in credits.gd):
##   Cinzel          display (logo, headings): Latin capitals after Roman inscriptions
##   Frank Ruhl Libre the same role for Hebrew (Cinzel has no Hebrew): its fallback
##   Heebo           body / buttons / HUD numbers: Latin + Hebrew in one family, variable weight
## Symbols the fonts lack (★, ▲) fall back to system fonts.

static var _theme: Theme
static var _fonts := {}

const DISPLAY := "res://fonts/Cinzel.ttf"
const DISPLAY_HE := "res://fonts/FrankRuhlLibre.ttf"
const BODY := "res://fonts/Heebo.ttf"


static func _wght(path: String, weight: int, spacing := 0.0, fallbacks: Array = [], latin := false) -> FontVariation:
	var key := "%s|%d|%s|%s" % [path.get_file(), weight, spacing, latin]
	if not _fonts.has(key):
		var fv := FontVariation.new()
		fv.base_font = load(path)
		fv.variation_opentype = {TextServerManager.get_primary_interface().name_to_tag("wght"): weight}
		fv.set_meta("spacing", spacing)
		fv.spacing_glyph = roundi(spacing)
		var sym := SystemFont.new()
		sym.font_names = PackedStringArray(["DejaVu Sans", "Segoe UI Symbol", "Apple Symbols", "Noto Sans Symbols 2", "sans-serif"])
		if latin:
			fv.set_meta("latin", true)
		fv.fallbacks = fallbacks + [sym]
		_fonts[key] = fv
	return _fonts[key]


static func font(weight := 400) -> Font:
	## the body face (Heebo) at a weight 100-900
	return _wght(BODY, weight)


static func caps(weight := 500, spacing := 2.0) -> Font:
	## body face with letter spacing, for small capital labels and button words
	return _wght(BODY, weight, spacing)


static func display(weight := 500, spacing := 3.0) -> Font:
	## the title face (Cinzel; Hebrew from Frank Ruhl Libre)
	return _wght(DISPLAY, weight, spacing, [_wght(DISPLAY_HE, maxi(weight, 400))])


static func logo(spacing: float) -> Font:
	## the "CAVERN" word mark: always Latin, so it keeps its letter spacing in Hebrew too
	return _wght(DISPLAY, 600, spacing, [], true)


static func _respace() -> void:
	## letter spacing suits Latin capitals, not Hebrew: switched off while the menu is right-to-left
	var rtl := L10n.is_rtl()
	for k in _fonts:
		var fv: FontVariation = _fonts[k]
		fv.spacing_glyph = 0 if rtl and not fv.has_meta("latin") else roundi(float(fv.get_meta("spacing", 0.0)))


static func theme() -> Theme:
	if _theme == null:
		_theme = Theme.new()
		_theme.default_font = font(400)
		_theme.default_font_size = 18
		restyle()
	return _theme


static func restyle() -> void:
	## re-colour the shared theme for the style on screen (App.style_changed) and the reading direction
	var th := theme()
	_respace()
	th.default_font_size = roundi(18 * Access.text_scale())   # "Words size" (access.gd); overrides: Access.scale_text
	var fg := App.col("ui.fg", Color.WHITE)
	var bg := App.col("ui.bg", Color(0.05, 0.05, 0.08))
	var accent := App.col("ui.accent", fg)
	var hi := accent.lerp(fg, 0.35)                  # text on a lit control
	var panel := App.col("ui.panel", Color(bg, 0.80))
	var none := StyleBoxEmpty.new()

	var pb := box(panel, Color(fg, 0.10), 1, 26)
	pb.shadow_color = Color(0, 0, 0, 0.35)
	pb.shadow_size = 28
	th.set_stylebox("panel", "PanelContainer", pb)

	# plain buttons: a hairline outline; lit with the accent on hover / focus / when on
	th.set_stylebox("normal", "Button", box(Color(fg, 0.035), Color(fg, 0.16), 1, 14))
	th.set_stylebox("hover", "Button", box(Color(accent, 0.10), Color(accent, 0.55), 1, 14))
	th.set_stylebox("pressed", "Button", box(Color(accent, 0.20), Color(accent, 0.85), 1, 14))
	th.set_stylebox("hover_pressed", "Button", box(Color(accent, 0.26), accent, 1, 14))
	th.set_stylebox("disabled", "Button", box(Color(fg, 0.0), Color(fg, 0.07), 1, 14))
	th.set_stylebox("focus", "Button", glow(accent))
	th.set_font("font", "Button", caps(500, 1.0))
	th.set_font_size("font_size", "Button", roundi(16 * Access.text_scale()))

	# menu items (Ui.big_button / Ui.item): no box at rest; a thin accent bar and a fading wash when lit
	th.set_type_variation("MenuItem", "Button")
	var rest := StyleBoxEmpty.new()   # same text inset as the lit wash, so focus doesn't shift the words
	rest.content_margin_left = 22
	rest.content_margin_right = 22
	rest.content_margin_top = 8
	rest.content_margin_bottom = 8
	for s in ["normal", "disabled"]:
		th.set_stylebox(s, "MenuItem", rest)
	th.set_stylebox("hover", "MenuItem", wash(accent, 0.10, 0.0))
	th.set_stylebox("pressed", "MenuItem", wash(accent, 0.28, 3.0))
	th.set_stylebox("hover_pressed", "MenuItem", wash(accent, 0.28, 3.0))
	th.set_stylebox("focus", "MenuItem", wash(accent, 0.18, 3.0))
	th.set_font("font", "MenuItem", caps(500, 2.5))
	th.set_font_size("font_size", "MenuItem", roundi(17 * Access.text_scale()))

	# the call to action (Start / Fly): filled with the accent
	th.set_type_variation("Primary", "Button")
	th.set_stylebox("normal", "Primary", box(Color(accent, 0.85), Color(accent, 0.0), 1, 14))
	th.set_stylebox("hover", "Primary", box(accent.lerp(fg, 0.25), Color(accent, 0.0), 1, 14))
	th.set_stylebox("pressed", "Primary", box(accent.darkened(0.15), Color(accent, 0.0), 1, 14))
	th.set_stylebox("disabled", "Primary", box(Color(accent, 0.2), Color(accent, 0.0), 1, 14))
	th.set_stylebox("focus", "Primary", glow(accent.lerp(fg, 0.5), 3))
	for c in ["font_color", "font_hover_color", "font_focus_color", "font_pressed_color", "font_hover_pressed_color"]:
		th.set_color(c, "Primary", bg.darkened(0.2) if bg.get_luminance() < 0.5 else bg.lightened(0.6))
	th.set_font("font", "Primary", caps(700, 3.0))
	th.set_font_size("font_size", "Primary", roundi(17 * Access.text_scale()))

	# the toggles of a Ui.pills row (a segmented choice)
	th.set_type_variation("Pill", "Button")
	th.set_stylebox("normal", "Pill", box(Color(fg, 0.0), Color(fg, 0.14), 1, 12))
	th.set_stylebox("hover", "Pill", box(Color(fg, 0.06), Color(fg, 0.32), 1, 12))
	th.set_stylebox("pressed", "Pill", box(Color(accent, 0.18), Color(accent, 0.75), 1, 12))
	th.set_stylebox("hover_pressed", "Pill", box(Color(accent, 0.24), accent, 1, 12))
	th.set_font("font", "Pill", font(500))
	th.set_font_size("font_size", "Pill", roundi(16 * Access.text_scale()))
	th.set_color("font_color", "Pill", Color(fg, 0.72))
	th.set_color("font_pressed_color", "Pill", hi)
	th.set_color("font_hover_pressed_color", "Pill", hi)

	# picture tiles (levels, missions)
	th.set_type_variation("Tile", "Button")
	th.set_stylebox("normal", "Tile", box(Color(fg, 0.025), Color(fg, 0.09), 1, 8))
	th.set_stylebox("hover", "Tile", box(Color(accent, 0.07), Color(accent, 0.45), 1, 8))
	th.set_stylebox("pressed", "Tile", box(Color(accent, 0.13), Color(accent, 0.9), 1, 8))
	th.set_stylebox("hover_pressed", "Tile", box(Color(accent, 0.16), accent, 1, 8))
	th.set_stylebox("disabled", "Tile", box(Color(fg, 0.0), Color(fg, 0.05), 1, 8))

	# words
	for t in ["Label", "Button", "OptionButton", "LineEdit", "CheckButton", "PopupMenu", "SpinBox", "TooltipLabel"]:
		th.set_color("font_color", t, fg)
	th.set_type_variation("Caption", "Label")      # letter-spaced small capitals (row names, column heads)
	th.set_font("font", "Caption", caps(500, 2.0))
	th.set_color("font_color", "Caption", Color(fg, 0.62))
	th.set_type_variation("Heading", "Label")
	th.set_font("font", "Heading", display(600, 3.0))
	th.set_color("font_color", "Heading", fg)
	th.set_color("font_hover_pressed_color", "Button", hi)
	th.set_color("font_disabled_color", "Button", Color(fg, 0.3))
	for t in ["Button", "OptionButton", "CheckButton", "MenuItem", "Tile"]:
		th.set_color("font_hover_color", t, hi)
		th.set_color("font_focus_color", t, hi)
		th.set_color("font_pressed_color", t, hi)
	th.set_color("font_color", "MenuItem", Color(fg, 0.86))

	# sliders: a hairline track, a round grabber
	var track := box(Color(fg, 0.16), Color(0, 0, 0, 0), 0, 0)
	track.content_margin_top = 1
	track.content_margin_bottom = 1
	th.set_stylebox("slider", "HSlider", track)
	var filled := box(Color(accent, 0.85), Color(0, 0, 0, 0), 0, 0)
	filled.content_margin_top = 1
	filled.content_margin_bottom = 1
	th.set_stylebox("grabber_area", "HSlider", filled)
	th.set_stylebox("grabber_area_highlight", "HSlider", filled)
	th.set_icon("grabber", "HSlider", dot(fg, 16))
	th.set_icon("grabber_highlight", "HSlider", dot(accent.lerp(fg, 0.4), 18))
	th.set_stylebox("focus", "HSlider", glow(accent))

	# scroll bars: thin and quiet
	for sb in ["VScrollBar", "HScrollBar"]:
		var lane := StyleBoxFlat.new()
		lane.bg_color = Color(fg, 0.05)
		lane.set_corner_radius_all(2)
		lane.set_content_margin_all(2)
		th.set_stylebox("scroll", sb, lane)
		th.set_stylebox("scroll_focus", sb, lane)
		for s in ["grabber", "grabber_highlight", "grabber_pressed"]:
			var gb := StyleBoxFlat.new()
			gb.bg_color = Color(accent, 0.22 if s == "grabber" else 0.55)
			gb.set_corner_radius_all(2)
			gb.set_content_margin_all(2)
			th.set_stylebox(s, sb, gb)
	th.set_stylebox("panel", "ScrollContainer", StyleBoxEmpty.new())
	th.set_stylebox("focus", "RichTextLabel", box(Color(fg, 0.02), Color(accent, 0.35), 1, 12))
	th.set_stylebox("normal", "RichTextLabel", box(Color(fg, 0.02), Color(fg, 0.06), 1, 12))
	var line := StyleBoxLine.new()
	line.color = Color(fg, 0.12)
	line.thickness = 1
	th.set_stylebox("separator", "HSeparator", line)
	th.set_constant("separation", "HSeparator", 14)

	for t in ["OptionButton"]:
		th.set_stylebox("normal", t, box(Color(fg, 0.035), Color(fg, 0.16), 1, 10))
		th.set_stylebox("hover", t, box(Color(accent, 0.10), Color(accent, 0.55), 1, 10))
		th.set_stylebox("focus", t, glow(accent))
		th.set_stylebox("pressed", t, box(Color(accent, 0.2), accent, 1, 10))
	# text fields: an underline that lights up
	var le := box(Color(fg, 0.05), Color(fg, 0.28), 0, 10)
	le.border_width_bottom = 1
	th.set_stylebox("normal", "LineEdit", le)
	var lf := box(Color(accent, 0.06), accent, 0, 10)
	lf.border_width_bottom = 1
	lf.shadow_color = Color(accent, 0.25)
	lf.shadow_size = 6
	th.set_stylebox("focus", "LineEdit", lf)
	th.set_color("font_placeholder_color", "LineEdit", Color(fg, 0.4))
	th.set_color("caret_color", "LineEdit", accent)
	th.set_color("selection_color", "LineEdit", Color(accent, 0.35))
	th.set_stylebox("panel", "PopupMenu", box(Color(bg, 0.97), Color(fg, 0.14), 1, 8))
	th.set_color("font_hover_color", "PopupMenu", hi)
	th.set_stylebox("hover", "PopupMenu", box(Color(accent, 0.18), Color(0, 0, 0, 0), 0, 4))
	th.set_stylebox("panel", "TooltipPanel", box(Color(bg, 0.96), Color(fg, 0.16), 1, 10))
	th.set_font_size("font_size", "TooltipLabel", 14)


static func box(fill: Color, border: Color, bw: int, margin: int) -> StyleBoxFlat:
	var b := StyleBoxFlat.new()
	b.bg_color = fill
	b.border_color = border
	b.set_border_width_all(bw)
	b.set_corner_radius_all(clampi(margin / 3, 3, 6))
	b.corner_detail = 6
	b.anti_aliasing = true
	b.set_content_margin_all(margin)
	b.content_margin_top = margin * 0.55
	b.content_margin_bottom = margin * 0.55
	return b


static func glow(c: Color, grow := 2) -> StyleBoxFlat:
	## the focus ring: a 1 px line just outside the control with a soft halo (drawn over its box)
	var b := StyleBoxFlat.new()
	b.draw_center = false
	b.border_color = Color(c, 0.95)
	b.set_border_width_all(1)
	b.set_corner_radius_all(5)
	b.corner_detail = 6
	b.set_expand_margin_all(grow)
	b.shadow_color = Color(c, 0.28)
	b.shadow_size = 10
	return b


static func wash(c: Color, strength: float, bar: float) -> StyleBoxTexture:
	## a menu item lit up: an accent bar at the reading edge and a wash that fades across.
	## A 9-slice texture: the bar is the fixed left margin, the fade stretches to any width.
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.03, 0.0301, 0.6, 1.0])
	var a := 1.0 if bar > 0.0 else strength
	g.colors = PackedColorArray([Color(c, a), Color(c, a), Color(c, strength), Color(c, strength * 0.35), Color(c, 0.0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.width = 100
	gt.height = 4
	var rtl := L10n.is_rtl()
	gt.fill_from = Vector2(1, 0) if rtl else Vector2(0, 0)
	gt.fill_to = Vector2(0, 0) if rtl else Vector2(1, 0)
	var s := StyleBoxTexture.new()
	s.texture = gt
	if rtl:
		s.texture_margin_right = 3
	else:
		s.texture_margin_left = 3
	s.content_margin_left = 22
	s.content_margin_right = 22
	s.content_margin_top = 8
	s.content_margin_bottom = 8
	return s


static func dot(c: Color, px: int) -> Texture2D:
	## a round grabber drawn by the engine (radial GradientTexture2D with a hard edge)
	var g := Gradient.new()
	g.offsets = PackedFloat32Array([0.0, 0.78, 0.86, 0.95, 1.0])
	g.colors = PackedColorArray([c, c, Color(c, 0.35), Color(c, 0.0), Color(c, 0.0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = px
	gt.height = px
	return gt


static func fade_line(c: Color, w := 260.0, center := false) -> TextureRect:
	## a hairline that fades out (under the logo and page titles)
	var g := Gradient.new()
	if center:
		g.offsets = PackedFloat32Array([0.0, 0.5, 1.0])
		g.colors = PackedColorArray([Color(c, 0.0), Color(c, 0.9), Color(c, 0.0)])
	else:
		g.offsets = PackedFloat32Array([0.0, 1.0])
		g.colors = PackedColorArray([Color(c, 0.9), Color(c, 0.0)])
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.width = 128
	gt.height = 1
	var r := TextureRect.new()
	r.texture = gt
	r.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	r.stretch_mode = TextureRect.STRETCH_SCALE
	r.custom_minimum_size = Vector2(w, 1)
	r.size_flags_horizontal = Control.SIZE_SHRINK_CENTER if center else Control.SIZE_SHRINK_BEGIN
	r.flip_h = not center and L10n.is_rtl()
	r.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return r


static func button(text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.pressed.connect(cb)
	return b


static func item(text: String, cb: Callable) -> Button:
	## a menu line (pause / results / editor dialogs): text only until it is focused or hovered
	var b := button(text, cb)
	b.theme_type_variation = "MenuItem"
	b.custom_minimum_size.y = 46
	return b


static func primary(text: String, cb: Callable) -> Button:
	## the one main action of a page (Start, Fly)
	var b := button(text, cb)
	b.theme_type_variation = "Primary"
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	b.custom_minimum_size.y = 52
	return b


static func back(cb: Callable) -> Button:
	## every page's way out (the leading ‹ also picks the back sound, sound.gd)
	var b := button("‹  BACK", cb)
	b.custom_minimum_size = Vector2(140, 48)
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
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


static func caption(text: String, size := 12) -> Label:
	## small letter-spaced capitals: the names of rows and columns
	var l := label(text, size)
	l.theme_type_variation = "Caption"
	l.uppercase = true
	return l


static func row(text: String, ctl: Control, label_w := 190.0) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	var l := caption(text, 13)
	l.custom_minimum_size.x = label_w
	l.size_flags_vertical = Control.SIZE_SHRINK_CENTER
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
	sl.custom_minimum_size.y = 32
	sl.focus_mode = Control.FOCUS_ALL
	sl.value_changed.connect(cb)
	return sl


static func big_button(title: String, hint: String, cb: Callable) -> Button:
	## a main-menu line: letter-spaced title, a quiet hint underneath; lit by a bar and a wash
	var b := Button.new()
	b.theme_type_variation = "MenuItem"
	b.custom_minimum_size.y = 58 if hint != "" else 46
	b.pressed.connect(cb)
	var v := VBoxContainer.new()
	v.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT, Control.PRESET_MODE_MINSIZE, 0)
	v.offset_left = 22
	v.offset_right = -22
	v.alignment = BoxContainer.ALIGNMENT_CENTER
	v.add_theme_constant_override("separation", 0)
	v.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var t := label(title, 19)
	t.add_theme_font_override("font", caps(500, 3.0))
	t.name = "Title"
	v.add_child(t)
	if hint != "":
		var hl := label(hint, 14, 0.55)
		hl.name = "Hint"
		v.add_child(hl)
	for c in v.get_children():
		c.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(v)
	b.set_meta("title", title)
	_motion(b, v)
	return b


static func _motion(b: Button, body: Control) -> void:
	## focus / hover: the words slide a few pixels toward the reading direction and brighten
	var lit := func(on: bool) -> void:
		if not b.is_inside_tree():
			return
		var fg := App.col("ui.fg", Color.WHITE)
		var hi := App.col("ui.accent", fg).lerp(fg, 0.35)
		var tw := b.create_tween().set_parallel().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		var dx := (8.0 if on else 0.0) * (-1.0 if b.is_layout_rtl() else 1.0)
		if body != b:
			tw.tween_property(body, "position:x", float(body.get_meta("_x0", body.position.x)) + dx, 0.18)
			var t := body.get_node_or_null("Title")
			if t:
				if not t.has_theme_color_override("font_color"):
					t.add_theme_color_override("font_color", t.get_theme_color("font_color"))
				tw.tween_property(t, "theme_override_colors/font_color", hi if on else fg, 0.18)
			var h := body.get_node_or_null("Hint")
			if h:
				tw.tween_property(h, "modulate:a", 0.85 if on else 0.55, 0.18)
	var on_change := func() -> void:
		lit.call(b.has_focus() or b.is_hovered())
	body.set_meta("_x0", body.offset_left)
	b.focus_entered.connect(on_change)
	b.focus_exited.connect(on_change)
	b.mouse_entered.connect(on_change)
	b.mouse_exited.connect(on_change.call_deferred)


static func pills(items: Array, selected: int, cb: Callable, min_w := 64.0, flow := false) -> Container:
	## a segmented choice: a row of toggles, exactly one lit; `flow` wraps onto more lines when they don't fit
	var h: Container = HFlowContainer.new() if flow else HBoxContainer.new()
	h.add_theme_constant_override("separation", 6)
	h.add_theme_constant_override("h_separation", 6)
	h.add_theme_constant_override("v_separation", 6)
	var g := ButtonGroup.new()
	for i in items.size():
		var b := Button.new()
		b.text = str(items[i])
		b.theme_type_variation = "Pill"
		b.toggle_mode = true
		b.button_group = g
		b.custom_minimum_size = Vector2(min_w, 40)
		b.alignment = HORIZONTAL_ALIGNMENT_CENTER
		b.button_pressed = i == selected
		b.pressed.connect(func(): cb.call(i))
		h.add_child(b)
	return h


static func set_pill(row: Container, i: int) -> void:
	for j in row.get_child_count():
		(row.get_child(j) as Button).set_pressed_no_signal(j == i)


static func heading(text: String, size := 24) -> Label:
	## a page or panel title in the display face
	var l := label(text, size)
	l.theme_type_variation = "Heading"
	return l


static func reveal(root: Control, from := 0) -> void:
	## a page appears: it fades in, and its first lines follow one after another
	var tw := root.create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	root.modulate.a = 0.0
	tw.tween_property(root, "modulate:a", 1.0, 0.22)
	var i := 0
	for c in root.get_children():
		if not (c is Control) or not c.visible:
			continue
		if i >= from and i < from + 8:
			var ctl := c as Control
			ctl.modulate.a = 0.0
			root.create_tween().tween_property(ctl, "modulate:a", 1.0, 0.25).set_delay(0.04 * (i - from) + 0.05)
		i += 1


static func first_focus(root: Node) -> void:
	## give keyboard / gamepad focus to the first focusable control under root
	for c in root.find_children("*", "Control", true, false):
		var ctl := c as Control
		if ctl.focus_mode == Control.FOCUS_ALL and ctl.is_visible_in_tree() and not (ctl is Button and ctl.disabled):
			ctl.grab_focus.call_deferred()
			return
