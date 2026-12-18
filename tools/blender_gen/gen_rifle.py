#!/usr/bin/env python3
"""Охотничья винтовка: rifle.glb (масштаб 1:1, дуло к +Y → Godot -Z)."""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy
import bmesh

from bg_common import (MODELS_DIR, add_box, add_cylinder, add_sphere, apply_modifiers,
                       assign_material, bake_pbr, clean_scene, export_glb, fit_polys,
                       join_objects, new_object, proc_material, shade_auto, smart_uv)


def _walnut_material() -> bpy.types.Material:
    """Лакированное ореховое ложе с продольным рисунком дерева."""
    mat = bpy.data.materials.new("rifle_wood")
    mat.use_nodes = True
    nt = mat.node_tree
    nodes = nt.nodes
    links = nt.links
    nodes.clear()
    out = nodes.new("ShaderNodeOutputMaterial")
    bsdf = nodes.new("ShaderNodeBsdfPrincipled")
    links.new(bsdf.outputs["BSDF"], out.inputs["Surface"])
    bsdf.inputs["Roughness"].default_value = 0.32
    texco = nodes.new("ShaderNodeTexCoord")
    wave = nodes.new("ShaderNodeTexWave")
    wave.wave_type = "BANDS"
    wave.bands_direction = "Y"
    wave.inputs["Scale"].default_value = 18.0
    wave.inputs["Distortion"].default_value = 6.5
    wave.inputs["Detail"].default_value = 3.0
    links.new(texco.outputs["Object"], wave.inputs["Vector"])
    ramp = nodes.new("ShaderNodeValToRGB")
    ramp.color_ramp.elements[0].color = (0.335, 0.185, 0.075, 1.0)
    ramp.color_ramp.elements[1].color = (0.175, 0.085, 0.035, 1.0)
    links.new(wave.outputs["Fac"], ramp.inputs["Fac"])
    links.new(ramp.outputs["Color"], bsdf.inputs["Base Color"])
    return mat


