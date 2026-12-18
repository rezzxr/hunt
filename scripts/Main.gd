extends Node3D
## Main.gd — корневой оркестратор: создаёт мир, охотника, оружие, ИИ зверя и HUD,
## связывает все сигналы и управляет глобальным состоянием охоты.

const WorldScript := preload("res://scripts/WorldAndNature.gd")
const WeaponScript := preload("res://scripts/MasterWeaponAndBallistics.gd")
const ControllerScript := preload("res://scripts/HunterController.gd")
const AnimalScript := preload("res://scripts/AnimalMeshAndAI.gd")
const AudioHUDScript := preload("res://scripts/ProceduralAudioAndHUD.gd")

const DEER_COUNT := 9
const BOAR_COUNT := 4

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

	_spawn_animals()

	weapon.fired.connect(_on_weapon_fired)
	weapon.sfx.connect(_on_weapon_sfx)


func _process(delta: float) -> void:
	session_time += delta
	if hud != null:
		hud.session_time = session_time


func _spawn_animals() -> void:
	for i in DEER_COUNT:
		_spawn_animal("deer", i < 5)
	for i in BOAR_COUNT:
		_spawn_animal("boar", i < 2)


func _spawn_animal(type: String, want_visible: bool) -> void:
	var pos := Vector3.INF
	var yaw := rng.randf_range(0.0, TAU)
	if want_visible:
		var vis := _pick_visible_spawn_point()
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
	var animal := AnimalScript.new()
	animal.name = "%s_%d" % [type, animals.size()]
	animal.animal_type = type
	animal.setup(world, controller)
	animal.position = pos
	animal.rotation.y = yaw
	add_child(animal)
	animal.died.connect(_on_animal_died)
	animal.wounded.connect(_on_animal_wounded)
	animals.append(animal)


func _player_eye() -> Vector3:
	if controller != null and controller.camera != null:
		return controller.camera.global_position
	return Vector3(0.0, WorldScript.height_at(0.0, 0.0) + 1.62, 0.0)


func _los_clear(from: Vector3, to: Vector3) -> bool:
	var q := PhysicsRayQueryParameters3D.create(from, to, 1)
	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(q)
	return hit.is_empty()


func _pick_visible_spawn_point() -> Vector3:
	var eye := _player_eye()
	for attempt in 96:
		var ang := rng.randf_range(0.0, TAU)
		var dist := rng.randf_range(40.0, 120.0)
		var x := cos(ang) * dist
		var z := sin(ang) * dist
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


func _on_animal_wounded(_animal: Node3D, _severity: String) -> void:
	if hud != null:
		hud.flash_hitmarker()
