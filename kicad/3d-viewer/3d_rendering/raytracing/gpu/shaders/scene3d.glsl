// ---------------------------------------------------------------------------------------------
// scene3d.glsl — port 1:1 de shapes3D/*.cpp + BVH_PBRT::Intersect/IntersectP
//
// Objeto 3D en D[o]:
//   [0] tipo T3_*   [1] offset del material   [2..4] color difuso   [5..10] bbox min/max
//   [11] transparencia del modelo   [12..] datos del tipo (ver rt_gpu_scene.cpp)
// ---------------------------------------------------------------------------------------------

const uint T3_TRIANGLE = 0u;
const uint T3_LAYER    = 1u;
const uint T3_CYLINDER = 2u;
const uint T3_CONE     = 3u;   // TRUNCATED_CONE (en KiCad comparte OBJECT_3D_TYPE::CYLINDER)
const uint T3_ROUNDSEG = 4u;
const uint T3_PLANE    = 5u;
const uint T3_DUMMY    = 6u;

const uint OBJ_DATA = 12u;

uniform float uBevelThickness;     // g_BevelThickness3DU
uniform float uBevelExtentFactor;  // ADVANCED_CFG::m_3DRT_BevelExtentFactor

struct Ray
{
    vec3  o;
    vec3  d;
    vec3  invD;
    bvec3 neg;
};

Ray makeRay( vec3 o, vec3 d )
{
    Ray r;
    r.o = o;
    r.d = d;
    r.invD = 1.0 / d;
    r.neg = lessThan( d, vec3( 0.0 ) );
    return r;
}

vec3 rayAt( Ray r, float t ) { return r.o + r.d * t; }

struct Hit
{
    float t;
    vec3  P;
    vec3  N;
    vec2  uv;
    uint  obj;     // offset del objeto en D[]
    bool  found;
};

vec3 objBMin( uint o ) { return F3( o + 5u ); }
vec3 objBMax( uint o ) { return F3( o + 8u ); }

float nextUp( float v )   { return uintBitsToFloat( floatBitsToUint( v ) + ( v >= 0.0 ? 1u : -1u ) ); }
float nextDown( float v ) { return uintBitsToFloat( floatBitsToUint( v ) + ( v > 0.0 ? -1u : 1u ) ); }

// BBOX_3D::Intersect( ray, t0, t1 ) (slab de pbrt, t0 recortado a 0)
bool bboxSlab( vec3 bmin, vec3 bmax, Ray r, out float t0, out float t1 )
{
    t0 = 0.0; t1 = 0.0;
    float tmin  = ( ( r.neg.x ? bmax.x : bmin.x ) - r.o.x ) * r.invD.x;
    float tmax  = ( ( r.neg.x ? bmin.x : bmax.x ) - r.o.x ) * r.invD.x;
    float tymin = ( ( r.neg.y ? bmax.y : bmin.y ) - r.o.y ) * r.invD.y;
    float tymax = ( ( r.neg.y ? bmin.y : bmax.y ) - r.o.y ) * r.invD.y;
    if( tmin > tymax || tymin > tmax ) return false;
    tmin = max( tmin, tymin );
    tmax = min( tmax, tymax );
    float tzmin = ( ( r.neg.z ? bmax.z : bmin.z ) - r.o.z ) * r.invD.z;
    float tzmax = ( ( r.neg.z ? bmin.z : bmax.z ) - r.o.z ) * r.invD.z;
    if( tmin > tzmax || tzmin > tmax ) return false;
    tmin = max( tmin, tzmin );
    tmin = max( tmin, 0.0 );
    tmax = min( tmax, tzmax );
    t0 = tmin; t1 = tmax;
    return true;
}

// BBOX_3D::Intersect( ray, &t ) (ray slopes): equivalente a slab con t = entrada (puede ser < 0)
bool bboxEntry( vec3 bmin, vec3 bmax, Ray r, out float t )
{
    vec3 ta = ( bmin - r.o ) * r.invD;
    vec3 tb = ( bmax - r.o ) * r.invD;
    vec3 tn = min( ta, tb ), tf = max( ta, tb );
    float tNear = max( max( tn.x, tn.y ), tn.z );
    float tFar  = min( min( tf.x, tf.y ), tf.z );
    t = tNear;
    return tNear <= tFar && tFar >= 0.0;
}

