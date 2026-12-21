#!/usr/bin/env python3
"""Banco de pruebas de la arquitectura por etapas (kernels.glsl) sobre un volcado de
KICAD_RT_GPU_DUMP. Reproduce el bucle que hará RT_GPU_RENDERER:

  por bloque: por muestra AA: gen → swap → por nivel [trace, local, spawn, swap] → final

Uso: compare_split.py <dir_volcado> [--set clave=valor] [--tile 512] [--slots 4] [--levels 4]
"""
import argparse, json, pathlib, re, sys, time
import numpy as np
import moderngl
from PIL import Image

ROOT = pathlib.Path( __file__ ).resolve().parent.parent
ap = argparse.ArgumentParser()
ap.add_argument( 'dump' )
ap.add_argument( '--out', default=None )
ap.add_argument( '--runs', type=int, default=3 )
ap.add_argument( '--tile', type=int, default=512 )
ap.add_argument( '--slots', type=int, default=4 )
ap.add_argument( '--levels', type=int, default=4 )
ap.add_argument( '--lsz', default='8x4' )
ap.add_argument( '--set', action='append', default=[] )
ap.add_argument( '--shader-dir', default=None )
ap.add_argument( '--stats', action='store_true' )
ap.add_argument( '--game', type=int, default=0, help='modo juego: nº de fotogramas acumulados' )
args = ap.parse_args()
SH = pathlib.Path( args.shader_dir ) if args.shader_dir else \
     ROOT / 'src/3d-viewer/3d_rendering/raytracing/gpu/shaders'
D = pathlib.Path( args.dump )
fr = json.loads( re.sub( r'(\d),(\d)', r'\1.\2', ( D / 'frame.json' ).read_text() ) )
for kv in args.set:
    k, v = kv.split( '=', 1 )
    fr[k] = json.loads( v )

ctx = moderngl.create_standalone_context( require=430 )
print( 'GL:', ctx.info['GL_RENDERER'] )

lib = ''.join( ( SH / f ).read_text( encoding='utf-8' ) + '\n' for f in
               ( 'common.glsl', 'shapes2d.glsl', 'scene3d.glsl', 'shading.glsl', 'kernels.glsl' ) )
progs = {}
t0 = time.time()
for k in ( 'GEN', 'TRACE', 'LOCAL', 'SPAWN', 'FINAL' ):
    t1 = time.time()
    progs[k] = ctx.compute_shader( '#version 430\n#define KERNEL_%s\n' % k + lib )
    print( f'  kernel {k}: {time.time() - t1:.1f}s' )
print( f'shaders compilados en {time.time() - t0:.1f}s' )

def ssbo( name, binding ):
    data = ( D / name ).read_bytes() or bytes( 32 )
    b = ctx.buffer( data ); b.bind_to_storage_buffer( binding ); return b

ssbo( 'nodes.bin', 1 ); ssbo( 'prims.bin', 2 ); ssbo( 'data.bin', 3 )
W, H = fr['width'], fr['height']
T, S = args.tile, args.slots
npx = T * T
rays = [ ctx.buffer( reserve=npx * S * 64 ), ctx.buffer( reserve=npx * S * 64 ) ]
cnts = [ ctx.buffer( reserve=npx * 4 ), ctx.buffer( reserve=npx * 4 ) ]
hitb = ctx.buffer( reserve=npx * S * 48 )
hitb.bind_to_storage_buffer( 6 )
accum = ctx.texture( ( W, H ), 4, dtype='f4' )
outI = ctx.texture( ( W, H ), 4 )
texN = ctx.texture( ( W, H ), 4, dtype='f4' )
texP = ctx.texture( ( W, H ), 4, dtype='f4' )
accum.bind_to_image( 0, read=True, write=True )
outI.bind_to_image( 1, read=False, write=True )
texN.bind_to_image( 2, read=False, write=True )
texP.bind_to_image( 3, read=True, write=True )
hc = [ ctx.texture( ( W, H ), 4, dtype='f4' ), ctx.texture( ( W, H ), 4, dtype='f4' ) ]
hpos = [ ctx.texture( ( W, H ), 4, dtype='f4' ), ctx.texture( ( W, H ), 4, dtype='f4' ) ]

