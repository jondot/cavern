class_name Look
## 2.5D presentation helpers.
##
## The game simulates in 2D pixels (y down) exactly as before; everything you *see* is 3D.
## Mapping: 1 px = K metres, 2D y-down -> 3D y-up, the gameplay plane is z = 0 and the
## camera looks down -z. Every visual parameter is read from the current style JSON, and
## shared materials/meshes are cached here and re-configured in place on style change, so
## nodes never need style-specific code.

const K := 0.01
const ROCK_SHADER := preload("res://shaders/rock3d.gdshader")
const BACKDROP_SHADER := preload("res://shaders/backdrop.gdshader")

static var _mats := {}
static var _meshes := {}


static func to3(p: Vector2, z := 0.0) -> Vector3:
	return Vector3(p.x * K, -p.y * K, z)


static func plane(p: Vector2) -> Vector2:
	## 2D pixel point -> 3D-plane coordinates (metres, y up)
	return Vector2(p.x * K, -p.y * K)


static func plane_poly(pts: PackedVector2Array) -> PackedVector2Array:
	var out := PackedVector2Array()
	out.resize(pts.size())
	for i in pts.size():
		out[i] = Vector2(pts[i].x * K, -pts[i].y * K)
	return out


static func xform(pos: Vector2, rot: float, z := 0.0) -> Transform3D:
	return Transform3D(Basis(Vector3.BACK, -rot), to3(pos, z))


static func high_quality() -> bool:
	return str(App.settings.get("quality", "high")) != "low"


# ------------------------------------------------------------------ materials

static func material(key: String) -> Material:
	if not _mats.has(key):
		_mats[key] = _new_material(key)
		_configure(key, _mats[key])
	return _mats[key]


static func refresh() -> void:
	## called by App before style_changed is emitted
	for key in _mats:
		_configure(key, _mats[key])
	for key in _meshes:
		_configure_mesh(key, _meshes[key])


static func _new_material(key: String) -> Material:
	if key.begins_with("rock") or key.begins_with("layer"):
		var m := ShaderMaterial.new()
		m.shader = ROCK_SHADER
		return m
	if key == "backdrop":
		var m := ShaderMaterial.new()
		m.shader = BACKDROP_SHADER
		return m
	return StandardMaterial3D.new()