bool bboxInside( vec3 bmin, vec3 bmax, vec3 p )
{
    return all( greaterThanEqual( p, bmin ) ) && all( lessThanEqual( p, bmax ) );
}

// ---------------------------------------------------------------- TRIANGLE
// datos: A(3) nu nv nd k bnu bnv cnu cnv n(3) normal0(3) normal1(3) normal2(3) rgba0 rgba1 rgba2
bool triIntersect( uint o, Ray r, float tMax, out float tOut, out vec2 uvOut )
{
    tOut = 0.0; uvOut = vec2( 0.0 );
    uint b = o + OBJ_DATA;
    vec3 A = F3( b );
    float nu = F( b + 3u ), nv = F( b + 4u ), nd = F( b + 5u );
    uint k = D[b + 6u];
    uint ku = ( k + 1u ) % 3u, kv = ( k + 2u ) % 3u;
    float lnd = 1.0 / ( r.d[k] + nu * r.d[ku] + nv * r.d[kv] );
    float t = ( nd - r.o[k] - nu * r.o[ku] - nv * r.o[kv] ) * lnd;
    if( !( tMax > t && t > 0.0 ) ) return false;
    float hu = r.o[ku] + t * r.d[ku] - A[ku];
    float hv = r.o[kv] + t * r.d[kv] - A[kv];
    float beta = hv * F( b + 7u ) + hu * F( b + 8u );
    if( beta < 0.0 ) return false;
    float gamma = hu * F( b + 9u ) + hv * F( b + 10u );
    if( gamma < 0.0 ) return false;
    if( beta + gamma > 1.0 ) return false;
    if( dot( r.d, F3( b + 11u ) ) > 0.0 ) return false;
    tOut = t;
    uvOut = vec2( beta, gamma );
    return true;
}

vec3 triNormal( uint o, vec2 uv )
{
    uint b = o + OBJ_DATA;
    return normalize( ( 1.0 - uv.x - uv.y ) * F3( b + 14u ) + uv.x * F3( b + 17u )
                      + uv.y * F3( b + 20u ) );
}

vec3 rgbaToVec3( uint c )
{
    return vec3( float( ( c >> 24 ) & 0xFFu ), float( ( c >> 16 ) & 0xFFu ),
                 float( ( c >> 8 ) & 0xFFu ) ) / 255.0;
}

vec3 triDiffuse( uint o, vec2 uv )
{
    uint b = o + OBJ_DATA;
    float w = 1.0 - uv.x - uv.y;
    return w * rgbaToVec3( D[b + 23u] ) + uv.x * rgbaToVec3( D[b + 24u] )
           + uv.y * rgbaToVec3( D[b + 25u] );
}

