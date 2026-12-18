extends Node3D
## MasterWeaponAndBallistics.gd — процедурный viewmodel охотничьей винтовки (SurfaceTool + PBR-шейдеры):
## кованый ствол с ДТК, ствольная коробка, скользящий затвор, ореховый приклад с резиновым
## затыльником, планка Пикатинни и оптика с линзами. Инерция оружия, покачивание при ходьбе,
## дыхательная «восьмерка», жесткая отдача, анимация затвора с вылетом гильзы, вспышка,
## оптический прицел с параллаксом и мил-дотами, а также внешняя баллистика через Bullet3D.

signal fired(pos: Vector3, dir: Vector3, loudness: float)
signal sfx(kind: String)

const BulletScript := preload("res://scripts/Bullet3D.gd")

const BASE_FOV := 76.0
const SCOPE_FOV := 13.0
const MAG_SIZE := 5
const BOLT_TIME := 0.92
const RELOAD_TIME := 2.15

var world: Node = null
var controller: Node = null
var main_ref: Node = null
var camera: Camera3D = null

var body_mesh: MeshInstance3D
var bolt_mesh: MeshInstance3D
var muzzle: Node3D
var eject_port: Node3D
var flash_light: OmniLight3D
var flash_particles: GPUParticles3D
var scope_overlay: MeshInstance3D
var overlay_mat: ShaderMaterial
var casing_mesh: ArrayMesh
var casing_mat: ShaderMaterial
var steel_mat: ShaderMaterial
var wood_mat: ShaderMaterial

var fire_held := false
var aim_held := false
var aiming := false
var aim_blend := 0.0
var ammo := MAG_SIZE
var reloading := false
var reload_t := 0.0
var bolt_active := false
var bolt_t := 0.0
var bolt_ejected := false
var fire_cooldown := 0.0

var sway_impulse := Vector2.ZERO
var sway_off := Vector2.ZERO
var sway_vel := Vector2.ZERO
var breath_t := 0.0
var vm_recoil := 0.0
var vm_recoil_vel := 0.0
var vm_yaw := 0.0
var vm_yaw_vel := 0.0
var reload_dip := 0.0

const BASE_POS := Vector3(0.155, -0.158, -0.26)
const BASE_ROT := Vector3(-0.012, 0.03, 0.0)


func setup(w: Node, c: Node, m: Node) -> void:
	world = w
	controller = c
	main_ref = m


func _ready() -> void:
	camera = get_parent() as Camera3D
	if camera != null:
		camera.fov = BASE_FOV
	_build_materials()
	_build_viewmodel()
	_build_bolt()
	_build_muzzle_fx()
	_build_scope_overlay()
	_build_casing()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var mm := event as InputEventMouseMotion
		sway_impulse += mm.relative * 0.00042
		sway_impulse = sway_impulse.limit_length(0.055)
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			fire_held = mb.pressed
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			aim_held = mb.pressed
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_R:
			_try_reload()


func _process(delta: float) -> void:
	fire_cooldown = maxf(0.0, fire_cooldown - delta)
	_update_aim(delta)
	_update_sway(delta)
	_update_bolt(delta)
	_update_reload(delta)
	if fire_held and can_fire():
		_fire()
	_update_flash(delta)
	_update_overlay(delta)


func can_fire() -> bool:
	return not bolt_active and not reloading and ammo > 0 and fire_cooldown <= 0.0 and world != null


func _update_aim(delta: float) -> void:
	aiming = aim_held and not reloading and not bolt_active and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	if controller != null:
		controller.aiming = aiming
	var target := 1.0 if aiming else 0.0
	var rate := 8.5 if aiming else 6.5
	aim_blend = lerpf(aim_blend, target, 1.0 - exp(-rate * delta))
	if camera != null:
		camera.fov = lerpf(BASE_FOV, SCOPE_FOV, aim_blend)
	if scope_overlay != null:
		scope_overlay.visible = aim_blend > 0.02


