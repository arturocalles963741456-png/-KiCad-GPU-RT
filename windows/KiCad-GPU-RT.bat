@echo off
rem KiCad 10.0.9 (Sebas) con el trazado de rayos por GPU ACTIVADO (RTX 3060).
rem La primera vez compila los shaders (unos segundos); luego el driver los guarda.
set "KICAD_RT_GPU=1"
call "%~dp0KiCad-GPU.bat" %*
