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
const WeatherScript := preload("res://scripts/WeatherSystem.gd")
const StructuresScript := preload("res://scripts/WorldStructures.gd")
const WildlifeScript := preload("res://scripts/WildlifeActivity.gd")

const DEER_COUNT := 7
const WOLF_COUNT := 4
const BEAR_COUNT := 2
const BOAR_COUNT := 3

var world: Node3D
var controller: CharacterBody3D
var weapon: Node3D
var hud: Node3D
var animals: Array = []
var weather: Node
var structures: Node
var wildlife: Node
var _prompt_node: Label = null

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

	# погода (п.5, P) / постройки лагеря (п.11-13) / жизнь леса (п.14)
	weather = WeatherScript.new()
	weather.name = "WeatherSystem"
	add_child(weather)
	weather.setup(world, controller, controller.camera, hud)

	structures = StructuresScript.new()
	structures.name = "WorldStructures"
	add_child(structures)
	structures.setup(world, weapon)

	wildlife = WildlifeScript.new()
	wildlife.name = "WildlifeActivity"
	add_child(wildlife)
	wildlife.setup(world, controller.camera)

	controller.call_used.connect(_on_call_used)
	controller.sense_toggled.connect(_on_sense_toggled)
	controller.binocular_toggled.connect(_on_binocular_toggled)
	controller.inspect_pressed.connect(_on_inspect_pressed)
	weapon.fired.connect(_on_weapon_fired)
	weapon.sfx.connect(_on_weapon_sfx)
	_build_prompt_label()

	# террейн и его trimesh-коллизия уже созданы (world._ready отработал синхронно),
	# спавн откладываем на конец кадра — физика гарантированно готова принимать лучи
	call_deferred("_spawn_all_animals")


func _process(delta: float) -> void:
	session_time += delta
	if hud != null:
		hud.session_time = session_time
	_update_ammo_prompt()
	_process_bullet_cam(delta)
	# автотест: в headless-прогоне имитируем один выстрел (проверка ImmediateMesh/трассера)
	if OS.has_feature("headless") and not _headless_shot_done and session_time > 1.5:
		_headless_shot_done = true
		if weapon != null and weapon.has_method("can_fire") and weapon.can_fire():
			weapon._fire()


func _build_prompt_label() -> void:
	_prompt_node = Label.new()
	_prompt_node.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_prompt_node.add_theme_font_size_override("font_size", 20)
	_prompt_node.add_theme_color_override("font_color", Color(0.95, 0.92, 0.75))
	_prompt_node.anchor_left = 0.5
	_prompt_node.anchor_right = 0.5
	_prompt_node.anchor_top = 1.0
	_prompt_node.anchor_bottom = 1.0
	_prompt_node.offset_left = -280.0
	_prompt_node.offset_right = 280.0
	_prompt_node.offset_top = -120.0
	_prompt_node.offset_bottom = -88.0
	_prompt_node.visible = false
	add_child(_prompt_node)


func _update_ammo_prompt() -> void:
	if _prompt_node == null or structures == null:
		return
	var txt: String = structures.get_prompt()
	_prompt_node.visible = txt != ""
	_prompt_node.text = txt


## 0 — скульпт 2048 PBR (дефолт, самый красивый), 1 — скачанные CC0, 2 — собственный скульпт 1024
var _model_set := 0
var _map_visible := false
var _map_overlay: Control = null


func toggle_model_set() -> void:
	"""F2: цикл наборов моделей с плашкой (п.18): сколпт → CC0 → свой скульпт."""
	_model_set = (_model_set + 1) % 3
	for a in animals:
		if not is_instance_valid(a):
			continue
		if a.has_method("swap_model_set_index"):
			a.call("swap_model_set_index", _model_set)
	var labels := [
		"НАБОР: СКУЛЬПТ 2048 PBR (ДЕФОЛТ)",
		"НАБОР: СКАЧАННЫЕ CC0-МОДЕЛИ",
		"НАБОР: СОБСТВЕННЫЙ СКУЛЬПТ 1024",
	]
	if hud != null and hud.has_method("show_banner"):
		hud.show_banner(labels[_model_set])


func toggle_map() -> void:
	"""M: карта мира (п.37)."""
	_map_visible = not _map_visible
	if _map_overlay == null:
		_map_overlay = _build_map_overlay()
	if _map_overlay != null:
		_map_overlay.visible = _map_visible


