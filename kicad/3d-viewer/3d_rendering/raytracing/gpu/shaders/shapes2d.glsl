// ---------------------------------------------------------------------------------------------
// shapes2d.glsl — port 1:1 de 3d-viewer/3d_rendering/raytracing/shapes2D/*.cpp
// Las formas viven en el SSBO de datos D[] (uint), floats con uintBitsToFloat.
// Registro: D[o] = tipo (S2_*), luego los campos de cada tipo (ver rt_gpu_scene.cpp).
// ---------------------------------------------------------------------------------------------

const uint S2_CIRCLE   = 0u;   // center.xy, r, r2
const uint S2_CSG      = 1u;   // offA, nB, offB[nB]
const uint S2_POLYGON  = 2u;   // nOpen, nOuters, nHoles, open[nOpen]*8f, contours (n, n*4f)...
const uint S2_DUMMY    = 3u;   // bbox min.xy max.xy
const uint S2_POLY4PT  = 4u;   // seg[4]*2f, slope[4]*2f, normal[4]*2f
const uint S2_RING     = 5u;   // center.xy, rIn, rOut, rIn2, rOut2
const uint S2_ROUNDSEG = 6u;   // seg.start, seg.end, lS, lEmS, lDir, rS, rEmS, rDir, r, r2
const uint S2_TRIANGLE = 7u;   // p3.xy, invDen, p2y-p3y, p3x-p2x, p3y-p1y, p1x-p3x

float F( uint i )  { return uintBitsToFloat( D[i] ); }
vec2  F2( uint i ) { return vec2( F( i ), F( i + 1u ) ); }
vec3  F3( uint i ) { return vec3( F( i ), F( i + 1u ), F( i + 2u ) ); }

const float FLT_EPS = 1.1920929e-07;
const float FLT_BIG = 3.4028233e+38;   // NextFloatDown( FLT_MAX )

struct RaySeg2
{
    vec2  start;
    vec2  end;
    vec2  ems;      // end - start
    vec2  dir;
    float len;
    float dotEms;
};

RaySeg2 makeRaySeg2( vec2 s, vec2 e )
{
    RaySeg2 r;
    r.start  = s;
    r.end    = e;
    r.ems    = e - s;
    r.len    = length( r.ems );
    r.dir    = r.len > 0.0 ? r.ems / r.len : vec2( 0.0 );
    r.dotEms = dot( r.ems, r.ems );
    return r;
}

vec2 rs2AtN( RaySeg2 r, float t ) { return r.start + r.ems * t; }
vec2 rs2At( RaySeg2 r, float t )  { return r.start + r.dir * t; }

bool rs2IntersectSegment( RaySeg2 r, vec2 aStart, vec2 aEms, out float outT )
{
    outT = 0.0;
    float rxs = r.ems.x * aEms.y - r.ems.y * aEms.x;
    if( abs( rxs ) > FLT_EPS )
    {
        float inv = 1.0 / rxs;
        vec2  pq  = aStart - r.start;
        float t   = ( pq.x * aEms.y - pq.y * aEms.x ) * inv;
        if( t < 0.0 || t > 1.0 ) return false;
        float u = ( pq.x * r.ems.y - pq.y * r.ems.x ) * inv;
        if( u < 0.0 || u > 1.0 ) return false;
        outT = t;
        return true;
    }
    return false;
}

float rs2DistToPointSq( RaySeg2 r, vec2 p0 )
{
    vec2  p  = p0 - r.start;
    float c1 = dot( p, r.ems );
    if( c1 < FLT_EPS ) return dot( p, p );
    if( r.dotEms <= c1 ) p = p0 - r.end;
    else                 p = p0 - ( r.start + r.ems * ( c1 / r.dotEms ) );
    return dot( p, p );
}

bool rs2IntersectCircle( RaySeg2 r, vec2 c, float rad, out float t0, out float t1,
                         out vec2 n0, out vec2 n1 )
{
    t0 = 0.0; t1 = 0.0; n0 = vec2( 0.0 ); n1 = vec2( 0.0 );
    float qx = r.start.x - c.x, qy = r.start.y - c.y;
    float qd = qx * r.dir.x + qy * r.dir.y;
    float qq = qx * qx + qy * qy;
    float disc2 = qd * qd - ( qq - rad * rad );
    if( disc2 < FLT_EPS ) return false;
    float disc = sqrt( disc2 );
    float a = -qd - disc, b = -qd + disc;
    if( ( a < 0.0 || a > r.len ) && ( b < 0.0 || b > r.len ) ) return false;
    t0 = a / r.len;
    t1 = b / r.len;
    n0 = ( rs2At( r, a ) - c ) / rad;
    n1 = ( rs2At( r, b ) - c ) / rad;
    return true;
}

