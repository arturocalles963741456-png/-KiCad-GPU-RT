// ---------------------------------------------------------------------------------------------
// kernels.glsl — etapas del raytracer GPU. Cada programa define uno de:
//   KERNEL_GEN    rayo de cámara de la muestra uSample → nivel 0 (y borra el acumulado si es la 1ª)
//   KERNEL_TRACE  recorre el BVH para los rayos del nivel; completa el peso con la t del impacto
//   KERNEL_LOCAL  parte local de shadeHit (luces + sombras, recortada a 1.0) → acumulado
//   KERNEL_SPAWN  reflexiones / refracciones → siguiente nivel; fallos → fondo
//   KERNEL_FINAL  acumulado / nº de muestras → sRGB → imagen
// Juntas equivalen a RENDER_3D_RAYTRACE_BASE::shadeHit (ver shading.glsl para las fórmulas).
// ---------------------------------------------------------------------------------------------

bool pixelInfo( out ivec2 px, out uint idx )
{
    ivec2 lp = ivec2( gl_GlobalInvocationID.xy );
    px = ivec2( 0 ); idx = 0u;
    if( lp.x >= uTileSize.x || lp.y >= uTileSize.y ) return false;
    px = uTileOrigin + lp * uPreviewScale;
    if( px.x >= uSize.x || px.y >= uSize.y ) return false;
    idx = uint( lp.y * uTileSize.x + lp.x );
    return true;
}

vec3 bgAt( ivec2 px )
{
    float posY = float( px.y ) / float( uSize.y );
    return uBgTop * posY + uBgBot * ( 1.0 - posY );
}

uint slotOf( uint idx, int i ) { return ( idx * uint( uSlots ) + uint( i ) ); }

uint packFlags( uint level, int kind, bool inside, bool testShadow )
{
    return ( level & 0xFFu ) | ( uint( kind ) << 8 ) | ( inside ? 1024u : 0u )
           | ( testShadow ? 2048u : 0u );
}

void seedRng( ivec2 px, uint salt )
{
    g_rng = pcg( uint( px.x ) * 1973u + uint( px.y ) * 9277u + uSeed * 26699u
                 + uint( uSample ) * 7919u + salt * 104729u ) | 1u;
}

// Rayo leído de un buffer de estado
struct SlotRay
{
    vec3 o, d, w, absorb;
    uint level;
    int  kind;
    bool inside, testShadow;
};

SlotRay readRayIn( uint s )
{
    vec4 a = raysIn[4u * s], b = raysIn[4u * s + 1u], c = raysIn[4u * s + 2u],
         e = raysIn[4u * s + 3u];
    uint f = floatBitsToUint( a.w );
    SlotRay r;
    r.o = a.xyz; r.d = b.xyz; r.w = c.xyz; r.absorb = e.xyz;
    r.level = f & 0xFFu; r.kind = int( ( f >> 8 ) & 3u );
    r.inside = ( f & 1024u ) != 0u; r.testShadow = ( f & 2048u ) != 0u;
    return r;
}

void writeRayOut( uint s, vec3 o, vec3 d, vec3 w, vec3 absorb, uint flags )
{
    raysOut[4u * s]      = vec4( o, uintBitsToFloat( flags ) );
    raysOut[4u * s + 1u] = vec4( d, 0.0 );
    raysOut[4u * s + 2u] = vec4( w, 0.0 );
    raysOut[4u * s + 3u] = vec4( absorb, 0.0 );
}

struct SlotHit
{
    bool  found;
    float t;
    uint  obj;
    vec2  uv;
    vec3  N, P;
};

SlotHit readHit( uint s )
{
    vec4 a = hits[3u * s], b = hits[3u * s + 1u], c = hits[3u * s + 2u];
    SlotHit h;
    h.found = a.x >= 0.0; h.t = a.x; h.obj = floatBitsToUint( a.y ); h.uv = a.zw;
    h.N = b.xyz; h.P = c.xyz;
    return h;
}

