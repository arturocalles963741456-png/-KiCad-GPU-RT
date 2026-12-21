// ---------------------------------------------------------------------------------------------
// common.glsl — cabecera común de todos los kernels del raytracer GPU (arquitectura por etapas).
//
// Cada programa = "#version 430" + "#define KERNEL_xxx" + common.glsl + shapes2d.glsl
//                 + scene3d.glsl + shading.glsl + kernels.glsl
//
// Por qué etapas: con todo en un único kernel (trazar + sombrear + pila de rebotes) el estado
// vivo era tan grande que la ocupación en NVIDIA se hundía (28 ms frente a 3 ms del trazado solo
// en una RTX 3060). Cada etapa ahora mantiene vivo solo lo suyo.
//
// Estado por píxel del bloque (tile) en curso, con uSlots huecos por píxel y nivel de rebote:
//   rayo  = 4 vec4: [o.xyz, flags] [d.xyz, -] [w.rgb, -] [absorb.rgb, -]
//           flags = nivel (8 bits) | tipo << 8 (2 bits) | dentro << 10 | testSombras << 11
//   hit   = 3 vec4: [t (<0 = fallo), obj (bits), uv] [N.xyz final, -] [P.xyz, -]
// ---------------------------------------------------------------------------------------------
layout( local_size_x = 8, local_size_y = 4 ) in;

layout( std430, binding = 1 ) readonly buffer NodesBuf { vec4 nodes[]; };
layout( std430, binding = 2 ) readonly buffer PrimsBuf { uint prims[]; };
layout( std430, binding = 3 ) readonly buffer DataBuf  { uint D[]; };

layout( std430, binding = 4 ) buffer RaysInBuf   { vec4 raysIn[]; };
layout( std430, binding = 5 ) buffer RaysOutBuf  { vec4 raysOut[]; };
layout( std430, binding = 6 ) buffer HitsBuf     { vec4 hits[]; };
layout( std430, binding = 7 ) buffer CountInBuf  { uint cntIn[]; };
layout( std430, binding = 8 ) buffer CountOutBuf { uint cntOut[]; };

// Acumulado del fotograma (suma de muestras de antialiasing), salida final y datos del primer
// impacto (para el post-proceso futuro)
layout( rgba32f, binding = 0 ) uniform image2D accumImage;
layout( rgba8,   binding = 1 ) uniform writeonly image2D outImage;
layout( rgba32f, binding = 2 ) uniform writeonly image2D outNormalShadow;
layout( rgba32f, binding = 3 ) uniform image2D outPosDepth;   // R/W: la usa FINAL para reproyectar

// Modo juego: historial temporal (ping-pong). histColor.a = nº de muestras acumuladas
layout( rgba32f, binding = 4 ) uniform readonly image2D histColorIn;
layout( rgba32f, binding = 5 ) uniform writeonly image2D histColorOut;
layout( rgba32f, binding = 6 ) uniform readonly image2D histPosIn;
layout( rgba32f, binding = 7 ) uniform writeonly image2D histPosOut;

uniform int   uNumNodes;
uniform ivec2 uSize;          // tamaño de la ventana (CAMERA::GetWindowSize)
uniform ivec2 uTileOrigin;    // origen del bloque en curso
uniform ivec2 uTileSize;      // tamaño del bloque (los buffers de estado son de este tamaño)
uniform int   uSlots;         // huecos por píxel y nivel
uniform int   uSample;        // muestra de antialiasing en curso (0..uNumSamples-1)
uniform int   uNumSamples;    // 1 sin AA, 5 con AA (mismas posiciones que la CPU)
uniform vec2  uDisp;          // desplazamiento de muestreo (DISP_FACTOR o 0 en ortográfica)
uniform vec3  uCamNC;         // m_frustum.nc
uniform vec3  uCamHalfRight;  // m_right * nw / 2
uniform vec3  uCamHalfUp;     // m_up * nh / 2
uniform vec3  uCamPos;
uniform vec3  uCamDir;
uniform int   uOrtho;
uniform vec3  uBgTop;
uniform vec3  uBgBot;
uniform int   uSRGB;          // convertir a sRGB al escribir
uniform uint  uSeed;
uniform int   uPreviewScale;
uniform int   uRayCap;
uniform int   uStochastic;    // 1: modo juego (1 luz con sombra al azar por píxel y fotograma)
uniform vec2  uJitter;        // desplazamiento subpíxel del fotograma (modo juego)
uniform int   uTemporal;      // 1: FINAL acumula con el historial reproyectado
uniform int   uHistoryValid;  // 0: no hay historial utilizable (primer fotograma, cambio de escena)
uniform int   uMaxHistory;    // muestras máximas a acumular con la cámara quieta
uniform int   uMoveHistory;   // muestras máximas del historial mientras la cámara se mueve
uniform int   uMoving;
uniform vec3  uPrevCamNC;
uniform vec3  uPrevCamHalfRight;
uniform vec3  uPrevCamHalfUp;
uniform vec3  uPrevCamPos;
uniform vec3  uPrevCamDir;
uniform int   uPrevOrtho;        // >0: máx. rayos de reflexión/refracción por impacto (modo interactivo)  // >1 en modo movimiento: un píxel de cada N×N

const float FLT_INF   = 1.0 / 0.0;
const float FLT_MAX_F = 3.4028235e+38;

const int K_REFL = 0, K_REFR = 1, K_PRIMARY = 2;
