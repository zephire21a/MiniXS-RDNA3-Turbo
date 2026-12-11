@echo off
setlocal
rem MiniXS RDNA3 Turbo Launcher Template
rem Set GAME_EXE and RUNTIME_DIR to your local paths before running.
set "REPO=%~dp0.."
for %%I in ("%REPO%") do set "REPO=%%~fI"

set "EXE=%REPO%\target\turbo\MiniXS.exe"
set "RUNTIME_DIR=%REPO%\runtime"
set "GAME_EXE=C:\Path\To\game_scarlett_master.exe"

set "LARP_CACHE_DIR=%RUNTIME_DIR%\cache"
set "LARP_DATA_DIR=%RUNTIME_DIR%\data"
set "LARP_FSR_PATH=%RUNTIME_DIR%\fsr"
set "LARP_SHADER_REPLACE=%REPO%\shaders\rdna3_turbo_dxil"
set "LARP_FRAME_RATE=60"
set "LARP_DSTORAGE_STAGING_MB=128"
set "LARP_DSTORAGE_WORKERS=6"
set "LARP_SUBRENDER_WORKERS=6"
set "LARP_PRELOAD_THREADS=6"
set "LARP_FAST_HEAP_TABLES=1"
set "LARP_OPT_COPY_BATCH=1"
set "LARP_COMPILE_ASYNC=1"
set "LARP_PIPELINE_WAIT_MS=16"
set "LARP_RT_FAST_TRACE=off"
set "LARP_SEND_AS_PREPARED=1"

"%EXE%" run "%GAME_EXE%" --execute -- -skipToIIS
pause
endlocal
