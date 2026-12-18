#!/usr/bin/env python3
"""Олень и кабан: скелет, автоскиннинг, клипы Idle/Walk/Run/Death → deer.glb, boar.glb.

Ось модели: +Y вперёд (после экспорта glTF → Godot -Z), +Z вверх, X вбок.
"""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy
import bmesh
from mathutils import Vector

from bg_common import (MODELS_DIR, add_box, add_cone, add_cylinder, add_sphere, assign_material,
                       bake_color, clean_scene, export_glb, join_objects, new_object,
                       proc_material, shade_auto, smart_uv)

DEER_BONES: list = [
    ("root", (0.0, -0.12, 0.70), (0.0, -0.08, 0.76), None),
    ("spine1", (0.0, -0.08, 0.76), (0.0, 0.28, 0.78), "root"),
    ("spine2", (0.0, 0.28, 0.78), (0.0, 0.62, 0.80), "spine1"),
    ("neck", (0.0, 0.62, 0.80), (0.0, 0.92, 1.10), "spine2"),
    ("head", (0.0, 0.92, 1.10), (0.0, 1.16, 1.30), "neck"),
    ("tail", (0.0, -0.14, 0.74), (0.0, -0.28, 0.58), "root"),
    ("legFL_u", (0.13, 0.42, 0.68), (0.14, 0.50, 0.38), "spine2"),
    ("legFL_l", (0.14, 0.50, 0.38), (0.14, 0.44, 0.10), "legFL_u"),
    ("legFL_f", (0.14, 0.44, 0.10), (0.14, 0.50, 0.0), "legFL_l"),
    ("legFR_u", (-0.13, 0.42, 0.68), (-0.14, 0.50, 0.38), "spine2"),
    ("legFR_l", (-0.14, 0.50, 0.38), (-0.14, 0.44, 0.10), "legFR_u"),
    ("legFR_f", (-0.14, 0.44, 0.10), (-0.14, 0.50, 0.0), "legFR_l"),
    ("legBL_u", (0.12, -0.16, 0.68), (0.13, -0.26, 0.40), "root"),
    ("legBL_l", (0.13, -0.26, 0.40), (0.13, -0.20, 0.10), "legBL_u"),
    ("legBL_f", (0.13, -0.20, 0.10), (0.13, -0.14, 0.0), "legBL_l"),
    ("legBR_u", (-0.12, -0.16, 0.68), (-0.13, -0.26, 0.40), "root"),
    ("legBR_l", (-0.13, -0.26, 0.40), (-0.13, -0.20, 0.10), "legBR_u"),
    ("legBR_f", (-0.13, -0.20, 0.10), (-0.13, -0.14, 0.0), "legBR_l"),
]

BOAR_BONES: list = [
    ("root", (0.0, -0.14, 0.52), (0.0, -0.10, 0.57), None),
    ("spine1", (0.0, -0.10, 0.57), (0.0, 0.24, 0.57), "root"),
    ("spine2", (0.0, 0.24, 0.57), (0.0, 0.56, 0.55), "spine1"),
    ("neck", (0.0, 0.56, 0.55), (0.0, 0.76, 0.51), "spine2"),
    ("head", (0.0, 0.76, 0.51), (0.0, 1.04, 0.43), "neck"),
    ("tail", (0.0, -0.16, 0.56), (0.0, -0.30, 0.50), "root"),
    ("legFL_u", (0.15, 0.36, 0.50), (0.16, 0.42, 0.27), "spine2"),
    ("legFL_l", (0.16, 0.42, 0.27), (0.16, 0.38, 0.10), "legFL_u"),
    ("legFL_f", (0.16, 0.38, 0.10), (0.16, 0.43, 0.0), "legFL_l"),
    ("legFR_u", (-0.15, 0.36, 0.50), (-0.16, 0.42, 0.27), "spine2"),
    ("legFR_l", (-0.16, 0.42, 0.27), (-0.16, 0.38, 0.10), "legFR_u"),
    ("legFR_f", (-0.16, 0.38, 0.10), (-0.16, 0.43, 0.0), "legFR_l"),
    ("legBL_u", (0.14, -0.18, 0.50), (0.15, -0.28, 0.28), "root"),
    ("legBL_l", (0.15, -0.28, 0.28), (0.15, -0.22, 0.10), "legBL_u"),
    ("legBL_f", (0.15, -0.22, 0.10), (0.15, -0.17, 0.0), "legBL_l"),
    ("legBR_u", (-0.14, -0.18, 0.50), (-0.15, -0.28, 0.28), "root"),
    ("legBR_l", (-0.15, -0.28, 0.28), (-0.15, -0.22, 0.10), "legBR_u"),
    ("legBR_f", (-0.15, -0.22, 0.10), (-0.15, -0.17, 0.0), "legBR_l"),
]


