extends Node
## AnimalBiomechanics.gd — честная биомеханика зверя (без «езды капсулы»):
## 1. 4-Point Foot IK: четыре физических луча каждый кадр — копыта/лапы строго
##    на рельефе холмов и камней, с поворотом по нормали склона; корпус плавно
##    наклоняется по плоскости лап (пружина) и кренится внутрь виража.
## 2. Инерция позвоночника, шеи, хвоста и головы: критически-задемпфированные
##    пружины, голова и уши поворачиваются к угрозе независимо от тела.
## 3. Хромота на подстреленную ногу (lame_leg) + покачивание корпуса.
## 4. Настоящий PhysicalBone3D-Ragdoll при смерти: анимация мгновенно
##    отключается, включается симуляция костей с ConeTwist-ограничениями
##    суставов, туша валится по инерции от пули и катится вниз по склону.
## Узел добавляется ПОСЛЕ Model в дереве — _process идёт после AnimationPlayer.

const L_WORLD := 1
const L_PLAYER := 2

const IK_MAX_REACH := 0.75
const IK_SNAP_V := 0.16
const BODY_TILT_MAX := 0.16
const LOOK_MAX_YAW := 1.05

var animal: CharacterBody3D = null
var skeleton: Skeleton3D = null
var model_root: Node3D = null

var lame_leg := ""
var ragdoll := false
var tail_flag := 0.0

var _legs: Array = []
var _pitch := 0.0
var _roll := 0.0
var _bank := 0.0
var _look_yaw := 0.0
var _look_yaw_v := 0.0
var _neck_lag := 0.0
var _neck_lag_v := 0.0
var _yaw_prev := 0.0
var _yaw_vel := 0.0
var _ear_timer := 1.5
var _ear_pulse := 0.0
var _limp_phase := 0.0
var _sim: PhysicalBoneSimulator3D = null
var _pb: Dictionary = {}
var _pb_names: Array = []
var _trample_t := 0.0


func setup(a: CharacterBody3D, skel: Skeleton3D, root3d: Node3D) -> void:
	animal = a
	skeleton = skel
	model_root = root3d
	for side in ["FL", "FR", "BL", "BR"]:
		var u := skeleton.find_bone("leg%s_u" % side)
		var l := skeleton.find_bone("leg%s_l" % side)
		var c := skeleton.find_bone("leg%s_c" % side)
		var f := skeleton.find_bone("leg%s_f" % side)
		if u < 0 or l < 0 or c < 0 or f < 0:
			continue
		var pole := Vector3(0.0, 0.0, -1.0) if side == "FL" or side == "FR" \
				else Vector3(0.0, 0.0, 1.0)
		_legs.append({"side": side, "u": u, "l": l, "c": c, "f": f, "pole": pole})
	_yaw_prev = animal.rotation.y


