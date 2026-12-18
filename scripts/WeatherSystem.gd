extends Node
## WeatherSystem.gd — динамическая погода AAA-класса: Ясно → Облачно → Ливень →
## Туманное утро (клавиша P). Во время дождя шейдерный wetness снижает Roughness
## до0.12 и темнит альбедо скал/земли/коры/металла/шерсти — всё блестит как в жизни.
##3D-потоки ливня, брызги над водой, капли/запотевание на линзе оптики и пар изо рта
## при t < 10 °C утром и вечером (охотник и все звери).

signal weather_changed(state: int, name: String)
signal temperature_changed(celsius: float)

const L_WORLD := 1
const RAIN_STATE := 2

const WEATHER_NAMES := ["Ясно", "Облачно", "Ливень", "Туманное утро"]

var world: Node = null
var controller: Node = null
var camera: Camera3D = null
var hud: Node = null

var state := 0
var wetness := 0.0
var temperature := 18.0
var rain_node: GPUParticles3D = null
var breath_player: GPUParticles3D = null
var _breath_t := 0.0
var _auto_t := 0.0
var _mat_backup: Dictionary = {}
var _wet_mats: Array = []
var _splash_ring_t := 0.0


func setup(w: Node, ctrl: Node, cam: Camera3D, hud_ref: Node = null) -> void:
	world = w
	controller = ctrl
	camera = cam
	hud = hud_ref
	_collect_wet_materials()
	_build_rain()
	_build_player_breath()
	set_state(state, true)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_P:
			set_state((state + 1) % WEATHER_NAMES.size())


func set_state(next: int, instant: bool = false) -> void:
	state = clampi(next, 0, WEATHER_NAMES.size() - 1)
	if world != null and "weather_state" in world:
		world.weather_state = state
	weather_changed.emit(state, WEATHER_NAMES[state])
	if hud != null and hud.has_method("notify"):
		hud.notify("Погода: " + WEATHER_NAMES[state])
	if instant:
		wetness = 1.0 if state == RAIN_STATE else 0.0
		_sync_wetness()
		if rain_node != null:
			rain_node.emitting = state == RAIN_STATE
			rain_node.amount = 900


func _process(delta: float) -> void:
	# плавное намокание/высыхание
	var target := 1.0 if state == RAIN_STATE else (0.18 if state == 3 else 0.0)
	if state == 1:
		target = 0.08
	wetness = lerpf(wetness, target, 1.0 - exp(-0.55 * delta))
	_sync_wetness()
	# температура: холодно ночью/утром, тепло днём; в туманное утро — минус
	var hour := 12.0
	if world != null and "day_time" in world:
		hour = float(world.day_time) * 24.0
	var base := 20.0 - absf(hour - 14.0) * 1.35
	if state == 3:
		base -= 8.0
	if state == RAIN_STATE:
		base -= 4.0
	temperature = lerpf(temperature, base, 1.0 - exp(-0.35 * delta))
	# авто-смена погоды раз в ~3.5 минуты (если игрок не жмёт P сам)
	_auto_t += delta
	if _auto_t > 210.0:
		_auto_t = 0.0
		var roll := randf()
		var nxt := 0
		if roll < 0.34:
			nxt = 0
		elif roll < 0.62:
			nxt = 1
		elif roll < 0.85:
			nxt = RAIN_STATE
		else:
			nxt = 3
		if nxt != state:
			set_state(nxt)
	_update_rain_follow(delta)
	_update_breath(delta)
	_update_water_splash(delta)


# ================================================================= намокание
func _collect_wet_materials() -> void:
	if world == null:
		return
	_wet_mats.clear()
	_mat_backup.clear()
	_walk(world)
	# винтовка
	if controller != null:
		var wpn: Node = controller.get("weapon")
		if wpn != null:
			_walk(wpn)


func _walk(n: Node) -> void:
	if n is MeshInstance3D:
		var mi := n as MeshInstance3D
		var m := mi.get_surface_override_material(0)
		if m == null and mi.mesh != null and mi.mesh.get_surface_count() > 0:
			m = mi.mesh.surface_get_material(0)
		_register_mat(m)
		for si in range(1, mi.get_surface_override_material_count()):
			_register_mat(mi.get_surface_override_material(si))
	for c in n.get_children():
		_walk(c)


