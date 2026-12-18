extends Node3D
## MasterWeaponAndBallistics.gd — процедурный viewmodel охотничьей винтовки (SurfaceTool + PBR-шейдеры):
## кованый ствол с ДТК, ствольная коробка, скользящий затвор, ореховый приклад с резиновым
## затыльником, планка Пикатинни и оптика с линзами. Инерция оружия, покачивание при ходьбе,
## дыхательная «восьмерка», жесткая отдача, анимация затвора с вылетом гильзы, вспышка,
## оптический прицел с параллаксом и мил-дотами, а также внешняя баллистика через Bullet3D.

signal fired(pos: Vector3, dir: Vector3, loudness: float)
signal sfx(kind: String)

const BulletScript := preload("res://scripts/Bullet3D.gd")
const RifleScene := preload("res://assets/models_cc0/rifle.glb")

const BASE_FOV := 76.0
const BINOCULAR_FOV := 7.6
const ZOOM_STEPS: Array = [4.0, 6.0, 8.0, 12.0, 16.0]
const ZOOM_FOVS: Array = [22.0, 16.0, 11.5, 8.0, 5.5]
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
var casing_mesh: Mesh
var laser_beam: MeshInstance3D = null
var laser_dot: MeshInstance3D = null
var arm_left: Node3D = null
var arm_right: Node3D = null
var rangefinder_label: Label = null
var wind_label: Label = null
var zoom_label: Label = null
var _range_t := 0.0

var fire_held := false
var aim_held := false
var aiming := false
var aim_blend := 0.0
var zoom_index := 0
var zoom_x := 4.0
var scope_fov := 22.0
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
		# киношная глубина резкости (п.22): боке при прицеливании/бинокле/осмотре
		var attrs := CameraAttributesPractical.new()
		attrs.dof_blur_far_enabled = true
		attrs.dof_blur_far_distance = 24.0
		attrs.dof_blur_far_transition = 14.0
		attrs.dof_blur_amount = 0.06
		camera.attributes = attrs
	_build_viewmodel()
	_build_muzzle_fx()
	_build_scope_overlay()
	_build_laser()
	_build_arms()
	_build_scope_labels()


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
		elif mb.pressed and aim_held:
			if mb.button_index == MOUSE_BUTTON_WHEEL_UP and zoom_index < ZOOM_STEPS.size() - 1:
				zoom_index += 1
				_refresh_zoom()
				sfx.emit("zoom")
			elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and zoom_index > 0:
				zoom_index -= 1
				_refresh_zoom()
				sfx.emit("zoom")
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


func _refresh_zoom() -> void:
	zoom_index = clampi(zoom_index, 0, ZOOM_STEPS.size() - 1)
	zoom_x = float(ZOOM_STEPS[zoom_index])
	scope_fov = float(ZOOM_FOVS[zoom_index])


func _update_aim(delta: float) -> void:
	aiming = aim_held and not reloading and not bolt_active and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	if not aiming and aim_blend < 0.01 and zoom_index != 0:
		zoom_index = 0
		_refresh_zoom()
	if controller != null:
		controller.aiming = aiming
	var target := 1.0 if aiming else 0.0
	var rate := 8.5 if aiming else 6.5
	aim_blend = lerpf(aim_blend, target, 1.0 - exp(-rate * delta))
	if camera != null:
		var target_fov := BASE_FOV
		if controller != null and controller.binocular and not aiming:
			target_fov = BINOCULAR_FOV
		elif aiming:
			target_fov = scope_fov
		camera.fov = lerpf(camera.fov, target_fov, 1.0 - exp(-10.0 * delta))
	if scope_overlay != null:
		scope_overlay.visible = aim_blend > 0.02
	_update_laser()
	var vm_off := aim_blend > 0.5
	if body_mesh != null:
		body_mesh.visible = not vm_off
	if bolt_mesh != null:
		bolt_mesh.visible = not vm_off
	if arm_left != null:
		arm_left.visible = not vm_off
	if arm_right != null:
		arm_right.visible = not vm_off
	_update_scope_hud(delta)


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


