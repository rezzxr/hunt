#!/usr/bin/env python3
"""Флора и камни: SKIN+SUBSURF стволы/корни/ветви + кластеры крон с DISPLACE → pine/birch/bush/rock."""
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy
import bmesh
from mathutils import Matrix, Vector

from bg_common import (MODELS_DIR, add_sphere, apply_modifiers, assign_material, bake_color,
                       clean_scene, export_glb, join_objects, new_object, proc_material,
                       shade_smooth, smart_uv)


def _skin_graph(name: str, nodes: list, edges: list, mat, subsurf: int = 1) -> bpy.types.Object:
    """Ветвящийся ствол/корень: bmesh-граф → SKIN (радиусы) → SUBSURF → smooth."""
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
    for idx, pair in enumerate(nodes):
        sv = skin.data[idx]
        sv.radius = (pair[1][0], pair[1][1])
        sv.use_root = (idx == 0)
    sub = ob.modifiers.new("Subsurf", "SUBSURF")
    sub.levels = subsurf
    sub.render_levels = subsurf
    apply_modifiers(ob)
    shade_smooth(ob)
    assign_material(ob, mat)
    return ob


def _blob(name: str, center, size, yaw: float, tilt: float, mat, seed: int,
          strength: float = 0.16) -> bpy.types.Object:
    """Объёмный кластер ветвей: вытянутый эллипсоид + рельеф DISPLACE."""
    bm = bmesh.new()
    add_sphere(bm, (0.0, 0.0, 0.0), (1.0, 1.0, 1.0), segments=10, rings=7)
    ob = new_object(name, bm)
    xf = (Matrix.Translation(Vector(center))
          @ Matrix.Rotation(yaw, 4, "Z")
          @ Matrix.Rotation(tilt, 4, "Y")
          @ Matrix.Diagonal(Vector((size[0], size[1], size[2], 1.0))))
    for v in ob.data.vertices:
        v.co = xf @ v.co
    tex = bpy.data.textures.new(f"{name}_tex{seed}", "CLOUDS")
    tex.noise_scale = 0.33
    mod = ob.modifiers.new("displace", "DISPLACE")
    mod.texture = tex
    mod.strength = strength
    mod.texture_coords = "LOCAL"
    apply_modifiers(ob)
    shade_smooth(ob)
    assign_material(ob, mat)
    return ob


def gen_pine() -> str:
    clean_scene()
    rnd = random.Random(11)
    bark = proc_material("pine_bark", (0.30, 0.18, 0.09), (0.15, 0.09, 0.04), rough=0.9, noise_scale=8.0)
    needles = proc_material("pine_needles", (0.03, 0.075, 0.035), (0.145, 0.15, 0.055),
                            rough=0.78, noise_scale=10.0)
    nodes: list = []
    edges: list = []

    def add(co, r) -> int:
        nodes.append((co, r))
        return len(nodes) - 1

    tr = [add((0.0, 0.0, -0.07), (0.165, 0.165)),
          add((0.0, 0.0, 0.6), (0.14, 0.14)),
          add((0.0, 0.0, 1.3), (0.11, 0.11)),
          add((0.0, 0.0, 2.1), (0.08, 0.08)),
          add((0.0, 0.0, 2.9), (0.05, 0.05)),
          add((0.0, 0.0, 3.6), (0.02, 0.02))]
    edges += [(tr[i], tr[i + 1]) for i in range(5)]
    for k in range(6):
        a = k * (math.pi / 3.0) + 0.3
        r1 = add((math.cos(a) * 0.26, math.sin(a) * 0.26, -0.11), (0.055, 0.05))
        r2 = add((math.cos(a) * 0.5, math.sin(a) * 0.5, -0.15), (0.022, 0.02))
        edges += [(tr[0], r1), (r1, r2)]
    for base, tip in (
            ((0.42, 0.18, 1.72), (0.72, 0.30, 1.98)),
            ((-0.38, -0.20, 2.50), (-0.65, -0.34, 2.72)),
            ((0.30, -0.32, 2.45), (0.55, -0.55, 2.62)),
            ((-0.25, 0.20, 3.12), (-0.42, 0.34, 3.28))):
        b = add(base, (0.032, 0.03))
        t = add(tip, (0.013, 0.012))
        near = tr[min(range(5), key=lambda i: abs((0.6, 1.3, 2.1, 2.9, 3.6)[i] - base[2]))]
        edges += [(near, b), (b, t)]
    trunk = _skin_graph("pine_trunk", nodes, edges, bark, subsurf=1)
    parts = [trunk]
    tiers = [(1.1, 1.35, 6), (1.75, 1.1, 5), (2.4, 0.85, 5), (2.95, 0.55, 4)]
    idx = 0
    for z, reach, cnt in tiers:
        for k in range(cnt):
            ang = 2.0 * math.pi * k / cnt + rnd.uniform(-0.25, 0.25)
            rr = reach * 0.5 * rnd.uniform(0.8, 1.1)
            c = (math.cos(ang) * rr, math.sin(ang) * rr, z + rnd.uniform(-0.07, 0.07))
            length = reach * 0.62 * rnd.uniform(0.85, 1.15)
            parts.append(_blob(f"pine_tier{idx}", c, (length, 0.19, 0.15), ang,
                               math.radians(14.0), needles, idx))
            idx += 1
    parts.append(_blob("pine_tip", (0.0, 0.0, 3.5), (0.24, 0.24, 0.4), 0.0, 0.0, needles, 99))
    tree = join_objects(parts, "pine_tree")
    smart_uv(tree)
    bake_color(tree, MODELS_DIR, tex_size=256, prefix="pine_tree")
    path = os.path.join(MODELS_DIR, "pine_tree.glb")
    export_glb([tree], path)
    return path


