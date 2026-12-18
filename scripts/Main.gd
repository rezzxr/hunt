extends Node3D
## Main.gd — корневой оркестратор: создаёт мир, охотника, оружие, ИИ зверя и HUD,
## связывает все сигналы и управляет глобальным состоянием охоты.
## Спавн животных — строго после генерации террейна и его физической коллизии
## (call_deferred), каждая точка садится на землю физическим лучом сверху вниз.

const WorldScript := preload("res://scripts/WorldAndNature.gd")
const WeaponScript := preload("res://scripts/MasterWeaponAndBallistics.gd")
const ControllerScript := preload("res://scripts/HunterController.gd")
const AnimalScript := preload("res://scripts/AnimalMeshAndAI.gd")
const AudioHUDScript := preload("res://scripts/ProceduralAudioAndHUD.gd")

const DEER_COUNT := 7
const WOLF_COUNT := 4
const BEAR_COUNT := 2
const BOAR_COUNT := 3

var world: Node3D
var controller: CharacterBody3D
var weapon: Node3D
var hud: Node3D
var animals: Array = []

var trophies := 0
var shots := 0
var hits := 0
var session_time := 0.0
var rng := RandomNumberGenerator.new()

var _headless_shot_done := false


func _ready() -> void:
	rng.seed = 0x5EED_F00D
	world = WorldScript.new()
	world.name = "WorldAndNature"
	add_child(world)

	controller = ControllerScript.new()
	controller.name = "Hunter"
	controller.position = Vector3(0.0, WorldScript.height_at(0.0, 0.0) + 2.0, 0.0)
	add_child(controller)

	weapon = WeaponScript.new()
	weapon.name = "MasterWeapon"
	controller.camera.add_child(weapon)
	weapon.setup(world, controller, self)

	hud = AudioHUDScript.new()
	hud.name = "ProceduralAudioAndHUD"
	add_child(hud)
	hud.setup(world, controller, weapon)

	world.set_follow_target(controller.camera)

	controller.call_used.connect(_on_call_used)
	controller.sense_toggled.connect(_on_sense_toggled)
	controller.binocular_toggled.connect(_on_binocular_toggled)
	controller.inspect_pressed.connect(_on_inspect_pressed)
	weapon.fired.connect(_on_weapon_fired)
	weapon.sfx.connect(_on_weapon_sfx)

	# террейн и его trimesh-коллизия уже созданы (world._ready отработал синхронно),
	# спавн откладываем на конец кадра — физика гарантированно готова принимать лучи
	call_deferred("_spawn_all_animals")


func _process(delta: float) -> void:
	session_time += delta
	if hud != null:
		hud.session_time = session_time
	# автотест: в headless-прогоне имитируем один выстрел (проверка ImmediateMesh/трассера)
	if OS.has_feature("headless") and not _headless_shot_done and session_time > 1.5:
		_headless_shot_done = true
		if weapon != null and weapon.has_method("can_fire") and weapon.can_fire():
			weapon._fire()


# ================================================================= спавн
func _spawn_all_animals() -> void:
	for i in DEER_COUNT:
		_spawn_animal("deer", i, true, i == 0)
	for i in WOLF_COUNT:
		_spawn_animal("wolf", i, true, false)
	for i in BEAR_COUNT:
		_spawn_animal("bear", i, true, false)
	for i in BOAR_COUNT:
		_spawn_animal("boar", i, true, false)


func _spawn_animal(type: String, index: int, want_visible: bool, boss: bool) -> void:
	var pos := Vector3.INF
	var yaw := rng.randf_range(0.0, TAU)
	if want_visible:
		var vis := _pick_visible_spawn_point(50.0, 150.0)
		if vis == Vector3.INF:
			vis = _pick_visible_spawn_point(40.0, 120.0)
		if vis != Vector3.INF:
			pos = vis
			var d := _player_eye() - pos
			d.y = 0.0
			if d.length_squared() > 0.04:
				yaw = atan2(-d.x, -d.z)
	if pos == Vector3.INF:
		pos = _pick_spawn_point()
	if pos == Vector3.INF:
		return
	# железная посадка: физический луч сверху вниз → реальная точка земли
	pos.y = _ground_snap(pos.x, pos.z) + 0.05
	if pos.y < WorldScript.WATER_LEVEL + 0.3:
		return
	var animal := AnimalScript.new()
	animal.name = "%s_%d" % [type, index]
	animal.animal_type = type
	animal.is_boss = boss
	animal.setup(world, controller, self)
	animal.position = pos
	animal.rotation.y = yaw
	add_child(animal)
	animal.died.connect(_on_animal_died)
	animal.wounded.connect(_on_animal_wounded)
	animals.append(animal)


func _ground_snap(x: float, z: float) -> float:
	var from := Vector3(x, 500.0, z)
	var to := Vector3(x, -500.0, z)
	var q := PhysicsRayQueryParameters3D.create(from, to, 1)
	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(q)
	if not hit.is_empty():
		return float(hit.position.y)
	return WorldScript.height_at(x, z)


