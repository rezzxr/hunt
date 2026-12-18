extends Node3D
## WorldStructures.gd — обжитая архитектура мира: стартовый лагерь охотника
## (палатка с колыхающейся тканью, кострище с искрами/дымом/треском, навес, стол
## с картой и фонарём, ящик патронов на E), охотничья вышка с лестницей, бревенчатый
## мост через реку, лодка у берега и деревянные указатели троп.
## Всё — SurfaceTool-геометрия без примитивов (коллизии — BoxShape/CapsuleShape).

signal ammo_refilled

const WorldScript := preload("res://scripts/WorldAndNature.gd")

var world: Node = null
var weapon: Node = null
var fire_light: OmniLight3D = null
var fire_particles: GPUParticles3D = null
var smoke_particles: GPUParticles3D = null
var lantern_light: OmniLight3D = null
var camp_pos := Vector3.ZERO
var _fire_t := 0.0
var _lantern_flicker := 0.0
var _near_box := false
var _prompt := ""


func setup(w: Node, wpn: Node) -> void:
	world = w
	weapon = wpn


func _ready() -> void:
	camp_pos = Vector3(6.0, WorldScript.height_at(6.0, -8.0), -8.0)
	_build_tent()
	_build_campfire()
	_build_lean_to()
	_build_table()
	_build_ammo_box()
	_build_tower()
	_build_bridge()
	_build_boat()
	_build_trail_signs()


# ================================================================= палатка
func _build_tent() -> void:
	var cloth := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode cull_disabled;
