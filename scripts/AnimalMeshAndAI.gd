extends CharacterBody3D
## AnimalMeshAndAI.gd — скиннинг-модель зверя из assets/models/*.glb (скелет + AnimationPlayer:
## Idle/Walk/Run/Graze/Death), анатомические хитбоксы на костях скелета (мозг/сердце/лёгкие/корпус,
## позиции костей через get_bone_global_pose), конечный автомат ИИ с NavigationAgent3D, три органа
## чувств (зрение-конус+рейкаст, слух, обоняние по вектору ветра) и система выслеживания:
## светящиеся следы крови и копытные отпечатки с тяжестью ранения при наведении.

signal died(animal: Node3D, trophy: Dictionary)
signal wounded(animal: Node3D, severity: String)

enum State { FEED, WALK, ALERT, PANIC, WOUNDED, EXHAUST, HUNT, ATTACK, DEAD }

const L_WORLD := 1
const L_HITBOX := 4
const L_ANIMAL := 8

const DEER_SPEED_WALK := 1.6
const DEER_SPEED_TROT := 4.2
const DEER_SPEED_PANIC := 8.7
const BOAR_SPEED_WALK := 1.4
const BOAR_SPEED_TROT := 3.6
const BOAR_SPEED_PANIC := 6.9
const WOLF_SPEED_WALK := 2.0
const WOLF_SPEED_TROT := 6.5
const WOLF_SPEED_PANIC := 10.5
const BEAR_SPEED_WALK := 1.6
const BEAR_SPEED_TROT := 4.6
const BEAR_SPEED_PANIC := 8.2

const SMELL_RANGE := 150.0
const BEAR_ROAR_RANGE := 30.0

const DeerScene := preload("res://assets/models_cc0/deer.glb")
const BoarScene := preload("res://assets/models_sculpted/boar.glb")
const WolfScene := preload("res://assets/models_cc0/wolf.glb")
const BearScene := preload("res://assets/models_cc0/bear.glb")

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
var flee_timer := 0.0
var corpse_timer := 0.0
var size_k := 1.0
var antler_tines := 0
var is_boss := false
var main_ref: Node = null
var trophy_data: Dictionary = {}
var last_shot_dist := 0.0
var last_shot_energy := 0.0
var attack_cooldown := 0.0
var _rear_lock := 0.0
var roar_cooldown := 0.0
var pack_target := Vector3.ZERO
var has_pack_target := false
var _hunt_retarget := 0.0
var attack_landed := false
var rng := RandomNumberGenerator.new()

var model_root: Node3D
var skeleton: Skeleton3D
var anim: AnimationPlayer
var _biomech: Node = null
var last_hit_dir := Vector3(0.0, 0.0, -1.0)
var anim_clip := ""
var nav: NavigationAgent3D
var hitbox_areas: Array = []
var hitbox_specs: Array = []
var main_shape: CollisionShape3D


func setup(w: Node, p: Node, m: Node = null) -> void:
	world = w
	player = p
	main_ref = m


func is_dead() -> bool:
	return state == State.DEAD


func _ready() -> void:
	rng.seed = randi()
	sense_offset = rng.randf_range(0.0, 0.3)
	size_k = rng.randf_range(0.86, 1.22)
	if is_boss and animal_type == "deer":
		size_k = 1.28
		antler_tines = 10
	max_health = _max_health_for()
	health = max_health

	_build_body()
	_build_collision_and_hitboxes()
	_build_navigation()
	_snap_to_ground()
	_enter(State.FEED)
	if not is_herbivore():
		_enter(State.WALK)
	_pick_wander_target()


func is_herbivore() -> bool:
	return animal_type == "deer" or animal_type == "boar"


func is_predator() -> bool:
	return animal_type == "wolf" or animal_type == "bear"


func is_wounded() -> bool:
	return state == State.WOUNDED


func _max_health_for() -> float:
	match animal_type:
		"boar":
			return 135.0
		"wolf":
			return 110.0
		"bear":
			return 280.0
	return 100.0


