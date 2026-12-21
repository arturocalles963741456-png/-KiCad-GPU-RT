# Ejecutar dentro de MSYS2 (msys.sh -f win/01-deps.sh). Log en D:\kicad-gpu\deps.log
set -x
exec > /d/kicad-gpu/deps.log 2>&1
pacman-key --init; pacman-key --populate msys2
pacman -Syuu --noconfirm
pacman -Syuu --noconfirm
P=mingw-w64-ucrt-x86_64
pacman -S --needed --noconfirm git patch bsdtar make \
  $P-cc $P-cmake $P-ninja $P-pkgconf $P-boost $P-swig $P-ccache \
  $P-abseil-cpp $P-cairo $P-curl $P-freeglut $P-glew $P-glm $P-nng $P-protobuf \
  $P-libgit2 $P-ngspice $P-python $P-opencascade $P-openssl $P-wxPython $P-zlib \
  $P-python-numpy $P-zstd
# wxWidgets: la receta actual usa 3.4; si no existe, caer a 3.2
pacman -S --needed --noconfirm $P-wxwidgets3.4-msw $P-wxwidgets3.4-msw-libs || \
  pacman -S --needed --noconfirm $P-wxwidgets3.2-msw $P-wxwidgets3.2-msw-libs
# KiCad de MSYS2 ya compilado (prueba de que el entorno arranca en este PC) + librerías
pacman -S --needed --noconfirm $P-kicad $P-kicad-symbols $P-kicad-footprints
ls /ucrt64/bin/wx-config* ; /ucrt64/bin/kicad-cli.exe version
echo DEPS_DONE