uniform vec4 cloth_col : source_color = vec4(0.36, 0.34, 0.22, 1.0);
uniform float wind_strength = 1.0;
uniform float wind_time = 0.0;
varying vec3 wpos;
void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	// колыхание ткани: амплитуда растёт к коньку и к краям
	float anchor = clamp(abs(VERTEX.y) * 1.4, 0.0, 1.0);
	float flut = sin(wpos.x * 3.1 + wind_time * 5.0) * cos(wpos.z * 2.4 + wind_time * 3.4);
	VERTEX.x += flut * 0.035 * wind_strength * anchor;
	VERTEX.z += flut * 0.028 * wind_strength * anchor;
}
void fragment() {
	float weave = 0.92 + 0.08 * sin(UV.x * 180.0) * sin(UV.y * 140.0);
	ALBEDO = cloth_col.rgb * weave;
	ROUGHNESS = 0.88;
	SPECULAR = 0.25;
}
"""
	cloth.shader = sh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	# двускатная палатка: два ската + задняя стенка + вход-клапан
	var w := 1.35
	var d := 1.9
	var h := 1.45
	var base := camp_pos + Vector3(-4.5, 0.0, 3.5)
	var pts: Array = []
	# левый скат (z-сторона)
	var left := [
		base + Vector3(-w, 0.0, -d), base + Vector3(-w, 0.0, d),
		base + Vector3(0.0, h, d), base + Vector3(0.0, h, -d),
	]
	_add_quad(st, left, Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
	var right := [
		base + Vector3(0.0, h, -d), base + Vector3(0.0, h, d),
		base + Vector3(w, 0.0, d), base + Vector3(w, 0.0, -d),
	]
	_add_quad(st, right, Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
	# задняя стенка (треугольник-торец)
	var back := [
		base + Vector3(-w, 0.0, d), base + Vector3(w, 0.0, d), base + Vector3(0.0, h, d),
	]
	st.set_uv(Vector2(0, 0))
	st.add_vertex(back[0])
	st.set_uv(Vector2(1, 0))
	st.add_vertex(back[1])
	st.set_uv(Vector2(0.5, 1))
	st.add_vertex(back[2])
	# передний клапан-вход (распахнут)
	var flap := [
		base + Vector3(-w, 0.0, -d), base + Vector3(-0.15, 0.0, -d - 0.55),
		base + Vector3(0.0, h, -d),
	]
	st.set_uv(Vector2(0, 0))
	st.add_vertex(flap[0])
	st.set_uv(Vector2(1, 0))
	st.add_vertex(flap[1])
	st.set_uv(Vector2(0.5, 1))
	st.add_vertex(flap[2])
	var flap2 := [
		base + Vector3(w, 0.0, -d), base + Vector3(0.15, 0.0, -d - 0.55),
		base + Vector3(0.0, h, -d),
	]
	st.set_uv(Vector2(0, 0))
	st.add_vertex(flap2[0])
	st.set_uv(Vector2(1, 0))
	st.add_vertex(flap2[1])
	st.set_uv(Vector2(0.5, 1))
	st.add_vertex(flap2[2])
	st.generate_normals()
	var tent := MeshInstance3D.new()
	tent.name = "Tent"
	tent.mesh = st.commit()
	tent.material_override = cloth
	tent.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(tent)
	if world != null and "wind_mats" in world:
		world.wind_mats.append(cloth)
	# коллизия-палатка
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(w * 2.0, h, d * 2.0)
	cs.shape = box
	cs.position = base + Vector3(0.0, h * 0.5, 0.0)
	body.add_child(cs)
	add_child(body)
	# столбы-стойки
	for sx in [-w, w]:
		var pole := _make_box_mesh(
				base + Vector3(sx, 0.0, -d) + Vector3(0.0, 0.75, 0.0),
				Vector3(0.05, 1.5, 0.05), Color(0.32, 0.24, 0.14))
		add_child(pole)


# ================================================================= кострище
func _build_campfire() -> void:
	var center := camp_pos + Vector3(0.6, 0.05, 0.4)
	# круг камней
	var stone_col := Color(0.36, 0.35, 0.33)
	for i in 10:
		var ang := TAU * float(i) / 10.0
		var r := 0.52
		var p := center + Vector3(cos(ang) * r, 0.0, sin(ang) * r)
		var rock := _make_box_mesh(p + Vector3(0.0, 0.09, 0.0),
				Vector3(0.2, 0.17, 0.16), stone_col)
		rock.rotation.y = ang + randf_range(-0.3, 0.3)
		rock.scale = Vector3(randf_range(0.8, 1.2), randf_range(0.7, 1.15), randf_range(0.8, 1.2))
		add_child(rock)
	# штабель дров — косые поленья
	for i in 5:
		var lang := TAU * float(i) / 5.0 + 0.4
		var logp := center + Vector3(cos(lang) * 0.12, 0.1 + float(i) * 0.045, sin(lang) * 0.12)
		var logm := _make_box_mesh(logp, Vector3(0.5, 0.09, 0.09), Color(0.26, 0.17, 0.09))
		logm.rotation = Vector3(randf_range(-0.2, 0.2), lang, randf_range(0.5, 0.9))
		add_child(logm)
	# огонь: ядро-пламя (GPUParticles) + искры + дым
	fire_particles = GPUParticles3D.new()
	fire_particles.name = "CampfireFlame"
	fire_particles.amount = 64
	fire_particles.lifetime = 0.85
	fire_particles.local_coords = false
	var fpm := ParticleProcessMaterial.new()
	fpm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	fpm.emission_sphere_radius = 0.14
	fpm.direction = Vector3.UP
	fpm.spread = 16.0
	fpm.initial_velocity_min = 0.55
	fpm.initial_velocity_max = 1.35
	fpm.gravity = Vector3(0.0, 1.6, 0.0)
	fpm.scale_min = 0.55
	fpm.scale_max = 1.5
	var fgrad := Gradient.new()
	fgrad.offsets = PackedFloat32Array([0.0, 0.35, 1.0])
	fgrad.colors = PackedColorArray([
		Color(1.0, 0.78, 0.25, 0.95),
		Color(1.0, 0.42, 0.08, 0.7),
		Color(0.45, 0.1, 0.02, 0.0),
	])
	var fgt := GradientTexture1D.new()
	fgt.gradient = fgrad
	fpm.color_ramp = fgt
	fire_particles.process_material = fpm
	fire_particles.draw_pass_1 = _make_flame_quad()
	add_child(fire_particles)
	fire_particles.global_position = center + Vector3(0.0, 0.2, 0.0)
	# искры, поднимающиеся вверх
	var sparks := GPUParticles3D.new()
	sparks.name = "CampfireSparks"
	sparks.amount = 36
	sparks.lifetime = 1.6
	sparks.local_coords = false
	var spm := ParticleProcessMaterial.new()
	spm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	spm.emission_sphere_radius = 0.1
	spm.direction = Vector3.UP
	spm.spread = 28.0
	spm.initial_velocity_min = 1.2
	spm.initial_velocity_max = 2.6
	spm.gravity = Vector3(0.3, 2.2, 0.1)
	spm.scale_min = 0.12
	spm.scale_max = 0.4
	var sgrad := Gradient.new()
	sgrad.offsets = PackedFloat32Array([0.0, 0.4, 1.0])
	sgrad.colors = PackedColorArray([
		Color(1.0, 0.85, 0.4, 1.0),
		Color(1.0, 0.55, 0.15, 0.8),
		Color(0.9, 0.3, 0.05, 0.0),
	])
	var sgt := GradientTexture1D.new()
	sgt.gradient = sgrad
	spm.color_ramp = sgt
	sparks.process_material = spm
	sparks.draw_pass_1 = _make_flame_quad()
	add_child(sparks)
	sparks.global_position = center + Vector3(0.0, 0.25, 0.0)
	# дым
	smoke_particles = GPUParticles3D.new()
	smoke_particles.name = "CampfireSmoke"
	smoke_particles.amount = 40
	smoke_particles.lifetime = 3.4
	smoke_particles.local_coords = false
	var mpm := ParticleProcessMaterial.new()
	mpm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	mpm.emission_sphere_radius = 0.18
	mpm.direction = Vector3(0.15, 1.0, 0.05)
	mpm.spread = 14.0
	mpm.initial_velocity_min = 0.35
	mpm.initial_velocity_max = 0.8
	mpm.gravity = Vector3(0.15, 0.55, 0.05)
	mpm.scale_min = 0.8
	mpm.scale_max = 2.4
	var mgrad := Gradient.new()
	mgrad.offsets = PackedFloat32Array([0.0, 0.4, 1.0])
	mgrad.colors = PackedColorArray([
		Color(0.5, 0.5, 0.5, 0.0),
		Color(0.45, 0.44, 0.43, 0.3),
		Color(0.4, 0.4, 0.4, 0.0),
	])
	var mgt := GradientTexture1D.new()
	mgt.gradient = mgrad
	mpm.color_ramp = mgt
	smoke_particles.process_material = mpm
	smoke_particles.draw_pass_1 = _make_flame_quad()
	add_child(smoke_particles)
	smoke_particles.global_position = center + Vector3(0.0, 0.55, 0.0)
	# тёплый свет
	fire_light = OmniLight3D.new()
	fire_light.name = "FireLight"
	fire_light.light_color = Color(1.0, 0.62, 0.28)
	fire_light.light_energy = 3.4
	fire_light.omni_range = 9.5
	fire_light.omni_attenuation = 1.6
	fire_light.shadow_enabled = false
	add_child(fire_light)
	fire_light.global_position = center + Vector3(0.0, 0.55, 0.0)


func _make_flame_quad() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := [
		Vector3(-0.12, -0.1, 0.0), Vector3(0.12, -0.1, 0.0), Vector3(0.12, 0.1, 0.0),
		Vector3(-0.12, -0.1, 0.0), Vector3(0.12, 0.1, 0.0), Vector3(-0.12, 0.1, 0.0),
	]
	var uvs := [
		Vector2(0, 0), Vector2(1, 0), Vector2(1, 1),
		Vector2(0, 0), Vector2(1, 1), Vector2(0, 1),
	]
	for i in 6:
		st.set_uv(uvs[i])
		st.add_vertex(pts[i])
	st.index()
	var m := st.commit()
	var shm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add, depth_draw_never;
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = vec3(1.0, 0.7, 0.3);
	ALPHA = (1.0 - smoothstep(0.1, 1.0, d)) * 0.85;
}
"""
	shm.shader = sh
	m.surface_set_material(0, shm)
	return m