func _snap_to_ground() -> void:
	"""Железная посадка: физический луч сверху вниз — копыта строго на земле."""
	var x := global_position.x
	var z := global_position.z
	var q := PhysicsRayQueryParameters3D.create(
		Vector3(x, 500.0, z), Vector3(x, -500.0, z), L_WORLD)
	var hit: Dictionary = get_world_3d().direct_space_state.intersect_ray(q)
	var y: float
	if not hit.is_empty():
		y = float(hit.position.y) + 0.05
	else:
		y = WorldScriptRef.height_at(x, z) + 0.05
	if y < WorldScriptRef.WATER_LEVEL + 0.3:
		y = WorldScriptRef.height_at(x, z) + 0.05
	global_position = Vector3(x, y, z)
	velocity = Vector3.ZERO


# ================================================================= модель
var clip_walk := "Walk"
var clip_run := "Run"
var clip_graze := ""
var clip_attack := ""


func _first_clip(candidates: Array) -> String:
	for cname in candidates:
		if anim != null and anim.has_animation(str(cname)):
			return str(cname)
	return ""


func _build_body() -> void:
	var scene: PackedScene
	match animal_type:
		"boar":
			scene = BoarScene
		"wolf":
			scene = WolfScene
		"bear":
			scene = BearScene
		_:
			scene = DeerScene
	var inst: Node = scene.instantiate()
	model_root = Node3D.new()
	model_root.name = "Model"
	add_child(model_root)
	inst.name = "Skin"
	model_root.add_child(inst)
	# авто-масштаб: привести AABB модели к целевой высоте вида
	var fit := _fit_scale(inst)
	size_k *= fit
	model_root.scale = Vector3(size_k, size_k, size_k)
	skeleton = _find_skeleton(inst)
	anim = _find_anim(inst)
	if skeleton == null:
		push_error("%s.glb: Skeleton3D не найден" % animal_type)
	if anim == null:
		push_error("%s.glb: AnimationPlayer не найден" % animal_type)
	else:
		clip_walk = _first_clip(["Walk", "Trot"])
		clip_run = _first_clip(["Run", "Gallop", "Sprint", "Charge"])
		if clip_walk == "":
			clip_walk = clip_run if clip_run != "" else "Idle"
		if clip_run == "":
			clip_run = clip_walk
		clip_graze = _first_clip(["Graze", "Eating"])
		clip_attack = _first_clip(["Attack", "Attack_Headbutt", "Attack_Kick", "Bite", "Swipe"])
		for cname in ["Idle", "Idle_2", clip_walk, clip_run, clip_graze, clip_attack, "Trot", "Sprint",
				"Charge", "Gallop"]:
			if cname != "" and anim.has_animation(cname):
				anim.get_animation(cname).loop_mode = Animation.LOOP_LINEAR
		if anim.has_animation("Death"):
			anim.get_animation("Death").loop_mode = Animation.LOOP_NONE
		if clip_attack != "" and anim.has_animation(clip_attack):
			anim.get_animation(clip_attack).loop_mode = Animation.LOOP_NONE
		var idle_clip := _first_clip(["Idle", "Idle_2", "Armature|Idle"])
		if idle_clip == "":
			idle_clip = "Idle"
		anim.play(idle_clip)
		anim_clip = idle_clip
	# срез юбочным краем25м на всех меш-нодах + биомеханика (IK/пружины/рэгдолл)
	_set_cull_margin(inst, 50.0)
	_biomech = Node.new()
	_biomech.set_script(load("res://scripts/AnimalBiomechanics.gd"))
	_biomech.name = "Biomechanics"
	add_child(_biomech)
	_biomech.call("setup", self, skeleton, model_root)


var _model_set_index := 0