def _seg(bones: dict, name: str) -> tuple:
    head, tail = bones[name]
    return Vector(head), Vector(tail)


def _add_part(parts: list, bm, mat, name: str) -> None:
    ob = new_object(name, bm)
    shade_auto(ob)
    assign_material(ob, mat)
    parts.append(ob)


def _leg_geometry(parts: list, bones: dict, kind: str, mat, dark) -> None:
    for prefix in ("legFL", "legFR", "legBL", "legBR"):
        hu, tu = _seg(bones, f"{prefix}_u")
        hl, tl = _seg(bones, f"{prefix}_l")
        hf, tf = _seg(bones, f"{prefix}_f")
        if kind == "deer":
            r0, r1, r2, r3 = 0.058, 0.042, 0.04, 0.028
        else:
            r0, r1, r2, r3 = 0.075, 0.055, 0.05, 0.034
        bm = bmesh.new()
        add_cylinder(bm, hu, tu, r0, r1, segs=10)
        _add_part(parts, bm, mat, f"{prefix}_upper")
        bm = bmesh.new()
        add_cylinder(bm, hl, tl, r2, r3, segs=10)
        _add_part(parts, bm, mat, f"{prefix}_lower")
        bm = bmesh.new()
        w: float = r3 * 1.7
        add_box(bm, (tf.x, tf.y + 0.015, 0.024), (w, w * 1.7, 0.05))
        _add_part(parts, bm, dark, f"{prefix}_hoof")


def build_deer_mesh(bones_map: dict):
    hide = proc_material("deer_hide", (0.44, 0.29, 0.15), (0.62, 0.46, 0.27), rough=0.9, noise_scale=7.0)
    dark = proc_material("deer_dark", (0.05, 0.04, 0.035), (0.11, 0.1, 0.09), rough=0.55, noise_scale=9.0)
    antler = proc_material("deer_antler", (0.68, 0.62, 0.48), (0.5, 0.44, 0.33), rough=0.62, noise_scale=6.0)
    parts = []
    for center, scale, name in (
            ((0.0, 0.24, 0.74), (0.21, 0.5, 0.27), "torso"),
            ((0.0, 0.58, 0.75), (0.2, 0.26, 0.27), "chest"),
            ((0.0, -0.14, 0.73), (0.2, 0.24, 0.26), "rump")):
        bm = bmesh.new()
        add_sphere(bm, center, scale, segments=20, rings=12)
        _add_part(parts, bm, hide, name)
    bm = bmesh.new()
    add_cylinder(bm, (0.0, 0.64, 0.80), (0.0, 0.93, 1.11), 0.1, 0.075, segs=12)
    _add_part(parts, bm, hide, "neck")
    bm = bmesh.new()
    add_sphere(bm, (0.0, 1.0, 1.18), (0.085, 0.13, 0.095), segments=16, rings=10)
    _add_part(parts, bm, hide, "head")
    bm = bmesh.new()
    add_cylinder(bm, (0.0, 1.06, 1.14), (0.0, 1.25, 1.05), 0.055, 0.033, segs=10)
    _add_part(parts, bm, hide, "muzzle")
    bm = bmesh.new()
    add_sphere(bm, (0.0, 1.26, 1.045), (0.036, 0.03, 0.033), segments=10, rings=6)
    _add_part(parts, bm, dark, "nose")
    for side in (1.0, -1.0):
        bm = bmesh.new()
        add_cone(bm, (side * 0.06, 0.96, 1.26), (side * 0.14, 0.93, 1.42), 0.045, segs=8)
        _add_part(parts, bm, hide, f"ear_{side}")
        bm = bmesh.new()
        add_sphere(bm, (side * 0.072, 1.05, 1.21), (0.022, 0.02, 0.022), segments=8, rings=6)
        _add_part(parts, bm, dark, f"eye_{side}")
        bm = bmesh.new()
        add_cylinder(bm, (side * 0.045, 0.97, 1.25), (side * 0.17, 0.82, 1.62), 0.024, 0.011, segs=8)
        _add_part(parts, bm, antler, f"antler_beam_{side}")
        for t_idx, (p0, p1) in enumerate((
                ((side * 0.09, 0.93, 1.36), (side * 0.13, 1.05, 1.53)),
                ((side * 0.12, 0.88, 1.47), (side * 0.18, 0.99, 1.64)),
                ((side * 0.15, 0.84, 1.56), (side * 0.22, 0.92, 1.73)))):
            bm = bmesh.new()
            add_cylinder(bm, p0, p1, 0.012, 0.005, segs=6)
            _add_part(parts, bm, antler, f"antler_tine_{side}_{t_idx}")
    _leg_geometry(parts, bones_map, "deer", hide, dark)
    bm = bmesh.new()
    add_sphere(bm, (0.0, -0.2, 0.68), (0.05, 0.09, 0.06), segments=12, rings=8)
    _add_part(parts, bm, hide, "tail")
    return join_objects(parts, "deer")