static func _configure(key: String, m: Material) -> void:
	if key == "rock":
		_rock_params(m, App.style().get("rock", {}))
	elif key.begins_with("layer"):
		# layer<i>: rock params with the layer's overrides on top
		var layers: Array = App.style().get("layers", [])
		var i := int(key.trim_prefix("layer"))
		var d: Dictionary = App.style().get("rock", {}).duplicate()
		if i < layers.size():
			d.merge(layers[i], true)
		_rock_params(m, d)
	elif key == "backdrop":
		var b: Dictionary = App.style().get("backdrop", {})
		m.set_shader_parameter("top", App.col("backdrop.top", Color.BLACK))
		m.set_shader_parameter("bottom", App.col("backdrop.bottom", Color.BLACK))
		m.set_shader_parameter("cloud_color", App.col("backdrop.cloud_color", Color.WHITE))
		m.set_shader_parameter("clouds", float(b.get("clouds", 0.0)))
		m.set_shader_parameter("stars", float(b.get("stars", 0.0)))
		m.set_shader_parameter("energy", float(b.get("energy", 1.0)))
	elif key.begins_with("ship") or key.begins_with("hull"):
		# ship<slot>: the built-in hull; hull<slot>: a model's body (ship.models), which may glow less
		# so its shape and shading read
		var c := App.ship_color(int(key.substr(4)))
		_std(m, c, App.num("ship.metallic", 0.3), App.num("ship.roughness", 0.4))
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = App.num("ship.emission", 0.2)
		if key.begins_with("hull"):
			m.emission_energy_multiplier = App.num("ship.model_emission", m.emission_energy_multiplier)
		m.rim_enabled = App.num("ship.rim", 0.0) > 0.0
		m.rim = App.num("ship.rim", 0.0)
		m.rim_tint = 0.6
	elif key == "canopy":
		_glow(m, App.col("ship.canopy", Color(0.6, 0.9, 1.0)), App.num("ship.canopy_emission", 2.0))
	elif key == "trim_dark":
		_std(m, App.col("ship.trim", Color(0.1, 0.1, 0.12)), 0.6, 0.5)
	elif key == "flame":
		_particle(m, App.col("flame", Color.ORANGE), App.num("fx.flame_emission", 4.0), true)
	elif key == "spark":
		_particle(m, Color.WHITE, App.num("fx.spark_emission", 4.0), true)
	elif key == "smoke":
		_particle(m, Color.WHITE, 0.0, false)
	elif key == "dust":
		_particle(m, App.col("dust.color", Color.WHITE), App.num("dust.emission", 1.0), App.style().get("dust", {}).get("additive", true))
	elif key == "bullet":
		_glow(m, App.col("bullet", Color.WHITE), App.num("fx.proj_emission", 4.0))
	elif key == "missile":
		_std(m, App.col("missile", Color.ORANGE_RED), 0.4, 0.35)
		m.emission_enabled = true
		m.emission = App.col("missile", Color.ORANGE_RED)
		m.emission_energy_multiplier = 0.4
	elif key == "missile_hot":
		_glow(m, App.col("missile", Color.ORANGE_RED).lightened(0.4), App.num("fx.proj_emission", 4.0) * 1.5)
	elif key == "trail":
		_particle(m, App.col("fx.trail", App.col("fx.smoke", Color(0.8, 0.8, 0.8, 0.6))), 0.0, false)
	elif key == "crate_strap":
		_std(m, App.col("ship.trim", Color(0.1, 0.1, 0.12)), 0.5, 0.5)
	elif key.begins_with("crate_"):
		var c := kind_color(key.trim_prefix("crate_"))
		_std(m, c.darkened(0.3), App.num("pad.metallic", 0.3), App.num("pad.roughness", 0.5))
		m.emission_enabled = true
		m.emission = c
		m.emission_energy_multiplier = 0.3
	elif key.begins_with("beam_"):
		# soft column of light above a pad: additive, fades upward (texture alpha)
		var k := key.trim_prefix("beam_")
		var c := App.ship_color(int(k.trim_prefix("home"))) if k.begins_with("home") else kind_color(k)
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.disable_receive_shadows = true
		m.albedo_texture = _fade_up()
		m.albedo_color = Color(c, App.num("pad.beam", 0.35))
	elif key.begins_with("shield"):
		var c := App.ship_color(int(key.trim_prefix("shield")))
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.cull_mode = BaseMaterial3D.CULL_BACK
		m.disable_receive_shadows = true
		m.albedo_color = Color(c.lightened(0.3), 0.22)
	elif key.begins_with("laser"):
		# laser beam + charge glow (arsenal.gd): additive, over-bright in the shooter's colour
		var c := App.ship_color(int(key.trim_prefix("laser")))
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.disable_receive_shadows = true
		var e := App.num("fx.laser_emission", 4.0)
		var w := c.lightened(0.5)
		m.albedo_color = Color(w.r * e, w.g * e, w.b * e, 0.9)
	elif key == "mine" or key == "bomb":
		_std(m, App.col("fx." + key, kind_color(key + ("s" if key == "mine" else ""))), 0.5, 0.4)
		m.emission_enabled = true
		m.emission = App.col("fx." + key, kind_color(key + ("s" if key == "mine" else "")))
		m.emission_energy_multiplier = 0.25
	elif key == "chute":
		_std(m, kind_color("parachute"), 0.0, 0.8)
		m.cull_mode = BaseMaterial3D.CULL_DISABLED
		m.emission_enabled = true
		m.emission = kind_color("parachute")
		m.emission_energy_multiplier = 0.35
	elif key == "debris":
		_std(m, App.col("fx.debris_color", Color(0.3, 0.3, 0.3)), App.num("fx.debris_metallic", 0.2), App.num("fx.debris_roughness", 0.6))
		var e := App.num("fx.debris_emission", 0.0)
		m.emission_enabled = e > 0.0
		m.emission = App.col("fx.debris_glow", App.col("fx.debris_color"))
		m.emission_energy_multiplier = e
	elif key == "pad":
		_std(m, App.col("pad.color", Color(0.5, 0.5, 0.55)), App.num("pad.metallic", 0.5), App.num("pad.roughness", 0.4))
	elif key == "pad_neutral":
		_glow(m, App.col("pad.neutral", Color(1.0, 0.8, 0.1)), App.num("pad.emission", 2.0))
	elif key == "pad_ammo" or key == "pad_missiles":
		_glow(m, App.col("pad." + key.trim_prefix("pad_"), Color.ORANGE), App.num("pad.emission", 2.0))
	elif key.begins_with("pad_home"):
		_glow(m, App.ship_color(int(key.trim_prefix("pad_home"))), App.num("pad.emission", 2.0))
	elif key == "trim":
		_glow(m, App.col("trim.color", Color.WHITE), App.num("trim.emission", 0.0))
		m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL if App.num("trim.emission", 0.0) <= 0.0 else BaseMaterial3D.SHADING_MODE_UNSHADED
		m.roughness = App.num("trim.roughness", 0.5)
		m.metallic = App.num("trim.metallic", 0.0)