func swap_model_set_index(idx: int) -> void:
	"""F2: 0-сколпт2048, 1-скачанные CC0, 2-собственный сколпт1024 (п.18)."""
	if idx == _model_set_index:
		return
	_model_set_index = idx
	if model_root == null:
		return
	var old: Node = model_root.get_node_or_null("Skin")
	var path := ""
	match idx:
		1:
			path = "res://assets/models_downloaded/%s.glb" % animal_type
		2:
			path = "res://assets/models_sculpted/%s.glb" % animal_type
		_:
			match animal_type:
				"boar":
					path = "res://assets/models_sculpted/boar.glb"
				"wolf":
					path = "res://assets/models_cc0/wolf.glb"
				"bear":
					path = "res://assets/models_cc0/bear.glb"
				_:
					path = "res://assets/models_cc0/deer.glb"
	if not ResourceLoader.exists(path):
		if idx == 2:
			# сколпт ещё не собран — откат на дефолт
			_model_set_index = 0
			match animal_type:
				"boar":
					path = "res://assets/models_sculpted/boar.glb"
				"wolf":
					path = "res://assets/models_cc0/wolf.glb"
				"bear":
					path = "res://assets/models_cc0/bear.glb"
				_:
					path = "res://assets/models_cc0/deer.glb"
		else:
			return
	if not ResourceLoader.exists(path):
		return
	var packed := load(path) as PackedScene
	if packed == null:
		return
	var inst: Node = packed.instantiate()
	inst.name = "Skin"
	if old != null:
		model_root.remove_child(old)
		old.free()
	model_root.add_child(inst)
	_set_cull_margin(inst, 50.0)
	skeleton = _find_skeleton(inst)
	anim = _find_anim(inst)
	if anim != null:
		clip_walk = _first_clip(["Walk", "Trot"])
		clip_run = _first_clip(["Run", "Gallop", "Sprint", "Charge"])
		if clip_walk == "":
			clip_walk = clip_run if clip_run != "" else "Idle"
		if clip_run == "":
			clip_run = clip_walk
		clip_graze = _first_clip(["Graze", "Eating"])
		clip_attack = _first_clip(["Attack", "Attack_Headbutt", "Attack_Kick", "Bite", "Swipe"])
		for cname in [IdleName(), "Idle_2", clip_walk, clip_run, clip_graze, clip_attack]:
			if cname != "" and anim.has_animation(cname):
				anim.get_animation(cname).loop_mode = Animation.LOOP_LINEAR
		if anim.has_animation("Death"):
			anim.get_animation("Death").loop_mode = Animation.LOOP_NONE
		anim.play(IdleName())
		anim_clip = IdleName()
	if _biomech != null and _biomech.has_method("setup"):
		_biomech.call("setup", self, skeleton, model_root)
	_update_hitboxes()


func IdleName() -> String:
	return "Idle"


func _set_cull_margin(n: Node, margin: float) -> void:
	"""extra_cull_margin живёт на GeometryInstance3D — обходим все меши тела."""
	if n is MeshInstance3D:
		(n as MeshInstance3D).extra_cull_margin = margin
	for c in n.get_children():
		_set_cull_margin(c, margin)


func _target_height() -> float:
	match animal_type:
		"deer":
			return 1.55
		"wolf":
			return 0.95
		"boar":
			return 0.78
		"bear":
			return 1.85
	return 1.5


func _fit_scale(root: Node) -> float:
	"""Масштаб модели так, чтобы её AABB по высоте совпал с целевой."""
	var aabb := AABB()
	var first := true
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		var mi := n as MeshInstance3D
		if mi != null and mi.mesh != null:
			var b: AABB = mi.get_aabb()
			var to_root: Transform3D = root.global_transform.affine_inverse() * mi.global_transform
			var corners := PackedVector3Array()
			for i in 8:
				var c := b.get_endpoint(i)
				corners.append(to_root * c)
			var lb := AABB(corners[0], Vector3.ZERO)
			for i in range(1, 8):
				lb = lb.expand(corners[i])
			if first:
				aabb = lb
				first = false
			else:
				aabb = aabb.merge(lb)
		for c in n.get_children():
			stack.append(c)
	if first or aabb.size.y < 0.01:
		return 1.0
	var target := _target_height()
	return target / aabb.size.y