# ================================================================= навес/стол/ящик
func _build_lean_to() -> void:
	var base := camp_pos + Vector3(4.2, 0.0, 2.8)
	var wood := Color(0.3, 0.22, 0.12)
	# наклонная крыша-навес
	var roof := _make_box_mesh(base + Vector3(0.0, 1.15, 0.0),
			Vector3(2.4, 0.08, 1.8), Color(0.36, 0.3, 0.18))
	roof.rotation.x = -0.35
	add_child(roof)
	for sx in [-1.1, 1.1]:
		for sz in [-0.8, 0.8]:
			add_child(_make_box_mesh(base + Vector3(sx, 0.55, sz),
					Vector3(0.09, 1.1, 0.09), wood))
	# стойки-опоры сзади выше
	add_child(_make_box_mesh(base + Vector3(-1.1, 0.7, 0.85), Vector3(0.09, 1.4, 0.09), wood))
	add_child(_make_box_mesh(base + Vector3(1.1, 0.7, 0.85), Vector3(0.09, 1.4, 0.09), wood))


func _build_table() -> void:
	var base := camp_pos + Vector3(1.8, 0.0, -2.6)
	var wood := Color(0.34, 0.25, 0.14)
	add_child(_make_box_mesh(base + Vector3(0.0, 0.78, 0.0), Vector3(1.5, 0.07, 0.9), wood))
	for sx in [-0.65, 0.65]:
		for sz in [-0.35, 0.35]:
			add_child(_make_box_mesh(base + Vector3(sx, 0.38, sz),
					Vector3(0.08, 0.76, 0.08), wood))
	# разложенная карта на столе
	var mapm := _make_box_mesh(base + Vector3(-0.2, 0.83, 0.05),
			Vector3(0.7, 0.012, 0.5), Color(0.82, 0.76, 0.58))
	mapm.rotation.y = 0.25
	add_child(mapm)
	# фонарь с тёплым огоньком
	var lant := _make_box_mesh(base + Vector3(0.5, 0.9, -0.15),
			Vector3(0.14, 0.22, 0.14), Color(0.25, 0.26, 0.24))
	add_child(lant)
	var glow := _make_box_mesh(base + Vector3(0.5, 0.9, -0.15),
			Vector3(0.09, 0.12, 0.09), Color(1.0, 0.75, 0.35))
	add_child(glow)
	lantern_light = OmniLight3D.new()
	lantern_light.light_color = Color(1.0, 0.78, 0.4)
	lantern_light.light_energy = 1.6
	lantern_light.omni_range = 5.0
	lantern_light.shadow_enabled = false
	add_child(lantern_light)
	lantern_light.global_position = base + Vector3(0.5, 1.0, -0.15)