func _update_sway(delta: float) -> void:
	sway_impulse = sway_impulse.lerp(Vector2.ZERO, 1.0 - exp(-7.0 * delta))
	sway_vel += (-sway_off * 62.0 - sway_vel * 10.5) * delta
	sway_off += sway_vel * delta
	sway_off += sway_impulse * delta * 34.0
	var hspeed := 0.0
	var on_floor := false
	if controller != null:
		hspeed = controller.get_horizontal_speed()
		on_floor = controller.is_on_floor()
	var bob_t := hspeed * delta
	var bob := Vector3.ZERO
	if on_floor and hspeed > 0.4:
		var amp := clampf(hspeed / 5.5, 0.0, 1.0) * (0.3 if aim_blend > 0.5 else 1.0)
		bob_t = Time.get_ticks_msec() / 1000.0 * (4.0 + hspeed * 1.6)
		bob = Vector3(sin(bob_t) * 0.012, -absf(sin(bob_t * 2.0)) * 0.009, 0.0) * amp
	var pulse := 70.0
	var holding := false
	var breath_left := 1.0
	if controller != null:
		pulse = controller.pulse
		holding = controller.holding_breath
		breath_left = controller.breath_left
	breath_t += delta * (0.85 + (pulse - 68.0) / 130.0)
	var breath_amp := 0.006 * (0.3 if holding else 1.0) * (0.75 + breath_left * 0.45) * (1.0 - aim_blend * 0.35)
	var breath := Vector3(sin(breath_t) * breath_amp, sin(breath_t * 2.0) * breath_amp * 0.55, 0.0)
	var breath_rot := Vector3(sin(breath_t * 2.0) * breath_amp * 1.1, sin(breath_t) * breath_amp * 1.6, 0.0)
	var kick := Vector3(0, 0, vm_recoil * 0.06)
	var pos := BASE_POS
	pos += Vector3(sway_off.x, sway_off.y, 0.0) * (0.45 if aim_blend > 0.5 else 1.0)
	pos += bob + breath + kick
	pos.y -= reload_dip * 0.075
	var rot := BASE_ROT
	rot.x += vm_recoil * 0.85 + breath_rot.x + sway_off.y * 1.4
	rot.y += vm_yaw + breath_rot.y - sway_off.x * 1.4
	rot.z += sway_off.x * 0.8
	rot.x += reload_dip * 0.5
	# при прицеливании переносим винтовку на ось камеры
	var t := aim_blend
	var aim_pos := Vector3(lerpf(BASE_POS.x, 0.0, t), lerpf(BASE_POS.y, -0.043, t), lerpf(BASE_POS.z, -0.30, t))
	if t > 0.0:
		pos = pos.lerp(aim_pos, t)
		rot = Vector3(lerpf(rot.x, 0.0, t * 0.85), lerp_angle(rot.y, 0.0, t), lerp_angle(rot.z, 0.0, t))
	position = position.lerp(pos, 1.0 - exp(-22.0 * delta))
	rotation = Vector3(
		lerp_angle(rotation.x, rot.x, 1.0 - exp(-20.0 * delta)),
		lerp_angle(rotation.y, rot.y, 1.0 - exp(-20.0 * delta)),
		lerp_angle(rotation.z, rot.z, 1.0 - exp(-18.0 * delta))
	)


func _update_flash(delta: float) -> void:
	if flash_light != null:
		flash_light.light_energy = maxf(0.0, flash_light.light_energy - delta * 130.0)


func _update_bolt(delta: float) -> void:
	if not bolt_active:
		return
	bolt_t += delta
	var u := clampf(bolt_t / BOLT_TIME, 0.0, 1.0)
	var slide := smoothstep(0.06, 0.38, u) - smoothstep(0.5, 0.9, u)
	var twist := smoothstep(0.02, 0.3, u) - smoothstep(0.55, 0.8, u)
	bolt_mesh.position.z = slide * 0.085
	bolt_mesh.rotation.z = -twist * 1.15
	if not bolt_ejected and u > 0.36:
		bolt_ejected = true
		_eject_casing()
		sfx.emit("bolt")
	if u >= 1.0:
		bolt_active = false
		bolt_t = 0.0
		bolt_ejected = false
		bolt_mesh.position.z = 0.0
		bolt_mesh.rotation.z = 0.0


func _update_reload(delta: float) -> void:
	if not reloading:
		reload_dip = lerpf(reload_dip, 0.0, 1.0 - exp(-9.0 * delta))
		return
	reload_t -= delta
	reload_dip = lerpf(reload_dip, 1.0, 1.0 - exp(-7.0 * delta))
	if reload_t <= 0.0:
		reloading = false
		ammo = MAG_SIZE
		reload_dip = 0.0
		sfx.emit("reload_done")


func _try_reload() -> void:
	if reloading or bolt_active or ammo >= MAG_SIZE:
		return
	reloading = true
	reload_t = RELOAD_TIME
	sfx.emit("reload_start")