func _build_map_overlay() -> Control:
	var layer := Control.new()
	layer.name = "MapOverlay"
	layer.set_anchors_preset(Control.PRESET_FULL_RECT)
	layer.visible = false
	var bg := ColorRect.new()
	bg.color = Color(0.04, 0.05, 0.03, 0.93)
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	layer.add_child(bg)
	var panel := Panel.new()
	panel.anchor_left = 0.18
	panel.anchor_right = 0.82
	panel.anchor_top = 0.12
	panel.anchor_bottom = 0.88
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.09, 0.1, 0.07)
	style.border_color = Color(0.55, 0.48, 0.3)
	style.set_border_width_all(3)
	style.set_corner_radius_all(8)
	panel.add_theme_stylebox_override("panel", style)
	layer.add_child(panel)
	var cv := _MapCanvas.new()
	cv.name = "MapCanvas"
	cv.world_ref = world
	cv.player_ref = controller
	panel.add_child(cv)
	return layer


func try_structures_interact() -> bool:
	"""E у ящика патронов — вызывается из контроллера."""
	if structures != null and structures.has_method("try_refill"):
		return structures.try_refill()
	return false


# ================================================================= спавн
func _spawn_all_animals() -> void:
	"""Железной спавн (п.3 ТЗ): 5-6 оленей + пара кабанов/волков РОВНО перед взглядом игрока."""
	var eye := _player_eye()
	var fwd: Vector3 = -controller.camera.global_transform.basis.z
	fwd.y = 0.0
	if fwd.length_squared() < 0.01:
		fwd = Vector3(0.0, 0.0, -1.0)
	fwd = fwd.normalized()
	print("PLAYER EYE AT: ", eye, " FWD: ", fwd)
	# раскладка: олени — дуга 40-90м, кабаны/волки — фланги
	var jobs: Array = []
	for i in 6:
		var ang := deg_to_rad(-26.0 + float(i) * 10.5)
		var dist := 48.0 + float(i) * 9.0
		jobs.append(["deer", i, ang, dist, i == 0])
	for i in 2:
		var ang := deg_to_rad(-46.0 if i == 0 else 46.0)
		var dist := 58.0 + float(i) * 20.0
		jobs.append(["boar", i, ang, dist, false])
	for i in 2:
		var ang := deg_to_rad(-68.0 if i == 0 else 68.0)
		var dist := 72.0 + float(i) * 16.0
		jobs.append(["wolf", i, ang, dist, false])
	var spawned := 0
	for job in jobs:
		var jtype: String = job[0]
		var jidx: int = job[1]
		var jang: float = job[2]
		var jdist: float = job[3]
		var jboss: bool = job[4]
		# поворачиваем угол от взгляда в мировые координаты
		var ca := cos(jang)
		var sa := sin(jang)
		var dir := Vector3(fwd.x * ca - fwd.z * sa, 0.0, fwd.x * sa + fwd.z * ca)
		var base := eye + dir * jdist
		# несколько кандидатов вокруг базовой точки
		var pos := Vector3.INF
		for k in 30:
			var ox := rng.randf_range(-12.0, 12.0)
			var oz := rng.randf_range(-12.0, 12.0)
			var px := base.x + ox
			var pz := base.z + oz
			if absf(px) > WorldScript.WORLD_SIZE * 0.5 - 8.0:
				continue
			if absf(pz) > WorldScript.WORLD_SIZE * 0.5 - 8.0:
				continue
			var h := _ground_snap(px, pz)
			if h < WorldScript.WATER_LEVEL + 0.5 or h > 34.0:
				continue
			# не внутри ствола (крона не мешает)
			var hit_t: Dictionary = world.tree_hit_test(Vector3(px, h + 0.8, pz))
			if not hit_t.is_empty() and hit_t.get("kind", "") == "wood":
				continue
			pos = Vector3(px, h + 0.05, pz)
			break
		if pos == Vector3.INF:
			# фолбэк: спираль впереди по взгляду
			for k in 40:
				var ang2 := rng.randf_range(-0.7, 0.7)
				var dist2 := rng.randf_range(42.0, 95.0)
				var ca2 := cos(ang2)
				var sa2 := sin(ang2)
				var dir2 := Vector3(fwd.x * ca2 - fwd.z * sa2, 0.0, fwd.x * sa2 + fwd.z * ca2)
				var px2 := eye.x + dir2.x * dist2
				var pz2 := eye.z + dir2.z * dist2
				var h2 := _ground_snap(px2, pz2)
				if h2 < WorldScript.WATER_LEVEL + 0.5 or h2 > 34.0:
					continue
				var hit2: Dictionary = world.tree_hit_test(Vector3(px2, h2 + 0.8, pz2))
				if not hit2.is_empty() and hit2.get("kind", "") == "wood":
					continue
				pos = Vector3(px2, h2 + 0.05, pz2)
				break
		if pos == Vector3.INF:
			# последний рубеж: точка на трассе взгляда без фильтров (только земля/вода)
			var px3 := eye.x + fwd.x * 55.0
			var pz3 := eye.z + fwd.z * 55.0
			var h3 := _ground_snap(px3, pz3)
			if h3 < WorldScript.WATER_LEVEL + 0.3:
				h3 = WorldScript.height_at(px3, pz3)
			pos = Vector3(px3, h3 + 0.05, pz3)
		# железная проверка: 40-100м строго перед взглядом
		var rel := Vector3(pos.x - eye.x, 0.0, pos.z - eye.z)
		var dxy := rel.length()
		if dxy < 40.0 or dxy > 100.0 or rel.dot(fwd) <= 0.0:
			var clamped := eye + fwd * clampf(dxy, 42.0, 95.0)
			var ch := _ground_snap(clamped.x, clamped.z)
			if ch >= WorldScript.WATER_LEVEL + 0.5 and ch <= 30.0 \
					and world.tree_hit_test(Vector3(clamped.x, ch + 1.0, clamped.z)).is_empty():
				pos = Vector3(clamped.x, ch + 0.05, clamped.z)
			else:
				push_warning("SPAWN REJECT %s #%d dist=%.1f" % [jtype, jidx, dxy])
				continue
		if not _spawn_one(jtype, jidx, pos, jboss):
			continue
		spawned += 1
	print("SPAWNED TOTAL: ", spawned, " / ", jobs.size())


