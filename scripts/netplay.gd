class_name Netplay
extends RefCounted
## Online feel: client-side prediction for your own ship + snapshot interpolation for everyone else.
## The host stays authoritative; this only changes what a client shows and how fast it reacts.
##
## Prior art (read before writing this):
##  - Gabriel Gambetta, "Fast-Paced Multiplayer" (gabrielgambetta.com/client-server-game-architecture.html):
##    client-side prediction with numbered inputs; the server echoes the last input it applied, the client
##    compares and reconciles. Taken: input sequence numbers + ack, predicting only your own entity,
##    interpolating other entities "in the past".
##  - Valve, "Source Multiplayer Networking" (developer.valvesoftware.com/wiki/Source_Multiplayer_Networking):
##    entity interpolation with a fixed render delay (cl_interp 100 ms) so one lost snapshot never
##    shows; short extrapolation when starved. Taken: INTERP_DELAY = 0.1 s, EXTRAPOLATE_MAX.
##  - Glenn Fiedler, gafferongames.com "Snapshot Interpolation" and "State Synchronization": Hermite
##    (velocity-aware) interpolation between snapshots, and for physics you can't rewind: correct the
##    error smoothly instead of replaying, snap only when the error is large. Taken: Hermite via
##    Vector2.bezier_interpolate, error smoothing (SMOOTH), SNAP_DIST.
##  - netfox (github.com/foxssake/netfox, MIT): the Godot rollback addon. NOT used: its rollback needs a
##    steppable physics engine and it documents that RigidBody rollback does not work with Godot
##    Physics (netfox "Rollback caveats"; netfox.extras physics needs the Rapier driver). Our ships are
##    real RigidBody2Ds (owner requirement 1), so we predict with the engine's own physics and reconcile
##    by error correction. Revisit together with Rapier (CLAUDE.md next steps).
##
## How it fits (see ship.gd `predicted`):
##  - client: every physics tick game.gd sends (bits, seq) and also feeds the same bits to our own ship,
##    which simulates with the real physics engine (terrain collisions only). Each tick the ship records
##    its state under the seq that produced it (History).
##  - host: inputs go through a small jitter queue (InputQueue), one per tick; the ship replicates
##    net_seq = the input it last applied, with net_pos / net_vel / net_rot / net_tick.
##  - client, on each snapshot: error = host state - our recorded state for that seq. The error is
##    added to all later history (as a replay would) and applied to the body gradually (position) or
##    at once (velocity, which nobody can see). Big errors and respawns snap.
##  - remote ships: snapshots go into an Interp buffer stamped with the host's physics tick; they are
##    drawn INTERP_DELAY behind the newest estimate of the host clock.

const INTERP_DELAY := 0.1      # s behind the host that remote ships are drawn (Valve's default)
const EXTRAPOLATE_MAX := 0.25  # s of dead reckoning when snapshots stop coming
const TELEPORT := 250.0        # px between two snapshots: a respawn, don't sweep across the map
const CLOCK_DRIFT := 0.02      # s/s the host-clock estimate relaxes so it follows real drift
const SNAP_DIST := 120.0       # px of prediction error that we snap instead of smoothing
const SMOOTH := 10.0           # 1/s: how fast a position error is worked off (~0.1 s time constant)
const HISTORY := 180           # ticks of own-ship history (3 s, far more than any sane round trip)
const QUEUE_MAX := 4           # host: inputs waiting beyond this are late; skip ahead to QUEUE_KEEP
const QUEUE_KEEP := 2


static func now() -> float:
	return Time.get_ticks_usec() / 1e6