# ================================================================= рэгдолл
func start_ragdoll(hit_dir: Vector3, hit_energy: float) -> void:
	"""Смертельный выстрел: анимация выключается, включается физика костей."""
	if ragdoll or skeleton == null:
		return
	ragdoll = true
	var specs: Array = [
		["spine1", 0.16, 4.5, "cone", 0.55, 0.6],
		["spine2", 0.17, 5.5, "cone", 0.5, 0.55],
		["spine3", 0.15, 3.5, "cone", 0.5, 0.55],
		["neck", 0.11, 1.4, "cone", 0.7, 0.9],
		["neck2", 0.10, 1.0, "cone", 0.7, 0.9],
		["neck3", 0.09, 0.7, "cone", 0.7, 0.9],
		["head", 0.12, 2.2, "cone", 0.8, 1.0],
		["tail", 0.06, 0.5, "cone", 0.9, 1.4],
	]
	for side in ["FL", "FR", "BL", "BR"]:
		specs.append(["leg%s_u" % side, 0.085, 1.6, "cone", 1.2, 0.9])
		specs.append(["leg%s_l" % side, 0.06, 1.1, "cone", 0.9, 1.0])
		specs.append(["leg%s_c" % side, 0.045, 0.6, "cone", 0.8, 1.1])
		specs.append(["leg%s_f" % side, 0.035, 0.3, "cone", 0.7, 1.3])
	_sim = PhysicalBoneSimulator3D.new()
	_sim.name = "RagdollSim"
	skeleton.add_child(_sim)
	for spec in specs:
		var bname := str(spec[0])
		var idx: int = skeleton.find_bone(bname)
		if idx < 0:
			continue
		var pb := PhysicalBone3D.new()
		pb.name = "PB_%s" % bname
		pb.bone_name = bname
		pb.mass = float(spec[2]) * maxf(0.4, animal.scale.x)
		pb.friction = 1.0
		pb.bounce = 0.0
		pb.linear_damp = 0.8
		pb.angular_damp = 1.4
		pb.gravity_scale = 1.0
		pb.collision_layer = 16
		pb.collision_mask = L_WORLD | L_PLAYER
		var rest: Transform3D = skeleton.get_bone_global_rest(idx)
		var child_idx := _first_child_bone(idx)
		var tail_local: Vector3
		if child_idx >= 0:
			tail_local = skeleton.get_bone_global_rest(child_idx).origin
		else:
			var parent_idx := skeleton.get_bone_parent(idx)
			var dir := Vector3(0.0, 0.0, -0.1)
			if parent_idx >= 0:
				dir = rest.origin - skeleton.get_bone_global_rest(parent_idx).origin
			if dir.length() < 0.001:
				dir = Vector3(0.0, 0.0, -0.1)
			tail_local = rest.origin + dir.normalized() * 0.1
		var seg := tail_local - rest.origin
		var seg_len := maxf(seg.length(), 0.05)
		var radius: float = float(spec[1]) * maxf(0.5, animal.scale.x)
		var shape := CapsuleShape3D.new()
		shape.radius = radius
		shape.height = seg_len + radius * 2.0
		var cs := CollisionShape3D.new()
		cs.shape = shape
		var mid_local := rest.origin + seg * 0.5
		var inv := rest.affine_inverse()
		var local_mid := inv * mid_local
		cs.position = local_mid
		var y_axis := seg.normalized()
		var x_axis := y_axis.cross(Vector3.UP)
		if x_axis.length_squared() < 0.0001:
			x_axis = y_axis.cross(Vector3.RIGHT)
		x_axis = x_axis.normalized()
		var z_axis := x_axis.cross(y_axis).normalized()
		cs.basis = Basis(x_axis, y_axis, z_axis).inverse()
		pb.add_child(cs)
		skeleton.add_child(pb)
		pb.joint_type = PhysicalBone3D.JOINT_TYPE_CONE
		pb.set("swing_span", float(spec[4]))
		pb.set("twist_span", float(spec[5]))
		pb.set("bias", 0.3)
		pb.set("softness", 0.8)
		pb.set("relaxation", 1.0)
		_pb[bname] = pb
		_pb_names.append(bname)
	var typed: Array = []
	for n in _pb_names:
		typed.append(StringName(str(n)))
	_sim.physical_bones_start_simulation_on(typed)
	# импульс от пули: туша валится по направлению выстрела и катится по склону
	var impulse_strength := clampf(hit_energy * 0.02, 6.0, 55.0) * maxf(0.5, animal.scale.x)
	var best_pb: PhysicalBone3D = null
	var best_d := INF
	var hit_w: Vector3 = animal.global_position + Vector3(0.0, 0.7, 0.0)
	for bname in _pb_names:
		var p: PhysicalBone3D = _pb[bname]
		var d: float = p.global_position.distance_to(hit_w)
		if d < best_d:
			best_d = d
			best_pb = p
	if best_pb != null:
		var dir_n := hit_dir.normalized()
		if dir_n.length_squared() < 0.01:
			dir_n = -skeleton.global_transform.basis.z
		best_pb.apply_impulse(dir_n * impulse_strength,
				best_pb.global_position + Vector3(0.0, 0.1, 0.0))


