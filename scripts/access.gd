class_name Access
## Accessibility and helpers ("assists"): pilot colours that colour-blind players can tell apart,
## bigger words, gentle flashing, a slower game, and per-pilot flying helpers.
##
## Prior art (what we took):
##  - Game Accessibility Guidelines, https://gameaccessibilityguidelines.com/full-list/ :
##    "no essential information by colour alone" (pilot numbers on ship / HUD / radar / results),
##    "allow the font size to be adjusted", "option to adjust the game speed", "avoid flickering",
##    "alternatives to holding buttons down" (tap to thrust), "assist modes such as assisted steering".
##  - Xbox Accessibility Guidelines XAG 101 (text size) / 103 (more than one channel for cues):
##    https://learn.microsoft.com/gaming/accessibility/guidelines
##  - Celeste's Assist Mode (https://gameaccessibilityguidelines.com/celeste-assist-mode): game speed in
##    steps down to 50 %, infinite stamina (here: fuel), invincibility (here: softer crashes); optional,
##    per-player, worded as "tailor the game to you", not "make it easier".
##  - Okabe & Ito, Color Universal Design palette (also Wong, Nature Methods 2011): the eight colours
##    stay distinct under protan / deutan / tritan vision; orange + sky blue is the safest pair (teams).
##    Paul Tol's "bright" set was the alternative (https://personal.sron.nl/~pault/).
##  - Godot: Theme.default_font_size + per-control font size overrides for text size (not
##    Window.content_scale_factor, which would shrink the layout space and break the 1280x720 fit).
##
## Fair online play (decided here): helpers that change the flying (stay level, soft landings,
## endless fuel) and the game speed only work in local matches. Online, the host builds every ship
## without them (spawn data, so every peer agrees) and the game runs at 100 %. Things that only change
## what YOU see or how you press buttons (aim line, tap to thrust, colours, words, flashing) work
## everywhere, because anyone can switch them on.
##
## Settings keys: pilot_colors ("normal" | "safe"), text_size (0 normal, 1 big, 2 huge), calm_fx (bool),
## game_speed (1.0 | 0.75 | 0.5), and per local pilot (Array of 4 bools): help_level, help_soft,
## help_fuel, help_aim, help_tap.

const SAFE_SHIPS := ["#E69F00", "#56B4E9", "#F0E442", "#CC79A7", "#009E73", "#D55E00", "#0072B2", "#FFFFFF"]
const SAFE_TEAMS := ["#E69F00", "#56B4E9"]        # orange vs sky blue
const TEXT_SCALES := [1.0, 1.2, 1.4]
const TEXT_NAMES := ["Normal", "Big", "Huge"]  # i18n
const SPEEDS := [1.0, 0.75, 0.5]
## per-pilot helpers: settings key, menu words, hint. "fly" ones change the physics (local only).
const HELPERS := [  # i18n
	["help_level", "Stay level", "Your ship turns upright by itself", true],
	["help_soft", "Soft landings", "Bumps and landings hurt much less", true],
	["help_fuel", "Endless fuel", "The tank never runs dry", true],
	["help_aim", "Aim line", "Dots show where your shots will fly", false],
	["help_tap", "Tap to thrust", "Tap thrust to start, tap again to stop", false],
]
const SOFT_CRASH := 2.2          # soft landings: crash threshold multiplier
const SOFT_DAMAGE := 0.4         # ...and what's left of the damage
const LEVEL_RATE := 1.6          # stay level: rad/s of righting per rad of tilt
const LEVEL_MAX := 2.2           # ...capped (rad/s), slower than a real turn so you can still tilt

static var _tap_on := [false, false, false, false]
static var _tap_was := [false, false, false, false]


# ---------------------------------------------------------------- colours

static func safe_colors() -> bool:
	return str(App.settings.get("pilot_colors", "normal")) == "safe"


static func ship_color(slot: int, teams: bool) -> Variant:
	## the colour-blind safe colour for a pilot, or null to use the style's own
	if not safe_colors():
		return null
	if teams:   # second pilot of a team: lighter, like App.ship_color does
		return Color(SAFE_TEAMS[slot % 2]).lerp(Color.WHITE, 0.3 * ((slot >> 1) & 1))
	return Color(SAFE_SHIPS[slot % SAFE_SHIPS.size()])


static func set_pilot_colors(v: String) -> void:
	App.set_setting("pilot_colors", v)
	Look.refresh()            # ship / shield / home pad materials pick the new colours up in place
	App.style_changed.emit()


static func number_color(c: Color) -> Color:
	## a readable digit on a pilot-coloured badge
	return Color(0.05, 0.05, 0.08) if c.get_luminance() > 0.45 else Color.WHITE


# ---------------------------------------------------------------- words

static func text_scale() -> float:
	return TEXT_SCALES[clampi(int(App.settings.get("text_size", 0)), 0, TEXT_SCALES.size() - 1)]


static func set_text_size(i: int, root: Control = null) -> void:
	App.set_setting("text_size", clampi(i, 0, TEXT_SCALES.size() - 1))
	Ui.restyle()
	if root:
		scale_text(root)


