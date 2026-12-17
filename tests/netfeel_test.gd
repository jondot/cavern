extends Node
## Loopback online-feel test (./run.sh test starts both sides; see run.sh "netfeel_test"):
##   host   --host --port=P --lan_port=0 --demo --relay_file=F: runs a UDP relay in front of its ENet
##          server that holds every packet ~60 ms each way (+ jitter, 1 % loss), so the round trip is
##          ~130 ms like a real internet game. Writes "<relay port> <lan port> <enet port>" to F.
##   client --join --port=<relay port> --relay_file=F: the real game, through the relay.
## Client checks:
##   lan       — the LAN finder (lan.gd) hears the host and reports its name, map and port
##   respond   — our own ship turns / thrusts within 3 physics ticks (50 ms) of the key press (prediction),
##               while the host's confirmation takes the full round trip (the lag is real)
##   converge  — while flying, prediction error against the host stays small, and once settled
##               the ship sits where the host says it is
##   recover   — a ship pushed off the host's position glides back to it instead of snapping
##   remote    — the host's ship moves smoothly (no jumps), drawn from the snapshot buffer
## Prints one RESULT line per check and "TEST OK" / "TEST FAIL".

const LanScript := preload("res://scripts/lan.gd")
const ONE_WAY := 0.06             # s of delay each way
const JITTER := 0.01
const LOSS := 0.01

var game: Node
var args: Dictionary
var ok := true
var _remote_track: Array = []     # [pos per physics frame] of the host's ship, as the client draws it
var _depths: Array = []


func _ready() -> void:
	args = get_node("/root/Main").args
	game = get_node("/root/Main/Game")
	if args.has("host"):
		await _host()
	elif args.has("join"):
		await _client()
	else:                               # the plain ./run.sh test pass: the parts that need no network
		print("RESULT ", _unit_queue())
		print("RESULT ", _unit_history())
		_finish()


func _unit_queue() -> String:
	var q := Netplay.InputQueue.new()
	for i in range(1, 8):
		q.push(i, i)
	q.push(3, 99)                       # late duplicate: ignored
	var first := q.pop()                # 7 queued > QUEUE_MAX: skips ahead to the newest QUEUE_KEEP
	var second := q.pop()
	var starved := q.pop()              # nothing left: holds the last input
	return _check(first == 6 and second == 7 and starved == 7 and q.seq == 7,
		"input queue: skips ahead when late, holds when starved (%d %d %d)" % [first, second, starved])


func _unit_history() -> String:
	## we predicted a ship 5 px too far right and 6 px/s too fast; one host snapshot fixes all history
	var h := Netplay.History.new()
	var dt := 1.0 / 60.0
	for k in 20:
		h.record(k, Vector2(5.0 + 100.0 * k * dt + 6.0 * (k - 10) * dt, 0), Vector2(106, 0), 0.0)   # ours
	h.reconcile(10, Vector2(100.0 * 10 * dt, 0), Vector2(100, 0), 0.0, 19)                  # the host's
	var after: Array = h.states[15]
	var want := Vector2(100.0 * 15 * dt, 0)
	var big := Netplay.History.new()
	big.record(1, Vector2.ZERO, Vector2.ZERO, 0.0)
	var snaps := big.reconcile(1, Vector2(500, 0), Vector2.ZERO, 0.0, 1)
	return _check(absf(h.last_err - 5.0) < 0.1 and after[0].distance_to(want) < 1.0 and absf(after[1].x - 100.0) < 0.01 and snaps,
		"history: error %.2f px measured, later states corrected (%.2f px off), big errors snap" % [h.last_err, after[0].distance_to(want)])


func _finish() -> void:
	print("TEST OK" if ok else "TEST FAIL")
	Sound.quit(0 if ok else 1)


func _check(cond: bool, what: String) -> String:
	if not cond:
		ok = false
	return ("pass " if cond else "FAIL ") + what


func _frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


# ------------------------------------------------------------------ host: the laggy relay

var _front := PacketPeerUDP.new()   # the client talks to this
var _back := PacketPeerUDP.new()    # this talks to our ENet server
var _client_addr := []
var _to_server: Array = []          # [release_t, bytes]
var _to_client: Array = []
var _rng := RandomNumberGenerator.new()
var _relayed := 0
var _dropped := 0


