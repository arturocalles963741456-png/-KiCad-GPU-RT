"""Harness for the GPU raytracer prototype (rt.comp).

1. Builds a synthetic PCB-like scene (board slab, component boxes, tessellated cylinders).
2. Builds a BVH with the same flattened layout idea as KiCad's BVH_PBRT (first child follows node,
   second-child offset stored on interior nodes, leaves hold <= 4 primitives).
3. Runs the compute shader and checks the first-hit distance of a pixel subsample against a
   brute-force numpy ray/triangle test.
4. Saves the image.
"""
import sys, time, struct
import numpy as np
import moderngl
from PIL import Image

import argparse
ap = argparse.ArgumentParser()
ap.add_argument( '--w', type=int, default=640 )
ap.add_argument( '--h', type=int, default=400 )
ap.add_argument( '--parts', type=int, default=140, help='number of SMD parts (scene size)' )
ap.add_argument( '--runs', type=int, default=10, help='timed dispatches (after 1 warm-up)' )
ap.add_argument( '--out', default='proto_render.png' )
args = ap.parse_args()
W, H = args.w, args.h
rng = np.random.default_rng( 7 )


# ------------------------------------------------------------------ scene
def box( cx, cy, z0, sx, sy, sz, mat ):
    x0, x1, y0, y1, z1 = cx - sx / 2, cx + sx / 2, cy - sy / 2, cy + sy / 2, z0 + sz
    v = np.array( [[x0, y0, z0], [x1, y0, z0], [x1, y1, z0], [x0, y1, z0],
                   [x0, y0, z1], [x1, y0, z1], [x1, y1, z1], [x0, y1, z1]], dtype=np.float32 )
    f = [(0, 1, 2), (0, 2, 3), (4, 6, 5), (4, 7, 6), (0, 4, 5), (0, 5, 1),
         (1, 5, 6), (1, 6, 2), (2, 6, 7), (2, 7, 3), (3, 7, 4), (3, 4, 0)]
    return [(v[a], v[b], v[c], mat) for a, b, c in f]


def cylinder( cx, cy, z0, r, h, mat, n=24 ):
    tris = []
    for i in range( n ):
        a0, a1 = 2 * np.pi * i / n, 2 * np.pi * ( i + 1 ) / n
        p0 = np.array( [cx + r * np.cos( a0 ), cy + r * np.sin( a0 )], dtype=np.float32 )
        p1 = np.array( [cx + r * np.cos( a1 ), cy + r * np.sin( a1 )], dtype=np.float32 )
        b0, b1 = np.array( [*p0, z0], np.float32 ), np.array( [*p1, z0], np.float32 )
        t0, t1 = np.array( [*p0, z0 + h], np.float32 ), np.array( [*p1, z0 + h], np.float32 )
        c_t = np.array( [cx, cy, z0 + h], np.float32 )
        tris += [(b0, b1, t1, mat), (b0, t1, t0, mat), (c_t, t0, t1, mat)]
    return tris


MAT = {'board': 0, 'copper': 1, 'plastic': 2, 'ground': 3, 'cap': 4}
tris = []
tris += box( 0, 0, 0, 100, 70, 1.6, MAT['board'] )                       # board
tris += box( 0, 0, -30, 400, 300, 0.5, MAT['ground'] )                   # floor
for _ in range( args.parts ):                                                   # SMD parts
    cx, cy = rng.uniform( -45, 45 ), rng.uniform( -30, 30 )
    tris += box( cx, cy, 1.6, rng.uniform( 1.5, 8 ), rng.uniform( 1, 5 ), rng.uniform( 0.6, 2.2 ),
                 MAT['plastic'] )
for _ in range( int( args.parts * 60 / 140 ) ):                                                    # pads / copper blocks
    cx, cy = rng.uniform( -48, 48 ), rng.uniform( -33, 33 )
    tris += box( cx, cy, 1.6, rng.uniform( 0.8, 2 ), rng.uniform( 0.8, 2 ), 0.05, MAT['copper'] )
for _ in range( int( args.parts * 25 / 140 ) ):                                                    # electrolytic caps
    tris += cylinder( rng.uniform( -45, 45 ), rng.uniform( -30, 30 ), 1.6, rng.uniform( 1.5, 4 ),
                      rng.uniform( 4, 9 ), MAT['cap'], 32 )

P0 = np.array( [t[0] for t in tris], np.float32 )
P1 = np.array( [t[1] for t in tris], np.float32 )
P2 = np.array( [t[2] for t in tris], np.float32 )
M = np.array( [t[3] for t in tris], np.int32 )
N_TRI = len( tris )

