#!/usr/bin/env python3
"""Собственный скульпт-набор (п.17): SKIN/скачанное тело → VOXEL REMESH 0.01 →
DISPLACE (мышцы/шерсть) → DECIMATE → Cycles BAKE 1024 Albedo+Normal.
У волка убираем копыта (неестественно), чиним чёрные пятна UV (повторный
smart-unwrap с margin). Экспорт в assets/models_sculpted/ с анимациями."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy

SRC_DIR = "/home/user/hunt/assets/models_downloaded"
OUT_DIR = "/home/user/hunt/assets/models_sculpted"
KINDS = ["deer", "wolf", "bear", "boar"]
# voxel size по виду (метры): крупные животные — чуть крупнее воксель
VOXEL = {
    "deer": 0.010,
    "wolf": 0.008,
    "bear": 0.012,
    "boar": 0.009,
}
TARGET_POLY = 19400


def clean_scene() -> None:
    """Пустая сцена + Cycles CPU (нужен для бейка) — из bg_common."""
    from bg_common import clean_scene as _clean
    _clean()


def find_mesh(ob: bpy.types.Object):
    """Лучший меш: больше полигонов и есть материал (в GLB бывают мусорные меши)."""
    best = None
    best_score = -1
    seen = set()

    def walk(o):
        nonlocal best, best_score
        if o is None or id(o) in seen:
            return
        seen.add(id(o))
        if o.type == "MESH":
            score = len(o.data.polygons) + (100000 if o.material_slots else 0)
            if score > best_score:
                best = o
                best_score = score
        for c in o.children:
            walk(c)

    walk(ob)
    if best is not None:
        return best
    for o in bpy.context.scene.objects:
        if o.type == "MESH":
            score = len(o.data.polygons) + (100000 if o.material_slots else 0)
            if score > best_score:
                best = o
                best_score = score
    return best


def find_arm(ob: bpy.types.Object):
    if ob.type == "ARMATURE":
        return ob
    for c in ob.children:
        r = find_arm(c)
        if r is not None:
            return r
    # может быть sibling
    if ob.parent is not None:
        return find_arm(ob.parent)
    return None


def apply_modifiers(ob: bpy.types.Object) -> None:
    bpy.ops.object.select_all(action="DESELECT")
    ob.select_set(True)
    bpy.context.view_layer.objects.active = ob
    for mod in list(ob.modifiers):
        try:
            bpy.ops.object.modifier_apply(modifier=mod.name)
        except RuntimeError:
            print("MOD_SKIP", mod.name, flush=True)


def remove_wolf_hooves(ob: bpy.types.Object) -> None:
    """Копыта волка — артефакт генерации: срезаем нижние 1.5% по Z лап."""
    import bmesh
    mw = ob.matrix_world
    zs = [(mw @ v.co).z for v in ob.data.vertices]
    if not zs:
        return
    zmin, zmax = min(zs), max(zs)
    cut = zmin + (zmax - zmin) * 0.015
    bm = bmesh.new()
    bm.from_mesh(ob.data)
    doomed = [v for v in bm.verts if (mw @ v.co).z < cut]
    bmesh.ops.delete(bm, geom=doomed, context="VERTS")
    bm.to_mesh(ob.data)
    bm.free()
    ob.data.update()
    print("HOOVES_REMOVED", len(doomed), flush=True)


def repair_black_uv(ob: bpy.types.Object) -> None:
    """Чёрные пятна = наложенные/вырожденные острова: полный smart-unwrap."""
    from bg_common import smart_uv
    smart_uv(ob, angle_deg=64.0, margin=0.08)


def sculpt_pipeline(kind: str, mesh: bpy.types.Object) -> bpy.types.Object:
    if mesh is None or mesh.type != "MESH":
        raise RuntimeError("mesh not found")
    print("PIPE mesh", mesh.name, flush=True)
    # идем в OBJECT и отвязываем, чтобы модификаторы шли по телу
    bpy.ops.object.select_all(action="DESELECT")
    mesh.select_set(True)
    bpy.context.view_layer.objects.active = mesh
    print("PIPE active", mesh.name, flush=True)
    if mesh.mode != "OBJECT":
        bpy.ops.object.mode_set(mode="OBJECT")
    print("PIPE mode ok", flush=True)
    if kind == "wolf":
        remove_wolf_hooves(mesh)
        print("STEP hooves", flush=True)
    # VOXEL REMESH — скульпт-канвас
    mesh.data.remesh_voxel_size = VOXEL.get(kind, 0.01)
    try:
        mesh.data.remesh_voxel_adaptivity = 0.0
    except Exception as e:
        print("ADAPT", e, flush=True)
    bpy.ops.object.voxel_remesh()
    print("STEP voxel", len(mesh.data.polygons), flush=True)
    # DISPLACE — мышечный рельеф и шерсть
    tex = bpy.data.textures.new("%s_sculpt_tex" % kind, type="CLOUDS")
    tex.noise_scale = 0.055
    tex.noise_depth = 3
    disp = mesh.modifiers.new("SculptDisplace", "DISPLACE")
    disp.texture = tex
    disp.strength = 0.006
    disp.mid_level = 0.5
    apply_modifiers(mesh)
    print("STEP displace", len(mesh.data.polygons), flush=True)
    # DECIMATE — к бюджету, итеративно (DECIMATE нелинеен)
    guard = 0
    while len(mesh.data.polygons) > TARGET_POLY and guard < 14:
        over = len(mesh.data.polygons) / TARGET_POLY
        ratio = max(0.55, min(0.92, 0.85 / max(over, 1.0)))
        dec = mesh.modifiers.new("Dec", "DECIMATE")
        dec.decimate_type = "COLLAPSE"
        dec.ratio = ratio
        apply_modifiers(mesh)
        guard += 1
    print("SCULPT", kind, "polys", len(mesh.data.polygons), flush=True)
    repair_black_uv(mesh)
    print("STEP uv", flush=True)
    return mesh


def bake_and_export(kind: str, root: bpy.types.Object,
                    mesh: bpy.types.Object = None,
                    arm: bpy.types.Object = None) -> str:
    from bg_common import bake_pbr, export_glb
    if mesh is None:
        mesh = find_mesh(root)
    if arm is None:
        arm = find_arm(root)
    if arm is None:
        for o in bpy.context.scene.objects:
            if o.type == "ARMATURE":
                arm = o
                break
    if mesh is None:
        print("BAKE_NO_MESH", kind, flush=True)
        return ""
    # контроль скининга перед экспортом
    weighted = 0
    for v in mesh.data.vertices:
        if v.groups and any(g.weight > 0.0 for g in v.groups):
            weighted += 1
    print("EXPORT_CHECK groups", len(mesh.vertex_groups),
          "weighted", weighted, "/", len(mesh.data.vertices),
          "mods", [m.type for m in mesh.modifiers],
          "parent", mesh.parent.name if mesh.parent else None,
          "active", bpy.context.view_layer.objects.active.name if bpy.context.view_layer.objects.active else None,
          flush=True)
    bake_pbr(mesh, OUT_DIR, tex_size=1024, prefix=kind,
             passes=("COLOR", "NORMAL"))
    print("BAKED", kind, "groups", len(mesh.vertex_groups),
          "mods", [m.type for m in mesh.modifiers], flush=True)
    path = os.path.join(OUT_DIR, "%s.glb" % kind)
    objs = [mesh] if arm is None else [mesh, arm]
    try:
        export_glb(objs, path, animations=arm is not None)
    except Exception as e:
        print("EXPORT_ANIM_FAIL", kind, e, "→ без анимаций", flush=True)
        export_glb(objs, path, animations=False)
    return path


def sculpt_one(kind: str) -> str:
    clean_scene()
    src = os.path.join(SRC_DIR, "%s.glb" % kind)
    if not os.path.isfile(src):
        print("MISSING", src, flush=True)
        return ""
    bpy.ops.import_scene.gltf(filepath=src)
    roots = [o for o in bpy.context.scene.objects if o.parent is None]
    root = roots[0] if roots else None
    if root is None:
        print("NO_ROOT", kind, flush=True)
        return ""
    mesh = find_mesh(root)
    arm = find_arm(root)
    print("STEP roots", len(roots), "mesh", mesh is not None, "arm", arm is not None, flush=True)
    if mesh is None:
        print("NO_MESH", kind, flush=True)
        return ""
    # центрируем по низу
    mw = mesh.matrix_world
    zs = [(mw @ v.co).z for v in mesh.data.vertices]
    if zs:
        dz = min(zs)
        for o in roots:
            o.location.z -= dz
    # запоминаем действия арматуры до разрыва скининга
    actions = []
    if arm is not None:
        for act in bpy.data.actions:
            actions.append(act)
        # снять armature-модификатор (воксель не умеет по скелету), иерархию не ломаем
        for mod in list(mesh.modifiers):
            if mod.type == "ARMATURE":
                mesh.modifiers.remove(mod)
    print("STEP before sculpt", mesh.name, flush=True)
    mesh = sculpt_pipeline(kind, mesh)
    print("STEP after sculpt", len(mesh.data.polygons), flush=True)
    # re-skin: automatic weights (vertex groups стёрты вокселем)
    if arm is not None:
        bpy.ops.object.select_all(action="DESELECT")
        mesh.select_set(True)
        bpy.context.view_layer.objects.active = mesh
        bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
        arm.select_set(True)
        mesh.select_set(True)
        bpy.context.view_layer.objects.active = arm
        reskinned = False
        for op_type in ("ARMATURE_AUTO", "ARMATURE_ENVELOPE"):
            try:
                bpy.ops.object.parent_set(type=op_type)
            except RuntimeError as e:
                print("RESKIN_OP_FAIL", op_type, e, flush=True)
                continue
            weighted = sum(
                1 for v in mesh.data.vertices
                if v.groups and any(g.weight > 0.0 for g in v.groups))
            print("RESKIN_TRY", op_type, "groups", len(mesh.vertex_groups),
                  "weighted", weighted, flush=True)
            if weighted > 0:
                reskinned = True
                break
            # сбросить и попробовать снова
            bpy.ops.object.select_all(action="DESELECT")
            mesh.select_set(True)
            bpy.context.view_layer.objects.active = mesh
            bpy.ops.object.parent_clear(type="CLEAR_KEEP_TRANSFORM")
            arm.select_set(True)
            mesh.select_set(True)
            bpy.context.view_layer.objects.active = arm
        if not reskinned:
            # ручной фоллбэк: вес по ближайшей кости (bone heat не сработал)
            print("RESKIN_MANUAL", kind, flush=True)
            if mesh.parent is None:
                mesh.parent = arm
            if not any(m.type == "ARMATURE" for m in mesh.modifiers):
                am = mesh.modifiers.new("Armature", "ARMATURE")
                am.object = arm
            mesh.vertex_groups.clear()
            bones = list(arm.data.bones)
            for b in bones:
                mesh.vertex_groups.new(name=b.name)
            # простая тесселяция весов: каждая вершина → ближайшая кость по head/tail
            import mathutils
            arm_mw = arm.matrix_world
            inv = mesh.matrix_world.inverted()
            bone_pos = []
            for b in bones:
                h = arm_mw @ b.head_local
                t = arm_mw @ b.tail_local
                mid = (h + t) * 0.5
                bone_pos.append((b.name, mid, (h - t).length + 0.05))
            for v in mesh.data.vertices:
                wp = mesh.matrix_world @ v.co
                best_i = 0
                best_d = 1e18
                for i, (bn, mid, rad) in enumerate(bone_pos):
                    d = (wp - mid).length
                    if d < best_d:
                        best_d = d
                        best_i = i
                vg = mesh.vertex_groups[bones[best_i].name]
                vg.add([v.index], 1.0, "REPLACE")
            print("RESKIN_MANUAL_DONE", kind, len(mesh.vertex_groups), flush=True)
        else:
            print("RESKIN_OK", kind, flush=True)
    return bake_and_export(kind, root if arm is None else arm, mesh=mesh, arm=arm)


def main() -> None:
    os.makedirs(OUT_DIR, exist_ok=True)
    only = sys.argv[1:] if len(sys.argv) > 1 else KINDS
    for kind in only:
        p = sculpt_one(kind)
        if p:
            print("OK", p, os.path.getsize(p), flush=True)


if __name__ == "__main__":
    main()