// Rama de refracción de un impacto (la usan LOCAL y SPAWN con la misma fórmula)
bool refractionBranch( SlotRay r, SlotHit h, uint m, out float T, out bool refrOk, out vec3 refrDir )
{
    T = F( h.obj + 11u );
    refrOk = false; refrDir = vec3( 0.0 );
    bool doRefr = uPreview == 0 && T > 0.0 && uRefractions != 0 && r.level < D[m + 16u];
    if( !doRefr ) return false;
    const float airIndex = 1.000293, glassIndex = 1.49;
    float ratio = r.inside ? glassIndex / airIndex : airIndex / glassIndex;
    float cosI = -dot( h.N, r.d );
    float sin2T = ratio * ratio * max( 0.0, 1.0 - cosI * cosI );
    if( sin2T < 1.0 )
    {
        refrOk = true;
        refrDir = normalize( ratio * r.d + ( ratio * cosI - sqrt( 1.0 - sin2T ) ) * h.N );
    }
    return true;
}

void addAccum( ivec2 px, vec3 c )
{
    if( c == vec3( 0.0 ) ) return;
    vec4 a = imageLoad( accumImage, px );
    imageStore( accumImage, px, vec4( a.rgb + c, 1.0 ) );
}

// ============================================================================================
#ifdef KERNEL_GEN
// CAMERA::MakeRay( SFVEC2F ): los NDC se interpolan linealmente → fórmula continua
Ray cameraRay( vec2 winPos )
{
    vec2 ndc = 2.0 * ( winPos + 0.5 ) / vec2( uSize ) - 1.0;
    vec3 o = uCamNC + uCamHalfUp * ndc.y + uCamHalfRight * ndc.x;
    vec3 d = uOrtho != 0 ? ( -uCamDir + vec3( FLT_EPS ) ) : normalize( o - uCamPos );
    return makeRay( o, d );
}

void main()
{
    ivec2 px; uint idx;
    if( !pixelInfo( px, idx ) ) return;
    if( uSample == 0 ) imageStore( accumImage, px, vec4( 0.0 ) );

    // Mismas posiciones que renderBlockTracing: X0Y0 y, con AA, X1Y1, X1Y0, X0Y1 y X1Y1_half
    vec2 off = uDisp;
    if( uTemporal != 0 )    off = uJitter - 0.25;   // modo juego: subpíxel distinto en cada fotograma
    else if( uSample == 1 ) off = vec2( 0.5, 0.5 );
    else if( uSample == 2 ) off = vec2( 0.5 - uDisp.x, uDisp.y );
    else if( uSample == 3 ) off = vec2( uDisp.x, 0.5 - uDisp.y );
    else if( uSample == 4 ) off = vec2( 0.25 - uDisp.x, 0.25 - uDisp.y );

    Ray r = cameraRay( vec2( px ) + off );
    writeRayOut( slotOf( idx, 0 ), r.o, r.d, vec3( 1.0 ), vec3( 0.0 ),
                 packFlags( 0u, K_PRIMARY, false, uShadows != 0 ) );
    cntOut[idx] = 1u;
}
#endif

// ============================================================================================
#ifdef KERNEL_TRACE
void main()
{
    ivec2 px; uint idx;
    if( !pixelInfo( px, idx ) ) return;
    uint n = cntIn[idx];
    for( uint i = 0u; i < n; ++i )
    {
        uint    s = slotOf( idx, int( i ) );
        SlotRay sr = readRayIn( s );
        Ray     r = makeRay( sr.o, sr.d );
        Hit     h;
        if( traverse( r, FLT_INF, false, h ) )
        {
            finishHit( r, h );
            // peso definitivo: depende de la t de este impacto
            vec3 w = sr.w;
            if( sr.kind == K_REFL )      w *= 1.0 / ( 1.0 + 0.75 * h.t * h.t );
            else if( sr.kind == K_REFR ) w *= 1.0 / ( sr.absorb * h.t + 1.0 );
            raysIn[4u * s + 2u] = vec4( w, 0.0 );
            hits[3u * s]      = vec4( h.t, uintBitsToFloat( h.obj ), h.uv );
            hits[3u * s + 1u] = vec4( h.N, 0.0 );
            hits[3u * s + 2u] = vec4( h.P, 0.0 );
            if( sr.kind == K_PRIMARY && uSample == 0 )
            {
                imageStore( outNormalShadow, px, vec4( h.N, 1.0 ) );
                imageStore( outPosDepth, px, vec4( h.P, h.t ) );
            }
        }
        else
        {
            hits[3u * s] = vec4( -1.0, 0.0, 0.0, 0.0 );
            if( sr.kind == K_PRIMARY && uSample == 0 )
            {
                imageStore( outNormalShadow, px, vec4( 0.0, 0.0, 0.0, 1.0 ) );
                imageStore( outPosDepth, px, vec4( 0.0 ) );
            }
        }
    }
}
#endif

