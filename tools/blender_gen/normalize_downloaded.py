#!/usr/bin/env python3
"""Нормализация скачанных GLB: масштаб в метры, оси (+Y вверх, -Z вперёд),
привязка анимаций к единым клипам Idle/Walk/Run/Attack/Death, экспорт в models_downloaded."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import bpy

SRC_DIR = "/home/user/hunt/assets/models_downloaded"
OUT_DIR = SRC_DIR

# ожидаемые реальные размеры (высота в плечах/холке, м) для масштабирования
TARGET_H = {
    "deer.glb": 1.25,
    "wolf.glb": 0.85,
    "bear.glb": 1.35,
    "boar.glb": 0.75,
    "fox.glb": 0.55,
    "rifle.glb": 1.1,
    "pine_tree.glb": 12.0,
    "birch_tree.glb": 10.0,
    "oak_tree.glb": 9.0,
    "rock.glb": 1.4,
    "bush.glb": 1.1,
    "fern.glb": 0.6,
    "reeds.glb": 1.4,
    "log.glb": 2.2,
    "stump.glb": 0.8,
    "mushroom.glb": 0.25,
    "bridge.glb": 6.0,
}

# переименование клипов анимаций в единые имена
CLIP_ALIAS = {
    "idle": "Idle", "stand": "Idle", "breath": "Idle",
    "walk": "Walk", "move": "Walk",
    "run": "Run", "sprint": "Run", "gallop": "Run", "jog": "Run",
    "attack": "Attack", "bite": "Attack", "hit": "Attack", "slash": "Attack",
    "death": "Death", "die": "Death", "defeat": "Death",
    "graze": "Graze", "eat": "Graze",
    "sniff": "Sniff",
}


def _clean_scene() -> None:
    bpy.ops.object.select_all(action="SELECT")
    bpy.ops.object.delete(use_global=False)
    for block in (bpy.data.meshes, bpy.data.materials, bpy.data.actions, bpy.data.armatures):
        for item in list(block):
            if item.users == 0:
                block.remove(item)


def _bbox_height(ob) -> float:
    zs = [(ob.matrix_world @ v.co).z for v in ob.data.vertices] if ob.type == "MESH" else []
    if not zs:
        return 0.0
    return max(zs) - min(zs)


def normalize_file(name: str) -> str:
    _clean_scene()
    src = os.path.join(SRC_DIR, name)
    if not os.path.isfile(src) or os.path.getsize(src) < 1024:
        print("SKIP", name)
        return ""
    before_actions = set(bpy.data.actions.keys())
    bpy.ops.import_scene.gltf(filepath=src)
    objs = [o for o in bpy.context.scene.objects if o.type in ("MESH", "ARMATURE")]
    if not objs:
        print("EMPTY", name)
        return ""
    # общий bbox по всем мешам
    import mathutils
    mins = mathutils.Vector((1e9, 1e9, 1e9))
    maxs = mathutils.Vector((-1e9, -1e9, -1e9))
    for o in objs:
        if o.type != "MESH":
            continue
        for c in o.bound_box:
            w = o.matrix_world @ mathutils.Vector(c)
            mins = mathutils.Vector((min(mins[i], w[i]) for i in range(3)))
            maxs = mathutils.Vector((max(maxs[i], w[i]) for i in range(3)))
    size = maxs - mins
    target = TARGET_H.get(name, 1.0)
    # измеряем по доминирующей оси (деревья — высота Z, животные — высота)
    cur_h = max(size.x, size.y, size.z)
    if cur_h < 1e-4:
        print("DEGEN", name)
        return ""
    s = target / cur_h
    # экспорт glTF кладёт Blender Z-up → уже +Z вверх; -Z вперёд по OpenGL
    # приводим: масштаб по центру bbox
    center = (mins + maxs) * 0.5
    for o in objs:
        o.matrix_world = mathutils.Matrix.Translation(center) @ \
            mathutils.Matrix.Scale(s, 4) @ \
            mathutils.Matrix.Translation(-center) @ o.matrix_world
    # переименование анимаций
    new_actions = set(bpy.data.actions.keys()) - before_actions
    for act_name in new_actions:
        act = bpy.data.actions.get(act_name)
        if act is None:
            continue
        low = act_name.lower()
        for key, std in CLIP_ALIAS.items():
            if key in low:
                if std != act_name:
                    act.name = std
                break
    # экспорт
    out = os.path.join(OUT_DIR, name)
    bpy.ops.export_scene.gltf(
        filepath=out, export_format="GLB", export_animations=True,
        export_yup=True, export_apply=False, export_skins=True,
        export_morph=False, export_cameras=False, export_lights=False,
    )
    print("OK", name, os.path.getsize(out))
    return out


def main() -> None:
    for fname in sorted(os.listdir(SRC_DIR)):
        if fname.endswith(".glb"):
            try:
                normalize_file(fname)
            except Exception as exc:  # noqa: BLE001
                print("FAIL", fname, exc)


if __name__ == "__main__":
    main()