def build_boar_mesh(bones_map: dict):
    hide = proc_material("boar_hide", (0.15, 0.11, 0.08), (0.3, 0.23, 0.17), rough=0.92, noise_scale=8.0)
    dark = proc_material("boar_dark", (0.04, 0.035, 0.03), (0.09, 0.08, 0.07), rough=0.5, noise_scale=9.0)
    tusk = proc_material("boar_tusk", (0.88, 0.86, 0.78), (0.7, 0.66, 0.55), rough=0.35, noise_scale=5.0)
    parts = []
    for center, scale, name in (
            ((0.0, 0.2, 0.55), (0.24, 0.5, 0.26), "torso"),
            ((0.0, 0.5, 0.55), (0.23, 0.26, 0.25), "chest"),
            ((0.0, -0.14, 0.54), (0.23, 0.24, 0.25), "rump")):
        bm = bmesh.new()
        add_sphere(bm, center, scale, segments=20, rings=12)
        _add_part(parts, bm, hide, name)
    bm = bmesh.new()
    add_cylinder(bm, (0.0, 0.55, 0.55), (0.0, 0.78, 0.5), 0.14, 0.11, segs=12)
    _add_part(parts, bm, hide, "neck")
    bm = bmesh.new()
    add_sphere(bm, (0.0, 0.84, 0.49), (0.11, 0.15, 0.11), segments=16, rings=10)
    _add_part(parts, bm, hide, "head")
    bm = bmesh.new()
    add_cylinder(bm, (0.0, 0.94, 0.45), (0.0, 1.1, 0.4), 0.07, 0.05, segs=10)
    _add_part(parts, bm, hide, "snout")
    bm = bmesh.new()
    add_sphere(bm, (0.0, 1.11, 0.395), (0.05, 0.03, 0.045), segments=10, rings=6)
    _add_part(parts, bm, dark, "nose")
    for side in (1.0, -1.0):
        bm = bmesh.new()
        add_cone(bm, (side * 0.08, 0.8, 0.6), (side * 0.13, 0.76, 0.73), 0.04, segs=8)
        _add_part(parts, bm, hide, f"ear_{side}")
        bm = bmesh.new()
        add_sphere(bm, (side * 0.09, 0.87, 0.55), (0.018, 0.016, 0.018), segments=8, rings=6)
        _add_part(parts, bm, dark, f"eye_{side}")
        bm = bmesh.new()
        add_cone(bm, (side * 0.06, 1.0, 0.4), (side * 0.12, 1.1, 0.52), 0.016, segs=6)
        _add_part(parts, bm, tusk, f"tusk_{side}")
    for idx in range(7):
        y: float = -0.12 + idx * 0.11
        bm = bmesh.new()
        add_box(bm, (0.0, y, 0.8 if idx < 4 else 0.78), (0.022, 0.05, 0.09))
        _add_part(parts, bm, dark, f"crest{idx}")
    _leg_geometry(parts, bones_map, "boar", hide, dark)
    bm = bmesh.new()
    add_cylinder(bm, (0.0, -0.17, 0.57), (0.0, -0.3, 0.5), 0.026, 0.012, segs=8)
    _add_part(parts, bm, hide, "tail")
    return join_objects(parts, "boar")


