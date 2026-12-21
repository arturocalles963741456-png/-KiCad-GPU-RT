# MSYS2 UCRT64 (x870): aplica parches y compila KiCad 10.0.9 + raytracer GPU → D:/KiCad-GPU
# Log: D:\kicad-gpu\build.log   (termina con BUILD_EXIT=<n>)
exec > /d/kicad-gpu/build.log 2>&1
set -x
export MSYSTEM=UCRT64
export PATH=/ucrt64/bin:/usr/bin:$PATH
P=/ucrt64
cd /d/kicad-gpu/src || { echo BUILD_EXIT=90; exit 1; }

if [ ! -f .rtgpu-applied ]; then
  git checkout -- . && git clean -fdq 3d-viewer/3d_rendering/raytracing/gpu
  for p in 001 002 003 004 006 007 009 010; do
    f=$(ls ../msys-recipe/${p}-*.patch)
    if patch -p1 --dry-run -s < "$f" >/dev/null 2>&1; then patch -p1 -s < "$f" && echo "OK $f"
    else echo "SKIP $f (no aplica)"; fi
  done
  git apply --whitespace=nowarn ../kicad-gpu-rt.patch || { echo BUILD_EXIT=91; exit 1; }
  touch .rtgpu-applied
fi

PYINC=$($P/bin/python.exe -c "from sysconfig import get_paths as gp; print(gp()['include'])")
export GIT_DIR=/dev/null
CXXFLAGS="-w" MSYS2_ARG_CONV_EXCL="-DCMAKE_INSTALL_PREFIX=;-DCMAKE_PREFIX_PATH=;-DDEFAULT_INSTALL_PATH=" \
$P/bin/cmake.exe -Wno-author -GNinja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX=D:/KiCad-GPU \
  -DCMAKE_PREFIX_PATH=$P \
  -DDEFAULT_INSTALL_PATH=D:/KiCad-GPU \
  -DwxWidgets_CONFIG_EXECUTABLE=$P/bin/wx-config-3.4 \
  -DOCC_INCLUDE_DIR=$P/include/opencascade \
  -DKICAD_SCRIPTING_WXPYTHON=ON \
  -DKICAD_BUILD_I18N=ON \
  -DKICAD_BUILD_QA_TESTS=OFF \
  -DPYTHON_EXECUTABLE=$P/bin/python.exe \
  -DPYTHON_INCLUDE_DIR="$PYINC" \
  -DPYTHON_ROOT_DIR=$P \
  -DNGSPICE_ROOT_DIR=$P \
  -DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache \
  -S /d/kicad-gpu/src -B /d/kicad-gpu/build || { echo BUILD_EXIT=92; exit 1; }

$P/bin/cmake.exe --build /d/kicad-gpu/build -j 22 || { echo BUILD_EXIT=93; exit 1; }
$P/bin/cmake.exe --install /d/kicad-gpu/build || { echo BUILD_EXIT=94; exit 1; }
echo BUILD_EXIT=0