func _register_mat(m: Material) -> void:
	if m == null:
		return
	var key := m.get_instance_id()
	if _mat_backup.has(key):
		return
	if m is StandardMaterial3D:
		var sm := m as StandardMaterial3D
		_mat_backup[key] = {
			"mat": sm,
			"rough": sm.roughness,
			"albedo": sm.albedo_color,
			"spec": sm.specular,
		}
		_wet_mats.append(sm)
	elif m is ShaderMaterial:
		var shm := m as ShaderMaterial
		_mat_backup[key] = {"mat": shm}
		_wet_mats.append(shm)


func _sync_wetness() -> void:
	if world != null and "terrain_mat" in world and world.terrain_mat != null:
		world.terrain_mat.set_shader_parameter("wetness", wetness)
	if world != null and "water_mat" in world and world.water_mat != null:
		world.water_mat.set_shader_parameter("rain_amount", wetness)
	for key in _mat_backup:
		var entry: Dictionary = _mat_backup[key]
		var mat: Material = entry["mat"]
		if mat is StandardMaterial3D:
			var sm := mat as StandardMaterial3D
			var base_rough: float = entry["rough"]
			var base_col: Color = entry["albedo"]
			sm.roughness = lerpf(base_rough, 0.12, wetness)
			sm.albedo_color = base_col.darkened(0.28 * wetness)
			sm.specular = lerpf(0.5, 1.0, wetness)
		elif mat is ShaderMaterial:
			var shm := mat as ShaderMaterial
			shm.set_shader_parameter("wetness", wetness)


# ================================================================= ливень
func _build_rain() -> void:
	rain_node = GPUParticles3D.new()
	rain_node.name = "Rain"
	rain_node.amount = 900
	rain_node.lifetime = 1.15
	rain_node.local_coords = false
	rain_node.visibility_aabb = AABB(Vector3(-40, -10, -40), Vector3(80, 50, 80))
	rain_node.emitting = false
	rain_node.preprocess = 1.0
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_BOX
	pm.emission_box_extents = Vector3(36.0, 24.0, 36.0)
	pm.direction = Vector3(0.12, -1.0, 0.05)
	pm.spread = 4.0
	pm.initial_velocity_min = 16.0
	pm.initial_velocity_max = 24.0
	pm.gravity = Vector3(0.0, -6.5, 0.0)
	pm.scale_min = 0.55
	pm.scale_max = 1.15
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.7, 1.0])
	grad.colors = PackedColorArray([
		Color(0.75, 0.84, 0.95, 0.0),
		Color(0.78, 0.87, 0.98, 0.55),
		Color(0.82, 0.90, 1.0, 0.0),
	])
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	rain_node.process_material = pm
	# капля — тонкий вертикальный штрих из SurfaceTool (без примитивов)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0.0, 0.0))
	st.add_vertex(Vector3(-0.006, 0.14, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1.0, 0.0))
	st.add_vertex(Vector3(0.006, 0.14, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1.0, 1.0))
	st.add_vertex(Vector3(0.006, -0.14, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0.0, 1.0))
	st.add_vertex(Vector3(-0.006, -0.14, 0.0))
	st.index()
	var streak := st.commit()
	var sm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix;
