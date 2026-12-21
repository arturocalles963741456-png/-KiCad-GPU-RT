@echo off
rem KiCad 10.0.9 con trazado de rayos por GPU (compilado por Sebas, MSYS2 UCRT64).
rem Usa las DLL de D:\msys64\ucrt64 y las librerias / modelos 3D del KiCad oficial 10.0.
rem KICAD_RT_GPU=0 -> trazado de rayos por CPU como siempre (para comparar).
set "PATH=D:\KiCad-GPU\bin;D:\msys64\ucrt64\bin;%PATH%"
if not defined KICAD_RT_GPU set "KICAD_RT_GPU=0"
set "KIOFF=C:\Program Files\KiCad\10.0\share\kicad"
set "KICAD10_SYMBOL_DIR=%KIOFF%\symbols"
set "KICAD10_FOOTPRINT_DIR=%KIOFF%\footprints"
set "KICAD10_3DMODEL_DIR=%KIOFF%\3dmodels"
set "KICAD10_TEMPLATE_DIR=%KIOFF%\template"
rem Trazas del motor GPU en la ventana de depuracion (DebugView): set WXTRACE=KI_TRACE_RT_GPU
start "" "D:\KiCad-GPU\bin\kicad.exe" %*
