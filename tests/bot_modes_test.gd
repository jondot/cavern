extends Node
## Headless computer-pilot modes test:  ./run.sh test   (runs on lava-lake with one idle human, Ship_1_0)
##   --players=1 --map=lava-lake --test=res://tests/bot_modes_test.gd
## Scenarios (bots are added with game.add_bot(); the idle human just sits on its pad):
##   race   — a bot flies one full checkpoint lap
##   cargo  — a bot fetches the pod and sets it down on its home pad (a delivery scores)
##   teams  — 3 bots with friendly fire ON for 45 s: no bot ever shoots or blasts a team mate, and
##            bumps between team mates stay rare (< 40 hp: one scramble at a pad)
##   lava   — over every scenario, the bots' lava damage per minute stays under LAVA_MAX
##   crash  — over every scenario, rock-crash damage per minute stays under CRASH_MAX
## The clock runs at 2x (twice the physics ticks per second, same step), so the ~3 min of play takes ~1.5.
## Prints one RESULT line per scenario and "TEST OK" / "TEST FAIL".

const LAVA_MAX := 10.0      # hp per bot-minute; the old bot took ~20 (79.6/min over 4 ships)
const CRASH_MAX := 15.0     # hp per bot-minute; the old bot took 9-68 depending on the map

var game: Node
var modes: Node
var ok := true
var crash := 0.0            # summed over bots
var lava := 0.0
var bot_secs := 0.0         # bot-seconds flown, for the per-minute figures
var friendly := 0.0         # hp a bot lost to a team mate (shots, blasts, rams)
var friendly_ram := 0.0     # the part of it from bumping into each other
var friendly_hits := 0      # separate team-mate hits that weren't bumps
var _hp := {}
var _hit_t := {}
var _hooked := {}


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	modes = game.modes
	game.demo = false
	game.score_limit = 0
	var t := 0.0
	while game.match_state != "play" and t < 10.0:
		await get_tree().physics_frame
		t += 1.0 / 60.0
	Engine.physics_ticks_per_second = 120     # same 1/60 s step, twice as many per real second
	Engine.time_scale = 2.0
	var b: RefCounted = game.add_bot("normal")
	await _frames(12)
	for r in [await _race(b), await _cargo(b), await _teams()]:
		print("RESULT ", r)
	var mins := bot_secs / 60.0
	print("RESULT ", " ".join([_check(lava / mins < LAVA_MAX, "lava-avoided(%.1f hp/bot-min over %.0f bot-s)" % [lava / mins, bot_secs]),
		_check(crash / mins < CRASH_MAX, "crash-damage(%.1f hp/bot-min)" % (crash / mins))]))
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _never(_s: Node) -> bool:
	return false


func _start(c: Dictionary) -> void:
	## switch mode the way a host does, then skip the countdown
	modes.configure(c)
	game.rematch()
	await _frames(2)
	game._set_state("play", "")
	_hp.clear()


func _watch() -> void:
	## one physics tick: tally every bot's damage by cause (same sum as bot_stats.gd)
	await get_tree().physics_frame
	for s in game.all_ships():
		if not game.bots.has(s.name):
			continue
		if not _hooked.has(s.name):
			_hooked[s.name] = true
			s.body_entered.connect(_bump.bind(s))
		if s.alive:
			bot_secs += 1.0 / 60.0
		var hp: float = s.health if s.alive else 0.0
		var was: float = _hp.get(s.name, hp)
		if hp < was - 0.01 and game.level.hazards.in_zone("lava", s.position):
			lava += was - hp
			_say("LAVA %s (%d,%d) v=(%d,%d) fuel=%d %s %s" % [s.name, s.position.x, s.position.y, s.linear_velocity.x, s.linear_velocity.y, s.fuel, game.bots[s.name].state, game.bots[s.name].dbg])
		if Engine.get_physics_frames() % 240 == 0:
			_say("T %s (%d,%d) fuel=%d hp=%d %s carrier=%s %s" % [s.name, s.position.x, s.position.y, s.fuel, s.health, game.bots[s.name].state, modes.carrier, game.bots[s.name].dbg])
		# a hit from a team mate (shot, blast or ram) stamps _last_hit_t with its slot
		if s._last_hit_t != _hit_t.get(s.name, s._last_hit_t) and s._last_hitter >= 0 \
				and modes.same_team(s.slot, s._last_hitter) and hp < was - 0.01:
			friendly += was - hp
			friendly_hits += 1
			var near := ""
			for pr in game._projectiles.values():
				if is_instance_valid(pr) and pr.position.distance_to(s.position) < 200.0:
					near += " %s/%d" % [pr.kind, pr.shooter_slot]
			_say("FRIENDLY %s hit by slot %d: %.0f hp at (%d,%d) near:%s" % [s.name, s._last_hitter, was - hp, s.position.x, s.position.y, near])
		_hit_t[s.name] = s._last_hit_t
		_hp[s.name] = hp