func _update_scope_hud(delta: float) -> void:
	"""Кратность зума, лазерный дальномер и стрелка ветра (п.35) + боке DoF (п.22)."""
	var want := aiming and aim_blend > 0.4 and zoom_label != null
	if zoom_label != null:
		zoom_label.visible = want
	if rangefinder_label != null:
		rangefinder_label.visible = want
	if wind_label != null:
		wind_label.visible = want
	if camera != null and camera.attributes is CameraAttributesPractical:
		var attrs := camera.attributes as CameraAttributesPractical
		var target_amount := 0.35 if want else 0.06
		if controller != null and bool(controller.get("binocular")):
			target_amount = 0.4
		attrs.dof_blur_amount = lerpf(attrs.dof_blur_amount, target_amount, 1.0 - exp(-6.0 * delta))
		attrs.dof_blur_far_enabled = true
		attrs.dof_blur_far_distance = lerpf(attrs.dof_blur_far_distance,
				6.0 if want else 24.0, 1.0 - exp(-6.0 * delta))
	if not want:
		return
	_range_t -= delta
	if _range_t > 0.0:
		return
	_range_t = 0.12
	zoom_label.text = "%dx" % int(ZOOM_STEPS[zoom_index])
	# лазерный дальномер: рейкаст от центра экрана
	if camera != null:
		var fwd := -camera.global_transform.basis.z
		var origin := camera.global_position
		var q := PhysicsRayQueryParameters3D.create(origin, origin + fwd * 400.0, 1 | 4 | 8)
		var hit: Dictionary = camera.get_world_3d().direct_space_state.intersect_ray(q)
		if hit.is_empty():
			rangefinder_label.text = "∞ м"
		else:
			var dist: float = origin.distance_to(hit.position)
			rangefinder_label.text = "%d м" % int(dist)
		# стрелка ветра: проекция ветра на камеру
		if world != null and world.has_method("get_wind"):
			var w: Vector3 = world.get_wind()
			var wflat := Vector3(w.x, 0.0, w.z)
			var right := camera.global_transform.basis.x
			right.y = 0.0
			right = right.normalized()
			var lateral := wflat.dot(right)
			var ws: float = world.get_wind_speed()
			var arrow := "→" if lateral > 0.6 else ("←" if lateral < -0.6 else "↑")
			if absf(lateral) <= 0.6:
				arrow = "↑ по ветру"
			wind_label.text = "%s %.1f м/с" % [arrow, ws]


func _update_flash(delta: float) -> void:
	if flash_light != null:
		flash_light.light_energy = maxf(0.0, flash_light.light_energy - delta * 130.0)


func _update_bolt(delta: float) -> void:
	if not bolt_active or bolt_mesh == null:
		if bolt_active and bolt_mesh == null:
			# без затвора — просто выбрасываем гильзу по таймеру
			bolt_t += delta
			if not bolt_ejected and bolt_t > 0.12:
				bolt_ejected = true
				_eject_casing()
				sfx.emit("bolt")
			if bolt_t >= BOLT_TIME:
				bolt_active = false
				bolt_t = 0.0
				bolt_ejected = false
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
	var scope_r := 0.5 * tan(deg_to_rad(maxf(scope_fov, 0.1) * 0.5)) / maxf(half_tan, 0.0001)
	var par := Vector2(-sway_off.x, sway_off.y) * 1.6
	par.x += sin(breath_t * 2.0) * 0.0016
	par.y += sin(breath_t) * 0.0022
	overlay_mat.set_shader_parameter("alpha", aim_blend)
	overlay_mat.set_shader_parameter("aspect", aspect)
	overlay_mat.set_shader_parameter("scope_r", scope_r)
	overlay_mat.set_shader_parameter("center", Vector2(0.5, 0.5) + par)
	scope_overlay.position = Vector3(0.0, 0.0, -0.1)