func _host() -> void:
	_rng.seed = 7
	game.modes.cfg["cannon"] = false    # the demo pilot flies around but doesn't shoot the client's ship:
	game.modes.cfg["missiles"] = false  # the checks below want only the lag, not a dogfight
	_front.bind(0, "127.0.0.1")
	_back.bind(0, "127.0.0.1")
	_back.set_dest_address("127.0.0.1", int(App.settings["port"]))
	await get_tree().process_frame
	var lan: Node = game.get_node_or_null("Lan")
	var f := FileAccess.open(args["relay_file"], FileAccess.WRITE)
	f.store_string("%d %d %d\n" % [_front.get_local_port(), lan.port if lan else -1, int(App.settings["port"])])
	f.close()
	print("relay on %d -> %d" % [_front.get_local_port(), int(App.settings["port"])])
	var joined := false
	var t := 0.0
	while t < 40.0:
		await get_tree().process_frame
		t += get_process_delta_time()
		var n: int = game.multiplayer.get_peers().size()
		if n > 0:
			joined = true
		elif joined:
			break                       # the client finished and left
	print("RESULT ", _check(joined and _relayed > 500, "relay carried the game (%d packets, %d dropped)" % [_relayed, _dropped]))
	_finish()


func _process(_d: float) -> void:
	if not args.has("host"):
		return
	var now := Netplay.now()
	while _front.get_available_packet_count() > 0:
		var pkt := _front.get_packet()
		_client_addr = [_front.get_packet_ip(), _front.get_packet_port()]
		_queue(_to_server, pkt, now)
	while _back.get_available_packet_count() > 0:
		_queue(_to_client, _back.get_packet(), now)
	while not _to_server.is_empty() and _to_server[0][0] <= now:
		_back.put_packet(_to_server.pop_front()[1])
	while not _to_client.is_empty() and _to_client[0][0] <= now and not _client_addr.is_empty():
		_front.set_dest_address(_client_addr[0], _client_addr[1])
		_front.put_packet(_to_client.pop_front()[1])


func _queue(q: Array, pkt: PackedByteArray, now: float) -> void:
	_relayed += 1
	if _rng.randf() < LOSS:
		_dropped += 1
		return
	var at := now + ONE_WAY + _rng.randf() * JITTER
	if not q.is_empty():
		at = maxf(at, q[-1][0])         # keep order (ENet copes with reordering, the test stays simple)
	q.append([at, pkt])


# ------------------------------------------------------------------ client

func _client() -> void:
	var info := FileAccess.get_file_as_string(args["relay_file"]).split(" ")
	var lan_port := int(info[1])
	var enet_port := int(info[2])
	var me := "Ship_%d_0" % multiplayer.get_unique_id()
	var t := 0.0
	while t < 15.0 and not (game.match_state == "play" and _own() and _own().alive and _own().net_tick > 0):
		await get_tree().physics_frame
		t += 1.0 / 60.0
	if not _own():
		print("RESULT ", _check(false, "joined and got our ship"))
		_finish()
		return
	me = _own().name
	print("own ship ", me, " predicted=", _own().predicted)
	_track.call_deferred()
	print("RESULT ", await _lan(lan_port, enet_port))
	await _frames(60)                   # settle on the pad
	for r in await _respond():
		print("RESULT ", r)
	for r in await _converge():
		print("RESULT ", r)
	print("RESULT ", await _recover())
	print("RESULT ", _remote())
	_finish()


func _own() -> Node:
	return game.get_ship("Ship_%d_0" % multiplayer.get_unique_id())


func _hold(actions: Array) -> void:
	for a in App.ACTIONS:
		if a in actions:
			Input.action_press("p0_" + a)
		else:
			Input.action_release("p0_" + a)


func _lan(lan_port: int, enet_port: int) -> String:
	var look: Node = LanScript.new().look()
	look.extra_targets = [["127.0.0.1", lan_port]]
	add_child(look)
	var t := 0.0
	while t < 4.0 and look.games.is_empty():
		await get_tree().process_frame
		t += get_process_delta_time()
	var g: Dictionary = look.games.values()[0] if not look.games.is_empty() else {}
	look.queue_free()
	return _check(not g.is_empty() and g["port"] == enet_port and g["map"] != "" and g["players"] >= 2,
		"LAN finder lists the host: %s" % str(g))


func _respond() -> Array:
	var s := _own()
	var r0: float = s.rotation
	var nr0: float = s.net_rot
	var local := -1
	var confirmed := -1
	_hold(["right"])
	for f in 40:
		await get_tree().physics_frame
		if local < 0 and absf(angle_difference(r0, s.rotation)) > 0.02:
			local = f + 1
		if confirmed < 0 and absf(angle_difference(nr0, s.net_rot)) > 0.02:
			confirmed = f + 1
	_hold(["left"])
	await _frames(40)                   # back to about upright
	_hold([])
	await _frames(20)
	var vy0: float = s.linear_velocity.y
	var thrust_local := -1
	_hold(["thrust"])
	for f in 10:
		await get_tree().physics_frame
		if thrust_local < 0 and s.linear_velocity.y < vy0 - 2.0:
			thrust_local = f + 1
	return [
		_check(local >= 0 and local <= 3, "own ship turns %d tick(s) after the key (host confirms after %d)" % [local, confirmed]),
		_check(confirmed >= 6, "the round trip is real: host state shows the turn %d ticks later" % confirmed),
		_check(thrust_local >= 0 and thrust_local <= 3, "own ship thrusts %d tick(s) after the key" % thrust_local),
	]