static func _rock_params(m: ShaderMaterial, d: Dictionary) -> void:
	var c := func(k: String, fb: String) -> Color: return Color.from_string(str(d.get(k, fb)), Color.MAGENTA)
	m.set_shader_parameter("cap", c.call("cap", "#808080"))
	m.set_shader_parameter("cap_b", c.call("cap_b", d.get("cap", "#606060")))
	m.set_shader_parameter("wall", c.call("wall", d.get("cap", "#808080")))
	m.set_shader_parameter("wall_b", c.call("wall_b", d.get("wall", "#606060")))
	m.set_shader_parameter("noise_scale", float(d.get("noise_scale", 3.0)))
	m.set_shader_parameter("bump", float(d.get("bump", 0.4)))
	m.set_shader_parameter("rough", float(d.get("roughness", 0.85)))
	m.set_shader_parameter("metal", float(d.get("metallic", 0.0)))
	m.set_shader_parameter("strata", float(d.get("strata", 0.0)))
	m.set_shader_parameter("grid", float(d.get("grid", 0.0)))
	m.set_shader_parameter("grid_size", float(d.get("grid_size", 0.25)))
	m.set_shader_parameter("grid_width", float(d.get("grid_width", 0.035)))
	m.set_shader_parameter("grid_color", c.call("grid_color", "#ffffff"))
	m.set_shader_parameter("grid_emission", float(d.get("grid_emission", 0.0)))
	m.set_shader_parameter("rim", float(d.get("rim", 0.0)))
	m.set_shader_parameter("rim_color", c.call("rim_color", "#ffffff"))
	m.set_shader_parameter("emission", float(d.get("emission", 0.0)))
	m.set_shader_parameter("depth_fade", float(d.get("depth_fade", 0.0)))
	m.set_shader_parameter("fade_color", c.call("fade_color", "#000000"))
	m.set_shader_parameter("veins", float(d.get("veins", 0.0)))
	m.set_shader_parameter("vein_color", c.call("vein_color", "#66ffe6"))
	m.set_shader_parameter("vein_scale", float(d.get("vein_scale", 1.5)))
	m.set_shader_parameter("vein_width", float(d.get("vein_width", 0.06)))
	m.set_shader_parameter("vein_emission", float(d.get("vein_emission", 1.0)))
	m.set_shader_parameter("moss", float(d.get("moss", 0.0)))
	m.set_shader_parameter("moss_color", c.call("moss_color", "#336655"))
	m.set_shader_parameter("moss_emission", float(d.get("moss_emission", 0.0)))
	m.set_shader_parameter("under", float(d.get("under", 0.0)))
	m.set_shader_parameter("under_color", c.call("under_color", "#000000"))


