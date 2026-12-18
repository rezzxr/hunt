extends CharacterBody3D
## HunterController.gd — инерционный контроллер охотника: ходьба/спринт со стаминой,
## присед (Ctrl) и лежачее положение (Z) с плавной высотой камеры и коллизии,
## система скрытности (шум + заметность с учётом кустов), задержка дыхания с замедлением
## пульса, плавная оптика и пружинная отдача камеры.

signal footstep(intensity: float)
signal noise_changed(v: float)
signal breath_changed(holding: bool)
signal stamina_changed(v: float)
signal pose_changed(pose: String)
signal call_used(pos: Vector3)
signal sense_toggled(on: bool)
signal binocular_toggled(on: bool)
signal inspect_pressed()

const WorldScript := preload("res://scripts/WorldAndNature.gd")

const SPEED_WALK := 2.7
const SPEED_SPRINT := 5.5
const SPEED_CROUCH := 1.45
const SPEED_PRONE := 0.75
const ACCEL_GROUND := 11.0
const ACCEL_AIR := 3.0
const JUMP_VELOCITY := 6.2

const STAND_HEIGHT := 1.8
const CROUCH_HEIGHT := 1.15
const PRONE_HEIGHT := 0.92
const STAND_RADIUS := 0.34
const CROUCH_RADIUS := 0.34
const PRONE_RADIUS := 0.44

const CAM_STAND := 1.62
const CAM_CROUCH := 1.05
const CAM_PRONE := 0.5

var camera: Camera3D
var capsule: CapsuleShape3D
var shape_node: CollisionShape3D
var world: Node = null
var weapon: Node = null

var crouched := false
var prone := false
var sprinting := false
var aiming := false
var on_floor_last := true

var stamina := 100.0
var stamina_hold := 0.0
var pulse := 68.0
var holding_breath := false
var breath_left := 1.0
var forced_gasp := false

var noise_level := 0.0
var noise_spike := 0.0
var visibility_level := 0.7
var in_bush := false
var concealment := 0.0
var in_grass := false
var grass_cover := 0.0

var health := 100.0
var max_health := 100.0
var damage_flash := 0.0
var binocular := false
var sense_on := false
var _attack_cooldown := 0.0

var mouse_yaw := 0.0
var cam_pitch := -0.05
var camera_trauma := 0.0
var _shake_t := 0.0
var recoil_pitch := 0.0
var recoil_vel := 0.0
var recoil_yaw := 0.0
var recoil_yaw_vel := 0.0

var bob_t := 0.0
var step_phase := 0.0
var breath_timer := 0.0
var bush_timer := 0.0
var last_noise_emit := 0.0
var mouse_captured := true
var base_fov := 76.0


func setup(w: Node) -> void:
	world = w


func _ready() -> void:
	collision_layer = 2
	collision_mask = 1 | 8
	floor_max_angle = deg_to_rad(48.0)
	floor_snap_length = 0.4
	floor_stop_on_slope = true
	up_direction = Vector3.UP

	capsule = CapsuleShape3D.new()
	capsule.radius = STAND_RADIUS
	capsule.height = STAND_HEIGHT
	shape_node = CollisionShape3D.new()
	shape_node.shape = capsule
	shape_node.position = Vector3(0, STAND_HEIGHT * 0.5, 0)
	add_child(shape_node)

	camera = Camera3D.new()
	camera.name = "HunterCamera"
	camera.fov = base_fov
	camera.near = 0.02
	camera.far = 1500.0
	camera.position = Vector3(0, CAM_STAND, 0)
	add_child(camera)
	camera.current = true

	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and mouse_captured:
		var mm := event as InputEventMouseMotion
		var sens := 0.0022
		if aiming:
			sens *= 0.55
		mouse_yaw -= mm.relative.x * sens
		cam_pitch -= mm.relative.y * sens
		cam_pitch = clampf(cam_pitch, -1.53, 1.53)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_ESCAPE:
			mouse_captured = not mouse_captured
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if mouse_captured else Input.MOUSE_MODE_VISIBLE
		elif event.keycode == KEY_CTRL:
			if prone:
				prone = false
				crouched = true
			elif crouched:
				crouched = false
			else:
				crouched = true
			pose_changed.emit(_pose_name())
		elif event.keycode == KEY_Z:
			if prone:
				prone = false
				crouched = false
			else:
				prone = true
				crouched = false
			pose_changed.emit(_pose_name())
		elif event.keycode == KEY_Q:
			sense_on = not sense_on
			sense_toggled.emit(sense_on)
		elif event.keycode == KEY_C:
			var fwd_call := -global_transform.basis.z
			call_used.emit(global_position + fwd_call * 14.0 + Vector3(0.0, 1.2, 0.0))
		elif event.keycode == KEY_B:
			binocular = not binocular
			binocular_toggled.emit(binocular)
		elif event.keycode == KEY_E:
			# сначала ящик патронов рядом (п.11), иначе осмотр трофея
			var handled := false
			var tree := get_tree()
			if tree != null:
				var main := tree.current_scene
				if main != null and main.has_method("try_structures_interact"):
					handled = main.try_structures_interact()
			if not handled:
				inspect_pressed.emit()
		elif event.keycode == KEY_F2:
			# переключение наборов моделей с плашкой (п.18)
			var tree2 := get_tree()
			if tree2 != null and tree2.current_scene != null 					and tree2.current_scene.has_method("toggle_model_set"):
				tree2.current_scene.toggle_model_set()
		elif event.keycode == KEY_M:
			var tree3 := get_tree()
			if tree3 != null and tree3.current_scene != null 					and tree3.current_scene.has_method("toggle_map"):
				tree3.current_scene.toggle_map()
		elif event.keycode == KEY_H:
			# аптечка: лечение, если есть запас (п.33)
			if health < max_health and health > 0.0:
				health = minf(max_health, health + 40.0)
				damage_flash = 0.4
				noise_spike = maxf(noise_spike, 0.3)


