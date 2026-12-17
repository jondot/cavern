extends Node
## Headless localisation test:  ./run.sh test   (or --test=res://tests/locale_test.gd)
## Scenarios:
##   menu     — on a built menu, picking Español in Options turns the title page's buttons and the
##              formatted version line Spanish right away; back to English puts them back
##   formats  — every message in every language keeps its %d / %s / %.1f placeholders in the same
##              order (GDScript's % has no %1$s) and really substitutes, plurals for 1 and 2 as well
##   coverage — every msgid of locale/cavern.pot has a translation in every .po
##   font     — the text face (Heebo) and the title faces (Cinzel + Frank Ruhl Libre) have every
##              letter the translations use (Hebrew, accents)
##   rtl      — Hebrew mirrors the layout right-to-left; Spanish does not
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL". The language setting is restored.

const LANGS := ["es", "de", "fr", "he"]
const FORMAT := "%[-+ 0#]*\\d*(?:\\.\\d+)?[sdifxXc]"

var ok := true
var menu: Node
var _saved: String
var _pot := []          # [{id, plural}]
var _re := RegEx.create_from_string(FORMAT)


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	_saved = str(App.settings["language"])
	_pot = _read_pot("res://locale/cavern.pot")
	var main := get_node("/root/Main")
	main.show_menu()
	await get_tree().process_frame
	await get_tree().process_frame
	menu = main.current
	for r in [await _menu(), _formats(), _coverage(), _font(), await _rtl()]:
		print("RESULT ", r)
	App.set_setting("language", _saved)
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _shown(c: Control) -> String:
	## what a Label / Button shows: its text through auto-translation
	return c.atr(c.text) if c.can_auto_translate() else c.text


func _label_of(text: String) -> Label:
	for n in menu.find_children("*", "Label", true, false):
		if n.text == text and n.is_visible_in_tree():
			return n
	return null


func _menu() -> String:
	menu.show_page("title")
	await get_tree().process_frame
	App.set_setting("language", "en")
	await get_tree().process_frame
	var play := _label_of("PLAY")
	var opts := _label_of("OPTIONS")
	if play == null or opts == null:
		return _check(false, "menu: title page buttons not found")
	var en_play := _shown(play)
	var en_ver: String = menu._ver.text
	# what the Language pill does (Options page): App.set_setting -> L10n.apply -> menu re-translates
	var pills: Container = menu.language_pills
	var es_pill: Button = pills.get_child(L10n.LANGS.find("es"))
	es_pill.pressed.emit()
	await get_tree().process_frame
	await get_tree().process_frame
	var es_play := _shown(play)
	var es_opts := _shown(opts)
	var es_ver: String = menu._ver.text
	var locale_es := TranslationServer.get_locale()
	var lit := es_pill.button_pressed
	App.set_setting("language", "en")
	await get_tree().process_frame
	await get_tree().process_frame
	var back := _shown(play)
	return _check(en_play == "PLAY" and es_play == "JUGAR" and es_opts != "OPTIONS"
			and en_ver.begins_with("version") and es_ver.begins_with("versión") and locale_es == "es"
			and back == "PLAY" and lit and App.settings["language"] == "en",
			"menu: PLAY -> %s, OPTIONS -> %s, '%s' -> '%s' (locale %s), back to %s" % [es_play, es_opts, en_ver, es_ver, locale_es, back])


func _places(s: String) -> Array:
	var out := []
	for m in _re.search_all(s.replace("%%", "")):
		out.append(m.get_string())
	return out


func _sample(ph: Array) -> Array:
	var a := []
	for p in ph:
		a.append(7 if p.ends_with("d") or p.ends_with("x") or p.ends_with("X") or p.ends_with("c")
				else (1.5 if p.ends_with("f") else "Zed"))
	return a