func _build_viewmodel() -> void:
	var inst: Node = RifleScene.instantiate()
	var body := _find_named_mesh(inst, "rifle")
	if body == null:
		# fallback: первый MeshInstance3D с ненулевым мешем
		body = _find_any_mesh(inst)
	if body == null:
		push_error("rifle.glb: MeshInstance3D не найден")
		inst.free()
		return
	var bolt_node := _find_named_mesh(inst, "rifle_bolt")
	var casing_node := _find_named_mesh(inst, "casing")
	if casing_node != null:
		casing_mesh = casing_node.mesh
		var cparent := casing_node.get_parent()
		if cparent != null:
			cparent.remove_child(casing_node)
		casing_node.free()
	var host := body.get_parent()
	if host != null:
		host.remove_child(body)
	inst.free()
	body_mesh = body
	body_mesh.name = "WeaponBody"
	body_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(body_mesh)
	if bolt_node != null:
		bolt_mesh = bolt_node
		bolt_mesh.name = "Bolt"
		bolt_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_premium_materials(bolt_mesh)
	_premium_materials(body_mesh)


func _find_any_mesh(root: Node) -> MeshInstance3D:
	if root is MeshInstance3D and (root as MeshInstance3D).mesh != null:
		return root as MeshInstance3D
	for c in root.get_children():
		var f := _find_any_mesh(c)
		if f != null:
			return f
	return null


func _premium_materials(root: Node) -> void:
	"""Вороненая сталь Metallic0.85/Roughness0.22, лакированный орех, сине-зелёная линза."""
	for n in _all_nodes(root):
		var mi := n as MeshInstance3D
		if mi == null:
			continue
		for si in mi.get_surface_override_material_count():
			var m := mi.get_surface_override_material(si)
			if m == null and mi.mesh != null and si < mi.mesh.get_surface_count():
				m = mi.mesh.surface_get_material(si)
			if m is StandardMaterial3D:
				var sm := m as StandardMaterial3D
				var nlow := String(mi.name).to_lower() + String(sm.resource_name).to_lower()
				if "steel" in nlow or "metal" in nlow or "barrel" in nlow or "receiver" in nlow:
					sm.metallic = 0.85
					sm.roughness = 0.22
					sm.metallic_specular = 0.9
				elif "wood" in nlow or "stock" in nlow or "walnut" in nlow:
					sm.metallic = 0.0
					sm.roughness = 0.3
					sm.clearcoat_enabled = true
					sm.clearcoat = 0.55
					sm.clearcoat_roughness = 0.15
				elif "lens" in nlow:
					sm.metallic = 0.4
					sm.roughness = 0.05
					sm.albedo_color = Color(0.06, 0.22, 0.24)
					sm.clearcoat_enabled = true
					sm.clearcoat = 1.0


func _all_nodes(root: Node) -> Array:
	var out: Array = [root]
	for c in root.get_children():
		out.append_array(_all_nodes(c))
	return out


func _find_named_mesh(root: Node, want: String) -> MeshInstance3D:
	if root is MeshInstance3D and String(root.name) == want:
		return root as MeshInstance3D
	for c in root.get_children():
		var f := _find_named_mesh(c, want)
		if f != null:
			return f
	return null


func _build_arms() -> void:
	"""3D-руки в кожаных перчатках без пальцев и камуфляжных рукавах (п.19)."""
	var glove := StandardMaterial3D.new()
	glove.albedo_color = Color(0.28, 0.2, 0.14)
	glove.roughness = 0.78
	var sleeve := StandardMaterial3D.new()
	sleeve.albedo_color = Color(0.24, 0.28, 0.18)
	sleeve.roughness = 0.92
	arm_left = _make_arm(sleeve, glove, true)
	arm_right = _make_arm(sleeve, glove, false)
	var host: Node3D = body_mesh if body_mesh != null else self
	host.add_child(arm_left)
	host.add_child(arm_right)