static func _std(m: StandardMaterial3D, c: Color, metallic: float, roughness: float) -> void:
	m.albedo_color = c
	m.metallic = metallic
	m.roughness = roughness
	m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL


static func _glow(m: StandardMaterial3D, c: Color, energy: float) -> void:
	m.albedo_color = c
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.emission_enabled = false
	# unshaded + HDR colour: brightness above 1.0 is what the glow pass blooms
	m.albedo_color = Color(c.r * maxf(energy, 1.0), c.g * maxf(energy, 1.0), c.b * maxf(energy, 1.0), c.a)


static func _particle(m: StandardMaterial3D, c: Color, energy: float, additive: bool) -> void:
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.vertex_color_use_as_albedo = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if additive else BaseMaterial3D.BLEND_MODE_MIX
	var e := maxf(energy, 1.0)
	m.albedo_color = Color(c.r * e, c.g * e, c.b * e, c.a)
	m.albedo_texture = _soft_dot()
	m.disable_receive_shadows = true


static var _dot: GradientTexture2D

static func _soft_dot() -> Texture2D:
	if _dot == null:
		var g := Gradient.new()
		g.offsets = PackedFloat32Array([0.0, 0.35, 1.0])
		g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.6), Color(1, 1, 1, 0)])
		_dot = GradientTexture2D.new()
		_dot.gradient = g
		_dot.fill = GradientTexture2D.FILL_RADIAL
		_dot.fill_from = Vector2(0.5, 0.5)
		_dot.fill_to = Vector2(1.0, 0.5)
		_dot.width = 64
		_dot.height = 64
	return _dot


# ------------------------------------------------------------------ pickups: icons, colours, crates

const KIND_DEFAULTS := {
	"fuel": Color(1.0, 0.8, 0.1), "ammo": Color(1.0, 0.8, 0.3), "missiles": Color(1.0, 0.3, 0.3),
	"parachute": Color(0.45, 0.7, 1.0), "shield": Color(0.4, 1.0, 0.9),
	# special weapons + mystery crate and its silly effects (arsenal.gd); styles override via pad.<kind>
	"mines": Color(1.0, 0.45, 0.2), "spread": Color(1.0, 0.9, 0.35), "laser": Color(1.0, 0.35, 0.85),
	"bomb": Color(0.55, 1.0, 0.35), "mystery": Color(0.75, 0.5, 1.0),
	"reverse": Color(1.0, 0.55, 0.15), "heavy": Color(0.6, 0.6, 0.7), "floaty": Color(0.6, 0.85, 1.0),
	"sputter": Color(0.85, 0.75, 0.45),
}


static var _icons := {}

static func icon(kind: String) -> Texture2D:
	## white silhouette (icons/*.svg, imported by the engine); tint with modulate.
	## Served as an ImageTexture: an imported texture drawn only by a HUD canvas inside a cell
	## SubViewport (never by the 3D scene) came out as a solid white square.
	if not _icons.has(kind):
		var path := "res://icons/%s.svg" % kind
		var t: Texture2D = load(path) if ResourceLoader.exists(path) else null
		_icons[kind] = ImageTexture.create_from_image(t.get_image()) if t else null
	return _icons[kind]


static func kind_color(kind: String, home := -1) -> Color:
	## colour of a pickup / pad kind in the current style (pad.<kind>; fuel is pad.neutral)
	if kind == "home" and home >= 0:
		return App.ship_color(home)
	if kind in ["fuel", "repair", "home"]:
		return App.col("pad.neutral", KIND_DEFAULTS["fuel"])
	return App.col("pad." + kind, KIND_DEFAULTS.get(kind, Color.WHITE))


