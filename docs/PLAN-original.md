# Raytracing por GPU en el visor 3D de KiCad: análisis y plan

Código analizado: espejo oficial `KiCad/kicad-source-mirror`, rama principal, commit `d7060a59` (21 dic 2026).
Todas las rutas son relativas a `3d-viewer/3d_rendering/`.

## 1. Cómo funciona hoy

| Pieza | Archivo | Qué hace |
|---|---|---|
| Clase base de render | `render_3d_base.h` | Interfaz `Redraw()`, `SetCurWindowSize()`, `Reload()` |
| Motor CPU | `raytracing/render_3d_raytrace_base.cpp` | Genera rayos por bloques, `shadeHit()`, antialiasing, post-proceso (SSAO + blur) |
| Presentación | `raytracing/render_3d_raytrace_gl.cpp` | Mapea un PBO (`glMapBuffer`), la CPU escribe los píxeles y se pinta con `glDrawPixels` |
| Variante sin ventana | `raytracing/render_3d_raytrace_ram.cpp` | La usa el render a fichero (`eda_3d_viewer_frame.cpp:897`) |
| Escena RT | `raytracing/create_scene.cpp` (2589 líneas) | Construye `CONTAINER_3D` y el BVH |
| Aceleración | `raytracing/accelerators/bvh_pbrt.*` | BVH estilo pbrt, `LinearBVHNode` de 32 bytes, hojas de hasta 4 primitivas |
| Selección de motor | `3d_canvas/eda_3d_canvas.cpp:1526` | `switch` sobre `RENDER_ENGINE::{OPENGL,RAYTRACING}` |

Conclusión: la GPU solo se usa para **mostrar** la imagen que la CPU ha calculado.

### Tipos de primitiva (`OBJECT_3D_TYPE`)

`TRIANGLE` (modelos 3D), `XYPLANE` (suelo), `CYLINDER` (taladros), `ROUNDSEG`, `DUMMYBLOCK` y
`LAYERITEM`. `LAYERITEM` es el caso difícil: es una capa 2D extruida; el rayo corta los planos
Z superior e inferior y luego pregunta a un `OBJECT_2D` si el punto cae dentro del polígono.
Eso no se traduce bien a GLSL.

### Qué calcula `shadeHit()`

Blinn-Phong (`material.cpp`), sombras (con muestreo suave en el primer nivel), reflexión,
refracción con absorción, y normales perturbadas con ruido de Perlin (`MATERIAL_GENERATOR`).
Es recursiva (hasta nivel 7).

## 2. Diseño propuesto

Añadir un tercer destino de render, sin tocar los dos existentes:

```
RENDER_3D_BASE
 ├─ RENDER_3D_OPENGL
 ├─ RENDER_3D_RAYTRACE_BASE ── _GL / _RAM          (CPU, sin cambios)
 └─ RENDER_3D_RAYTRACE_GPU   (nuevo, compute shader)
```

El propio autor del visor diseñó la clase base pensando en "otros destinos de render", así que
el enganche es natural. Habría que añadir `RENDER_ENGINE::RAYTRACING_GPU` en
`eda_3d_viewer_settings` y una rama en `eda_3d_canvas.cpp:1526`.

### Datos
1. **Reutilizar el BVH actual**: `BVH_PBRT` ya guarda `m_nodes` y `m_primitives` ordenados (ahora son
   privados: haría falta un accessor). Se repacka a `vec4[2]` por nodo (hecho en el prototipo) y se sube a un SSBO. No hay que escribir
   un constructor nuevo.
2. **Triángulos**: se recorre el `CONTAINER_3D`; cada `TRIANGLE` pasa a `[v0, e1, e2, matId]`.
3. **`LAYERITEM`**: opción recomendada, teselar. La ruta OpenGL ya produce esas mallas
   (`opengl/layer_triangles.*`: tapas superior/inferior, contornos laterales, taladros). Reusarlas
   evita reimplementar el test de punto en polígono. Pega con los círculos de extremos de pista,
   que OpenGL dibuja con una textura (`create_scene.cpp` de `opengl/`, líneas ~49-219): para RT hay
   que teselarlos o añadir disco analítico.
4. **`CYLINDER`, `ROUNDSEG`, `XYPLANE`**: pocos objetos, se pueden portar analíticos o teselar.
5. **Materiales**: tabla de `BLINN_PHONG_MATERIAL` (ambient, specular, shininess, reflexión,
   transparencia) en un SSBO indexado por `matId`.

