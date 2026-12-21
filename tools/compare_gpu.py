#!/usr/bin/env python3
"""Ejecuta el compute shader del árbol de KiCad sobre un volcado de KICAD_RT_GPU_DUMP y lo compara
con la imagen de referencia del raytracer de CPU.

Uso: compare_gpu.py <dir_volcado> [--out comparativa.png] [--runs 3]
Salida: estadísticas + PNG con CPU | GPU | diferencia (x4).
"""
import argparse, json, pathlib, re, sys, time
import numpy as np
import moderngl
from PIL import Image

ROOT = pathlib.Path( __file__ ).resolve().parent.parent
SH = ROOT / 'src/3d-viewer/3d_rendering/raytracing/gpu/shaders'

ap = argparse.ArgumentParser()
ap.add_argument( 'dump' )
ap.add_argument( '--out', default=None )
ap.add_argument( '--runs', type=int, default=3 )
ap.add_argument( '--tile', type=int, default=256 )
ap.add_argument( '--set', action='append', default=[], help='clave=valor para sobrescribir frame.json' )
ap.add_argument( '--shader-dir', default=None )
ap.add_argument( '--lsz', default='8x8', help='tamaño de grupo del shader, p.ej. 16x16' )
ap.add_argument( '--stats', action='store_true', help='resume contadores de outNormalShadow.xy (exp8)' )
args = ap.parse_args()
D = pathlib.Path( args.dump )
fr = json.loads( re.sub( r'(\d),(\d)', r'\1.\2', ( D / 'frame.json' ).read_text() ) )   # KiCad escribe con coma decimal
for kv in args.set:
    k, v = kv.split( '=', 1 )
    fr[k] = json.loads( v )
    print( f'override {k}={fr[k]}' )
if args.shader_dir:
    SH = pathlib.Path( args.shader_dir )


def shader_source():
    main = ( SH / 'main.glsl' ).read_text()
    h = re.search( r'//@@HEADER\n(.*?)//@@END_HEADER', main, re.S ).group( 1 )
    m = re.search( r'//@@MAIN\n(.*?)//@@END_MAIN', main, re.S ).group( 1 )
    parts = [ ( SH / f ).read_text( encoding='utf-8' ) for f in ( 'shapes2d.glsl', 'scene3d.glsl', 'shading.glsl' ) ]
    return h + parts[0] + '\n' + parts[1] + '\n' + parts[2] + m


ctx = moderngl.create_standalone_context( require=430 )
print( 'GL:', ctx.info['GL_RENDERER'], ctx.info['GL_VERSION'] )
t0 = time.time()
prog = ctx.compute_shader( shader_source() )
print( f'shader compilado en {time.time() - t0:.1f}s' )

def buf( name, binding ):
    data = ( D / name ).read_bytes()
    if not data:
        data = bytes( 32 )
    b = ctx.buffer( data )
    b.bind_to_storage_buffer( binding )
    return b, len( data )

b_nodes, n_nodes = buf( 'nodes.bin', 1 )
b_prims, n_prims = buf( 'prims.bin', 2 )
b_data, n_data = buf( 'data.bin', 3 )
print( f"escena: {fr['nodes']} nodos, {n_prims // 4} prims, datos {n_data / 1e6:.1f} MB, "
       f"{fr['unsupported']} no soportados" )

W, H = fr['width'], fr['height']
tex = ctx.texture( ( W, H ), 4 )
texN = ctx.texture( ( W, H ), 4, dtype='f4' )
texP = ctx.texture( ( W, H ), 4, dtype='f4' )
tex.bind_to_image( 0, read=False, write=True )
texN.bind_to_image( 1, read=False, write=True )
texP.bind_to_image( 2, read=False, write=True )


def setu( name, val ):
    if name in prog:
        prog[name].value = val


setu( 'uNumNodes', fr['nodes'] )
setu( 'uPerlinOff', fr['perlin'] )
setu( 'uSize', ( W, H ) )
setu( 'uDisp', tuple( fr['disp'] ) )
for k in ( 'camNC', 'camHalfRight', 'camHalfUp', 'camPos', 'camDir' ):
    setu( 'u' + k[0].upper() + k[1:], tuple( fr[k] ) )