func stop_ragdoll() -> void:
	if _sim != null and is_instance_valid(_sim):
		_sim.physical_bones_stop_simulation()
	_sim = null


func _first_child_bone(idx: int) -> int:
	for i in skeleton.get_bone_count():
		if skeleton.get_bone_parent(i) == idx:
			return i
	return -1


# ================================================================= вызовы ИИ
func on_alarm() -> void:
	"""Олень: белый хвост-флаг тревоги поднимается на1.8 с."""
	tail_flag = 1.8


func set_lame(side: String) -> void:
	if lame_leg == "":
		lame_leg = side


# ================================================================= кадр
func _process(delta: float) -> void:
	if animal == null or skeleton == null or ragdoll:
		return
	if animal.has_method("is_dead") and animal.is_dead():
		return
	delta = minf(delta, 0.05)
	# хромота: подстреленная нога не даёт держать трот
	if lame_leg != "":
		var hs := Vector2(animal.velocity.x, animal.velocity.z).length()
		if hs > 4.4:
			animal.velocity = animal.velocity.normalized() * lerpf(4.4, hs, 0.4)
	# топот зверя подминает траву (12-точечный кольцевой буфер)
	_trample_t -= delta
	if _trample_t <= 0.0:
		_trample_t = 0.2
		var w: Node = animal.get("world")
		if w != null and w.has_method("add_trample"):
			w.call("add_trample", animal.global_position, 0.5 * maxf(0.6, animal.scale.x))
	_update_turn_state(delta)
	_update_springs(delta)
	_update_ears(delta)
	_update_tail_flag(delta)
	_update_foot_ik(delta)
	_update_body_tilt(delta)


func _update_turn_state(delta: float) -> void:
	var yaw: float = animal.rotation.y
	var dyaw: float = wrapf(yaw - _yaw_prev, -PI, PI)
	_yaw_prev = yaw
	var inst_v: float = dyaw / maxf(delta, 0.0001)
	_yaw_vel = lerpf(_yaw_vel, inst_v, 1.0 - exp(-14.0 * delta))
	_bank = lerpf(_bank, clampf(-_yaw_vel * 0.05, -0.14, 0.14), 1.0 - exp(-6.0 * delta))


func _update_springs(delta: float) -> void:
	"""Инерция шеи/головы: запаздывание в поворотах + взгляд на угрозу."""
	var head_idx: int = skeleton.find_bone("head")
	var neck_idx: int = skeleton.find_bone("neck2")
	if head_idx < 0:
		return
	# пружинное запаздывание шеи за угловой скоростью корпуса
	var lag_target := clampf(-_yaw_vel * 0.22, -0.45, 0.45)
	var lag_acc := (lag_target - _neck_lag) * 42.0 - _neck_lag_v * 9.0
	_neck_lag_v += lag_acc * delta
	_neck_lag += _neck_lag_v * delta
	# взгляд в сторону угрозы/звука
	var state_i := int(animal.get("state"))
	var want_look := state_i == 2 or state_i == 4 or state_i == 6
	var look_target := 0.0
	if want_look and bool(animal.get("has_stimulus")):
		var stim: Vector3 = animal.get("last_stimulus")
		var head_g: Transform3D = skeleton.get_bone_global_pose_no_override(head_idx)
		var head_w: Vector3 = skeleton.global_transform * head_g.origin
		var to_s := stim - head_w
		to_s.y = 0.0
		if to_s.length() > 1.2:
			var fwd: Vector3 = -skeleton.global_transform.basis.z
			fwd.y = 0.0
			fwd = fwd.normalized()
			var right: Vector3 = skeleton.global_transform.basis.x
			right.y = 0.0
			right = right.normalized()
			look_target = clampf(atan2(to_s.normalized().dot(right),
					to_s.normalized().dot(fwd)), -LOOK_MAX_YAW, LOOK_MAX_YAW)
	var look_acc := (look_target - _look_yaw) * 26.0 - _look_yaw_v * 7.5
	_look_yaw_v += look_acc * delta
	_look_yaw += _look_yaw_v * delta
	var total_yaw := _neck_lag + _look_yaw * 0.5
	var head_yaw := _look_yaw * 0.5
	_apply_global_yaw(neck_idx, total_yaw)
	_apply_global_yaw(head_idx, head_yaw)