// ============================================================================================
#ifdef KERNEL_LOCAL
void main()
{
    ivec2 px; uint idx;
    if( !pixelInfo( px, idx ) ) return;
    seedRng( px, 1u );
    vec3 bg = bgAt( px );
    vec3 add = vec3( 0.0 );
    uint n = cntIn[idx];
    for( uint i = 0u; i < n; ++i )
    {
        uint    s = slotOf( idx, int( i ) );
        SlotHit h = readHit( s );
        if( !h.found ) continue;
        SlotRay sr = readRayIn( s );
        uint m = D[h.obj + 1u];
        if( sr.level > 7u ) { add += sr.w * ( matEmissive( m ) + matAmbient( m ) ); continue; }

        float T; bool refrOk; vec3 refrDir;
        float keep = 1.0;
        if( refractionBranch( sr, h, m, T, refrOk, refrDir ) )
        {
            keep = 1.0 - T;
            if( !refrOk ) add += sr.w * T * bg;   // reflexión total interna: fondo
        }

        vec3 diffuse = objDiffuse( h.obj, h.uv );
        vec3 hp = h.P + h.N * uHitOffset;
        vec3 col = matEmissive( m ) + matAmbient( m );

        // Modo juego: en vez de un rayo de sombra por luz, se suma la luz de todas las que
        // proyectan sombra (S) y se prueba UNA, elegida con probabilidad proporcional a su
        // aportación: col += S · V_j es insesgado y nunca supera S. La acumulación temporal
        // promedia el resultado (y el jitter del rayo da sombras suaves).
        bool  stoch = uStochastic != 0 && sr.testShadow;
        vec3  S = vec3( 0.0 );
        float sumL = 0.0;

        // Una sola llamada a traverse() en el kernel: el bucle de luces solo prepara los rayos
        // en modo exacto; en modo juego el rayo se traza después del bucle.
        for( int l = 0; l < uNumLights; ++l )
        {
            vec3 toL, lc; float dist;
            lightParams( l, hp, toL, lc, dist );
            float NdotL = dot( h.N, toL );
            if( NdotL < FLT_EPS ) continue;
            col += matAmbient( m );   // Shade() siempre suma el ambiente de la luz
            vec3 term = blinnPhongTerm( m, sr.d, h.N, NdotL, diffuse, toL, lc );
            bool casts = sr.testShadow && uLightCast[l] != 0;
            if( !casts ) { col += term; continue; }
            if( stoch )
            {
                S += term;
                sumL += dot( term, vec3( 0.2126, 0.7152, 0.0722 ) ) + 1e-6;
                continue;
            }
            // modo exacto (como KiCad): nivel > 0 un rayo duro; nivel 0 N muestras suaves
            int   ns  = sr.level > 0u ? 1 : max( uShadowSamples, 1 );
            float inc = 1.0 / float( ns );
            float att = 1.0;
            for( int k = 0; k < ns; ++k )
            {
                // modo juego: siempre con jitter (la acumulación temporal da la sombra suave)
                // modo juego quieto: con jitter (la acumulación da la sombra suave); moviendo: rayo
                // exacto, para que la sombra no tiemble entre fotogramas
                bool jit = k > 0 || ( uTemporal != 0 && uMoving == 0 );
                vec3 d = jit ? normalize( toL + randHemi() * uSpreadShadows ) : toL;
                Hit hs;
                if( traverse( makeRay( hp, d ), dist, true, hs ) ) att -= inc;
            }
            att = max( att, 0.0 );
            if( att > FLT_EPS ) col += att * term;
        }

        if( stoch && sumL > 0.0 )
        {
            // elegir la luz j con probabilidad ∝ luminancia de su término
            float u = rand01() * sumL;
            vec3  toJ = vec3( 0.0, 0.0, 1.0 );
            float distJ = FLT_INF;
            float acc = 0.0;
            for( int l = 0; l < uNumLights; ++l )
            {
                vec3 toL, lc; float dist;
                lightParams( l, hp, toL, lc, dist );
                float NdotL = dot( h.N, toL );
                if( NdotL < FLT_EPS || uLightCast[l] == 0 ) continue;
                vec3 term = blinnPhongTerm( m, sr.d, h.N, NdotL, diffuse, toL, lc );
                acc += dot( term, vec3( 0.2126, 0.7152, 0.0722 ) ) + 1e-6;
                toJ = toL; distJ = dist;
                if( acc >= u ) break;
            }
            vec3 d = normalize( toJ + randHemi() * uSpreadShadows );
            Hit hs;
            if( !traverse( makeRay( hp, d ), distJ, true, hs ) ) col += S;
        }

        add += sr.w * keep * min( col, vec3( 1.0 ) );
    }
    addAccum( px, add );
}
#endif

