@echo off
setlocal EnableDelayedExpansion

rem Launch the local cmdeck desktop shell preview (cmdeck_shell_host.exe),
rem automatically building it first if missing (or when --build is passed).
rem
rem Usage:
rem   scripts\windows\run_shell.cmd [Release|Debug|RelWithDebInfo|MinSizeRel] [options] [app args...]
rem
rem Options:
rem   -b, --build          Build/update cmdeck_shell_host.exe before launching
rem   --reset-rootfs       Wipe sandbox cmdeck_host_rootfs before launching
rem   --build-dir DIR      Override CMake build directory (default: <bundle>\build)
rem   -h, --help           Show this help message
rem
rem Forwarded app arguments:
rem   --root DIR               Custom sandbox VFS root directory
rem   --dump-screenshots DIR   Render headless PNG screenshots of all shell views and exit

for %%I in ("%~dp0..\..") do set "BUNDLE_DIR=%%~fI"
if defined CMDECK_BUILD_DIR (
    set "BUILD_DIR=%CMDECK_BUILD_DIR%"
) else (
    set "BUILD_DIR=%BUNDLE_DIR%\build"
)

set "CONFIG=Release"
set "FORCE_BUILD=0"
set "RESET_ROOTFS=0"
set "APP_ARGS="

:parse_args
if "%~1"=="" goto args_done
if /I "%~1"=="Release" (
    set "CONFIG=Release"
    shift
    goto parse_args
)
if /I "%~1"=="Debug" (
    set "CONFIG=Debug"
    shift
    goto parse_args
)
if /I "%~1"=="RelWithDebInfo" (
    set "CONFIG=RelWithDebInfo"
    shift
    goto parse_args
)
if /I "%~1"=="MinSizeRel" (
    set "CONFIG=MinSizeRel"
    shift
    goto parse_args
)
if /I "%~1"=="-b" (
    set "FORCE_BUILD=1"
    shift
    goto parse_args
)
if /I "%~1"=="--build" (
    set "FORCE_BUILD=1"
    shift
    goto parse_args
)
if /I "%~1"=="--reset-rootfs" (
    set "RESET_ROOTFS=1"
    shift
    goto parse_args
)
if /I "%~1"=="--build-dir" (
    if "%~2"=="" (
        echo [cmdeck-shell] ERROR: --build-dir requires a path
        endlocal & exit /b 2
    )
    set "BUILD_DIR=%~2"
    shift
    shift
    goto parse_args
)
if /I "%~1"=="-h" goto show_help
if /I "%~1"=="--help" goto show_help

set "APP_ARGS=!APP_ARGS! %1"
shift
goto parse_args

:show_help
echo Usage: scripts\windows\run_shell.cmd [Release^|Debug^|RelWithDebInfo^|MinSizeRel] [options] [app args...]
echo.
echo Options:
echo   Release^|Debug^|RelWithDebInfo^|MinSizeRel  Build configuration ^(default: Release^)
echo   -b, --build                              Rebuild cmdeck_shell_host before launching
echo   --reset-rootfs                           Delete default cmdeck_host_rootfs sandbox before launch
echo   --build-dir DIR                          Override CMake build directory ^(default: ^<bundle^>\build^)
echo   -h, --help                               Show this help message
echo.
echo Forwarded arguments to cmdeck_shell_host.exe:
echo   --root DIR                               Use custom sandbox VFS root directory
echo   --dump-screenshots DIR                   Render all shell views to PNG files and exit
endlocal & exit /b 0

:args_done
call :resolve_exe

if not defined EXE_PATH set "FORCE_BUILD=1"

if "%FORCE_BUILD%"=="1" (
    call "%~dp0build_shell.cmd" "%CONFIG%" --build-dir "%BUILD_DIR%"
    if errorlevel 1 (
        endlocal & exit /b 1
    )
    call :resolve_exe
)

if not defined EXE_PATH (
    echo [cmdeck-shell] ERROR: cmdeck_shell_host.exe not found under "%BUILD_DIR%\shell"
    endlocal & exit /b 1
)

if "%RESET_ROOTFS%"=="1" (
    set "DEFAULT_ROOTFS=!EXE_DIR!\cmdeck_host_rootfs"
    if exist "!DEFAULT_ROOTFS!" (
        echo [cmdeck-shell] Resetting sandbox rootfs: "!DEFAULT_ROOTFS!"
        rmdir /S /Q "!DEFAULT_ROOTFS!"
    )
)

echo [cmdeck-shell] Launching: "!EXE_PATH!"!APP_ARGS!
"!EXE_PATH!"!APP_ARGS!
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%

:resolve_exe
set "EXE_PATH="
set "EXE_DIR="
if exist "%BUILD_DIR%\shell\%CONFIG%\cmdeck_shell_host.exe" (
    set "EXE_DIR=%BUILD_DIR%\shell\%CONFIG%"
    set "EXE_PATH=!EXE_DIR!\cmdeck_shell_host.exe"
) else if exist "%BUILD_DIR%\shell\cmdeck_shell_host.exe" (
    set "EXE_DIR=%BUILD_DIR%\shell"
    set "EXE_PATH=!EXE_DIR!\cmdeck_shell_host.exe"
)
exit /b 0
