extends CharacterBody3D
## AnimalMeshAndAI.gd — процедурная анатомия зверя (SurfaceTool: мускулистое тело, шея, голова,
## уши, ветвистые рога/клыки, щетина, 4 суставчатые ноги с процедурной походкой), анатомические
## хитбоксы (мозг/сердце/лёгкие/корпус), конечный автомат ИИ с NavigationAgent3D, три органа
## чувств (зрение-конус+рейкаст, слух, обоняние по вектору ветра) и система выслеживания:
## светящиеся следы крови и копытные отпечатки с тяжестью ранения при наведении.

signal died(animal: Node3D, trophy: Dictionary)
signal wounded(animal: Node3D, severity: String)

enum State { FEED, WALK, ALERT, PANIC, WOUNDED, EXHAUST, DEAD }

const L_WORLD := 1
const L_HITBOX := 4
const L_ANIMAL := 8

const DEER_SPEED_WALK := 1.6
const DEER_SPEED_TROT := 4.2
const DEER_SPEED_PANIC := 8.7
const BOAR_SPEED_WALK := 1.4
const BOAR_SPEED_TROT := 3.6
const BOAR_SPEED_PANIC := 6.9

const SMELL_RANGE := 150.0

var animal_type := "deer"
var world: Node = null
var player: Node = null

var state: int = State.FEED
var state_timer := 0.0
var health := 100.0
var max_health := 100.0
var bleeding := 0.0
var last_hit_region := "body"
var alertness := 0.0
var detect_level := 0.0
var stamina := 100.0
var grazing := false
var graze_timer := 0.0
var sense_acc := 0.0
var sense_offset := 0.0
var track_acc := 0.0
var hoof_acc := 0.0
var hoof_side := 1.0
var last_stimulus := Vector3.ZERO
var has_stimulus := false
var flee_target := Vector3.ZERO
var wander_target := Vector3.ZERO
var nav_dirty := true
var gait_phase := 0.0
var death_t := 0.0
var flee_timer := 0.0
var ear_off := 0.0
var ear_target := 0.0
var death_dir := 1.0
var corpse_timer := 0.0
var size_k := 1.0
var antler_tines := 0
var head_look_yaw := 0.0
var neck_target_x := 0.0
var neck_target_y := 0.0
var neck_target_z := 0.0
var head_cur := Vector3.ZERO
var ear_timer := 2.0
var rng := RandomNumberGenerator.new()

var body_root: Node3D
var head_unit: Node3D
var torso_mesh: MeshInstance3D
var head_mesh: MeshInstance3D
var leg_pivots: Array = []
var nav: NavigationAgent3D
var hitbox_areas: Array = []
var main_shape: CollisionShape3D
var fur_mat: ShaderMaterial
var bone_mat: ShaderMaterial
var eye_mat: ShaderMaterial


func setup(w: Node, p: Node) -> void:
	world = w
	player = p


func is_dead() -> bool:
	return state == State.DEAD


func _ready() -> void:
	rng.seed = randi()
	sense_offset = rng.randf_range(0.0, 0.3)
	size_k = rng.randf_range(0.86, 1.22)
	max_health = 100.0 if animal_type == "deer" else 135.0
	health = max_health
	death_dir = 1.0 if rng.randf() > 0.5 else -1.0

	_build_materials()
	_build_body()
	_build_collision_and_hitboxes()
	_build_navigation()
	_enter(State.FEED)
	_pick_wander_target()


# ================================================================= материалы
func _tex_fur() -> ImageTexture:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX
	n.seed = rng.randi() % 100000
	n.frequency = 0.11
	n.fractal_octaves = 4
	var img := Image.create(128, 128, false, Image.FORMAT_RGBA8)
	for y in 128:
		for x in 128:
			var v := n.get_noise_2d(x, y) * 0.5 + 0.5
			var streak := 0.5 + 0.5 * n.get_noise_2d(float(x) * 2.5, float(y) * 0.3)
			var g := clampf(v * 0.65 + streak * 0.35, 0.0, 1.0)
			img.set_pixel(x, y, Color(g, g, g, 1.0))
	return ImageTexture.create_from_image(img)


func _build_materials() -> void:
	var fur_tex := _tex_fur()
	fur_mat = ShaderMaterial.new()
	var fsh := Shader.new()
	fsh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx, diffuse_burley;
uniform sampler2D fur_tex : source_color, repeat_enable;
uniform vec3 tint_back : source_color = vec3(0.35, 0.24, 0.15);
uniform vec3 tint_belly : source_color = vec3(0.63, 0.52, 0.38);
uniform float fur_scale = 0.85;
varying vec3 wpos;
varying vec3 wnormal;
void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnormal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}
void fragment() {
	float n1 = texture(fur_tex, wpos.xz * fur_scale).r;
	float n2 = texture(fur_tex, wpos.zy * fur_scale).r;
	float n = (n1 + n2) * 0.5;
	float up = smoothstep(-0.25, 0.7, wnormal.y);
	vec3 coat = mix(tint_belly, tint_back, up);
	coat *= (0.78 + 0.44 * n);
	coat *= COLOR.rgb;
	ALBEDO = coat;
	ROUGHNESS = 0.93;
	SPECULAR = 0.22;
}
"""
	fur_mat.shader = fsh
	fur_mat.set_shader_parameter("fur_tex", fur_tex)
	if animal_type == "deer":
		fur_mat.set_shader_parameter("tint_back", Color(0.35, 0.24, 0.15))
		fur_mat.set_shader_parameter("tint_belly", Color(0.66, 0.55, 0.4))
	else:
		fur_mat.set_shader_parameter("tint_back", Color(0.17, 0.14, 0.12))
		fur_mat.set_shader_parameter("tint_belly", Color(0.27, 0.23, 0.2))
		fur_mat.set_shader_parameter("fur_scale", 1.35)

	bone_mat = ShaderMaterial.new()
	var bsh := Shader.new()
	bsh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx, diffuse_burley;
uniform sampler2D ridge_tex : source_color, repeat_enable;
uniform vec4 tint : source_color = vec4(0.82, 0.78, 0.68, 1.0);
void fragment() {
	float r = texture(ridge_tex, UV * vec2(3.0, 9.0)).r;
	ALBEDO = tint.rgb * (0.72 + r * 0.5);
	ROUGHNESS = 0.52;
	SPECULAR = 0.45;
}
"""
	bone_mat.shader = bsh
	bone_mat.set_shader_parameter("ridge_tex", fur_tex)
	bone_mat.set_shader_parameter("tint", Color(0.84, 0.8, 0.7, 1) if animal_type == "deer" else Color(0.9, 0.88, 0.8, 1))

	eye_mat = ShaderMaterial.new()
	var esh := Shader.new()
	esh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx;