func _make_arm(sleeve_mat: Material, glove_mat: Material, left: bool) -> Node3D:
	var root := Node3D.new()
	root.name = "ArmLeft" if left else "ArmRight"
	var sign := -1.0 if left else 1.0
	# камуфляжный рукав: сегментированный конус от нижнего края к хвату
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var shoulder := Vector3(sign * 0.16, -0.24, 0.14)
	var elbow := Vector3(sign * 0.12, -0.15, -0.01)
	var wrist := Vector3(sign * 0.05, -0.05, -0.30 if left else -0.16)
	var rings := [
		[shoulder, 0.08],
		[elbow, 0.062],
		[wrist, 0.046],
	]
	var prev_ring: Array = []
	for ri in rings.size():
		var center: Vector3 = rings[ri][0]
		var rad: float = rings[ri][1]
		var ring_pts: Array = []
		for k in 8:
			var ang := TAU * float(k) / 8.0
			ring_pts.append(center + Vector3(cos(ang) * rad, sin(ang) * rad * 0.85, 0.0))
		if not prev_ring.is_empty():
			for k in 8:
				var k2 := (k + 1) % 8
				_add_arm_quad(st, [prev_ring[k], prev_ring[k2], ring_pts[k2], ring_pts[k]])
		prev_ring = ring_pts
	st.generate_normals()
	var sleeve_mi := MeshInstance3D.new()
	sleeve_mi.mesh = st.commit()
	sleeve_mi.material_override = sleeve_mat
	sleeve_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(sleeve_mi)
	# перчатка без пальцев: кулак-оболочка из колец
	var gs := SurfaceTool.new()
	gs.begin(Mesh.PRIMITIVE_TRIANGLES)
	var gc := wrist + Vector3(sign * -0.01, 0.005, -0.045)
	var gr := 0.054
	var rings2: Array = []
	for level in range(-1, 2):
		var y := float(level) * 0.036
		var rr := gr * (1.0 - absf(float(level)) * 0.2)
		var lp: Array = []
		for k in 8:
			var ang := TAU * (float(k) / 8.0 + 0.12)
			lp.append(gc + Vector3(cos(ang) * rr, sin(ang) * rr, y))
		if not rings2.is_empty():
			for k in 8:
				var k2 := (k + 1) % 8
				_add_arm_quad(gs, [rings2[k], rings2[k2], lp[k2], lp[k]])
		rings2 = lp
	gs.generate_normals()
	var glove_mi := MeshInstance3D.new()
	glove_mi.mesh = gs.commit()
	glove_mi.material_override = glove_mat
	glove_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(glove_mi)
	# большой палец
	var ts := SurfaceTool.new()
	ts.begin(Mesh.PRIMITIVE_TRIANGLES)
	var thumb_base := gc + Vector3(sign * 0.04, 0.02, -0.01)
	var thumb_tip := thumb_base + Vector3(sign * 0.03, 0.015, -0.035)
	var tr := 0.018
	var tprev: Array = []
	for ti in [thumb_base, thumb_tip]:
		var tp: Array = []
		for k in 6:
			var ang := TAU * float(k) / 6.0
			tp.append(ti + Vector3(cos(ang) * tr, sin(ang) * tr, 0.0))
		if not tprev.is_empty():
			for k in 6:
				var k2 := (k + 1) % 6
				_add_arm_quad(ts, [tprev[k], tprev[k2], tp[k2], tp[k]])
		tprev = tp
	ts.generate_normals()
	var thumb_mi := MeshInstance3D.new()
	thumb_mi.mesh = ts.commit()
	thumb_mi.material_override = glove_mat
	thumb_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(thumb_mi)
	if left:
		root.position = Vector3(0.05, -0.02, 0.0)
		root.rotation = Vector3(0.18, -0.4, 0.22)
	else:
		root.position = Vector3(-0.04, -0.01, 0.12)
		root.rotation = Vector3(0.12, 0.45, -0.28)
	return root


func _add_arm_quad(st: SurfaceTool, pts: Array) -> void:
	st.set_uv(Vector2(0, 0))
	st.add_vertex(pts[0])
	st.set_uv(Vector2(1, 0))
	st.add_vertex(pts[1])
	st.set_uv(Vector2(1, 1))
	st.add_vertex(pts[2])
	st.set_uv(Vector2(0, 0))
	st.add_vertex(pts[0])
	st.set_uv(Vector2(1, 1))
	st.add_vertex(pts[2])
	st.set_uv(Vector2(0, 1))
	st.add_vertex(pts[3])


