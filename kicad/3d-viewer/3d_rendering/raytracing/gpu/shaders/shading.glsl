// ---------------------------------------------------------------------------------------------
// shading.glsl — port de material.cpp, PerlinNoise.cpp, light.h y
//                RENDER_3D_RAYTRACE_BASE::shadeHit (render_3d_raytrace_base.cpp)
//
// Material en D[m]:
//  [0..2] ambient  [3..5] emissive  [6..8] specular  [9] shininess  [10] transparency
//  [11] reflection [12] absorbance  [13] nReflRays(u) [14] nRefrRays(u) [15] reflRecursion(u)
//  [16] refrRecursion(u) [17] castShadows(u) [18] generador(u) [19] s1 [20] s2
// ---------------------------------------------------------------------------------------------

const uint G_NONE = 0u, G_BOARD = 1u, G_COPPER = 2u, G_SOLDERMASK = 3u, G_PLATED = 4u,
           G_PLASTIC = 5u, G_PLASTIC_SHINE = 6u, G_BRUSHED = 7u, G_SILK = 8u;

const uint MAX_LIGHTS = 12u;
uniform int   uNumLights;
uniform int   uLightType[MAX_LIGHTS];   // 0 = direccional, 1 = puntual
uniform vec3  uLightVec[MAX_LIGHTS];    // dir. hacia la luz (direccional) o posición (puntual)
uniform vec3  uLightCol[MAX_LIGHTS];
uniform int   uLightCast[MAX_LIGHTS];

uniform int   uShadows;            // raytrace_shadows
uniform int   uShadowSamples;      // raytrace_nrsamples_shadows
uniform float uSpreadShadows;
uniform int   uReflections;        // raytrace_reflections
uniform int   uRefractions;        // raytrace_refractions
uniform float uSpreadReflections;
uniform float uSpreadRefractions;
uniform int   uPreview;            // m_isPreview
uniform float uHitOffset;          // GetNonCopperLayerThickness() * 0.6
uniform float uRefrOffset;         // GetNonCopperLayerThickness() * 0.25
uniform uint  uPerlinOff;          // offset de la tabla p[512] en D[]

const float SPECULAR_FACTOR = 1.0;

vec3  matAmbient( uint m )  { return F3( m ); }
vec3  matEmissive( uint m ) { return F3( m + 3u ); }
vec3  matSpecular( uint m ) { return F3( m + 6u ); }
float matShininess( uint m ){ return F( m + 9u ); }
float matReflection( uint m ){ return F( m + 11u ); }
float matAbsorbance( uint m ){ return F( m + 12u ); }
bool  matCastShadows( uint m ) { return D[m + 17u] != 0u; }

// ---------------------------------------------------------------- aleatorios (PCG)
uint g_rng;
uint pcg( uint v )
{
    uint s = v * 747796405u + 2891336453u;
    uint w = ( ( s >> ( ( s >> 28u ) + 4u ) ) ^ s ) * 277803737u;
    return ( w >> 22u ) ^ w;
}
// Fast_RandFloat de KiCad devuelve [-1, 1)
float randSigned() { g_rng = pcg( g_rng ); return float( int( g_rng ) ) * 4.6566129e-10; }
float rand01() { return randSigned() * 0.5 + 0.5; }
// UniformRandomHemisphereDirection(): 3 componentes en [-0.5, 0.5)
vec3 randHemi() { return vec3( randSigned(), randSigned(), randSigned() ) * 0.5; }

// ---------------------------------------------------------------- Perlin (tabla de la CPU)
int P( int i ) { return int( D[uPerlinOff + uint( i )] ); }
float fade( float t ) { return t * t * t * ( t * ( t * 6.0 - 15.0 ) + 10.0 ); }

float grad3( int hash, float x, float y, float z )
{
    int h = hash & 15;
    float u = h < 8 ? x : y;
    float v = h < 4 ? y : ( ( h == 12 || h == 14 ) ? x : z );
    return ( ( h & 1 ) == 0 ? u : -u ) + ( ( h & 2 ) == 0 ? v : -v );
}

float grad2( int hash, float x, float y )
{
    int h = hash & 15;
    float u = h < 8 ? x : y;
    float v = h < 4 ? y : ( ( h == 12 || h == 14 ) ? x : 0.0 );
    return ( ( h & 1 ) == 0 ? u : -u ) + ( ( h & 2 ) == 0 ? v : -v );
}

