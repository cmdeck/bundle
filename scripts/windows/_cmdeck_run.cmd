@echo off
setlocal DisableDelayedExpansion

rem Shared parameterized run driver for cmdeck desktop applications
rem (cmdeck_inspector, cmdeck_commander, cmdeck_shell_host).
rem Keeps DelayedExpansion DISABLED so file paths containing '!', spaces, or Cyrillic are forwarded intact.

if not defined CMDECK_TAG (
    echo [cmdeck-run] ERROR: _cmdeck_run.cmd must be invoked via run_inspector.cmd, run_commander.cmd, or run_shell.cmd
    endlocal & exit /b 2
)

for %%I in ("%~dp0..\..") do set "BUNDLE_DIR=%%~fI"
if defined CMDECK_BUILD_DIR (
    set "BUILD_DIR=%CMDECK_BUILD_DIR%"
) else (
    set "BUILD_DIR=%BUNDLE_DIR%\build"
)

set "CONFIG=Release"
set "FORCE_BUILD=0"
set "RESET_ROOTFS=0"
set "DRY_RUN=0"
set "APP_ARGS="

:parse_args
if "%~1"=="" goto args_done
if "%~1"=="--" (
    shift
    goto collect_rest
)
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
if /I "%~1"=="--dry-run" (
    set "DRY_RUN=1"
    shift
    goto parse_args
)
if "%CMDECK_ALLOW_RESET_ROOTFS%"=="1" (
    if /I "%~1"=="--reset-rootfs" (
        set "RESET_ROOTFS=1"
        shift
        goto parse_args
    )
)
if /I "%~1"=="--build-dir" (
    if "%~2"=="" (
        echo [%CMDECK_TAG%] ERROR: --build-dir requires a path
        endlocal & exit /b 2
    )
    set "BUILD_DIR=%~2"
    shift
    shift
    goto parse_args
)
if /I "%~1"=="-h" goto show_help
if /I "%~1"=="--help" goto show_help

set APP_ARGS=%APP_ARGS% %1
shift
goto parse_args

:collect_rest
if "%~1"=="" goto args_done
set APP_ARGS=%APP_ARGS% %1
shift
goto collect_rest

:show_help
echo Usage: %CMDECK_SCRIPT% [Release^|Debug^|RelWithDebInfo^|MinSizeRel] [options] %CMDECK_HELP_USAGE%
echo.
echo Options:
echo   Release^|Debug^|RelWithDebInfo^|MinSizeRel  Build configuration ^(default: Release^)
echo   -b, --build                              Rebuild %CMDECK_TARGET% before launching
if "%CMDECK_ALLOW_RESET_ROOTFS%"=="1" (
    echo   --reset-rootfs                           Delete default cmdeck_host_rootfs sandbox before launch
)
echo   --build-dir DIR                          Override CMake build directory ^(default: ^<bundle^>\build^)
echo   --dry-run                                Resolve/build binary and print launch command without opening window
echo   -h, --help                               Show this help message
if not defined CMDECK_HELP_DETAILS goto show_help_done
echo.
echo Forwarded arguments to %CMDECK_TARGET%.exe:
echo   %CMDECK_HELP_DETAILS%
:show_help_done
endlocal & exit /b 0

:args_done
call :resolve_exe

if not defined EXE_PATH set "FORCE_BUILD=1"

if "%FORCE_BUILD%"=="1" (
    call "%~dp0%CMDECK_BUILD_SCRIPT%" "%CONFIG%" --build-dir "%BUILD_DIR%"
    if errorlevel 1 (
        endlocal & exit /b 1
    )
    call :resolve_exe
)

if not defined EXE_PATH (
    echo [%CMDECK_TAG%] ERROR: %CMDECK_TARGET%.exe not found under "%BUILD_DIR%\%CMDECK_SUBDIR%"
    endlocal & exit /b 1
)

if "%RESET_ROOTFS%"=="1" (
    if exist "%EXE_DIR%\cmdeck_host_rootfs" (
        echo [%CMDECK_TAG%] Resetting sandbox rootfs: "%EXE_DIR%\cmdeck_host_rootfs"
        rmdir /S /Q "%EXE_DIR%\cmdeck_host_rootfs"
    )
)

echo [%CMDECK_TAG%] Launching: "%EXE_PATH%"%APP_ARGS%
if "%DRY_RUN%"=="1" (
    endlocal & exit /b 0
)

"%EXE_PATH%"%APP_ARGS%
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%

:resolve_exe
set "EXE_PATH="
set "EXE_DIR="
if exist "%BUILD_DIR%\%CMDECK_SUBDIR%\%CONFIG%\%CMDECK_TARGET%.exe" (
    set "EXE_DIR=%BUILD_DIR%\%CMDECK_SUBDIR%\%CONFIG%"
    set "EXE_PATH=%BUILD_DIR%\%CMDECK_SUBDIR%\%CONFIG%\%CMDECK_TARGET%.exe"
) else if exist "%BUILD_DIR%\%CMDECK_SUBDIR%\%CMDECK_TARGET%.exe" (
    set "EXE_DIR=%BUILD_DIR%\%CMDECK_SUBDIR%"
    set "EXE_PATH=%BUILD_DIR%\%CMDECK_SUBDIR%\%CMDECK_TARGET%.exe"
)
exit /b 0