def make_armature(name: str, bone_specs: list):
    arm_data = bpy.data.armatures.new(name)
    arm = bpy.data.objects.new(name, arm_data)
    bpy.context.collection.objects.link(arm)
    bpy.context.view_layer.objects.active = arm
    arm.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT")
    for bname, head, tail, parent in bone_specs:
        eb = arm_data.edit_bones.new(bname)
        eb.head = Vector(head)
        eb.tail = Vector(tail)
        if parent is not None:
            eb.parent = arm_data.edit_bones[parent]
            eb.use_connect = False
    bpy.ops.object.mode_set(mode="OBJECT")
    arm.pose.bones["root"].rotation_mode = "QUATERNION"
    arm.select_set(False)
    return arm


def _dist_seg(p: Vector, a: Vector, b: Vector) -> float:
    ab: Vector = b - a
    t: float = 0.0
    denom: float = ab.length_squared
    if denom > 1e-12:
        t = max(0.0, min(1.0, (p - a).dot(ab) / denom))
    return (p - (a + ab * t)).length


def auto_skin(mesh_ob, arm_ob) -> None:
    segs: dict = {}
    for bone in arm_ob.data.bones:
        segs[bone.name] = (Vector(bone.head_local), Vector(bone.tail_local))
    groups: dict = {name: mesh_ob.vertex_groups.new(name=name) for name in segs}
    mod = mesh_ob.modifiers.new("skin", "ARMATURE")
    mod.object = arm_ob
    mesh_ob.parent = arm_ob
    for v in mesh_ob.data.vertices:
        co: Vector = v.co
        scored: list = sorted((_dist_seg(co, h, t), name) for name, (h, t) in segs.items())
        weights: list = [(1.0 / (d ** 3 + 1e-5), name) for d, name in scored[:3]]
        total: float = sum(w for w, _ in weights)
        for w, name in weights:
            groups[name].add([v.index], w / total, "REPLACE")


def _clear_anim(arm) -> None:
    if arm.animation_data is not None:
        arm.animation_data_clear()
    for pb in arm.pose.bones:
        if pb.rotation_mode != "QUATERNION":
            pb.rotation_mode = "XYZ"
            pb.rotation_euler = (0.0, 0.0, 0.0)
        pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
        pb.location = (0.0, 0.0, 0.0)
        pb.scale = (1.0, 1.0, 1.0)


def _kr(arm, name: str, rot_deg, frame: int) -> None:
    pb = arm.pose.bones[name]
    if pb.rotation_mode == "QUATERNION":
        pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
        return
    pb.rotation_euler = tuple(math.radians(a) for a in rot_deg)
    pb.keyframe_insert("rotation_euler", frame=frame)


def _kq_roll(arm, name: str, world_axis, angle_deg: float, frame: int) -> None:
    """Поворот кости вокруг оси в МИРОВЫХ координатах (ось → локальная база кости)."""
    pb = arm.pose.bones[name]
    bone = arm.data.bones[name]
    axis_local = bone.matrix_local.inverted() @ Vector((world_axis[0], world_axis[1], world_axis[2], 0.0))
    q = Vector((axis_local.x, axis_local.y, axis_local.z)).normalized()
    pb.rotation_quaternion = (math.cos(math.radians(angle_deg) * 0.5),
                              q.x * math.sin(math.radians(angle_deg) * 0.5),
                              q.y * math.sin(math.radians(angle_deg) * 0.5),
                              q.z * math.sin(math.radians(angle_deg) * 0.5))
    pb.keyframe_insert("rotation_quaternion", frame=frame)


def _kl(arm, name: str, loc, frame: int) -> None:
    pb = arm.pose.bones[name]
    pb.location = loc
    pb.keyframe_insert("location", frame=frame)


def _finish_clip(arm, name: str) -> None:
    act = arm.animation_data.action
    act.name = name
    act.use_fake_user = False


def clip_idle(arm) -> None:
    _clear_anim(arm)
    keys = [
        (1, {}, {}),
        (13, {"spine2": (3.0, 0.0, 0.0), "neck": (2.0, 0.0, 3.0), "head": (0.0, 4.0, 0.0),
              "tail": (0.0, 0.0, 14.0)}, {"root": (0.0, 0.0, 0.012)}),
        (25, {"tail": (0.0, 0.0, -10.0), "head": (1.5, -3.0, 0.0)}, {"root": (0.0, 0.0, 0.0)}),
        (37, {"spine2": (2.5, 0.0, 0.0), "neck": (1.5, 0.0, -3.0), "head": (0.0, -4.0, 0.0),
              "tail": (0.0, 0.0, 8.0)}, {"root": (0.0, 0.0, 0.01)}),
        (49, {}, {}),
    ]
    for frame, rots, locs in keys:
        for bname, rot in rots.items():
            _kr(arm, bname, rot, frame)
        for bname, loc in locs.items():
            _kl(arm, bname, loc, frame)
        if not rots and not locs:
            _kr(arm, "spine2", (0.0, 0.0, 0.0), frame)
            _kr(arm, "neck", (0.0, 0.0, 0.0), frame)
            _kr(arm, "head", (0.0, 0.0, 0.0), frame)
            _kr(arm, "tail", (0.0, 0.0, 0.0), frame)
            _kl(arm, "root", (0.0, 0.0, 0.0), frame)
    _finish_clip(arm, "Idle")