func _player_eye() -> Vector3:
	if controller != null and controller.camera != null:
		return controller.camera.global_position
	return Vector3(0.0, WorldScript.height_at(0.0, 0.0) + 1.62, 0.0)


func _los_clear(from: Vector3, to: Vector3) -> bool:
	var q := PhysicsRayQueryParameters3D.create(from, to, 1)
	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(q)
	return hit.is_empty()


func _pick_visible_spawn_point(min_dist: float, max_dist: float) -> Vector3:
	"""Точка в прямой видимости впереди игрока (сектор ~100°) на поляне/опушке."""
	var eye := _player_eye()
	var fwd: Vector3 = -controller.camera.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.01:
		fwd = Vector3(0.0, 0.0, -1.0)
	fwd = fwd.normalized()
	for attempt in 320:
		var ang := rng.randf_range(-0.9, 0.9)
		var dist := rng.randf_range(min_dist, max_dist)
		var ca := cos(ang)
		var sa := sin(ang)
		var dir := Vector3(fwd.x * ca - fwd.z * sa, 0.0, fwd.x * sa + fwd.z * ca)
		var x := eye.x + dir.x * dist
		var z := eye.z + dir.z * dist
		var h: float = WorldScript.height_at(x, z)
		if h < WorldScript.WATER_LEVEL + 0.8:
			continue
		var n: Vector3 = WorldScript.normal_at(x, z)
		if n.y < 0.74:
			continue
		if not WorldScript.is_clearing_edge(x, z):
			continue
		var head := Vector3(x, h + 1.4, z)
		if _los_clear(head, eye):
			return Vector3(x, h + 0.06, z)
	return Vector3.INF


func _pick_spawn_point() -> Vector3:
	for attempt in 64:
		var ang := rng.randf_range(0.0, TAU)
		var dist := rng.randf_range(28.0, 150.0)
		var x := cos(ang) * dist
		var z := sin(ang) * dist
		var h: float = WorldScript.height_at(x, z)
		if h < WorldScript.WATER_LEVEL + 0.6:
			continue
		var n: Vector3 = WorldScript.normal_at(x, z)
		if n.y < 0.72:
			continue
		return Vector3(x, h + 0.06, z)
	return Vector3.INF


# ================================================================= стая и чутьё
func notify_wolf_pack(target_pos: Vector3) -> void:
	"""Стая волков синхронно переходит на добычу."""
	for a in animals:
		if is_instance_valid(a) and a.animal_type == "wolf" and not a.is_dead():
			a.pack_join(target_pos)


func _on_call_used(pos: Vector3) -> void:
	if hud != null:
		hud.on_call_used()
	for a in animals:
		if is_instance_valid(a) and not a.is_dead() and a.animal_type == "deer":
			a.attracted_by(pos)


func _on_sense_toggled(on: bool) -> void:
	if world != null and world.has_method("set_hunter_sense"):
		world.set_hunter_sense(on)
	if hud != null:
		hud.sense_on = on


func _on_binocular_toggled(_on: bool) -> void:
	if hud != null:
		hud.on_binocular_toggled()


func _on_inspect_pressed() -> void:
	var eye := _player_eye()
	var best: Node3D = null
	var best_d := 4.5
	for a in animals:
		if is_instance_valid(a) and a.is_dead():
			var d: float = eye.distance_to(a.global_position)
			if d < best_d and _los_clear(eye, a.global_position + Vector3(0.0, 0.6, 0.0)):
				best = a
				best_d = d
	if best != null and hud != null and hud.has_method("show_trophy_card"):
		hud.show_trophy_card(best.trophy_data)


# ================================================================= события оружия
func _on_weapon_fired(pos: Vector3, dir: Vector3, loudness: float) -> void:
	shots += 1
	for a in animals:
		if is_instance_valid(a) and not a.is_dead():
			a.hear_gunshot(pos, loudness)
	if hud != null:
		hud.on_gunshot(loudness)


func _on_weapon_sfx(kind: String) -> void:
	if hud != null:
		hud.on_weapon_sfx(kind)


func play_animal_sound(kind: String) -> void:
	if hud != null and hud.has_method("on_animal_sound"):
		hud.on_animal_sound(kind)


func _on_bullet_impact(kind: String, _pos: Vector3) -> void:
	if kind == "flesh":
		hits += 1
		if hud != null:
			hud.flash_hitmarker()


func _on_animal_died(animal: Node3D, trophy: Dictionary) -> void:
	trophies += 1
	animals.erase(animal)
	if hud != null:
		hud.show_trophy(trophy, trophies)
	# хищник убит — волки/медведи не мстят, олени не реагируют


func _on_animal_wounded(_animal: Node3D, _severity: String) -> void:
	if hud != null:
		hud.flash_hitmarker()