// ---- FILLED_CIRCLE_2D ----
bool circleInside( uint o, vec2 p )
{
    vec2 v = F2( o + 1u ) - p;
    return dot( v, v ) <= F( o + 4u );
}

bool circleIntersect( uint o, RaySeg2 r, out float outT, out vec2 outN )
{
    outT = 0.0; outN = vec2( 0.0 );
    vec2  c  = F2( o + 1u );
    float qx = r.start.x - c.x, qy = r.start.y - c.y;
    float qd = qx * r.dir.x + qy * r.dir.y;
    float qq = qx * qx + qy * qy;
    float disc2 = qd * qd - ( qq - F( o + 4u ) );
    if( disc2 < FLT_EPS ) return false;
    float disc = sqrt( disc2 );
    float t1 = -qd - disc, t2 = -qd + disc, t;
    if( t1 > 0.0 && t1 < r.len )      t = t1;
    else if( t2 > 0.0 && t2 < r.len ) t = t2;
    else return false;
    outT = t / r.len;
    outN = ( rs2At( r, t ) - c ) / F( o + 3u );
    return true;
}

// ---- RING_2D ----
bool ringInside( uint o, vec2 p )
{
    vec2  v = F2( o + 1u ) - p;
    float d = dot( v, v );
    return d <= F( o + 6u ) && d >= F( o + 5u );
}

bool ringIntersect( uint o, RaySeg2 r, out float outT, out vec2 outN )
{
    outT = 0.0; outN = vec2( 0.0 );
    vec2  c  = F2( o + 1u );
    float qx = r.start.x - c.x, qy = r.start.y - c.y;
    float qd = qx * r.dir.x + qy * r.dir.y;
    float qq = qx * qx + qy * qy;
    float d2 = qd * qd - qq;
    float d2o = d2 + F( o + 6u );
    if( d2o < FLT_EPS ) return false;
    float t = -qd - sqrt( d2o );
    if( t > FLT_EPS && t < r.len )
    {
        outN = ( rs2At( r, t ) - c ) / F( o + 4u );
    }
    else
    {
        float d2i = d2 + F( o + 5u );
        if( d2i <= FLT_EPS ) return false;
        float t2 = -qd + sqrt( d2i );
        if( !( t2 > FLT_EPS && t2 < r.len ) ) return false;
        t    = t2;
        outN = ( c - rs2At( r, t2 ) ) / F( o + 3u );
    }
    outT = t / r.len;
    return true;
}

// ---- TRIANGLE_2D ----  (su Intersect devuelve siempre false en KiCad)
bool tri2Inside( uint o, vec2 p )
{
    vec2  q   = p - F2( o + 1u );
    float inv = F( o + 3u );
    float a = ( F( o + 4u ) * q.x + F( o + 5u ) * q.y ) * inv;
    if( 0.0 > a || a > 1.0 ) return false;
    float b = ( F( o + 6u ) * q.x + F( o + 7u ) * q.y ) * inv;
    if( 0.0 > b || b > 1.0 ) return false;
    float c = 1.0 - a - b;
    return 0.0 <= c && c <= 1.0;
}

// ---- POLYGON_4PT_2D ----
bool poly4Inside( uint o, vec2 p )
{
    bool odd = false;
    uint j = 3u;
    for( uint i = 0u; i < 4u; j = i++ )
    {
        vec2 pi = F2( o + 1u + 2u * i ), pj = F2( o + 1u + 2u * j );
        if( ( pi.y <= p.y && pj.y >= p.y ) || ( pj.y <= p.y && pi.y >= p.y ) )
        {
            if( pi.x <= p.x || pj.x <= p.x )
                odd = odd != ( pi.x + ( p.y - pi.y ) / ( pj.y - pi.y ) * ( pj.x - pi.x ) < p.x );
        }
    }
    return odd;
}

