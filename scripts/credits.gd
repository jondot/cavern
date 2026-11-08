class_name Credits
## The "Thank you!" page: who made the game, the music and sounds (read from audio/CREDITS.md so
## there is one source of truth), the font licences, and the Godot Engine notices a
## shipped game must carry (Engine.get_license_text / get_copyright_info / get_license_info, as
## the Godot docs' "Complying with licenses" page recommends showing in a credits screen:
## https://docs.godotengine.org/en/stable/about/complying_with_licenses.html).
## Built with RichTextLabel's push/add_text API, so no text here is ever parsed as BBCode.

const AUDIO_CREDITS := "res://audio/CREDITS.md"
const FONT_LICENSES := ["res://fonts/OFL-Cinzel.txt", "res://fonts/OFL-FrankRuhlLibre.txt", "res://fonts/OFL-Heebo.txt"]
const SECTION_WORDS := ["Music", "Sounds"]  # i18n: audio_sections() titles, translated when shown


static func build(p: VBoxContainer, back: Callable) -> void:
	p.add_child(Ui.heading("Credits", 24))
	var t := RichTextLabel.new()
	t.name = "CreditsText"
	t.custom_minimum_size = Vector2(0, 380)
	t.size_flags_vertical = Control.SIZE_EXPAND_FILL
	t.focus_mode = Control.FOCUS_ALL        # focused: arrows / d-pad / stick scroll it
	t.selection_enabled = false
	p.add_child(t)
	fill(t)
	var refill := func() -> void:
		fill(t)
	App.style_changed.connect(refill)          # re-colour with the style; let go when the menu closes
	t.tree_exited.connect(func() -> void:
		App.style_changed.disconnect(refill))
	var b := Ui.back(back)
	b.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	b.alignment = HORIZONTAL_ALIGNMENT_CENTER
	p.add_child(b)


static func fill(t: RichTextLabel) -> void:
	var fg := App.col("ui.fg", Color.WHITE)
	var accent := App.col("ui.accent", fg)
	t.clear()
	t.add_theme_color_override("default_color", fg)
	t.add_theme_font_size_override("normal_font_size", 16)
	var h := func(s: String) -> void:
		t.push_font(Ui.display(600, 2.0), 22)
		t.push_color(accent)
		t.add_text("\n" + s + "\n")
		t.pop()
		t.pop()
	var small := func(s: String) -> void:
		t.push_font_size(12)
		t.push_color(Color(fg, 0.7))
		t.add_text(s.strip_edges() + "\n")
		t.pop()
		t.pop()

	h.call("Cavern  %s" % Release.version())
	t.add_text(App.tr("Made by jondot.\nThanks for flying!") + "\n")

	for sec in audio_sections():
		h.call(App.tr(sec["title"]))
		for line in sec["lines"]:
			t.add_text(line + "\n")

	h.call(App.tr("Ships"))
	t.add_text(App.tr("Spaceship models by Quaternius (quaternius.com). Free for everyone (CC0).") + "\n")

	h.call(App.tr("Letters"))
	t.add_text(App.tr("Cinzel (titles), by Natanael Gama; Frank Ruhl Libre (Hebrew titles), by Yanek Iontef; Heebo (text), by Oded Ezer. All free to share under the SIL Open Font License 1.1.") + "\n")
	for f in FONT_LICENSES:
		small.call(FileAccess.get_file_as_string(f))

	h.call(App.tr("Game engine"))
	t.add_text(App.tr("Made with the Godot Engine (godotengine.org).") + "\n")
	small.call(Engine.get_license_text())

	h.call(App.tr("Parts inside the engine"))
	t.add_text(App.tr("Godot is built from many free pieces. Here is who made them and their licences.") + "\n")
	for c in Engine.get_copyright_info():
		var lines := PackedStringArray()
		for part in c.get("parts", []):
			for who in part.get("copyright", []):
				lines.append("© " + str(who))
			lines.append("License: " + str(part.get("license", "")))
		t.push_bold()
		t.add_text(str(c.get("name", "")) + "\n")
		t.pop()
		small.call("\n".join(lines))
	var lic: Dictionary = Engine.get_license_info()
	for name in lic:
		t.push_bold()
		t.add_text("\n" + str(name) + "\n")
		t.pop()
		small.call(str(lic[name]))


static func audio_sections() -> Array:
	## audio/CREDITS.md -> [{title, lines}]: "## " headings, table rows and "- " bullets become
	## kid-readable lines; prose paragraphs (how the files were processed) are left out
	var out: Array = []
	var cur := {}
	for raw in FileAccess.get_file_as_string(AUDIO_CREDITS).split("\n"):
		var s := raw.strip_edges()
		if s.begins_with("## "):
			var title := s.trim_prefix("## ")
			cur = {"title": "Music" if title.begins_with("Music") else "Sounds" if title.begins_with("Sound") else title, "lines": []}
			out.append(cur)
		elif cur.is_empty():
			continue
		elif s.begins_with("|") and not s.begins_with("|-") and not s.begins_with("| File"):
			var c := s.trim_prefix("|").trim_suffix("|").split("|")
			if c.size() >= 5:   # | file | title | author | source | licence |
				cur["lines"].append("• %s, by %s  (%s)  %s" % [c[1].strip_edges(), c[2].strip_edges(), c[4].strip_edges(), c[3].strip_edges()])
		elif s.begins_with("- "):
			cur["lines"].append("• " + s.trim_prefix("- ").replace("**", "").replace("`", ""))
		elif not cur["lines"].is_empty() and raw.begins_with("  ") and s != "":
			cur["lines"][-1] += " " + s.replace("**", "").replace("`", "")   # bullet continued
	return out
