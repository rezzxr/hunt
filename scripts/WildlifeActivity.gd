extends Node3D
## WildlifeActivity.gd — живые мелочи в воздухе: стаи лесных птиц над кронами
## (при громком выстреле с шумом срываются и разбегаются), стрекозы/мошкара
## над водой и светящиеся пылинки в солнечных лучах леса.

const WorldScript := preload("res://scripts/WorldAndNature.gd")

var world: Node = null
var camera: Camera3D = null
var _flocks: Array = []
var _birds_root: Node3D = null
var _dragonflies: GPUParticles3D = null
var _dust: GPUParticles3D = null
var _scatter_t := 0.0
var _flock_timer := 0.0
var _rng := RandomNumberGenerator.new()


func setup(w: Node, cam: Camera3D) -> void:
	world = w
	camera = cam
	_rng.seed = 0xB1A5_5749


func _ready() -> void:
	_birds_root = Node3D.new()
	_birds_root.name = "BirdFlocks"
	add_child(_birds_root)
	_build_dragonflies()
	_build_dust()
	_spawn_flock()


func _build_dragonflies() -> void:
	_dragonflies = GPUParticles3D.new()
	_dragonflies.name = "Dragonflies"
	_dragonflies.amount = 50
	_dragonflies.lifetime = 6.0
	_dragonflies.local_coords = false
	_dragonflies.visibility_aabb = AABB(Vector3(-30, -6, -30), Vector3(60, 16, 60))
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(22.0, 2.5, 22.0)
	pm.direction = Vector3.UP
	pm.spread = 180.0
	pm.initial_velocity_min = 0.35
	pm.initial_velocity_max = 1.1
	pm.gravity = Vector3(0.0, 0.15, 0.0)
	pm.scale_min = 0.4
	pm.scale_max = 1.1
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.5, 1.0])
	grad.colors = PackedColorArray([
		Color(0.35, 0.7, 0.95, 0.0),
		Color(0.55, 0.85, 1.0, 0.75),
		Color(0.4, 0.75, 1.0, 0.0),
	])
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	_dragonflies.process_material = pm
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := [
		Vector3(-0.04, -0.015, 0.0), Vector3(0.04, -0.015, 0.0), Vector3(0.04, 0.015, 0.0),
		Vector3(-0.04, -0.015, 0.0), Vector3(0.04, 0.015, 0.0), Vector3(-0.04, 0.015, 0.0),
	]
	for i in 6:
		st.add_vertex(pts[i])
	st.index()
	var quad := st.commit()
	var shm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never;
void fragment() {
	ALBEDO = vec3(0.5, 0.85, 1.0);
	ALPHA = 0.7 * (1.0 - length(UV - vec2(0.5)) * 2.0);
}
"""
	shm.shader = sh
	quad.surface_set_material(0, shm)
	_dragonflies.draw_pass_1 = quad
	add_child(_dragonflies)
	# позиция — над водой (река вдоль river_z)
	_dragonflies.global_position = Vector3(10.0, WorldScript.WATER_LEVEL + 1.2, WorldScript.river_z(10.0))


func _build_dust() -> void:
	_dust = GPUParticles3D.new()
	_dust.name = "SunDust"
	_dust.amount = 260
	_dust.lifetime = 9.0
	_dust.local_coords = false
	_dust.visibility_aabb = AABB(Vector3(-35, -8, -35), Vector3(70, 24, 70))
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(30.0, 10.0, 30.0)
	pm.direction = Vector3(0.1, 1.0, 0.05)
	pm.spread = 40.0
	pm.initial_velocity_min = 0.03
	pm.initial_velocity_max = 0.14
	pm.gravity = Vector3(0.02, 0.02, 0.01)
	pm.scale_min = 0.25
	pm.scale_max = 1.0
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.5, 1.0])
	grad.colors = PackedColorArray([
		Color(1.0, 0.95, 0.8, 0.0),
		Color(1.0, 0.93, 0.75, 0.35),
		Color(1.0, 0.9, 0.7, 0.0),
	])
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	_dust.process_material = pm
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := [
		Vector3(-0.02, -0.02, 0.0), Vector3(0.02, -0.02, 0.0), Vector3(0.02, 0.02, 0.0),
		Vector3(-0.02, -0.02, 0.0), Vector3(0.02, 0.02, 0.0), Vector3(-0.02, 0.02, 0.0),
	]
	for i in 6:
		st.add_vertex(pts[i])
	st.index()
	var quad := st.commit()
	var shm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never;
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = vec3(1.0, 0.94, 0.78);
	ALPHA = 0.32 * (1.0 - smoothstep(0.0, 1.0, d));
}
"""
	shm.shader = sh
	quad.surface_set_material(0, shm)
	_dust.draw_pass_1 = quad
	add_child(_dust)


