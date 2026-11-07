extends Node
## Headless match-flow test:  ./run.sh test
## countdown gates input -> play -> a kill at the score limit ends the match with results ->
## rematch resets scores/ships/depots and counts down again -> pause stops a local match.

var game: Node
var ok := true


func _check(cond: bool, what: String) -> void:
	print("RESULT %s %s" % ["pass" if cond else "FAIL", what])
	ok = ok and cond


func _ready() -> void:
	await get_tree().create_timer(0.3).timeout
	game = get_node("/root/Main/Game")
	var a = game.get_ship("Ship_1_0")
	var b = game.get_ship("Ship_1_1")
	_check(game.match_state == "countdown" and game.banner() in ["3", "2", "1"], "starts with a countdown (%s %s)" % [game.match_state, game.banner()])
	game._inputs["Ship_1_0"] = 4                      # holding thrust during the count does nothing
	await get_tree().physics_frame
	await get_tree().physics_frame
	_check(a.input_bits == 0, "input gated during countdown")
	await get_tree().create_timer(3.2).timeout
	_check(game.match_state == "play", "countdown ends in play (%s)" % game.match_state)

	game.score_limit = 1
	b.damage(10.0, a.slot)
	b.damage(999.0, -1)                               # finished off: credit goes to the last hitter
	await get_tree().process_frame
	_check(a.kills == 1 and game.match_state == "over", "kill at the limit ends the match (k=%d %s)" % [a.kills, game.match_state])
	_check(game.winner == "P1 WINS" and game.results_ui.visible, "results show the winner (%s)" % game.winner)
	await get_tree().create_timer(3.0).timeout
	_check(not b.alive, "no respawns after the final whistle")

	game.rematch()
	await get_tree().physics_frame
	_check(game.match_state == "countdown" and a.kills == 0 and b.deaths == 0 and b.alive, "rematch resets the match")
	_check(not game.results_ui.visible, "results hidden on rematch")

	game.set_paused(true)
	_check(get_tree().paused and game.pause_ui.visible, "pause stops a local match")
	game.set_paused(false)
	_check(not get_tree().paused, "resume")

	print("TEST OK" if ok else "TEST FAIL")
	get_tree().quit(0 if ok else 1)