func _build_ammo_box() -> void:
	var base := camp_pos + Vector3(-1.6, 0.0, -2.2)
	add_child(_make_box_mesh(base + Vector3(0.0, 0.22, 0.0),
			Vector3(0.55, 0.44, 0.4), Color(0.33, 0.28, 0.16)))
	# крышка-ящик с металлической полосой
	var lid := _make_box_mesh(base + Vector3(0.0, 0.46, 0.0),
			Vector3(0.58, 0.05, 0.43), Color(0.4, 0.34, 0.2))
	add_child(lid)
	add_child(_make_box_mesh(base + Vector3(0.0, 0.47, 0.0),
			Vector3(0.59, 0.02, 0.08), Color(0.45, 0.42, 0.3)))
	# патроны-гильзы на крышке
	for i in 4:
		add_child(_make_box_mesh(base + Vector3(-0.15 + float(i) * 0.1, 0.52, 0.05),
				Vector3(0.03, 0.1, 0.03), Color(0.84, 0.62, 0.28)))


# ================================================================= вышка
func _build_tower() -> void:
	var base := WorldScript.height_at(-38.0, 26.0)
	var origin := Vector3(-38.0, base, 26.0)
	var wood := Color(0.3, 0.22, 0.12)
	#4 ноги
	for sx in [-1.4, 1.4]:
		for sz in [-1.4, 1.4]:
			add_child(_make_box_mesh(origin + Vector3(sx, 2.6, sz),
					Vector3(0.16, 5.2, 0.16), wood))
	# настил на4.6м
	add_child(_make_box_mesh(origin + Vector3(0.0, 4.6, 0.0),
			Vector3(3.2, 0.14, 3.2), Color(0.38, 0.3, 0.17)))
	# перила
	for sx in [-1.5, 1.5]:
		add_child(_make_box_mesh(origin + Vector3(sx, 5.15, 0.0),
				Vector3(0.08, 0.9, 3.1), wood))
		add_child(_make_box_mesh(origin + Vector3(0.0, 5.55, sx),
				Vector3(3.1, 0.08, 0.08), wood))
	for sz in [-1.5, 1.5]:
		add_child(_make_box_mesh(origin + Vector3(0.0, 5.15, sz),
				Vector3(3.1, 0.9, 0.08), wood))
	# крыша
	var roof := _make_box_mesh(origin + Vector3(0.0, 6.4, 0.0),
			Vector3(3.6, 0.1, 3.6), Color(0.32, 0.26, 0.15))
	roof.rotation.x = 0.12
	add_child(roof)
	for sx in [-1.4, 1.4]:
		for sz in [-1.4, 1.4]:
			add_child(_make_box_mesh(origin + Vector3(sx, 5.6, sz),
					Vector3(0.1, 1.6, 0.1), wood))
	# лестница-стремянка
	for i in 14:
		var t := float(i) / 13.0
		var lp := origin + Vector3(1.9, 0.3 + t * 4.4, 0.0 + t * 1.2)
		add_child(_make_box_mesh(lp, Vector3(0.7, 0.07, 0.16), Color(0.36, 0.28, 0.16)))
	for sx in [1.55, 2.25]:
		var rail := _make_box_mesh(origin + Vector3(sx, 2.5, 0.6),
				Vector3(0.08, 5.4, 0.1), wood)
		rail.rotation.x = -0.26
		add_child(rail)
	# коллизия лестницы (забираться — через прыжки по ступеням)
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	for i in 6:
		var cs := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(0.9, 0.18, 0.5)
		cs.shape = box
		cs.position = origin + Vector3(1.9, 0.55 + float(i) * 0.85, float(i) * 0.22)
		body.add_child(cs)
	add_child(body)