func _physics_process(delta: float) -> void:
	var input_dir := Vector2.ZERO
	if mouse_captured:
		if Input.is_key_pressed(KEY_W):
			input_dir.y -= 1.0
		if Input.is_key_pressed(KEY_S):
			input_dir.y += 1.0
		if Input.is_key_pressed(KEY_A):
			input_dir.x -= 1.0
		if Input.is_key_pressed(KEY_D):
			input_dir.x += 1.0
	input_dir = input_dir.limit_length(1.0)

	var want_sprint := (
		Input.is_key_pressed(KEY_SHIFT)
		and not crouched and not prone
		and input_dir.y < -0.1
		and stamina > 1.0
		and not aiming
	)
	sprinting = want_sprint

	var max_speed := SPEED_WALK
	if prone:
		max_speed = SPEED_PRONE
	elif crouched:
		max_speed = SPEED_CROUCH
	elif sprinting:
		max_speed = SPEED_SPRINT

	var basis_yaw := Basis(Vector3.UP, mouse_yaw)
	var wish := (basis_yaw * Vector3(input_dir.x, 0.0, input_dir.y))
	if wish.length_squared() > 1.0:
		wish = wish.normalized()
	var accel := ACCEL_GROUND if is_on_floor() else ACCEL_AIR
	var target := wish * max_speed
	velocity.x = move_toward(velocity.x, target.x, accel * delta * maxf(max_speed, 1.0))
	velocity.z = move_toward(velocity.z, target.z, accel * delta * maxf(max_speed, 1.0))

	if not is_on_floor():
		velocity.y -= 20.0 * delta
	elif Input.is_key_pressed(KEY_SPACE) and mouse_captured and stamina > 8.0 and not prone:
		velocity.y = JUMP_VELOCITY
		stamina -= 8.0
		noise_spike = maxf(noise_spike, 0.45)
		stamina_hold = 1.4

	move_and_slide()

	if damage_flash > 0.0:
		damage_flash = maxf(0.0, damage_flash - delta * 1.3)
	_attack_cooldown = maxf(0.0, _attack_cooldown - delta)
	if health <= 0.0:
		_respawn()

	_update_stamina(delta, input_dir)
	_update_breath(delta)
	_update_pose(delta)
	_update_motion_fx(delta, input_dir)
	_update_noise_visibility(delta)
	rotation.y = mouse_yaw
	camera.rotation.x = cam_pitch + recoil_pitch
	rotation.y += recoil_yaw
	_update_recoil(delta)


func _update_stamina(delta: float, input_dir: Vector2) -> void:
	if sprinting and input_dir.length() > 0.1:
		stamina -= 13.0 * delta
		stamina_hold = 1.2
	else:
		stamina_hold -= delta
		if stamina_hold <= 0.0:
			stamina += (7.0 if not sprinting else 3.0) * delta
	stamina = clampf(stamina, 0.0, 100.0)
	stamina_changed.emit(stamina)


