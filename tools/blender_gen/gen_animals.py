#!/usr/bin/env python3
"""Гиперреалистичные животные AAA: олень/кабан/волк/медведь — high-res пайплайн.

SKIN+SUBSURF -> VOXEL REMESH (0.0065-0.0105 м) -> DISPLACE (мышцы/складки/шерсть) ->
подгонка полигона 12000-20000 -> объёмные шерсть-карты (грива/ошейник/шкура/щетина) ->
вершинный окрас -> smart UV (island_margin=0.08) -> Cycles-запекание 2048x2048:
Albedo (чистый COLOR без теней), Normal (рельеф мышц/волосков), Roughness x AO.
Скелет 30 костей: root + 3 спины, 3 шеи, голова, челюсть, 2 уха, 3 хвоста, 4x4 лапы.
Клипы: Idle (дыхание/уши/оглядывание), Sniff, Walk, Trot, Run (фаза полёта),
Graze, Attack (укус/удар лапой/тык клыками/рогами), Rear (медведь на дыбы), Death.
Ось модели: +Y вперёд (glTF -> Godot -Z), +Z вверх, X вбок.
"""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy
import bmesh
from mathutils import Vector

from bg_common import (MODELS_DIR, add_box, add_spike, add_sphere, add_surface_detail,
                       apply_modifiers, assign_material, bake_pbr, clean_scene, export_glb,
                       fit_polys, join_objects, new_object, proc_material, shade_auto,
                       shade_smooth, smart_uv, voxel_sculpt)

def _leg_chain(prefix: str, p1, p2, p3, p4, parent_u: str) -> list:
    """4 кости ноги: бедро, колено, голень/бабка, копыто/лапа (mid-сплит пасты)."""
    mid = tuple((a + b) * 0.5 for a, b in zip(p3, p4))
    return [
        ("leg%s_u" % prefix, p1, p2, parent_u),
        ("leg%s_l" % prefix, p2, p3, "leg%s_u" % prefix),
        ("leg%s_c" % prefix, p3, mid, "leg%s_l" % prefix),
        ("leg%s_f" % prefix, mid, p4, "leg%s_c" % prefix),
    ]


def deer_bones() -> list:
    bones: list = [
        ("root", (0.0, -0.12, 0.70), (0.0, -0.08, 0.76), None),
        ("spine1", (0.0, -0.08, 0.76), (0.0, 0.28, 0.78), "root"),
        ("spine2", (0.0, 0.28, 0.78), (0.0, 0.52, 0.79), "spine1"),
        ("spine3", (0.0, 0.52, 0.79), (0.0, 0.65, 0.85), "spine2"),
        ("neck", (0.0, 0.65, 0.85), (0.0, 0.78, 0.985), "spine3"),
        ("neck2", (0.0, 0.78, 0.985), (0.0, 0.87, 1.06), "neck"),
        ("neck3", (0.0, 0.87, 1.06), (0.0, 0.92, 1.10), "neck2"),
        ("head", (0.0, 0.92, 1.10), (0.0, 1.16, 1.30), "neck3"),
        ("jaw", (0.0, 1.02, 1.17), (0.0, 1.235, 1.065), "head"),
        ("earL", (0.052, 1.005, 1.265), (0.118, 0.975, 1.415), "head"),
        ("earR", (-0.052, 1.005, 1.265), (-0.118, 0.975, 1.415), "head"),
        ("tail", (0.0, -0.14, 0.74), (0.0, -0.27, 0.60), "root"),
        ("tail2", (0.0, -0.27, 0.60), (0.0, -0.315, 0.515), "tail"),
        ("tail3", (0.0, -0.315, 0.515), (0.0, -0.345, 0.465), "tail2"),
    ]
    for nm, p1, p2, p3, p4, par in (
            ("FL", (0.13, 0.42, 0.68), (0.14, 0.50, 0.38), (0.14, 0.44, 0.10), (0.14, 0.50, 0.005), "spine2"),
            ("FR", (-0.13, 0.42, 0.68), (-0.14, 0.50, 0.38), (-0.14, 0.44, 0.10), (-0.14, 0.50, 0.005), "spine2"),
            ("BL", (0.12, -0.16, 0.68), (0.13, -0.26, 0.40), (0.13, -0.20, 0.10), (0.13, -0.14, 0.005), "root"),
            ("BR", (-0.12, -0.16, 0.68), (-0.13, -0.26, 0.40), (-0.13, -0.20, 0.10), (-0.13, -0.14, 0.005), "root")):
        bones += _leg_chain(nm, p1, p2, p3, p4, par)
    return bones


def boar_bones() -> list:
    bones: list = [
        ("root", (0.0, -0.14, 0.52), (0.0, -0.10, 0.57), None),
        ("spine1", (0.0, -0.10, 0.57), (0.0, 0.24, 0.57), "root"),
        ("spine2", (0.0, 0.24, 0.57), (0.0, 0.48, 0.55), "spine1"),
        ("spine3", (0.0, 0.48, 0.55), (0.0, 0.61, 0.545), "spine2"),
        ("neck", (0.0, 0.61, 0.545), (0.0, 0.67, 0.533), "spine3"),
        ("neck2", (0.0, 0.67, 0.533), (0.0, 0.72, 0.520), "neck"),
        ("neck3", (0.0, 0.72, 0.520), (0.0, 0.76, 0.510), "neck2"),
        ("head", (0.0, 0.76, 0.51), (0.0, 1.04, 0.43), "neck3"),
        ("jaw", (0.0, 0.94, 0.455), (0.0, 1.09, 0.410), "head"),
        ("earL", (0.075, 0.845, 0.565), (0.125, 0.800, 0.675), "head"),
        ("earR", (-0.075, 0.845, 0.565), (-0.125, 0.800, 0.675), "head"),
        ("tail", (0.0, -0.16, 0.56), (0.0, -0.29, 0.505), "root"),
        ("tail2", (0.0, -0.29, 0.505), (0.0, -0.335, 0.475), "tail"),
        ("tail3", (0.0, -0.335, 0.475), (0.0, -0.360, 0.455), "tail2"),
    ]
    for nm, p1, p2, p3, p4, par in (
            ("FL", (0.15, 0.36, 0.50), (0.16, 0.42, 0.27), (0.16, 0.38, 0.10), (0.16, 0.43, 0.005), "spine2"),
            ("FR", (-0.15, 0.36, 0.50), (-0.16, 0.42, 0.27), (-0.16, 0.38, 0.10), (-0.16, 0.43, 0.005), "spine2"),
            ("BL", (0.14, -0.18, 0.50), (0.15, -0.28, 0.28), (0.15, 0.22 * -1.0, 0.10), (0.15, -0.17, 0.005), "root"),
            ("BR", (-0.14, -0.18, 0.50), (-0.15, -0.28, 0.28), (-0.15, -0.22, 0.10), (-0.15, -0.17, 0.005), "root")):
        bones += _leg_chain(nm, p1, p2, p3, p4, par)
    return bones