def main() -> None:
    clean_scene()
    steel = proc_material("rifle_steel", (0.36, 0.37, 0.39), (0.27, 0.28, 0.30), rough=0.25,
                          metal=0.85, noise_scale=13.0)
    steel_dark = proc_material("rifle_steel_dark", (0.10, 0.10, 0.11), (0.15, 0.15, 0.16),
                               rough=0.30, metal=0.85, noise_scale=10.0)
    wood = _walnut_material()
    rubber = proc_material("rifle_rubber", (0.045, 0.045, 0.05), None, rough=0.95)
    lens = proc_material("rifle_lens", (0.045, 0.13, 0.15), (0.10, 0.30, 0.32), rough=0.06,
                         metal=0.55, noise_scale=3.0)
    parts = []

    def box(center, size, rot=(0.0, 0.0, 0.0), mat=steel, name="part") -> None:
        bm = bmesh.new()
        add_box(bm, center, size, rot)
        ob = new_object(name, bm)
        shade_auto(ob)
        assign_material(ob, mat)
        parts.append(ob)

    def cyl(p0, p1, r0, r1=-1.0, segs=14, mat=steel, name="part") -> None:
        bm = bmesh.new()
        add_cylinder(bm, p0, p1, r0, r1, segs=segs)
        ob = new_object(name, bm)
        shade_auto(ob)
        assign_material(ob, mat)
        parts.append(ob)

    # ствольная коробка + планка
    box((0.0, 0.06, 0.0), (0.042, 0.42, 0.074), mat=steel, name="receiver")
    box((0.0, 0.05, 0.046), (0.03, 0.4, 0.014), mat=steel_dark, name="rail")
    # ствол и дульный тормоз
    cyl((0.0, 0.27, 0.004), (0.0, 0.56, 0.004), 0.015, segs=16, mat=steel_dark, name="barrel")
    cyl((0.0, 0.56, 0.004), (0.0, 0.62, 0.004), 0.023, segs=16, mat=steel, name="brake")
    cyl((0.0, 0.615, 0.004), (0.0, 0.625, 0.004), 0.012, segs=12, mat=steel_dark, name="bore")
    # прицельные приспособления: рамка целика, ramps мушки
    box((0.0, 0.5, 0.045), (0.008, 0.02, 0.05), mat=steel_dark, name="fsight")
    box((0.0, 0.47, 0.03), (0.014, 0.055, 0.018), mat=steel_dark, name="fsight_ramp")
    box((0.0, -0.1, 0.058), (0.02, 0.03, 0.026), mat=steel_dark, name="rsight")
    box((0.0, -0.1, 0.072), (0.026, 0.05, 0.012), mat=steel_dark, name="rsight_base")
    # казённик — чёткое расширение ствола у ствольной коробки
    cyl((0.0, 0.235, 0.004), (0.0, 0.27, 0.004), 0.02, 0.016, segs=16, mat=steel, name="chamber")
    # приклад: ложо, цевьё под стволом и comb — чёткая геометрия
    box((0.0, -0.31, -0.018), (0.036, 0.3, 0.088), rot=(math.radians(-5.0), 0.0, 0.0),
        mat=wood, name="stock")
    box((0.0, -0.27, 0.036), (0.034, 0.2, 0.032), rot=(math.radians(-5.0), 0.0, 0.0),
        mat=wood, name="comb")
    box((0.0, 0.3, -0.028), (0.036, 0.3, 0.052), mat=wood, name="forend")
    box((0.0, -0.47, -0.033), (0.04, 0.024, 0.115), rot=(math.radians(-5.0), 0.0, 0.0),
        mat=rubber, name="buttpad")
    # пистолетная рукоять, спусковая скоба, крючок
    box((0.0, -0.05, -0.088), (0.032, 0.055, 0.115), rot=(math.radians(20.0), 0.0, 0.0),
        mat=wood, name="grip")
    box((0.0, 0.01, -0.076), (0.012, 0.1, 0.007), mat=steel_dark, name="guard")
    box((0.0, 0.015, -0.058), (0.008, 0.013, 0.036), rot=(math.radians(-14.0), 0.0, 0.0),
        mat=steel, name="trigger")
    # магазин (два сегмента с наклоном)
    box((0.0, 0.08, -0.082), (0.03, 0.1, 0.1), rot=(math.radians(-6.0), 0.0, 0.0),
        mat=steel_dark, name="mag1")
    box((0.0, 0.1, -0.155), (0.03, 0.1, 0.075), rot=(math.radians(-14.0), 0.0, 0.0),
        mat=steel_dark, name="mag2")
    # затворная рукоять — отдельный узел (в Godot ездит при перезарядке)
    bolt_parts = []
    bm = bmesh.new()
    add_cylinder(bm, (0.024, -0.02, 0.012), (0.07, -0.035, -0.004), 0.008, segs=10)
    bolt_arm = new_object("bolt_arm", bm)
    shade_auto(bolt_arm)
    assign_material(bolt_arm, steel)
    bolt_parts.append(bolt_arm)
    bm = bmesh.new()
    add_sphere(bm, (0.078, -0.04, -0.007), (0.015, 0.015, 0.015), segments=12, rings=8)
    knob = new_object("bolt_knob", bm)
    shade_auto(knob)
    assign_material(knob, steel)
    bolt_parts.append(knob)
    # оптический прицел
    cyl((0.0, -0.07, 0.108), (0.0, 0.03, 0.108), 0.027, segs=16, mat=steel_dark, name="eyepiece")
    cyl((0.0, 0.03, 0.108), (0.0, 0.32, 0.108), 0.023, segs=16, mat=steel_dark, name="scope_tube")
    cyl((0.0, 0.32, 0.108), (0.0, 0.39, 0.108), 0.03, segs=16, mat=steel_dark, name="objective")
    cyl((0.0, 0.386, 0.108), (0.0, 0.394, 0.108), 0.026, segs=16, mat=lens, name="lens_front")
    cyl((0.0, -0.072, 0.108), (0.0, -0.064, 0.108), 0.023, segs=16, mat=lens, name="lens_rear")
    box((0.0, 0.04, 0.077), (0.02, 0.026, 0.056), mat=steel, name="ring1")
    box((0.0, 0.27, 0.077), (0.02, 0.026, 0.056), mat=steel, name="ring2")
    box((0.0, 0.15, 0.14), (0.016, 0.03, 0.03), mat=steel, name="turret_top")
    box((0.024, 0.15, 0.108), (0.03, 0.03, 0.016), mat=steel, name="turret_side")

    rifle = join_objects(parts, "rifle")
    # фаски по острым рёбрам — чёткий силуэт ложа, ствола и прицела
    bev = rifle.modifiers.new("Bevel", "BEVEL")
    bev.width = 0.0015
    bev.segments = 2
    bev.limit_method = "ANGLE"
    bev.angle_limit = math.radians(42.0)
    apply_modifiers(rifle)
    bolt = join_objects(bolt_parts, "rifle_bolt")
    brass = proc_material("rifle_brass", (0.83, 0.58, 0.24), (0.66, 0.44, 0.16), rough=0.3,
                          metal=1.0, noise_scale=9.0)
    bm = bmesh.new()
    add_cylinder(bm, (0.0, 0.0, 0.0), (0.0, 0.0, 0.009), 0.0068, 0.0068, segs=12)
    add_cylinder(bm, (0.0, 0.0, 0.006), (0.0, 0.0, 0.075), 0.0055, 0.0044, segs=12)
    casing = new_object("casing", bm)
    shade_auto(casing)
    assign_material(casing, brass)
    bolt.parent = rifle
    casing.parent = rifle
    # отдельные островные UV для узла затвора и гильзы + общий запек 2048
    smart_uv(bolt, angle_deg=60.0, margin=0.08)
    smart_uv(casing, angle_deg=60.0, margin=0.08)
    fit_polys(rifle, 14000)
    bake_pbr(rifle, MODELS_DIR, tex_size=2048, prefix="rifle")
    path = os.path.join(MODELS_DIR, "rifle.glb")
    export_glb([rifle, bolt, casing], path)
    print("OK", path, os.path.getsize(path))


if __name__ == "__main__":
    main()
