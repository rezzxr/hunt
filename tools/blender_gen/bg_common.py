"""Общие хелперы генераторов bpy: сцена, примитивы, материалы, запекание, экспорт GLB.

Запуск: LD_LIBRARY_PATH=/home/user/.xstubs <venv>/bin/python tools/blender_gen/<gen>.py
"""
import math
import os
import random

import bpy
import bmesh
from mathutils import Matrix, Vector

REPO: str = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
MODELS_DIR: str = os.path.join(REPO, "assets", "models")


def clean_scene() -> None:
    """Пустая сцена + Cycles CPU + мир для запекания."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    for coll in (bpy.data.objects, bpy.data.meshes, bpy.data.materials, bpy.data.images,
                 bpy.data.actions, bpy.data.armatures, bpy.data.lights, bpy.data.worlds,
                 bpy.data.collections):
        for item in list(coll):
            coll.remove(item, do_unlink=True)
    scene: bpy.types.Scene = bpy.context.scene
    scene.render.engine = "CYCLES"
    scene.cycles.device = "CPU"
    scene.cycles.samples = 12
    scene.cycles.use_denoising = False
    scene.render.resolution_x = 64
    scene.render.resolution_y = 64
    scene.frame_start = 1
    scene.frame_end = 60
    world: bpy.types.World = bpy.data.worlds.new("World")
    scene.world = world
    world.use_nodes = True
    bg = world.node_tree.nodes.get("Background")
    if bg is not None:
        bg.inputs[0].default_value = (1.0, 1.0, 1.0, 1.0)
        bg.inputs[1].default_value = 1.0


def new_object(name: str, bm: bmesh.types.BMesh) -> bpy.types.Object:
    me: bpy.types.Mesh = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    ob: bpy.types.Object = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(ob)
    return ob


def _rot_basis(axis: Vector) -> Matrix:
    up: Vector = Vector((0.0, 0.0, 1.0))
    if abs(axis.dot(up)) > 0.999:
        up = Vector((1.0, 0.0, 0.0))
    x: Vector = axis.cross(up).normalized()
    y: Vector = axis.cross(x).normalized()
    return Matrix((x, y, axis)).transposed()


def add_cylinder(bm: bmesh.types.BMesh, p0, p1, r0: float, r1: float = -1.0,
                 segs: int = 12, caps: bool = True) -> None:
    """Усечённый конус между двумя точками (r1<0 → цилиндр)."""
    a: Vector = Vector(p0)
    b: Vector = Vector(p1)
    if r1 < 0.0:
        r1 = r0
    axis: Vector = (b - a)
    length: float = axis.length
    if length < 1e-8:
        return
    axis.normalize()
    basis: Matrix = _rot_basis(axis)
    rings: list[list[bmesh.types.BMVert]] = []
    for center, radius in ((a, r0), (b, r1)):
        ring: list[bmesh.types.BMVert] = []
        for i in range(segs):
            ang: float = 2.0 * math.pi * i / segs
            offset: Vector = basis @ Vector((math.cos(ang) * radius, math.sin(ang) * radius, 0.0))
            ring.append(bm.verts.new(center + offset))
        rings.append(ring)
    for i in range(segs):
        j: int = (i + 1) % segs
        bm.faces.new((rings[0][i], rings[0][j], rings[1][j], rings[1][i]))
    if caps:
        try:
            bm.faces.new(tuple(reversed(rings[0])))
            bm.faces.new(tuple(rings[1]))
        except ValueError:
            pass


def add_sphere(bm: bmesh.types.BMesh, center, scale, segments: int = 20, rings: int = 12) -> None:
    """Эллипсоид: center + scale (полуоси)."""
    bmesh.ops.create_uvsphere(bm, u_segments=segments, v_segments=rings, radius=1.0)
    mat: Matrix = Matrix.Translation(Vector(center)) @ Matrix.Diagonal(
        Vector((scale[0], scale[1], scale[2], 1.0)))
    bmesh.ops.transform(bm, matrix=mat, verts=list(bm.verts))


def add_box(bm: bmesh.types.BMesh, center, size, rot=(0.0, 0.0, 0.0)) -> None:
    bmesh.ops.create_cube(bm, size=1.0)
    euler = Matrix.Rotation(rot[2], 4, "Z") @ Matrix.Rotation(rot[1], 4, "Y") @ Matrix.Rotation(rot[0], 4, "X")
    mat: Matrix = Matrix.Translation(Vector(center)) @ euler @ Matrix.Diagonal(
        Vector((size[0], size[1], size[2], 1.0)))
    bmesh.ops.transform(bm, matrix=mat, verts=list(bm.verts))


def add_cone(bm: bmesh.types.BMesh, base, tip, r_base: float, segs: int = 12) -> None:
    add_cylinder(bm, base, tip, r_base, 0.001, segs=segs, caps=True)


def shade_smooth(ob: bpy.types.Object) -> None:
    for poly in ob.data.polygons:
        poly.use_smooth = True


def shade_auto(ob: bpy.types.Object, angle_deg: float = 55.0) -> None:
    """Smooth + граневые шейды по углу (4.1+: shade_smooth_by_angle)."""
    bpy.context.view_layer.objects.active = ob
    ob.select_set(True)
    try:
        bpy.ops.object.shade_smooth_by_angle(angle=math.radians(angle_deg))
    except (RuntimeError, AttributeError):
        shade_smooth(ob)
    ob.select_set(False)


def smart_uv(ob: bpy.types.Object, angle_deg: float = 66.0, margin: float = 0.08) -> None:
    bpy.context.view_layer.objects.active = ob
    ob.select_set(True)
    bpy.ops.object.mode_set(mode="EDIT")
    bpy.ops.mesh.select_all(action="SELECT")
    bpy.ops.uv.smart_project(angle_limit=math.radians(angle_deg), island_margin=margin)
    bpy.ops.object.mode_set(mode="OBJECT")
    ob.select_set(False)


def proc_material(name: str, color, color2=None, rough: float = 0.6, metal: float = 0.0,
                  noise_scale: float = 5.0, const_ramp: bool = False) -> bpy.types.Material:
    """Процедурный PBR: цвет/цвет2 через шум, шероховатость константная."""
    mat: bpy.types.Material = bpy.data.materials.new(name)
    mat.use_nodes = True
    nt: bpy.types.NodeTree = mat.node_tree
    nodes: list = nt.nodes
    links: list = nt.links
    nodes.clear()
    out = nodes.new("ShaderNodeOutputMaterial")
    bsdf = nodes.new("ShaderNodeBsdfPrincipled")
    links.new(bsdf.outputs["BSDF"], out.inputs["Surface"])
    bsdf.inputs["Roughness"].default_value = rough
    bsdf.inputs["Metallic"].default_value = metal
    texco = nodes.new("ShaderNodeTexCoord")
    if color2 is not None:
        noise = nodes.new("ShaderNodeTexNoise")
        noise.inputs["Scale"].default_value = noise_scale
        noise.inputs["Detail"].default_value = 6.0
        noise.inputs["Roughness"].default_value = 0.62
        links.new(texco.outputs["Object"], noise.inputs["Vector"])
        ramp = nodes.new("ShaderNodeValToRGB")
        ramp.color_ramp.elements[0].color = (color[0], color[1], color[2], 1.0)
        ramp.color_ramp.elements[1].color = (color2[0], color2[1], color2[2], 1.0)
        if const_ramp:
            ramp.color_ramp.interpolation = "CONSTANT"
            ramp.color_ramp.elements[0].position = 0.42
        links.new(noise.outputs["Fac"], ramp.inputs["Fac"])
        links.new(ramp.outputs["Color"], bsdf.inputs["Base Color"])
    else:
        bsdf.inputs["Base Color"].default_value = (color[0], color[1], color[2], 1.0)
    return mat


def assign_material(ob: bpy.types.Object, mat: bpy.types.Material) -> None:
    ob.data.materials.append(mat)


def bake_color(ob: bpy.types.Object, out_dir: str, tex_size: int = 256, prefix: str = "") -> list:
    """Запечь Base Color каждого материала объекта в PNG (diffuse COLOR only)."""
    if not prefix:
        prefix = ob.name
    os.makedirs(out_dir, exist_ok=True)
    saved: list = []
    slots = [slot.material for slot in ob.material_slots if slot.material is not None]
    if not slots:
        return saved
    active_nodes = []
    for mat in slots:
        nt: bpy.types.NodeTree = mat.node_tree
        img: bpy.types.Image = bpy.data.images.new(f"{prefix}_{mat.name}_col", tex_size, tex_size, alpha=True)
        node = nt.nodes.new("ShaderNodeTexImage")
        node.image = img
        node.select = True
        nt.nodes.active = node
        active_nodes.append((mat, node, img))
    bpy.ops.object.select_all(action="DESELECT")
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob
    # pass_filter={"COLOR"} — строго альбедо без теней и освещения
    bpy.ops.object.bake(type="DIFFUSE", pass_filter={"COLOR"}, margin=8, use_clear=True,
                        use_selected_to_active=False, use_split_materials=False)
    for mat, node, img in active_nodes:
        path: str = os.path.join(out_dir, f"{prefix}_{mat.name}_col.png")
        img.filepath_raw = path
        img.file_format = "PNG"
        img.save()
        nt = mat.node_tree
        bsdf = next(n for n in nt.nodes if n.type == "BSDF_PRINCIPLED")
        for link in list(bsdf.inputs["Base Color"].links):
            nt.links.remove(link)
        nt.links.new(node.outputs["Color"], bsdf.inputs["Base Color"])
        node.location = (-320.0, 200.0)
        saved.append(path)
    return saved


def export_glb(objects: list, path: str, animations: bool = False) -> None:
    bpy.ops.object.select_all(action="DESELECT")
    for ob in objects:
        ob.select_set(True)
    bpy.context.view_layer.objects.active = objects[0]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    kwargs: dict = {
        "filepath": path,
        "export_format": "GLB",
        "use_selection": True,
        "export_apply": True,
        "export_animations": animations,
        "export_skins": True,
        "export_lights": False,
        "export_cameras": False,
        "export_morph": False,
        "export_yup": True,
        "export_texcoords": True,
        "export_normals": True,
        "export_materials": "EXPORT",
    }
    if animations:
        kwargs["export_animation_mode"] = "ACTIONS"
    bpy.ops.export_scene.gltf(**kwargs)


def join_objects(objs: list, name: str) -> bpy.types.Object:
    bpy.ops.object.select_all(action="DESELECT")
    for ob in objs:
        ob.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    bpy.ops.object.join()
    joined: bpy.types.Object = bpy.context.view_layer.objects.active
    joined.name = name
    joined.data.name = name
    return joined


def apply_modifiers(ob: bpy.types.Object) -> None:
    bpy.context.view_layer.objects.active = ob
    for mod in list(ob.modifiers):
        try:
            bpy.ops.object.modifier_apply(modifier=mod.name)
        except RuntimeError:
            pass