def wolf_bones() -> list:
    bones: list = [
        ("root", (0.0, -0.34, 0.60), (0.0, -0.28, 0.64), None),
        ("spine1", (0.0, -0.28, 0.64), (0.0, 0.05, 0.65), "root"),
        ("spine2", (0.0, 0.05, 0.65), (0.0, 0.30, 0.665), "spine1"),
        ("spine3", (0.0, 0.30, 0.665), (0.0, 0.38, 0.700), "spine2"),
        ("neck", (0.0, 0.38, 0.700), (0.0, 0.45, 0.745), "spine3"),
        ("neck2", (0.0, 0.45, 0.745), (0.0, 0.51, 0.775), "neck"),
        ("neck3", (0.0, 0.51, 0.775), (0.0, 0.55, 0.790), "neck2"),
        ("head", (0.0, 0.55, 0.79), (0.0, 0.78, 0.81), "neck3"),
        ("jaw", (0.0, 0.63, 0.775), (0.0, 0.845, 0.775), "head"),
        ("earL", (0.048, 0.615, 0.872), (0.058, 0.598, 0.968), "head"),
        ("earR", (-0.048, 0.615, 0.872), (-0.058, 0.598, 0.968), "head"),
        ("tail", (0.0, -0.46, 0.60), (0.0, -0.55, 0.555), "root"),
        ("tail2", (0.0, -0.55, 0.555), (0.0, -0.64, 0.485), "tail"),
        ("tail3", (0.0, -0.64, 0.485), (0.0, -0.71, 0.440), "tail2"),
    ]
    for nm, p1, p2, p3, p4, par in (
            ("FL", (0.085, 0.27, 0.62), (0.095, 0.33, 0.30), (0.095, 0.29, 0.10), (0.095, 0.35, 0.005), "spine2"),
            ("FR", (-0.085, 0.27, 0.62), (-0.095, 0.33, 0.30), (-0.095, 0.29, 0.10), (-0.095, 0.35, 0.005), "spine2"),
            ("BL", (0.08, -0.38, 0.60), (0.09, -0.50, 0.32), (0.09, -0.45, 0.10), (0.09, -0.40, 0.005), "root"),
            ("BR", (-0.08, -0.38, 0.60), (-0.09, -0.50, 0.32), (-0.09, -0.45, 0.10), (-0.09, -0.40, 0.005), "root")):
        bones += _leg_chain(nm, p1, p2, p3, p4, par)
    return bones


def bear_bones() -> list:
    bones: list = [
        ("root", (0.0, -0.38, 0.72), (0.0, -0.30, 0.78), None),
        ("spine1", (0.0, -0.30, 0.78), (0.0, 0.10, 0.82), "root"),
        ("spine2", (0.0, 0.10, 0.82), (0.0, 0.30, 0.855), "spine1"),
        ("spine3", (0.0, 0.30, 0.855), (0.0, 0.45, 0.88), "spine2"),
        ("neck", (0.0, 0.45, 0.88), (0.0, 0.52, 0.910), "spine3"),
        ("neck2", (0.0, 0.52, 0.910), (0.0, 0.58, 0.940), "neck"),
        ("neck3", (0.0, 0.58, 0.940), (0.0, 0.64, 0.970), "neck2"),
        ("head", (0.0, 0.64, 0.97), (0.0, 0.92, 1.00), "neck3"),
        ("jaw", (0.0, 0.75, 0.945), (0.0, 0.985, 0.935), "head"),
        ("earL", (0.105, 0.665, 1.115), (0.118, 0.648, 1.185), "head"),
        ("earR", (-0.105, 0.665, 1.115), (-0.118, 0.648, 1.185), "head"),
        ("tail", (0.0, -0.52, 0.70), (0.0, -0.575, 0.665), "root"),
        ("tail2", (0.0, -0.575, 0.665), (0.0, -0.615, 0.635), "tail"),
        ("tail3", (0.0, -0.615, 0.635), (0.0, -0.640, 0.615), "tail2"),
    ]
    for nm, p1, p2, p3, p4, par in (
            ("FL", (0.17, 0.30, 0.76), (0.20, 0.40, 0.38), (0.20, 0.37, 0.12), (0.20, 0.45, 0.005), "spine2"),
            ("FR", (-0.17, 0.30, 0.76), (-0.20, 0.40, 0.38), (-0.20, 0.37, 0.12), (-0.20, 0.45, 0.005), "spine2"),
            ("BL", (0.16, -0.42, 0.72), (0.19, -0.56, 0.38), (0.19, -0.51, 0.12), (0.19, -0.46, 0.005), "root"),
            ("BR", (-0.16, -0.42, 0.72), (-0.19, -0.56, 0.38), (-0.19, -0.51, 0.12), (-0.19, -0.46, 0.005), "root")):
        bones += _leg_chain(nm, p1, p2, p3, p4, par)
    return bones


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


def _fur_object(name: str, mat, specs: list) -> bpy.types.Object:
    """Объёмная шерсть: закрытые пирамидальные волосы-карты по поверхности тела."""
    bm = bmesh.new()
    for base, d, ln, w in specs:
        add_spike(bm, base, d, ln, w, sides=3)
    ob = new_object(name, bm)
    shade_auto(ob)
    assign_material(ob, mat)
    return ob


