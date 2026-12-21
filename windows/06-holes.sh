# MSYS2 (x870): primer plano en perspectiva para revisar los taladros. Volcado en D:/kicad-gpu/dump4
exec > /d/kicad-gpu/dump4.log 2>&1
DEMO=$(ls /d/kicad-gpu/share/kicad/demos/pic_programmer/*.kicad_pcb | head -1)
OUT=/d/kicad-gpu/dump4; mkdir -p $OUT
export KICAD_RT_GPU_DUMP=$(cygpath -w $OUT)
PATH=/d/kicad-gpu/bin:/ucrt64/bin:$PATH /d/kicad-gpu/bin/kicad-cli.exe pcb render --quality high \
  --perspective --zoom 4 --rotate "-35,0,25" -w 1200 -h 800 \
  -o "$(cygpath -w $OUT)\\cpu.png" "$(cygpath -w $DEMO)" 2>&1 | tail -3
ls -la $OUT
echo DUMP4_DONE