func _find_skeleton(n: Node) -> Skeleton3D:
	if n is Skeleton3D:
		return n as Skeleton3D
	for c in n.get_children():
		var r := _find_skeleton(c)
		if r != null:
			return r
	return null


func _find_anim(n: Node) -> AnimationPlayer:
	if n is AnimationPlayer:
		return n as AnimationPlayer
	for c in n.get_children():
		var r := _find_anim(c)
		if r != null:
			return r
	return null


# ================================================================= коллизия и хитбоксы
func _build_collision_and_hitboxes() -> void:
	main_shape = CollisionShape3D.new()
	var box := BoxShape3D.new()
	var sh_pos: Vector3
	var sh_size: Vector3
	match animal_type:
		"deer":
			sh_pos = Vector3(0.0, 0.72, -0.35)
			sh_size = Vector3(0.5, 1.15, 1.55)
		"wolf":
			sh_pos = Vector3(0.0, 0.5, -0.42)
			sh_size = Vector3(0.36, 0.85, 1.4)
		"bear":
			sh_pos = Vector3(0.0, 0.78, -0.4)
			sh_size = Vector3(0.72, 1.35, 1.8)
		_:
			sh_pos = Vector3(0.0, 0.45, -0.4)
			sh_size = Vector3(0.56, 0.78, 1.4)
	box.size = sh_size
	main_shape.shape = box
	main_shape.position = sh_pos
	model_root.add_child(main_shape)
	collision_layer = L_ANIMAL
	collision_mask = L_WORLD
	var regions: Array
	if animal_type == "deer":
		regions = [
			{"region": "brain", "bone": "head", "off": Vector3(0.0, 0.06, -0.16), "r": 0.13},
			{"region": "heart", "bone": "spine2", "off": Vector3(0.03, -0.05, -0.13), "r": 0.15},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.03, -0.17), "r": 0.19},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.03, 0.01), "r": 0.19},
			{"region": "body", "bone": "spine1", "off": Vector3(0.0, 0.06, 0.15), "box": Vector3(0.55, 0.7, 0.95)},
		]
	elif animal_type == "wolf":
		regions = [
			{"region": "brain", "bone": "head", "off": Vector3(0.0, 0.04, -0.14), "r": 0.10},
			{"region": "heart", "bone": "spine2", "off": Vector3(0.02, -0.04, -0.10), "r": 0.11},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.02, -0.13), "r": 0.14},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.02, 0.02), "r": 0.14},
			{"region": "body", "bone": "spine1", "off": Vector3(0.0, 0.04, 0.1), "box": Vector3(0.4, 0.5, 0.9)},
		]
	elif animal_type == "bear":
		regions = [
			{"region": "brain", "bone": "head", "off": Vector3(0.0, 0.06, -0.18), "r": 0.15},
			{"region": "heart", "bone": "spine2", "off": Vector3(0.03, -0.05, -0.15), "r": 0.19},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.04, -0.20), "r": 0.24},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.04, 0.02), "r": 0.24},
			{"region": "body", "bone": "spine1", "off": Vector3(0.0, 0.07, 0.16), "box": Vector3(0.8, 0.85, 1.2)},
		]
	else:
		regions = [
			{"region": "brain", "bone": "head", "off": Vector3(0.0, 0.04, -0.15), "r": 0.12},
			{"region": "heart", "bone": "spine2", "off": Vector3(0.02, -0.04, -0.11), "r": 0.14},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.03, -0.15), "r": 0.17},
			{"region": "lungs", "bone": "spine2", "off": Vector3(0.0, 0.03, 0.02), "r": 0.17},
			{"region": "body", "bone": "spine1", "off": Vector3(0.0, 0.05, 0.1), "box": Vector3(0.6, 0.6, 0.85)},
		]
	for reg in regions:
		var area := Area3D.new()
		area.name = "Hit_%s" % reg["region"]
		area.collision_layer = L_HITBOX
		area.collision_mask = 0
		area.monitoring = false
		area.monitorable = true
		var cs := CollisionShape3D.new()
		if reg.has("r"):
			var sph := SphereShape3D.new()
			sph.radius = reg["r"]
			cs.shape = sph
		else:
			var bx := BoxShape3D.new()
			bx.size = reg["box"]
			cs.shape = bx
		area.add_child(cs)
		area.set_meta("region", reg["region"])
		if skeleton != null:
			skeleton.add_child(area)
		else:
			add_child(area)
		hitbox_areas.append(area)
		hitbox_specs.append({"area": area, "bone": reg["bone"], "off": reg["off"]})
	_update_hitboxes()