def _clip_gait(arm, name: str, frames: int, amp_up: float, amp_knee: float, amp_spine: float,
               bob: float, amp_tail: float) -> None:
    _clear_anim(arm)
    phases: dict = {"legFL": 0.0, "legBR": 0.0, "legFR": math.pi, "legBL": math.pi}
    for f in range(1, frames + 1):
        t: float = 2.0 * math.pi * (f - 1) / frames
        for leg, ph in phases.items():
            s: float = math.sin(t + ph)
            bend: float = max(0.0, math.sin(t + ph + 2.0))
            _kr(arm, f"{leg}_u", (amp_up * s, 0.0, 0.0), f)
            _kr(arm, f"{leg}_l", (-amp_knee * bend, 0.0, 0.0), f)
            _kr(arm, f"{leg}_f", (amp_up * s * 0.25 - amp_knee * bend * 0.3, 0.0, 0.0), f)
        _kr(arm, "spine1", (amp_spine * math.sin(2.0 * t), 0.0, 0.0), f)
        _kr(arm, "spine2", (amp_spine * 0.7 * math.sin(2.0 * t + 0.5), 0.0, 0.0), f)
        _kr(arm, "neck", (-amp_spine * 0.5 * math.sin(2.0 * t + 0.4), 0.0, 0.0), f)
        _kr(arm, "head", (-amp_spine * 0.6 * math.sin(2.0 * t + 0.8), 0.0, 0.0), f)
        _kr(arm, "tail", (0.0, 0.0, amp_tail * math.sin(t)), f)
        _kl(arm, "root", (0.0, bob * math.sin(2.0 * t + 0.6), 0.0), f)
    _finish_clip(arm, name)


def clip_graze(arm) -> None:
    """Пасётся: голова вниз, жевание, покачивание хвостом — 48 кадров, цикл."""
    _clear_anim(arm)
    for f in range(1, 49):
        t: float = 2.0 * math.pi * (f - 1) / 48.0
        _kr(arm, "neck", (56.0 + 4.0 * math.sin(t * 3.0), 0.0, 0.0), f)
        _kr(arm, "head", (26.0 + 7.0 * math.sin(t * 4.0 + 1.0), 4.0 * math.sin(t * 2.0), 0.0), f)
        _kr(arm, "spine1", (7.0, 0.0, 0.0), f)
        _kr(arm, "spine2", (4.0 + 1.5 * math.sin(t * 4.0), 0.0, 0.0), f)
        _kr(arm, "tail", (0.0, 0.0, 12.0 * math.sin(t)), f)
        _kl(arm, "root", (0.0, -0.015, 0.0), f)
    _finish_clip(arm, "Graze")