// ---------------------------------------------------------------- LAYER_ITEM
// LAYER_ITEM::Intersect (anyHit = false) y LAYER_ITEM::IntersectP (anyHit = true) en una sola
// función, con UNA llamada a shape2Inside y UNA a shape2Intersect (expansión en línea en GPU).
bool layerHit( uint o, Ray r, float tMax, bool anyHit, out float tOut, out vec3 nOut )
{
    tOut = 0.0; nOut = vec3( 0.0 );
    vec3 bmin = objBMin( o ), bmax = objBMax( o );
    float t0, t1;
    if( !bboxSlab( bmin, bmax, r, t0, t1 ) ) return false;
    if( anyHit )
    {
        if( t0 > tMax || abs( t0 - t1 ) < FLT_EPS ) return false;
    }
    else
    {
        if( t0 >= tMax || abs( t0 - t1 ) <= FLT_EPS ) return false;
        if( bboxInside( bmin, bmax, r.o ) ) return false;   // KiCad: rama "startedInside" desactivada
    }

    uint  s2 = D[o + OBJ_DATA];
    float tTop = FLT_MAX_F, tBot = FLT_MAX_F;
    bool  hitTop = false, hitBot = false;
    if( abs( r.d.z ) > FLT_EPS )
    {
        tBot = ( bmin.z - r.o.z ) * r.invD.z;
        tTop = ( bmax.z - r.o.z ) * r.invD.z;
        float adj = nextUp( t0 );
        if( tBot > FLT_EPS ) { hitBot = tBot <= adj; tBot = nextDown( tBot ); }
        if( tTop > FLT_EPS ) { hitTop = tTop <= adj; tTop = nextDown( tTop ); }
    }

    // Cara superior / inferior candidata (misma lógica de casos que el original)
    int face = 0;   // 1 = top, -1 = bottom
    if( hitTop && hitBot )  face = ( tBot < tTop ) ? -1 : 1;
    else if( hitTop )       face = ( tTop < tBot ) ? 1 : 0;
    else if( hitBot )       face = ( tBot < tTop ) ? -1 : 0;

    if( face != 0 )
    {
        float tf = face > 0 ? tTop : tBot;
        if( shape2Inside( s2, r.o.xy + r.d.xy * tf ) )
        {
            if( tf < tMax )
            {
                tOut = tf;
                nOut = vec3( 0.0, 0.0, float( face ) );
                return true;
            }
            return false;
        }
    }

    if( anyHit ) { t0 = nextDown( t0 ); t1 = nextUp( t1 ); }

    vec3 ps = rayAt( r, t0 ), pe = rayAt( r, t1 );
    RaySeg2 seg = makeRaySeg2( ps.xy, pe.xy );
    float ts; vec2 n2;
    if( !shape2Intersect( s2, seg, ts, n2 ) ) return false;

    vec3  hp = ps + ( pe - ps ) * ts;
    float t  = length( hp - r.o );
    if( !( t < tMax ) ) return false;
    if( anyHit ) { tOut = t; return t > FLT_EPS; }

    tOut = t;
    float zN = hitTop ? 1.0 : ( hitBot ? -1.0 : 0.0 );
    if( n2.x == 0.0 && n2.y == 0.0 )
    {
        nOut = vec3( 0.0, 0.0, zN );
    }
    else
    {
        float zBend = 0.0;
        if( hitTop || hitBot )
        {
            float dz = hitTop ? ( bmax.z - hp.z ) : ( hp.z - bmin.z );
            float bevel = max( uBevelThickness, ( bmax.z - bmin.z ) * uBevelExtentFactor );
            if( dz > 0.0 && dz < bevel ) zBend = ( bevel - dz ) / bevel;
        }
        nOut = mix( vec3( n2, 0.0 ), vec3( 0.0, 0.0, zN ), zBend );
    }
    return true;
}

// ---------------------------------------------------------------- CYLINDER
// datos: center(2) r2 invR
bool cylIntersect( uint o, Ray r, float tMax, out float tOut, out vec3 nOut )
{
    tOut = 0.0; nOut = vec3( 0.0 );
    uint b = o + OBJ_DATA;
    vec2 c = F2( b );
    float zmin = F( o + 7u ), zmax = F( o + 10u );
    vec2 oc = r.o.xy - c;
    float a  = dot( r.d.xy, r.d.xy );
    float bb = dot( r.d.xy, oc );
    float cc = dot( oc, oc ) - F( b + 2u );
    float delta = bb * bb - a * cc;
    if( delta <= FLT_EPS ) return false;
    float inva = 1.0 / a, sd = sqrt( delta );
    float t = ( -bb - sd ) * inva;
    float z = r.o.z + t * r.d.z;
    bool hit = false;
    if( z >= zmin && z <= zmax && t < tMax ) { hit = true; tOut = t; }
    if( !hit )
    {
        float t1 = ( -bb + sd ) * inva;
        float z1 = r.o.z + t1 * r.d.z;
        if( z1 > zmin && z1 < zmax && t1 < tMax ) { hit = true; tOut = t1; }
    }
    if( hit )
    {
        vec2 hp = rayAt( r, tOut ).xy;
        nOut = vec3( -( hp - c ) * F( b + 3u ), 0.0 );
    }
    return hit;
}

