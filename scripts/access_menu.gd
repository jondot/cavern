class_name AccessMenu
## The "Helpers" page (Options -> HELPERS): words size, pilot colours, flashing, game speed and the
## per-pilot flying helpers. Logic and settings live in access.gd; this only builds widgets.

static func build(menu: Control, stack: Node) -> void:
	var p: VBoxContainer = menu._new_page(stack, "helpers")
	menu._back["helpers"] = "settings"
	p.add_child(Ui.heading("Helpers", 24))
	var v := p   # long page: the menu's page scroller (menu.gd _fit_page) follows gamepad focus
	v.add_child(Ui.label("Make the game just right for you. Turn on anything you like, any time!", 16, 0.85, true))

	v.add_child(Ui.row("Words size", Ui.pills(Access.TEXT_NAMES, int(App.settings.get("text_size", 0)),
		func(i): _text_size(menu, i), 90.0), 200))
	v.add_child(Ui.row("Pilot colours", Ui.pills(["Normal", "Easy to tell apart"], 1 if Access.safe_colors() else 0,
		func(i): Access.set_pilot_colors("safe" if i == 1 else "normal"), 90.0), 200))
	v.add_child(Ui.row("Flashing", Ui.pills(["Normal", "Gentle"], 1 if Access.calm() else 0,
		func(i): App.set_setting("calm_fx", i == 1), 90.0), 200))
	var si := Access.SPEEDS.find(Access.game_speed())
	v.add_child(Ui.row("Game speed", Ui.pills(["Normal", "A bit slower", "Slow"], maxi(si, 0),
		func(i): App.set_setting("game_speed", Access.SPEEDS[i]), 90.0, true), 200))

	v.add_child(HSeparator.new())
	v.add_child(Ui.heading("Flying helpers: who gets them?", 20))
	for h in Access.HELPERS:
		var key: String = h[0]
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var words := VBoxContainer.new()
		words.custom_minimum_size.x = 250
		words.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		words.add_theme_constant_override("separation", -2)
		words.add_child(Ui.heading(h[1], 19))
		words.add_child(Ui.label(h[2], 13, 0.7))
		row.add_child(words)
		for li in App.MAX_LOCAL:
			var b := Button.new()
			b.text = str(li + 1)
			b.toggle_mode = true
			b.button_pressed = Access.helper(li, key)
			b.custom_minimum_size = Vector2(52, 44)
			b.alignment = HORIZONTAL_ALIGNMENT_CENTER
			b.tooltip_text = App.tr("Pilot %d") % (li + 1)
			b.toggled.connect(func(on): Access.set_helper(li, key, on))
			row.add_child(b)
		v.add_child(row)
	v.add_child(Ui.label("Online games: Stay level, Soft landings, Endless fuel and Game speed take a break, so everyone flies the same way. The others still work.", 14, 0.7, true))

	var back := Ui.button("‹  BACK", func(): menu.show_page("settings"))
	back.custom_minimum_size = Vector2(150, 54)
	back.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	back.alignment = HORIZONTAL_ALIGNMENT_CENTER
	p.add_child(back)


static func _text_size(menu: Control, i: int) -> void:
	Access.set_text_size(i, menu)