// ============================================================================================
#ifdef KERNEL_SPAWN
void main()
{
    ivec2 px; uint idx;
    if( !pixelInfo( px, idx ) ) return;
    seedRng( px, 2u );
    vec3 bg = bgAt( px );
    vec3 add = vec3( 0.0 );
    uint n = cntIn[idx];
    int  out_n = 0;
    for( uint i = 0u; i < n; ++i )
    {
        uint    s = slotOf( idx, int( i ) );
        SlotRay sr = readRayIn( s );
        SlotHit h = readHit( s );
        if( !h.found )
        {
            if( sr.kind != K_REFL ) add += sr.w * bg;   // primario o refracción sin impacto
            continue;                                   // reflexión sin impacto: nada
        }
        if( sr.level > 7u || uPreview != 0 ) continue;

        uint  m = D[h.obj + 1u];
        float T; bool refrOk; vec3 refrDir;
        bool  doRefr = refractionBranch( sr, h, m, T, refrOk, refrDir );
        float keep = doRefr ? 1.0 - T : 1.0;
        vec3  diffuse = objDiffuse( h.obj, h.uv );
        vec3  hp = h.P + h.N * uHitOffset;

        float refl = matReflection( m );
        if( refl > 0.0 && uReflections != 0 && sr.level < D[m + 15u] )
        {
            uint nR = max( D[m + 13u], 1u );
            if( uRayCap > 0 ) nR = min( nR, uint( uRayCap ) );
            vec3 rv = sr.d - 2.0 * dot( sr.d, h.N ) * h.N;
            vec3 pre = sr.w * keep * ( diffuse + matSpecular( m ) ) * refl / float( nR );
            for( uint j = 0u; j < nR && out_n < uSlots; ++j )
            {
                vec3 d = ( j == 0u ) ? rv : normalize( rv + randHemi() * uSpreadReflections );
                writeRayOut( slotOf( idx, out_n++ ), hp, d, pre, vec3( 0.0 ),
                             packFlags( sr.level + 1u, K_REFL, false, sr.testShadow ) );
            }
        }

        if( doRefr && refrOk )
        {
            uint nT = max( D[m + 14u], 1u );
            if( uRayCap > 0 ) nT = min( nT, uint( uRayCap ) );
            vec3 start = sr.o + sr.d * ( h.t + uRefrOffset );
            vec3 pre = sr.w * T / float( nT );
            vec3 ab = ( vec3( 1.0 ) - diffuse ) * ( 1.0 - T ) * matAbsorbance( m );
            for( uint j = 0u; j < nT && out_n < uSlots; ++j )
            {
                vec3 d = ( j == 0u ) ? refrDir : normalize( refrDir + randHemi() * uSpreadRefractions );
                writeRayOut( slotOf( idx, out_n++ ), start, d, pre, ab,
                             packFlags( sr.level + 1u, K_REFR, !sr.inside, false ) );
            }
        }
    }
    cntOut[idx] = uint( out_n );
    addAccum( px, add );
}
#endif

// ============================================================================================
#ifdef KERNEL_FINAL
vec3 linearToSRGB( vec3 c )
{
    c = clamp( c, 0.0, 1.0 );
    return mix( pow( c, vec3( 1.0 / 2.4 ) ) * 1.055 - 0.055, c * 12.92,
                lessThan( c, vec3( 0.0031308 ) ) );
}

