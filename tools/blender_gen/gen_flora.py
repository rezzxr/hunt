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

from bg_common import (MODELS_DIR, add_cone, add_sphere, apply_modifiers, assign_material,
                       bake_pbr, clean_scene, export_glb, fit_polys, join_objects, new_object,
                       proc_material, shade_auto, shade_smooth, smart_uv)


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


def _bark_displace(ob: bpy.types.Object, strength: float = 0.045) -> None:
    """Трещиноватая кора: DISPLACE по CLOUDS-шуму."""
    tex = bpy.data.textures.new(f"{ob.name}_bark", "CLOUDS")
    tex.noise_scale = 0.14
    tex.noise_depth = 3
    mod = ob.modifiers.new("bark", "DISPLACE")
    mod.texture = tex
    mod.strength = strength
    mod.texture_coords = "LOCAL"
    apply_modifiers(ob)


def gen_pine() -> str:
    """Ель: рельефный ствол с корой + многоярусные поникшие хвойные лапы (skin-граф) + иголки."""
    clean_scene()
    rnd = random.Random(11)
    bark = proc_material("pine_bark", (0.30, 0.18, 0.09), (0.15, 0.09, 0.04), rough=0.9, noise_scale=8.0)
    needles = proc_material("pine_needles", (0.03, 0.075, 0.035), (0.145, 0.15, 0.055),
                            rough=0.78, noise_scale=10.0)
    # --- ствол + корни (отдельный граф → DISPLACE-кора)
    tn: list = []
    te: list = []

    def add_t(co, r) -> int:
        tn.append((co, r))
        return len(tn) - 1

    tr = [add_t((0.0, 0.0, -0.07), (0.165, 0.165)),
          add_t((0.0, 0.0, 0.6), (0.14, 0.14)),
          add_t((0.0, 0.0, 1.3), (0.11, 0.11)),
          add_t((0.0, 0.0, 2.1), (0.08, 0.08)),
          add_t((0.0, 0.0, 2.9), (0.05, 0.05)),
          add_t((0.0, 0.0, 3.6), (0.02, 0.02))]
    te += [(tr[i], tr[i + 1]) for i in range(5)]
    for k in range(6):
        a = k * (math.pi / 3.0) + 0.3
        r1 = add_t((math.cos(a) * 0.26, math.sin(a) * 0.26, -0.11), (0.055, 0.05))
        r2 = add_t((math.cos(a) * 0.5, math.sin(a) * 0.5, -0.15), (0.022, 0.02))
        te += [(tr[0], r1), (r1, r2)]
    trunk = _skin_graph("pine_trunk", tn, te, bark, subsurf=1)
    _bark_displace(trunk, 0.045)
    parts = [trunk]

    # --- многоярусные поникшие лапы: единый граф лап (вниз-наружу), без бананов
    ln: list = []
    le: list = []
    tier_z = (1.02, 1.52, 2.02, 2.48, 2.92, 3.28)
    for ti, z in enumerate(tier_z):
        reach = 1.28 * (1.0 - ti * 0.13)
        cnt = 8 if ti < 4 else 6
        for k in range(cnt):
            ang = 2.0 * math.pi * k / cnt + ti * 0.42 + rnd.uniform(-0.16, 0.16)
            dx, dy = math.cos(ang), math.sin(ang)
            # узел у ствола → наружу → поник вниз (свой граф, без коллизии индексов)
            b = len(ln)
            ln.append(((dx * 0.08, dy * 0.08, z), (0.030, 0.028)))
            m = len(ln)
            ln.append(((dx * reach * 0.55, dy * reach * 0.55, z - 0.10), (0.019, 0.017)))
            t = len(ln)
            ln.append(((dx * reach * 1.02, dy * reach * 1.02, z - 0.34), (0.007, 0.006)))
            le += [(b, m), (m, t)]
            # иголки:3 вытянутых батона вдоль лапы
            for j in range(3):
                f = 0.35 + j * 0.3
                c = (dx * reach * f, dy * reach * f, z - 0.05 - f * 0.22 + rnd.uniform(-0.03, 0.03))
                parts.append(_blob(f"pine_needle{ti}_{k}_{j}", c,
                                   (0.30 - f * 0.1, 0.075, 0.05), ang,
                                   math.radians(12.0), needles, ti * 40 + k * 4 + j,
                                   strength=0.10))
    lap = _skin_graph("pine_branches", ln, le, bark, subsurf=1)
    parts.append(lap)
    parts.append(_blob("pine_tip", (0.0, 0.0, 3.52), (0.20, 0.20, 0.36), 0.0, 0.0, needles, 99))
    tree = join_objects(parts, "pine_tree")
    fit_polys(tree, 16000)
    bake_pbr(tree, MODELS_DIR, tex_size=2048, prefix="pine_tree")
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
    fit_polys(tree, 16000)
    bake_pbr(tree, MODELS_DIR, tex_size=2048, prefix="birch_tree")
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
    fit_polys(bush, 9000)
    bake_pbr(bush, MODELS_DIR, tex_size=2048, prefix="bush")
    path = os.path.join(MODELS_DIR, "bush.glb")
    export_glb([bush], path)
    return path