func _apply_global_yaw(bone_idx: int, yaw: float) -> void:
	if bone_idx < 0 or absf(yaw) < 0.0015:
		return
	var g: Transform3D = skeleton.get_bone_global_pose_no_override(bone_idx)
	var q := Quaternion(Vector3.UP, yaw)
	g.basis = Basis(q) * g.basis.orthonormalized()
	skeleton.set_bone_global_pose_override(bone_idx, g, 1.0, false)


func _update_ears(delta: float) -> void:
	"""Подвижные уши: случайные подёргивания + поворот к источнику звука."""
	var ear_l := skeleton.find_bone("earL")
	var ear_r := skeleton.find_bone("earR")
	if ear_l < 0 or ear_r < 0:
		return
	_ear_timer -= delta
	if _ear_timer <= 0.0:
		_ear_timer = rng_range(1.2, 4.0)
		_ear_pulse = 1.0
	_ear_pulse = maxf(0.0, _ear_pulse - delta * 3.5)
	var flick := sin(_ear_pulse * PI) * 0.5
	var state_i := int(animal.get("state"))
	var to_stim := 0.0
	if (state_i == 2 or state_i == 6) and bool(animal.get("has_stimulus")):
		to_stim = _look_yaw * 0.4
	_apply_ear(ear_l, flick, to_stim)
	_apply_ear(ear_r, -flick, to_stim)


func _apply_ear(idx: int, flick: float, yaw: float) -> void:
	if idx < 0 or absf(flick) < 0.01 and absf(yaw) < 0.01:
		return
	var g: Transform3D = skeleton.get_bone_global_pose_no_override(idx)
	var q := Quaternion(Vector3.UP, yaw) * Quaternion(Vector3.RIGHT, flick)
	g.basis = Basis(q) * g.basis.orthonormalized()
	skeleton.set_bone_global_pose_override(idx, g, 1.0, false)


func _update_tail_flag(delta: float) -> void:
	if tail_flag > 0.0:
		tail_flag -= delta
		var k: float = clampf(tail_flag / 0.4, 0.0, 1.0)
		for bname in ["tail", "tail2", "tail3"]:
			var idx: int = skeleton.find_bone(bname)
			if idx < 0:
				continue
			var g: Transform3D = skeleton.get_bone_global_pose_no_override(idx)
			var q := Quaternion(Vector3.RIGHT, -1.25 * k)
			g.basis = Basis(q) * g.basis.orthonormalized()
			skeleton.set_bone_global_pose_override(idx, g, 1.0, false)
	# инерция хвоста в вираже
	if absf(_yaw_vel) > 0.35:
		var idx2: int = skeleton.find_bone("tail")
		if idx2 >= 0:
			var g2: Transform3D = skeleton.get_bone_global_pose_no_override(idx2)
			var q2 := Quaternion(Vector3.UP, clampf(-_yaw_vel * 0.1, -0.5, 0.5))
			g2.basis = Basis(q2) * g2.basis.orthonormalized()
			skeleton.set_bone_global_pose_override(idx2, g2, 1.0, false)