void fragment() {
	ALBEDO = vec3(0.035, 0.028, 0.026);
	METALLIC = 0.25;
	ROUGHNESS = 0.07;
	SPECULAR = 1.0;
}
"""
	eye_mat.shader = esh


# ================================================================= построение тела
func _tube(st: SurfaceTool, p0: Vector3, p1: Vector3, r0: float, r1: float, segs: int, radial: int, col: Color) -> void:
	var axis := p1 - p0
	if axis.length_squared() < 1e-8:
		return
	axis = axis.normalized()
	var up := Vector3.UP if absf(axis.y) < 0.95 else Vector3.RIGHT
	var side := axis.cross(up).normalized()
	var up2 := side.cross(axis).normalized()
	for i in segs + 1:
		var t := float(i) / float(segs)
		var c := p0.lerp(p1, t)
		var rr := lerpf(r0, r1, t)
		for j in radial + 1:
			var a := TAU * float(j) / float(radial)
			var off := (side * cos(a) + up2 * sin(a)) * rr
			st.set_color(col)
			st.set_uv(Vector2(float(j) / float(radial), t))
			st.add_vertex(c + off)
	for i in segs:
		for j in radial:
			var row := radial + 1
			var a0 := i * row + j
			var a1 := i * row + j + 1
			var b0 := (i + 1) * row + j
			var b1 := (i + 1) * row + j + 1
			st.add_index(a0)
			st.add_index(a1)
			st.add_index(b0)
			st.add_index(b0)
			st.add_index(a1)
			st.add_index(b1)


func _loft(st: SurfaceTool, rings: Array, radial: int) -> void:
	var count := rings.size()
	if count < 2:
		return
	for i in count:
		var ring: Dictionary = rings[i]
		var c: Vector3 = ring["c"]
		var ax: Vector3 = (ring["ax"] as Vector3).normalized()
		var up := Vector3.UP if absf(ax.y) < 0.95 else Vector3.RIGHT
		var side := ax.cross(up).normalized()
		var up2 := side.cross(ax).normalized()
		var rx: float = ring["rx"]
		var ry: float = ring.get("ry", rx)
		var col: Color = ring.get("col", Color.WHITE)
		for j in radial + 1:
			var a := TAU * float(j) / float(radial)
			var off := side * cos(a) * rx + up2 * sin(a) * ry
			st.set_color(col)
			st.set_uv(Vector2(float(j) / float(radial), float(i) / float(maxi(count - 1, 1))))
			st.add_vertex(c + off)
	for i in count - 1:
		for j in radial:
			var row := radial + 1
			var a0 := i * row + j
			var a1 := i * row + j + 1
			var b0 := (i + 1) * row + j
			var b1 := (i + 1) * row + j + 1
			st.add_index(a0)
			st.add_index(a1)
			st.add_index(b0)
			st.add_index(b0)
			st.add_index(a1)
			st.add_index(b1)


func _sphere(st: SurfaceTool, center: Vector3, r: float, segs: int, col: Color) -> void:
	var tmp := SurfaceTool.new()
	tmp.begin(Mesh.PRIMITIVE_TRIANGLES)
	var start := 0
	for i in segs + 1:
		var phi := PI * float(i) / float(segs)
		var y := cos(phi) * r
		var rr := sin(phi) * r
		for j in segs + 1:
			var th := TAU * float(j) / float(segs)
			var p := center + Vector3(cos(th) * rr, y, sin(th) * rr)
			tmp.set_color(col)
			tmp.set_uv(Vector2(float(j) / float(segs), float(i) / float(segs)))
			tmp.add_vertex(p)
	for i in segs:
		for j in segs:
			var row := segs + 1
			var a0 := start + i * row + j
			var a1 := start + i * row + j + 1
			var b0 := start + (i + 1) * row + j
			var b1 := start + (i + 1) * row + j + 1
			tmp.add_index(a0)
			tmp.add_index(b0)
			tmp.add_index(a1)
			tmp.add_index(a1)
			tmp.add_index(b0)
			tmp.add_index(b1)
	var sm := tmp.commit()
	st.append_from(sm, 0, Transform3D.IDENTITY)

func _disc(st: SurfaceTool, center: Vector3, r: float, normal: Vector3, col: Color) -> void:
	var n := normal.normalized()
	var up := Vector3.UP if absf(n.y) < 0.95 else Vector3.RIGHT
	var side := n.cross(up).normalized()
	var up2 := side.cross(n).normalized()
	var tmp := SurfaceTool.new()
	tmp.begin(Mesh.PRIMITIVE_TRIANGLES)
	var start := 0
	tmp.set_color(col)
	tmp.set_uv(Vector2(0.5, 0.5))
	tmp.add_vertex(center)
	var segs := 16
	for j in segs + 1:
		var a := TAU * float(j) / float(segs)
		var p := center + (side * cos(a) + up2 * sin(a)) * r
		tmp.set_color(col)
		tmp.set_uv(Vector2(cos(a) * 0.5 + 0.5, sin(a) * 0.5 + 0.5))
		tmp.add_vertex(p)
	for j in segs:
		tmp.add_index(start)
		tmp.add_index(start + 1 + j)
		tmp.add_index(start + 2 + j)
	var dm := tmp.commit()
	st.append_from(dm, 0, Transform3D.IDENTITY)

func _card(st: SurfaceTool, center: Vector3, right: Vector3, up: Vector3, col: Color) -> void:
	var r0 := center - right * 0.5 - up * 0.5
	var r1 := center + right * 0.5 - up * 0.5
	var r2 := center + right * 0.5 + up * 0.5
	var r3 := center - right * 0.5 + up * 0.5
	st.set_color(col)
	st.set_uv(Vector2(0, 0))
	st.add_vertex(r0)
	st.set_color(col)
	st.set_uv(Vector2(1, 0))
	st.add_vertex(r1)
	st.set_color(col)
	st.set_uv(Vector2(1, 1))
	st.add_vertex(r2)
	st.set_color(col)
	st.set_uv(Vector2(0, 0))
	st.add_vertex(r0)
	st.set_color(col)
	st.set_uv(Vector2(1, 1))
	st.add_vertex(r2)
	st.set_color(col)
	st.set_uv(Vector2(0, 1))
	st.add_vertex(r3)


func _merge(parts: Array, materials: Array) -> ArrayMesh:
	var out := ArrayMesh.new()
	for i in parts.size():
		var src: ArrayMesh = parts[i]
		if src == null or src.get_surface_count() == 0:
			continue
		var arrays := src.surface_get_arrays(0)
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		out.surface_set_material(out.get_surface_count() - 1, materials[i])
	return out


func _build_body() -> void:
	body_root = Node3D.new()
	body_root.name = "Body"
	add_child(body_root)

	if animal_type == "deer":
		_build_deer()
	else:
		_build_boar()

	for i in 4:
		var pivot: Node3D = leg_pivots[i]
		var lm := MeshInstance3D.new()
		lm.name = "LegMesh"
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		if animal_type == "deer":
			_deer_leg_geometry(st, i)
		else:
			_boar_leg_geometry(st, i)
		st.generate_normals()
		var mesh := st.commit()
		mesh.surface_set_material(0, fur_mat)
		lm.mesh = mesh
		lm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		pivot.add_child(lm)
	body_root.scale = Vector3(size_k, size_k, size_k)


func _deer_leg_geometry(st: SurfaceTool, idx: int) -> void:
	var front := idx < 2
	var col := Color(1, 1, 1, 1)
	var hoof := Color(0.14, 0.12, 0.1, 1)
	if front:
		_tube(st, Vector3(0, 0, 0), Vector3(0, -0.38, 0.02), 0.075, 0.048, 5, 9, col)
		_sphere(st, Vector3(0, -0.38, 0.02), 0.05, 8, col)
		_tube(st, Vector3(0, -0.38, 0.02), Vector3(0, -0.78, 0.0), 0.045, 0.032, 5, 9, col)
		_sphere(st, Vector3(0, -0.78, 0.0), 0.034, 7, col)
		_tube(st, Vector3(0, -0.78, 0.0), Vector3(0, -0.93, 0.012), 0.03, 0.027, 3, 8, col)
		_tube(st, Vector3(0, -0.93, 0.012), Vector3(0, -0.995, 0.022), 0.036, 0.032, 2, 8, hoof)
	else:
		_tube(st, Vector3(0, 0, 0), Vector3(0, -0.42, -0.05), 0.1, 0.055, 5, 9, col)
		_sphere(st, Vector3(0, -0.42, -0.05), 0.056, 8, col)
		_tube(st, Vector3(0, -0.42, -0.05), Vector3(0, -0.79, 0.035), 0.05, 0.034, 5, 9, col)
		_sphere(st, Vector3(0, -0.79, 0.035), 0.036, 7, col)
		_tube(st, Vector3(0, -0.79, 0.035), Vector3(0, -0.93, 0.015), 0.03, 0.027, 3, 8, col)
		_tube(st, Vector3(0, -0.93, 0.015), Vector3(0, -0.985, 0.025), 0.036, 0.032, 2, 8, hoof)


func _boar_leg_geometry(st: SurfaceTool, idx: int) -> void:
	var col := Color(1, 1, 1, 1)
	var hoof := Color(0.12, 0.1, 0.09, 1)
	var front := idx < 2
	if front:
		_tube(st, Vector3(0, 0, 0), Vector3(0, -0.28, 0.01), 0.085, 0.05, 4, 9, col)
		_sphere(st, Vector3(0, -0.28, 0.01), 0.052, 8, col)
		_tube(st, Vector3(0, -0.28, 0.01), Vector3(0, -0.55, 0.015), 0.046, 0.033, 4, 9, col)
		_tube(st, Vector3(0, -0.55, 0.015), Vector3(0, -0.6, 0.03), 0.033, 0.038, 2, 8, hoof)
	else:
		_tube(st, Vector3(0, 0, 0), Vector3(0, -0.3, -0.03), 0.1, 0.055, 4, 9, col)
		_sphere(st, Vector3(0, -0.3, -0.03), 0.055, 8, col)
		_tube(st, Vector3(0, -0.3, -0.03), Vector3(0, -0.56, 0.03), 0.05, 0.034, 4, 9, col)
		_tube(st, Vector3(0, -0.56, 0.03), Vector3(0, -0.61, 0.035), 0.034, 0.038, 2, 8, hoof)


func _build_deer() -> void:
	antler_tines = 8 + rng.randi_range(0, 4)
	var fur := Color(1, 1, 1, 1)
	var muzzle := Color(0.42, 0.36, 0.33, 1)
	var bone := Color(1, 1, 1, 1)

	var st_fur := SurfaceTool.new()
	st_fur.begin(Mesh.PRIMITIVE_TRIANGLES)
	# торс
	var cz := [0.84, 0.7, 0.54, 0.37, 0.19, 0.0, -0.19, -0.37, -0.5, -0.58, -0.63]
	var cy := [1.06, 1.04, 1.02, 1.0, 0.99, 0.99, 1.0, 1.02, 1.05, 1.08, 1.1]
	var rx := [0.22, 0.28, 0.31, 0.32, 0.33, 0.34, 0.35, 0.35, 0.33, 0.28, 0.22]
	var ry := [0.26, 0.32, 0.36, 0.38, 0.4, 0.42, 0.43, 0.43, 0.4, 0.33, 0.24]
	var rings: Array = []
	for i in cz.size():
		rings.append({
			"c": Vector3(0, cy[i], cz[i]),
			"ax": Vector3(0, 0, -1),
			"rx": rx[i], "ry": ry[i], "col": fur,
		})
	_loft(st_fur, rings, 14)
	# хвост
	_tube(st_fur, Vector3(0, 1.24, 0.8), Vector3(0, 1.44, 0.93), 0.05, 0.018, 3, 8, Color(0.88, 0.85, 0.8, 1))
	st_fur.generate_normals()
	var torso_fur := st_fur.commit()

	torso_mesh = MeshInstance3D.new()
	torso_mesh.name = "Torso"
	torso_mesh.mesh = _merge([torso_fur], [fur_mat])
	torso_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	body_root.add_child(torso_mesh)

	# голова на шее (пивот у основания шеи)
	var pivot := Vector3(0, 1.12, -0.5)
	head_unit = Node3D.new()
	head_unit.name = "HeadUnit"
	head_unit.position = pivot
	body_root.add_child(head_unit)

	var hf := SurfaceTool.new()
	hf.begin(Mesh.PRIMITIVE_TRIANGLES)
	var off := -pivot
	# шея
	var ncz := [-0.52, -0.6, -0.68, -0.76, -0.85, -0.95]
	var ncy := [1.14, 1.22, 1.3, 1.38, 1.47, 1.55]
	var nrx := [0.155, 0.15, 0.142, 0.133, 0.124, 0.116]
	var nry := [0.19, 0.182, 0.168, 0.154, 0.142, 0.132]
	var nrings: Array = []
	for i in ncz.size():
		nrings.append({
			"c": Vector3(0, ncy[i], ncz[i]) + off,
			"ax": Vector3(0, 0.42, -1).normalized(),
			"rx": nrx[i], "ry": nry[i], "col": fur,
		})
	_loft(hf, nrings, 12)
	# череп и морда
	var hcz := [-0.95, -1.0, -1.06, -1.13, -1.21, -1.3, -1.4]
	var hcy := [1.56, 1.57, 1.56, 1.54, 1.52, 1.5, 1.48]
	var hrx := [0.115, 0.12, 0.115, 0.1, 0.085, 0.07, 0.055]
	var hry := [0.13, 0.135, 0.125, 0.11, 0.095, 0.08, 0.065]
	var hring: Array = []
	for i in hcz.size():
		var col := muzzle if i >= 5 else fur
		hring.append({
			"c": Vector3(0, hcy[i], hcz[i]) + off,
			"ax": Vector3(0, -0.1, -1).normalized(),
			"rx": hrx[i], "ry": hry[i], "col": col,
		})
	_loft(hf, hring, 12)
	# уши
	for s in [1.0, -1.0]:
		_loft(hf, [
			{"c": Vector3(0.07 * s, 1.66, -0.94) + off, "ax": Vector3(0.5 * s, 0.75, 0.25).normalized(), "rx": 0.05, "ry": 0.02, "col": fur},
			{"c": Vector3(0.12 * s, 1.76, -0.91) + off, "ax": Vector3(0.5 * s, 0.75, 0.25).normalized(), "rx": 0.038, "ry": 0.015, "col": fur},
			{"c": Vector3(0.17 * s, 1.85, -0.88) + off, "ax": Vector3(0.5 * s, 0.75, 0.25).normalized(), "rx": 0.01, "ry": 0.005, "col": fur},
		], 8)
	hf.generate_normals()
	var head_fur := hf.commit()

	var hb := SurfaceTool.new()
	hb.begin(Mesh.PRIMITIVE_TRIANGLES)
	# рога
	for s in [1.0, -1.0]:
		var p0 := Vector3(0.05 * s, 1.7, -1.0) + off
		var p1 := Vector3(0.11 * s, 1.9, -0.95) + off
		var p2 := Vector3(0.16 * s, 2.1, -0.84) + off
		var p3 := Vector3(0.2 * s, 2.28, -0.7) + off
		_tube(hb, p0, p1, 0.032, 0.026, 4, 8, bone)
		_tube(hb, p1, p2, 0.026, 0.02, 4, 8, bone)
		_tube(hb, p2, p3, 0.02, 0.008, 4, 8, bone)
		_tube(hb, p0 + Vector3(0.04 * s, 0.12, -0.02), Vector3(0.14 * s, 1.98, -1.2) + off, 0.017, 0.005, 3, 7, bone)
		_tube(hb, p1, Vector3(0.26 * s, 2.08, -1.14) + off, 0.016, 0.005, 3, 7, bone)
		_tube(hb, p2, Vector3(0.31 * s, 2.26, -1.02) + off, 0.014, 0.005, 3, 7, bone)
		_tube(hb, p3, Vector3(0.27 * s, 2.44, -0.6) + off, 0.008, 0.003, 3, 6, bone)
		_tube(hb, p2, Vector3(0.2 * s, 2.34, -0.52) + off, 0.012, 0.004, 3, 6, bone)
	hb.generate_normals()
	var head_bone := hb.commit()

	var he := SurfaceTool.new()
	he.begin(Mesh.PRIMITIVE_TRIANGLES)
	_sphere(he, Vector3(0.088, 1.6, -1.1) + off, 0.03, 8, Color.WHITE)
	_sphere(he, Vector3(-0.088, 1.6, -1.1) + off, 0.03, 8, Color.WHITE)
	he.generate_normals()
	var head_eye := he.commit()

	head_mesh = MeshInstance3D.new()
	head_mesh.name = "HeadMesh"
	head_mesh.mesh = _merge([head_fur, head_bone, head_eye], [fur_mat, bone_mat, eye_mat])
	head_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	head_unit.add_child(head_mesh)

	# ноги: FL, FR, RL, RR
	var hips := [
		Vector3(0.19, 1.0, -0.42), Vector3(-0.19, 1.0, -0.42),
		Vector3(0.2, 0.98, 0.58), Vector3(-0.2, 0.98, 0.58),
	]
	_make_legs(hips)


func _build_boar() -> void:
	var fur := Color(1, 1, 1, 1)
	var bone := Color(1, 1, 1, 1)
	var st_fur := SurfaceTool.new()
	st_fur.begin(Mesh.PRIMITIVE_TRIANGLES)
	var cz := [0.68, 0.56, 0.42, 0.27, 0.1, -0.08, -0.26, -0.4, -0.5, -0.56, -0.6]
	var cy := [0.64, 0.63, 0.63, 0.64, 0.66, 0.68, 0.7, 0.71, 0.7, 0.67, 0.64]
	var rx := [0.24, 0.3, 0.34, 0.37, 0.39, 0.4, 0.4, 0.38, 0.33, 0.26, 0.2]
	var ry := [0.26, 0.3, 0.33, 0.35, 0.36, 0.37, 0.37, 0.35, 0.3, 0.24, 0.19]
	var rings: Array = []
	for i in cz.size():
		rings.append({
			"c": Vector3(0, cy[i], cz[i]),
			"ax": Vector3(0, 0, -1),
			"rx": rx[i], "ry": ry[i], "col": fur,
		})
	_loft(st_fur, rings, 14)
	# щетина вдоль хребта (перекрёстные карточки)
	var bristle := Color(0.16, 0.13, 0.11, 1)
	for i in 18:
		var t := float(i) / 17.0
		var z := lerpf(0.5, -0.45, t)
		var y := lerpf(0.92, 0.98, sin(t * PI)) + 0.04
		var h := lerpf(0.1, 0.17, sin(t * PI)) + 0.05
		_card(st_fur, Vector3(0, y, z), Vector3(0, 0, 0.1), Vector3(0, h, 0), bristle)
		_card(st_fur, Vector3(0, y, z), Vector3(0.075, 0, 0), Vector3(0, h * 0.8, 0), bristle)
	# хвост
	_tube(st_fur, Vector3(0, 0.7, 0.66), Vector3(0.03, 0.78, 0.78), 0.03, 0.012, 3, 7, fur)
	st_fur.generate_normals()
	var torso_fur := st_fur.commit()

	torso_mesh = MeshInstance3D.new()
	torso_mesh.name = "Torso"
	torso_mesh.mesh = _merge([torso_fur], [fur_mat])
	torso_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	body_root.add_child(torso_mesh)

	var pivot := Vector3(0, 0.66, -0.5)
	head_unit = Node3D.new()
	head_unit.name = "HeadUnit"
	head_unit.position = pivot
	body_root.add_child(head_unit)
	var off := -pivot

	var hf := SurfaceTool.new()
	hf.begin(Mesh.PRIMITIVE_TRIANGLES)
	# короткая мощная шея + голова
	var hcz := [-0.5, -0.56, -0.62, -0.68, -0.74, -0.8, -0.86, -0.9]
	var hcy := [0.68, 0.68, 0.67, 0.65, 0.63, 0.61, 0.6, 0.59]
	var hrx := [0.21, 0.2, 0.2, 0.19, 0.17, 0.14, 0.11, 0.095]
	var hry := [0.21, 0.2, 0.2, 0.18, 0.16, 0.14, 0.12, 0.105]
	var hring: Array = []
	for i in hcz.size():
		var col := Color(0.5, 0.45, 0.42, 1) if i >= 6 else fur
		hring.append({
			"c": Vector3(0, hcy[i], hcz[i]) + off,
			"ax": Vector3(0, -0.15, -1).normalized(),
			"rx": hrx[i], "ry": hry[i], "col": col,
		})
	_loft(hf, hring, 12)
	# пятачок
	_disc(hf, Vector3(0, 0.585, -0.905) + off, 0.068, Vector3(0, -0.1, -1).normalized(), Color(0.3, 0.25, 0.24, 1))
	# уши
	for s in [1.0, -1.0]:
		_loft(hf, [
			{"c": Vector3(0.1 * s, 0.8, -0.6) + off, "ax": Vector3(0.55 * s, 0.8, 0.2).normalized(), "rx": 0.05, "ry": 0.02, "col": fur},
			{"c": Vector3(0.14 * s, 0.88, -0.57) + off, "ax": Vector3(0.55 * s, 0.8, 0.2).normalized(), "rx": 0.035, "ry": 0.014, "col": fur},
			{"c": Vector3(0.17 * s, 0.95, -0.55) + off, "ax": Vector3(0.55 * s, 0.8, 0.2).normalized(), "rx": 0.008, "ry": 0.004, "col": fur},
		], 8)
	hf.generate_normals()
	var head_fur := hf.commit()

	var hb := SurfaceTool.new()
	hb.begin(Mesh.PRIMITIVE_TRIANGLES)
	# клыки
	for s in [1.0, -1.0]:
		var t0 := Vector3(0.075 * s, 0.54, -0.8) + off
		var t1 := Vector3(0.1 * s, 0.58, -0.88) + off
		var t2 := Vector3(0.145 * s, 0.67, -0.92) + off
		_tube(hb, t0, t1, 0.023, 0.017, 3, 7, bone)
		_tube(hb, t1, t2, 0.017, 0.005, 4, 7, bone)
		_tube(hb, Vector3(0.06 * s, 0.55, -0.82) + off, Vector3(0.07 * s, 0.53, -0.86) + off, 0.014, 0.01, 2, 6, bone)
	hb.generate_normals()
	var head_bone := hb.commit()

	var he := SurfaceTool.new()
	he.begin(Mesh.PRIMITIVE_TRIANGLES)
	_sphere(he, Vector3(0.13, 0.7, -0.72) + off, 0.026, 8, Color.WHITE)
	_sphere(he, Vector3(-0.13, 0.7, -0.72) + off, 0.026, 8, Color.WHITE)
	he.generate_normals()
	var head_eye := he.commit()

	head_mesh = MeshInstance3D.new()
	head_mesh.name = "HeadMesh"
	head_mesh.mesh = _merge([head_fur, head_bone, head_eye], [fur_mat, bone_mat, eye_mat])
	head_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	head_unit.add_child(head_mesh)

	var hips := [
		Vector3(0.17, 0.62, -0.3), Vector3(-0.17, 0.62, -0.3),
		Vector3(0.18, 0.62, 0.4), Vector3(-0.18, 0.62, 0.4),
	]
	_make_legs(hips)


func _make_legs(hips: Array) -> void:
	leg_pivots.clear()
	for i in 4:
		var pivot := Node3D.new()
		pivot.name = "LegPivot%d" % i
		pivot.position = hips[i]
		body_root.add_child(pivot)
		leg_pivots.append(pivot)


# ================================================================= коллизия и хитбоксы
func _build_collision_and_hitboxes() -> void:
	main_shape = CollisionShape3D.new()
	var box := BoxShape3D.new()
	var sh_pos: Vector3
	var sh_size: Vector3
	if animal_type == "deer":
		sh_pos = Vector3(0, 0.78, 0.05)
		sh_size = Vector3(0.66, 1.48, 1.55)
	else:
		sh_pos = Vector3(0, 0.5, 0.0)
		sh_size = Vector3(0.72, 1.0, 1.35)
	box.size = sh_size
	main_shape.shape = box
	main_shape.position = sh_pos
	body_root.add_child(main_shape)
	collision_layer = L_ANIMAL
	collision_mask = L_WORLD

	var regions: Array
	if animal_type == "deer":
		regions = [
			{"region": "brain", "pos": Vector3(0, 1.6, -1.05), "r": 0.115},
			{"region": "heart", "pos": Vector3(0.02, 0.97, -0.44), "r": 0.16},
			{"region": "lungs", "pos": Vector3(0.0, 1.04, -0.3), "r": 0.24},
			{"region": "lungs", "pos": Vector3(0.0, 1.04, -0.14), "r": 0.24},
			{"region": "body", "pos": Vector3(0, 1.05, 0.35), "r": 0.0},
		]
	else:
		regions = [
			{"region": "brain", "pos": Vector3(0, 0.66, -0.64), "r": 0.12},
			{"region": "heart", "pos": Vector3(0.0, 0.6, -0.36), "r": 0.15},
			{"region": "lungs", "pos": Vector3(0.1, 0.65, -0.24), "r": 0.21},
			{"region": "lungs", "pos": Vector3(-0.1, 0.65, -0.24), "r": 0.21},
			{"region": "body", "pos": Vector3(0, 0.66, 0.25), "r": 0.0},
		]
	for reg in regions:
		var area := Area3D.new()
		area.name = "Hit_%s" % reg["region"]
		area.collision_layer = L_HITBOX
		area.collision_mask = 0
		area.monitoring = false
		area.monitorable = true
		var cs := CollisionShape3D.new()
		var r: float = reg["r"]
		if r > 0.0:
			var sph := SphereShape3D.new()
			sph.radius = r
			cs.shape = sph
			cs.position = reg["pos"]
		else:
			var bx := BoxShape3D.new()
			if animal_type == "deer":
				bx.size = Vector3(0.7, 0.78, 1.15)
				cs.position = Vector3(0, 1.04, 0.32)
			else:
				bx.size = Vector3(0.76, 0.72, 1.05)
				cs.position = Vector3(0, 0.66, 0.24)
			cs.shape = bx
		area.add_child(cs)
		area.set_meta("region", reg["region"])
		body_root.add_child(area)
		hitbox_areas.append(area)


func _build_navigation() -> void:
	nav = NavigationAgent3D.new()
	nav.name = "NavAgent"
	nav.radius = 0.5
	nav.height = 1.7
	nav.path_desired_distance = 1.4
	nav.target_desired_distance = 2.2
	add_child(nav)


# ================================================================= состояние и ИИ
func _enter(new_state: int) -> void:
	state = new_state
	state_timer = 0.0
	if new_state == State.FEED or new_state == State.WALK:
		grazing = false


func hear_gunshot(pos: Vector3, loudness: float) -> void:
	if state == State.DEAD:
		return
	var d := global_position.distance_to(pos)
	var range_max := 140.0
	if d > range_max:
		return
	var add := loudness * (1.0 - d / range_max) * 2.6
	alertness = minf(3.0, alertness + add)
	detect_level = minf(3.0, detect_level + add * 0.8)
	last_stimulus = pos
	has_stimulus = true
	if add > 1.1 and state != State.PANIC and stamina > 14.0:
		_start_panic()
	elif state in [State.FEED, State.WALK]:
		_enter(State.ALERT)
	elif state == State.WOUNDED and add > 0.8 and stamina > 14.0:
		_start_panic()


func _start_panic() -> void:
	if not has_stimulus:
		last_stimulus = player.global_position if player != null else global_position
		has_stimulus = true
	var away := global_position - last_stimulus
	away.y = 0.0
	if away.length() < 1.0:
		away = -global_transform.basis.z
	away = away.normalized()
	flee_target = global_position + away * 75.0
	flee_target.y = _ground_height(flee_target)
	nav_dirty = true
	flee_timer = 0.0
	_enter(State.PANIC)


func _ground_height(p: Vector3) -> float:
	return WorldScriptRef.height_at(p.x, p.z)


const WorldScriptRef := preload("res://scripts/WorldAndNature.gd")


func _pick_wander_target() -> void:
	for i in 12:
		var ang := rng.randf_range(0.0, TAU)
		var dist := rng.randf_range(12.0, 65.0)
		var p := global_position + Vector3(cos(ang) * dist, 0.0, sin(ang) * dist)
		var h: float = WorldScriptRef.height_at(p.x, p.z)
		if h < WorldScriptRef.WATER_LEVEL + 0.5:
			continue
		var n: Vector3 = WorldScriptRef.normal_at(p.x, p.z)
		if n.y < 0.72:
			continue
		wander_target = p
		wander_target.y = _ground_height(p)
		nav_dirty = true
		return
	wander_target = global_position
	nav_dirty = true


func _steer(target: Vector3) -> Vector3:
	var direct := target - global_position
	direct.y = 0.0
	if direct.length() < 2.2:
		return Vector3.ZERO
	if nav_dirty or nav.target_position.distance_to(target) > 4.0:
		nav.target_position = target
		nav_dirty = false
	var np: Vector3 = nav.get_next_path_position()
	var to := np - global_position
	to.y = 0.0
	if to.length() < 0.8:
		return direct.normalized()
	return to.normalized()


func _max_speed() -> float:
	if animal_type == "deer":
		return DEER_SPEED_PANIC
	return BOAR_SPEED_PANIC


func _walk_speed() -> float:
	if animal_type == "deer":
		return DEER_SPEED_WALK
	return BOAR_SPEED_WALK


func _trot_speed() -> float:
	if animal_type == "deer":
		return DEER_SPEED_TROT
	return BOAR_SPEED_TROT


func _physics_process(delta: float) -> void:
	state_timer += delta
	var desired := Vector3.ZERO
	var speed := 0.0

	match state:
		State.FEED:
			if grazing:
				speed = 0.0
				graze_timer -= delta
				if graze_timer <= 0.0:
					grazing = false
					_pick_wander_target()
			else:
				speed = _walk_speed() * 0.75
				desired = _steer(wander_target)
				if desired == Vector3.ZERO or global_position.distance_to(wander_target) < 3.0:
					grazing = true
					graze_timer = rng.randf_range(4.0, 9.0)
					wander_target = global_position
			if state_timer > 30.0:
				_pick_wander_target()
				state_timer = 0.0
		State.WALK:
			speed = _walk_speed()
			desired = _steer(wander_target)
			if desired == Vector3.ZERO or state_timer > rng.randf_range(18.0, 30.0):
				_pick_wander_target()
				state_timer = 0.0
		State.ALERT:
			speed = 0.0
			if state_timer > rng.randf_range(7.0, 11.0):
				enter_calm()
		State.PANIC:
			speed = _max_speed() * (0.75 + 0.25 * stamina / 100.0)
			flee_timer -= delta
			if flee_timer <= 0.0 or global_position.distance_to(flee_target) < 6.0:
				flee_timer = 4.0
				_recompute_flee()
			desired = _steer(flee_target)
			stamina -= 8.5 * delta
			if stamina < 8.0:
				_enter(State.EXHAUST)
			elif player != null:
				var dp := global_position.distance_to(player.global_position)
				if state_timer > 16.0 and dp > 120.0:
					enter_calm()
		State.WOUNDED:
			var threat := false
			if player != null:
				var dp2 := global_position.distance_to(player.global_position)
				threat = detect_level > 0.6 or dp2 < 55.0
			if threat:
				speed = _trot_speed() * 0.72
				var away := global_position - last_stimulus
				away.y = 0.0
				if away.length() < 1.0:
					away = -global_transform.basis.z
				if state_timer > 3.0 or flee_target.distance_to(global_position) < 5.0:
					flee_target = global_position + away.normalized() * 45.0
					flee_target.y = _ground_height(flee_target)
					nav_dirty = true
					state_timer = 0.0
				desired = _steer(flee_target)
			else:
				speed = _walk_speed() * 0.4
				if grazing:
					speed = 0.0
					graze_timer -= delta
					if graze_timer <= 0.0:
						grazing = false
				elif global_position.distance_to(wander_target) < 3.0:
					grazing = true
					graze_timer = rng.randf_range(3.0, 7.0)
				else:
					desired = _steer(wander_target)
				if player != null and global_position.distance_to(player.global_position) > 110.0:
					bleeding = maxf(0.0, bleeding - 0.3 * delta)
					health = minf(max_health, health + 1.2 * delta)
					if bleeding < 0.2 and health > max_health * 0.35:
						enter_calm()
			health -= bleeding * 0.5 * delta
			stamina = minf(100.0, stamina + 4.0 * delta)
			if health <= 0.0:
				_die()
		State.EXHAUST:
			speed = _walk_speed() * 0.7
			desired = _steer(wander_target)
			stamina = minf(100.0, stamina + 9.0 * delta)
			if stamina > 60.0:
				if detect_level > 0.4:
					_enter(State.ALERT)
				else:
					_enter(State.WALK)
					_pick_wander_target()
		State.DEAD:
			speed = 0.0
			desired = Vector3.ZERO

	if state != State.DEAD:
		var target_vel := desired * speed
		var k := 1.0 - exp(-6.0 * delta)
		if desired.length_squared() > 0.001:
			velocity.x = lerpf(velocity.x, target_vel.x, k)
			velocity.z = lerpf(velocity.z, target_vel.z, k)
		else:
			velocity.x = lerpf(velocity.x, 0.0, 1.0 - exp(-8.0 * delta))
			velocity.z = lerpf(velocity.z, 0.0, 1.0 - exp(-8.0 * delta))
		velocity.y -= 20.0 * delta
		move_and_slide()
		_face_movement(delta)
		_update_gait(delta)
		_update_bleeding_tracks(delta)
	else:
		velocity = Vector3.ZERO

	sense_acc += delta
	if sense_acc > 0.26 + sense_offset * 0.1:
		var dt := sense_acc
		sense_acc = 0.0
		_sense(dt)


func enter_calm() -> void:
	alertness = minf(alertness, 0.5)
	detect_level = minf(detect_level, 0.35)
	if player != null and global_position.distance_to(player.global_position) < 70.0:
		_enter(State.ALERT)
		return
	if state == State.PANIC or state == State.EXHAUST or state == State.ALERT:
		_enter(State.WALK if rng.randf() > 0.35 else State.FEED)
		_pick_wander_target()


func _recompute_flee() -> void:
	if player != null:
		last_stimulus = player.global_position
	var away := global_position - last_stimulus
	away.y = 0.0
	if away.length() < 1.0:
		away = -global_transform.basis.z
	away = away.normalized()
	var lateral := Vector3(-away.z, 0.0, away.x) * rng.randf_range(-0.5, 0.5)
	var target := global_position + (away + lateral).normalized() * 70.0
	var h: float = WorldScriptRef.height_at(target.x, target.z)
	if h < WorldScriptRef.WATER_LEVEL + 0.4:
		target = global_position + away * -40.0
		if WorldScriptRef.height_at(target.x, target.z) < WorldScriptRef.WATER_LEVEL + 0.4:
			target = global_position
	flee_target = target
	flee_target.y = _ground_height(target)
	nav_dirty = true


func _face_movement(delta: float) -> void:
	var face := Vector3.ZERO
	if state == State.ALERT and has_stimulus:
		face = last_stimulus - global_position
	elif state == State.PANIC or state == State.WOUNDED:
		face = Vector3(velocity.x, 0, velocity.z)
		if face.length() < 0.3 and has_stimulus:
			face = last_stimulus - global_position
	else:
		face = Vector3(velocity.x, 0, velocity.z)
	face.y = 0.0
	if face.length() < 0.05:
		return
	var target_yaw := atan2(-face.x, -face.z)
	rotation.y = lerp_angle(rotation.y, target_yaw, 1.0 - exp(-7.0 * delta))


func _update_gait(delta: float) -> void:
	var hspeed := Vector2(velocity.x, velocity.z).length()
	var norm := clampf(hspeed / _max_speed(), 0.0, 1.0)
	var cadence := lerpf(3.0, 7.5, norm)
	gait_phase += cadence * delta
	var swing := lerpf(0.32, 0.95, norm)
	if state == State.WOUNDED:
		swing *= 0.72
	var offsets := [0.0, PI, PI, 0.0]
	for i in 4:
		var pivot: Node3D = leg_pivots[i]
		var s := swing * sin(gait_phase + offsets[i])
		if state == State.WOUNDED and i == 0:
			s *= 0.35
		pivot.rotation.x = s
	var bob := absf(sin(gait_phase * 2.0)) * 0.05 * norm
	var dip := -0.07 if (grazing and state == State.FEED) else 0.0
	var gather := sin(gait_phase) * 0.1 * norm
	var k2 := 1.0 - exp(-7.0 * delta)
	body_root.position.y = lerpf(body_root.position.y, bob + dip, k2)
	body_root.position.x = lerpf(body_root.position.x, 0.0, k2)
	body_root.position.z = gather
	body_root.rotation.x = sin(gait_phase) * 0.06 * norm
	body_root.rotation.z = (sin(gait_phase) * 0.05 if state == State.WOUNDED else 0.0)
	_update_head(delta, hspeed)


func _update_head(delta: float, hspeed: float) -> void:
	if head_unit == null:
		return
	match state:
		State.FEED:
			if grazing:
				neck_target_x = -0.85
				neck_target_y = sin(Time.get_ticks_msec() / 1000.0 * 0.7) * 0.12
				neck_target_z = 0.03
			else:
				neck_target_x = -0.05
				neck_target_y = sin(Time.get_ticks_msec() / 1000.0 * 0.35 + 1.0) * 0.35
				neck_target_z = 0.0
		State.WALK:
			neck_target_x = -0.08
			neck_target_y = sin(Time.get_ticks_msec() / 1000.0 * 0.5) * 0.2
			neck_target_z = 0.0
		State.ALERT:
			neck_target_x = 0.12
			neck_target_z = -0.02
			if has_stimulus and player != null:
				var to_s := last_stimulus - global_position
				var fwd := -global_transform.basis.z
				var ang := atan2(fwd.cross(to_s).y, fwd.dot(to_s))
				neck_target_y = clampf(ang, -1.0, 1.0)
			else:
				neck_target_y = sin(Time.get_ticks_msec() / 1000.0 * 0.9) * 0.5
		State.PANIC, State.EXHAUST:
			neck_target_x = -0.18
			neck_target_y = 0.0
			neck_target_z = -0.06
		State.WOUNDED:
			neck_target_x = -0.3 if hspeed < 1.0 else -0.1
			neck_target_y = 0.0
			neck_target_z = 0.0
		State.DEAD:
			neck_target_x = 0.35
			neck_target_y = 0.15
			neck_target_z = 0.0
	var k := 1.0 - exp(-6.5 * delta)
	head_cur.x = lerpf(head_cur.x, neck_target_x, k)
	head_cur.y = lerpf(head_cur.y, neck_target_y, k)
	head_cur.z = lerpf(head_cur.z, neck_target_z, k)
	ear_timer -= delta
	if ear_timer <= 0.0:
		ear_timer = rng.randf_range(1.5, 5.0)
		ear_target = rng.randf_range(-0.07, 0.07)
	ear_off = lerpf(ear_off, ear_target, 1.0 - exp(-11.0 * delta))
	head_unit.rotation = head_cur + Vector3(0.0, 0.0, ear_off)


func _update_bleeding_tracks(delta: float) -> void:
	if state == State.DEAD:
		return
	var hspeed := Vector2(velocity.x, velocity.z).length()
	if bleeding > 0.2 and hspeed > 0.5:
		track_acc += hspeed * delta
		hoof_acc += hspeed * delta
		var sev := severity_label()
		if track_acc > 1.1:
			track_acc = 0.0
			if world != null and world.has_method("add_blood_track"):
				world.add_blood_track(global_position, sev)
		if hoof_acc > 1.6:
			hoof_acc = 0.0
			hoof_side = -hoof_side
			if world != null and world.has_method("add_hoof_track"):
				var right := global_transform.basis.x * hoof_side * 0.14
				world.add_hoof_track(global_position + right, -global_transform.basis.z, sev)


func severity_label() -> String:
	if bleeding > 1.5:
		return "тяжёлое ранение"
	if bleeding > 0.7:
		return "среднее ранение"
	return "лёгкое ранение"


# ================================================================= органы чувств
func _sense(dt: float) -> void:
	if state == State.DEAD or player == null:
		return
	var pp: Vector3 = player.camera.global_position
	var eye: Vector3
	if animal_type == "deer":
		eye = head_unit.global_transform * Vector3(0, 0.48, -0.42)
	else:
		eye = head_unit.global_transform * Vector3(0, 0.1, -0.5)
	var to_p := pp - eye
	var d := to_p.length()

	# --- обоняние: ветер дует от охотника к зверю ---
	if world != null and world.has_method("get_wind"):
		var wind: Vector3 = world.get_wind()
		var wh := Vector3(wind.x, 0.0, wind.z)
		if wh.length() > 0.7:
			var downwind := wh.normalized().dot(-to_p.normalized())
			if downwind > 0.72 and d < SMELL_RANGE:
				detect_level += dt * 3.0 * (1.0 - d / SMELL_RANGE) * clampf(wh.length() / 3.0, 0.4, 1.5)
				last_stimulus = player.global_position
				has_stimulus = true
		elif d < 20.0:
			detect_level += dt * 1.1

	# --- зрение: конус + рейкаст препятствий ---
	var view_range := 75.0
	if state == State.FEED:
		view_range = 45.0
	if state == State.ALERT or state == State.PANIC:
		view_range = 105.0
	if d < view_range:
		var fwd := -global_transform.basis.z
		var dir_n := to_p.normalized()
		var cosang := fwd.dot(dir_n)
		if cosang > cos(deg_to_rad(58.0)) or d < 10.0:
			var q := PhysicsRayQueryParameters3D.create(eye, pp, L_WORLD | 2, [get_rid()])
			var r := get_world_3d().direct_space_state.intersect_ray(q)
			var clear := r.is_empty() or r.collider == player
			if clear:
				var vis: float = 0.8
				if player.has_method("get"):
					vis = player.get("visibility_level")
				var rate := (0.95 - clampf(vis, 0.0, 1.0) * 0.72) * (1.0 - d / view_range) * 2.1
				if player.get("aiming"):
					rate *= 1.15
				detect_level += dt * maxf(rate, 0.05)
				last_stimulus = player.global_position
				has_stimulus = true

	# --- слух ---
	var noise: float = 0.0
	if player.has_method("get_total_noise"):
		noise = player.get_total_noise()
	if noise > 0.05:
		var hear_range := 8.0 + noise * 58.0
		if d < hear_range:
			alertness = minf(3.0, alertness + dt * noise * 2.4 * (1.0 - d / hear_range))
			if noise > 0.5:
				last_stimulus = player.global_position
				has_stimulus = true

	# --- близкое обнаружение ---
	if d < 7.0:
		detect_level += dt * 2.5
		last_stimulus = player.global_position
		has_stimulus = true

	detect_level = clampf(detect_level - dt * 0.3, 0.0, 3.0)
	alertness = clampf(alertness - dt * 0.12, 0.0, 3.0)

	# --- переходы ---
	if state in [State.FEED, State.WALK, State.ALERT]:
		if (detect_level > 1.4 or alertness > 1.9) and stamina > 14.0:
			_start_panic()
		elif (detect_level > 0.5 or alertness > 0.7) and state in [State.FEED, State.WALK]:
			_enter(State.ALERT)
	elif state == State.WOUNDED:
		if detect_level > 1.6 and stamina > 18.0:
			_start_panic()


# ================================================================= урон и смерть
func apply_hit(region: String, dmg: float, _dir: Vector3, _pos: Vector3) -> void:
	if state == State.DEAD:
		return
	last_hit_region = region
	match region:
		"brain":
			health = 0.0
		"heart":
			bleeding = maxf(bleeding, 2.2)
			health -= 70.0
		"lungs":
			bleeding = maxf(bleeding, 1.5)
			health -= dmg
		"body":
			health -= dmg
			if rng.randf() < 0.4:
				bleeding = maxf(bleeding, 0.6)
	if health <= 0.0:
		_die()
		return
	alertness = 3.0
	detect_level = maxf(detect_level, 1.3)
	if player != null:
		last_stimulus = player.global_position
		has_stimulus = true
	if state != State.PANIC:
		if health < max_health * 0.55 or bleeding > 0.5:
			_enter(State.WOUNDED)
			_recompute_flee()
		else:
			_enter(State.ALERT)
	wounded.emit(self, severity_label())


func _die() -> void:
	if state == State.DEAD:
		return
	_enter(State.DEAD)
	velocity = Vector3.ZERO
	collision_layer = 0
	for a in hitbox_areas:
		a.monitorable = false
	var mult := 1.0
	match last_hit_region:
		"brain":
			mult = 1.45
		"heart":
			mult = 1.35
		"lungs":
			mult = 1.08
	var trophy: Dictionary
	if animal_type == "deer":
		var tines := antler_tines + rng.randi_range(0, 2)
		var base := 58 + tines * 11 + rng.randi_range(0, 16)
		trophy = {
			"name": "Благородный олень",
			"score": int(base * mult),
			"region": last_hit_region,
			"tines": tines,
		}
	else:
		var base2 := int(46.0 * size_k + rng.randi_range(0, 26))
		trophy = {
			"name": "Кабан",
			"score": int(base2 * mult),
			"region": last_hit_region,
			"weight": int(60.0 * size_k + rng.randf_range(0.0, 30.0)),
		}
	died.emit(self, trophy)


func _process(delta: float) -> void:
	if state == State.DEAD:
		death_t = minf(1.0, death_t + delta / 1.4)
		var e := death_t * death_t * (3.0 - 2.0 * death_t)
		body_root.rotation.z = lerpf(0.0, 1.5 * death_dir, e)
		body_root.position.y = lerpf(0.0, 0.42, e)
		body_root.position.x = lerpf(0.0, -0.35 * death_dir, e)
		corpse_timer += delta
		if corpse_timer > 85.0:
			body_root.position.y -= delta * 0.08
			if corpse_timer > 100.0:
				queue_free()
		return
