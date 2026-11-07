class_name Fx
## Particle bursts via Godot's CPUParticles2D (works on every renderer).

static func burst(parent: Node, pos: Vector2, big: bool, gravity: float) -> void:
	var p := CPUParticles2D.new()
	p.position = pos
	p.z_index = 8
	p.one_shot = true
	p.explosiveness = 1.0
	p.amount = 70 if big else 14
	p.lifetime = 1.1 if big else 0.35
	p.spread = 180.0
	p.direction = Vector2.UP
	p.initial_velocity_min = 40.0 if big else 30.0
	p.initial_velocity_max = 320.0 if big else 140.0
	p.gravity = Vector2(0, gravity * 0.6)
	p.damping_min = 20.0
	p.damping_max = 60.0
	p.scale_amount_min = 2.0
	p.scale_amount_max = 5.0 if big else 2.5
	var g := Gradient.new()
	var cols: Array = App.style().get("explosion", ["#ffffff", "#ff8000"])
	var offs := PackedFloat32Array()
	var cs := PackedColorArray()
	for i in cols.size():
		offs.append(float(i) / max(1, cols.size() - 1))
		cs.append(Color.from_string(str(cols[i]), Color.WHITE))
	g.offsets = offs
	g.colors = cs
	p.color_ramp = g
	parent.add_child(p)
	p.emitting = true
	p.get_tree().create_timer(p.lifetime + 0.2).timeout.connect(p.queue_free)
	if big:
		var ring := CPUParticles2D.new()
		ring.position = pos
		ring.z_index = 7
		ring.one_shot = true
		ring.explosiveness = 1.0
		ring.amount = 40
		ring.lifetime = 0.5
		ring.spread = 180.0
		ring.initial_velocity_min = 380.0
		ring.initial_velocity_max = 420.0
		ring.damping_min = 600.0
		ring.damping_max = 700.0
		ring.scale_amount_min = 1.5
		ring.scale_amount_max = 2.0
		ring.color = App.col("explosion.0", Color.WHITE)
		parent.add_child(ring)
		ring.emitting = true
		ring.get_tree().create_timer(0.8).timeout.connect(ring.queue_free)