static func scale_text(root: Node) -> void:
	## Make every control under root follow the text size. Font size overrides keep their base size in
	## meta, so this can run again whenever a page is shown or the size changes (a size code set again
	## after us, e.g. the logo per page, becomes the new base). Big two-line buttons grow with it.
	var s := text_scale()
	for c in root.find_children("*", "Control", true, false):
		var ctl := c as Control
		if ctl.has_theme_font_size_override("font_size"):
			var cur := ctl.get_theme_font_size("font_size")
			var base: int = ctl.get_meta("_fs", cur)
			if cur != int(ctl.get_meta("_fs_now", -1)):
				base = cur
			ctl.set_meta("_fs", base)
			var want := roundi(base * s)
			ctl.set_meta("_fs_now", want)
			ctl.add_theme_font_size_override("font_size", want)
		if ctl is Button and ctl.has_meta("title"):   # Ui.big_button: fixed height, text drawn by children
			var h: float = ctl.get_meta("_mh", ctl.custom_minimum_size.y)
			ctl.set_meta("_mh", h)
			ctl.custom_minimum_size.y = roundf(h * lerpf(1.0, s, 0.85))


static func hud_scale() -> float:
	return text_scale()


# ---------------------------------------------------------------- flashing

static func calm() -> bool:
	return bool(App.settings.get("calm_fx", false))


static func flash_mult() -> float:
	## explosion flash lights: much softer when "Gentle"
	return 0.3 if calm() else 1.0


static func blink(period_ms: int) -> bool:
	## HUD warnings blink on/off; with gentle flashing they just stay on
	return calm() or int(Time.get_ticks_msec() / period_ms) % 2 == 0


# ---------------------------------------------------------------- helpers (assists)

static func helper(li: int, key: String) -> bool:
	if li < 0 or li >= App.MAX_LOCAL:
		return false
	var v: Variant = App.settings.get(key, [])
	return v is Array and li < v.size() and bool(v[li])


static func set_helper(li: int, key: String, on: bool) -> void:
	var a := []
	for i in App.MAX_LOCAL:
		a.append(on if i == li else helper(i, key))
	App.set_setting(key, a)


static func flying_allowed() -> bool:
	## helpers that change the physics, and game speed: local matches only (see top)
	return App.mode == "local"


static func spawn_helpers(li: int) -> Dictionary:
	## what goes into a ship's spawn data (host): only for our own local pilots, only offline
	var d := {}
	if not flying_allowed():
		return d
	for h in HELPERS:
		if h[3] and helper(li, h[0]):
			d[str(h[0]).trim_prefix("help_")] = true
	return d


static func game_speed() -> float:
	var v := float(App.settings.get("game_speed", 1.0))
	return v if v in SPEEDS else 1.0


static func apply_speed() -> void:
	## the match calls this when it starts: slower game only when everyone is on this computer
	Engine.time_scale = game_speed() if flying_allowed() else 1.0


static func reset_speed() -> void:
	Engine.time_scale = 1.0


static func filter_input(li: int, bits: int) -> int:
	## tap to thrust: a press of thrust switches the engine on, the next press off
	if li < 0 or li >= App.MAX_LOCAL or not helper(li, "help_tap"):
		return bits
	var now := (bits & 4) != 0
	if now and not _tap_was[li]:
		_tap_on[li] = not _tap_on[li]
	_tap_was[li] = now
	return (bits & ~4) | (4 if _tap_on[li] else 0)


static func reset_taps() -> void:
	for i in App.MAX_LOCAL:
		_tap_on[i] = false
		_tap_was[i] = false


# ---------------------------------------------------------------- aim line

static func trajectory(game: Node, ship: Node2D, speed: float, steps := 36, dt := 1.0 / 30.0) -> PackedVector2Array:
	## where a cannon round fired now would fly: inherits the ship's velocity, falls with the space's
	## gravity and drag (same numbers the physics server uses), stops at the first rock it hits.
	var pts := PackedVector2Array()
	var w2: World2D = game.world.get_world_2d()
	var space: RID = w2.space
	var g := float(PhysicsServer2D.area_get_param(space, PhysicsServer2D.AREA_PARAM_GRAVITY))
	var gv: Vector2 = PhysicsServer2D.area_get_param(space, PhysicsServer2D.AREA_PARAM_GRAVITY_VECTOR)
	var damp := float(PhysicsServer2D.area_get_param(space, PhysicsServer2D.AREA_PARAM_LINEAR_DAMP))
	var dir := Vector2.UP.rotated(ship.rotation)
	var p: Vector2 = ship.position + dir * 17.0
	var v: Vector2 = ship.get("seen_vel") + dir * speed
	var ss: PhysicsDirectSpaceState2D = w2.direct_space_state
	pts.append(p)
	for i in steps:
		v += gv * g * dt
		v *= maxf(0.0, 1.0 - damp * dt)
		var q := p + v * dt
		var hit: Dictionary = ss.intersect_ray(PhysicsRayQueryParameters2D.create(p, q, 1))
		if not hit.is_empty():
			pts.append(hit["position"])
			break
		pts.append(q)
		p = q
	return pts


static func draw_aim(ctl: Control, cam: Camera3D, pts: PackedVector2Array, col: Color) -> void:
	## dotted line on a split-screen cell's HUD, drawn through that cell's camera
	if cam == null or pts.size() < 2:
		return
	var px := ctl.size / Vector2(cam.get_viewport().get_visible_rect().size)   # screen pixels -> HUD units
	for i in range(1, pts.size()):
		var p3 := Look.to3(pts[i])
		if cam.is_position_behind(p3):
			continue
		var sp := cam.unproject_position(p3) * px
		var fade := 1.0 - float(i) / pts.size() * 0.7
		var r := 3.2 if i == pts.size() - 1 else 2.2
		ctl.draw_circle(sp, r + 1.2, Color(0, 0, 0, 0.5 * fade))
		ctl.draw_circle(sp, r, Color(col, 0.9 * fade))