func _fire() -> void:
	ammo -= 1
	fire_cooldown = 0.35
	bolt_active = true
	bolt_t = 0.0
	bolt_ejected = false

	var spread := 0.0016 if aim_blend > 0.6 else 0.0042
	var fwd := -camera.global_transform.basis.z
	var right := camera.global_transform.basis.x
	var up := camera.global_transform.basis.y
	var dir := (
		fwd
		+ right * randf_range(-spread, spread)
		+ up * randf_range(-spread, spread)
	).normalized()

	var bullet := BulletScript.new()
	get_tree().current_scene.add_child(bullet)
	bullet.launch(muzzle.global_position, dir, world, controller, main_ref)

	flash_light.light_energy = 16.0
	flash_particles.restart()
	vm_recoil_vel += 42.0
	vm_yaw_vel += randf_range(-7.0, 7.0)
	if controller != null:
		controller.add_recoil(1.75 + randf_range(0.0, 0.55), randf_range(-0.45, 0.45))
	sway_impulse += Vector2(randf_range(-0.008, 0.008), randf_range(-0.014, -0.006))
	fired.emit(muzzle.global_position, dir, 1.0)
	sfx.emit("shot_mech")
	if ammo == 0:
		sfx.emit("dry_after_last")
		_try_reload()


func _update_overlay(delta: float) -> void:
	if scope_overlay == null or overlay_mat == null or camera == null:
		return
	var aspect := 1.777
	var vr := get_viewport().get_visible_rect().size
	if vr.y > 0.0:
		aspect = vr.x / vr.y
	var half_tan := tan(deg_to_rad(maxf(camera.fov, 0.1) * 0.5))
	var scope_r := 0.5 * tan(deg_to_rad(SCOPE_FOV * 0.5)) / maxf(half_tan, 0.0001)
	var par := Vector2(-sway_off.x, sway_off.y) * 1.6
	par.x += sin(breath_t * 2.0) * 0.0016
	par.y += sin(breath_t) * 0.0022
	overlay_mat.set_shader_parameter("alpha", aim_blend)
	overlay_mat.set_shader_parameter("aspect", aspect)
	overlay_mat.set_shader_parameter("scope_r", scope_r)
	overlay_mat.set_shader_parameter("center", Vector2(0.5, 0.5) + par)
	scope_overlay.position = Vector3(0.0, 0.0, -0.1)


# ================================================================= материалы
func _pbr(cfg: Dictionary) -> ShaderMaterial:
	var m := ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx, diffuse_burley;