class Interp:
	## remote ship: snapshot buffer -> position / rotation at (host now - INTERP_DELAY)
	var buf: Array = []         # [host_t, pos, vel, rot], oldest first
	var off := NAN              # host_t - local_t estimate (minus the smallest delay seen)

	func push(tick: int, pos: Vector2, vel: Vector2, rot: float) -> void:
		var t := tick / float(Engine.physics_ticks_per_second)
		if not buf.is_empty() and t <= buf[-1][0]:
			return                                   # duplicate (host sends per frame) or stale
		var s := t - Netplay.now()
		off = s if is_nan(off) else maxf(s, off)    # a faster packet = a better clock estimate
		buf.append([t, pos, vel, rot])
		if buf.size() > 40:
			buf.pop_front()

	func depth() -> float:
		## how far ahead of the render time the buffer reaches (s); > 0 = interpolating, not guessing
		return buf[-1][0] - render_time() if not buf.is_empty() else 0.0

	func render_time() -> float:
		return Netplay.now() + off - INTERP_DELAY

	func sample(delta: float) -> Array:
		## [pos, rot] or [] while nothing has arrived
		if buf.is_empty():
			return []
		off -= CLOCK_DRIFT * delta
		var rt := render_time()
		while buf.size() > 2 and buf[1][0] <= rt:
			buf.pop_front()                          # keep one snapshot before the render time
		var a: Array = buf[0]
		if rt <= a[0]:
			return [a[1], a[3]]
		if buf.size() == 1 or rt >= buf[-1][0]:
			var l: Array = buf[-1]
			return [l[1] + l[2] * minf(rt - l[0], EXTRAPOLATE_MAX), l[3]]
		var b: Array = buf[1]
		if a[1].distance_to(b[1]) > TELEPORT:
			return [b[1], b[3]] if rt >= b[0] else [a[1], a[3]]
		var dt: float = b[0] - a[0]
		var u: float = (rt - a[0]) / dt
		# cubic Hermite through both snapshots with their velocities (Fiedler), as a Bezier
		var p: Vector2 = a[1].bezier_interpolate(a[1] + a[2] * dt / 3.0, b[1] - b[2] * dt / 3.0, b[1], u)
		return [p, lerp_angle(a[3], b[3], u)]


class History:
	## own ship: what we predicted after each input, so a host snapshot can be compared like for like
	var states := {}            # seq -> [pos, vel, rot]
	var corr := Vector2.ZERO    # position error still to work off (px)
	var corr_rot := 0.0
	var vel_fix := Vector2.ZERO # velocity error to add at the next physics step
	var last_seq := -1          # newest input a snapshot was compared for
	var last_err := -1.0        # px, last measured (tests read it)
	var errs: Array = []        # recent errors (tests)

	func clear() -> void:
		states.clear()
		corr = Vector2.ZERO
		corr_rot = 0.0
		vel_fix = Vector2.ZERO

	func record(seq: int, pos: Vector2, vel: Vector2, rot: float) -> void:
		# what the body will be once the pending correction is worked off
		states[seq] = [pos + corr, vel + vel_fix, rot + corr_rot]
		states.erase(seq - HISTORY)

	func reconcile(seq: int, pos: Vector2, vel: Vector2, rot: float, cur_seq: int) -> bool:
		## a host snapshot for input `seq`; returns true when the error is too big to hide (snap)
		if seq <= last_seq or not states.has(seq):
			return false                             # the host repeats a snapshot until the next tick
		last_seq = seq
		var h: Array = states[seq]
		var ep: Vector2 = pos - h[0]
		var ev: Vector2 = vel - h[1]
		var er := angle_difference(h[2], rot)
		last_err = ep.length()
		errs.append(last_err)
		if errs.size() > 600:
			errs.pop_front()
		var dt := 1.0 / Engine.physics_ticks_per_second
		for k in states.keys():
			if k < seq:
				states.erase(k)
			else:   # what a replay from the corrected state would have given (velocity error integrates)
				var e: Array = states[k]
				states[k] = [e[0] + ep + ev * (k - seq) * dt, e[1] + ev, e[2] + er]
		corr += ep + ev * maxi(cur_seq - seq, 0) * dt
		corr_rot += er
		vel_fix += ev
		return corr.length() > SNAP_DIST

	func step(state: PhysicsDirectBodyState2D, snap: bool) -> void:
		## inside _integrate_forces: work some of the error off (all of it when snapping)
		var k := 1.0 if snap else 1.0 - exp(-SMOOTH * state.step)
		var a := corr * k
		var ar := corr_rot * k
		corr -= a
		corr_rot -= ar
		state.transform = Transform2D(state.transform.get_rotation() + ar, state.transform.origin + a)
		state.linear_velocity += vel_fix
		vel_fix = Vector2.ZERO


class InputQueue:
	## host: a client's inputs, one consumed per physics tick (absorbs network jitter)
	var q: Array = []           # [seq, bits]
	var bits := 0
	var seq := 0

	func push(s: int, b: int) -> void:
		if s > (q[-1][0] if not q.is_empty() else seq):
			q.append([s, b])

	func pop() -> int:
		if q.size() > QUEUE_MAX:
			q = q.slice(q.size() - QUEUE_KEEP)       # we fell behind: drop the oldest, stay responsive
		if not q.is_empty():
			var e: Array = q.pop_front()
			seq = e[0]
			bits = e[1]
		return bits                                  # starved: hold the last input (seq unchanged)