# =================================================================4-Point Foot IK
func _update_foot_ik(delta: float) -> void:
	if _legs.is_empty():
		return
	var space: PhysicsDirectSpaceState3D = animal.get_world_3d().direct_space_state
	var to_skel: Transform3D = skeleton.global_transform.affine_inverse()
	var fwd_local := Vector3(0.0, 0.0, -1.0)
	var ground_pts: Array = []
	var ground_ns: Array = []
	var hspeed := Vector2(animal.velocity.x, animal.velocity.z).length()
	for spec in _legs:
		var u: int = spec["u"]
		var l: int = spec["l"]
		var c: int = spec["c"]
		var f: int = spec["f"]
		var hip_t: Transform3D = skeleton.get_bone_global_pose_no_override(u)
		var knee_t: Transform3D = skeleton.get_bone_global_pose_no_override(l)
		var hock_t: Transform3D = skeleton.get_bone_global_pose_no_override(c)
		var mid_t: Transform3D = skeleton.get_bone_global_pose_no_override(f)
		var hip: Vector3 = hip_t.origin
		var knee: Vector3 = knee_t.origin
		var hock: Vector3 = hock_t.origin
		var mid: Vector3 = mid_t.origin
		var l1: float = knee.distance_to(hip)
		var l2: float = hock.distance_to(knee)
		if l1 < 0.01 or l2 < 0.01:
			continue
		# луч в МИРЕ от анимированной точки опоры вниз
		var foot_w: Vector3 = skeleton.global_transform * mid
		var ray_from := foot_w + Vector3(0.0, 0.5, 0.0)
		var ray_to := foot_w - Vector3(0.0, 1.3, 0.0)
		var q := PhysicsRayQueryParameters3D.create(ray_from, ray_to, L_WORLD)
		var hit: Dictionary = space.intersect_ray(q)
		if hit.is_empty():
			continue
		var hit_n: Vector3 = hit.normal
		var hit_p: Vector3 = hit.position
		var err_v: float = (hit_p.y + 0.055) - foot_w.y
		# стойка/свинг: тянуть к земле при малой ошибке, в покое — всегда,
		# при беге не рвать поднятую лапу вниз, но всегда вытаскивать из-под земли
		if err_v < -IK_SNAP_V and hspeed > 0.6:
			continue
		var target_w := Vector3(hit_p.x, hit_p.y + 0.055, hit_p.z)
		var target: Vector3 = to_skel * target_w
		var n_local: Vector3 = (to_skel.basis * hit_n).normalized()
		# целевая точка голеностопа: опора минус анимированный свод стопы
		var foot_off := mid - hock
		var hock_d := target - foot_off
		# достижимость
		var to_h := hock_d - hip
		var dlen := to_h.length()
		var dmin := absf(l1 - l2) + 0.01
		var dmax := l1 + l2 - 0.01
		if dlen < 0.001:
			continue
		if dlen > dmax:
			hock_d = hip + to_h * (dmax / dlen)
		elif dlen < dmin:
			hock_d = hip + to_h * (dmin / dlen)
		var pole: Vector3 = spec["pole"]
		var knee_d := _two_bone(hip, hock_d, l1, l2, pole)
		_orient(u, hip, knee_d)
		_orient(l, knee_d, hock_d)
		# голень/бабка: от голеностопа к цели опоры
		var mid_dir := target - hock_d
		if mid_dir.length() > 0.005:
			_orient(c, hock_d, hock_d + mid_dir.normalized() * maxf(mid.distance_to(hock), 0.02))
			_align_hoof(f, mid_dir.normalized(), n_local)
		ground_pts.append(target)
		ground_ns.append(n_local)
	# наклон корпуса по плоскости лап
	if ground_pts.size() >= 3:
		var avg_n := Vector3.ZERO
		for n3 in ground_ns:
			avg_n += n3
		avg_n = (avg_n / float(ground_ns.size())).normalized()
		var t_pitch := atan2(avg_n.z, avg_n.y)
		var t_roll := atan2(-avg_n.x, avg_n.y)
		_pitch = lerpf(_pitch, clampf(t_pitch, -BODY_TILT_MAX, BODY_TILT_MAX),
				1.0 - exp(-7.0 * delta))
		_roll = lerpf(_roll, clampf(t_roll, -BODY_TILT_MAX, BODY_TILT_MAX),
				1.0 - exp(-7.0 * delta))