uniform vec4 albedo : source_color = vec4(1.0);
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float roughness : hint_range(0.0, 1.0) = 0.8;
uniform sampler2D detail_tex : source_color, repeat_enable;
uniform vec2 detail_scale = vec2(1.0);
uniform float detail_amount : hint_range(0.0, 1.0) = 0.0;
void fragment() {
	vec3 base = albedo.rgb;
	if (detail_amount > 0.0) {
		vec3 d = texture(detail_tex, UV * detail_scale).rgb;
		base = mix(base, base * (0.5 + d), detail_amount);
	}
	ALBEDO = base;
	METALLIC = metallic;
	ROUGHNESS = roughness;
	SPECULAR = 0.5;
}
"""
	m.shader = sh
	m.set_shader_parameter("albedo", cfg.get("albedo", Color.WHITE))
	m.set_shader_parameter("metallic", cfg.get("metallic", 0.0))
	m.set_shader_parameter("roughness", cfg.get("roughness", 0.8))
	m.set_shader_parameter("detail_tex", cfg.get("detail", _tex_flat(Color(0.5, 0.5, 0.5))))
	m.set_shader_parameter("detail_scale", cfg.get("detail_scale", Vector2(1, 1)))
	m.set_shader_parameter("detail_amount", cfg.get("detail_amount", 0.0))
	return m


func _tex_flat(c: Color) -> ImageTexture:
	var img := Image.create(4, 4, false, Image.FORMAT_RGBA8)
	img.fill(c)
	return ImageTexture.create_from_image(img)


func _tex_scratches() -> ImageTexture:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_PERLIN
	n.seed = 808
	n.frequency = 0.09
	var img := Image.create(128, 128, false, Image.FORMAT_RGBA8)
	for y in 128:
		for x in 128:
			var v := n.get_noise_2d(float(x) * 0.35, float(y) * 4.0) * 0.5 + 0.5
			var streak := 0.5
			if v > 0.72:
				streak = 0.95
			elif v > 0.62:
				streak = 0.68
			var g := streak * (0.85 + 0.3 * (n.get_noise_2d(x * 1.5, y * 1.5) * 0.5 + 0.5))
			img.set_pixel(x, y, Color(clampf(g, 0, 1), clampf(g, 0, 1), clampf(g * 1.02, 0, 1), 1.0))
	return ImageTexture.create_from_image(img)


func _tex_wood() -> ImageTexture:
	var n := FastNoiseLite.new()
	n.noise_type = FastNoiseLite.TYPE_SIMPLEX
	n.seed = 424
	n.frequency = 0.05
	n.fractal_octaves = 4
	var img := Image.create(128, 128, false, Image.FORMAT_RGBA8)
	for y in 128:
		for x in 128:
			var warp := n.get_noise_2d(x, y) * 6.0
			var ring := 0.5 + 0.5 * sin(float(y) * 0.55 + warp + sin(float(x) * 0.08) * 2.0)
			var grain := n.get_noise_2d(float(x) * 0.4, float(y) * 3.0) * 0.5 + 0.5
			var g := 0.35 + ring * 0.45 + grain * 0.2
			img.set_pixel(x, y, Color(clampf(g, 0, 1), clampf(g * 0.82, 0, 1), clampf(g * 0.6, 0, 1), 1.0))
	return ImageTexture.create_from_image(img)


func _build_materials() -> void:
	steel_mat = _pbr({
		"albedo": Color(0.13, 0.14, 0.16),
		"metallic": 0.96,
		"roughness": 0.36,
		"detail": _tex_scratches(),
		"detail_amount": 0.55,
		"detail_scale": Vector2(3.0, 1.4),
	})
	wood_mat = _pbr({
		"albedo": Color(0.36, 0.19, 0.09),
		"metallic": 0.0,
		"roughness": 0.34,
		"detail": _tex_wood(),
		"detail_amount": 0.8,
		"detail_scale": Vector2(2.2, 0.7),
	})


# ================================================================= геометрия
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
			var chamfer := 1.0
			var ca := absf(cos(a))
			var sa := absf(sin(a))
			if ring.get("oct", false):
				chamfer = 1.0 / maxf(ca + sa, 0.35) * 0.78
			var off := (side * cos(a) * rx * chamfer + up2 * sin(a) * ry * chamfer)
			st.set_color(col)
			st.set_uv(Vector2(float(j) / float(radial), float(i) / float(count - 1)))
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
	var rings := segs
	var tmp := SurfaceTool.new()
	tmp.begin(Mesh.PRIMITIVE_TRIANGLES)
	var start := 0
	for i in rings + 1:
		var phi := PI * float(i) / float(rings)
		var y := cos(phi) * r
		var rr := sin(phi) * r
		for j in segs + 1:
			var th := TAU * float(j) / float(segs)
			var p := center + Vector3(cos(th) * rr, y, sin(th) * rr)
			tmp.set_color(col)
			tmp.set_uv(Vector2(float(j) / float(segs), float(i) / float(rings)))
			tmp.add_vertex(p)
	for i in rings:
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
	for j in segs_of_disc + 1:
		var a := TAU * float(j) / float(segs_of_disc)
		var p := center + (side * cos(a) + up2 * sin(a)) * r
		tmp.set_color(col)
		tmp.set_uv(Vector2(cos(a) * 0.5 + 0.5, sin(a) * 0.5 + 0.5))
		tmp.add_vertex(p)
	for j in segs_of_disc:
		tmp.add_index(start)
		tmp.add_index(start + 1 + j)
		tmp.add_index(start + 2 + j)
	var dm := tmp.commit()
	st.append_from(dm, 0, Transform3D.IDENTITY)


const segs_of_disc := 20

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


func _build_viewmodel() -> void:
	var st_steel := SurfaceTool.new()
	st_steel.begin(Mesh.PRIMITIVE_TRIANGLES)
	var st_wood := SurfaceTool.new()
	st_wood.begin(Mesh.PRIMITIVE_TRIANGLES)
	var st_rubber := SurfaceTool.new()
	st_rubber.begin(Mesh.PRIMITIVE_TRIANGLES)
	var st_lens := SurfaceTool.new()
	st_lens.begin(Mesh.PRIMITIVE_TRIANGLES)

	var steel := Color(1, 1, 1, 1)
	var wood := Color(1, 1, 1, 1)
	var rubber := Color(0.75, 0.75, 0.75, 1)

	# ствольная коробка (октаэдр-лофт)
	_loft(st_steel, [
		{"c": Vector3(0, 0, 0.11), "ax": Vector3(0, 0, -1), "rx": 0.024, "ry": 0.03, "oct": true, "col": steel},
		{"c": Vector3(0, 0, 0.04), "ax": Vector3(0, 0, -1), "rx": 0.027, "ry": 0.035, "oct": true, "col": steel},
		{"c": Vector3(0, 0, -0.08), "ax": Vector3(0, 0, -1), "rx": 0.027, "ry": 0.035, "oct": true, "col": steel},
		{"c": Vector3(0, 0, -0.17), "ax": Vector3(0, 0, -1), "rx": 0.024, "ry": 0.032, "oct": true, "col": steel},
	], 8)

	# ствол
	_tube(st_steel, Vector3(0, 0.004, -0.17), Vector3(0, 0.004, -0.60), 0.0145, 0.0118, 6, 10, steel)
	# дульный тормоз-компенсатор
	_tube(st_steel, Vector3(0, 0.004, -0.60), Vector3(0, 0.004, -0.685), 0.0185, 0.0185, 3, 10, steel)
	_tube(st_steel, Vector3(0, 0.004, -0.685), Vector3(0, 0.004, -0.70), 0.015, 0.013, 1, 10, steel)
	# кольца на ДТК
	for i in 3:
		var z0 := -0.615 - float(i) * 0.022
		_tube(st_steel, Vector3(0, 0.004, z0), Vector3(0, 0.004, z0 - 0.008), 0.0205, 0.0205, 1, 10, steel)

	# цевьё (орех)
	_loft(st_wood, [
		{"c": Vector3(0, -0.004, -0.14), "ax": Vector3(0, 0, -1), "rx": 0.03, "ry": 0.036, "oct": true, "col": wood},
		{"c": Vector3(0, -0.006, -0.24), "ax": Vector3(0, 0, -1), "rx": 0.032, "ry": 0.04, "oct": true, "col": wood},
		{"c": Vector3(0, -0.008, -0.36), "ax": Vector3(0, 0, -1), "rx": 0.028, "ry": 0.036, "oct": true, "col": wood},
		{"c": Vector3(0, -0.01, -0.42), "ax": Vector3(0, 0, -1), "rx": 0.02, "ry": 0.026, "oct": true, "col": wood},
	], 8)

	# приклад с падением ложа
	_loft(st_wood, [
		{"c": Vector3(0, -0.006, 0.10), "ax": Vector3(0, 0, -1), "rx": 0.023, "ry": 0.03, "oct": true, "col": wood},
		{"c": Vector3(0, -0.02, 0.20), "ax": Vector3(0, 0, -1), "rx": 0.025, "ry": 0.038, "oct": true, "col": wood},
		{"c": Vector3(0, -0.036, 0.30), "ax": Vector3(0, 0, -1), "rx": 0.028, "ry": 0.05, "oct": true, "col": wood},
		{"c": Vector3(0, -0.05, 0.40), "ax": Vector3(0, 0, -1), "rx": 0.03, "ry": 0.06, "oct": true, "col": wood},
		{"c": Vector3(0, -0.056, 0.445), "ax": Vector3(0, 0, -1), "rx": 0.03, "ry": 0.062, "oct": true, "col": wood},
	], 8)
	# резиновый затыльник
	_loft(st_rubber, [
		{"c": Vector3(0, -0.056, 0.445), "ax": Vector3(0, 0, -1), "rx": 0.031, "ry": 0.063, "oct": true, "col": rubber},
		{"c": Vector3(0, -0.058, 0.475), "ax": Vector3(0, 0, -1), "rx": 0.033, "ry": 0.066, "oct": true, "col": rubber},
		{"c": Vector3(0, -0.058, 0.482), "ax": Vector3(0, 0, -1), "rx": 0.028, "ry": 0.06, "oct": true, "col": rubber},
	], 8)

	# пистолетная рукоять
	_tube(st_wood, Vector3(0, -0.028, 0.055), Vector3(0, -0.115, 0.115), 0.016, 0.019, 5, 8, wood)
	_tube(st_wood, Vector3(0, -0.115, 0.115), Vector3(0, -0.135, 0.13), 0.019, 0.014, 1, 8, wood)

	# спусковая скоба (дуга)
	var prev := Vector3(0, -0.03, -0.005)
	for i in 7:
		var t := float(i + 1) / 7.0
		var ang := lerpf(PI * 1.15, -PI * 0.15, t)
		var p := Vector3(0, -0.03 + sin(ang) * 0.032, 0.035 + cos(ang) * 0.038)
		_tube(st_steel, prev, p, 0.0045, 0.0045, 1, 6, steel)
		prev = p
	# спусковой крючок
	_tube(st_steel, Vector3(0, -0.032, 0.03), Vector3(0, -0.052, 0.042), 0.004, 0.003, 2, 6, steel)

	# планка Пикатинни: основа + насечки
	_loft(st_steel, [
		{"c": Vector3(0, 0.033, 0.06), "ax": Vector3(0, 0, -1), "rx": 0.014, "ry": 0.006, "oct": true, "col": steel},
		{"c": Vector3(0, 0.033, -0.15), "ax": Vector3(0, 0, -1), "rx": 0.014, "ry": 0.006, "oct": true, "col": steel},
	], 4)
	for i in 9:
		var z0 := 0.05 - float(i) * 0.023
		_loft(st_steel, [
			{"c": Vector3(0, 0.038, z0), "ax": Vector3(0, 0, -1), "rx": 0.015, "ry": 0.004, "oct": true, "col": steel},
			{"c": Vector3(0, 0.038, z0 - 0.011), "ax": Vector3(0, 0, -1), "rx": 0.015, "ry": 0.004, "oct": true, "col": steel},
		], 4)

	# оптика: труба, объектив, окуляр, башни, крепления
	_tube(st_steel, Vector3(0, 0.066, -0.055), Vector3(0, 0.066, -0.33), 0.0185, 0.0185, 4, 12, steel)
	_tube(st_steel, Vector3(0, 0.066, -0.33), Vector3(0, 0.066, -0.395), 0.0185, 0.027, 3, 12, steel)
	_tube(st_steel, Vector3(0, 0.066, -0.395), Vector3(0, 0.066, -0.402), 0.027, 0.026, 1, 12, steel)
	_tube(st_steel, Vector3(0, 0.066, -0.055), Vector3(0, 0.066, 0.0), 0.0185, 0.0235, 2, 12, steel)
	_tube(st_steel, Vector3(0, 0.066, 0.0), Vector3(0, 0.066, 0.012), 0.0235, 0.022, 1, 12, steel)
	# башни поправки
	_tube(st_steel, Vector3(0, 0.082, -0.19), Vector3(0, 0.104, -0.19), 0.011, 0.012, 2, 10, steel)
	_tube(st_steel, Vector3(0.017, 0.066, -0.19), Vector3(0.04, 0.066, -0.19), 0.011, 0.012, 2, 10, steel)
	# кольца крепления
	for z0 in [-0.10, -0.27]:
		_loft(st_steel, [
			{"c": Vector3(0, 0.036, z0), "ax": Vector3(0, 0, -1), "rx": 0.02, "ry": 0.016, "oct": true, "col": steel},
			{"c": Vector3(0, 0.05, z0), "ax": Vector3(0, 0, -1), "rx": 0.02, "ry": 0.02, "oct": true, "col": steel},
			{"c": Vector3(0, 0.066, z0), "ax": Vector3(0, 0, -1), "rx": 0.021, "ry": 0.021, "oct": true, "col": steel},
		], 8)

	# линзы (просветлённые)
	var lens_col := Color(0.2, 0.55, 0.5, 1)
	_disc(st_lens, Vector3(0, 0.066, -0.403), 0.0245, Vector3(0, 0, -1), lens_col)
	_disc(st_lens, Vector3(0, 0.066, 0.013), 0.021, Vector3(0, 0, 1), lens_col)

	st_steel.generate_normals()
	st_wood.generate_normals()
	st_rubber.generate_normals()
	st_lens.generate_normals()
	var parts: Array = [
		st_steel.commit(), st_wood.commit(), st_rubber.commit(), st_lens.commit(),
	]
	var lens_mat := ShaderMaterial.new()
	var lsh := Shader.new()
	lsh.code = """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, specular_schlick_ggx;