def gen_birch() -> str:
    clean_scene()
    rnd = random.Random(23)
    bark = proc_material("birch_bark", (0.90, 0.89, 0.84), (0.12, 0.11, 0.09), rough=0.8,
                         noise_scale=6.0, const_ramp=True)
    leaf = proc_material("birch_leaf", (0.30, 0.32, 0.075), (0.68, 0.47, 0.10),
                         rough=0.72, noise_scale=9.0)
    nodes: list = []
    edges: list = []

    def add(co, r) -> int:
        nodes.append((co, r))
        return len(nodes) - 1

    tr = [add((0.0, 0.0, -0.06), (0.135, 0.135)),
          add((0.0, 0.0, 1.0), (0.105, 0.105)),
          add((0.0, 0.0, 2.0), (0.075, 0.075)),
          add((0.0, 0.0, 2.9), (0.045, 0.045)),
          add((0.0, 0.0, 3.5), (0.018, 0.018))]
    edges += [(tr[i], tr[i + 1]) for i in range(4)]
    for k in range(5):
        a = k * (2.0 * math.pi / 5.0) + 0.8
        r1 = add((math.cos(a) * 0.22, math.sin(a) * 0.22, -0.10), (0.048, 0.045))
        r2 = add((math.cos(a) * 0.42, math.sin(a) * 0.42, -0.14), (0.018, 0.017))
        edges += [(tr[0], r1), (r1, r2)]
    branch_pairs = (
        ((0.50, 0.25, 1.45), (0.80, 0.40, 1.70), 1),
        ((-0.45, -0.30, 1.50), (-0.72, -0.48, 1.75), 1),
        ((0.35, -0.40, 2.40), (0.60, -0.62, 2.62), 2),
        ((-0.40, 0.35, 2.45), (-0.66, 0.55, 2.70), 2),
        ((0.30, 0.30, 3.15), (0.50, 0.50, 3.32), 3),
    )
    for base, tip, tr_idx in branch_pairs:
        b = add(base, (0.035, 0.032))
        t = add(tip, (0.013, 0.012))
        edges += [(tr[tr_idx], b), (b, t)]
    trunk = _skin_graph("birch_trunk", nodes, edges, bark, subsurf=1)
    parts = [trunk]
    clusters = [((0.0, 0.0, 3.0), 0.95, 6, 0.75),
                ((-0.5, 0.3, 2.6), 0.5, 4, 0.5),
                ((0.45, -0.35, 2.65), 0.5, 4, 0.5)]
    idx = 0
    for center, reach, cnt, sz in clusters:
        for k in range(cnt):
            ang = 2.0 * math.pi * k / cnt + rnd.uniform(-0.3, 0.3)
            rr = reach * rnd.uniform(0.25, 0.75)
            c = (center[0] + math.cos(ang) * rr,
                 center[1] + math.sin(ang) * rr,
                 center[2] + rnd.uniform(-0.18, 0.18))
            parts.append(_blob(f"birch_leaf{idx}", c,
                               (sz * rnd.uniform(0.8, 1.2), 0.24, 0.19), ang,
                               math.radians(10.0), leaf, idx + 3))
            idx += 1
    tree = join_objects(parts, "birch_tree")
    smart_uv(tree)
    bake_color(tree, MODELS_DIR, tex_size=256, prefix="birch_tree")
    path = os.path.join(MODELS_DIR, "birch_tree.glb")
    export_glb([tree], path)
    return path


