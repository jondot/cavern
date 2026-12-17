class_name L10n
## Languages: the player picks one on the Options page (settings key `language`: "auto" = the
## computer's language, or a code from LANGS); everything else is the engine's own localisation.
##
## Prior art (what we took):
##  - Godot docs, "Internationalizing games" and "Localization using gettext"
##    (https://docs.godotengine.org/en/stable/tutorials/i18n/): gettext .po files in locale/, listed in
##    the project setting internationalization/locale/translations (imported as Translation resources,
##    exported with the game); TranslationServer.set_locale(); Control auto-translation
##    (auto_translate_mode INHERIT -> every Label / Button / tooltip / placeholder whose text is a
##    msgid shows the translation and re-translates by itself when the locale changes); tr() for
##    formatted strings ("%d" goes through tr() first, then %), tr_n() for plurals (Plural-Forms
##    header per .po); the root node's layout direction follows the application locale
##    (internationalization/rendering/root_node_layout_direction = 0), so Hebrew mirrors every
##    container right-to-left without code.
##  - The editor's POT generator (Project Settings > Localization > Template Generation) only finds
##    tr() calls and `text = "..."` assignments and has no command line, so tools/gen_pot.py does the
##    same scan plus our Ui.* helper calls and the map / mission JSON, and merges the .po files
##    (msgmerge-style, keeps translations). GNU gettext / Poedit / Weblate read the files as they are.
##  - Fonts (ui.gd): Heebo (text) carries the Hebrew alphabet and the Latin accents Spanish / German /
##    French need; Cinzel (titles) has the Latin ones and falls back to Frank Ruhl Libre for Hebrew.
##    tests/locale_test.gd checks every translated letter is in them.
##
## Rules for code:
##  - Plain literal text on a Control: just set it (auto-translated, live).
##  - Formatted or joined text, _draw() strings, RichTextLabel.add_text: tr("fmt") % args
##    (App.tr() in static functions). Data text from JSON (map / mission names): tr(the string) at
##    display time, so downloaded maps without translations show their own words.
##  - Constant tables of words: put `# i18n` on the line (tools/gen_pot.py collects its strings).
##  - Text the host sends to clients stays English and is translated where it is shown (shown()).

const LANGS := ["auto", "en", "es", "de", "fr", "he"]
## each language in its own words (never translated: you must be able to find yours)
const AUTO := "Auto"  # i18n
const NATIVE := {"auto": AUTO, "en": "English", "es": "Español", "de": "Deutsch", "fr": "Français", "he": "עברית"}
## languages whose nouns keep their capital letter inside a sentence ("Schild-Kiste", not "schild")
const KEEP_CASE := ["de"]
## formatted messages the host may send (game.winner): translated on every peer when shown
const HOST_FORMATS := ["%s TEAM WINS", "%s WINS"]  # i18n


static func code() -> String:
	## the language in use: the setting, or the computer's language when that is one we have
	var want := str(App.settings.get("language", "auto"))
	for a in OS.get_cmdline_user_args():   # --lang=xx: this run only (tests and screenshots)
		if a.begins_with("--lang="):
			want = a.trim_prefix("--lang=")
		elif a.begins_with("--test=") and want == "auto":
			want = "en"                          # scripted checks read English text
	if want == "auto" or not (want in LANGS):
		want = OS.get_locale_language()
	return want if want in LANGS else "en"


static func apply() -> void:
	## App._ready and whenever the setting changes: the menu re-translates itself
	## (auto-translation + menu._notification) and Hebrew flips the layout right-to-left
	TranslationServer.set_locale(code())


static func is_rtl() -> bool:
	return TextServerManager.get_primary_interface().is_locale_right_to_left(TranslationServer.get_locale())


static func pick_index() -> int:
	return maxi(0, LANGS.find(str(App.settings.get("language", "auto"))))


static func pill_names() -> Array:
	var out := []
	for c in LANGS:
		out.append(NATIVE[c])
	return out


static func lower(word: String) -> String:
	## a translated name used inside a sentence ("the shield crate")
	return word if TranslationServer.get_locale().get_slice("_", 0) in KEEP_CASE else word.to_lower()


static func cap(s: String) -> String:
	## first letter upper case, the rest as it is (String.capitalize() would also re-space words)
	return s.left(1).to_upper() + s.substr(1)


static func shown(text: String) -> String:
	## translate a message that arrived already formatted in English (the host's winner line):
	## an exact msgid, or one of HOST_FORMATS with its argument (team names translate too)
	if text == "":
		return text
	var t := App.tr(text)
	if t != text:
		return t
	for f in HOST_FORMATS:
		var suffix: String = f.trim_prefix("%s")
		if text.ends_with(suffix) and text.length() > suffix.length():
			return App.tr(f) % App.tr(text.trim_suffix(suffix))
	return text