def _granite_material() -> bpy.types.Material:
    """Тёмно-серый гранит с трещинами и зелёным мхом сверху."""
    mat = bpy.data.materials.new("rock_stone")
    mat.use_nodes = True
    nt = mat.node_tree
    nodes = nt.nodes
    links = nt.links
    nodes.clear()
    out = nodes.new("ShaderNodeOutputMaterial")
    bsdf = nodes.new("ShaderNodeBsdfPrincipled")
    links.new(bsdf.outputs["BSDF"], out.inputs["Surface"])
    bsdf.inputs["Roughness"].default_value = 0.92
    texco = nodes.new("ShaderNodeTexCoord")
    # база: шум гранита
    noise = nodes.new("ShaderNodeTexNoise")
    noise.inputs["Scale"].default_value = 6.0
    noise.inputs["Detail"].default_value = 7.0
    links.new(texco.outputs["Object"], noise.inputs["Vector"])
    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = (0.135, 0.135, 0.14, 1.0)
    ramp.color_ramp.elements[1].color = (0.34, 0.33, 0.32, 1.0)
    links.new(noise.outputs["Fac"], ramp.inputs["Fac"])
    # трещины: Voronoi distance → тёмные линии
    vor = nodes.new("ShaderNodeTexVoronoi")
    vor.feature = "DISTANCE_TO_EDGE"
    vor.inputs["Scale"].default_value = 5.5
    links.new(texco.outputs["Object"], vor.inputs["Vector"])
    crack_ramp = nodes.new("ShaderNodeValToRGB")
    crack_ramp.color_ramp.elements[0].position = 0.0
    crack_ramp.color_ramp.elements[0].color = (0.28, 0.27, 0.26, 1.0)
    crack_ramp.color_ramp.elements[1].position = 0.06
    crack_ramp.color_ramp.elements[1].color = (1.0, 1.0, 1.0, 1.0)
    links.new(vor.outputs["Distance"], crack_ramp.inputs["Fac"])
    mul = nodes.new("ShaderNodeMix")
    mul.data_type = "RGBA"
    mul.blend_type = "MULTIPLY"
    mul.inputs["Factor"].default_value = 1.0
    links.new(ramp.outputs["Color"], mul.inputs["A"])
    links.new(crack_ramp.outputs["Color"], mul.inputs["B"])
    # мох сверху: Normal.z → маска
    geo = nodes.new("ShaderNodeNewGeometry")
    sep = nodes.new("ShaderNodeSeparateXYZ")
    links.new(geo.outputs["Normal"], sep.inputs["Vector"])
    moss_noise = nodes.new("ShaderNodeTexNoise")
    moss_noise.inputs["Scale"].default_value = 3.4
    links.new(texco.outputs["Object"], moss_noise.inputs["Vector"])
    mz = nodes.new("ShaderNodeMath")
    mz.operation = "MULTIPLY"
    links.new(sep.outputs["Z"], mz.inputs[0])
    links.new(moss_noise.outputs["Fac"], mz.inputs[1])
    moss_ramp = nodes.new("ShaderNodeValToRGB")
    moss_ramp.color_ramp.elements[0].position = 0.52
    moss_ramp.color_ramp.elements[0].color = (0.0, 0.0, 0.0, 1.0)
    moss_ramp.color_ramp.elements[1].position = 0.80
    moss_ramp.color_ramp.elements[1].color = (0.14, 0.24, 0.07, 1.0)
    links.new(mz.outputs["Value"], moss_ramp.inputs["Fac"])
    mixm = nodes.new("ShaderNodeMix")
    mixm.data_type = "RGBA"
    mixm.blend_type = "MIX"
    links.new(moss_ramp.outputs["Color"], mixm.inputs["Factor"])
    links.new(mul.outputs["Result"], mixm.inputs["A"])
    links.new(moss_ramp.outputs["Color"], mixm.inputs["B"])
    links.new(mixm.outputs["Result"], bsdf.inputs["Base Color"])
    return mat


