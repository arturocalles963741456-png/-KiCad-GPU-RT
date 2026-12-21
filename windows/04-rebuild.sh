# MSYS2 (x870): recompilación incremental + instalación + volcado de prueba.
# Log: D:\kicad-gpu\rebuild.log (termina con REBUILD_EXIT=n)
exec > /d/kicad-gpu/rebuild.log 2>&1
set -x
export MSYSTEM=UCRT64
export PATH=/ucrt64/bin:/usr/bin:$PATH
/ucrt64/bin/cmake.exe --build /d/kicad-gpu/build -j 22 || { echo REBUILD_EXIT=93; exit 1; }
/ucrt64/bin/cmake.exe --install /d/kicad-gpu/build > /dev/null || { echo REBUILD_EXIT=94; exit 1; }

DEMO=$(ls /d/kicad-gpu/share/kicad/demos/pic_programmer/*.kicad_pcb | head -1)
OUT=${DUMP_DIR:-/d/kicad-gpu/dump2}
mkdir -p "$OUT"
export KICAD_RT_GPU_DUMP=$(cygpath -w "$OUT")
PATH=/d/kicad-gpu/bin:$PATH /d/kicad-gpu/bin/kicad-cli.exe pcb render --quality basic -w 800 -h 600 \
  -o "$(cygpath -w "$OUT")\\cpu.png" "$(cygpath -w "$DEMO")" 2>&1 | tail -3
ls -la "$OUT"
echo REBUILD_EXIT=0
