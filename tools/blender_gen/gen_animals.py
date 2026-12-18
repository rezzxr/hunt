#!/usr/bin/env python3
"""Олень и кабан: SKIN+SUBSURF органическое тело, скелет, автоскиннинг, клипы → deer.glb, boar.glb.

Единый бесшовный меш: bmesh-граф из вершин/рёбер (позвоночник, грудная клетка, таз, шея,
череп, морда, уши, 4 суставчатые ноги с коленями и копытами) → модификатор SKIN c
анатомическими радиусами через skin_vertices[i].radius → SKIN+SUBSURF применённые →
shade_smooth. Рога (олень) и клыки (кабан) — отдельные ветвистые skin-графы с сужением.
Ось модели: +Y вперёд (после экспорта glTF → Godot -Z), +Z вверх, X вбок.
"""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy
import bmesh
from mathutils import Vector

from bg_common import (MODELS_DIR, add_box, add_sphere, apply_modifiers, assign_material,
                       bake_color, clean_scene, export_glb, join_objects, new_object,
                       proc_material, shade_smooth, smart_uv)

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


def _skin_object(name: str, nodes: list, edges: list, mat, root: int = 0,
                 subsurf: int = 2) -> bpy.types.Object:
    """Единый бесшовный меш: граф (координата, (rx, ry)) → SKIN → SUBSURF → smooth."""
    bm = bmesh.new()
    verts = [bm.verts.new(co) for co, _r in nodes]
    bm.verts.index_update()
    for i, j in edges:
        bm.edges.new((verts[i], verts[j]))
    ob = new_object(name, bm)
    mod = ob.modifiers.new("Skin", "SKIN")
    if not ob.data.skin_vertices:
        ob.modifiers.remove(mod)
        bpy.ops.object.select_all(action="DESELECT")
        ob.select_set(True)
        bpy.context.view_layer.objects.active = ob
        bpy.ops.object.modifier_add(type="SKIN")
    skin = ob.data.skin_vertices[0]
    for idx, _pair in enumerate(nodes):
        sv = skin.data[idx]
        sv.radius = (nodes[idx][1][0], nodes[idx][1][1])
        sv.use_root = (idx == root)
    sub = ob.modifiers.new("Subsurf", "SUBSURF")
    sub.levels = subsurf
    sub.render_levels = subsurf
    apply_modifiers(ob)
    shade_smooth(ob)
    assign_material(ob, mat)
    return ob


def _dark_part(name: str, mat, kind: str, pos, size) -> bpy.types.Object:
    bm = bmesh.new()
    if kind == "sphere":
        add_sphere(bm, pos, size, segments=10, rings=7)
    else:
        add_box(bm, pos, size)
    ob = new_object(name, bm)
    shade_smooth(ob)
    assign_material(ob, mat)
    return ob


def _deer_graph() -> tuple:
    n: list = []
    e: list = []

    def add(co, r) -> int:
        n.append((co, r))
        return len(n) - 1

    def link(a: int, b: int) -> None:
        e.append((a, b))

    # позвоночник: румп → таз → спина → грудь → холка → шея → череп → морда → нос
    sp = [
        add((0.0, -0.15, 0.715), (0.150, 0.150)),
        add((0.0, -0.04, 0.750), (0.160, 0.155)),
        add((0.0, 0.14, 0.765), (0.170, 0.165)),
        add((0.0, 0.33, 0.780), (0.175, 0.170)),
        add((0.0, 0.52, 0.790), (0.190, 0.175)),
        add((0.0, 0.65, 0.845), (0.140, 0.140)),
        add((0.0, 0.78, 0.975), (0.100, 0.105)),
        add((0.0, 0.90, 1.095), (0.085, 0.090)),
        add((0.0, 1.04, 1.205), (0.082, 0.080)),
        add((0.0, 1.17, 1.135), (0.050, 0.050)),
        add((0.0, 1.255, 1.075), (0.030, 0.028)),
    ]
    for a, b in zip(sp, sp[1:]):
        link(a, b)
    # плечи и таз (широкая грудь)
    shL = add((0.085, 0.45, 0.745), (0.058, 0.065))
    shR = add((-0.085, 0.45, 0.745), (0.058, 0.065))
    hpL = add((0.080, -0.115, 0.735), (0.060, 0.068))
    hpR = add((-0.080, -0.115, 0.735), (0.060, 0.068))
    link(sp[4], shL)
    link(sp[4], shR)
    link(sp[1], hpL)
    link(sp[1], hpR)
    # 4 суставчатые ноги: бедро/колено/пастушья кость/копыто
    legs = [
        (shL, (0.13, 0.42, 0.68), (0.14, 0.50, 0.38), (0.14, 0.44, 0.10), (0.14, 0.50, 0.005)),
        (shR, (-0.13, 0.42, 0.68), (-0.14, 0.50, 0.38), (-0.14, 0.44, 0.10), (-0.14, 0.50, 0.005)),
        (hpL, (0.12, -0.16, 0.68), (0.13, -0.26, 0.40), (0.13, -0.20, 0.10), (0.13, -0.14, 0.005)),
        (hpR, (-0.12, -0.16, 0.68), (-0.13, -0.26, 0.40), (-0.13, -0.20, 0.10), (-0.13, -0.14, 0.005)),
    ]
    hoof_pos: list = []
    for attach, p1, p2, p3, p4 in legs:
        a = add(p1, (0.056, 0.060))
        b = add(p2, (0.040, 0.043))
        c = add(p3, (0.030, 0.032))
        d = add(p4, (0.026, 0.026))
        link(attach, a)
        link(a, b)
        link(b, c)
        link(c, d)
        hoof_pos.append(p4)
    # уши
    for s in (1.0, -1.0):
        e0 = add((s * 0.052, 1.005, 1.265), (0.030, 0.026))
        e1 = add((s * 0.115, 0.975, 1.400), (0.007, 0.006))
        link(sp[8], e0)
        link(e0, e1)
    # хвост
    t1 = add((0.0, -0.27, 0.60), (0.030, 0.028))
    t2 = add((0.0, -0.315, 0.515), (0.011, 0.010))
    link(sp[0], t1)
    link(t1, t2)
    return n, e, sp, hoof_pos