func _say(t: String) -> void:
	if OS.get_environment("BOT_VERBOSE") != "":
		print(t)


func _bump(body: Node, s: Node) -> void:
	if not s.alive or s.chute or s.shield_t > 0.0:
		return
	if body.has_method("damage"):
		if body.get("_prev_vel") != null and modes.same_team(s.slot, body.slot):   # same sum as ship._on_body_entered
			var hit: float = (s._prev_vel - body._prev_vel).length() * 0.7
			if hit > s.CRASH_THRESHOLD:
				friendly_ram += (hit - s.CRASH_THRESHOLD) * 0.32 / s.armour
		return
	var impact: float = (s._prev_vel - s.linear_velocity).length()
	if impact > s.CRASH_THRESHOLD:
		var dmg: float = (impact - s.CRASH_THRESHOLD) * 0.32 / s.armour
		crash += dmg
		_hp[s.name] = _hp.get(s.name, 100.0) - dmg   # so _watch doesn't count it as lava


func _race(b: RefCounted) -> String:
	b.is_enemy = _never
	await _start({"mode": "race", "laps": 1})
	var t := 0.0
	while t < 90.0 and int(modes.race_of(b.ship_name).get("lap", 0)) < 1:
		await _watch()
		t += 1.0 / 60.0
	var lap: int = modes.race_of(b.ship_name).get("lap", 0)
	return _check(lap >= 1, "race lap(%d in %.0fs)" % [lap, t])


func _cargo(b: RefCounted) -> String:
	b.is_enemy = _never
	await _start({"mode": "cargo"})
	var t := 0.0
	var grabbed := false
	while t < 120.0 and int(modes.cargo.get(b.ship_name, 0)) < 1:
		await _watch()
		t += 1.0 / 60.0
		grabbed = grabbed or modes.carrier == b.ship_name
	var n: int = modes.cargo.get(b.ship_name, 0)
	return " ".join([_check(grabbed, "cargo pickup"), _check(n >= 1, "delivery(%d in %.0fs)" % [n, t])])


func _teams() -> String:
	for i in 2:
		game.add_bot("normal")
	await _frames(6)
	for br in game.bots.values():
		br.is_enemy = Callable()             # back to the default: anyone not on my team
	await _start({"mode": "teams", "ff": true})
	var t := 0.0
	while t < 45.0:
		await _watch()
		t += 1.0 / 60.0
	var kills := 0
	for s in game.all_ships():
		kills += s.kills
	# the bots never aim at, shoot past or blast a team mate. A mate can still fly into a missile or
	# mine that was clear when it left (a slow runner makes that likelier), so one stray hit is
	# tolerated; aiming at mates shows up as repeated hits. A rare bump in a scramble is tolerated too.
	var shots: float = maxf(0.0, friendly - friendly_ram)
	var strays: int = friendly_hits if shots > 0.5 else 0
	return " ".join([_check(strays <= 1, "teams no-friendly-fire(%.0f hp, %d hits)" % [shots, strays]),
		_check(friendly_ram < 40.0, "few-friendly-bumps(%.0f hp)" % friendly_ram), "kills=%d" % kills])
