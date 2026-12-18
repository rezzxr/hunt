#!/usr/bin/env python3
"""Скачивание настоящих CC0 3D-ассетов с GitHub (api.github.com contents API).
Животные/винтовка/деревья — без каких-либо примитивов и bmesh-генерации.
Источники:
  - tbagriyanik/godoFPS  — анимированные животные (24+ клипов, skin)
  - zees-games/game-fatal-contact — винтовка rifle.glb (6 материалов)
  - walterpalladino/godot-quaternius-ultimate-stylized-nature — деревья FBX (Quaternius CC0)
  - ETdoFresh/kenney.nl — Kenney Nature Kit (CC0) запасной набор деревьев/камней
Всё кладётся в assets/models_cc0/, FBX конвертируется в GLB через Blender bpy.
"""
import json
import os
import struct
import subprocess
import sys
import urllib.request

ROOT = "/home/user/hunt"
OUT = os.path.join(ROOT, "assets/models_cc0")
FBX_OUT = os.path.join(OUT, "_fbx")
BLENDER = "/home/user/.venv-bpy/bin/python"
ENV = dict(os.environ, LD_LIBRARY_PATH="/home/user/.xstubs")

# (repo, path в репо, имя выходного файла)
GLB_JOBS = [
    # ——— животные (godoFPS: Rigged + анимации Idle/Walk/Run/…) ———
    ("tbagriyanik/godoFPS", "assets/models/animals/Deer.glb", "deer.glb"),
    ("tbagriyanik/godoFPS", "assets/models/animals/Wolf.glb", "wolf.glb"),
    ("tbagriyanik/godoFPS", "assets/models/animals/Pig.glb", "boar.glb"),
    # ——— винтовка ———
    ("zees-games/game-fatal-contact", "assets/low-poly-guns/rifle.glb", "rifle.glb"),
    # ——— Quaternius природа (FBX, конвертируем ниже) ———
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/NormalTree_1.fbx", "_fbx/pine_1.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/NormalTree_2.fbx", "_fbx/pine_2.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/GiantPine_1.fbx", "_fbx/giant_pine_1.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/BirchTree_1.fbx", "_fbx/birch_1.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/BirchTree_3.fbx", "_fbx/birch_3.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/MapleTree_2.fbx", "_fbx/maple_2.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/NormalTree_4.fbx", "_fbx/oak_1.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/Bush_Large.fbx", "_fbx/bush_large.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/Bush.fbx", "_fbx/bush.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/Rock_1.fbx", "_fbx/rock_1.fbx"),
    ("walterpalladino/godot-quaternius-ultimate-stylized-nature",
     "ultimate-stylized-nature/sources/FBX/Rock_2.fbx", "_fbx/rock_2.fbx"),
    # ——— Kenney Nature Kit (CC0) — камни и запасные деревья ———
    ("ETdoFresh/kenney.nl",
     "kenney_natureKit_2.1/Models/GLTF format/rock_largeA.glb", "rock_large.glb"),
    ("ETdoFresh/kenney.nl",
     "kenney_natureKit_2.1/Models/GLTF format/rock_smallC.glb", "rock_small.glb"),
    ("ETdoFresh/kenney.nl",
     "kenney_natureKit_2.1/Models/GLTF format/plant_bushLarge.glb", "bush_kenney.glb"),
    ("ETdoFresh/kenney.nl",
     "kenney_natureKit_2.1/Models/GLTF format/tree_pineTallA_detailed.glb", "pine_kenney.glb"),
    ("ETdoFresh/kenney.nl",
     "kenney_natureKit_2.1/Models/GLTF format/tree_oak.glb", "oak_kenney.glb"),
    # ——— медведь: берём из уже скачанного набора (реальный CC0) ———
    # (models_downloaded/bear.glb — скопируем)
]


def fetch(repo: str, path: str, dest: str) -> bool:
    url = "https://api.github.com/repos/%s/contents/%s" % (repo, urllib.request.quote(path))
    req = urllib.request.Request(url, headers={
        "Accept": "application/vnd.github.raw",
        "User-Agent": "asset-fetch",
    })
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            data = r.read()
    except Exception as e:
        print("FAIL", dest, e, flush=True)
        return False
    if data[:4] == b"glTF" or data[:3] == b"Kayd" or b"FBX" in data[:40] or data[:18] == b"version https://git-":
        if data[:23] == b"version https://git-lfs.":
            print("LFS_SKIP", dest, flush=True)
            return False
    if len(data) < 200:
        print("TOO_SMALL", dest, len(data), flush=True)
        return False
    os.makedirs(os.path.dirname(dest), exist_ok=True)
    with open(dest, "wb") as f:
        f.write(data)
    print("OK", dest, len(data), flush=True)
    return True