func _two_bone(hip: Vector3, target: Vector3, l1: float, l2: float,
		pole: Vector3) -> Vector3:
	"""Аналитическое2-костное IK: колено по полюсу (перед/зад)."""
	var d_vec := target - hip
	var d := d_vec.length()
	if d < 0.0001:
		return hip + Vector3(0.0, -l1, 0.0)
	d = clampf(d, absf(l1 - l2) + 0.005, l1 + l2 - 0.005)
	var dir := d_vec.normalized()
	var cos_a := (l1 * l1 + d * d - l2 * l2) / (2.0 * l1 * d)
	var a := acos(clampf(cos_a, -1.0, 1.0))
	var axis := dir.cross(pole)
	if axis.length_squared() < 1e-6:
		axis = dir.cross(Vector3.UP)
		if axis.length_squared() < 1e-6:
			axis = dir.cross(Vector3.RIGHT)
	axis = axis.normalized()
	var knee_a := hip + dir.rotated(axis, a) * l1
	var knee_b := hip + dir.rotated(axis, -a) * l1
	if (knee_a - hip).normalized().dot(pole) >= (knee_b - hip).normalized().dot(pole):
		return knee_a
	return knee_b


func _orient(bone_idx: int, from: Vector3, to: Vector3) -> void:
	"""Повернуть кость так, чтобы её ось шла from→to (глобальная поза скелета)."""
	var g: Transform3D = skeleton.get_bone_global_pose_no_override(bone_idx)
	var cur := g.basis.z
	# ось кости в покое — из родителя в потомка; берём текущее направление
	var child_idx := _first_child_bone(bone_idx)
	if child_idx >= 0:
		var ch: Transform3D = skeleton.get_bone_global_pose_no_override(child_idx)
		cur = ch.origin - g.origin
	if cur.length_squared() < 1e-8:
		return
	cur = cur.normalized()
	var want := to - from
	if want.length_squared() < 1e-8:
		return
	want = want.normalized()
	var q := Quaternion(cur, want)
	g.origin = from
	g.basis = Basis(q) * g.basis.orthonormalized()
	skeleton.set_bone_global_pose_override(bone_idx, g, 1.0, false)


func _align_hoof(bone_idx: int, leg_dir: Vector3, ground_n: Vector3) -> void:
	"""Поворот копыта/лапы по нормали склона (ограничен35°)."""
	var axis := leg_dir.cross(ground_n)
	if axis.length_squared() < 1e-6:
		return
	axis = axis.normalized()
	var ang := acos(clampf(leg_dir.dot(ground_n), -1.0, 1.0))
	ang = clampf(ang, -0.6, 0.6)
	if absf(ang) < 0.02:
		return
	var g: Transform3D = skeleton.get_bone_global_pose_no_override(bone_idx)
	var q := Quaternion(axis, ang)
	g.basis = Basis(q) * g.basis.orthonormalized()
	skeleton.set_bone_global_pose_override(bone_idx, g, 1.0, false)


func _update_body_tilt(delta: float) -> void:
	if model_root == null:
		return
	var hspeed := Vector2(animal.velocity.x, animal.velocity.z).length()
	var limp := 0.0
	var limp_roll := 0.0
	if lame_leg != "":
		_limp_phase += hspeed * delta * 3.6
		if hspeed > 0.3:
			limp = -0.03 + sin(_limp_phase) * 0.022
			limp_roll = sin(_limp_phase * 0.5) * 0.045
	# покачивание корпуса в вираже + наклон по рельефу + хромота
	var target_pitch := _pitch + limp * 0.4
	var target_roll := _roll + _bank + limp_roll
	model_root.rotation.x = lerpf(model_root.rotation.x, target_pitch,
			1.0 - exp(-8.0 * delta))
	model_root.rotation.z = lerpf(model_root.rotation.z, target_roll,
			1.0 - exp(-8.0 * delta))
	model_root.position.y = lerpf(model_root.position.y, limp,
			1.0 - exp(-10.0 * delta))


func rng_range(a: float, b: float) -> float:
	return a + randf() * (b - a)