func _update_breath(delta: float) -> void:
	var was_holding := holding_breath
	holding_breath = aiming and Input.is_key_pressed(KEY_SHIFT) and breath_left > 0.0 and stamina > 3.0 and mouse_captured
	if holding_breath:
		breath_left -= delta / 10.0
		stamina -= 4.0 * delta
		if breath_left <= 0.0:
			breath_left = 0.0
			holding_breath = false
			forced_gasp = true
			noise_spike = maxf(noise_spike, 0.9)
			stamina_hold = 1.5
	else:
		if was_holding and not forced_gasp:
			noise_spike = maxf(noise_spike, 0.4)
		forced_gasp = false
		breath_left += delta / 6.0
		breath_left = minf(breath_left, 1.0)
	breath_left = clampf(breath_left, 0.0, 1.0)
	if was_holding != holding_breath:
		breath_changed.emit(holding_breath)

	var hspeed := Vector2(velocity.x, velocity.z).length()
	var exert := clampf(hspeed / SPEED_SPRINT, 0.0, 1.0)
	var target := 64.0 + exert * 48.0 + (16.0 if sprinting else 0.0)
	if holding_breath:
		target -= 22.0
	if stamina < 25.0:
		target += 14.0
	var rate := 0.9 if holding_breath else 0.55
	pulse = lerpf(pulse, target, 1.0 - exp(-rate * delta))


func _update_pose(delta: float) -> void:
	var target_h := STAND_HEIGHT
	var target_r := STAND_RADIUS
	var target_cam := CAM_STAND
	if prone:
		target_h = PRONE_HEIGHT
		target_r = PRONE_RADIUS
		target_cam = CAM_PRONE
	elif crouched:
		target_h = CROUCH_HEIGHT
		target_r = CROUCH_RADIUS
		target_cam = CAM_CROUCH
	var k := 1.0 - exp(-11.0 * delta)
	capsule.height = lerpf(capsule.height, target_h, k)
	capsule.radius = lerpf(capsule.radius, target_r, k)
	shape_node.position.y = capsule.height * 0.5
	camera.position.y = lerpf(camera.position.y, target_cam, k)


func _update_motion_fx(delta: float, input_dir: Vector2) -> void:
	var hspeed := Vector2(velocity.x, velocity.z).length()
	var moving := hspeed > 0.4 and is_on_floor() and input_dir.length() > 0.05
	if moving:
		var cadence := hspeed * (1.35 if sprinting else 1.7 if not crouched and not prone else 2.1)
		var prev := step_phase
		step_phase += cadence * delta
		if floor(step_phase / PI) > floor(prev / PI):
			var intensity := clampf(hspeed / SPEED_SPRINT, 0.15, 1.0)
			if prone:
				intensity *= 0.3
			elif crouched:
				intensity *= 0.6
			footstep.emit(intensity)
			noise_spike = maxf(noise_spike, intensity * (0.5 if sprinting else 0.32))
		bob_t += hspeed * delta
		var bob_amp := clampf(hspeed / SPEED_SPRINT, 0.0, 1.0)
		var sway := (0.5 if aiming else 1.0)
		camera.position.x = sin(bob_t * 1.9) * 0.035 * bob_amp * sway
		camera.position.z = cos(bob_t * 3.8) * 0.018 * bob_amp * sway
		camera.position.y = lerpf(
			camera.position.y,
			(CAM_STAND if not crouched and not prone else (CAM_CROUCH if crouched else CAM_PRONE)) + absf(sin(bob_t * 3.8)) * 0.045 * bob_amp,
			1.0 - exp(-14.0 * delta)
		)
	else:
		camera.position.x = lerpf(camera.position.x, 0.0, 1.0 - exp(-9.0 * delta))
		camera.position.z = lerpf(camera.position.z, 0.0, 1.0 - exp(-9.0 * delta))
	on_floor_last = is_on_floor()