// ---------------------------------------------------------------- TRUNCATED_CONE
// datos: center(2) rMin slope zMin zMax
bool coneIntersect( uint o, Ray r, float tMax, out float tOut, out vec3 nOut )
{
    tOut = 0.0; nOut = vec3( 0.0 );
    uint b = o + OBJ_DATA;
    vec2 c = F2( b );
    float r0 = F( b + 2u ), k = F( b + 3u ), zMin = F( b + 4u ), zMax = F( b + 5u );
    vec3 oc = vec3( r.o.xy - c, r.o.z - zMin );
    float rr = r0 + k * oc.z;
    float a  = r.d.x * r.d.x + r.d.y * r.d.y - k * k * r.d.z * r.d.z;
    float bb = oc.x * r.d.x + oc.y * r.d.y - k * rr * r.d.z;
    float cc = oc.x * oc.x + oc.y * oc.y - rr * rr;
    float disc = bb * bb - a * cc;
    if( disc < 0.0 ) return false;
    float sq = sqrt( disc );
    for( int i = 0; i < 2; ++i )
    {
        float t;
        if( abs( a ) < 1e-10 )
        {
            if( abs( bb ) < 1e-10 || i == 1 ) continue;
            t = -cc / ( 2.0 * bb );
        }
        else
        {
            t = ( -bb + ( i == 0 ? -sq : sq ) ) / a;
        }
        if( t <= 0.0 || t >= tMax ) continue;
        float z = r.o.z + t * r.d.z;
        if( z < zMin || z > zMax ) continue;
        tOut = t;
        vec3 hp = rayAt( r, t );
        float hr = r0 + k * ( z - zMin );
        if( hr > 1e-6 )
            nOut = normalize( vec3( -( hp.xy - c ) / hr, k / sqrt( 1.0 + k * k ) ) );
        else
            nOut = vec3( 0.0, 0.0, -1.0 );
        return true;
    }
    return false;
}

// ---------------------------------------------------------------- ROUND_SEGMENT (3D)
// datos: segStart(2) segEnd(2) centerL(3) centerR(3) dirL(3) dirR(3) r r2 invR seglen2
bool rsegIntersect( uint o, Ray r, float tMax, out float tOut, out vec3 nOut )
{
    tOut = 0.0; nOut = vec3( 0.0 );
    uint b = o + OBJ_DATA;
    float zmin = F( o + 7u ), zmax = F( o + 10u );
    vec2 sS = F2( b ), sE = F2( b + 2u );
    float rad2 = F( b + 17u ), invR = F( b + 18u ), sl2 = F( b + 19u );

    float zPlane = r.neg.z ? zmax : zmin;
    float tP = ( zPlane - r.o.z ) * r.invD.z;
    if( tP >= tMax || tP < FLT_EPS ) return false;
    vec2 p2 = r.o.xy + r.d.xy * tP;
    RaySeg2 seg = makeRaySeg2( sS, sE );
    if( rs2DistToPointSq( seg, p2 ) <= rad2 )
    {
        tOut = tP; nOut = vec3( 0.0, 0.0, r.neg.z ? 1.0 : -1.0 );
        return true;
    }

    vec3 dR = F3( b + 13u ), dL = F3( b + 10u );
    vec3 cR = F3( b + 7u ),  cL = F3( b + 4u );
    float ndr = dot( dR, r.d );
    vec3  pd = dR, pc = cR;
    if( !( ndr < 0.0 ) ) { ndr = dot( dL, r.d ); pd = dL; pc = cL; }
    if( ndr < 0.0 )
    {
        float t = dot( pd, pc - r.o ) / ndr;
        if( t > 0.0 )
        {
            vec3 hp = rayAt( r, t );
            vec3 v  = hp - pc;
            if( dot( v, v ) <= sl2 && hp.z >= zmin && hp.z <= zmax )
            {
                if( t < tMax ) { tOut = t; nOut = vec3( pd.xy, 0.0 ); return true; }
                return false;
            }
        }
    }

    float a = dot( r.d.xy, r.d.xy );
    for( int e = 0; e < 2; ++e )
    {
        vec2  cc = ( e == 0 ) ? sS : sE;
        vec2  oc = r.o.xy - cc;
        float bb = dot( r.d.xy, oc );
        float c0 = dot( oc, oc ) - rad2;
        float delta = bb * bb - a * c0;
        if( delta > FLT_EPS )
        {
            float t = ( -bb - sqrt( delta ) ) / a;
            float z = r.o.z + t * r.d.z;
            if( z >= zmin && z <= zmax )
            {
                if( t < tMax )
                {
                    tOut = t;
                    nOut = vec3( ( rayAt( r, t ).xy - cc ) * invR, 0.0 );
                    return true;
                }
                return false;
            }
        }
    }
    return false;
}