uniform vec4 tint : source_color = vec4(0.72, 0.82, 0.95, 0.55);
void fragment() {
	float edge = 1.0 - abs(UV.x - 0.5) * 2.0;
	ALBEDO = tint.rgb;
	ALPHA = tint.a * (0.35 + 0.65 * edge);
}
"""
	sm.shader = sh
	streak.surface_set_material(0, sm)
	rain_node.draw_pass_1 = streak
	add_child(rain_node)


func _update_rain_follow(_delta: float) -> void:
	if rain_node == null or camera == null:
		return
	if state == RAIN_STATE:
		rain_node.emitting = true
		var cp: Vector3 = camera.global_position
		rain_node.global_position = Vector3(cp.x, cp.y + 14.0, cp.z)
	else:
		rain_node.emitting = false


func _update_water_splash(delta: float) -> void:
	if world == null or not (state == RAIN_STATE):
		return
	_splash_ring_t -= delta
	if _splash_ring_t > 0.0:
		return
	_splash_ring_t = 0.22
	# брызги-кольца там, где идёт дождь по воде, рядом с игроком
	if camera == null:
		return
	var from := Vector3(
			camera.global_position.x + randf_range(-14.0, 14.0),
			50.0,
			camera.global_position.z + randf_range(-14.0, 14.0))
	var to := from - Vector3(0.0, 100.0, 0.0)
	var q := PhysicsRayQueryParameters3D.create(from, to, L_WORLD)
	var hit: Dictionary = camera.get_world_3d().direct_space_state.intersect_ray(q)
	if hit.is_empty():
		return
	var water_y: float = -1.2
	if world != null and "WATER_LEVEL" in world:
		water_y = float(world.WATER_LEVEL)
	if absf(float(hit.position.y) - water_y) > 0.45:
		return
	_spawn_splash(hit.position)


func _spawn_splash(pos: Vector3) -> void:
	var p := GPUParticles3D.new()
	p.one_shot = true
	p.amount = 10
	p.lifetime = 0.55
	p.local_coords = false
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.06
	pm.direction = Vector3.UP
	pm.spread = 85.0
	pm.initial_velocity_min = 0.7
	pm.initial_velocity_max = 1.7
	pm.gravity = Vector3(0.0, -7.5, 0.0)
	pm.scale_min = 0.35
	pm.scale_max = 0.9
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.45, 1.0])
	grad.colors = PackedColorArray([
		Color(0.85, 0.92, 1.0, 0.85),
		Color(0.8, 0.9, 1.0, 0.5),
		Color(0.8, 0.9, 1.0, 0.0),
	])
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	p.process_material = pm
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in 3:
		var ang0 := TAU * float(i) / 3.0
		var ang1 := TAU * float(i + 1) / 3.0
		st.set_uv(Vector2(0.5, 0.5))
		st.add_vertex(Vector3(0.0, 0.0, 0.0))
		st.set_uv(Vector2(0.5 + cos(ang0) * 0.5, 0.5 + sin(ang0) * 0.5))
		st.add_vertex(Vector3(cos(ang0) * 0.05, 0.0, sin(ang0) * 0.05))
		st.set_uv(Vector2(0.5 + cos(ang1) * 0.5, 0.5 + sin(ang1) * 0.5))
		st.add_vertex(Vector3(cos(ang1) * 0.05, 0.0, sin(ang1) * 0.05))
	st.index()
	var quad := st.commit()
	var shm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never;
void fragment() {
	ALBEDO = vec3(0.8, 0.9, 1.0);
	ALPHA = 0.55 * (1.0 - length(UV - vec2(0.5)) * 2.0);
}
"""
	shm.shader = sh
	quad.surface_set_material(0, shm)
	p.draw_pass_1 = quad
	var root: Node = get_tree().current_scene
	if root != null:
		root.add_child(p)
		p.global_position = pos + Vector3(0.0, 0.03, 0.0)
		p.emitting = true
		var t := Timer.new()
		t.one_shot = true
		t.timeout.connect(p.queue_free)
		p.add_child(t)
		t.start(1.0)


# ================================================================= пар изо рта
func _build_player_breath() -> void:
	breath_player = GPUParticles3D.new()
	breath_player.name = "BreathVapor"
	breath_player.one_shot = false
	breath_player.amount = 14
	breath_player.lifetime = 1.15
	breath_player.emitting = false
	breath_player.local_coords = false
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.04
	pm.direction = Vector3(0.0, 0.1, -1.0)
	pm.spread = 24.0
	pm.initial_velocity_min = 0.45
	pm.initial_velocity_max = 0.95
	pm.initial_velocity_min = 0.45
	pm.gravity = Vector3(0.0, 0.35, 0.0)
	pm.scale_min = 0.5
	pm.scale_max = 1.3
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.3, 1.0])
	grad.colors = PackedColorArray([
		Color(1, 1, 1, 0.0),
		Color(0.94, 0.97, 1.0, 0.4),
		Color(0.9, 0.95, 1.0, 0.0),
	])
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	breath_player.process_material = pm
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := [
		Vector3(-0.09, -0.05, 0.0), Vector3(0.09, -0.05, 0.0), Vector3(0.09, 0.05, 0.0),
		Vector3(-0.09, -0.05, 0.0), Vector3(0.09, 0.05, 0.0), Vector3(-0.09, 0.05, 0.0),
	]
	var uvs := [
		Vector2(0, 0), Vector2(1, 0), Vector2(1, 1),
		Vector2(0, 0), Vector2(1, 1), Vector2(0, 1),
	]
	for i in 6:
		st.set_uv(uvs[i])
		st.add_vertex(pts[i])
	st.index()
	var puff := st.commit()
	var shm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;