def gen_rock() -> str:
    """Скала: VORONOI-рельеф → DECIMATE (острые грани) → BEVEL → тёмный гранит с мхом."""
    clean_scene()
    rnd = random.Random(53)
    stone = _granite_material()
    bm = bmesh.new()
    add_sphere(bm, (0.0, 0.0, 0.32), (0.62, 0.55, 0.42), segments=24, rings=16)
    rock = new_object("rock", bm)
    tex = bpy.data.textures.new("rock_voronoi", "VORONOI")
    tex.noise_scale = 0.55
    tex.noise_intensity = 1.0
    mod = rock.modifiers.new("voronoi", "DISPLACE")
    mod.texture = tex
    mod.strength = 0.42
    mod.texture_coords = "LOCAL"
    apply_modifiers(rock)
    # острые колотые грани
    dec = rock.modifiers.new("decimate", "DECIMATE")
    dec.ratio = 0.42
    apply_modifiers(rock)
    bev = rock.modifiers.new("bevel", "BEVEL")
    bev.width = 0.016
    bev.segments = 1
    bev.limit_method = "ANGLE"
    bev.angle_limit = math.radians(38.0)
    apply_modifiers(rock)
    min_z: float = -0.12
    for v in rock.data.vertices:
        if v.co.z < min_z:
            v.co.z = min_z
    rock.rotation_euler = (0.0, 0.0, rnd.uniform(0.0, 6.28))
    # плоские грани читаются лучше с shade_auto по углу
    shade_auto(rock, angle_deg=34.0)
    assign_material(rock, stone)
    fit_polys(rock, 7000)
    bake_pbr(rock, MODELS_DIR, tex_size=2048, prefix="rock")
    path = os.path.join(MODELS_DIR, "rock.glb")
    export_glb([rock], path)
    return path