static func icon_sprite(kind: String, width_m: float, billboard := false) -> Sprite3D:
	var sp := Sprite3D.new()
	sp.texture = icon(kind)
	if sp.texture:
		sp.pixel_size = width_m / sp.texture.get_width()
	sp.shaded = false
	sp.alpha_cut = SpriteBase3D.ALPHA_CUT_DISCARD
	sp.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	sp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if billboard:
		sp.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	return sp


static func crate(kind: String, size_m := 0.3) -> Node3D:
	## a supply crate: a box in the kind's colour, dark straps, and the kind's icon on its face
	var n := Node3D.new()
	var box := MeshInstance3D.new()
	box.mesh = mesh("crate")
	box.scale = Vector3.ONE * size_m
	box.position.y = size_m / 2.0
	box.material_override = material("crate_" + kind)
	n.add_child(box)
	for sx in [-0.42, 0.42]:
		var strap := MeshInstance3D.new()
		strap.mesh = mesh("crate")
		strap.scale = Vector3(0.1, 1.04, 1.04) * size_m
		strap.position = Vector3(sx * size_m, size_m / 2.0, 0.0)
		strap.material_override = material("crate_strap")
		n.add_child(strap)
	var face := icon_sprite(kind, size_m * 0.62)
	face.position = Vector3(0, size_m / 2.0, size_m / 2.0 + 0.004)
	n.add_child(face)
	var top := icon_sprite(kind, size_m * 0.5)
	top.rotation.x = -PI / 2
	top.position = Vector3(0, size_m + 0.004, 0)
	n.add_child(top)
	return n


static var _fade: GradientTexture2D

static func _fade_up() -> Texture2D:
	if _fade == null:
		var g := Gradient.new()
		g.offsets = PackedFloat32Array([0.0, 0.6, 1.0])
		g.colors = PackedColorArray([Color(1, 1, 1, 0), Color(1, 1, 1, 0.35), Color(1, 1, 1, 1)])
		_fade = GradientTexture2D.new()
		_fade.gradient = g
		_fade.fill_from = Vector2(0, 0)
		_fade.fill_to = Vector2(0, 1)
		_fade.width = 4
		_fade.height = 64
	return _fade


# ------------------------------------------------------------------ meshes

static func mesh(key: String) -> Mesh:
	if not _meshes.has(key):
		var m: Mesh
		match key:
			"bullet":
				m = CapsuleMesh.new()
				m.radius = 0.018; m.height = 0.16; m.radial_segments = 8; m.rings = 2
			"missile":   # body along +y (the 2D nose direction after Look.xform)
				m = CapsuleMesh.new()
				m.radius = 0.022; m.height = 0.2; m.radial_segments = 10; m.rings = 2
			"missile_fin":
				m = PrismMesh.new()
				m.size = Vector3(0.09, 0.06, 0.012)
			"beacon":
				m = SphereMesh.new()
				m.radius = 0.035; m.height = 0.07; m.radial_segments = 10; m.rings = 5
			"mine":
				m = SphereMesh.new()
				m.radius = 0.05; m.height = 0.1; m.radial_segments = 12; m.rings = 6
			"mine_spike":
				m = CylinderMesh.new()
				m.top_radius = 0.0; m.bottom_radius = 0.012; m.height = 0.035; m.radial_segments = 6; m.rings = 1
			"bomb":
				m = SphereMesh.new()
				m.radius = 0.06; m.height = 0.12; m.radial_segments = 14; m.rings = 7
			"crate":   # unit cube, scaled per use
				m = BoxMesh.new()
				m.size = Vector3.ONE
			_:
				m = BoxMesh.new()
		_meshes[key] = m
		_configure_mesh(key, m)
	return _meshes[key]