float noise3( float x, float y, float z )
{
    int X = int( floor( x ) ) & 255, Y = int( floor( y ) ) & 255, Z = int( floor( z ) ) & 255;
    x -= floor( x ); y -= floor( y ); z -= floor( z );
    float u = fade( x ), v = fade( y ), w = fade( z );
    int A = P( X ) + Y, AA = P( A ) + Z, AB = P( A + 1 ) + Z;
    int B = P( X + 1 ) + Y, BA = P( B ) + Z, BB = P( B + 1 ) + Z;
    float res = mix( mix( mix( grad3( P( AA ), x, y, z ), grad3( P( BA ), x - 1.0, y, z ), u ),
                          mix( grad3( P( AB ), x, y - 1.0, z ), grad3( P( BB ), x - 1.0, y - 1.0, z ), u ), v ),
                     mix( mix( grad3( P( AA + 1 ), x, y, z - 1.0 ), grad3( P( BA + 1 ), x - 1.0, y, z - 1.0 ), u ),
                          mix( grad3( P( AB + 1 ), x, y - 1.0, z - 1.0 ),
                               grad3( P( BB + 1 ), x - 1.0, y - 1.0, z - 1.0 ), u ), v ), w );
    return ( res + 1.0 ) / 2.0;
}

float noise2( float x, float y )
{
    int X = int( floor( x ) ) & 255, Y = int( floor( y ) ) & 255;
    x -= floor( x ); y -= floor( y );
    float u = fade( x ), v = fade( y );
    int A = P( X ) + Y, AA = P( A ), AB = P( A + 1 );
    int B = P( X + 1 ) + Y, BA = P( B ), BB = P( B + 1 );
    float res = mix( mix( grad2( P( AA ), x, y ), grad2( P( BA ), x - 1.0, y ), u ),
                     mix( grad2( P( AB ), x, y - 1.0 ), grad2( P( BB ), x - 1.0, y - 1.0 ), u ), v );
    return ( res + 1.0 ) / 2.0;
}

// ---------------------------------------------------------------- generadores de normales
vec3 genBoard( float scale, vec3 hit )
{
    vec3 hp = hit * scale;
    float x = sin( sin( hp.x ) * 1.5 ) * 0.06;
    float y = sin( sin( hp.y ) * 1.5 ) * 0.03;
    float z = -( x + y ) + sin( hp.z ) * 0.06;
    float n1 = noise2( hp.x * 1.0, hp.y * 0.7 ) - 0.5;
    float n2 = noise2( hp.x * 0.7, hp.y * 1.0 ) - 0.5;
    float n3 = noise2( hp.x * 0.3, hp.z * 1.0 ) - 0.5;
    return vec3( n1, n2, -n3 ) * 0.3 + vec3( x, y, z );
}

vec3 genCopper( float scale, float boardScale, vec3 hit, vec3 rayOrigin )
{
    vec3 bn = genBoard( boardScale, hit );
    vec3 hp = hit * scale;
    float n = ( noise2( hp.x + bn.y + rayOrigin.x * 0.2, hp.y + bn.x ) - 0.5 ) * 2.0;
    float sp = noise2( n + hp.x / 100.0, hp.y * 100.0 ) - 0.5;
    float x = sp * 0.14;
    float y = ( n + n * sp ) * 0.14;
    return vec3( x, y, -( x + y ) ) + bn * 0.25;
}