uniform vec4 tint : source_color = vec4(0.1, 0.3, 0.32, 1.0);
void fragment() {
	ALBEDO = tint.rgb;
	METALLIC = 0.55;
	ROUGHNESS = 0.05;
	SPECULAR = 1.0;
	vec3 v = normalize(VIEW);
	float fres = pow(1.0 - clamp(dot(v, normalize(NORMAL)), 0.0, 1.0), 2.0);
	EMISSION = mix(vec3(0.0), vec3(0.08, 0.28, 0.3), fres) * 0.7;
}
"""
	lens_mat.shader = lsh
	lens_mat.set_shader_parameter("tint", Color(0.1, 0.3, 0.34, 1.0))

	var rubber_mat := _pbr({
		"albedo": Color(0.05, 0.05, 0.055),
		"metallic": 0.0,
		"roughness": 0.95,
	})
	var mesh := _merge(parts, [steel_mat, wood_mat, rubber_mat, lens_mat])
	body_mesh = MeshInstance3D.new()
	body_mesh.name = "WeaponBody"
	body_mesh.mesh = mesh
	body_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(body_mesh)


func _build_bolt() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var col := Color(1, 1, 1, 1)
	_tube(st, Vector3(0, 0.02, 0.07), Vector3(0, 0.02, -0.13), 0.0155, 0.0155, 3, 10, col)
	_tube(st, Vector3(0.014, 0.02, 0.03), Vector3(0.05, -0.006, 0.042), 0.006, 0.0065, 2, 7, col)
	_sphere(st, Vector3(0.056, -0.012, 0.045), 0.0105, 8, col)
	# боек
	_tube(st, Vector3(0, 0.02, 0.07), Vector3(0, 0.02, 0.095), 0.006, 0.005, 1, 7, col)
	st.generate_normals()
	var mesh := st.commit()
	var mats := [steel_mat]
	var final := _merge([mesh], mats)
	bolt_mesh = MeshInstance3D.new()
	bolt_mesh.name = "Bolt"
	bolt_mesh.mesh = final
	bolt_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(bolt_mesh)


func _build_muzzle_fx() -> void:
	muzzle = Node3D.new()
	muzzle.name = "Muzzle"
	muzzle.position = Vector3(0, 0.004, -0.71)
	add_child(muzzle)

	eject_port = Node3D.new()
	eject_port.name = "EjectPort"
	eject_port.position = Vector3(0.03, 0.02, -0.01)
	add_child(eject_port)

	flash_light = OmniLight3D.new()
	flash_light.light_color = Color(1.0, 0.72, 0.35)
	flash_light.light_energy = 0.0
	flash_light.omni_range = 9.0
	flash_light.omni_attenuation = 1.6
	flash_light.shadow_enabled = false
	muzzle.add_child(flash_light)

	flash_particles = GPUParticles3D.new()
	flash_particles.one_shot = true
	flash_particles.explosiveness = 1.0
	flash_particles.amount = 16
	flash_particles.lifetime = 0.09
	flash_particles.local_coords = false
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 0.02
	pm.direction = Vector3(0, 0, -1)
	pm.spread = 32.0
	pm.initial_velocity_min = 5.0
	pm.initial_velocity_max = 14.0
	pm.gravity = Vector3(0, -2.0, 0)
	pm.scale_min = 0.5
	pm.scale_max = 1.7
	var grad := Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.35, 1.0])
	grad.colors = PackedColorArray([
		Color(1, 0.9, 0.55, 1), Color(1, 0.55, 0.16, 0.9), Color(0.9, 0.2, 0.03, 0.0),
	])
	pm.color_ramp = grad
	flash_particles.process_material = pm

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var pts := PackedVector3Array()
	var uvs := PackedVector2Array()
	pts.append(Vector3.ZERO)
	uvs.append(Vector2(0.5, 0.5))
	var n := 12
	for i in n + 1:
		var a := TAU * float(i) / float(n)
		var r := 0.26 if i % 2 == 0 else 0.09
		pts.append(Vector3(cos(a) * r, sin(a) * r, 0.0))
		uvs.append(Vector2(cos(a) * 0.5 + 0.5, sin(a) * 0.5 + 0.5))
	for i in range(1, n + 1):
		st.set_uv(uvs[0])
		st.add_vertex(pts[0])
		st.set_uv(uvs[i])
		st.add_vertex(pts[i])
		st.set_uv(uvs[i + 1])
		st.add_vertex(pts[i + 1])
	var star := st.commit()
	var sm := ShaderMaterial.new()
	var ssh := Shader.new()
	ssh.code = """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled;