# ================================================================= мост/лодка/указатели
func _build_bridge() -> void:
	# мост через реку в точке x=0 (river_z(0)≈0)
	var rz: float = WorldScript.river_z(0.0)
	var deck_y: float = WorldScript.WATER_LEVEL + 1.6
	var wood := Color(0.31, 0.23, 0.13)
	# настил из досок
	for i in 16:
		var t := (float(i) - 7.5) * 0.55
		var plank := _make_box_mesh(Vector3(t, deck_y + absf(t) * 0.04, rz),
				Vector3(0.5, 0.1, 2.4), Color(0.37, 0.29, 0.17))
		plank.rotation.z = -signf(t) * 0.03
		add_child(plank)
	# перила
	for side in [-1.15, 1.15]:
		for i in 7:
			var px := (float(i) - 3.0) * 1.3
			add_child(_make_box_mesh(Vector3(px, deck_y + 0.75 + absf(px) * 0.04, rz + side),
					Vector3(0.09, 1.3, 0.09), wood))
		var hand := _make_box_mesh(Vector3(0.0, deck_y + 1.35, rz + side),
				Vector3(12.5, 0.09, 0.1), wood)
		add_child(hand)
	# опоры-сваи
	for px in [-4.5, -1.5, 1.5, 4.5]:
		add_child(_make_box_mesh(Vector3(px, deck_y - 1.1, rz),
				Vector3(0.22, 2.4, 0.22), Color(0.24, 0.18, 0.1)))
	var body := StaticBody3D.new()
	body.collision_layer = 1
	body.collision_mask = 0
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(13.0, 0.3, 2.4)
	cs.shape = box
	cs.position = Vector3(0.0, deck_y, rz)
	body.add_child(cs)
	add_child(body)