static func _configure_mesh(key: String, m: Mesh) -> void:
	match key:
		"bullet": m.material = material("bullet")
		"missile", "missile_fin": m.material = material("missile")
		"mine", "mine_spike": m.material = material("mine")
		"bomb": m.material = material("bomb")


static func particle_mesh(key: String, size: float) -> QuadMesh:
	## billboard quads for CPUParticles3D, one per material key
	var k := "%s@%.3f" % [key, size]
	if not _meshes.has(k):
		var q := QuadMesh.new()
		q.size = Vector2(size, size)
		q.material = material(key)
		_meshes[k] = q
	return _meshes[k]


static func debris_mesh() -> Mesh:
	## shape is pure style data: box | shard | sphere | sheet
	var shape := str(App.style().get("fx", {}).get("debris_shape", "box"))
	var s := App.num("fx.debris_size", 6.0) * K
	var k := "debris_%s_%.3f" % [shape, s]
	if not _meshes.has(k):
		var m: PrimitiveMesh
		match shape:
			"shard":
				m = PrismMesh.new(); m.size = Vector3(s, s * 1.6, s * 0.6)
			"sphere":
				m = SphereMesh.new(); m.radius = s * 0.5; m.height = s; m.radial_segments = 8; m.rings = 4
			"sheet":
				m = BoxMesh.new(); m.size = Vector3(s * 1.4, s, s * 0.08)
			_:
				m = BoxMesh.new(); m.size = Vector3(s, s, s)
		m.material = material("debris")
		_meshes[k] = m
	return _meshes[k]


# ------------------------------------------------------------------ environment

static func cam_distance() -> float:
	return App.num("camera.distance", 9.0)


