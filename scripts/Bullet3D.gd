extends Node3D
## Bullet3D.gd — настоящая внешняя баллистика: 850 м/с, гравитация, снос ветром,
## подшаговые рейкасты между физическими кадрами, светящийся трассер и эффекты попадания.

signal impacted(pos: Vector3, kind: String)

const MUZZLE_SPEED := 850.0
const GRAVITY := 9.81
const DRAG_PER_SEC := 0.035
const WIND_DRIFT := 0.55
const LIFETIME := 5.0
const TRAIL_POINTS := 14
const TRAIL_WIDTH := 0.03

const MASK := 1 | 4  # World | Hitbox (органы зверя); тело зверя (8) не перехватывает луч, иначе Areas недостижимы

const DAMAGE := {
	"brain": 220.0,
	"heart": 190.0,
	"lungs": 95.0,
	"body": 45.0,
}

var velocity := Vector3.ZERO
var world: Node = null
var shooter: Node = null
var main_ref: Node = null
var trail := PackedVector3Array()
var life := LIFETIME
var cam: Camera3D = null
var im: ImmediateMesh
var mesh_inst: MeshInstance3D
var mat: ShaderMaterial
var _last_draw_time := 0.0

var _spark_meshes := {}
var _spark_mats := {}
var _decal_mats := {}


func _ready() -> void:
	mesh_inst = MeshInstance3D.new()
	im = ImmediateMesh.new()
	mesh_inst.mesh = im
	mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled;