nsamp = 1 if args.game else ( 5 if fr['antiAliasing'] else 1 )
common = {
    'uNumNodes': fr['nodes'], 'uPerlinOff': fr['perlin'], 'uSize': ( W, H ),
    'uDisp': tuple( fr['disp'] ), 'uCamNC': tuple( fr['camNC'] ),
    'uCamHalfRight': tuple( fr['camHalfRight'] ), 'uCamHalfUp': tuple( fr['camHalfUp'] ),
    'uCamPos': tuple( fr['camPos'] ), 'uCamDir': tuple( fr['camDir'] ), 'uOrtho': fr['ortho'],
    'uBgTop': tuple( fr['bgTop'] ), 'uBgBot': tuple( fr['bgBottom'] ), 'uSRGB': fr['srgb'],
    'uSeed': 1, 'uPreviewScale': 1, 'uShadows': fr['shadows'],
    'uShadowSamples': max( 1, fr['shadowSamples'] ), 'uSpreadShadows': fr['spreadShadows'],
    'uReflections': fr['reflections'], 'uRefractions': fr['refractions'],
    'uSpreadReflections': fr['spreadReflections'], 'uSpreadRefractions': fr['spreadRefractions'],
    'uPreview': 0, 'uHitOffset': fr['hitOffset'], 'uRefrOffset': fr['refrOffset'],
    'uBevelThickness': fr['bevelThickness'], 'uBevelExtentFactor': fr['bevelExtentFactor'],
    'uSlots': S, 'uRayCap': 1 if args.game else fr.get( 'rayCap', 0 ),
    'uStochastic': 0,   # KiCad ya no usa sombras estocásticas 'uTemporal': fr.get( 'temporal', 1 ) if args.game else 0,
    'uMaxHistory': 64, 'uMoveHistory': 4, 'uMoving': 0,
    'uPrevCamNC': tuple( fr['camNC'] ), 'uPrevCamHalfRight': tuple( fr['camHalfRight'] ),
    'uPrevCamHalfUp': tuple( fr['camHalfUp'] ), 'uPrevCamPos': tuple( fr['camPos'] ),
    'uPrevCamDir': tuple( fr['camDir'] ), 'uPrevOrtho': fr['ortho'], 'uNumSamples': nsamp, 'uNumLights': min( 12, len( fr['lights'] ) ),
}
for p in progs.values():
    for k, v in common.items():
        if k in p: p[k].value = v
    for i, l in enumerate( fr['lights'][:12] ):
        for nm, v in ( ( 'uLightType', l['type'] ), ( 'uLightVec', tuple( l['vec'] ) ),
                       ( 'uLightCol', tuple( l['color'] ) ), ( 'uLightCast', l['cast'] ) ):
            key = f'{nm}[{i}]'
            if key in p: p[key].value = v
            elif nm in p:
                arr = list( p[nm].value ); arr[i] = v; p[nm].value = arr

lx, ly = ( int( v ) for v in args.lsz.split( 'x' ) )