static func configure_environment(env: Environment, attrs: CameraAttributesPractical, dist := -1.0) -> void:
	## fog and depth-of-field distances in the style are metres *behind the gameplay plane*;
	## `dist` is the camera's distance to that plane
	if dist < 0.0:
		dist = cam_distance()
	var e: Dictionary = App.style().get("env", {})
	var hq := high_quality()
	env.background_mode = Environment.BG_COLOR
	env.background_color = App.col("env.background", Color.BLACK)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = App.col("env.ambient", Color(0.2, 0.2, 0.25))
	env.ambient_light_energy = float(e.get("ambient_energy", 0.5))
	match str(e.get("tonemap", "aces")):
		"agx": env.tonemap_mode = Environment.TONE_MAPPER_AGX
		"filmic": env.tonemap_mode = Environment.TONE_MAPPER_FILMIC
		"linear": env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
		_: env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = float(e.get("exposure", 1.0))
	env.tonemap_white = float(e.get("white", 6.0))

	var g: Dictionary = e.get("glow", {})
	env.glow_enabled = float(g.get("intensity", 0.0)) > 0.0
	env.glow_intensity = float(g.get("intensity", 0.8))
	env.glow_strength = float(g.get("strength", 1.0))
	env.glow_bloom = float(g.get("bloom", 0.0))
	env.glow_hdr_threshold = float(g.get("threshold", 1.0))
	env.glow_blend_mode = Environment.GLOW_BLEND_MODE_SCREEN if g.get("screen", false) else Environment.GLOW_BLEND_MODE_SOFTLIGHT
	if g.get("additive", false):
		env.glow_blend_mode = Environment.GLOW_BLEND_MODE_ADDITIVE
	for i in 7:
		env.set_glow_level(i, 1.0 if i in g.get("levels", [1, 2, 3, 4]) else 0.0)

	var f: Dictionary = e.get("fog", {})
	env.fog_enabled = f.has("color")
	env.fog_mode = Environment.FOG_MODE_DEPTH
	env.fog_light_color = App.col("env.fog.color", Color.BLACK)
	env.fog_light_energy = float(f.get("energy", 1.0))
	env.fog_density = float(f.get("density", 1.0))
	env.fog_depth_begin = dist + float(f.get("begin", 1.0))
	env.fog_depth_end = dist + float(f.get("end", 10.0))
	env.fog_depth_curve = float(f.get("curve", 1.0))
	env.fog_sky_affect = 0.0

	var v: Dictionary = e.get("volumetric", {})
	env.volumetric_fog_enabled = hq and float(v.get("density", 0.0)) > 0.0
	env.volumetric_fog_density = float(v.get("density", 0.0))
	env.volumetric_fog_albedo = Color.from_string(str(v.get("albedo", "#ffffff")), Color.WHITE)
	env.volumetric_fog_emission = Color.from_string(str(v.get("emission", "#000000")), Color.BLACK)
	env.volumetric_fog_emission_energy = float(v.get("emission_energy", 1.0))
	env.volumetric_fog_anisotropy = float(v.get("anisotropy", 0.2))
	env.volumetric_fog_length = dist + float(v.get("length", 10.0))
	env.volumetric_fog_detail_spread = 2.0
	env.volumetric_fog_ambient_inject = float(v.get("ambient_inject", 0.0))
	env.volumetric_fog_temporal_reprojection_enabled = true

	var ao: Dictionary = e.get("ssao", {})
	env.ssao_enabled = hq and float(ao.get("intensity", 0.0)) > 0.0
	env.ssao_radius = float(ao.get("radius", 0.6))
	env.ssao_intensity = float(ao.get("intensity", 1.0))
	env.ssao_power = float(ao.get("power", 1.5))
	env.ssao_light_affect = float(ao.get("light_affect", 0.0))

	var il: Dictionary = e.get("ssil", {})
	env.ssil_enabled = hq and float(il.get("intensity", 0.0)) > 0.0
	env.ssil_intensity = float(il.get("intensity", 1.0))
	env.ssil_radius = float(il.get("radius", 2.0))

	var adj: Dictionary = e.get("adjust", {})
	env.adjustment_enabled = not adj.is_empty()
	env.adjustment_brightness = float(adj.get("brightness", 1.0))
	env.adjustment_contrast = float(adj.get("contrast", 1.0))
	env.adjustment_saturation = float(adj.get("saturation", 1.0))

	var cam: Dictionary = App.style().get("camera", {})
	attrs.dof_blur_far_enabled = hq and cam.has("dof_far")
	attrs.dof_blur_far_distance = dist + float(cam.get("dof_far", 2.0))
	attrs.dof_blur_far_transition = float(cam.get("dof_far_transition", 4.0))
	attrs.dof_blur_near_enabled = hq and cam.has("dof_near")
	attrs.dof_blur_near_distance = dist + float(cam.get("dof_near", -3.0))
	attrs.dof_blur_near_transition = float(cam.get("dof_near_transition", 1.0))
	attrs.dof_blur_amount = float(cam.get("dof_amount", 0.08))
	attrs.auto_exposure_enabled = false


static func configure_key_light(l: DirectionalLight3D) -> void:
	var d: Dictionary = App.style().get("key_light", {})
	var ang: Array = d.get("angles", [-45.0, 30.0])   # [pitch, yaw] degrees
	l.rotation_degrees = Vector3(float(ang[0]), float(ang[1]), 0.0)
	l.light_color = App.col("key_light.color", Color.WHITE)
	l.light_energy = float(d.get("energy", 1.0))
	l.light_volumetric_fog_energy = float(d.get("fog", 1.0))
	l.shadow_enabled = d.get("shadow", true)
	l.shadow_blur = float(d.get("shadow_blur", 1.0))
	l.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	l.directional_shadow_max_distance = 30.0
	l.shadow_bias = 0.03
	l.shadow_normal_bias = 1.0
	l.light_angular_distance = float(d.get("softness", 0.0))
	l.visible = l.light_energy > 0.0