func _update_hitboxes() -> void:
	if skeleton == null:
		return
	for spec in hitbox_specs:
		var area: Area3D = spec["area"]
		var idx: int = skeleton.find_bone(spec["bone"])
		if idx < 0:
			continue
		var pose: Transform3D = skeleton.get_bone_global_pose(idx)
		area.position = pose.origin + spec["off"]


func _eye_position() -> Vector3:
	if skeleton == null:
		return global_position + Vector3(0.0, 1.2, 0.0)
	var idx: int = skeleton.find_bone("head")
	if idx < 0:
		return global_position + Vector3(0.0, 1.2, 0.0)
	var pose: Transform3D = skeleton.get_bone_global_pose(idx)
	var off := Vector3(0.0, 0.1, -0.14)
	match animal_type:
		"wolf":
			off = Vector3(0.0, 0.07, -0.13)
		"bear":
			off = Vector3(0.0, 0.1, -0.17)
		"boar":
			off = Vector3(0.0, 0.04, -0.11)
	return skeleton.global_transform * (pose.origin + off)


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
	if new_state == State.ALERT and animal_type == "deer":
		if _biomech != null:
			_biomech.call("on_alarm")
		if main_ref != null and main_ref.has_method("play_animal_sound"):
			main_ref.play_animal_sound("deer_snort")
	if new_state == State.PANIC and animal_type == "boar" \
			and main_ref != null and main_ref.has_method("play_animal_sound"):
		main_ref.play_animal_sound("boar_grunt")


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
	if is_predator():
		if add > 0.6 and state != State.HUNT and state != State.ATTACK:
			pack_target = pos
			has_pack_target = true
			_enter(State.HUNT)
	elif add > 1.1 and state != State.PANIC and stamina > 14.0:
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
	match animal_type:
		"wolf":
			return WOLF_SPEED_PANIC
		"bear":
			return BEAR_SPEED_PANIC
		"boar":
			return BOAR_SPEED_PANIC
	return DEER_SPEED_PANIC


func _walk_speed() -> float:
	match animal_type:
		"wolf":
			return WOLF_SPEED_WALK
		"bear":
			return BEAR_SPEED_WALK
		"boar":
			return BOAR_SPEED_WALK
	return DEER_SPEED_WALK


func _trot_speed() -> float:
	match animal_type:
		"wolf":
			return WOLF_SPEED_TROT
		"bear":
			return BEAR_SPEED_TROT
		"boar":
			return BOAR_SPEED_TROT
	return DEER_SPEED_TROT


func _attack_range() -> float:
	# п.33: честный урон — дистанция удара ≤ 2.6 м
	return 2.2 if animal_type == "wolf" else 2.6


# ================================================================= хищники
func _play_roar() -> void:
	if main_ref != null and main_ref.has_method("play_animal_sound"):
		var kind := "bear_roar" if animal_type == "bear" else "wolf_howl"
		main_ref.play_animal_sound(kind)
	if animal_type == "bear" and anim != null and anim.has_animation("Rear"):
		_rear_lock = 1.6