vec3 generateNormalOffset( uint m, vec3 hit, float tHit, vec3 rayOrigin )
{
    float s1 = F( m + 19u ), s2 = F( m + 20u );
    switch( D[m + 18u] )
    {
    case G_BOARD:      return genBoard( s1, hit );
    case G_COPPER:     return genCopper( s1, s2, hit, rayOrigin );
    case G_SOLDERMASK: return genCopper( s1, s2, hit, rayOrigin ) * 0.05;
    case G_PLATED:
    {
        vec3 hp = hit * s1;
        return vec3( noise2( hp.x, hp.y ) - 0.5, noise2( hp.y, hp.x ) - 0.5, 0.0 ) * 0.1;
    }
    case G_PLASTIC:
    {
        vec3 hp = hit * s1;
        float n1 = noise3( hp.x * 1.0, hp.y * 1.1, hp.z * 1.2 ) - 0.5;
        float n2 = noise3( hp.x * 1.3, hp.y * 1.0, hp.z * 1.5 ) - 0.5;
        float n3 = noise3( hp.x * 1.0, hp.y * 1.0, hp.z * 1.8 ) - 0.5;
        return vec3( n1, n2, n3 ) * ( 1.0 / ( tHit + 0.5 ) );
    }
    case G_PLASTIC_SHINE:
    {
        vec3 hp = hit * s1;
        float n1 = noise3( hp.x * 0.01, hp.y * 0.01, hp.z * 0.01 ) - 0.5;
        float n2 = noise3( hp.x * 1.0, hp.y * 1.0, hp.z * 1.6 ) - 0.5;
        float n3 = noise3( hp.x * 1.5, hp.y * 1.5, hp.z * 1.0 ) - 0.5;
        n3 = n3 * n3 * n3;
        return vec3( n1, n2, n3 ) * vec3( 0.1, 0.2, 1.0 );
    }
    case G_BRUSHED:
    {
        vec3 hp = hit * s1;
        float n1 = noise3( hp.x * 1.0, hp.y * 1.1, hp.z * 1.2 ) - 0.5;
        float n2 = noise3( hp.x * 1.3, hp.y * 1.4, hp.z * 1.5 ) - 0.5;
        float n3 = noise3( hp.x * 0.1, hp.y * 0.1, hp.z * 1.0 ) - 0.5;
        return vec3( n1 * 0.15 + n3 * 0.35, n2 * 0.25, n1 * n2 * n3 );
    }
    case G_SILK:
    {
        vec3 hp = hit * s1;
        vec3 t = vec3( noise3( hp.x * 2.0, hp.y * 2.0, hp.z ),
                       noise3( hp.x * 0.6, hp.y * 0.6, hp.z ), 0.0 ) - 0.5;
        vec3 tt = t * t;
        t = t * tt * tt * 100.0;
        t.z = 0.0;
        return t;
    }
    }
    return vec3( 0.0 );
}

// MATERIAL::Generate (se llama dentro de cada Intersect en KiCad)
vec3 applyGenerator( uint m, vec3 n, vec3 hit, float tHit, vec3 rayOrigin )
{
    if( D[m + 18u] == G_NONE ) return n;
    return normalize( n + generateNormalOffset( m, hit, tHit, rayOrigin ) );
}

vec3 objDiffuse( uint o, vec2 uv )
{
    return D[o] == T3_TRIANGLE ? triDiffuse( o, uv ) : F3( o + 2u );
}

// ---------------------------------------------------------------- luces
void lightParams( int l, vec3 hp, out vec3 toLight, out vec3 col, out float dist )
{
    if( uLightType[l] == 0 )
    {
        toLight = uLightVec[l];
        col = uLightCol[l];
        dist = FLT_INF;
    }
    else
    {
        vec3 v = uLightVec[l] - hp;
        dist = length( v );
        toLight = v / dist;
        float att = 1.0 / ( 0.9 + 0.0005 * dist + 0.001 * dist * dist );
        col = att <= 0.0 ? vec3( 0.0 ) : uLightCol[l] * att;
    }
}

// BLINN_PHONG_MATERIAL::Shade() = ambient + shadowAtt * term (con shadowAtt <= eps → ambient).
// Esta función devuelve 'term'.
vec3 blinnPhongTerm( uint m, vec3 rayDir, vec3 N, float NdotL, vec3 diffuse, vec3 toLight,
                     vec3 lightCol )
{
    vec3  H = normalize( toLight - rayDir );
    float NdotH = dot( H, N );
    float spec = pow( max( NdotH, 0.0 ), matShininess( m ) );
    return NdotL * lightCol * diffuse + SPECULAR_FACTOR * lightCol * spec * matSpecular( m );
}

// Completa un Hit devuelto por traverse(): normal procedural (MATERIAL::Generate) incluida.
void finishHit( Ray r, inout Hit h )
{
    uint m = D[h.obj + 1u];
    h.N = applyGenerator( m, h.N, h.P, h.t, r.o );
}
