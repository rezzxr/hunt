#!/usr/bin/env python3
"""Флора и камни: pine_tree.glb, birch_tree.glb, bush.glb, rock.glb."""
import math
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy
import bmesh
from mathutils import Vector

from bg_common import (MODELS_DIR, add_box, add_cone, add_cylinder, add_sphere, apply_modifiers,
                       assign_material, bake_color, clean_scene, export_glb, join_objects,
                       new_object, proc_material, shade_auto, shade_smooth, smart_uv)


def _displace(ob, scale: float, strength: float, seed: int) -> None:
    sub = ob.modifiers.new("subsurf", "SUBSURF")
    sub.levels = 1
    sub.render_levels = 1
    tex = bpy.data.textures.new(f"{ob.name}_tex{seed}", "CLOUDS")
    tex.noise_scale = scale
    mod = ob.modifiers.new("displace", "DISPLACE")
    mod.texture = tex
    mod.strength = strength
    mod.texture_coords = "LOCAL"


def gen_pine() -> str:
    clean_scene()
    rnd = random.Random(11)
    bark = proc_material("pine_bark", (0.30, 0.18, 0.09), (0.15, 0.09, 0.04), rough=0.9, noise_scale=8.0)
    needles = proc_material("pine_needles", (0.04, 0.15, 0.06), (0.10, 0.27, 0.12), rough=0.78, noise_scale=11.0)
    parts = []
    bm = bmesh.new()
    add_cylinder(bm, (0.0, 0.0, -0.05), (0.0, 0.0, 3.5), 0.17, 0.045, segs=14)
    trunk = new_object("pine_trunk", bm)
    shade_auto(trunk)
    assign_material(trunk, bark)
    parts.append(trunk)
    layers = [(1.05, 1.5, 1.3), (1.7, 1.2, 1.2), (2.3, 0.9, 1.1), (2.85, 0.58, 1.0)]
    for idx, (z, radius, depth) in enumerate(layers):
        bm = bmesh.new()
        ox: float = rnd.uniform(-0.05, 0.05)
        oy: float = rnd.uniform(-0.05, 0.05)
        add_cone(bm, (ox, oy, z), (ox * 1.6, oy * 1.6, z + depth), radius, segs=18)
        layer = new_object(f"pine_layer{idx}", bm)
        _displace(layer, 0.5, 0.17, idx)
        apply_modifiers(layer)
        shade_smooth(layer)
        assign_material(layer, needles)
        parts.append(layer)
    bm = bmesh.new()
    add_cone(bm, (0.0, 0.0, 3.3), (0.0, 0.0, 4.0), 0.28, segs=12)
    top = new_object("pine_top", bm)
    _displace(top, 0.4, 0.1, 9)
    apply_modifiers(top)
    shade_smooth(top)
    assign_material(top, needles)
    parts.append(top)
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
    leaf = proc_material("birch_leaf", (0.24, 0.42, 0.10), (0.42, 0.62, 0.16), rough=0.72, noise_scale=9.0)
    parts = []
    bm = bmesh.new()
    add_cylinder(bm, (0.0, 0.0, -0.05), (0.0, 0.0, 3.3), 0.14, 0.06, segs=12)
    trunk = new_object("birch_trunk", bm)
    shade_auto(trunk)
    assign_material(trunk, bark)
    parts.append(trunk)
    for idx in range(5):
        z0: float = 1.4 + idx * 0.36
        ang: float = rnd.uniform(0.0, 2.0 * math.pi)
        reach: float = rnd.uniform(0.5, 0.95)
        tip = (math.cos(ang) * reach, math.sin(ang) * reach, z0 + rnd.uniform(0.3, 0.6))
        bm = bmesh.new()
        add_cylinder(bm, (0.0, 0.0, z0), tip, 0.045, 0.015, segs=8)
        branch = new_object(f"birch_branch{idx}", bm)
        shade_auto(branch)
        assign_material(branch, bark)
        parts.append(branch)
    canopy_spec = [((0.0, 0.0, 3.2), (1.05, 1.15, 0.85)),
                   ((0.55, -0.3, 2.85), (0.7, 0.75, 0.6)),
                   ((-0.5, 0.35, 2.9), (0.65, 0.7, 0.55))]
    for idx, (center, scale) in enumerate(canopy_spec):
        bm = bmesh.new()
        add_sphere(bm, center, scale, segments=18, rings=12)
        blob = new_object(f"birch_canopy{idx}", bm)
        _displace(blob, 0.45, 0.2, idx + 3)
        apply_modifiers(blob)
        shade_smooth(blob)
        assign_material(blob, leaf)
        parts.append(blob)
    tree = join_objects(parts, "birch_tree")
    smart_uv(tree)
    bake_color(tree, MODELS_DIR, tex_size=256, prefix="birch_tree")
    path = os.path.join(MODELS_DIR, "birch_tree.glb")
    export_glb([tree], path)
    return path


def gen_bush() -> str:
    clean_scene()
    rnd = random.Random(37)
    leaf = proc_material("bush_leaf", (0.07, 0.19, 0.07), (0.17, 0.34, 0.11), rough=0.8, noise_scale=10.0)
    berry = proc_material("bush_berry", (0.55, 0.05, 0.04), (0.75, 0.12, 0.08), rough=0.4, noise_scale=14.0)
    parts = []
    blobs = [((0.0, 0.0, 0.34), (0.5, 0.46, 0.36)),
             ((0.3, 0.16, 0.26), (0.34, 0.3, 0.26)),
             ((-0.28, -0.18, 0.28), (0.32, 0.3, 0.28)),
             ((0.05, -0.3, 0.3), (0.3, 0.26, 0.25))]
    for idx, (center, scale) in enumerate(blobs):
        bm = bmesh.new()
        add_sphere(bm, center, scale, segments=16, rings=10)
        blob = new_object(f"bush_blob{idx}", bm)
        _displace(blob, 0.3, 0.16, idx + 7)
        apply_modifiers(blob)
        shade_smooth(blob)
        assign_material(blob, leaf)
        parts.append(blob)
    for idx in range(9):
        ang: float = rnd.uniform(0.0, 2.0 * math.pi)
        r: float = rnd.uniform(0.2, 0.48)
        z: float = rnd.uniform(0.3, 0.62)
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
    shade_auto(rock, angle_deg=42.0)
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