func _hunt_target() -> Vector3:
	"""Цель охоты: общая точка стаи → раненый зверь → игрок."""
	if has_pack_target:
		return pack_target
	if main_ref != null and main_ref.get("animals") != null:
		var best_d := 60.0
		var best_pos := Vector3.INF
		for a in main_ref.animals:
			if a == self or not is_instance_valid(a):
				continue
			if a.has_method("is_wounded") and a.is_wounded() and not a.is_dead():
				var dd: float = global_position.distance_to(a.global_position)
				if dd < best_d:
					best_d = dd
					best_pos = a.global_position
		if best_pos != Vector3.INF:
			return best_pos
	if player != null:
		return player.global_position
	return global_position


func pack_join(target_pos: Vector3) -> void:
	if not is_predator() or state == State.DEAD:
		return
	pack_target = target_pos
	has_pack_target = true
	_hunt_retarget = 0.0
	_enter(State.HUNT)


func attracted_by(pos: Vector3) -> void:
	"""Манок: ближайшие олени настораживаются и идут в сторону звука."""
	if state == State.DEAD or not is_herbivore():
		return
	last_stimulus = pos
	has_stimulus = true
	alertness = minf(3.0, alertness + 1.4)
	detect_level = minf(3.0, detect_level + 0.6)
	wander_target = pos
	nav_dirty = true
	if state in [State.FEED, State.WALK, State.ALERT]:
		_enter(State.WALK)


func _land_attack() -> void:
	var dmg := 18.0
	if animal_type == "bear":
		dmg = 38.0
	if player != null and global_position.distance_to(player.global_position) <= _attack_range():
		if player.has_method("can_take_hit") and player.can_take_hit():
			player.take_damage(dmg)
			if player.has_method("notify_hit_landed"):
				player.notify_hit_landed()
			if main_ref != null and main_ref.has_method("play_animal_sound"):
				main_ref.play_animal_sound("player_hit")
			return
	if main_ref != null and main_ref.get("animals") != null:
		var prey: Node = null
		var best_d := _attack_range()
		for a in main_ref.animals:
			if a == self or not is_instance_valid(a) or a.is_dead():
				continue
			if a.has_method("is_wounded") and a.is_wounded():
				var dd: float = global_position.distance_to(a.global_position)
				if dd < best_d:
					best_d = dd
					prey = a
		if prey != null:
			prey.apply_hit("body", dmg * 1.6, -global_transform.basis.z, prey.global_position)


func _physics_process(delta: float) -> void:
	state_timer += delta
	var desired := Vector3.ZERO
	var speed := 0.0

	match state:
		State.FEED:
			if grazing and is_herbivore():
				speed = 0.0
				graze_timer -= delta
				if graze_timer <= 0.0:
					grazing = false
					_pick_wander_target()
			else:
				speed = _walk_speed() * 0.75
				desired = _steer(wander_target)
				if desired == Vector3.ZERO or global_position.distance_to(wander_target) < 3.0:
					if is_herbivore():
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
			attack_cooldown = maxf(0.0, attack_cooldown - delta)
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
				# кабан-таран: испуганный кабан разворачивается и бьёт клыками
				if animal_type == "boar" and attack_cooldown <= 0.0 \
						and dp < 6.5 and stamina > 18.0:
					attack_cooldown = 4.5
					attack_landed = false
					_enter(State.ATTACK)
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
		State.HUNT:
			attack_cooldown = maxf(0.0, attack_cooldown - delta)
			roar_cooldown = maxf(0.0, roar_cooldown - delta)
			_hunt_retarget -= delta
			var ht := _hunt_target()
			var hd := global_position.distance_to(ht)
			if animal_type == "bear" and hd < BEAR_ROAR_RANGE and roar_cooldown <= 0.0:
				roar_cooldown = 5.0
				_play_roar()
			if hd <= _attack_range():
				attack_landed = false
				_enter(State.ATTACK)
			else:
				speed = _max_speed() * 0.86
				desired = _steer(ht)
				# фланговая охота: волки заходят с чередующихся боков, не лбом
				if animal_type == "wolf" and hd > 7.0:
					var flank_side := (ht - global_position).cross(Vector3.UP)
					if flank_side.length_squared() > 0.01:
						flank_side = flank_side.normalized()
						var flank_sign := 1.0
						if int(String(name).split("_")[-1]) % 2 == 0:
							flank_sign = -1.0
						desired = _steer(ht + flank_side * flank_sign * 9.0)
				stamina = minf(100.0, stamina + 5.0 * delta)
				if state_timer > 26.0:
					has_pack_target = false
					enter_calm()
		State.ATTACK:
			speed = 0.0
			desired = Vector3.ZERO
			if animal_type == "boar":
				# таран: рывок клыками к цели, урон строго при контакте <=2.8м
				if player != null and state_timer < 1.1:
					desired = _steer(player.global_position)
					speed = 8.0
					if not attack_landed \
							and global_position.distance_to(player.global_position) <= 2.8:
						attack_landed = true
						_land_attack()
				elif not attack_landed:
					attack_landed = true
					_land_attack()
			elif not attack_landed and state_timer > 0.35:
				attack_landed = true
				_land_attack()
			if state_timer > 0.95:
				if animal_type == "boar":
					_enter(State.PANIC)
				else:
					_enter(State.HUNT)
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
		_update_bleeding_tracks(delta)
		# страховка: никогда не проваливаться под карту
		var gh := WorldScriptRef.height_at(global_position.x, global_position.z)
		if global_position.y < gh - 3.0:
			_snap_to_ground()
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


