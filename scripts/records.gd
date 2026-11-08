class_name Records
## Saved records in user://records.cfg (Godot ConfigFile, plain INI text):
##   [race:<map_id>]  lap, lap_by, race_<laps>, race_<laps>_by   best lap / best race time (s) per lap count
##   [pilot:<name>]   matches, wins, kills, deaths, deliveries     lifetime totals per pilot name
## Every machine keeps its own book (the host and each client save what they saw at the final whistle).

const PATH := "user://records.cfg"


static func _cfg() -> ConfigFile:
	var c := ConfigFile.new()
	c.load(PATH)          # a missing file just means no records yet
	return c


static func race_best(map_id: String, laps: int) -> Dictionary:
	## {lap, lap_by, race, race_by}; times are -1 when nobody has set one
	var c := _cfg()
	var s := "race:" + map_id
	return {
		"lap": float(c.get_value(s, "lap", -1.0)), "lap_by": str(c.get_value(s, "lap_by", "")),
		"race": float(c.get_value(s, "race_%d" % laps, -1.0)), "race_by": str(c.get_value(s, "race_%d_by" % laps, "")),
	}


static func submit_race(map_id: String, laps: int, results: Array) -> Array:
	## results: [{pilot, best_lap, race}] (race -1 = didn't finish). Returns "New record!" lines.
	var c := _cfg()
	var s := "race:" + map_id
	var news := []
	for r in results:
		var bl := float(r.get("best_lap", -1.0))
		var old_l := float(c.get_value(s, "lap", -1.0))
		if bl > 0.0 and (old_l < 0.0 or bl < old_l - 0.0005):
			c.set_value(s, "lap", bl)
			c.set_value(s, "lap_by", str(r["pilot"]))
			news.append(App.tr("best lap %s by %s") % [time_text(bl), r["pilot"]])
		var rt := float(r.get("race", -1.0))
		var old_r := float(c.get_value(s, "race_%d" % laps, -1.0))
		if rt > 0.0 and (old_r < 0.0 or rt < old_r - 0.0005):
			c.set_value(s, "race_%d" % laps, rt)
			c.set_value(s, "race_%d_by" % laps, str(r["pilot"]))
			news.append(App.tr_n("best %d-lap race %s by %s", "best %d-lap race %s by %s", laps) % [laps, time_text(rt), r["pilot"]])
	# keep only the newest line per kind (several pilots can beat the old time in one race)
	var keep := {}
	for n in news:
		keep[n.get_slice(" ", 1)] = n
	if not news.is_empty():
		c.save(PATH)
	return keep.values()


static func add_pilot(pilot: String, add: Dictionary) -> void:
	add_pilots([[pilot, add]])


static func add_pilots(rows: Array) -> void:
	## rows: [[pilot, {wins, kills, deaths, deliveries}], ...]; each row is also one match played
	var c := _cfg()
	for row in rows:
		var s := "pilot:" + str(row[0])
		c.set_value(s, "matches", int(c.get_value(s, "matches", 0)) + 1)
		for k in ["wins", "kills", "deaths", "deliveries"]:
			c.set_value(s, k, int(c.get_value(s, k, 0)) + int(row[1].get(k, 0)))
	c.save(PATH)


static func all() -> Dictionary:
	## for the menu's Records page: {"races": [{map, lap, lap_by, races: {laps: [t, by]}}], "pilots": [{name, ...}]}
	var c := _cfg()
	var races := []
	var pilots := []
	for s in c.get_sections():
		if s.begins_with("race:"):
			var r := {"map": s.trim_prefix("race:"), "lap": float(c.get_value(s, "lap", -1.0)),
				"lap_by": str(c.get_value(s, "lap_by", "")), "races": {}}
			for k in c.get_section_keys(s):
				if k.begins_with("race_") and not k.ends_with("_by"):
					r["races"][int(k.trim_prefix("race_"))] = [float(c.get_value(s, k)), str(c.get_value(s, k + "_by", ""))]
			races.append(r)
		elif s.begins_with("pilot:"):
			var p := {"name": s.trim_prefix("pilot:")}
			for k in ["matches", "wins", "kills", "deaths", "deliveries"]:
				p[k] = int(c.get_value(s, k, 0))
			pilots.append(p)
	pilots.sort_custom(func(a, b): return a["wins"] > b["wins"] or (a["wins"] == b["wins"] and a["kills"] > b["kills"]))
	return {"races": races, "pilots": pilots}


static func time_text(t: float) -> String:
	## 83.25 -> "1:23.25"
	if t < 0.0:
		return "–"
	return "%d:%05.2f" % [int(t) / 60, fmod(t, 60.0)]


# ------------------------------------------------------------------ missions (scripts/missions.gd)
##   [mission:<id>]   stars (0-3, best ever), time (s, best completion time), runs

static func mission_best(id: String) -> Dictionary:
	## {stars, time}; stars 0 = not completed yet, time -1 = none
	var c := _cfg()
	var s := "mission:" + id
	return {"stars": int(c.get_value(s, "stars", 0)), "time": float(c.get_value(s, "time", -1.0))}


static func submit_mission(id: String, stars: int, t: float) -> bool:
	## a finished run. Keeps the best stars and the best completion time; true if either improved
	var c := _cfg()
	var s := "mission:" + id
	var better := false
	c.set_value(s, "runs", int(c.get_value(s, "runs", 0)) + 1)
	if stars > int(c.get_value(s, "stars", 0)):
		c.set_value(s, "stars", clampi(stars, 0, 3))
		better = true
	var old := float(c.get_value(s, "time", -1.0))
	if stars >= 1 and t > 0.0 and (old < 0.0 or t < old - 0.0005):
		c.set_value(s, "time", t)
		better = true
	c.save(PATH)
	return better