varying float fade;
void vertex() {
	fade = COLOR.a;
}
void fragment() {
	ALBEDO = vec3(1.0, 0.78, 0.42) * (0.35 + 0.65 * fade) * fade;
	ALPHA = 1.0;
}
"""
	mat.shader = sh
	mesh_inst.material_override = mat
	add_child(mesh_inst)


func launch(pos: Vector3, dir: Vector3, world_ref: Node, shooter_ref: Node, main_ref_: Node) -> void:
	global_position = pos
	velocity = dir.normalized() * MUZZLE_SPEED
	world = world_ref
	shooter = shooter_ref
	main_ref = main_ref_
	trail.append(pos)
	trail.append(pos)


func _physics_process(delta: float) -> void:
	if world != null:
		var wind: Vector3 = world.get_wind()
		velocity += wind * WIND_DRIFT * delta
	velocity.y -= GRAVITY * delta
	velocity *= (1.0 - DRAG_PER_SEC * delta)

	var from := global_position
	var to := from + velocity * delta
	var steps := 4
	var seg := (to - from) / float(steps)
	var hit := false
	for i in steps:
		var a := from + seg * float(i)
		var b := a + seg
		var q := PhysicsRayQueryParameters3D.create(a, b, MASK, _exclude_rids())
		q.collide_with_areas = true
		var r := get_world_3d().direct_space_state.intersect_ray(q)
		if not r.is_empty():
			_handle_hit(r)
			hit = true
			break
	if not hit:
		global_position = to
		trail.append(to)
		while trail.size() > TRAIL_POINTS:
			trail.remove_at(0)
	life -= delta
	if life <= 0.0:
		queue_free()
		return
	_draw_tracer()


func _exclude_rids() -> Array[RID]:
	var arr: Array[RID] = []
	if shooter is CollisionObject3D:
		arr.append((shooter as CollisionObject3D).get_rid())
	return arr


func _handle_hit(r: Dictionary) -> void:
	var pos: Vector3 = r.position
	var n: Vector3 = r.normal
	var collider: Object = r.collider
	var kind := "ground"
	if collider is Area3D:
		var area := collider as Area3D
		var region := str(area.get_meta("region", "body"))
		kind = "flesh"
		var animal: Node = area.get_parent()
		while animal != null and not animal.has_method("apply_hit"):
			animal = animal.get_parent()
		if animal != null:
			var dmg: float = DAMAGE.get(region, 45.0)
			var dist := 0.0
			if shooter != null and shooter.get("camera") != null:
				var eye: Camera3D = shooter.get("camera")
				dist = eye.global_position.distance_to(pos)
			var energy := 0.5 * 0.008 * velocity.length_squared()
			animal.apply_hit(region, dmg, velocity.normalized(), pos, dist, energy)
		_burst(pos, n, Color(0.55, 0.03, 0.02), 26, 5.5, 9.0)
		_burst(pos, n, Color(0.22, 0.01, 0.01), 14, 2.5, 5.0)
		_splat(pos, n, Color(0.28, 0.015, 0.01, 0.9), 0.85, 90.0)
	elif world != null and world.has_method("tree_hit_test"):
		var t: Dictionary = world.tree_hit_test(pos)
		if not t.is_empty():
			kind = "wood"
			_burst(pos, n, Color(0.42, 0.3, 0.16), 20, 4.5, 6.0)
			_burst(pos, n, Color(0.24, 0.4, 0.14), 12, 3.0, 4.0)
		else:
			_burst(pos, n, Color(0.34, 0.26, 0.17), 30, 6.0, 7.0)
			_burst(pos, n, Color(0.5, 0.42, 0.28), 14, 3.5, 5.0)
			_splat(pos, n, Color(0.14, 0.11, 0.08, 0.75), 0.7, 70.0)
	else:
		_burst(pos, n, Color(0.34, 0.26, 0.17), 30, 6.0, 7.0)
		_splat(pos, n, Color(0.14, 0.11, 0.08, 0.75), 0.7, 70.0)
	if main_ref != null and main_ref.has_method("_on_bullet_impact"):
		main_ref._on_bullet_impact(kind, pos)
	impacted.emit(pos, kind)
	queue_free()


func _draw_tracer() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	_last_draw_time = now
	im.clear_surfaces()
	if trail.size() < 2:
		return
	cam = get_viewport().get_camera_3d()
	var cam_pos := cam.global_position if cam != null else global_position + Vector3.UP * 2.0
	# вся геометрия собирается заранее: surface_begin/end не вызываются,
	# если отрезок короче0.05 м или массив вершин пуст (защита от «No vertices were added»)
	var verts := PackedVector3Array()
	var cols := PackedColorArray()
	var count := trail.size()
	for i in range(count - 1):
		var p0: Vector3 = trail[i]
		var p1: Vector3 = trail[i + 1]
		var d := p1 - p0
		if d.length_squared() < 0.0025:
			continue
		var side := d.cross(cam_pos - p0)
		if side.length_squared() < 0.0000001:
			side = d.cross(Vector3.UP)
		side = side.normalized() * TRAIL_WIDTH
		var f0 := float(i) / float(count - 1)
		var f1 := float(i + 1) / float(count - 1)
		var a0 := f0 * f0 * 0.9 + 0.1
		var a1 := f1 * f1 * 0.9 + 0.1
		var va := p0 + side
		var vb := p0 - side
		var vc := p1 + side
		var vd := p1 - side
		verts.append_array([va, vb, vc, vb, vd, vc])
		for k in 6:
			cols.append(Color(1, 1, 1, a0 if k in [0, 1, 3] else a1))
	if verts.is_empty():
		return
	im.surface_begin(Mesh.PRIMITIVE_TRIANGLES, mat)
	for i in verts.size():
		im.surface_set_color(cols[i])
		im.surface_add_vertex(verts[i])
	im.surface_end()


func _ensure_spark_assets(color: Color) -> void:
	var key := color.to_html()
	if _spark_meshes.has(key):
		return
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0.0, 0.0))
	st.add_vertex(Vector3(-0.5, -0.5, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1.0, 0.0))
	st.add_vertex(Vector3(0.5, -0.5, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1.0, 1.0))
	st.add_vertex(Vector3(0.5, 0.5, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0.0, 0.0))
	st.add_vertex(Vector3(-0.5, -0.5, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(1.0, 1.0))
	st.add_vertex(Vector3(0.5, 0.5, 0.0))
	st.set_color(Color.WHITE)
	st.set_uv(Vector2(0.0, 1.0))
	st.add_vertex(Vector3(-0.5, 0.5, 0.0))
	var quad := st.commit()
	var shm := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
uniform vec4 tint : source_color = vec4(1.0);
varying float pa;
void vertex() {
	pa = COLOR.a;
}
void fragment() {
	ALBEDO = tint.rgb;
	ALPHA = tint.a * pa * (1.0 - 2.0 * abs(UV.x - 0.5)) * (1.0 - 2.0 * abs(UV.y - 0.5)) * 1.6;
}
"""
	shm.shader = sh
	shm.set_shader_parameter("tint", color)
	quad.surface_set_material(0, shm)
	_spark_meshes[key] = quad
	_spark_mats[key] = shm