func _build_scope_labels() -> void:
	"""Кратность, лазерный дальномер (метры) и стрелка ветра в оптике (п.35)."""
	if camera == null:
		return
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.0, 0.0, 0.0, 0.55)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(6.0)
	zoom_label = Label.new()
	zoom_label.text = "4x"
	zoom_label.add_theme_font_size_override("font_size", 18)
	zoom_label.add_theme_color_override("font_color", Color(0.9, 0.95, 0.9))
	zoom_label.add_theme_stylebox_override("normal", style)
	zoom_label.position = Vector2(14, 14)
	zoom_label.visible = false
	camera.add_child(zoom_label)
	rangefinder_label = Label.new()
	rangefinder_label.text = "--- м"
	rangefinder_label.add_theme_font_size_override("font_size", 16)
	rangefinder_label.add_theme_color_override("font_color", Color(0.85, 1.0, 0.85))
	rangefinder_label.add_theme_stylebox_override("normal", style)
	rangefinder_label.position = Vector2(14, 46)
	rangefinder_label.visible = false
	camera.add_child(rangefinder_label)
	wind_label = Label.new()
	wind_label.text = "ветер →"
	wind_label.add_theme_font_size_override("font_size", 15)
	wind_label.add_theme_color_override("font_color", Color(0.8, 0.9, 1.0))
	wind_label.add_theme_stylebox_override("normal", style)
	wind_label.position = Vector2(14, 76)
	wind_label.visible = false
	camera.add_child(wind_label)


func _build_muzzle_fx() -> void:
	muzzle = Node3D.new()
	muzzle.name = "Muzzle"
	muzzle.position = Vector3(0, 0.004, -0.63)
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
	var grad_tex := GradientTexture1D.new()
	grad_tex.gradient = grad
	pm.color_ramp = grad_tex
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


func _build_laser() -> void:
	"""Лазерный целеуказатель: аддитивный луч от ствола + пятно попадания."""
	var beam_mat := ShaderMaterial.new()
	var beam_sh := Shader.new()
	beam_sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add;
uniform vec3 beam_color = vec3(1.0, 0.07, 0.05);
void fragment() {
	float edge = 1.0 - abs(UV.x - 0.5) * 2.0;
	float fade = pow(max(edge, 0.0), 1.7) * (1.0 - UV.y * 0.45);
	ALBEDO = beam_color * fade * 1.5;
	ALPHA = fade;
}
"""
	beam_mat.shader = beam_sh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_uv(Vector2(0.0, 0.0))
	st.add_vertex(Vector3(-0.012, 0.0, 0.0))
	st.set_uv(Vector2(1.0, 0.0))
	st.add_vertex(Vector3(0.012, 0.0, 0.0))
	st.set_uv(Vector2(1.0, 1.0))
	st.add_vertex(Vector3(0.012, 0.0, 1.0))
	st.set_uv(Vector2(0.0, 1.0))
	st.add_vertex(Vector3(-0.012, 0.0, 1.0))
	st.index()
	laser_beam = MeshInstance3D.new()
	laser_beam.mesh = st.commit()
	laser_beam.material_override = beam_mat
	laser_beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	laser_beam.visible = false
	add_child(laser_beam)
	var dot_mat := ShaderMaterial.new()
	var dot_sh := Shader.new()
	dot_sh.code = """