func _update_animation(delta: float) -> void:
	if anim == null:
		return
	var clip := anim_clip if anim_clip != "" else "Idle"
	var hspeed := Vector2(velocity.x, velocity.z).length()
	_rear_lock = maxf(0.0, _rear_lock - delta)
	if _rear_lock > 0.0 and state != State.DEAD and anim.has_animation("Rear"):
		clip = "Rear"
	elif state == State.DEAD:
		clip = "Death" if (anim != null and anim.has_animation("Death")) else clip
	elif state == State.ATTACK and clip_attack != "":
		clip = clip_attack
	elif grazing and (state == State.FEED or state == State.WOUNDED) and clip_graze != "":
		clip = clip_graze
	elif hspeed > 5.0 or (state in [State.PANIC, State.HUNT] and hspeed > 3.0):
		clip = clip_run if clip_run != "" else (clip_walk if clip_walk != "" else anim_clip)
	elif hspeed > 0.4:
		clip = clip_walk if clip_walk != "" else (clip_run if clip_run != "" else anim_clip)
	if clip != anim_clip:
		anim_clip = clip
		if anim.has_animation(clip):
			anim.play(clip, 0.18 if clip != "Death" else 0.08)
	if clip == clip_walk and clip_walk != "":
		anim.speed_scale = clampf(hspeed / 1.6, 0.55, 1.7)
	elif clip == clip_run and clip_run != "":
		anim.speed_scale = clampf(hspeed / 6.5, 0.6, 1.5)
	elif state == State.ATTACK:
		anim.speed_scale = 1.0
	else:
		anim.speed_scale = 1.0


var _breath_acc := 0.0


func _breath_tick(delta: float) -> void:
	"""Пар изо рта при t<10°C утром/вечером (п.7)."""
	if state == State.DEAD or world == null:
		return
	if main_ref == null or main_ref.get("weather") == null:
		return
	var w: Node = main_ref.weather
	if not w.has_method("is_breath_visible"):
		return
	if not w.is_breath_visible():
		return
	_breath_acc -= delta
	if _breath_acc > 0.0:
		return
	_breath_acc = 0.55
	if w.has_method("spawn_animal_breath"):
		var head := global_position + Vector3(0.0, 1.2, 0.0)
		var fwd := -global_transform.basis.z
		w.spawn_animal_breath(head, fwd)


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
				world.add_blood_track(global_position, sev, last_hit_region)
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
	var eye := _eye_position()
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
			var r: Variant = get_world_3d().direct_space_state.intersect_ray(q)
			var rd: Dictionary = r if r is Dictionary else {}
			var clear: bool = rd.is_empty() or rd.collider == player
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
	if is_predator() and state in [State.FEED, State.WALK, State.ALERT]:
		if detect_level > 0.9 or alertness > 1.3:
			_hunt_retarget = 0.0
			_enter(State.HUNT)
	elif state in [State.FEED, State.WALK, State.ALERT]:
		if (detect_level > 1.4 or alertness > 1.9) and stamina > 14.0:
			_start_panic()
		elif (detect_level > 0.5 or alertness > 0.7) and state in [State.FEED, State.WALK]:
			_enter(State.ALERT)
	elif state == State.WOUNDED:
		if detect_level > 1.6 and stamina > 18.0:
			_start_panic()