uniform vec4 tint : source_color = vec4(1.0, 0.72, 0.3, 1.0);
void fragment() {
	float d = length(UV - vec2(0.5)) * 2.0;
	float fall = clamp(1.0 - d, 0.0, 1.0);
	ALBEDO = tint.rgb * fall * fall * 2.2;
	ALPHA = fall;
}
"""
	sm.shader = ssh
	star.surface_set_material(0, sm)
	flash_particles.draw_pass_1 = star
	flash_particles.emitting = false
	muzzle.add_child(flash_particles)


func _build_scope_overlay() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var h := 0.09
	var pts := [
		Vector3(-h, -h, 0), Vector3(h, -h, 0), Vector3(h, h, 0), Vector3(-h, h, 0),
	]
	var uvs := [Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)]
	var oa := [0, 2, 1]
	var ob := [0, 3, 2]
	for i in 3:
		st.set_uv(uvs[oa[i]])
		st.add_vertex(pts[oa[i]])
	for i in 3:
		st.set_uv(uvs[ob[i]])
		st.add_vertex(pts[ob[i]])
	var quad := st.commit()
	overlay_mat = ShaderMaterial.new()
	var sh := Shader.new()
	sh.code = """
shader_type spatial;
render_mode unshaded, blend_mix, cull_disabled, depth_test_disabled, depth_draw_never;
uniform float alpha : hint_range(0.0, 1.0) = 0.0;
uniform float aspect = 1.777;
uniform float scope_r = 0.5;
uniform vec2 center = vec2(0.5, 0.5);
void fragment() {
	vec2 p = (SCREEN_UV - center) * vec2(aspect, 1.0);
	float d = length(p) / max(scope_r, 0.0001);
	vec3 col;
	float a = alpha;
	if (d > 1.0) {
		col = vec3(0.0);
	} else {
		vec2 rp = p / max(scope_r, 0.0001);
		float vig = smoothstep(1.0, 0.55, d);
		vec3 inner = mix(vec3(0.045, 0.055, 0.06), vec3(0.10, 0.12, 0.135), vig * 0.5);
		float lw = 0.011;
		float gap = 0.055;
		float lh = step(abs(rp.y), lw) * step(gap, abs(rp.x)) * step(abs(rp.x), 0.93);
		float lv = step(abs(rp.x), lw) * step(gap, abs(rp.y)) * step(abs(rp.y), 0.93);
		float dots = 0.0;
		dots = max(dots, step(length(rp - vec2(0.3, 0.0)), 0.021));
		dots = max(dots, step(length(rp - vec2(-0.3, 0.0)), 0.021));
		dots = max(dots, step(length(rp - vec2(0.55, 0.0)), 0.021));
		dots = max(dots, step(length(rp - vec2(-0.55, 0.0)), 0.021));
		dots = max(dots, step(length(rp - vec2(0.0, -0.3)), 0.021));
		dots = max(dots, step(length(rp - vec2(0.0, -0.55)), 0.021));
		dots = max(dots, step(length(rp - vec2(0.0, 0.3)), 0.019));
		dots = max(dots, step(length(rp - vec2(0.0, -0.8)), 0.021));
		float cd = step(length(rp), 0.013);
		float ret = clamp(lh + lv + dots + cd, 0.0, 1.0);
		inner = mix(inner, vec3(0.012), ret);
		inner += vec3(0.04, 0.1, 0.12) * smoothstep(0.85, 0.99, d) * (1.0 - smoothstep(0.99, 1.0, d));
		col = inner;
	}
	ALBEDO = col;
	ALPHA = a;
}
"""
	overlay_mat.shader = sh
	quad.surface_set_material(0, overlay_mat)
	scope_overlay = MeshInstance3D.new()
	scope_overlay.name = "ScopeOverlay"
	scope_overlay.mesh = quad
	scope_overlay.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	scope_overlay.visible = false
	if camera != null:
		camera.add_child(scope_overlay)
	else:
		add_child(scope_overlay)


func _build_casing() -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var brass := Color(1, 1, 1, 1)
	# гильза: тело, горло, закраина
	_loft(st, [
		{"c": Vector3(0, 0, 0), "ax": Vector3(0, 1, 0), "rx": 0.0055, "ry": 0.0055, "col": brass},
		{"c": Vector3(0, 0.004, 0), "ax": Vector3(0, 1, 0), "rx": 0.0068, "ry": 0.0068, "col": brass},
		{"c": Vector3(0, 0.008, 0), "ax": Vector3(0, 1, 0), "rx": 0.0058, "ry": 0.0058, "col": brass},
		{"c": Vector3(0, 0.05, 0), "ax": Vector3(0, 1, 0), "rx": 0.005, "ry": 0.005, "col": brass},
		{"c": Vector3(0, 0.064, 0), "ax": Vector3(0, 1, 0), "rx": 0.0044, "ry": 0.0044, "col": brass},
		{"c": Vector3(0, 0.075, 0), "ax": Vector3(0, 1, 0), "rx": 0.0044, "ry": 0.0044, "col": brass},
	], 10)
	st.generate_normals()
	var mesh := st.commit()
	casing_mat = _pbr({
		"albedo": Color(0.83, 0.58, 0.24),
		"metallic": 1.0,
		"roughness": 0.3,
	})
	mesh.surface_set_material(0, casing_mat)
	casing_mesh = mesh


func _eject_casing() -> void:
	if casing_mesh == null or eject_port == null:
		return
	var casing := RigidBody3D.new()
	casing.mass = 0.02
	var pm := PhysicsMaterial.new()
	pm.bounce = 0.45
	pm.friction = 0.6
	casing.physics_material_override = pm
	var mi := MeshInstance3D.new()
	mi.mesh = casing_mesh
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	casing.add_child(mi)
	var shape := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = 0.006
	cyl.height = 0.075
	shape.shape = cyl
	casing.add_child(shape)
	var root := get_tree().current_scene
	if root == null:
		return
	root.add_child(casing)
	casing.global_transform = Transform3D(Basis.IDENTITY, eject_port.global_position)
	var right := eject_port.global_transform.basis.x.normalized()
	var up := global_transform.basis.y.normalized()
	var back := global_transform.basis.z.normalized()
	casing.linear_velocity = right * randf_range(1.7, 2.6) + up * randf_range(1.4, 2.2) + back * randf_range(0.2, 0.6)
	casing.angular_velocity = Vector3(
		randf_range(-18.0, 18.0), randf_range(-18.0, 18.0), randf_range(-18.0, 18.0)
	)
	var t := Timer.new()
	t.one_shot = true
	t.timeout.connect(casing.queue_free)
	casing.add_child(t)
	t.start(7.0)