def glb_stats(path: str) -> str:
    try:
        with open(path, "rb") as f:
            if f.read(4) != b"glTF":
                return "NOT_GLB"
            f.read(8)
            clen, _ = struct.unpack("<I4s", f.read(8))
            j = json.loads(f.read(clen))
        tris = verts = 0
        for m in j.get("meshes") or []:
            for pr in m["primitives"]:
                if "indices" in pr:
                    tris += j["accessors"][pr["indices"]]["count"] // 3
                if "POSITION" in pr.get("attributes", {}):
                    verts += j["accessors"][pr["attributes"]["POSITION"]]["count"]
        return ("verts=%d tris=%d anim=%d skin=%d tex=%d mats=%d" % (
            verts, tris, len(j.get("animations") or []),
            len(j.get("skins") or []), len(j.get("images") or []),
            len(j.get("materials") or [])))
    except Exception as e:
        return "ERR:%s" % e


def convert_fbx_to_glb() -> None:
    """FBX → GLB через Blender (одним процессом на все файлы)."""
    fbx_dir = FBX_OUT
    if not os.path.isdir(fbx_dir):
        return
    files = [f for f in os.listdir(fbx_dir) if f.lower().endswith(".fbx")]
    if not files:
        return
    script = os.path.join(FBX_OUT, "_convert.py")
    with open(script, "w") as f:
        f.write("""
import bpy, os, sys
src = %r
out = %r
bpy.ops.wm.read_factory_settings(use_empty=True)
for name in sorted(os.listdir(src)):
    if not name.lower().endswith('.fbx'):
        continue
    path = os.path.join(src, name)
    bpy.ops.import_scene.fbx(filepath=path)
    objs = [o for o in bpy.context.scene.objects if o.type == 'MESH']
    if not objs:
        print('NO_MESH', name, flush=True)
        bpy.ops.object.select_all(action='SELECT')
        bpy.ops.object.delete()
        continue
    # объединяем в один объект, центрируем по низу
    bpy.ops.object.select_all(action='DESELECT')
    for o in objs:
        o.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    if len(objs) > 1:
        bpy.ops.object.join()
    ob = bpy.context.view_layer.objects.active
    # FBX Quaternius often in cm — scale to meters if huge
    dim = max(ob.dimensions)
    if dim > 50.0:
        ob.scale = (0.01, 0.01, 0.01)
        bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    # опустить на z=0
    minz = min((ob.matrix_world @ v.co).z for v in ob.data.vertices)
    ob.location.z -= minz
    bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
    dst = os.path.join(out, name.rsplit('.', 1)[0] + '.glb')
    bpy.ops.export_scene.gltf(filepath=dst, export_format='GLB',
                              use_selection=True, export_apply=True,
                              export_yup=True)
    print('CONVERTED', dst, os.path.getsize(dst), flush=True)
    bpy.ops.object.select_all(action='SELECT')
    bpy.ops.object.delete()
""" % (fbx_dir, OUT))
    r = subprocess.run([BLENDER, "-b", "--python", script],
                       env=ENV, capture_output=True, text=True, timeout=300)
    for line in (r.stdout + r.stderr).splitlines():
        if any(k in line for k in ("CONVERTED", "NO_MESH", "Error", "Traceback")):
            print(line, flush=True)


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    os.makedirs(FBX_OUT, exist_ok=True)
    ok = 0
    for repo, path, dest in GLB_JOBS:
        full = os.path.join(OUT, dest)
        if os.path.isfile(full) and os.path.getsize(full) > 500:
            print("SKIP", dest, flush=True)
            ok += 1
            continue
        if fetch(repo, path, full):
            ok += 1
    # медведь — реальный CC0 из прошлой загрузки
    bear_src = os.path.join(ROOT, "assets/models_downloaded/bear.glb")
    bear_dst = os.path.join(OUT, "bear.glb")
    if os.path.isfile(bear_src) and not os.path.isfile(bear_dst):
        import shutil
        shutil.copy2(bear_src, bear_dst)
        print("COPY bear.glb", os.path.getsize(bear_dst), flush=True)
        ok += 1
    convert_fbx_to_glb()
    print("==== STATS ====", flush=True)
    for name in sorted(os.listdir(OUT)):
        if name.endswith(".glb"):
            print(name, glb_stats(os.path.join(OUT, name)), flush=True)
    print("DONE ok=%d" % ok, flush=True)


if __name__ == "__main__":
    main()