bool poly4Intersect( uint o, RaySeg2 r, out float outT, out vec2 outN )
{
    outT = 0.0; outN = vec2( 0.0 );
    bool  hit = false;
    uint  idx = 0u;
    float best = 0.0;
    for( uint i = 0u; i < 4u; i++ )
    {
        float t;
        if( rs2IntersectSegment( r, F2( o + 1u + 2u * i ), F2( o + 9u + 2u * i ), t ) )
        {
            if( !hit || t < best ) { hit = true; idx = i; best = t; }
        }
    }
    if( hit ) { outT = best; outN = F2( o + 17u + 2u * idx ); }
    return hit;
}

// ---- ROUND_SEGMENT_2D ----
RaySeg2 roundSegSeg( uint o ) { return makeRaySeg2( F2( o + 1u ), F2( o + 3u ) ); }

bool roundSegInside( uint o, vec2 p )
{
    return rs2DistToPointSq( roundSegSeg( o ), p ) <= F( o + 18u );
}

bool roundSegIntersect( uint o, RaySeg2 r, out float outT, out vec2 outN )
{
    outT = 0.0; outN = vec2( 0.0 );
    bool sIn = roundSegInside( o, r.start );
    bool eIn = roundSegInside( o, r.end );
    if( sIn && eIn ) return false;

    RaySeg2 seg = roundSegSeg( o );
    float   rad = F( o + 17u );
    bool  hit = false;
    float tC = FLT_BIG, tF = FLT_BIG;
    vec2  nC = vec2( 0.0 ), nF = vec2( 0.0 );

    float tl;
    if( rs2IntersectSegment( r, F2( o + 5u ), F2( o + 7u ), tl ) )
    {
        vec2 ld = F2( o + 9u );
        hit = true; tC = tl; tF = tl; nC = vec2( -ld.y, ld.x ); nF = nC;
    }
    float tr;
    if( rs2IntersectSegment( r, F2( o + 11u ), F2( o + 13u ), tr ) )
    {
        vec2 rd = F2( o + 15u );
        vec2 n  = vec2( -rd.y, rd.x );
        if( !sIn ) { if( !hit || tr < tC ) { tC = tr; nC = n; } }
        else       { if( !hit || tr > tF ) { tF = tr; nF = n; } }
        hit = true;
    }
    for( int k = 0; k < 2; ++k )
    {
        vec2 cc = ( k == 0 ) ? seg.start : seg.end;
        float t0, t1; vec2 n0, n1;
        if( rs2IntersectCircle( r, cc, rad, t0, t1, n0, n1 ) )
        {
            if( t0 > 0.0 )
            {
                if( !sIn ) { if( !hit || t0 < tC ) { tC = t0; nC = n0; } }
                else       { if( !hit || t1 > tF ) { tF = t1; nF = n1; } }
            }
            else
            {
                if( !hit || t1 > tF ) { tF = t1; nF = n1; }
            }
            hit = true;
        }
    }
    if( hit )
    {
        if( !sIn ) { outT = tC; outN = nC; }
        else       { outT = tF; outN = -nF; }
    }
    return hit;
}

// ---- POLYGON_2D ----
// open segment = start.xy, slope.xy, normalStart.xy, normalEnd.xy (8 floats)
// contorno     = n, luego n × (start.xy, invJYmIY, JXmIX)
uint polyContoursStart( uint o ) { return o + 4u + D[o + 1u] * 8u; }

bool polyContourInside( uint c, vec2 p )
{
    uint n = D[c];
    bool odd = false;
    uint j = n - 1u;
    for( uint i = 0u; i < n; j = i++ )
    {
        uint  bi = c + 1u + 4u * i, bj = c + 1u + 4u * j;
        float iy = F( bi + 1u ), jy = F( bj + 1u );
        if( ( iy <= p.y && jy >= p.y ) || ( jy <= p.y && iy >= p.y ) )
        {
            float ix = F( bi ), jx = F( bj );
            if( ix <= p.x || jx <= p.x )
                odd = odd != ( ix + ( p.y - iy ) * F( bi + 2u ) * F( bi + 3u ) < p.x );
        }
    }
    return odd;
}

