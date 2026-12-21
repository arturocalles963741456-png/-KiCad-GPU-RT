# KiCad GPU Raytracer (experimental)

Trazado de rayos por **GPU** (compute shaders de OpenGL 4.3) para el visor 3D de **KiCad 10.0.9**.
El motor de trazado de rayos oficial de KiCad solo usa la CPU; este fork añade un segundo camino
que calcula la imagen en la tarjeta gráfica, reutilizando exactamente la misma escena, BVH,
materiales y luces que construye KiCad.

*English summary below.*

> ⚠️ **Experimental.** Funciona y está medido, pero no está pulido. No es un proyecto oficial de
> KiCad ni se ha propuesto upstream.

## Resultados (RTX 3060 frente a Ryzen 9 9900X, 24 hilos)

Placa de demostración `pic_programmer`, imagen idéntica a la del motor de CPU (diferencia media
< 1,5/255, solo en bordes por el patrón de antialiasing).

| Escena | CPU (KiCad oficial) | GPU (este fork) |
|---|---|---|
| 800×600, calidad básica, AA ×5 | 59 ms | 35 ms (7 ms por muestra) |
| 3440×1440, calidad alta, AA ×5 | 6,97 s | 1,30 s |
| 3440×1440, calidad alta, **modo juego** (1 fotograma) | — | ~85–110 ms, refinando en reposo |

## Cómo se usa

| Variable de entorno | Efecto |
|---|---|
| `KICAD_RT_GPU=1` | Activa el trazado de rayos por GPU (si no, KiCad usa la CPU como siempre) |
| `KICAD_RT_GPU_CLASSIC=1` | Modo clásico: 5 muestras progresivas como la CPU, en vez del modo juego |
| `KICAD_RT_GPU_MOVE_SCALE=0.67` | (modo clásico) escala de la imagen mientras se mueve la cámara |
| `KICAD_RT_GPU_JITTER=1` | Modo juego: antialiasing por acumulación (desplazamiento subpíxel; puede notarse vibración al refinar) |
| `KICAD_RT_GPU_DUMP=<carpeta>` | Pruebas: `kicad-cli pcb render` vuelca la escena GPU + la imagen de CPU |
| `WXTRACE=KI_TRACE_RT_GPU` | Trazas del motor (tiempos, tamaño de escena, errores) |

En el visor 3D: **Ver → Trazado de rayos**. La primera vez se compilan los shaders (10–20 s);
después el driver los guarda en caché. Si el contexto no tiene OpenGL 4.3 o algo falla, vuelve
solo al motor de CPU.

**Modo juego (por defecto):** cada repintado calcula un fotograma completo (sombras, reflejos,
refracción, un rayo por efecto) y lo acumula con los anteriores reproyectados a la nueva cámara,
como el TAA de los videojuegos. Con la cámara quieta sigue refinando hasta 48 fotogramas.

> En portátiles/PC con dos GPU, Windows puede dar OpenGL a la integrada. Fuerza la dedicada en
> *Configuración → Pantalla → Gráficos* para `kicad.exe` y `pcbnew.exe`.

## Compilar

### Windows (MSYS2 UCRT64) — probado
Scripts en [`windows/`](windows/) (rutas `D:/kicad-gpu`, ajústalas):
1. Instalar MSYS2 y `windows/01-deps.sh` (dependencias del paquete `mingw-w64-kicad`).
2. `windows/02-src.sh`: clona KiCad 10.0.9 y la receta/parches de MSYS2.
3. `windows/03-build.sh`: aplica los parches de MSYS2 + [`patches/kicad-10.0.9-gpu-raytracer.patch`](patches/),
   configura con las opciones del PKGBUILD y compila/instala en un prefijo aparte.
4. Lanzadores: `windows/KiCad-GPU.bat` (GPU apagada) y `windows/KiCad-GPU-RT.bat` (GPU encendida).

### Linux
```bash
git clone --depth 1 --branch 10.0.9 https://gitlab.com/kicad/code/kicad.git
cd kicad && git apply ../patches/kicad-10.0.9-gpu-raytracer.patch
cmake -G Ninja -B build -DCMAKE_BUILD_TYPE=RelWithDebInfo -DKICAD_BUILD_QA_TESTS=OFF
ninja -C build
```

## Qué hay en el repositorio

| Carpeta | Contenido |
|---|---|
| `patches/` | El parche completo contra KiCad 10.0.9 (35 ficheros) |
| `kicad/` | Los mismos ficheros ya parcheados, para leerlos cómodamente |
| `kicad/3d-viewer/3d_rendering/raytracing/gpu/` | El motor nuevo (C++ y shaders GLSL) |
| `tools/` | Banco de pruebas CPU contra GPU (`compare_split.py`, `compare_gpu.py`), estadísticas de escena |
| `windows/` | Scripts de compilación con MSYS2 y lanzadores |
| `prototype/` | El prototipo inicial (un compute shader + Python) |
| `docs/` | [Arquitectura](docs/ARCHITECTURE.md), [resultados y lecciones](docs/RESULTS.md), plan original |

## Pendiente (ideas para quien quiera seguir)
- Post-proceso SSAO (la GPU ya guarda normal/posición del primer impacto).
- Casilla en *Preferencias → Visor 3D* en vez de variables de entorno.
- Diagnosticar los objetos que el exportador aún no reconoce (`unsupported_types` en el volcado).
- *Denoiser* espacial para el modo juego y escalado interno tipo DLSS al mover.
- Núcleos RT (Vulkan ray query / OptiX) para ir a 60 fps reales.

## Licencia
GPL-3.0-or-later, como KiCad (ver [`LICENSE`](LICENSE)). Los ficheros de `kicad/` y el parche son
modificaciones de KiCad y mantienen sus cabeceras de licencia.

Desarrollado con ayuda de un asistente de IA. KiCad solo acepta contribuciones asistidas por IA
bajo sus propias reglas ([AGENTS.md de KiCad](https://gitlab.com/kicad/code/kicad)); este fork
no se ha enviado upstream.

---

## English summary

GPU (OpenGL 4.3 compute shader) raytracing backend for the KiCad 10.0.9 3D viewer. It reuses the
scene, BVH, materials and lights that KiCad's CPU raytracer builds, ports every primitive
analytically to GLSL (including the CSG layer items with subtracted holes) and renders the same
image (mean difference < 1.5/255). On an RTX 3060 it is ~5× faster than a 24-thread Ryzen 9 9900X
at 3440×1440 high quality, and offers a "game mode" with temporal accumulation and reprojection.
Enable with `KICAD_RT_GPU=1`. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Experimental,
not affiliated with or submitted to the KiCad project.
