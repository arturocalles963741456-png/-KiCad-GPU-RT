#!/bin/bash
# Compila ficheros sueltos del raytracer con los flags reales de KiCad (build-linux/compile_commands.json)
# sin tocar el árbol de ninja. Uso: tools/try_compile.sh [ficheros relativos a src/3d-viewer/3d_rendering/raytracing]
cd "$(dirname "$0")/.." || exit 1
B=$PWD/build-linux
R=$PWD/src/3d-viewer/3d_rendering/raytracing
mkdir -p /tmp/rtgpu
cmake -DSHADER_DIR=$R/gpu/shaders -DOUT_HEADER=/tmp/rtgpu/rt_gpu_shader.h -P $R/gpu/shaders/embed_shader.cmake
CMD=$(python3 -c "
import json
for e in json.load(open('$B/compile_commands.json')):
    if e['file'].endswith('raytracing/render_3d_raytrace_gl.cpp'):
        print(e['command']); break")
CMD=${CMD/ccache /}
FILES=${@:-gpu/rt_gpu_scene.cpp gpu/rt_gpu_renderer.cpp render_3d_raytrace_gl.cpp}
rc=0
for f in $FILES; do
  src=$R/$f
  c=$(echo "$CMD" | sed -E "s# -o [^ ]+# -o /tmp/rtgpu/$(basename $f).o#; s# -c [^ ]+# -c $src#")
  echo "=== $f"
  (cd $B && eval "$c -I/tmp/rtgpu -fsyntax-only" 2>&1 | grep -E 'error|warning: unused' | head -40)
  [ ${PIPESTATUS[0]} -ne 0 ] && rc=1
done
echo "TRY_COMPILE_DONE"