func _update_noise_visibility(delta: float) -> void:
	bush_timer -= delta
	if bush_timer <= 0.0:
		bush_timer = 0.2
		if world != null and world.has_method("is_in_bush"):
			concealment = world.is_in_bush(global_position)
			var was := in_bush
			in_bush = concealment > 0.12
			if in_bush and not was:
				noise_spike = maxf(noise_spike, 0.1)
		in_grass = WorldScript.is_in_grass(global_position)
		grass_cover = WorldScript.grass_cover(global_position)
	var hspeed := Vector2(velocity.x, velocity.z).length()
	var spd01 := clampf(hspeed / SPEED_SPRINT, 0.0, 1.0)
	var pose_f := 1.0
	if prone:
		pose_f = 0.14
	elif crouched:
		pose_f = 0.42
	var noise_target := pose_f * (0.12 + 0.88 * spd01)
	if not is_on_floor():
		noise_target += 0.3
	if sprinting:
		noise_target += 0.18
	if aiming:
		noise_target *= 0.85
	noise_level = lerpf(noise_level, clampf(noise_target, 0.0, 1.2), 1.0 - exp(-6.0 * delta))
	noise_spike = maxf(0.0, noise_spike - delta * 1.6)
	var total_noise = noise_level + noise_spike
	if absf(total_noise - last_noise_emit) > 0.06:
		last_noise_emit = total_noise
		noise_changed.emit(clampf(total_noise, 0.0, 1.5))

	var vis_base := 0.85
	if prone:
		vis_base = 0.04
	elif crouched:
		vis_base = 0.42
	if hspeed > 0.5:
		vis_base += 0.13
	if aiming:
		vis_base += 0.06
	var vis_target := vis_base * (1.0 - concealment * 0.82)
	vis_target *= 1.0 - grass_cover * 0.45
	if in_bush:
		vis_target *= 0.55
	if prone and in_grass:
		vis_target = minf(vis_target, 0.02)
	visibility_level = lerpf(visibility_level, clampf(vis_target, 0.015, 1.0), 1.0 - exp(-4.0 * delta))
	if world != null and world.has_method("set_grass_flatten"):
		var flat_r := 0.75
		var flat_s := 0.7
		if prone:
			flat_r = 1.7
			flat_s = 1.0
		elif crouched:
			flat_r = 0.95
			flat_s = 0.85
		world.set_grass_flatten(global_position, flat_r, flat_s)


func _update_recoil(delta: float) -> void:
	# тряска камеры (Camera Trauma, п.22): спринт дрожит, урон и выстрел — рывок
	var sprint_add := 0.12 if (sprinting and is_on_floor()) else 0.0
	camera_trauma = maxf(0.0, camera_trauma - delta * 1.35)
	camera_trauma = maxf(camera_trauma, sprint_add * (0.4 if aiming else 1.0))
	_shake_t += delta * (18.0 + camera_trauma * 34.0)
	if camera != null and camera_trauma > 0.01:
		var amp := camera_trauma * camera_trauma * 0.035
		var shake_off := Vector3(
				sin(_shake_t * 1.1) * amp,
				cos(_shake_t * 1.7) * amp * 0.8,
				sin(_shake_t * 0.9) * amp * 0.5)
		camera.position += shake_off
	var k := 95.0
	var c := 12.0
	recoil_vel += (-recoil_pitch * k - recoil_vel * c) * delta
	recoil_pitch += recoil_vel * delta
	recoil_yaw_vel += (-recoil_yaw * (k * 1.25) - recoil_yaw_vel * (c * 1.15)) * delta
	recoil_yaw += recoil_yaw_vel * delta


func add_recoil(pitch_deg: float, yaw_deg: float) -> void:
	camera_trauma = minf(1.0, camera_trauma + 0.22)
	recoil_vel += deg_to_rad(pitch_deg) * 14.0
	recoil_yaw_vel += deg_to_rad(yaw_deg) * 14.0


func take_damage(amount: float) -> void:
	if health <= 0.0:
		return
	health = maxf(0.0, health - amount)
	damage_flash = 1.0
	noise_spike = maxf(noise_spike, 0.8)
	camera_trauma = minf(1.0, camera_trauma + clampf(amount * 0.03, 0.25, 0.75))
	if health <= 0.0:
		damage_flash = 1.0


func can_take_hit() -> bool:
	return _attack_cooldown <= 0.0 and health > 0.0


func notify_hit_landed() -> void:
	_attack_cooldown = 1.4


func _respawn() -> void:
	health = max_health
	position = Vector3(0.0, WorldScript.height_at(0.0, 0.0) + 2.0, 0.0)
	velocity = Vector3.ZERO
	damage_flash = 1.0
	stamina = 100.0


func get_horizontal_speed() -> float:
	return Vector2(velocity.x, velocity.z).length()


func get_total_noise() -> float:
	return clampf(noise_level + noise_spike, 0.0, 1.5)


func is_moving_on_floor() -> bool:
	return get_horizontal_speed() > 0.4 and is_on_floor()


func _pose_name() -> String:
	if prone:
		return "prone"
	if crouched:
		return "crouch"
	return "stand"