def run( k, tile, sample, cur ):
    p = progs[k]
    for nm, v in ( ( 'uTileOrigin', tile[:2] ), ( 'uTileSize', tile[2:] ), ( 'uSample', sample ) ):
        if nm in p: p[nm].value = v
    rays[cur].bind_to_storage_buffer( 4 ); rays[1 - cur].bind_to_storage_buffer( 5 )
    cnts[cur].bind_to_storage_buffer( 7 ); cnts[1 - cur].bind_to_storage_buffer( 8 )
    p.run( ( tile[2] + lx - 1 ) // lx, ( tile[3] + ly - 1 ) // ly, 1 )
    ctx.memory_barrier()

def halton( i, b ):
    f, r = 1.0, 0.0
    while i > 0:
        f /= b; r += f * ( i % b ); i //= b
    return r

frame_no = [ 0 ]

def render():
    ctx.finish(); t = time.time()
    fi = frame_no[0]; frame_no[0] += 1
    if args.game:
        for p in progs.values():
            for nm, v in ( ( 'uJitter', ( halton( fi + 1, 2 ), halton( fi + 1, 3 ) ) if fr.get( 'jitter', 1 ) else ( 0.0, 0.0 ) ),
                           ( 'uSeed', fi + 1 ), ( 'uHistoryValid', 1 if fi > 0 else 0 ) ):
                if nm in p: p[nm].value = v
        hc[fi % 2].bind_to_image( 4, read=True, write=False )
        hc[1 - fi % 2].bind_to_image( 5, read=False, write=True )
        hpos[fi % 2].bind_to_image( 6, read=True, write=False )
        hpos[1 - fi % 2].bind_to_image( 7, read=False, write=True )
    for s in range( nsamp ):
        for y in range( 0, H, T ):
            for x in range( 0, W, T ):
                tile = ( x, y, min( T, W - x ), min( T, H - y ) )
                cur = 1
                run( 'GEN', tile, s, cur ); cur = 1 - cur
                for lev in range( args.levels ):
                    run( 'TRACE', tile, s, cur )
                    run( 'LOCAL', tile, s, cur )
                    run( 'SPAWN', tile, s, cur ); cur = 1 - cur
                run( 'FINAL', tile, s, cur )
    ctx.finish()
    return time.time() - t

if args.game:
    times = [ render() for _ in range( args.game ) ]
    print( f'modo juego: {args.game} fotogramas, por fotograma mediana {np.median( times[1:] ) * 1000:.0f} ms '
           f'(1º {times[0] * 1000:.0f} ms)' )
else:
    render()
    times = [ render() for _ in range( args.runs ) ]
print( f'GPU {W}x{H} ({nsamp} muestras, {args.levels} niveles, {S} huecos): '
       f'mediana {np.median( times ) * 1000:.0f} ms' )

if args.stats:
    st = np.frombuffer( texN.read(), np.float32 ).reshape( H, W, 4 )
    for i, nm in ( ( 0, 'nodos BVH (rayo primario)' ), ( 1, 'objetos probados (rayo primario)' ) ):
        v = st[:, :, i]
        print( f'{nm}: media {v.mean():.0f} p50 {np.median( v ):.0f} p90 {np.percentile( v, 90 ):.0f} p99 {np.percentile( v, 99 ):.0f} máx {v.max():.0f}' )
gpu = np.frombuffer( outI.read(), np.uint8 ).reshape( H, W, 4 )[:, :, :3].astype( np.int16 )
cw, ch, cx, cy = fr['cpu_w'], fr['cpu_h'], fr['cpu_x'], fr['cpu_y']
cpu = np.frombuffer( ( D / 'cpu.rgba' ).read_bytes(), np.uint8 ).reshape( ch, cw, 4 )[:, :, :3].astype( np.int16 )
g = gpu[cy:cy + ch, cx:cx + cw]
d = np.abs( g - cpu ).max( axis=2 )
print( f'diferencia media {d.mean():.2f}/255; diff>8: {( d > 8 ).mean() * 100:.2f}%, '
       f'>32: {( d > 32 ).mean() * 100:.2f}%, máx {d.max()}' )
heat = np.clip( d * 4, 0, 255 ).astype( np.uint8 )
side = np.concatenate( [ cpu.astype( np.uint8 ), g.astype( np.uint8 ),
                         np.stack( [ heat, heat // 3, 255 - heat ], axis=2 ) ], axis=1 )[::-1]
out = args.out or str( D / 'compare_split.png' )
Image.fromarray( side ).save( out )
print( 'comparativa:', out )