# ================================================================= урон и смерть
func apply_hit(region: String, dmg: float, dir: Vector3, _pos: Vector3,
		shot_dist: float = 0.0, shot_energy: float = 0.0) -> void:
	if state == State.DEAD:
		return
	last_hit_region = region
	last_shot_dist = shot_dist
	last_shot_energy = shot_energy
	last_hit_dir = dir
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
	# нелетальное ранение:35% — хромота на случайную ногу
	if _biomech != null and rng.randf() < 0.35:
		var sides := ["FL", "FR", "BL", "BR"]
		_biomech.call("set_lame", sides[rng.randi_range(0, 3)])
	alertness = 3.0
	detect_level = maxf(detect_level, 1.3)
	if player != null:
		last_stimulus = player.global_position
		has_stimulus = true
	if state != State.PANIC and state != State.HUNT and state != State.ATTACK:
		if is_predator():
			if player != null:
				last_stimulus = player.global_position
				has_stimulus = true
			_hunt_retarget = 0.0
			_enter(State.HUNT)
		elif health < max_health * 0.55 or bleeding > 0.5:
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
	if _biomech != null and is_instance_valid(_biomech):
		_biomech.call("start_ragdoll", last_hit_dir, last_shot_energy)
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
			"name": "Благородный олень" + (" (вожак)" if is_boss else ""),
			"score": int(base * mult),
			"region": last_hit_region,
			"tines": tines,
			"weight": int(180.0 * size_k + rng.randf_range(0.0, 70.0)),
			"dist": last_shot_dist,
			"energy": last_shot_energy,
			"species": "deer",
		}
	elif animal_type == "boar":
		var base2 := int(46.0 * size_k + rng.randi_range(0, 26))
		trophy = {
			"name": "Кабан",
			"score": int(base2 * mult),
			"region": last_hit_region,
			"weight": int(60.0 * size_k + rng.randf_range(0.0, 30.0)),
			"dist": last_shot_dist,
			"energy": last_shot_energy,
			"species": "boar",
		}
	elif animal_type == "wolf":
		var base3 := int(74.0 * size_k + rng.randi_range(0, 24))
		trophy = {
			"name": "Серый волк",
			"score": int(base3 * mult),
			"region": last_hit_region,
			"weight": int(34.0 * size_k + rng.randf_range(0.0, 14.0)),
			"dist": last_shot_dist,
			"energy": last_shot_energy,
			"species": "wolf",
		}
	else:
		var base4 := int(170.0 * size_k + rng.randi_range(0, 60))
		trophy = {
			"name": "Бурый медведь",
			"score": int(base4 * mult),
			"region": last_hit_region,
			"weight": int(190.0 * size_k + rng.randf_range(0.0, 160.0)),
			"dist": last_shot_dist,
			"energy": last_shot_energy,
			"species": "bear",
		}
	trophy_data = trophy
	died.emit(self, trophy)


func _process(delta: float) -> void:
	_update_animation(delta)
	_update_hitboxes()
	_breath_tick(delta)
	if state == State.DEAD:
		# п.27: труп НИКОГДА не удаляется — оседает и остаётся в мире
		corpse_timer += delta
		if corpse_timer > 85.0:
			model_root.position.y -= delta * 0.08
		return