func _spawn_one(type: String, index: int, pos: Vector3, boss: bool) -> bool:
	var d := _player_eye() - pos
	d.y = 0.0
	var yaw := rng.randf_range(0.0, TAU)
	if d.length_squared() > 0.04:
		yaw = atan2(-d.x, -d.z)
	var animal := AnimalScript.new()
	animal.name = "%s_%d" % [type, index]
	animal.animal_type = type
	animal.is_boss = boss
	animal.setup(world, controller, self)
	animal.position = pos
	animal.rotation.y = yaw
	add_child(animal)
	# НИКОГДА не исчезать (п.3 ТЗ): margin на всех визуальных узлах
	_apply_cull_margin(animal, 100.0)
	# принудительная посадка на землю после добавления в дерево
	animal._snap_to_ground()
	pos = animal.global_position
	animal.died.connect(_on_animal_died)
	animal.wounded.connect(_on_animal_wounded)
	animals.append(animal)
	var verts := _count_animal_verts(animal)
	print("SPAWNED %s AT: " % type.to_upper(), pos, " verts=", verts, " boss=", boss)
	return true


func _apply_cull_margin(root: Node, margin: float) -> void:
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		var vi := n as VisualInstance3D
		if vi != null:
			vi.extra_cull_margin = margin
		for c in n.get_children():
			stack.append(c)


func _count_animal_verts(animal: Node3D) -> int:
	var total := 0
	var stack: Array[Node] = [animal]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		var mi := n as MeshInstance3D
		if mi != null and mi.mesh != null:
			for si in mi.mesh.get_surface_count():
				var arr := mi.mesh.surface_get_arrays(si)
				if arr.size() > 0 and arr[0] is PackedVector3Array:
					total += (arr[0] as PackedVector3Array).size()
		for c in n.get_children():
			stack.append(c)
	return total


var _bullet_cam_t := 0.0
var _bullet_cam_target: Node3D = null
var _bullet_cam_from := Vector3.ZERO


func start_bullet_cam(animal: Node3D, shot_dist: float, region: String) -> void:
	"""Bullet Cam (п.38): смертельный выстрел >120 м в сердце/мозг — кинокамера вслед за пулей."""
	if shot_dist < 120.0:
		return
	if not (region == "heart" or region == "brain"):
		return
	_bullet_cam_t = 2.4
	_bullet_cam_target = animal
	if controller != null and controller.camera != null:
		_bullet_cam_from = controller.camera.global_position