func _converge() -> Array:
	var s := _own()
	s._hist.errs.clear()
	await _frames(6)                    # keep thrusting (started in _respond): a gentle hop, no crash
	_hold(["thrust", "left"])
	await _frames(6)
	_hold(["thrust", "right"])
	await _frames(6)
	_hold(["thrust"])
	await _frames(4)
	_hold([])
	var flying: Array = s._hist.errs.duplicate()
	var t := 0
	while t < 360 and not (s.landed and s.linear_velocity.length() < 2.0):   # fall back onto rock / pad
		await get_tree().physics_frame
		t += 1
	await _frames(60)
	flying.sort()
	var med: float = flying[flying.size() / 2] if not flying.is_empty() else 999.0
	var worst: float = flying[-1] if not flying.is_empty() else 999.0
	# At rest the drawn ship must sit where the host has it. Still sliding (a slow, busy machine: the
	# hop goes differently and the ship may not stop in time), net_pos is a snapshot ~RTT old, so only
	# the like-for-like errors (own state at the host's input number vs the host's state) are fair.
	var rest: bool = s.landed and s.linear_velocity.length() < 2.0
	var off: float = s.position.distance_to(s.net_pos)
	var last: Array = s._hist.errs.slice(-20)
	last.sort()
	return [
		_check(flying.size() > 10 and med < 3.0 and worst < 40.0, "prediction error while flying: median %.2f px, worst %.1f px over %d snapshots" % [med, worst, flying.size()]),
		_check(s.alive and (off < 5.0 or not rest) and not last.is_empty() and last[-1] < (1.0 if rest else 3.0), "settled: alive=%s, at rest=%s, %.2f px from the host's ship, last errors <= %.2f px" % [s.alive, rest, off, last[-1] if not last.is_empty() else -1.0]),
	]


func _recover() -> String:
	## knock our ship 24 px off where the host has it (a missed bump, say): it must glide back, not jump
	var s := _own()
	var home: Vector2 = s.position
	s._teleport = home + Vector2(24, -8)
	var biggest := 0.0
	var prev := home + Vector2(24, -8)
	await _frames(2)
	s._hist.errs.clear()
	for f in 45:
		await get_tree().physics_frame
		# the correction part of the step: what the ship moved beyond its own velocity this tick
		biggest = maxf(biggest, (s.position - prev - s.linear_velocity / 60.0).length())
		prev = s.position
	# like for like, as in _converge: the newest snapshot error, not position vs a ~RTT-old net_pos
	# (the knock can set a resting ship sliding)
	var errs: Array = s._hist.errs
	var off: float = errs[-1] if not errs.is_empty() else 999.0
	return _check(s.alive and off < 3.0 and biggest < 8.0, "a 25 px error is smoothed away: %.2f px off after 0.75 s, biggest correction step %.2f px/tick" % [off, biggest])


func _track() -> void:
	## every physics frame: where the client draws the host's ship (Ship_1_0, flown by the demo autopilot)
	while true:
		await get_tree().physics_frame
		var h: Node = game.get_ship("Ship_1_0")
		if h and h.alive:
			_remote_track.append(h.position)
			_depths.append(h._interp.depth())


func _remote() -> String:
	var steps: Array[float] = []
	var moved := 0.0
	for i in range(1, _remote_track.size()):
		var d: float = _remote_track[i].distance_to(_remote_track[i - 1])
		if d < 250.0:                   # a respawn teleport is allowed to jump
			steps.append(d)
			moved += d
	steps.sort()
	# a stalled CI runner can drop a frame or two (one bigger step); jitter shows as many big steps
	var worst: float = steps[-1] if steps.size() > 0 else 0.0
	var p99: float = steps[int(steps.size() * 0.99)] if steps.size() > 0 else 0.0
	var buffered := _depths.filter(func(x): return x > 0.0).size()
	return _check(_remote_track.size() > 200 and moved > 50.0 and p99 < 20.0 and worst < 120.0 and buffered > _depths.size() * 0.8,
		"host's ship drawn smoothly: moved %.0f px, 99%% of steps under %.1f px/frame (biggest %.1f), %d/%d frames interpolated (not guessed)" % [moved, p99, worst, buffered, _depths.size()])