uniform vec4 tint : source_color = vec4(0.93, 0.96, 1.0, 0.5);
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = tint.rgb;
	ALPHA = tint.a * (1.0 - smoothstep(0.2, 1.0, d));
}
"""
	shm.shader = sh
	puff.surface_set_material(0, shm)
	breath_player.draw_pass_1 = puff
	if camera != null:
		camera.add_child(breath_player)
		breath_player.position = Vector3(0.12, -0.1, -0.35)
	else:
		add_child(breath_player)


func _update_breath(delta: float) -> void:
	if breath_player == null:
		return
	# холод: утро (5-10) и вечер (18-22) + осадки; t < 10 °C
	var hour := 12.0
	if world != null and world.get("day_time") != null:
		hour = float(world.get("day_time")) * 24.0
	var cold_hours := (hour > 4.0 and hour < 10.5) or (hour > 17.5 and hour < 23.0)
	var cold := temperature < 10.0 and cold_hours
	# форсаж при задержке дыхания/спринте — пара виднее
	var hard := false
	if controller != null:
		hard = bool(controller.get("holding_breath")) or bool(controller.get("sprinting"))
	var want := cold or (temperature < 4.0)
	breath_player.emitting = want
	if not want:
		return
	_breath_t -= delta
	if _breath_t <= 0.0:
		_breath_t = 1.35 if not hard else 0.55
		breath_player.restart()
	# видимость пара растёт с холодом
	var vis := clampf((12.0 - temperature) / 10.0, 0.15, 1.0)
	breath_player.visibility_aabb = AABB(Vector3(-0.6, -0.4, -1.6), Vector3(1.2, 0.8, 2.0))
	breath_player.amount = int(8.0 + vis * 14.0)


func is_breath_visible() -> bool:
	"""Пар изо рта при t<10°C в холодные часы (п.7)."""
	var hour := 12.0
	if world != null and world.get("day_time") != null:
		hour = float(world.get("day_time")) * 24.0
	var cold_hours := (hour > 4.0 and hour < 10.5) or (hour > 17.5 and hour < 23.0)
	return temperature < 10.0 and cold_hours


func spawn_animal_breath(pos: Vector3, fwd: Vector3) -> void:
	"""Пар из ноздрей зверя (вызывается из AnimalMeshAndAI в холод)."""
	if temperature >= 10.0:
		return
	var p := GPUParticles3D.new()
	p.one_shot = true
	p.amount = 7
	p.lifetime = 1.0
	p.local_coords = false
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.05
	var dir_n := fwd.normalized()
	if dir_n.length_squared() < 0.01:
		dir_n = Vector3.FORWARD
	pm.direction = dir_n
	pm.spread = 28.0
	pm.initial_velocity_min = 0.35
	pm.initial_velocity_max = 0.8
	pm.gravity = Vector3(0.0, 0.4, 0.0)
	pm.scale_min = 0.6
	pm.scale_max = 1.6
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.35, 1.0])
	grad.colors = PackedColorArray([
		Color(1, 1, 1, 0.0),
		Color(0.95, 0.97, 1.0, 0.38),
		Color(0.92, 0.96, 1.0, 0.0),
	])
	var gt := GradientTexture1D.new()
	gt.gradient = grad
	pm.color_ramp = gt
	p.process_material = pm
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := [
		Vector3(-0.08, -0.045, 0.0), Vector3(0.08, -0.045, 0.0), Vector3(0.08, 0.045, 0.0),
		Vector3(-0.08, -0.045, 0.0), Vector3(0.08, 0.045, 0.0), Vector3(-0.08, 0.045, 0.0),
	]
	for i in 6:
		st.add_vertex(pts[i])
	st.index()
	var puff := st.commit()
	var shm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never;
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = vec3(0.94, 0.97, 1.0);
	ALPHA = 0.42 * (1.0 - smoothstep(0.15, 1.0, d));
}
"""
	shm.shader = sh
	puff.surface_set_material(0, shm)
	p.draw_pass_1 = puff
	var root: Node = get_tree().current_scene
	if root != null:
		root.add_child(p)
		p.global_position = pos
		p.emitting = true
		var t := Timer.new()
		t.one_shot = true
		t.timeout.connect(p.queue_free)
		p.add_child(t)
		t.start(1.6)
