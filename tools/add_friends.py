#!/usr/bin/env python3
"""Añade 'friend class RT_GPU_SCENE;' a las clases del raytracer que el exportador GPU necesita leer.
Idempotente. Uso: add_friends.py <src_kicad>
"""
import re, sys, pathlib

ROOT = pathlib.Path( sys.argv[1] ) / '3d-viewer/3d_rendering/raytracing'
TARGETS = {
    'accelerators/bvh_pbrt.h': ['BVH_PBRT'],
    'material.h': ['MATERIAL', 'BOARD_NORMAL', 'COPPER_NORMAL', 'PLATED_COPPER_NORMAL',
                   'SOLDER_MASK_NORMAL', 'PLASTIC_NORMAL', 'PLASTIC_SHINE_NORMAL',
                   'BRUSHED_METAL_NORMAL', 'SILK_SCREEN_NORMAL'],
    'PerlinNoise.h': ['PerlinNoise'],
    'light.h': ['POINT_LIGHT', 'DIRECTIONAL_LIGHT'],
    'shapes2D/filled_circle_2d.h': ['FILLED_CIRCLE_2D'],
    'shapes2D/polygon_2d.h': ['POLYGON_2D'],
    'shapes2D/4pt_polygon_2d.h': ['POLYGON_4PT_2D'],
    'shapes2D/ring_2d.h': ['RING_2D'],
    'shapes2D/round_segment_2d.h': ['ROUND_SEGMENT_2D'],
    'shapes2D/triangle_2d.h': ['TRIANGLE_2D'],
    'shapes2D/layer_item_2d.h': ['LAYER_ITEM_2D'],
    'shapes3D/cylinder_3d.h': ['CYLINDER'],
    'shapes3D/frustum_3d.h': ['TRUNCATED_CONE'],
    'shapes3D/layer_item_3d.h': ['LAYER_ITEM'],
    'shapes3D/plane_3d.h': ['XY_PLANE'],
    'shapes3D/round_segment_3d.h': ['ROUND_SEGMENT'],
    'shapes3D/triangle_3d.h': ['TRIANGLE'],
    'shapes3D/dummy_block_3d.h': ['DUMMY_BLOCK'],
}
LINE = '    friend class RT_GPU_SCENE; // GPU raytracer exporter (gpu/rt_gpu_scene.cpp)\n'

total = 0
for rel, classes in TARGETS.items():
    p = ROOT / rel
    txt = p.read_text()
    for cls in classes:
        # definición (no declaración adelantada): "class NAME" [: bases] y luego "{"
        m = re.search( r'^class\s+(?:\w+\s+)?' + cls + r'\b[^;{]*\n?\{\n', txt, re.M )
        if not m:
            print( 'NO ENCONTRADA', cls, 'en', rel ); sys.exit( 1 )
        body = txt[m.end():m.end() + 400]
        if 'friend class RT_GPU_SCENE' in body.split( '\n', 2 )[0] + body.split( '\n', 2 )[1]:
            continue
        txt = txt[:m.end()] + LINE + txt[m.end():]
        total += 1
    p.write_text( txt )
print( 'friend añadidos:', total )