// Proyecta un punto del mundo con una cámara → coordenadas de píxel (inversa de cameraRay).
// false si queda detrás de la cámara.
bool projectWith( vec3 P, vec3 nc, vec3 hr, vec3 hu, vec3 pos, vec3 dir, int ortho, out vec2 pix )
{
    pix = vec2( -1.0 );
    vec3 q = P;   // ortográfica: rayos paralelos, basta proyectar sobre el plano cercano
    if( ortho == 0 )
    {
        vec3  d = P - pos;
        float dd = dot( d, dir );
        if( dd <= 1e-6 ) return false;
        q = pos + d * ( dot( nc - pos, dir ) / dd );
    }
    vec3  v = q - nc;
    float x = dot( v, hr ) / dot( hr, hr );
    float y = dot( v, hu ) / dot( hu, hu );
    pix = ( vec2( x, y ) + 1.0 ) * 0.5 * vec2( uSize ) - 0.5;
    return true;
}

void main()
{
    ivec2 px; uint idx;
    if( !pixelInfo( px, idx ) ) return;
    vec3 c = imageLoad( accumImage, px ).rgb / float( uSample + 1 );

    if( uTemporal != 0 )
    {
        vec4  cur = imageLoad( outPosDepth, px );   // primer impacto: xyz, t (0 = fondo)
        bool  hitNow = cur.w > 0.0;
        vec4  hist = vec4( 0.0 );
        bool  ok = false;

        if( uHistoryValid != 0 )
        {
            if( hitNow )
            {
                // vector de movimiento (como el TAA de los juegos): dónde estaba el punto en el
                // fotograma anterior menos dónde está ahora; con la cámara quieta es 0
                vec2 pPrev, pCur;
                bool proj = projectWith( cur.xyz, uPrevCamNC, uPrevCamHalfRight, uPrevCamHalfUp,
                                         uPrevCamPos, uPrevCamDir, uPrevOrtho, pPrev )
                            && projectWith( cur.xyz, uCamNC, uCamHalfRight, uCamHalfUp, uCamPos,
                                            uCamDir, uOrtho, pCur );
                if( proj )
                {
                    // historial interpolado entre los 4 píxeles vecinos (bilineal), descartando
                    // los que pertenecen a otra superficie: evita que la imagen "nade" al girar
                    vec2  pp = vec2( px ) + ( pPrev - pCur );
                    ivec2 b = ivec2( floor( pp ) );
                    vec2  f = pp - vec2( b );
                    float tol = 0.002 * cur.w + 1e-4;
                    float wsum = 0.0;
                    for( int k = 0; k < 4; ++k )
                    {
                        ivec2 o = ivec2( k & 1, k >> 1 );
                        ivec2 q = b + o;
                        if( q.x < 0 || q.y < 0 || q.x >= uSize.x || q.y >= uSize.y ) continue;
                        vec4 hp = imageLoad( histPosIn, q );
                        if( hp.w <= 0.0 || distance( hp.xyz, cur.xyz ) >= tol ) continue;
                        float w = ( o.x == 1 ? f.x : 1.0 - f.x ) * ( o.y == 1 ? f.y : 1.0 - f.y );
                        if( w <= 0.0 ) continue;
                        hist += w * imageLoad( histColorIn, q );
                        wsum += w;
                    }
                    ok = wsum > 0.01;
                    if( ok ) hist /= wsum;
                }
            }
            else if( uMoving == 0 )
            {
                // fondo con la cámara quieta: mismo píxel
                vec4 hp = imageLoad( histPosIn, px );
                ok = hp.w <= 0.0;
                if( ok ) hist = imageLoad( histColorIn, px );
            }
        }

        float n = ok ? min( hist.a, float( uMoving != 0 ? uMoveHistory : uMaxHistory - 1 ) ) : 0.0;
        vec3  acc = ok ? mix( hist.rgb, c, 1.0 / ( n + 1.0 ) ) : c;
        imageStore( histColorOut, px, vec4( acc, n + 1.0 ) );
        imageStore( histPosOut, px, cur );
        c = acc;
    }

    vec3 o = uSRGB != 0 ? linearToSRGB( c ) : clamp( c, 0.0, 1.0 );
    for( int dy = 0; dy < uPreviewScale; ++dy )
        for( int dx = 0; dx < uPreviewScale; ++dx )
        {
            ivec2 q = px + ivec2( dx, dy );
            if( q.x < uSize.x && q.y < uSize.y ) imageStore( outImage, q, vec4( o, 1.0 ) );
        }
}
#endif