// ---------------------------------------------------------------- XY_PLANE
// datos: center(3) xsize ysize
bool planeIntersect( uint o, Ray r, float tMax, out float tOut, out vec3 nOut )
{
    tOut = 0.0; nOut = vec3( 0.0 );
    uint b = o + OBJ_DATA;
    vec3 c = F3( b );
    float t = ( c.z - r.o.z ) * r.invD.z;
    if( t < FLT_EPS || t >= tMax ) return false;
    float u = t * r.d.x + r.o.x - c.x;
    if( u < -F( b + 3u ) || u > F( b + 3u ) ) return false;
    float v = t * r.d.y + r.o.y - c.y;
    if( v < -F( b + 4u ) || v > F( b + 4u ) ) return false;
    tOut = t;
    nOut = vec3( 0.0, 0.0, r.neg.z ? 1.0 : -1.0 );
    return true;
}

// ---------------------------------------------------------------- DUMMY_BLOCK
bool dummyIntersect( uint o, Ray r, float tMax, out float tOut, out vec3 nOut )
{
    tOut = 0.0; nOut = vec3( 0.0 );
    float t;
    if( !bboxEntry( objBMin( o ), objBMax( o ), r, t ) ) return false;
    if( t < tMax )
    {
        tOut = t;
        nOut = vec3( 0.0, 0.0, r.neg.z ? 1.0 : -1.0 );
        return true;
    }
    return false;
}

// ---------------------------------------------------------------- despachador
bool objHit( uint o, Ray r, float tMax, bool anyHit, out float t, out vec3 n, out vec2 uv )
{
    t = 0.0; n = vec3( 0.0 ); uv = vec2( 0.0 );
    switch( D[o] )
    {
    case T3_TRIANGLE:
        if( triIntersect( o, r, tMax, t, uv ) ) { n = triNormal( o, uv ); return true; }
        return false;
    case T3_LAYER:    return layerHit( o, r, tMax, anyHit, t, n );
    case T3_CYLINDER: return cylIntersect( o, r, tMax, t, n );
    case T3_CONE:     return coneIntersect( o, r, tMax, t, n );
    case T3_ROUNDSEG: return rsegIntersect( o, r, tMax, t, n );
    case T3_PLANE:    return planeIntersect( o, r, tMax, t, n );
    case T3_DUMMY:    return dummyIntersect( o, r, tMax, t, n );
    }
    return false;
}

bool matCastShadows( uint m );

// ---------------------------------------------------------------- BVH (layout de LinearBVHNode)
// Nodo = 2 × vec4: [min.xyz, offset(int)] [max.xyz, nPrim | axis << 16]
// Prims[i] = offset del objeto en D[] (mismo orden que BVH_PBRT::m_primitives)
//
// BVH_PBRT::Intersect (anyHit = false) e IntersectP (anyHit = true, solo objetos que proyectan
// sombra). Debe llamarse desde UN solo sitio del shader (ver tracePrimary en shading.glsl).
bool traverse( Ray r, float tMax, bool anyHit, out Hit h )
{
    h.t = tMax; h.P = vec3( 0.0 ); h.N = vec3( 0.0 ); h.uv = vec2( 0.0 ); h.obj = 0u;
    h.found = false;
    if( uNumNodes == 0 ) return false;

    int stack[32];   // local; en memoria compartida era más lento en la RTX 3060
    int sp = 0, cur = 0;
    for( ;; )
    {
        vec4 n0 = nodes[2 * cur], n1 = nodes[2 * cur + 1];
        float tb;
        if( bboxEntry( n0.xyz, n1.xyz, r, tb ) && tb < h.t )
        {
            uint meta = floatBitsToUint( n1.w );
            int  nPrim = int( meta & 0xffffu );
            int  off   = floatBitsToInt( n0.w );
            if( nPrim > 0 )
            {
                for( int i = 0; i < nPrim; ++i )
                {
                    uint o = prims[off + i];
                    if( anyHit && !matCastShadows( D[o + 1u] ) ) continue;
                    float t; vec3 nn; vec2 uv;
                    if( objHit( o, r, h.t, anyHit, t, nn, uv ) )
                    {
                        h.found = true;
                        if( anyHit ) return true;
                        h.t = t; h.N = nn; h.uv = uv; h.obj = o;
                    }
                }
            }
            else if( sp < 31 )
            {
                int axis = int( ( meta >> 16 ) & 0xffu );
                if( r.neg[axis] ) { stack[sp++] = cur + 1; cur = off; }
                else              { stack[sp++] = off;     cur = cur + 1; }
                continue;
            }
        }
        if( sp == 0 ) break;
        cur = stack[--sp];
    }
    if( h.found ) h.P = rayAt( r, h.t );
    return h.found;
}