bool polyInside( uint o, vec2 p )
{
    // Un único bucle sobre todos los contornos (outers y luego holes, en el orden del buffer) para
    // que polyContourInside() se expanda una sola vez. Resultado = dentro de algún outer y de
    // ningún hole (igual que POLYGON_2D::IsPointInside, que mira primero los holes).
    uint nOuters = D[o + 2u], nTotal = nOuters + D[o + 3u];
    uint c = polyContoursStart( o );
    bool inOuter = false;
    for( uint i = 0u; i < nTotal; ++i )
    {
        bool isHole = i >= nOuters;
        if( D[c] >= 3u && ( isHole || !inOuter ) && polyContourInside( c, p ) )
        {
            if( isHole ) return false;
            inOuter = true;
        }
        c += 1u + D[c] * 4u;
    }
    return inOuter;
}

bool polyIntersect( uint o, RaySeg2 r, out float outT, out vec2 outN )
{
    outT = 0.0; outN = vec2( 0.0 );
    uint  nOpen = D[o + 1u];
    int   hitIdx = -1;
    float hitU = 0.0, tMin = 0.0;
    for( uint i = 0u; i < nOpen; ++i )
    {
        uint b = o + 4u + 8u * i;
        vec2 s = F2( b + 2u ), q = F2( b );
        float rxs = r.ems.x * s.y - r.ems.y * s.x;
        if( abs( rxs ) > FLT_EPS )
        {
            float inv = 1.0 / rxs;
            vec2  pq  = q - r.start;
            float t   = ( pq.x * s.y - pq.y * s.x ) * inv;
            if( t < 0.0 || t > 1.0 ) continue;
            float u = ( pq.x * r.ems.y - pq.y * r.ems.x ) * inv;
            if( u < 0.0 || u > 1.0 ) continue;
            if( hitIdx == -1 || t <= tMin ) { tMin = t; hitIdx = int( i ); hitU = u; }
        }
    }
    if( hitIdx >= 0 )
    {
        uint b = o + 4u + 8u * uint( hitIdx );
        outT = tMin;
        outN = normalize( F2( b + 4u ) * hitU + F2( b + 6u ) * ( 1.0 - hitU ) );
        return true;
    }
    return false;
}

// ---- DUMMY_BLOCK_2D (bloque completamente dentro de un polígono) ----
bool dummy2Inside( uint o, vec2 p )
{
    vec2 mn = F2( o + 1u ), mx = F2( o + 3u );
    return p.x >= mn.x && p.x <= mx.x && p.y >= mn.y && p.y <= mx.y;
}

// ---- despachadores sin CSG (GLSL no admite recursión) ----
bool shape2InsideBasic( uint o, vec2 p )
{
    switch( D[o] )
    {
    case S2_CIRCLE:   return circleInside( o, p );
    case S2_POLYGON:  return polyInside( o, p );
    case S2_DUMMY:    return dummy2Inside( o, p );
    case S2_POLY4PT:  return poly4Inside( o, p );
    case S2_RING:     return ringInside( o, p );
    case S2_ROUNDSEG: return roundSegInside( o, p );
    case S2_TRIANGLE: return tri2Inside( o, p );
    }
    return false;
}

bool shape2IntersectBasic( uint o, RaySeg2 r, out float outT, out vec2 outN )
{
    outT = 0.0; outN = vec2( 0.0 );
    switch( D[o] )
    {
    case S2_CIRCLE:   return circleIntersect( o, r, outT, outN );
    case S2_POLYGON:  return polyIntersect( o, r, outT, outN );
    case S2_POLY4PT:  return poly4Intersect( o, r, outT, outN );
    case S2_RING:     return ringIntersect( o, r, outT, outN );
    case S2_ROUNDSEG: return roundSegIntersect( o, r, outT, outN );
    }
    return false;   // TRIANGLE y DUMMY: Intersect() == false en KiCad
}

// ---- LAYER_ITEM_2D (CSG: A menos la lista B) ----
// Las GPU expanden todas las funciones en línea: shape2InsideBasic y shape2IntersectBasic deben
// aparecer una sola vez cada una. Por eso CSG y no-CSG comparten el mismo bucle.
//
// Rejilla (rt_gpu_scene.cpp, writeCsgGrid) tras offB[]: g = o+3+nB →
//   gx, gy, minX, minY, invCellX, invCellY, cellStart[gx*gy+1], items[] (índices en offB)
// Con gx == 0 se recorre la lista B completa.