# ------------------------------------------------------------------ BVH (flattened)
MAX_LEAF = 4
cent = ( P0 + P1 + P2 ) / 3
lo = np.minimum( np.minimum( P0, P1 ), P2 )
hi = np.maximum( np.maximum( P0, P1 ), P2 )

order = []         # primitive order
flat = []          # [min3, max3, offset, nprim, axis]


def build( idx ):
    me = len( flat )
    flat.append( None )
    bmin, bmax = lo[idx].min( 0 ), hi[idx].max( 0 )
    if len( idx ) <= MAX_LEAF:
        flat[me] = (bmin, bmax, len( order ), len( idx ), 0)
        order.extend( idx.tolist() )
        return
    c = cent[idx]
    axis = int( np.argmax( c.max( 0 ) - c.min( 0 ) ) )
    k = len( idx ) // 2
    part = idx[np.argpartition( c[:, axis], k )]
    build( part[:k] )
    second = len( flat )
    build( part[k:] )
    flat[me] = (bmin, bmax, second, 0, axis)


t0 = time.time()
build( np.arange( N_TRI ) )
print( f"{N_TRI} triangles, {len( flat )} BVH nodes, built in {time.time() - t0:.2f}s" )

node_buf = np.zeros( ( len( flat ) * 2, 4 ), np.float32 )
for i, (bmin, bmax, off, npr, ax) in enumerate( flat ):
    node_buf[2 * i, :3] = bmin
    node_buf[2 * i, 3] = np.int32( off ).view( np.float32 )
    node_buf[2 * i + 1, :3] = bmax
    node_buf[2 * i + 1, 3] = np.uint32( npr | ( ax << 16 ) ).view( np.float32 )

o = np.array( order )
Q0, Q1, Q2, QM = P0[o], P1[o], P2[o], M[o]
tri_buf = np.zeros( ( N_TRI * 3, 4 ), np.float32 )
tri_buf[0::3, :3] = Q0
tri_buf[0::3, 3] = QM.astype( np.int32 ).view( np.float32 )
tri_buf[1::3, :3] = Q1 - Q0
tri_buf[2::3, :3] = Q2 - Q0

# material: ambient.rgb(+shininess) / specular.rgb(+reflection) / diffuse.rgb
AMB = 1.0 / 6.0
mat_rows = [
    ((0.10, 0.35, 0.15), 60, (0.3, 0.3, 0.3), 0.00, (0.05, 0.45, 0.20)),   # board / mask
    ((0.72, 0.45, 0.20), 40, (0.9, 0.7, 0.4), 0.35, (0.72, 0.45, 0.20)),   # copper, reflective
    ((0.10, 0.10, 0.10), 30, (0.4, 0.4, 0.4), 0.00, (0.10, 0.10, 0.12)),   # plastic
    ((0.30, 0.30, 0.32), 10, (0.1, 0.1, 0.1), 0.00, (0.30, 0.30, 0.34)),   # ground
    ((0.60, 0.60, 0.65), 80, (0.9, 0.9, 0.9), 0.20, (0.55, 0.55, 0.62)),   # cap, metal can
]
mat_buf = np.zeros( ( len( mat_rows ) * 3, 4 ), np.float32 )
for i, (a, sh, s, rf, d) in enumerate( mat_rows ):
    mat_buf[3 * i] = (*( np.array( a ) * AMB ), sh)
    mat_buf[3 * i + 1] = (*s, rf)
    mat_buf[3 * i + 2] = (*d, 0)

# ------------------------------------------------------------------ GPU
try:
    ctx = moderngl.create_standalone_context( require=430 )          # Windows / desktop Linux: native GL
except Exception:
    ctx = moderngl.create_standalone_context( backend='egl', require=430 )   # headless Linux
print( "GL:", ctx.info['GL_RENDERER'], ctx.info['GL_VERSION'] )
prog = ctx.compute_shader( open( 'rt.comp' ).read() )

b_nodes = ctx.buffer( node_buf.tobytes() ); b_nodes.bind_to_storage_buffer( 1 )
b_tris = ctx.buffer( tri_buf.tobytes() ); b_tris.bind_to_storage_buffer( 2 )
b_mats = ctx.buffer( mat_buf.tobytes() ); b_mats.bind_to_storage_buffer( 3 )
b_dbg = ctx.buffer( reserve=W * H * 4 ); b_dbg.bind_to_storage_buffer( 4 )
tex = ctx.texture( (W, H), 4 ); tex.bind_to_image( 0, read=False, write=True )