func _formats() -> String:
	var bad := []
	var n := 0
	for lang in LANGS:
		var t: Translation = load("res://locale/%s.po" % lang)
		for e in _pot:
			var outs := []
			if e["plural"] != "":
				outs = [t.get_plural_message(e["id"], e["plural"], 1), t.get_plural_message(e["id"], e["plural"], 2)]
			else:
				outs = [t.get_message(e["id"])]
			var want := _places(e["id"])
			if want.is_empty():
				continue
			for o in outs:
				n += 1
				var got := _places(str(o))
				var filled := str(o) % _sample(got) if got == want else ""
				if got != want or filled.contains("%s") or filled.contains("%d") or filled == "":
					bad.append("%s %s -> %s" % [lang, e["id"], o])
	if not bad.is_empty():
		print("  ", "\n  ".join(bad.slice(0, 10)))
	return _check(bad.is_empty() and n > 300, "formats: %d formatted messages in %d languages, %d broken" % [n, LANGS.size(), bad.size()])


func _coverage() -> String:
	var parts := []
	var all := true
	for lang in LANGS:
		var t: Translation = load("res://locale/%s.po" % lang)
		var done := 0
		for e in _pot:
			var s: String = t.get_plural_message(e["id"], e["plural"], 1) if e["plural"] != "" else t.get_message(e["id"])
			if s != "":
				done += 1
		all = all and done == _pot.size()
		parts.append("%s %d/%d" % [lang, done, _pot.size()])
	return _check(all and _pot.size() > 500, "coverage: " + ", ".join(parts))


func _font() -> String:
	var f: FontFile = load("res://fonts/Heebo.ttf")
	var titles: Array[FontFile] = [load("res://fonts/Cinzel.ttf"), load("res://fonts/FrankRuhlLibre.ttf")]
	var english := {}
	for e in _pot:
		for ch in e["id"] + e["plural"]:
			english[ch] = true
	var missing := {}
	var checked := {}
	for lang in LANGS:
		var t: Translation = load("res://locale/%s.po" % lang)
		for msg in t.get_translated_message_list():
			for ch in str(msg):
				if english.has(ch) or ch.strip_edges() == "":
					continue     # symbols the English text uses too (★ ▲ ...) come from the fallback fonts
				checked[ch] = true
				if not f.has_char(ch.unicode_at(0)) or not titles.any(func(t): return t.has_char(ch.unicode_at(0))):
					missing[ch] = lang
	return _check(missing.is_empty() and checked.size() > 60,
			"font: Heebo and the title faces have all %d letters the translations add%s" % [checked.size(), "" if missing.is_empty() else ", missing %s" % str(missing)])


func _rtl() -> String:
	App.set_setting("language", "he")
	await get_tree().process_frame
	await get_tree().process_frame
	var he_rtl: bool = L10n.is_rtl() and (menu as Control).is_layout_rtl()
	var play := _label_of("PLAY")
	var he_play := _shown(play) if play else ""
	App.set_setting("language", "es")
	await get_tree().process_frame
	var es_rtl: bool = L10n.is_rtl() or (menu as Control).is_layout_rtl()
	return _check(he_rtl and not es_rtl and he_play == "לשחק",
			"rtl: Hebrew right-to-left %s (PLAY -> %s), Spanish right-to-left %s" % [he_rtl, he_play, es_rtl])


func _read_pot(path: String) -> Array:
	## the msgids of a gettext template (msgid / msgid_plural with "" continuation lines)
	var out := []
	var cur := {}
	var key := ""
	for raw in FileAccess.get_file_as_string(path).split("\n"):
		var line := raw.strip_edges()
		if line.begins_with("msgid_plural "):
			key = "plural"
			cur["plural"] = _unq(line.trim_prefix("msgid_plural "))
		elif line.begins_with("msgid "):
			if cur.get("id", "") != "":
				out.append(cur)
			cur = {"id": _unq(line.trim_prefix("msgid ")), "plural": ""}
			key = "id"
		elif line.begins_with("msgstr"):
			key = ""
		elif line.begins_with("\"") and key != "":
			cur[key] += _unq(line)
	if cur.get("id", "") != "":
		out.append(cur)
	return out


func _unq(s: String) -> String:
	return s.substr(1, s.length() - 2).c_unescape()