def clip_death(arm) -> None:
    """Падение на бок: спотыкание, крен корня через кватернион мировой оси, фиксация — 30 кадров."""
    _clear_anim(arm)
    roll_frames = {17: 45.0, 24: 75.0, 30: 90.0}
    loc_frames = {17: (0.0, -0.10, -0.07), 24: (0.0, -0.28, -0.18), 30: (0.0, -0.38, -0.25)}
    poses = [
        (1, {}, {}),
        (9, {"spine1": (-12.0, 0.0, 0.0), "spine2": (-8.0, 0.0, 0.0), "neck": (-14.0, 0.0, 0.0),
             "head": (-10.0, 0.0, 0.0),
             "legFL_u": (16.0, 0.0, 0.0), "legFR_u": (12.0, 0.0, 0.0),
             "legBL_u": (14.0, 0.0, 0.0), "legBR_u": (10.0, 0.0, 0.0),
             "legFL_l": (-22.0, 0.0, 0.0), "legFR_l": (-18.0, 0.0, 0.0),
             "legBL_l": (-20.0, 0.0, 0.0), "legBR_l": (-16.0, 0.0, 0.0)}, {}),
        (17, {"spine1": (-16.0, 0.0, 0.0), "neck": (-18.0, 0.0, 0.0), "head": (-14.0, 0.0, 4.0),
              "legFL_u": (26.0, 0.0, 0.0), "legFR_u": (22.0, 0.0, 0.0),
              "legBL_u": (24.0, 0.0, 0.0), "legBR_u": (20.0, 0.0, 0.0),
              "legFL_l": (-36.0, 0.0, 0.0), "legFR_l": (-32.0, 0.0, 0.0),
              "legBL_l": (-34.0, 0.0, 0.0), "legBR_l": (-30.0, 0.0, 0.0)}, {}),
        (24, {"spine1": (-12.0, 0.0, 0.0), "neck": (-16.0, 0.0, 0.0), "head": (-16.0, 0.0, 8.0),
              "legFL_u": (32.0, 0.0, 0.0), "legFR_u": (28.0, 0.0, 0.0),
              "legBL_u": (30.0, 0.0, 0.0), "legBR_u": (26.0, 0.0, 0.0),
              "legFL_l": (-44.0, 0.0, 0.0), "legFR_l": (-40.0, 0.0, 0.0),
              "legBL_l": (-42.0, 0.0, 0.0), "legBR_l": (-38.0, 0.0, 0.0)}, {}),
        (30, {"spine1": (-6.0, 0.0, 0.0), "neck": (-12.0, 0.0, 0.0), "head": (-8.0, 0.0, 10.0),
              "legFL_u": (36.0, 0.0, 0.0), "legFR_u": (32.0, 0.0, 0.0),
              "legBL_u": (34.0, 0.0, 0.0), "legBR_u": (30.0, 0.0, 0.0),
              "legFL_l": (-50.0, 0.0, 0.0), "legFR_l": (-46.0, 0.0, 0.0),
              "legBL_l": (-48.0, 0.0, 0.0), "legBR_l": (-44.0, 0.0, 0.0)}, {}),
    ]
    for frame, rots, locs in poses:
        if frame in roll_frames:
            _kq_roll(arm, "root", (0.0, 1.0, 0.0), roll_frames[frame], frame)
            _kl(arm, "root", loc_frames[frame], frame)
        else:
            _kq_roll(arm, "root", (0.0, 1.0, 0.0), 0.0, frame)
            _kl(arm, "root", (0.0, 0.0, 0.0), frame)
        for bname, rot in rots.items():
            _kr(arm, bname, rot, frame)
        for bname, loc in locs.items():
            _kl(arm, bname, loc, frame)
        if not rots and not locs:
            for bname in ("spine1", "spine2", "neck", "head", "tail",
                          "legFL_u", "legFL_l", "legFL_f", "legFR_u", "legFR_l", "legFR_f",
                          "legBL_u", "legBL_l", "legBL_f", "legBR_u", "legBR_l", "legBR_f"):
                _kr(arm, bname, (0.0, 0.0, 0.0), frame)
                _kl(arm, bname, (0.0, 0.0, 0.0), frame)
    _finish_clip(arm, "Death")


def gen_animal(kind: str) -> str:
    clean_scene()
    bone_specs: list = DEER_BONES if kind == "deer" else BOAR_BONES
    bones_map: dict = {name: (head, tail) for name, head, tail, _ in bone_specs}
    if kind == "deer":
        mesh_ob = build_deer_mesh(bones_map)
    else:
        mesh_ob = build_boar_mesh(bones_map)
    arm = make_armature(f"{kind}_armature", bone_specs)
    auto_skin(mesh_ob, arm)
    smart_uv(mesh_ob, angle_deg=64.0, margin=0.02)
    bake_color(mesh_ob, MODELS_DIR, tex_size=256, prefix=kind)
    clip_idle(arm)
    _clip_gait(arm, "Walk", 25, amp_up=26.0, amp_knee=34.0, amp_spine=4.0, bob=0.02, amp_tail=10.0)
    _clip_gait(arm, "Run", 17, amp_up=48.0, amp_knee=62.0, amp_spine=8.0, bob=0.055, amp_tail=16.0)
    clip_graze(arm)
    clip_death(arm)
    path = os.path.join(MODELS_DIR, f"{kind}.glb")
    export_glb([mesh_ob, arm], path, animations=True)
    return path


def main() -> None:
    for kind in ("deer", "boar"):
        p = gen_animal(kind)
        print("OK", p, os.path.getsize(p))


if __name__ == "__main__":
    main()