setu( 'uOrtho', fr['ortho'] )
setu( 'uBgTop', tuple( fr['bgTop'] ) )
setu( 'uBgBot', tuple( fr['bgBottom'] ) )
setu( 'uAA', fr['antiAliasing'] )
setu( 'uSRGB', fr['srgb'] )
setu( 'uSeed', 1 )
setu( 'uPreviewScale', 1 )
setu( 'uShadows', fr['shadows'] )
setu( 'uShadowSamples', max( 1, fr['shadowSamples'] ) )
setu( 'uSpreadShadows', fr['spreadShadows'] )
setu( 'uReflections', fr['reflections'] )
setu( 'uRefractions', fr['refractions'] )
setu( 'uSpreadReflections', fr['spreadReflections'] )
setu( 'uSpreadRefractions', fr['spreadRefractions'] )
setu( 'uPreview', 0 )
setu( 'uHitOffset', fr['hitOffset'] )
setu( 'uRefrOffset', fr['refrOffset'] )
setu( 'uBevelThickness', fr['bevelThickness'] )
setu( 'uBevelExtentFactor', fr['bevelExtentFactor'] )
L = fr['lights'][:12]
setu( 'uNumLights', len( L ) )
for i, l in enumerate( L ):
    for nm, v in ( ( 'uLightType', l['type'] ), ( 'uLightVec', tuple( l['vec'] ) ),
                   ( 'uLightCol', tuple( l['color'] ) ), ( 'uLightCast', l['cast'] ) ):
        key = f'{nm}[{i}]'
        if key in prog:
            prog[key].value = v
        elif nm in prog:   # moderngl expone a veces el array entero
            arr = list( prog[nm].value )
            arr[i] = v
            prog[nm].value = arr


def render():
    ctx.finish()
    t = time.time()
    T = args.tile
    for y in range( 0, H, T ):
        for x in range( 0, W, T ):
            setu( 'uTileOrigin', ( x, y ) )
            w, h = min( T, W - x ), min( T, H - y )
            lx, ly = ( int( v ) for v in args.lsz.split( 'x' ) )
            prog.run( ( w + lx - 1 ) // lx, ( h + ly - 1 ) // ly, 1 )
    ctx.finish()
    return time.time() - t


render()
times = [ render() for _ in range( args.runs ) ]
print( f'GPU {W}x{H}: mediana {np.median( times ) * 1000:.0f} ms ({ctx.info["GL_RENDERER"]})' )

gpu = np.frombuffer( tex.read(), np.uint8 ).reshape( H, W, 4 )[:, :, :3].astype( np.int16 )

if args.stats:
    st = np.frombuffer( texN.read(), np.float32 ).reshape( H, W, 4 )
    for i, nm in ( ( 0, 'nodos BVH visitados' ), ( 1, 'objetos probados' ) ):
        v = st[:, :, i]
        print( f'{nm} por píxel: media {v.mean():.0f}  p50 {np.median( v ):.0f}  p90 {np.percentile( v, 90 ):.0f}  '
               f'p99 {np.percentile( v, 99 ):.0f}  máx {v.max():.0f}' )
    hm = np.clip( st[:, :, 1] / max( 1.0, np.percentile( st[:, :, 1], 99 ) ) * 255, 0, 255 ).astype( np.uint8 )
    Image.fromarray( hm[::-1] ).save( str( D / 'heat_prims.png' ) )

cw, ch, cx, cy = fr['cpu_w'], fr['cpu_h'], fr['cpu_x'], fr['cpu_y']
cpu_path = D / 'cpu.rgba'
if not cpu_path.exists():
    Image.fromarray( gpu[::-1].astype( np.uint8 ) ).save( args.out or str( D / 'gpu.png' ) )
    print( 'sin referencia de CPU; guardada la imagen GPU' )
    sys.exit( 0 )

cpu = np.frombuffer( cpu_path.read_bytes(), np.uint8 ).reshape( ch, cw, 4 )[:, :, :3].astype( np.int16 )

best = None
for ox, oy in ( ( cx, cy ), ( 0, 0 ) ):   # el buffer de CPU puede ir desplazado (m_xoffset/m_yoffset)
    if ox + cw > W or oy + ch > H:
        continue
    g = gpu[oy:oy + ch, ox:ox + cw]
    d = np.abs( g - cpu ).max( axis=2 )
    score = d.mean()
    if best is None or score < best[0]:
        best = ( score, ox, oy, g, d )

score, ox, oy, g, d = best
print( f'alineación ({ox},{oy}); diferencia media {score:.2f}/255; '
       f'píxeles con diff>8: {( d > 8 ).mean() * 100:.2f}%, >32: {( d > 32 ).mean() * 100:.2f}%, '
       f'máx {d.max()}' )

heat = np.clip( d * 4, 0, 255 ).astype( np.uint8 )
heat = np.stack( [ heat, heat // 3, 255 - heat ], axis=2 )
side = np.concatenate( [ cpu.astype( np.uint8 ), g.astype( np.uint8 ), heat ], axis=1 )[::-1]
out = args.out or str( D / 'compare.png' )
Image.fromarray( side ).save( out )
print( 'comparativa:', out )