# ================================================================= стаи птиц
func _spawn_flock() -> void:
	var flock := Node3D.new()
	flock.name = "Flock"
	var count := _rng.randi_range(7, 14)
	var center := Vector3(
			_rng.randf_range(-160.0, 160.0),
			0.0,
			_rng.randf_range(-160.0, 160.0))
	center.y = WorldScript.height_at(center.x, center.z) + _rng.randf_range(18.0, 34.0)
	var heading := _rng.randf_range(0.0, TAU)
	var birds: Array = []
	for i in count:
		var bird := _make_bird()
		var offset := Vector3(
				_rng.randf_range(-4.5, 4.5),
				_rng.randf_range(-1.6, 1.6),
				_rng.randf_range(-5.0, 5.0))
		bird.position = offset
		flock.add_child(bird)
		birds.append({"node": bird, "offset": offset})
	flock.position = center
	flock.rotation.y = heading
	_birds_root.add_child(flock)
	_flocks.append({
		"root": flock,
		"birds": birds,
		"heading": heading,
		"speed": _rng.randf_range(5.5, 9.5),
		"phase": 0.0,
		"scared": false,
		"life": _rng.randf_range(40.0, 90.0),
	})


func _make_bird() -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	# V-образные крылья:4 треугольника (тело+2 крыла),6 вершин
	var body := [
		Vector3(0.0, 0.0, -0.22), Vector3(0.0, 0.0, 0.24), Vector3(0.0, 0.04, 0.0),
	]
	_add_btri(st, body[0], body[1], body[2])
	# левое крыло
	var lw := [
		Vector3(0.0, 0.0, 0.05), Vector3(-0.55, 0.12, -0.1), Vector3(-0.05, 0.0, -0.16),
	]
	_add_btri(st, lw[0], lw[1], lw[2])
	# правое крыло
	var rw := [
		Vector3(0.0, 0.0, 0.05), Vector3(0.05, 0.0, -0.16), Vector3(0.55, 0.12, -0.1),
	]
	_add_btri(st, rw[0], rw[1], rw[2])
	st.generate_normals()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.12, 0.11, 0.1)
	mat.roughness = 0.9
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return mi


func _add_btri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	st.set_uv(Vector2(0, 0))
	st.add_vertex(a)
	st.set_uv(Vector2(1, 0))
	st.add_vertex(b)
	st.set_uv(Vector2(0.5, 1))
	st.add_vertex(c)


func scatter_birds() -> void:
	"""Выстрел: стаи срываются с крон с шумом крыльев и разбегаются."""
	_scatter_t = 2.5
	for flock in _flocks:
		flock["scared"] = true
		flock["speed"] = _rng.randf_range(14.0, 20.0)
		flock["heading"] = _rng.randf_range(0.0, TAU)
	# шум крыльев (п.36)
	var tree := get_tree()
	if tree != null and tree.current_scene != null \
			and tree.current_scene.has_method("play_animal_sound"):
		tree.current_scene.play_animal_sound("bird_wing")


func _process(delta: float) -> void:
	if camera == null:
		return
	_scatter_t = maxf(0.0, _scatter_t - delta)
	_flock_timer -= delta
	if _flock_timer <= 0.0:
		_flock_timer = _rng.randf_range(18.0, 35.0)
		if _flocks.size() < 4:
			_spawn_flock()
	# движение стай
	var to_remove: Array = []
	for i in _flocks.size():
		var flock: Dictionary = _flocks[i]
		var root: Node3D = flock["root"]
		var scared: bool = flock["scared"]
		flock["phase"] = float(flock["phase"]) + delta * (5.0 if scared else 2.2)
		var sp: float = float(flock["speed"])
		var hd: float = float(flock["heading"])
		# лёгкое виляние + при испуге — набор высоты
		hd += sin(float(flock["phase"]) * 0.35) * 0.008
		flock["heading"] = hd
		root.position += Vector3(cos(hd), 0.0, sin(hd)) * sp * delta
		if scared:
			root.position.y += 3.5 * delta
		else:
			root.position.y += sin(float(flock["phase"]) * 0.2) * 0.4 * delta
		# машущие крылья
		var flap := sin(float(flock["phase"]) * 4.0) * (0.65 if not scared else 1.0)
		for b in flock["birds"]:
			var bird: Dictionary = b
			var node: Node3D = bird["node"]
			if node != null:
				node.rotation.x = flap * 0.5
				var off: Vector3 = bird["offset"]
				node.position.y = off.y + flap * 0.08
		flock["life"] = float(flock["life"]) - delta
		# удаляем только долетевшие/старые стаи — живые птицы НЕ queue_free зверей
		if float(flock["life"]) <= 0.0 or root.position.length() > 480.0:
			to_remove.append(i)
	for i in range(to_remove.size() - 1, -1, -1):
		var idx: int = to_remove[i]
		var dead: Dictionary = _flocks[idx]
		var dead_root: Node3D = dead["root"]
		dead_root.queue_free()
		_flocks.remove_at(idx)
	# держим дымку пыли у камеры
	if _dust != null:
		var cp: Vector3 = camera.global_position
		_dust.global_position = Vector3(cp.x, cp.y + 4.0, cp.z)
	if _dragonflies != null:
		_dragonflies.emitting = true