def gen_fallen_log() -> str:
    """Поваленный мшистый ствол: изогнутый цилиндр + корни-ком + обломки ветвей + мховые подушечки."""
    clean_scene()
    rnd = random.Random(71)
    bark = proc_material("log_bark", (0.22, 0.14, 0.075), (0.10, 0.065, 0.035),
                         rough=0.93, noise_scale=7.0)
    moss = proc_material("log_moss", (0.045, 0.13, 0.035), (0.12, 0.20, 0.06),
                         rough=0.88, noise_scale=9.0)
    rot = bmesh.new()
    # изогнутый ствол вдоль X: три сегмента с плавным сужением
    p0 = (-1.55, 0.17, 0.02)
    p1 = (-0.2, 0.155, 0.14)
    p2 = (0.9, 0.13, 0.08)
    p3 = (1.62, 0.10, 0.05)
    segs = [(p0, p1, 0.175, 0.15), (p1, p2, 0.15, 0.115), (p2, p3, 0.115, 0.075)]
    for a0, b0, r0, r1 in segs:
        n0 = Vector(a0)
        n1 = Vector(b0)
        add_cone(rot, n0, n1, r0, segs=14)
        # конус не сужается до0 — второй конус-насадка для сужения
        add_cone(rot, n1, n1 + (n1 - n0).normalized() * 0.02, r1, segs=14)
    log = new_object("fallen_log", rot)
    # корни-ком на левом торце
    rbase = bmesh.new()
    add_sphere(rbase, (-1.6, 0.17, 0.02), (0.30, 0.34, 0.30), segments=14, rings=9)
    rootcl = new_object("log_rootball", rbase)
    parts_root = [rootcl]
    for k in range(5):
        ang = k * (math.pi * 2.0 / 5.0) + 0.4
        rb = bmesh.new()
        base = Vector((-1.62, 0.17 + math.sin(ang) * 0.22, math.cos(ang) * 0.20))
        tip = base + Vector((-0.42 - rnd.uniform(0.0, 0.2),
                             math.sin(ang) * 0.30, math.cos(ang) * 0.28))
        add_cone(rb, base, tip, 0.055, segs=8)
        parts_root.append(new_object(f"log_root{k}", rb))
    # обломки ветвей вверх
    branch_specs = [((0.35, 0.24, 0.10), 0.62, 0.9),
                    ((-0.7, 0.26, 0.12), -0.5, 0.75),
                    ((1.05, 0.18, 0.07), 0.35, 0.6)]
    for bi, (b0, lean, ln) in enumerate(branch_specs):
        bb = bmesh.new()
        base = Vector(b0)
        tip = base + Vector((lean * 0.5, ln, lean * 0.35))
        add_cone(bb, base, tip, 0.05, segs=8)
        parts_root.append(new_object(f"log_branch{bi}", bb))
    for o in parts_root:
        shade_smooth(o)
        assign_material(o, bark)
    shade_smooth(log)
    assign_material(log, bark)
    _bark_displace(log, 0.05)
    all_parts = [log] + parts_root
    # мховые подушечки поверх ствола
    for mi in range(7):
        mx = rnd.uniform(-1.3, 1.3)
        mz_top = 0.17 + 0.14 - abs(mx) * 0.03
        mb = bmesh.new()
        add_sphere(mb, (mx, rnd.uniform(-0.07, 0.07), mz_top),
                   (rnd.uniform(0.14, 0.26), rnd.uniform(0.10, 0.18), rnd.uniform(0.045, 0.075)),
                   segments=12, rings=7)
        mo = new_object(f"log_moss{mi}", mb)
        tex = bpy.data.textures.new(f"log_moss_tex{mi}", "CLOUDS")
        tex.noise_scale = 0.2
        mod = mo.modifiers.new("moss_dis", "DISPLACE")
        mod.texture = tex
        mod.strength = 0.08
        mod.texture_coords = "LOCAL"
        apply_modifiers(mo)
        shade_smooth(mo)
        assign_material(mo, moss)
        all_parts.append(mo)
    joined = join_objects(all_parts, "fallen_log")
    fit_polys(joined, 13000)
    bake_pbr(joined, MODELS_DIR, tex_size=2048, prefix="fallen_log")
    path = os.path.join(MODELS_DIR, "fallen_log.glb")
    export_glb([joined], path)
    return path


def main() -> None:
    for fn in (gen_pine, gen_birch, gen_bush, gen_rock, gen_fallen_log):
        p = fn()
        print("OK", p, os.path.getsize(p))


if __name__ == "__main__":
    main()
