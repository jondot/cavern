extends Node
## Bot benchmark (not part of ./run.sh test): watch an all-robot match and count where damage comes from.
##   godot --headless --path . -- --autostart --demo --players=1 --bots=3 --map=the-shaft [--mode=race] \
##     --test=res://tests/bot_stats.gd      (BOT_SECS=120 to change the length)
## Prints one STATS line per ship and a TOTAL line: crash = damage from hitting rock, ram = from
## bumping ships, lava, other = shots / blasts; per minute figures so runs of any length compare.

var game: Node
var log := {}          # ship name -> {crash, ram, lava, other, hits}
var _hp := {}


func _ready() -> void:
	await get_tree().create_timer(0.5).timeout
	game = get_node("/root/Main/Game")
	game.score_limit = 0
	var secs := float(OS.get_environment("BOT_SECS")) if OS.get_environment("BOT_SECS") != "" else 90.0
	var t := 0.0
	var hooked := {}
	while t < secs:
		await get_tree().physics_frame
		t += 1.0 / 60.0
		for s in game.all_ships():
			if not hooked.has(s.name):
				hooked[s.name] = true
				log[s.name] = {"crash": 0.0, "ram": 0.0, "lava": 0.0, "other": 0.0, "crashes": 0}
				s.body_entered.connect(_bump.bind(s))
			_tick(s)
			if OS.get_environment("BOT_VERBOSE") != "" and Engine.get_physics_frames() % 180 == 0:
				var b = game.bots.get(s.name, game._demo_brains.get(s.name))
				print("T%.0f %s (%d,%d) fuel=%d hp=%d state=%s %s" % [t, s.name, s.position.x, s.position.y, s.fuel, s.health, b.state if b else "?", b.dbg if b else ""])
	var tot := {"crash": 0.0, "ram": 0.0, "lava": 0.0, "other": 0.0, "crashes": 0, "k": 0, "d": 0}
	var mins := secs / 60.0
	for s in game.all_ships():
		var e: Dictionary = log.get(s.name, {})
		if e.is_empty():
			continue
		print("STATS %s k%d d%d crash=%.0f (%d hits) ram=%.0f lava=%.0f other=%.0f%s" % [s.name, s.kills, s.deaths,
			e["crash"], e["crashes"], e["ram"], e["lava"], e["other"], game.modes.trace_text()])
		for k in ["crash", "ram", "lava", "other", "crashes"]:
			tot[k] += e[k]
		tot["k"] += s.kills
		tot["d"] += s.deaths
	print("TOTAL %s %s %.0fs ships=%d kills=%d deaths=%d crash/min=%.1f crashes/min=%.2f ram/min=%.1f lava/min=%.1f other/min=%.1f" % [
		game.level.data["id"], game.modes.cfg["mode"], secs, game.all_ships().size(), tot["k"], tot["d"],
		tot["crash"] / mins, tot["crashes"] / mins, tot["ram"] / mins, tot["lava"] / mins, tot["other"] / mins])
	Sound.quit(0)


func _bump(body: Node, s: Node) -> void:
	## same sum as ship._on_body_entered (it ran just before us: _prev_vel is still last tick's)
	if not s.alive or s.chute or s.shield_t > 0.0:
		return
	var ship: bool = body.has_method("damage") and body.get("_prev_vel") != null
	var impact: float = (s._prev_vel - body._prev_vel).length() * 0.7 if ship else (s._prev_vel - s.linear_velocity).length()
	if impact > s.CRASH_THRESHOLD:
		var dmg: float = (impact - s.CRASH_THRESHOLD) * 0.32 / s.armour
		log[s.name]["ram" if ship else "crash"] += dmg
		if not ship:
			log[s.name]["crashes"] += 1
		if OS.get_environment("BOT_VERBOSE") != "":
			var b = game.bots.get(s.name, game._demo_brains.get(s.name))
			print("CRASH %s %s at (%d,%d) v=(%d,%d) |v|=%d dmg=%.0f state=%s rot=%.2f" % ["ram" if ship else "rock", s.name,
				s.position.x, s.position.y, s._prev_vel.x, s._prev_vel.y, s._prev_vel.length(), dmg, b.state if b else "?", wrapf(s.rotation, -PI, PI)])
		_hp[s.name] = _hp.get(s.name, 100.0) - dmg   # so _tick doesn't count it again


func _tick(s: Node) -> void:
	var hp: float = s.health if s.alive else 0.0
	var was: float = _hp.get(s.name, hp)
	if hp < was - 0.01:
		var k := "lava" if game.level.hazards.in_zone("lava", s.position) else "other"
		log[s.name][k] += was - hp
		if OS.get_environment("BOT_VERBOSE") != "" and k == "lava" and Engine.get_physics_frames() % 30 == 0:
			var b = game.bots.get(s.name, game._demo_brains.get(s.name))
			print("LAVA %s at (%d,%d) v=(%d,%d) hp=%d fuel=%d state=%s" % [s.name, s.position.x, s.position.y,
				s.linear_velocity.x, s.linear_velocity.y, hp, s.fuel, b.state if b else "?"])
	_hp[s.name] = hp