func _burst(pos: Vector3, n: Vector3, color: Color, count: int, speed: float, size: float) -> void:
	_ensure_spark_assets(color)
	var p := GPUParticles3D.new()
	p.one_shot = true
	p.explosiveness = 1.0
	p.amount = count
	p.lifetime = 0.85
	p.local_coords = false
	p.draw_pass_1 = _spark_meshes[color.to_html()]
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.05
	pm.direction = n
	pm.spread = 72.0
	pm.initial_velocity_min = speed * 0.35
	pm.initial_velocity_max = speed
	pm.gravity = Vector3(0.0, -9.5, 0.0)
	pm.scale_min = 0.45 * size * 0.16
	pm.scale_max = 1.4 * size * 0.16
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.3, 1.0])
	grad.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0.85), Color(1, 1, 1, 0.0)])
	var grad_tex := GradientTexture1D.new()
	grad_tex.gradient = grad
	pm.color_ramp = grad_tex
	p.process_material = pm
	p.position = pos - n * 0.03
	var root := get_tree().current_scene
	if root != null:
		root.add_child(p)
		p.emitting = true
		var t := Timer.new()
		t.one_shot = true
		t.timeout.connect(p.queue_free)
		p.add_child(t)
		t.start(p.lifetime + 0.6)


func _splat(pos: Vector3, n: Vector3, color: Color, size: float, ttl: float) -> void:
	var key := color.to_html()
	if not _decal_mats.has(key):
		var shm := ShaderMaterial.new()
		var sh := Shader.new()
		sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_draw_never;
uniform vec4 tint : source_color = vec4(1.0);
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	ALBEDO = tint.rgb * (0.75 + 0.5 * (1.0 - d));
	ALPHA = tint.a * (1.0 - smoothstep(0.45, 1.0, d));
}
"""
		shm.shader = sh
		shm.set_shader_parameter("tint", color)
		_decal_mats[key] = shm
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half := size * 0.5
	var pts := [
		Vector3(-half, -half, 0.0),
		Vector3(half, -half, 0.0),
		Vector3(half, half, 0.0),
		Vector3(-half, half, 0.0),
	]
	var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	for i in 3:
		st.set_uv(uvs[0] if i == 0 else (uvs[2] if i == 1 else uvs[1]))
		st.add_vertex(pts[0] if i == 0 else (pts[2] if i == 1 else pts[1]))
	for i in 3:
		st.set_uv(uvs[0] if i == 0 else (uvs[3] if i == 1 else uvs[2]))
		st.add_vertex(pts[0] if i == 0 else (pts[3] if i == 1 else pts[2]))
	var mesh := st.commit()
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = _decal_mats[key]
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var basis := Basis(Quaternion(Vector3(0, 0, 1), n))
	basis = Basis(n, randf_range(0.0, TAU)) * basis
	mi.global_transform = Transform3D(basis, pos + n * 0.03)
	var root := get_tree().current_scene
	if root != null:
		root.add_child(mi)
		var t := Timer.new()
		t.one_shot = true
		t.timeout.connect(mi.queue_free)
		mi.add_child(t)
		t.start(ttl)