### Shader
- Un compute shader `local_size 8x8`, un hilo por píxel, escribe en una textura `rgba8` que luego
  se dibuja como quad. Esto elimina `glMapBuffer` y `glDrawPixels` (que además son funciones
  del perfil de compatibilidad).
- GLSL no admite recursión: `shadeHit` se convierte en un bucle con un peso acumulado (hecho en el
  prototipo para reflexión).
- Refracción de varias muestras y sombras suaves necesitan un generador aleatorio por píxel
  (PCG hash) y acumulación progresiva entre frames; es lo que mejor encaja en GPU.
- SSAO y blur: se reescriben como pases de compute o fragment sobre buffers de profundidad,
  normal y sombra producidos por el pase principal (hoy `POST_SHADER_SSAO` los lee de buffers CPU).
- El ruido de Perlin de `PerlinNoise.cpp` se porta a GLSL (es una función pura de 3 coordenadas).

### Fases sugeridas
1. **Triángulos + Blinn-Phong + sombras duras** (lo que hace el prototipo). Aceptable ya para
   previsualizar.
2. Capas de la placa (teselado) y taladros.
3. Reflexiones y refracciones iterativas.
4. Materiales procedurales y antialiasing.
5. Post-proceso, modo de movimiento (preview) y acumulación progresiva.
6. Selección del objeto bajo el cursor (`IntersectBoardItem`, hoy con el BVH de CPU): se puede dejar en CPU.

## 3. Limitaciones y riesgos

- **Versión de OpenGL.** Los compute shaders requieren 4.3. KiCad solo exige 2.1 para el raytracing
  (`eda_3d_canvas.cpp:~300`). El cargador `glad` ya incluye `glDispatchCompute`, y el contexto se
  crea con atributos por defecto de la plataforma (`gl_context_mgr.cpp`), por lo que en Windows y
  Linux con drivers de NVIDIA, AMD o Mesa debería haber 4.3 o más. **macOS se queda en 2.1/4.1 y no
  tiene compute shaders**, así que el modo GPU sería solo Windows y Linux, con detección en
  ejecución y retorno al motor CPU.
- **Precisión.** La CPU usa floats con `NextFloatUp/Down` para los bordes de capas
  (`layer_item_3d.cpp`). Con triángulos hay que cuidar el autointersección (epsilon en el origen
  de los rayos secundarios).
- **Memoria.** Placas con muchos modelos 3D pueden pasar de cientos de MB entre BVH y triángulos.
- **Controladores.** El historial de KiCad muestra muchos errores de shaders en ciertos drivers
  (AMD en particular). Un camino de GPU nuevo hereda ese riesgo.
- **Contribución a KiCad.** `AGENTS.md` del repositorio permite ayuda de IA solo en desarrollo
  local; un MR exige issue asignado, descripción escrita por una persona y propuesta previa para
  una función nueva. Para un fork propio no afecta.

## 4. Qué se ha verificado y qué no

Verificado en este entorno (sin GPU física; Mesa llvmpipe con GL 4.5):
- El shader compila y se ejecuta como compute shader.
- Con 4824 triángulos y un BVH de 3503 nodos, la distancia del primer impacto coincide con un
  cálculo de fuerza bruta en los 294 píxeles comprobados.
- Sombras duras y reflexiones iterativas dan una imagen coherente (`proto_render.png`).

No verificado:
- **Rendimiento.** El tiempo medido (520 ms) es de una CPU emulando GL; no dice nada de una GPU real.
- **Integración en KiCad.** No se compiló KiCad ni se tocó su código; el plan sale de leer el código fuente.
- Paridad visual con el motor actual (refracción, normales procedurales, post-proceso).
- Comportamiento en macOS y en drivers concretos.

## 5. Archivos del prototipo
- `rt.comp`: compute shader (BVH, Blinn-Phong, sombras, reflexión iterativa).
- `run_proto.py`: construye escena y BVH, ejecuta el shader y compara con fuerza bruta.
  Requiere `pip install moderngl numpy pillow` y un contexto GL 4.3 (en un equipo con GPU, quitar `backend='egl'` o usar el de su sistema).
- `proto_render.png`: resultado.