def _glossy(mat, rough: float, coat: float) -> None:
    """Стеклянный блик: малая шероховатость + лак (глаза/влажный нос)."""
    bsdf = next(n for n in mat.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
    bsdf.inputs["Roughness"].default_value = rough
    for key in ("Coat Weight", "Clearcoat"):
        if key in bsdf.inputs:
            bsdf.inputs[key].default_value = coat
            break


def deer_fur_specs() -> list:
    specs: list = []
    for i in range(11):
        t = i / 10.0
        y = 0.65 + t * 0.27
        z = 0.85 + t * 0.25
        r = 0.150 - t * 0.065
        ln = 0.095 + 0.025 * (1.0 - abs(t - 0.4) * 1.6)
        specs.append(((0.0, y, z + r * 0.90), (0.0, -0.85, 0.55), ln, 0.020))
        specs.append(((r * 0.72, y - 0.012, z + r * 0.55),
                      (0.45, -0.85, 0.30), ln * 0.8, 0.016))
        specs.append(((-r * 0.72, y - 0.012, z + r * 0.55),
                      (-0.45, -0.85, 0.30), ln * 0.8, 0.016))
    for k in range(5):
        ang = k * 1.2566
        specs.append(((0.034 * math.cos(ang), -0.30, 0.545 + 0.024 * math.sin(ang)),
                      (0.40 * math.cos(ang), -0.72, -0.45), 0.09, 0.020))
    return specs


def wolf_fur_specs() -> list:
    specs: list = []
    for i in range(7):
        t = i / 6.0
        y = 0.40 + t * 0.16
        z = 0.72 + t * 0.07
        for side in (1.0, -1.0):
            specs.append(((side * 0.088, y, z + 0.030), (side * 0.55, -0.72, 0.40), 0.10, 0.028))
            specs.append(((side * 0.062, y - 0.02, z - 0.055), (side * 0.72, -0.58, -0.22), 0.085, 0.024))
    for i in range(12):
        y = -0.30 + i * 0.06
        z = 0.70 + (0.05 if 0.10 < y < 0.35 else 0.0)
        specs.append(((0.0, y, z + 0.075), (0.0, -0.80, 0.42), 0.062, 0.020))
    for i in range(6):
        t = i / 5.0
        side = -1.0 if i % 2 else 1.0
        specs.append(((side * 0.02, -0.50 - t * 0.17, 0.585 - t * 0.125),
                      (side * 0.32, -0.80, -0.40), 0.075, 0.024))
    return specs


def bear_fur_specs() -> list:
    back = [(-0.50, 0.97), (-0.30, 1.02), (-0.05, 1.07), (0.20, 1.10), (0.38, 1.15),
            (0.50, 1.13), (0.61, 1.15), (0.73, 1.17), (0.865, 1.09)]

    def top_at(yq: float) -> float:
        for k in range(len(back) - 1):
            y0, z0 = back[k]
            y1, z1 = back[k + 1]
            if y0 <= yq <= y1:
                f = (yq - y0) / (y1 - y0) if y1 > y0 else 0.0
                return z0 + (z1 - z0) * f
        return back[-1][1]

    specs: list = []
    for iy in range(14):
        y = -0.46 + iy * 0.075
        ztop = top_at(y)
        for ix in range(5):
            x = -0.17 + ix * 0.085
            if abs(x) > 0.15 and y > 0.45:
                continue
            ln = 0.10 + 0.05 * math.exp(-(((y - 0.35) / 0.30) ** 2))
            specs.append(((x, y, ztop - abs(x) * 0.55), (x * 1.6, -0.70, 0.62), ln, 0.030))
    for iy in range(10):
        y = -0.40 + iy * 0.09
        for side in (1.0, -1.0):
            specs.append(((side * 0.235, y, 0.63), (side * 0.60, -0.35, -0.70), 0.08, 0.026))
    return specs


def boar_fur_specs() -> list:
    specs: list = []
    for iy in range(9):
        y = -0.12 + iy * 0.085
        for side in (1.0, -1.0):
            specs.append(((side * 0.180, y, 0.615), (side * 0.75, -0.55, 0.40), 0.05, 0.016))
    for i in range(6):
        y = -0.05 + i * 0.11
        specs.append(((0.0, y, 0.72), (0.0, -0.75, 0.60), 0.06, 0.018))
    return specs


# ================================================================= олень
def _deer_graph() -> tuple:
    n: list = []
    e: list = []

    def add(co, r) -> int:
        n.append((co, r))
        return len(n) - 1

    def link(a: int, b: int) -> None:
        e.append((a, b))

    # позвоночник: румп → таз → спина → широкая грудь → холка → мускулистая шея → череп → морда → нос
    sp = [
        add((0.0, -0.15, 0.715), (0.155, 0.155)),
        add((0.0, -0.04, 0.750), (0.170, 0.165)),
        add((0.0, 0.14, 0.765), (0.185, 0.178)),
        add((0.0, 0.33, 0.780), (0.205, 0.190)),
        add((0.0, 0.52, 0.790), (0.225, 0.200)),
        add((0.0, 0.65, 0.850), (0.158, 0.152)),
        add((0.0, 0.78, 0.985), (0.118, 0.120)),
        add((0.0, 0.90, 1.095), (0.092, 0.096)),
        add((0.0, 1.04, 1.205), (0.084, 0.082)),
        add((0.0, 1.17, 1.135), (0.052, 0.050)),
        add((0.0, 1.252, 1.075), (0.032, 0.030)),
    ]
    for a, b in zip(sp, sp[1:]):
        link(a, b)
    # плечи и таз — рельефные бедра и широкая грудь
    shL = add((0.095, 0.45, 0.745), (0.068, 0.076))
    shR = add((-0.095, 0.45, 0.745), (0.068, 0.076))
    hpL = add((0.090, -0.115, 0.735), (0.072, 0.080))
    hpR = add((-0.090, -0.115, 0.735), (0.072, 0.080))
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
        a = add(p1, (0.062, 0.066))
        b = add(p2, (0.042, 0.045))
        c = add(p3, (0.030, 0.032))
        d = add(p4, (0.026, 0.026))
        link(attach, a)
        link(a, b)
        link(b, c)
        link(c, d)
        hoof_pos.append(p4)
    # уши (подвижные, на отростках)
    for s in (1.0, -1.0):
        e0 = add((s * 0.052, 1.005, 1.265), (0.032, 0.028))
        e1 = add((s * 0.118, 0.975, 1.415), (0.008, 0.007))
        link(sp[8], e0)
        link(e0, e1)
    # хвост
    t1 = add((0.0, -0.27, 0.60), (0.032, 0.030))
    t2 = add((0.0, -0.315, 0.515), (0.012, 0.011))
    link(sp[0], t1)
    link(t1, t2)
    return n, e, sp, hoof_pos


def _antler_graph(s: float) -> tuple:
    """Ветвистые многоотростковые рога: основной ствол +6 отростков."""
    n: list = []
    e: list = []

    def add(co, r) -> int:
        n.append((co, r))
        return len(n) - 1

    b0 = add((s * 0.040, 1.070, 1.260), (0.021, 0.019))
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
    # бровной отросток (t4) и нижний (t5) — многоотростковость
    t4a = add((s * 0.072, 1.115, 1.395), (0.008, 0.007))
    t4b = add((s * 0.060, 1.190, 1.470), (0.004, 0.004))
    e += [(b0, t4a), (t4a, t4b)]
    t5a = add((s * 0.118, 0.960, 1.520), (0.007, 0.006))
    t5b = add((s * 0.108, 1.030, 1.585), (0.004, 0.004))
    e += [(b1, t5a), (t5a, t5b)]
    return n, e


def _fur_material() -> bpy.types.Material:
    """Окрас оленя из вершинных цветов (запекается без теней)."""
    mat = bpy.data.materials.new("deer_hide")
    mat.use_nodes = True
    nt = mat.node_tree
    nodes = nt.nodes
    links = nt.links
    nodes.clear()
    out = nodes.new("ShaderNodeOutputMaterial")
    bsdf = nodes.new("ShaderNodeBsdfPrincipled")
    links.new(bsdf.outputs["BSDF"], out.inputs["Surface"])
    bsdf.inputs["Roughness"].default_value = 0.88
    attr = nodes.new("ShaderNodeVertexColor")
    attr.layer_name = "Col"
    noise = nodes.new("ShaderNodeTexNoise")
    noise.inputs["Scale"].default_value = 9.0
    noise.inputs["Detail"].default_value = 5.0
    mixn = nodes.new("ShaderNodeMix")
    mixn.data_type = "RGBA"
    mixn.inputs["Factor"].default_value = 0.22
    links.new(attr.outputs["Color"], mixn.inputs["A"])
    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = (0.55, 0.5, 0.42, 1.0)
    ramp.color_ramp.elements[1].color = (1.1, 1.05, 0.95, 1.0)
    links.new(noise.outputs["Fac"], ramp.inputs["Fac"])
    links.new(ramp.outputs["Color"], mixn.inputs["B"])
    links.new(mixn.outputs["Result"], bsdf.inputs["Base Color"])
    return mat


def paint_deer_fur(ob: bpy.types.Object) -> None:
    """Вершинные окрасы: тёмно-бурая спина, рыжие бока, кремовое брюхо, белое зеркало."""
    me = ob.data
    attr = me.color_attributes.new(name="Col", type="BYTE_COLOR", domain="POINT")
    for i, v in enumerate(me.vertices):
        x, y, z = v.co.x, v.co.y, v.co.z
        # высота: брюхо (низ) → бока (середина) → тёмно-бурая спина (верх)
        if z < 0.58:
            col = (0.86, 0.79, 0.63)          # кремовое брюхо
        elif z < 0.70:
            t = (z - 0.58) / 0.12
            col = (0.86 - t * 0.34, 0.79 - t * 0.44, 0.63 - t * 0.44)  # → рыжевато-коричневые бока
        elif z < 0.82:
            t = (z - 0.70) / 0.12
            col = (0.52 - t * 0.27, 0.35 - t * 0.21, 0.19 - t * 0.11)  # → бурый
        else:
            col = (0.25, 0.14, 0.08)          # тёмно-бурая спина
        # бока светлее спины при одном z
        side = min(1.0, abs(x) / 0.16)
        col = (col[0] + side * 0.07, col[1] + side * 0.05, col[2] + side * 0.03)
        # белое «зеркало» сзади
        if y < -0.16 and 0.46 < z < 0.82 and abs(x) < 0.17:
            k = min(1.0, (-0.16 - y) / 0.08) * min(1.0, (0.82 - z) / 0.12)
            col = (col[0] + (0.94 - col[0]) * k, col[1] + (0.92 - col[1]) * k,
                   col[2] + (0.86 - col[2]) * k)
        # белое горло
        if y > 0.72 and z < 1.02 and abs(x) < 0.09:
            col = (0.88, 0.82, 0.70)
        attr.data[i].color = (max(0.0, min(1.0, col[0])),
                              max(0.0, min(1.0, col[1])),
                              max(0.0, min(1.0, col[2])), 1.0)


def build_deer_mesh() -> bpy.types.Object:
    hide = _fur_material()
    add_surface_detail(hide, scale=54.0, strength=0.45, bump_dist=0.012,
                       rough_lo=0.60, rough_hi=0.97, rough_scale=16.0)
    dark = proc_material("deer_dark", (0.05, 0.04, 0.035), (0.11, 0.1, 0.09), rough=0.55, noise_scale=9.0)
    nose = proc_material("deer_nose", (0.085, 0.055, 0.045), (0.13, 0.09, 0.075), rough=0.3, noise_scale=11.0)
    eye = proc_material("deer_eye", (0.085, 0.05, 0.022), None, rough=0.14)
    _glossy(eye, 0.05, 1.0)
    _glossy(nose, 0.12, 0.8)
    antler = proc_material("deer_antler", (0.68, 0.62, 0.48), (0.5, 0.44, 0.33), rough=0.62, noise_scale=6.0)
    add_surface_detail(antler, scale=26.0, strength=0.5, bump_dist=0.02,
                       rough_lo=0.45, rough_hi=0.8, rough_scale=8.0)
    nodes, edges, _sp, hoof_pos = _deer_graph()
    parts = [_skin_object("deer_body", nodes, edges, hide)]
    voxel_sculpt(parts[0], 0.008)
    parts.append(_fur_object("deer_mane", hide, deer_fur_specs()))
    for s in (1.0, -1.0):
        an, ae = _antler_graph(s)
        parts.append(_skin_object(f"deer_antler_{s}", an, ae, antler))
    # раздвоенные копыта: два узких копытца на ногу
    for i, hp in enumerate(hoof_pos):
        for side_i, sx in enumerate((0.012, -0.012)):
            parts.append(_dark_part(f"deer_hoof{i}_{side_i}", dark, "box",
                                    (hp[0] + sx, hp[1] + 0.014, 0.024),
                                    (0.021, 0.072, 0.046)))
    # влажный нос, встроенный в морду (без чёрного шарика)
    parts.append(_dark_part("deer_nose_pad", nose, "sphere",
                            (0.0, 1.256, 1.072), (0.027, 0.021, 0.017)))
    for s in (1.0, -1.0):
        parts.append(_dark_part(f"deer_eye_{s}", eye, "sphere",
                                (s * 0.063, 1.052, 1.228), (0.020, 0.020, 0.020)))
    return join_objects(parts, "deer")


# ================================================================= кабан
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
    add_surface_detail(hide, scale=68.0, strength=0.5, bump_dist=0.010,
                       rough_lo=0.68, rough_hi=0.98, rough_scale=22.0)
    dark = proc_material("boar_dark", (0.04, 0.035, 0.03), (0.09, 0.08, 0.07), rough=0.5, noise_scale=9.0)
    tusk = proc_material("boar_tusk", (0.88, 0.86, 0.78), (0.7, 0.66, 0.55), rough=0.35, noise_scale=5.0)
    nodes, edges, hoof_pos = _boar_graph()
    parts = [_skin_object("boar_body", nodes, edges, hide)]
    voxel_sculpt(parts[0], 0.008)
    parts.append(_fur_object("boar_bristle", hide, boar_fur_specs()))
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


# ================================================================= волк
def _wolf_graph() -> tuple:
    n: list = []
    e: list = []

    def add(co, r) -> int:
        n.append((co, r))
        return len(n) - 1

    def link(a: int, b: int) -> None:
        e.append((a, b))

    # поджарый корпус, острая морда
    sp = [
        add((0.0, -0.46, 0.600), (0.105, 0.115)),
        add((0.0, -0.30, 0.620), (0.118, 0.128)),
        add((0.0, -0.10, 0.632), (0.124, 0.134)),
        add((0.0, 0.10, 0.645), (0.130, 0.140)),
        add((0.0, 0.30, 0.662), (0.136, 0.146)),
        add((0.0, 0.42, 0.725), (0.102, 0.108)),
        add((0.0, 0.53, 0.788), (0.076, 0.080)),
        add((0.0, 0.63, 0.822), (0.070, 0.072)),
        add((0.0, 0.745, 0.800), (0.045, 0.045)),
        add((0.0, 0.845, 0.782), (0.024, 0.023)),
    ]
    for a, b in zip(sp, sp[1:]):
        link(a, b)
    shL = add((0.075, 0.26, 0.630), (0.050, 0.056))
    shR = add((-0.075, 0.26, 0.630), (0.050, 0.056))
    hpL = add((0.070, -0.34, 0.612), (0.052, 0.058))
    hpR = add((-0.070, -0.34, 0.612), (0.052, 0.058))
    link(sp[4], shL)
    link(sp[4], shR)
    link(sp[1], hpL)
    link(sp[1], hpR)
    legs = [
        (shL, (0.09, 0.30, 0.52), (0.10, 0.34, 0.28), (0.10, 0.30, 0.10), (0.10, 0.35, 0.005)),
        (shR, (-0.09, 0.30, 0.52), (-0.10, 0.34, 0.28), (-0.10, 0.30, 0.10), (-0.10, 0.35, 0.005)),
        (hpL, (0.09, -0.40, 0.52), (0.10, -0.52, 0.30), (0.10, -0.46, 0.10), (0.10, -0.40, 0.005)),
        (hpR, (-0.09, -0.40, 0.52), (-0.10, -0.52, 0.30), (-0.10, -0.46, 0.10), (-0.10, -0.40, 0.005)),
    ]
    hoof_pos: list = []
    for attach, p1, p2, p3, p4 in legs:
        a = add(p1, (0.042, 0.046))
        b = add(p2, (0.028, 0.030))
        c = add(p3, (0.021, 0.022))
        d = add(p4, (0.019, 0.019))
        link(attach, a)
        link(a, b)
        link(b, c)
        link(c, d)
        hoof_pos.append(p4)
    # стоячие уши
    for s in (1.0, -1.0):
        e0 = add((s * 0.048, 0.615, 0.872), (0.030, 0.026))
        e1 = add((s * 0.058, 0.598, 0.968), (0.006, 0.005))
        link(sp[7], e0)
        link(e0, e1)
    # пушистый хвост
    t1 = add((0.0, -0.50, 0.585), (0.044, 0.042))
    t2 = add((0.0, -0.615, 0.505), (0.032, 0.030))
    t3 = add((0.0, -0.70, 0.445), (0.016, 0.015))
    link(sp[0], t1)
    link(t1, t2)
    link(t2, t3)
    return n, e, hoof_pos


def build_wolf_mesh() -> bpy.types.Object:
    hide = proc_material("wolf_hide", (0.30, 0.29, 0.27), (0.10, 0.095, 0.09), rough=0.88,
                         noise_scale=7.0)
    add_surface_detail(hide, scale=58.0, strength=0.48, bump_dist=0.011,
                       rough_lo=0.58, rough_hi=0.96, rough_scale=18.0)
    dark = proc_material("wolf_dark", (0.04, 0.038, 0.035), (0.09, 0.085, 0.08), rough=0.5,
                         noise_scale=9.0)
    eye = proc_material("wolf_eye", (0.75, 0.55, 0.12), None, rough=0.16)
    _glossy(eye, 0.05, 1.0)
    nodes, edges, hoof_pos = _wolf_graph()
    parts = [_skin_object("wolf_body", nodes, edges, hide)]
    voxel_sculpt(parts[0], 0.0065)
    parts.append(_fur_object("wolf_ruff", hide, wolf_fur_specs()))
    for i, hp in enumerate(hoof_pos):
        parts.append(_dark_part(f"wolf_paw{i}", dark, "box",
                                (hp[0], hp[1] + 0.012, 0.024), (0.040, 0.062, 0.042)))
    parts.append(_dark_part("wolf_nose", dark, "sphere",
                            (0.0, 0.852, 0.784), (0.019, 0.016, 0.014)))
    for s in (1.0, -1.0):
        parts.append(_dark_part(f"wolf_eye_{s}", eye, "sphere",
                                (s * 0.047, 0.672, 0.842), (0.014, 0.014, 0.014)))
    return join_objects(parts, "wolf")


# ================================================================= медведь
def _bear_graph() -> tuple:
    n: list = []
    e: list = []

    def add(co, r) -> int:
        n.append((co, r))
        return len(n) - 1

    def link(a: int, b: int) -> None:
        e.append((a, b))

    # массивный корпус, горб на холке, широкая морда
    sp = [
        add((0.0, -0.50, 0.720), (0.240, 0.250)),
        add((0.0, -0.30, 0.752), (0.262, 0.272)),
        add((0.0, -0.05, 0.782), (0.275, 0.285)),
        add((0.0, 0.20, 0.805), (0.282, 0.292)),
        add((0.0, 0.38, 0.885), (0.262, 0.262)),   # горб на холке
        add((0.0, 0.50, 0.925), (0.205, 0.205)),
        add((0.0, 0.61, 0.985), (0.165, 0.162)),
        add((0.0, 0.73, 1.022), (0.150, 0.146)),
        add((0.0, 0.865, 0.975), (0.112, 0.104)),
        add((0.0, 0.985, 0.952), (0.052, 0.047)),
    ]
    for a, b in zip(sp, sp[1:]):
        link(a, b)
    shL = add((0.165, 0.30, 0.775), (0.112, 0.122))
    shR = add((-0.165, 0.30, 0.775), (0.112, 0.122))
    hpL = add((0.155, -0.36, 0.752), (0.112, 0.122))
    hpR = add((-0.155, -0.36, 0.752), (0.112, 0.122))
    link(sp[4], shL)
    link(sp[4], shR)
    link(sp[1], hpL)
    link(sp[1], hpR)
    legs = [
        (shL, (0.19, 0.36, 0.60), (0.20, 0.42, 0.32), (0.20, 0.38, 0.12), (0.20, 0.45, 0.005)),
        (shR, (-0.19, 0.36, 0.60), (-0.20, 0.42, 0.32), (-0.20, 0.38, 0.12), (-0.20, 0.45, 0.005)),
        (hpL, (0.18, -0.44, 0.58), (0.19, -0.58, 0.34), (0.19, -0.52, 0.12), (0.19, -0.46, 0.005)),
        (hpR, (-0.18, -0.44, 0.58), (-0.19, -0.58, 0.34), (-0.19, -0.52, 0.12), (-0.19, -0.46, 0.005)),
    ]
    hoof_pos: list = []
    for attach, p1, p2, p3, p4 in legs:
        a = add(p1, (0.105, 0.112))
        b = add(p2, (0.075, 0.080))
        c = add(p3, (0.058, 0.060))
        d = add(p4, (0.052, 0.052))
        link(attach, a)
        link(a, b)
        link(b, c)
        link(c, d)
        hoof_pos.append(p4)
    # маленькие круглые уши
    for s in (1.0, -1.0):
        e0 = add((s * 0.105, 0.665, 1.115), (0.046, 0.042))
        e1 = add((s * 0.118, 0.648, 1.185), (0.016, 0.014))
        link(sp[7], e0)
        link(e0, e1)
    # короткий хвост
    t1 = add((0.0, -0.545, 0.700), (0.052, 0.050))
    t2 = add((0.0, -0.605, 0.640), (0.021, 0.020))
    link(sp[0], t1)
    link(t1, t2)
    return n, e, hoof_pos


def _claw_graph(base) -> tuple:
    """Коготь: короткий конус вперёд-вниз от кончика лапы."""
    bx, by, bz = base
    n = [
        ((bx, by + 0.030, bz + 0.020), (0.020, 0.018)),
        ((bx, by + 0.072, bz + 0.004), (0.011, 0.010)),
        ((bx, by + 0.098, bz - 0.014), (0.003, 0.003)),
    ]
    e = [(0, 1), (1, 2)]
    return n, e


def build_bear_mesh() -> bpy.types.Object:
    hide = proc_material("bear_hide", (0.20, 0.13, 0.075), (0.09, 0.055, 0.03), rough=0.95,
                         noise_scale=6.5)
    add_surface_detail(hide, scale=30.0, strength=0.55, bump_dist=0.018,
                       rough_lo=0.66, rough_hi=0.99, rough_scale=11.0)
    dark = proc_material("bear_dark", (0.035, 0.03, 0.026), (0.08, 0.07, 0.06), rough=0.5,
                         noise_scale=9.0)
    claw = proc_material("bear_claw", (0.72, 0.69, 0.60), (0.45, 0.42, 0.36), rough=0.4)
    eye = proc_material("bear_eye", (0.055, 0.032, 0.018), None, rough=0.15)
    _glossy(eye, 0.05, 1.0)
    nodes, edges, hoof_pos = _bear_graph()
    parts = [_skin_object("bear_body", nodes, edges, hide)]
    voxel_sculpt(parts[0], 0.0105)
    parts.append(_fur_object("bear_coat", hide, bear_fur_specs()))
    for i, hp in enumerate(hoof_pos):
        parts.append(_dark_part(f"bear_paw{i}", dark, "box",
                                (hp[0], hp[1] + 0.016, 0.030), (0.088, 0.11, 0.058)))
        cn, ce = _claw_graph((hp[0], hp[1] + 0.02, 0.030))
        parts.append(_skin_object(f"bear_claw{i}", cn, ce, claw, subsurf=1))
    parts.append(_dark_part("bear_nose", dark, "sphere",
                            (0.0, 0.995, 0.955), (0.042, 0.030, 0.026)))
    for s in (1.0, -1.0):
        parts.append(_dark_part(f"bear_eye_{s}", eye, "sphere",
                                (s * 0.088, 0.775, 1.052), (0.017, 0.017, 0.017)))
    return join_objects(parts, "bear")


# ================================================================= скелет и автоскиннинг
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


# ================================================================= клипы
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


def _reset_extra(arm, frame: int) -> None:
    """Обнуление новых костей (spine3/neck2,3/jaw/ears/tail2,3/leg*_c) на кадре."""
    for bname in ("spine3", "neck2", "neck3", "jaw", "earL", "earR",
                  "tail2", "tail3", "legFL_c", "legFR_c", "legBL_c", "legBR_c"):
        if bname in arm.pose.bones:
            _kr(arm, bname, (0.0, 0.0, 0.0), frame)


def clip_idle(arm) -> None:
    """Покой: дыхание груди, движение ушей, оглядывание, хвост — 49 кадров, цикл."""
    _clear_anim(arm)
    keys = [
        (1, {}, {}),
        (13, {"spine2": (3.0, 0.0, 0.0), "spine3": (2.0, 0.0, 0.0),
              "neck": (2.0, 0.0, 3.0), "head": (0.0, 4.0, 0.0),
              "tail": (0.0, 0.0, 14.0), "tail2": (0.0, 0.0, 10.0), "tail3": (0.0, 0.0, 6.0),
              "earL": (8.0, 0.0, -14.0), "earR": (6.0, 0.0, 10.0),
              "jaw": (2.0, 0.0, 0.0)}, {"root": (0.0, 0.012, 0.0)}),
        (25, {"tail": (0.0, 0.0, -10.0), "tail2": (0.0, 0.0, -7.0), "tail3": (0.0, 0.0, -4.0),
              "head": (1.5, -3.0, 0.0), "neck2": (0.0, 0.0, -2.0),
              "earL": (0.0, 0.0, 8.0), "earR": (10.0, 0.0, -12.0)}, {"root": (0.0, 0.0, 0.0)}),
        (37, {"spine2": (2.5, 0.0, 0.0), "neck": (1.5, 0.0, -3.0), "head": (0.0, -4.0, 0.0),
              "tail": (0.0, 0.0, 8.0), "tail2": (0.0, 0.0, 6.0), "tail3": (0.0, 0.0, 3.0),
              "earL": (12.0, 0.0, -6.0), "earR": (0.0, 0.0, 6.0)}, {"root": (0.0, 0.01, 0.0)}),
        (49, {}, {}),
    ]
    for frame, rots, locs in keys:
        if not rots and not locs:
            for bname in ("spine2", "spine3", "neck", "neck2", "neck3", "head", "jaw",
                          "earL", "earR", "tail", "tail2", "tail3"):
                _kr(arm, bname, (0.0, 0.0, 0.0), frame)
            _kl(arm, "root", (0.0, 0.0, 0.0), frame)
        else:
            _reset_extra(arm, frame)
        for bname, rot in rots.items():
            _kr(arm, bname, rot, frame)
        for bname, loc in locs.items():
            _kl(arm, bname, loc, frame)
    _finish_clip(arm, "Idle")


WALK_PHASES: dict = {"legFL": 0.0, "legBL": 1.5708, "legBR": 3.1416, "legFR": 4.7124}
TROT_PHASES: dict = {"legFL": 0.0, "legBR": 0.0, "legFR": math.pi, "legBL": math.pi}
GALLOP_PHASES: dict = {"legFL": 0.0, "legFR": 0.5, "legBL": 3.3, "legBR": 3.8}


def _clip_gait(arm, name: str, frames: int, amp_up: float, amp_knee: float, amp_spine: float,
               bob: float, amp_tail: float, phases: dict = None, mode: str = "bounce") -> None:
    """Походка: диагонали/галоп, фаза полёта (Run), пружинный корень вдоль кости."""
    _clear_anim(arm)
    if phases is None:
        phases = TROT_PHASES
    for f in range(1, frames + 1):
        t: float = 2.0 * math.pi * (f - 1) / frames
        for leg, ph in phases.items():
            s: float = math.sin(t + ph)
            bend: float = max(0.0, math.sin(t + ph + 2.0))
            _kr(arm, "%s_u" % leg, (amp_up * s, 0.0, 0.0), f)
            _kr(arm, "%s_l" % leg, (-amp_knee * bend, 0.0, 0.0), f)
            _kr(arm, "%s_c" % leg, (amp_knee * bend * 0.35, 0.0, 0.0), f)
            _kr(arm, "%s_f" % leg, (amp_up * s * 0.25 - amp_knee * bend * 0.3, 0.0, 0.0), f)
        _kr(arm, "spine1", (amp_spine * math.sin(2.0 * t), 0.0, 0.0), f)
        _kr(arm, "spine2", (amp_spine * 0.7 * math.sin(2.0 * t + 0.5), 0.0, 0.0), f)
        _kr(arm, "spine3", (amp_spine * 0.5 * math.sin(2.0 * t + 0.8), 0.0, 0.0), f)
        _kr(arm, "neck", (-amp_spine * 0.5 * math.sin(2.0 * t + 0.4), 0.0, 0.0), f)
        _kr(arm, "head", (-amp_spine * 0.6 * math.sin(2.0 * t + 0.8), 0.0, 0.0), f)
        _kr(arm, "tail", (0.0, 0.0, amp_tail * math.sin(t)), f)
        _kr(arm, "tail2", (0.0, 0.0, amp_tail * 0.7 * math.sin(t + 0.4)), f)
        _kr(arm, "tail3", (0.0, 0.0, amp_tail * 0.45 * math.sin(t + 0.8)), f)
        if mode == "flight":
            z: float = bob * (0.5 + 0.5 * math.sin(t + 1.1))
        else:
            z = bob * math.sin(2.0 * t + 0.6)
        _kl(arm, "root", (0.0, z, 0.0), f)
    _finish_clip(arm, name)


def clip_sniff(arm) -> None:
    """Прюхивание: нос двигается, челюсть, уши, хвост — 48 кадров, цикл."""
    _clear_anim(arm)
    for f in range(1, 49):
        t: float = 2.0 * math.pi * (f - 1) / 48.0
        _kr(arm, "neck", (30.0 + 3.0 * math.sin(2.0 * t), 0.0, 4.0 * math.sin(t)), f)
        _kr(arm, "neck2", (6.0 + 2.0 * math.sin(3.0 * t), 0.0, 0.0), f)
        _kr(arm, "head", (12.0 + 5.0 * math.sin(3.0 * t + 1.0), 8.0 * math.sin(4.0 * t),
                          6.0 * math.sin(2.0 * t)), f)
        _kr(arm, "jaw", (4.0 + 3.0 * abs(math.sin(3.0 * t)), 0.0, 0.0), f)
        _kr(arm, "earL", (8.0 * math.sin(3.0 * t), 0.0, -10.0 + 6.0 * math.sin(2.0 * t)), f)
        _kr(arm, "earR", (6.0 * math.sin(3.0 * t + 1.2), 0.0, 10.0 - 6.0 * math.sin(2.0 * t)), f)
        _kr(arm, "spine2", (4.0, 0.0, 0.0), f)
        _kr(arm, "spine3", (3.0, 0.0, 0.0), f)
        _kr(arm, "tail", (0.0, 0.0, 10.0 * math.sin(t)), f)
        _kr(arm, "tail2", (0.0, 0.0, 7.0 * math.sin(t + 0.4)), f)
        _kl(arm, "root", (0.0, -0.008, 0.0), f)
    _finish_clip(arm, "Sniff")


def clip_graze(arm) -> None:
    """Пасётся: голова вниз, жевание, покачивание хвостом — 48 кадров, цикл."""
    _clear_anim(arm)
    for f in range(1, 49):
        t: float = 2.0 * math.pi * (f - 1) / 48.0
        _kr(arm, "neck", (56.0 + 4.0 * math.sin(t * 3.0), 0.0, 0.0), f)
        _kr(arm, "neck2", (5.0 * math.sin(t * 3.0), 0.0, 0.0), f)
        _kr(arm, "head", (26.0 + 7.0 * math.sin(t * 4.0 + 1.0), 4.0 * math.sin(t * 2.0), 0.0), f)
        _kr(arm, "jaw", (7.0 + 5.0 * math.sin(t * 7.0), 0.0, 0.0), f)
        _kr(arm, "spine1", (7.0, 0.0, 0.0), f)
        _kr(arm, "spine2", (4.0 + 1.5 * math.sin(t * 4.0), 0.0, 0.0), f)
        _kr(arm, "spine3", (3.0, 0.0, 0.0), f)
        _kr(arm, "tail", (0.0, 0.0, 12.0 * math.sin(t)), f)
        _kr(arm, "tail2", (0.0, 0.0, 8.0 * math.sin(t + 0.4)), f)
        _kr(arm, "earL", (4.0 * math.sin(t * 2.0), 0.0, -6.0), f)
        _kr(arm, "earR", (3.0 * math.sin(t * 2.0 + 1.0), 0.0, 6.0), f)
        _kl(arm, "root", (0.0, -0.015, 0.0), f)
    _finish_clip(arm, "Graze")


def clip_attack(arm, kind: str) -> None:
    """Атака вида: олень — рогами, волк — укус с челюстью, медведь — лапой, кабан — клыками."""
    _clear_anim(arm)
    if kind == "deer":
        keys = [
            (1, {"neck": (4.0, 0.0, 0.0)}),
            (7, {"neck": (-16.0, 0.0, 0.0), "head": (-8.0, 0.0, 0.0), "spine1": (6.0, 0.0, 0.0),
                 "spine2": (4.0, 0.0, 0.0)},),
            (12, {"neck": (50.0, 0.0, 0.0), "head": (16.0, 0.0, 0.0),
                  "spine1": (-8.0, 0.0, 0.0), "spine2": (-6.0, 0.0, 0.0),
                  "spine3": (-4.0, 0.0, 0.0)},),
            (16, {"neck": (44.0, 0.0, 0.0), "head": (12.0, 0.0, 0.0),
                  "spine1": (-5.0, 0.0, 0.0)},),
            (26, {"neck": (0.0, 0.0, 0.0), "head": (0.0, 0.0, 0.0),
                  "spine1": (0.0, 0.0, 0.0), "spine2": (0.0, 0.0, 0.0),
                  "spine3": (0.0, 0.0, 0.0)},),
        ]
        locs = {1: (0.0, 0.0, 0.0), 7: (0.0, -0.02, 0.0), 12: (0.0, 0.10, 0.0),
                16: (0.0, 0.08, 0.0), 26: (0.0, 0.0, 0.0)}
    elif kind == "wolf":
        keys = [
            (1, {"neck": (6.0, 0.0, 0.0), "head": (-4.0, 0.0, 0.0), "jaw": (4.0, 0.0, 0.0)}),
            (8, {"neck": (16.0, 0.0, 0.0), "head": (-12.0, 0.0, 0.0), "jaw": (8.0, 0.0, 0.0),
                 "spine2": (4.0, 0.0, 0.0)}),
            (13, {"neck": (44.0, 0.0, 0.0), "head": (20.0, 0.0, 0.0), "jaw": (32.0, 0.0, 0.0),
                  "spine2": (-6.0, 0.0, 0.0), "legFL_u": (-18.0, 0.0, 0.0),
                  "legFL_l": (-14.0, 0.0, 0.0)}),
            (17, {"neck": (36.0, 0.0, 0.0), "head": (10.0, 0.0, 0.0), "jaw": (14.0, 0.0, 0.0),
                  "legFL_u": (-6.0, 0.0, 0.0), "legFL_l": (0.0, 0.0, 0.0)}),
            (26, {"neck": (0.0, 0.0, 0.0), "head": (0.0, 0.0, 0.0), "jaw": (0.0, 0.0, 0.0),
                  "spine2": (0.0, 0.0, 0.0), "legFL_u": (0.0, 0.0, 0.0),
                  "legFL_l": (0.0, 0.0, 0.0)},),
        ]
        locs = {1: (0.0, 0.0, 0.0), 8: (0.0, -0.02, 0.0), 13: (0.0, 0.08, 0.0),
                17: (0.0, 0.06, 0.0), 26: (0.0, 0.0, 0.0)}
    elif kind == "bear":
        keys = [
            (1, {"legFL_u": (0.0, 0.0, 0.0), "spine2": (0.0, 0.0, 0.0), "jaw": (4.0, 0.0, 0.0)}),
            (8, {"legFL_u": (-72.0, 0.0, -26.0), "legFL_l": (-58.0, 0.0, 0.0),
                 "legFL_c": (20.0, 0.0, 0.0), "spine2": (-7.0, 0.0, -8.0),
                 "spine3": (-5.0, 0.0, -5.0), "neck": (-8.0, 0.0, 6.0),
                 "jaw": (14.0, 0.0, 0.0)},),
            (13, {"legFL_u": (54.0, 0.0, 30.0), "legFL_l": (-16.0, 0.0, 0.0),
                  "legFL_c": (4.0, 0.0, 0.0), "spine2": (10.0, 0.0, 10.0),
                  "spine3": (7.0, 0.0, 6.0), "neck": (14.0, 0.0, -8.0),
                  "jaw": (36.0, 0.0, 0.0)},),
            (17, {"legFL_u": (36.0, 0.0, 16.0), "legFL_l": (-10.0, 0.0, 0.0),
                  "jaw": (20.0, 0.0, 0.0), "spine2": (4.0, 0.0, 4.0)},),
            (26, {"legFL_u": (0.0, 0.0, 0.0), "legFL_l": (0.0, 0.0, 0.0),
                  "legFL_c": (0.0, 0.0, 0.0), "spine2": (0.0, 0.0, 0.0),
                  "spine3": (0.0, 0.0, 0.0), "neck": (0.0, 0.0, 0.0),
                  "jaw": (0.0, 0.0, 0.0)},),
        ]
        locs = {1: (0.0, 0.0, 0.0), 8: (0.0, -0.03, 0.0), 13: (0.0, 0.09, 0.0),
                17: (0.0, 0.07, 0.0), 26: (0.0, 0.0, 0.0)}
    else:  # boar — тык клыками
        keys = [
            (1, {"neck": (20.0, 0.0, 0.0), "head": (6.0, 0.0, 0.0)}),
            (7, {"neck": (8.0, 0.0, 0.0), "head": (0.0, 0.0, 0.0),
                 "spine1": (6.0, 0.0, 0.0), "jaw": (6.0, 0.0, 0.0)}),
            (12, {"neck": (46.0, 0.0, 0.0), "head": (18.0, 0.0, 0.0),
                  "spine1": (-6.0, 0.0, 0.0), "spine2": (-5.0, 0.0, 0.0),
                  "spine3": (-4.0, 0.0, 0.0), "jaw": (18.0, 0.0, 0.0)},),
            (16, {"neck": (40.0, 0.0, 0.0), "head": (14.0, 0.0, 0.0), "jaw": (10.0, 0.0, 0.0)}),
            (26, {"neck": (0.0, 0.0, 0.0), "head": (0.0, 0.0, 0.0),
                  "spine1": (0.0, 0.0, 0.0), "spine2": (0.0, 0.0, 0.0),
                  "spine3": (0.0, 0.0, 0.0), "jaw": (0.0, 0.0, 0.0)},),
        ]
        locs = {1: (0.0, 0.0, 0.0), 7: (0.0, -0.04, 0.0), 12: (0.0, 0.12, 0.0),
                16: (0.0, 0.10, 0.0), 26: (0.0, 0.0, 0.0)}
    for frame, rots in keys:
        _reset_extra(arm, frame)
        for bname, rot in rots.items():
            _kr(arm, bname, rot, frame)
        _kl(arm, "root", locs.get(frame, (0.0, 0.0, 0.0)), frame)
        _kr(arm, "tail", (0.0, 0.0, -14.0 if kind != "bear" else -8.0), frame)
        _kr(arm, "tail2", (0.0, 0.0, -9.0), frame)
    _finish_clip(arm, "Attack")


def clip_rear(arm) -> None:
    """Медведь встаёт на дыбы: крен корня вокруг мировой оси X, передние лапы подобраны, рык — 44 кадра."""
    _clear_anim(arm)
    roll = {1: 0.0, 14: 58.0, 20: 55.0, 26: 64.0, 34: 52.0, 44: 0.0}
    locs = {1: (0.0, 0.0, 0.0), 14: (0.0, -0.05, 0.04), 20: (0.0, -0.05, 0.04),
            26: (0.0, -0.06, 0.05), 34: (0.0, -0.05, 0.03), 44: (0.0, 0.0, 0.0)}
    poses = {
        1: {},
        14: {"legFL_u": (-70.0, 0.0, -16.0), "legFL_l": (-76.0, 0.0, 0.0),
             "legFL_c": (30.0, 0.0, 0.0), "legFR_u": (-70.0, 0.0, 16.0),
             "legFR_l": (-76.0, 0.0, 0.0), "legFR_c": (30.0, 0.0, 0.0),
             "legBL_u": (24.0, 0.0, 0.0), "legBL_l": (-16.0, 0.0, 0.0),
             "legBR_u": (24.0, 0.0, 0.0), "legBR_l": (-16.0, 0.0, 0.0),
             "neck": (-14.0, 0.0, 0.0), "head": (-8.0, 0.0, 0.0)},
        20: {"legFL_u": (-66.0, 0.0, -14.0), "legFL_l": (-72.0, 0.0, 0.0),
             "legFL_c": (28.0, 0.0, 0.0), "legFR_u": (-66.0, 0.0, 14.0),
             "legFR_l": (-72.0, 0.0, 0.0), "legFR_c": (28.0, 0.0, 0.0),
             "legBL_u": (22.0, 0.0, 0.0), "legBL_l": (-14.0, 0.0, 0.0),
             "legBR_u": (22.0, 0.0, 0.0), "legBR_l": (-14.0, 0.0, 0.0),
             "neck": (-20.0, 0.0, 0.0), "head": (-10.0, 0.0, 0.0), "jaw": (42.0, 0.0, 0.0)},
        26: {"legFL_u": (-72.0, 0.0, -18.0), "legFL_l": (-78.0, 0.0, 0.0),
             "legFL_c": (32.0, 0.0, 0.0), "legFR_u": (-72.0, 0.0, 18.0),
             "legFR_l": (-78.0, 0.0, 0.0), "legFR_c": (32.0, 0.0, 0.0),
             "legBL_u": (26.0, 0.0, 0.0), "legBL_l": (-18.0, 0.0, 0.0),
             "legBR_u": (26.0, 0.0, 0.0), "legBR_l": (-18.0, 0.0, 0.0),
             "neck": (-16.0, 0.0, 4.0), "head": (-6.0, 0.0, 4.0), "jaw": (30.0, 0.0, 0.0)},
        34: {"legFL_u": (-64.0, 0.0, -14.0), "legFL_l": (-70.0, 0.0, 0.0),
             "legFL_c": (26.0, 0.0, 0.0), "legFR_u": (-64.0, 0.0, 14.0),
             "legFR_l": (-70.0, 0.0, 0.0), "legFR_c": (26.0, 0.0, 0.0),
             "legBL_u": (20.0, 0.0, 0.0), "legBL_l": (-12.0, 0.0, 0.0),
             "legBR_u": (20.0, 0.0, 0.0), "legBR_l": (-12.0, 0.0, 0.0),
             "neck": (-12.0, 0.0, 0.0), "head": (-4.0, 0.0, 0.0), "jaw": (14.0, 0.0, 0.0)},
        44: {},
    }
    for frame in (1, 14, 20, 26, 34, 44):
        _kq_roll(arm, "root", (1.0, 0.0, 0.0), roll[frame], frame)
        _kl(arm, "root", locs[frame], frame)
        rots = poses[frame]
        if not rots:
            for bname in ("spine1", "spine2", "spine3", "neck", "neck2", "neck3", "head",
                          "jaw", "earL", "earR", "tail", "tail2", "tail3",
                          "legFL_u", "legFL_l", "legFL_c", "legFL_f",
                          "legFR_u", "legFR_l", "legFR_c", "legFR_f",
                          "legBL_u", "legBL_l", "legBL_c", "legBL_f",
                          "legBR_u", "legBR_l", "legBR_c", "legBR_f"):
                _kr(arm, bname, (0.0, 0.0, 0.0), frame)
        else:
            _reset_extra(arm, frame)
        for bname, rot in rots.items():
            _kr(arm, bname, rot, frame)
    _finish_clip(arm, "Rear")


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
            for bname in ("spine1", "spine2", "spine3", "neck", "neck2", "neck3", "head",
                          "tail", "tail2", "tail3",
                          "legFL_u", "legFL_l", "legFL_c", "legFL_f", "legFR_u", "legFR_l",
                          "legFR_c", "legFR_f", "legBL_u", "legBL_l", "legBL_c", "legBL_f",
                          "legBR_u", "legBR_l", "legBR_c", "legBR_f"):
                _kr(arm, bname, (0.0, 0.0, 0.0), frame)
                _kl(arm, bname, (0.0, 0.0, 0.0), frame)
        else:
            _reset_extra(arm, frame)
        # мёртвая челюсть и повисшие уши
        _kr(arm, "jaw", (14.0, 0.0, 0.0), frame)
        _kr(arm, "earL", (30.0, 0.0, 16.0), frame)
        _kr(arm, "earR", (30.0, 0.0, -16.0), frame)
    _finish_clip(arm, "Death")


# ================================================================= сборка
KINDS: dict = {
    "deer": (deer_bones(), build_deer_mesh),
    "boar": (boar_bones(), build_boar_mesh),
    "wolf": (wolf_bones(), build_wolf_mesh),
    "bear": (bear_bones(), build_bear_mesh),
}


def gen_animal(kind: str) -> str:
    clean_scene()
    bone_specs, builder = KINDS[kind]
    mesh_ob = builder()
    # полигональный бюджет 12000-20000 без потери деталей
    total = len(mesh_ob.data.polygons)
    if total < 12000:
        sub = mesh_ob.modifiers.new("Micro", "SUBSURF")
        sub.levels = 1
        sub.render_levels = 1
        apply_modifiers(mesh_ob)
    if len(mesh_ob.data.polygons) > 20000:
        fit_polys(mesh_ob, 19400)
    print("POLYS", kind, len(mesh_ob.data.polygons), flush=True)
    if kind == "deer":
        paint_deer_fur(mesh_ob)
    arm = make_armature("%s_armature" % kind, bone_specs)
    auto_skin(mesh_ob, arm)
    smart_uv(mesh_ob, angle_deg=64.0, margin=0.08)
    bake_pbr(mesh_ob, MODELS_DIR, tex_size=2048, prefix=kind,
             passes=("COLOR", "NORMAL", "ROUGHNESS", "AO"))
    print("BAKED", kind, flush=True)
    clip_idle(arm)
    clip_sniff(arm)
    if kind == "deer":
        _clip_gait(arm, "Walk", 25, amp_up=26.0, amp_knee=34.0, amp_spine=4.0,
                   bob=0.02, amp_tail=10.0, phases=WALK_PHASES)
        _clip_gait(arm, "Trot", 23, amp_up=30.0, amp_knee=38.0, amp_spine=5.0,
                   bob=0.025, amp_tail=12.0, phases=TROT_PHASES)
        _clip_gait(arm, "Run", 15, amp_up=52.0, amp_knee=68.0, amp_spine=10.0,
                   bob=0.06, amp_tail=18.0, phases=GALLOP_PHASES, mode="flight")
    elif kind == "boar":
        _clip_gait(arm, "Walk", 25, amp_up=24.0, amp_knee=32.0, amp_spine=3.5,
                   bob=0.018, amp_tail=8.0, phases=WALK_PHASES)
        _clip_gait(arm, "Trot", 23, amp_up=28.0, amp_knee=36.0, amp_spine=4.5,
                   bob=0.022, amp_tail=10.0, phases=TROT_PHASES)
        _clip_gait(arm, "Run", 17, amp_up=44.0, amp_knee=58.0, amp_spine=7.0,
                   bob=0.05, amp_tail=12.0, phases=GALLOP_PHASES, mode="flight")
    elif kind == "wolf":
        _clip_gait(arm, "Walk", 25, amp_up=26.0, amp_knee=34.0, amp_spine=4.0,
                   bob=0.02, amp_tail=10.0, phases=WALK_PHASES)
        _clip_gait(arm, "Trot", 23, amp_up=30.0, amp_knee=38.0, amp_spine=5.0,
                   bob=0.025, amp_tail=12.0, phases=TROT_PHASES)
        _clip_gait(arm, "Run", 13, amp_up=56.0, amp_knee=74.0, amp_spine=11.0,
                   bob=0.07, amp_tail=16.0, phases=GALLOP_PHASES, mode="flight")
    else:  # bear
        _clip_gait(arm, "Walk", 29, amp_up=30.0, amp_knee=40.0, amp_spine=5.0,
                   bob=0.03, amp_tail=8.0, phases=WALK_PHASES)
        _clip_gait(arm, "Trot", 29, amp_up=32.0, amp_knee=42.0, amp_spine=5.5,
                   bob=0.03, amp_tail=8.0, phases=TROT_PHASES)
        _clip_gait(arm, "Run", 17, amp_up=54.0, amp_knee=66.0, amp_spine=10.0,
                   bob=0.075, amp_tail=12.0, phases=GALLOP_PHASES, mode="flight")
    clip_graze(arm)
    clip_attack(arm, kind)
    if kind == "bear":
        clip_rear(arm)
    clip_death(arm)
    path = os.path.join(MODELS_DIR, "%s.glb" % kind)
    export_glb([mesh_ob, arm], path, animations=True)
    return path


def main() -> None:
    only = sys.argv[1:] if len(sys.argv) > 1 else ["deer", "boar", "wolf", "bear"]
    for kind in only:
        p = gen_animal(kind)
        print("OK", p, os.path.getsize(p), flush=True)


if __name__ == "__main__":
    main()