shader_type spatial;
render_mode unshaded, cull_disabled, blend_add;
uniform vec3 dot_color = vec3(1.0, 0.09, 0.06);
void fragment() {
	float d = distance(UV, vec2(0.5));
	float glow = smoothstep(0.5, 0.0, d);
	float core = smoothstep(0.13, 0.0, d);
	ALBEDO = dot_color * (glow * 0.5 + core * 2.4);
	ALPHA = glow;
}
"""
	dot_mat.shader = dot_sh
	var st2 := SurfaceTool.new()
	st2.begin(Mesh.PRIMITIVE_TRIANGLES)
	st2.set_uv(Vector2(0.0, 0.0))
	st2.add_vertex(Vector3(-0.5, -0.5, 0.0))
	st2.set_uv(Vector2(1.0, 0.0))
	st2.add_vertex(Vector3(0.5, -0.5, 0.0))
	st2.set_uv(Vector2(1.0, 1.0))
	st2.add_vertex(Vector3(0.5, 0.5, 0.0))
	st2.set_uv(Vector2(0.0, 1.0))
	st2.add_vertex(Vector3(-0.5, 0.5, 0.0))
	st2.index()
	laser_dot = MeshInstance3D.new()
	laser_dot.mesh = st2.commit()
	laser_dot.material_override = dot_mat
	laser_dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	laser_dot.visible = false
	add_child(laser_dot)


func _update_laser() -> void:
	if laser_beam == null or laser_dot == null or camera == null:
		return
	var want := aiming and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
	laser_beam.visible = want
	laser_dot.visible = want
	if not want:
		return
	var fwd := -camera.global_transform.basis.z
	var up := camera.global_transform.basis.y
	var origin := camera.global_position + fwd * 0.45 - up * 0.11
	var q := PhysicsRayQueryParameters3D.create(origin, origin + fwd * 90.0, 1 | 4 | 8)
	var hit: Dictionary = camera.get_world_3d().direct_space_state.intersect_ray(q)
	var end := origin + fwd * 90.0
	if not hit.is_empty():
		end = hit.position
	var beam_len := origin.distance_to(end)
	if beam_len < 0.05:
		laser_beam.visible = false
		laser_dot.visible = false
		return
	var dir := (end - origin) / beam_len
	var cam_up := camera.global_transform.basis.y
	var side := dir.cross(cam_up)
	if side.length_squared() < 1e-6:
		side = dir.cross(Vector3.RIGHT)
	side = side.normalized()
	var plane_up := side.cross(dir).normalized()
	var beam_basis := Basis(side, plane_up, dir)
	laser_beam.global_transform = Transform3D(
			beam_basis.scaled(Vector3(1.0, 1.0, beam_len)), origin)
	var dot_size := 0.045 + beam_len * 0.0035
	var dot_basis := camera.global_transform.basis.orthonormalized().scaled(
			Vector3(dot_size, dot_size, dot_size))
	laser_dot.global_transform = Transform3D(dot_basis, end + dir * 0.02)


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
	vec2 su = SCREEN_UV - center;
	vec2 q = abs(su) * 2.0;
	float edge = max(q.x, q.y);
	float vig = smoothstep(0.66, 1.02, edge);
	vec2 p = su * vec2(aspect, 1.0);
	float lw = 0.0035;
	float gap = 0.05;
	float lh = step(abs(p.y), lw) * step(gap, abs(p.x)) * step(abs(p.x), 0.17);
	float lv = step(abs(p.x), lw) * step(gap, abs(p.y)) * step(abs(p.y), 0.17);
	float dots = 0.0;
	dots = max(dots, step(length(p - vec2(0.085, 0.0)), 0.0038));
	dots = max(dots, step(length(p + vec2(0.085, 0.0)), 0.0038));
	dots = max(dots, step(length(p - vec2(0.0, 0.085)), 0.0038));
	dots = max(dots, step(length(p + vec2(0.0, 0.085)), 0.0038));
	dots = max(dots, step(length(p - vec2(0.14, 0.0)), 0.0032));
	dots = max(dots, step(length(p + vec2(0.14, 0.0)), 0.0032));
	dots = max(dots, step(length(p - vec2(0.0, 0.14)), 0.0032));
	dots = max(dots, step(length(p + vec2(0.0, 0.14)), 0.0032));
	float cd = step(length(p), 0.004);
	float cross = clamp(lh + lv + dots + cd, 0.0, 1.0);
	float glow = (1.0 - smoothstep(0.0, 0.017, length(p))) * 0.5;
	float a_edge = vig * alpha;
	float a_cross = cross * alpha;
	float a_glow = glow * alpha;
	float a = clamp(max(a_edge, max(a_cross, a_glow)), 0.0, 1.0);
	ALBEDO = (a_glow > a_cross && a_glow > a_edge) ? vec3(1.0) : vec3(0.0);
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
