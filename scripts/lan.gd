extends Node
## LAN lobby: find games on the same network without typing an address.
##
## Prior art: the usual Godot recipe is PacketPeerUDP + set_broadcast_enabled on a fixed port
## (Godot forum "Implement server browser on top of ENetMultiplayerPeer", the asset-library
## "Godot4 LAN Servers Discovery" / "Network Broadcast Discovery" examples, and the Godot docs for
## PacketPeerUDP). Most of those have the host broadcast and every client bind the fixed port; that
## lets only one listener per computer bind it. We use the other common shape (as in Source's LAN
## server browser): the client broadcasts a small question, every host on the fixed port answers it
## directly. So any number of players on one computer can look, and the host's answer carries what
## the list shows (name, map, pilots). ENet itself can't reach unconnected peers, hence plain UDP.
##
##   advertise(game)   host: answer questions while the match runs (game.gd adds it in host mode)
##   look()            menu: ask once a second, `games` holds what answered recently; `changed` fires
## Port: DEFAULT_PORT, or --lan_port=N (0 = any free port, tests; the bound port is in `port`).

signal changed

const DEFAULT_PORT := 7779
const ASK := "CAVERN?1"
const ASK_EVERY := 1.0           # s between questions
const FORGET := 3.5              # s without an answer before a game drops off the list

var port := DEFAULT_PORT
var games := {}                  # id -> {ip, port, name, map, players, mode, seen}
var extra_targets: Array = []    # more addresses to ask (tests ask 127.0.0.1 on an ephemeral port)
var _udp := PacketPeerUDP.new()
var _game: Node
var _id := ""
var _ask_t := 0.0


static func cmdline_port() -> int:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--lan_port="):
			return clampi(int(a.get_slice("=", 1)), 0, 65535)
	return DEFAULT_PORT


func advertise(game: Node) -> Node:
	name = "Lan"
	_game = game
	_id = "%x" % (randi() ^ Time.get_ticks_usec())
	var err := _udp.bind(cmdline_port())
	if err != OK:   # another Cavern host on this computer already answers; we just aren't listed
		print("LAN: can't listen on port %d (%s), game not listed" % [cmdline_port(), error_string(err)])
		set_process(false)
		return self
	port = _udp.get_local_port()
	print("LAN: listening on %d" % port)
	return self


func look() -> Node:
	name = "LanLook"
	port = cmdline_port()
	_udp.set_broadcast_enabled(true)
	_udp.bind(0)                     # any free port; hosts answer to wherever the question came from
	return self


func _process(delta: float) -> void:
	if _game:
		_answer()
	else:
		_listen(delta)


func _exit_tree() -> void:
	_udp.close()


func _answer() -> void:
	while _udp.get_available_packet_count() > 0:
		var pkt := _udp.get_packet()
		if pkt.get_string_from_utf8() != ASK:
			continue                 # anything else on the port is not for us
		var info := {"cavern": 1, "id": _id, "name": str(App.settings["name"]).left(12),
			"port": int(App.settings["port"]), "map": _map_name(), "players": _game.all_ships().size(),
			"state": _game.match_state}
		_udp.set_dest_address(_udp.get_packet_ip(), _udp.get_packet_port())
		_udp.put_packet(JSON.stringify(info).to_utf8_buffer())


func _map_name() -> String:
	return str(_game.level.data.get("name", App.settings["map_id"])) if _game.level else str(App.settings["map_id"])


func _listen(delta: float) -> void:
	_ask_t -= delta
	if _ask_t <= 0.0:
		_ask_t = ASK_EVERY
		for target in ["255.255.255.255", "127.0.0.1"] + extra_targets:   # broadcast + this computer
			var dest: Array = target if target is Array else [target, port]
			_udp.set_dest_address(dest[0], dest[1])
			_udp.put_packet(ASK.to_utf8_buffer())
	var any := false
	var now := Time.get_ticks_msec() / 1000.0
	while _udp.get_available_packet_count() > 0:
		var raw := _udp.get_packet().get_string_from_utf8()
		var ip := _udp.get_packet_ip()
		var d: Variant = JSON.parse_string(raw) if raw.length() < 1024 else null   # answers are untrusted
		if not (d is Dictionary and d.get("cavern") == 1.0 and d.get("id") is String and d.get("port") is float):
			continue
		var id: String = d["id"].left(32)
		var g := {"ip": ip, "port": clampi(int(d["port"]), 1, 65535), "name": str(d.get("name", "?")).left(12),
			"map": str(d.get("map", "")).left(40), "players": clampi(int(d.get("players", 0)), 0, 99),
			"state": str(d.get("state", "")).left(12), "seen": now}
		if games.has(id) and games[id]["ip"] != ip and ip == "127.0.0.1":
			g["ip"] = games[id]["ip"]    # same host heard twice (broadcast + loopback): keep the LAN address
		var old: Dictionary = games.get(id, {})
		games[id] = g
		if old.is_empty() or old["name"] != g["name"] or old["map"] != g["map"] or old["players"] != g["players"]:
			any = true
	for id in games.keys():
		if now - games[id]["seen"] > FORGET:
			games.erase(id)
			any = true
	if any:
		changed.emit()
