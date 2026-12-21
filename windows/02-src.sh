# MSYS2 (x870): código 10.0.9 + receta y parches del paquete mingw-w64-kicad. Log D:\kicad-gpu\src.log
exec > /d/kicad-gpu/src.log 2>&1
set -x
cd /d/kicad-gpu
[ -d src/.git ] || git clone --depth 1 --branch 10.0.9 https://gitlab.com/kicad/code/kicad.git src
mkdir -p msys-recipe && cd msys-recipe
for f in PKGBUILD $(curl -fsSL https://api.github.com/repos/msys2/MINGW-packages/contents/mingw-w64-kicad | grep -o '"name": "[^"]*"' | cut -d'"' -f4 | grep -v '^PKGBUILD$'); do
  curl -fsSLO "https://raw.githubusercontent.com/msys2/MINGW-packages/master/mingw-w64-kicad/$f"
done
ls -la
echo SRC_DONE