func _build_boat() -> void:
	# прислонённая к берегу лодка у реки (x≈40, z≈river_z)
	var bx := 40.0
	var bz: float = WorldScript.river_z(bx) + 7.5
	var by: float = WorldScript.height_at(bx, bz)
	var hull := Color(0.36, 0.27, 0.15)
	# корпус-долбленка: днище + борта клином
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var L := 2.3
	var W := 0.75
	var H := 0.55
	var b := Vector3(bx, by, bz)
	var dirs := [
		Vector3(-W, 0, -L), Vector3(W, 0, -L),
		Vector3(W * 0.7, H, -L * 0.85), Vector3(-W * 0.7, H, -L * 0.85),
		Vector3(-W, 0, L), Vector3(W, 0, L),
		Vector3(W * 0.7, H, L * 0.85), Vector3(-W * 0.7, H, L * 0.85),
	]
	var yaw := 1.15
	var rot := Basis(Vector3.UP, yaw)
	var wf: Array = []
	for p in dirs:
		wf.append(b + rot * p)
	# днище
	_add_tri(st, wf[0], wf[1], wf[5])
	_add_tri(st, wf[0], wf[5], wf[4])
	# борта
	_add_quad(st, [wf[0], wf[3], wf[7], wf[4]], Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
	_add_quad(st, [wf[1], wf[5], wf[6], wf[2]], Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
	# нос/корма
	_add_quad(st, [wf[3], wf[2], wf[6], wf[7]], Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
	st.generate_normals()
	var boat := MeshInstance3D.new()
	boat.name = "Boat"
	boat.mesh = st.commit()
	var mat := StandardMaterial3D.new()
	mat.albedo_color = hull
	mat.roughness = 0.78
	boat.material_override = mat
	boat.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(boat)
	# весло рядом
	var oar := _make_box_mesh(b + rot * Vector3(1.1, 0.3, 0.4),
			Vector3(0.07, 0.05, 2.6), Color(0.4, 0.3, 0.17))
	oar.rotation.y = yaw + 0.5
	oar.rotation.z = 0.2
	add_child(oar)


func _build_trail_signs() -> void:
	var spots := [
		[Vector3(14.0, 0.0, 6.0), 0.7, "К реке"],
		[Vector3(-22.0, 0.0, -18.0), -1.2, "Вышка"],
		[Vector3(8.0, 0.0, 30.0), 2.4, "Озеро"],
	]
	for entry in spots:
		var p: Vector3 = entry[0]
		var yaw: float = entry[1]
		var ground := WorldScript.height_at(p.x, p.z)
		var origin := Vector3(p.x, ground, p.z)
		var wood := Color(0.32, 0.24, 0.13)
		var post := _make_box_mesh(origin + Vector3(0.0, 0.9, 0.0),
				Vector3(0.1, 1.8, 0.1), wood)
		add_child(post)
		var board := _make_box_mesh(origin + Vector3(0.0, 1.55, 0.0),
				Vector3(1.1, 0.32, 0.06), Color(0.42, 0.33, 0.19))
		board.rotation.y = yaw
		add_child(board)
		# стрелка-насечка на табличке
		var tip := _make_box_mesh(origin + Vector3(cos(yaw) * 0.62, 1.55, -sin(yaw) * 0.62),
				Vector3(0.28, 0.1, 0.07), wood)
		tip.rotation.y = yaw
		tip.rotation.z = 0.45
		add_child(tip)


# ================================================================= геометрия
func _add_quad(st: SurfaceTool, pts: Array, u0: Vector2, u1: Vector2, u2: Vector2, u3: Vector2) -> void:
	st.set_uv(u0)
	st.add_vertex(pts[0])
	st.set_uv(u1)
	st.add_vertex(pts[1])
	st.set_uv(u2)
	st.add_vertex(pts[2])
	st.set_uv(u0)
	st.add_vertex(pts[0])
	st.set_uv(u2)
	st.add_vertex(pts[2])
	st.set_uv(u3)
	st.add_vertex(pts[3])


func _add_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	st.set_uv(Vector2(0, 0))
	st.add_vertex(a)
	st.set_uv(Vector2(1, 0))
	st.add_vertex(b)
	st.set_uv(Vector2(0.5, 1))
	st.add_vertex(c)


func _make_box_mesh(pos: Vector3, size: Vector3, col: Color) -> MeshInstance3D:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	#6 граней через углы
	var faces := [
		[Vector3(-hx, -hy, hz), Vector3(hx, -hy, hz), Vector3(hx, hy, hz), Vector3(-hx, hy, hz)],
		[Vector3(hx, -hy, -hz), Vector3(-hx, -hy, -hz), Vector3(-hx, hy, -hz), Vector3(hx, hy, -hz)],
		[Vector3(-hx, -hy, -hz), Vector3(-hx, -hy, hz), Vector3(-hx, hy, hz), Vector3(-hx, hy, -hz)],
		[Vector3(hx, -hy, hz), Vector3(hx, -hy, -hz), Vector3(hx, hy, -hz), Vector3(hx, hy, hz)],
		[Vector3(-hx, hy, hz), Vector3(hx, hy, hz), Vector3(hx, hy, -hz), Vector3(-hx, hy, -hz)],
		[Vector3(-hx, -hy, -hz), Vector3(hx, -hy, -hz), Vector3(hx, -hy, hz), Vector3(-hx, -hy, hz)],
	]
	for f in faces:
		_add_quad(st, f, Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1))
	st.generate_normals()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	var mat := StandardMaterial3D.new()
	mat.albedo_color = col
	mat.roughness = 0.82
	mi.material_override = mat
	mi.position = pos
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	return mi


# ================================================================= кадр/взаимодействие
func _process(delta: float) -> void:
	# мерцание костра и фонаря
	_fire_t += delta
	if fire_light != null:
		var flick := 0.75 + 0.25 * sin(_fire_t * 9.0) * sin(_fire_t * 13.7)
		fire_light.light_energy = 3.4 * flick
		fire_light.position.y = 0.55 + sin(_fire_t * 7.0) * 0.04
	_lantern_flicker += delta
	if lantern_light != null:
		lantern_light.light_energy = 1.55 + 0.15 * sin(_lantern_flicker * 11.0)
	# ветер в огне и ткани
	if world != null:
		var ws: float = world.get_wind_speed()
		if fire_particles != null:
			fire_particles.amount = int(clampf(48.0 + ws * 6.0, 40.0, 96.0))
	# подсказка у ящика патронов + пополнение на E
	_check_ammo_box()


func _check_ammo_box() -> void:
	var box_pos := camp_pos + Vector3(-1.6, 0.4, -2.2)
	var cam: Camera3D = null
	var ctrl: Node = null
	var tree_root := get_tree().current_scene
	if tree_root != null:
		ctrl = tree_root.get_node_or_null("Hunter")
		if ctrl != null:
			cam = ctrl.get("camera")
	if cam == null:
		return
	var d: float = cam.global_position.distance_to(box_pos)
	_near_box = d < 2.6
	if _near_box:
		_prompt = "E — пополнить боезапас"
	elif _prompt == "E — пополнить боезапас":
		_prompt = ""


func get_prompt() -> String:
	return _prompt


func try_refill() -> bool:
	if not _near_box:
		return false
	if weapon != null and "ammo" in weapon:
		weapon.ammo = int(weapon.MAG_SIZE)
		if "reloading" in weapon:
			weapon.reloading = false
		if "reload_t" in weapon:
			weapon.reload_t = 0.0
	ammo_refilled.emit()
	return true