def _antler_graph(s: float) -> tuple:
    n: list = []
    e: list = []

    def add(co, r) -> int:
        n.append((co, r))
        return len(n) - 1

    b0 = add((s * 0.040, 1.070, 1.260), (0.020, 0.018))
    b1 = add((s * 0.095, 0.905, 1.450), (0.016, 0.014))
    b2 = add((s * 0.145, 0.865, 1.620), (0.011, 0.010))
    b3 = add((s * 0.185, 0.900, 1.750), (0.005, 0.005))
    e += [(b0, b1), (b1, b2), (b2, b3)]
    t0a = add((s * 0.065, 1.155, 1.345), (0.010, 0.009))
    t0b = add((s * 0.075, 1.225, 1.415), (0.004, 0.004))
    e += [(b0, t0a), (t0a, t0b)]
    t1a = add((s * 0.125, 1.015, 1.565), (0.009, 0.008))
    t1b = add((s * 0.145, 1.075, 1.650), (0.004, 0.004))
    e += [(b1, t1a), (t1a, t1b)]
    t2a = add((s * 0.165, 0.955, 1.700), (0.008, 0.007))
    t2b = add((s * 0.185, 1.000, 1.780), (0.004, 0.004))
    e += [(b2, t2a), (t2a, t2b)]
    return n, e


def build_deer_mesh() -> bpy.types.Object:
    hide = proc_material("deer_hide", (0.44, 0.29, 0.15), (0.62, 0.46, 0.27), rough=0.9, noise_scale=7.0)
    dark = proc_material("deer_dark", (0.05, 0.04, 0.035), (0.11, 0.1, 0.09), rough=0.55, noise_scale=9.0)
    antler = proc_material("deer_antler", (0.68, 0.62, 0.48), (0.5, 0.44, 0.33), rough=0.62, noise_scale=6.0)
    nodes, edges, _sp, hoof_pos = _deer_graph()
    parts = [_skin_object("deer_body", nodes, edges, hide)]
    for s in (1.0, -1.0):
        an, ae = _antler_graph(s)
        parts.append(_skin_object(f"deer_antler_{s}", an, ae, antler))
    for i, hp in enumerate(hoof_pos):
        parts.append(_dark_part(f"deer_hoof{i}", dark, "box",
                                (hp[0], hp[1] + 0.012, 0.026), (0.048, 0.075, 0.05)))
    parts.append(_dark_part("deer_nose", dark, "sphere", (0.0, 1.275, 1.060), (0.032, 0.028, 0.028)))
    for s in (1.0, -1.0):
        parts.append(_dark_part(f"deer_eye_{s}", dark, "sphere",
                                (s * 0.062, 1.055, 1.225), (0.021, 0.021, 0.021)))
    return join_objects(parts, "deer")