def gen_bush() -> str:
    clean_scene()
    rnd = random.Random(37)
    leaf = proc_material("bush_leaf", (0.05, 0.115, 0.04), (0.135, 0.165, 0.055),
                         rough=0.8, noise_scale=10.0)
    berry = proc_material("bush_berry", (0.55, 0.05, 0.04), (0.75, 0.12, 0.08),
                          rough=0.4, noise_scale=14.0)
    parts = []
    blobs = [((0.0, 0.0, 0.34), (0.5, 0.46, 0.36)),
             ((0.3, 0.16, 0.26), (0.34, 0.3, 0.26)),
             ((-0.28, -0.18, 0.28), (0.32, 0.3, 0.28)),
             ((0.05, -0.3, 0.3), (0.3, 0.26, 0.25)),
             ((0.18, 0.3, 0.24), (0.26, 0.24, 0.2)),
             ((-0.15, 0.28, 0.3), (0.24, 0.22, 0.2))]
    for idx, (center, size) in enumerate(blobs):
        parts.append(_blob(f"bush_blob{idx}", center, size,
                           rnd.uniform(0.0, 6.28), rnd.uniform(-0.15, 0.15), leaf, idx + 7))
    for idx in range(9):
        ang = rnd.uniform(0.0, 2.0 * math.pi)
        r = rnd.uniform(0.2, 0.48)
        z = rnd.uniform(0.3, 0.62)
        bm = bmesh.new()
        add_sphere(bm, (math.cos(ang) * r, math.sin(ang) * r, z), (0.035, 0.035, 0.035),
                   segments=10, rings=6)
        b = new_object(f"bush_berry{idx}", bm)
        shade_smooth(b)
        assign_material(b, berry)
        parts.append(b)
    bush = join_objects(parts, "bush")
    smart_uv(bush)
    bake_color(bush, MODELS_DIR, tex_size=192, prefix="bush")
    path = os.path.join(MODELS_DIR, "bush.glb")
    export_glb([bush], path)
    return path


def gen_rock() -> str:
    clean_scene()
    rnd = random.Random(53)
    stone = proc_material("rock_stone", (0.34, 0.33, 0.31), (0.5, 0.47, 0.42), rough=0.92, noise_scale=5.5)
    bm = bmesh.new()
    add_sphere(bm, (0.0, 0.0, 0.32), (0.62, 0.55, 0.42), segments=22, rings=14)
    rock = new_object("rock", bm)
    tex = bpy.data.textures.new("rock_clouds", "CLOUDS")
    tex.noise_scale = 0.75
    mod = rock.modifiers.new("displace", "DISPLACE")
    mod.texture = tex
    mod.strength = 0.34
    mod.texture_coords = "LOCAL"
    apply_modifiers(rock)
    min_z: float = -0.12
    for v in rock.data.vertices:
        if v.co.z < min_z:
            v.co.z = min_z
    rock.rotation_euler = (0.0, 0.0, rnd.uniform(0.0, 6.28))
    shade_smooth(rock)
    assign_material(rock, stone)
    smart_uv(rock)
    bake_color(rock, MODELS_DIR, tex_size=256, prefix="rock")
    path = os.path.join(MODELS_DIR, "rock.glb")
    export_glb([rock], path)
    return path


def main() -> None:
    for fn in (gen_pine, gen_birch, gen_bush, gen_rock):
        p = fn()
        print("OK", p, os.path.getsize(p))


if __name__ == "__main__":
    main()