cam = np.array( [70.0, -95.0, 70.0] )
tgt = np.array( [0.0, 0.0, 2.0] )
fwd = tgt - cam; fwd /= np.linalg.norm( fwd )
right = np.cross( fwd, [0, 0, 1] ); right /= np.linalg.norm( right )
up = np.cross( right, fwd )
fov = 40.0
lights = [np.array( [0.4, -0.5, 0.75] ), np.array( [-0.5, 0.3, 0.8] )]
lights = [l / np.linalg.norm( l ) for l in lights]
cols = [(0.55, 0.55, 0.55), (0.35, 0.35, 0.4)]


def setu( name, val ):
    if name in prog:
        prog[name].value = val


def render( shadows=1, refl=2 ):
    setu( 'uSize', (W, H) ); setu( 'uCamPos', tuple( cam ) ); setu( 'uCamRight', tuple( right ) )
    setu( 'uCamUp', tuple( up ) ); setu( 'uCamFwd', tuple( fwd ) )
    setu( 'uTanHalfFov', float( np.tan( np.radians( fov / 2 ) ) ) )
    setu( 'uBgTop', (0.80, 0.85, 0.95) ); setu( 'uBgBot', (0.30, 0.35, 0.45) )
    setu( 'uNumLights', 2 )
    prog['uLightDir'].value = [tuple( lights[0] ), tuple( lights[1] ), (0, 0, 1), (0, 0, 1)]
    prog['uLightCol'].value = [cols[0], cols[1], (0, 0, 0), (0, 0, 0)]
    setu( 'uShadows', shadows ); setu( 'uReflections', refl )
    ctx.finish()
    t = time.time()
    prog.run( (W + 7) // 8, (H + 7) // 8, 1 )
    ctx.finish()
    return time.time() - t


render()   # warm-up (shader compile / first upload)
times = [render() for _ in range( args.runs )]
dt = float( np.median( times ) )
print( f"compute dispatch {W}x{H}: median {dt * 1000:.1f} ms over {args.runs} runs "
       f"(min {min( times ) * 1000:.1f}, max {max( times ) * 1000:.1f})  ->  {1 / dt:.1f} fps, "
       f"{W * H / dt / 1e6:.1f} Mpix/s" )
if 'llvmpipe' in ctx.info['GL_RENDERER'].lower():
    print( "NOTE: llvmpipe is software GL on the CPU, this is NOT a GPU number" )
img = np.frombuffer( tex.read(), np.uint8 ).reshape( H, W, 4 )
Image.fromarray( img[::-1, :, :3] ).save( args.out )
gpu_t = np.frombuffer( b_dbg.read(), np.float32 ).reshape( H, W )

# ------------------------------------------------------------------ brute-force check
def brute( org, d ):
    e1 = Q1 - Q0; e2 = Q2 - Q0
    p = np.cross( d, e2 )
    det = ( e1 * p ).sum( 1 )
    ok = np.abs( det ) > 1e-12
    inv = np.where( ok, 1 / np.where( ok, det, 1 ), 0 )
    s = org - Q0
    u = ( s * p ).sum( 1 ) * inv
    q = np.cross( s, e1 )
    v = ( d * q ).sum( 1 ) * inv
    t = ( e2 * q ).sum( 1 ) * inv
    ok &= ( u >= 0 ) & ( u <= 1 ) & ( v >= 0 ) & ( u + v <= 1 ) & ( t > 1e-4 )
    return t[ok].min() if ok.any() else -1.0


bad, tot = 0, 0
aspect = W / H
th = np.tan( np.radians( fov / 2 ) )
for py in range( 3, H, 29 ):
    for px in range( 5, W, 31 ):
        nx = ( px + 0.5 ) / W * 2 - 1
        ny = ( py + 0.5 ) / H * 2 - 1
        d = fwd + right * nx * th * aspect + up * ny * th
        d /= np.linalg.norm( d )
        ref = brute( cam.astype( np.float32 ), d.astype( np.float32 ) )
        got = gpu_t[py, px]
        tot += 1
        if ( ref < 0 ) != ( got < 0 ) or ( ref > 0 and abs( ref - got ) > 1e-2 * max( 1, ref ) ):
            bad += 1
            if bad < 6:
                print( "MISMATCH", px, py, ref, got )
print( f"first-hit check vs brute force: {tot - bad}/{tot} match" )
sys.exit( 1 if bad else 0 )