// Lista de candidatos B para el punto p: devuelve el nº y deja en listOff el inicio de los
// índices (o UINT_MAX si hay que recorrer offB directamente).
uint csgCandidates( uint o, vec2 p, out uint listOff )
{
    uint nB = D[o + 2u];
    uint g  = o + 3u + nB;
    uint gx = D[g], gy = D[g + 1u];
    if( gx == 0u ) { listOff = 0xFFFFFFFFu; return nB; }
    vec2 c  = ( p - F2( g + 2u ) ) * F2( g + 4u );
    uint cx = uint( clamp( int( floor( c.x ) ), 0, int( gx ) - 1 ) );
    uint cy = uint( clamp( int( floor( c.y ) ), 0, int( gy ) - 1 ) );
    uint cs = g + 6u;
    uint cell = cy * gx + cx;
    uint a = D[cs + cell], b = D[cs + cell + 1u];
    listOff = cs + gx * gy + 1u + a;
    // fuera de la caja del item: ninguna B puede contener p
    if( c.x < 0.0 || c.y < 0.0 || c.x >= float( gx ) || c.y >= float( gy ) ) return 0u;
    return b - a;
}

uint csgB( uint o, uint listOff, uint j )
{
    return D[o + 3u + ( listOff == 0xFFFFFFFFu ? j : D[listOff + j] )];
}

bool shape2Inside( uint o, vec2 p )
{
    bool csg = D[o] == S2_CSG;
    uint listOff = 0xFFFFFFFFu;
    uint n = csg ? 1u + csgCandidates( o, p, listOff ) : 1u;
    for( uint i = 0u; i < n; ++i )
    {
        uint s = !csg ? o : ( i == 0u ? D[o + 1u] : csgB( o, listOff, i - 1u ) );
        bool ins = shape2InsideBasic( s, p );
        if( i == 0u ) { if( !ins ) return false; }
        else if( ins ) return false;
    }
    return true;
}

// LAYER_ITEM_2D::Intersect para CSG; para el resto equivale a la Intersect de la forma.
bool shape2Intersect( uint o, RaySeg2 seg, out float outT, out vec2 outN )
{
    outT = 0.0; outN = vec2( 0.0 );
    bool csg  = D[o] == S2_CSG;
    uint nB   = csg ? D[o + 2u] : 0u;
    uint offA = csg ? D[o + 1u] : o;
    if( csg && D[offA] == S2_DUMMY ) return false;

    vec2    pos = seg.start;
    vec2    nrm = vec2( 0.0 );
    RaySeg2 cur = seg;
    bool    crossedPass = false;

    // paso 0 = A; luego hasta 2·nB pasadas, cada una sobre los B candidatos de la celda de pos
    uint listOff = 0xFFFFFFFFu;
    uint nCand = 0u;
    uint k = 0u;
    uint passes = 0u;
    uint maxSteps = 1u + 2u * nB * max( nB, 1u );
    for( uint step = 0u; step < maxSteps; ++step )
    {
        bool isA = step == 0u;
        uint s = offA;
        if( !isA )
        {
            if( k >= nCand )
            {
                // nueva pasada
                if( passes > 0u && !crossedPass ) break;
                if( passes >= 2u * nB ) break;
                passes++;
                crossedPass = false;
                nCand = csgCandidates( o, pos, listOff );
                k = 0u;
                if( nCand == 0u ) break;
            }
            s = csgB( o, listOff, k );
            k++;
        }

        // no-CSG: KiCad llama directamente a Intersect de la forma, sin mirar si está dentro
        bool ins  = csg ? shape2InsideBasic( s, isA ? seg.start : pos ) : false;
        bool need = isA ? !ins : ins;
        if( !need ) continue;

        float tt; vec2 tn;
        if( !shape2IntersectBasic( s, cur, tt, tn ) ) return false;

        if( !csg ) { outT = tt; outN = tn; return true; }

        if( isA )
        {
            nrm = tn;
            pos = rs2AtN( seg, tt + 0.003 );
            cur = makeRaySeg2( pos, seg.end );
        }
        else if( tt > FLT_EPS )
        {
            crossedPass = true;
            pos = rs2AtN( cur, min( tt + 0.0001, 1.0 ) );
            cur = makeRaySeg2( pos, seg.end );
            nrm = -tn;
        }
    }
    outN = nrm;
    outT = min( max( length( pos - seg.start ) / seg.len, 0.0 ), 1.0 );
    return true;
}