func _process_bullet_cam(delta: float) -> void:
	if _bullet_cam_t <= 0.0 or _bullet_cam_target == null \
			or not is_instance_valid(_bullet_cam_target):
		_bullet_cam_t = 0.0
		return
	_bullet_cam_t -= delta
	var cam: Camera3D = controller.camera if controller != null else null
	if cam == null:
		return
	var tp: Vector3 = _bullet_cam_target.global_position + Vector3(0.0, 0.9, 0.0)
	var back: Vector3 = (tp - _bullet_cam_from)
	back.y = 0.0
	if back.length_squared() < 0.01:
		back = Vector3(0.0, 0.1, -1.0)
	back = back.normalized()
	var side := back.cross(Vector3.UP).normalized()
	var dist := clampf(_bullet_cam_from.distance_to(tp) * 0.22, 3.5, 14.0)
	var want := tp + back * dist + side * 1.1 + Vector3(0.0, 1.6, 0.0)
	cam.global_position = cam.global_position.lerp(want, 1.0 - exp(-4.5 * delta))
	var look := (tp - cam.global_position).normalized()
	var yaw := atan2(-look.x, -look.z)
	var pitch := asin(clampf(look.y, -1.0, 1.0))
	cam.rotation.y = lerp_angle(cam.rotation.y, yaw, 1.0 - exp(-5.0 * delta))
	cam.rotation.x = lerp_angle(cam.rotation.x, pitch, 1.0 - exp(-5.0 * delta))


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
	# птицы в небе срываются при выстреле (п.14)
	if wildlife != null and wildlife.has_method("scatter_birds"):
		wildlife.scatter_birds()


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
	# Bullet Cam: смертельный выстрел издалека в сердце/мозг (п.38)
	if animal.has_method("get") and _bullet_cam_t <= 0.0:
		var sd := float(animal.get("last_shot_dist"))
		var rg := str(animal.get("last_hit_region"))
		start_bullet_cam(animal, sd, rg)
	# хищник убит — волки/медведи не мстят, олени не реагируют


func _on_animal_wounded(_animal: Node3D, _severity: String) -> void:
	if hud != null:
		hud.flash_hitmarker()


class _MapCanvas:
	extends Control
	var world_ref: Node = null
	var player_ref: Node = null

	func _draw() -> void:
		var r := Rect2(Vector2.ZERO, size)
		# фон-бумага
		draw_rect(r, Color(0.16, 0.14, 0.09))
		# сетка координат
		for i in range(1, 8):
			var gx := size.x * float(i) / 8.0
			var gy := size.y * float(i) / 8.0
			draw_line(Vector2(gx, 0), Vector2(gx, size.y), Color(0.3, 0.27, 0.18, 0.5), 1.0)
			draw_line(Vector2(0, gy), Vector2(size.x, gy), Color(0.3, 0.27, 0.18, 0.5), 1.0)
		if world_ref == null:
			return
		var half: float = 240.0
		# река
		var river_pts := PackedVector2Array()
		for k in range(49):
			var wz := -240.0 + 480.0 * float(k) / 48.0
			var wx: float = 0.0
			if world_ref.has_method("river_z"):
				# river_z возвращает z по x — рисуем вдоль x при фиксированной z=0
				pass
			var p := _world_to_map(Vector2(wx, wz), half)
			river_pts.append(p)
		# вместо извилистой реки — прямая полоса реки z=river(0) через карту
		var river_line := PackedVector2Array([
			_world_to_map(Vector2(-240.0, 0.0), half),
			_world_to_map(Vector2(240.0, 0.0), half),
		])
		draw_polyline(river_line, Color(0.25, 0.45, 0.7, 0.85), 6.0, true)
		# лагерь
		var camp := _world_to_map(Vector2(6.0, -8.0), half)
		draw_rect(Rect2(camp - Vector2(5, 5), Vector2(10, 10)), Color(0.9, 0.55, 0.2))
		# игрок
		if player_ref != null:
			var pp: Vector3 = player_ref.global_position
			var pl := _world_to_map(Vector2(pp.x, pp.z), half)
			var d := size * 0.5
			draw_circle(pl, 7.0, Color(0.95, 0.9, 0.35))
			draw_circle(pl, 3.0, Color(0.2, 0.15, 0.05))
		# заголовок
		var font := get_theme_default_font()
		draw_string(font, Vector2(14, 26), "КАРТА УЧАСТКА   [M] — закрыть",
				HORIZONTAL_ALIGNMENT_LEFT, -1, 18, Color(0.85, 0.8, 0.6))

	func _world_to_map(xz: Vector2, half: float) -> Vector2:
		var u := (xz.x + half) / (half * 2.0)
		var v := (xz.y + half) / (half * 2.0)
		return Vector2(u * size.x, v * size.y)
