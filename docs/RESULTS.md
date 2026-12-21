# Resultados y lecciones

Hardware: NVIDIA GeForce RTX 3060 (driver 617.42), AMD Ryzen 9 9900X (24 hilos), Windows,
pantalla 3440×1440 al 150 %. Desarrollo también en Intel HD 530 (Mesa).

## Fidelidad
Diferencia media con el raytracer de CPU de KiCad en `pic_programmer`: 0,43–0,69/255 en modo
clásico y ~1,1–1,5/255 en modo juego (solo en bordes, por usar otro patrón de antialiasing).

## Evolución del rendimiento (RTX 3060, 800×600, calidad básica, AA ×5)

| Paso | Tiempo |
|---|---|
| Primer shader monolítico (el compilador de NVIDIA reventaba) | — |
| Shader reducido (una sola llamada al BVH) | 604 ms |
| Pila de trabajo corta (menos memoria local) | 176 ms |
| Rejilla de taladros en VRAM | 155 ms |
| **Pipeline por etapas** | **35 ms** (CPU: 59 ms) |

3440×1440 en calidad alta: CPU 6,97 s y GPU 1,30 s; modo juego ~85–110 ms por fotograma.

## Lecciones
- **Expansión en línea:** las GPU no tienen llamadas reales. Un shader de ~50 KB con varias
  llamadas al recorrido del BVH tardaba minutos en compilar o tumbaba el compilador de NVIDIA.
- **Memoria local:** una pila de 24 rayos por hilo hundía el rendimiento en NVIDIA (×3).
- **Presión de registros:** trazar costaba solo 3 ms; con el sombreado en el mismo kernel subía a
  28 ms. Partirlo en kernels lo arregló.
- **Experimentos sesgados:** anular los tests 2D para medir su coste cambia qué rayos chocan y poda
  el BVH. Hay que contar el trabajo real (nodos y objetos visitados por píxel) antes de concluir.
- **GPU por defecto:** en equipos con gráfica integrada, Windows puede asignar OpenGL a la
  integrada aunque el monitor esté conectado a la dedicada.
- **Locale:** KiCad escribe números con coma decimal en configuraciones regionales españolas.
