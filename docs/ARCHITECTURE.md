# Arquitectura

## Enganche en KiCad

- No se añade un `RENDER_ENGINE` nuevo (habría que tocar ~30 comprobaciones `== OPENGL`). El modo
  *Trazado de rayos* existente decide CPU o GPU en `RENDER_3D_RAYTRACE_GL::Redraw()`
  (`redrawGpu()`): si `KICAD_RT_GPU=1` y el contexto tiene OpenGL ≥ 4.3 usa la GPU; si falla
  compilar, exportar o renderizar, vuelve a la CPU.
- `RENDER_3D_RAYTRACE_BASE::Reload()` construye la escena igual que siempre. El exportador
  `RT_GPU_SCENE` (`gpu/rt_gpu_scene.cpp`) la aplana a tres buffers (SSBO):
  - **nodos** del `BVH_PBRT` (8 palabras por nodo, mismo orden y datos que `LinearBVHNode`),
  - **primitivas** (offset de cada objeto en el buffer de datos, en el orden de `m_primitives`),
  - **datos**: objetos 3D, formas 2D, materiales, tabla de Perlin y rejillas de aceleración.
  Lee miembros privados mediante `friend class RT_GPU_SCENE;` (una línea por cabecera,
  `tools/add_friends.py`).
- `RENDER_3D_RAYTRACE_RAM` (lo usa `kicad-cli pcb render`) puede volcar la escena GPU y la imagen
  de la CPU (`KICAD_RT_GPU_DUMP`) para el banco de pruebas.

## Primitivas: portadas, no teseladas

Todas las primitivas del raytracer de CPU se portan 1:1 a GLSL (`shaders/shapes2d.glsl`,
`shaders/scene3d.glsl`): `TRIANGLE`, `LAYER_ITEM` (capa 2D extruida), `CYLINDER`,
`TRUNCATED_CONE`, `ROUND_SEGMENT`, `XY_PLANE` y `DUMMY_BLOCK`; y las formas 2D `FILLED_CIRCLE`,
`ROUND_SEGMENT`, `RING`, `TRIANGLE`, `POLYGON_4PT`, `POLYGON`, `DUMMY_BLOCK` y el CSG
`LAYER_ITEM_2D` (A menos una lista de taladros). Teselar no servía: OpenGL resta los taladros con
el stencil, algo que no existe en trazado de rayos.

Los CSG con muchos taladros llevan una **rejilla uniforme** precalculada (qué taladros caen en cada
celda), de modo que cada rayo solo prueba los de su celda.

## Pipeline por etapas

Un único compute shader con todo (trazado + sombreado + pila de rebotes) era unas 5 veces más
lento en NVIDIA por la presión de registros. Ahora son 5 kernels pequeños
(`shaders/kernels.glsl`), sobre bloques de 512×512 píxeles con 4 huecos de rayo por píxel y nivel:

```
por bloque:  GEN → por nivel de rebote [ TRACE → LOCAL → SPAWN ] → FINAL
```

- **GEN**: rayo de cámara (fórmula continua equivalente a `CAMERA::MakeRay`).
- **TRACE**: recorre el BVH; completa el peso del rayo con la `t` del impacto (atenuación de la
  reflexión, absorción de la refracción) y aplica la normal procedural.
- **LOCAL**: parte local de `shadeHit` (ambiente, Blinn-Phong por luz y sombras), recortada a 1.0.
- **SPAWN**: reflexiones y refracciones al siguiente nivel; los fallos dan el color de fondo.
- **FINAL**: media de muestras y sRGB; en modo juego, acumulación temporal.

El `shadeHit` recursivo de KiCad es un árbol, pero lineal (color = Σ peso × color local), así que
se puede repartir en niveles sin recursión.

Regla clave para GPU: todas las funciones se expanden en línea, así que `traverse()`,
`shape2Inside()` y compañía deben aparecer el mínimo de veces posible en cada kernel.

## Modo juego

- Un fotograma por repintado a resolución completa: un rayo por efecto (`uRayCap`) y una muestra
  de sombra por luz.
- `FINAL` reproyecta la posición del primer impacto con la cámara anterior (vector de movimiento,
  como el TAA de los videojuegos), valida el historial por distancia y lo mezcla con interpolación
  bilineal. Con la cámara quieta acumula hasta 48 fotogramas, con *jitter* subpíxel (Halton 2,3)
  para el antialiasing. Mientras se mueve usa historial corto y sin *jitter*.

## Banco de pruebas

`tools/compare_split.py <volcado>` ejecuta los mismos kernels con moderngl sobre un volcado de
`KICAD_RT_GPU_DUMP`, compara con la imagen de la CPU y mide tiempos. `--game N` simula el modo
juego y `--set clave=valor` cambia ajustes. `tools/scene_stats.py` resume la composición de la
escena.