def _boar_graph() -> tuple:
    n: list = []
    e: list = []

    def add(co, r) -> int:
        n.append((co, r))
        return len(n) - 1

    def link(a: int, b: int) -> None:
        e.append((a, b))

    sp = [
        add((0.0, -0.17, 0.545), (0.165, 0.155)),
        add((0.0, -0.04, 0.560), (0.180, 0.165)),
        add((0.0, 0.13, 0.565), (0.195, 0.175)),
        add((0.0, 0.31, 0.560), (0.205, 0.185)),
        add((0.0, 0.48, 0.550), (0.215, 0.195)),
        add((0.0, 0.61, 0.545), (0.165, 0.155)),
        add((0.0, 0.73, 0.525), (0.140, 0.135)),
        add((0.0, 0.86, 0.495), (0.120, 0.115)),
        add((0.0, 0.99, 0.445), (0.078, 0.072)),
        add((0.0, 1.085, 0.410), (0.058, 0.052)),
    ]
    for a, b in zip(sp, sp[1:]):
        link(a, b)
    shL = add((0.10, 0.40, 0.530), (0.075, 0.080))
    shR = add((-0.10, 0.40, 0.530), (0.075, 0.080))
    hpL = add((0.095, -0.13, 0.535), (0.075, 0.080))
    hpR = add((-0.095, -0.13, 0.535), (0.075, 0.080))
    link(sp[4], shL)
    link(sp[4], shR)
    link(sp[1], hpL)
    link(sp[1], hpR)
    legs = [
        (shL, (0.15, 0.36, 0.50), (0.16, 0.42, 0.27), (0.16, 0.38, 0.10), (0.16, 0.43, 0.005)),
        (shR, (-0.15, 0.36, 0.50), (-0.16, 0.42, 0.27), (-0.16, 0.38, 0.10), (-0.16, 0.43, 0.005)),
        (hpL, (0.14, -0.18, 0.50), (0.15, -0.28, 0.28), (0.15, -0.22, 0.10), (0.15, -0.17, 0.005)),
        (hpR, (-0.14, -0.18, 0.50), (-0.15, -0.28, 0.28), (-0.15, -0.22, 0.10), (-0.15, -0.17, 0.005)),
    ]
    hoof_pos: list = []
    for attach, p1, p2, p3, p4 in legs:
        a = add(p1, (0.068, 0.072))
        b = add(p2, (0.048, 0.050))
        c = add(p3, (0.037, 0.038))
        d = add(p4, (0.033, 0.033))
        link(attach, a)
        link(a, b)
        link(b, c)
        link(c, d)
        hoof_pos.append(p4)
    # грива: вертикальные шипы вдоль спины (врезаны в кожу, читается гребень)
    spine_y = (-0.17, -0.04, 0.13, 0.31, 0.48, 0.61, 0.73, 0.86, 0.99, 1.085)
    for y, zsp in ((-0.06, 0.558), (0.06, 0.563), (0.18, 0.566), (0.30, 0.562), (0.42, 0.553)):
        base = add((0.0, y, zsp), (0.030, 0.030))
        tip = add((0.0, y, zsp + 0.235), (0.006, 0.006))
        near = min(range(len(sp)), key=lambda i: abs(spine_y[i] - y))
        link(sp[near], base)
        link(base, tip)
    # уши
    for s in (1.0, -1.0):
        e0 = add((s * 0.075, 0.845, 0.565), (0.040, 0.034))
        e1 = add((s * 0.125, 0.800, 0.675), (0.010, 0.008))
        link(sp[7], e0)
        link(e0, e1)
    # хвост
    t1 = add((0.0, -0.29, 0.505), (0.020, 0.018))
    t2 = add((0.0, -0.335, 0.475), (0.008, 0.007))
    link(sp[0], t1)
    link(t1, t2)
    return n, e, hoof_pos


def _tusk_graph(s: float) -> tuple:
    n: list = []
    e: list = []
    k0 = ((s * 0.052, 1.045, 0.415), (0.015, 0.014))
    k1 = ((s * 0.075, 1.100, 0.465), (0.009, 0.008))
    k2 = ((s * 0.085, 1.125, 0.525), (0.004, 0.004))
    n = [k0, k1, k2]
    e = [(0, 1), (1, 2)]
    return n, e


def build_boar_mesh() -> bpy.types.Object:
    hide = proc_material("boar_hide", (0.15, 0.11, 0.08), (0.3, 0.23, 0.17), rough=0.92, noise_scale=8.0)
    dark = proc_material("boar_dark", (0.04, 0.035, 0.03), (0.09, 0.08, 0.07), rough=0.5, noise_scale=9.0)
    tusk = proc_material("boar_tusk", (0.88, 0.86, 0.78), (0.7, 0.66, 0.55), rough=0.35, noise_scale=5.0)
    nodes, edges, hoof_pos = _boar_graph()
    parts = [_skin_object("boar_body", nodes, edges, hide)]
    for s in (1.0, -1.0):
        tn, te = _tusk_graph(s)
        parts.append(_skin_object(f"boar_tusk_{s}", tn, te, tusk, subsurf=2))
    for i, hp in enumerate(hoof_pos):
        parts.append(_dark_part(f"boar_hoof{i}", dark, "box",
                                (hp[0], hp[1] + 0.012, 0.026), (0.055, 0.07, 0.05)))
    parts.append(_dark_part("boar_nose", dark, "sphere", (0.0, 1.105, 0.400), (0.05, 0.03, 0.038)))
    for s in (1.0, -1.0):
        parts.append(_dark_part(f"boar_eye_{s}", dark, "sphere",
                                (s * 0.100, 0.880, 0.535), (0.018, 0.018, 0.018)))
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
    if kind == "deer":
        mesh_ob = build_deer_mesh()
    else:
        mesh_ob = build_boar_mesh()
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
