@echo off
setlocal EnableDelayedExpansion

rem Configure and build the local cmdeck desktop shell preview (cmdeck_shell_host.exe)
rem via cmdeck/bundle.
rem
rem Usage:
rem   scripts\windows\build_shell.cmd [Release|Debug|RelWithDebInfo|MinSizeRel] [options]
rem
rem Options:
rem   -c, --clean          Remove build directory before configuring
rem   -r, --reconfigure    Force CMake re-configuration
rem   -t, --test           Also build and run shell host unit & guideline tests
rem   --build-dir DIR      Override CMake build directory (default: <bundle>\build)
rem   -j, --jobs N         Parallel build jobs
rem   -h, --help           Show this help message

for %%I in ("%~dp0..\..") do set "BUNDLE_DIR=%%~fI"
if defined CMDECK_BUILD_DIR (
    set "BUILD_DIR=%CMDECK_BUILD_DIR%"
) else (
    set "BUILD_DIR=%BUNDLE_DIR%\build"
)

set "CONFIG=Release"
set "CLEAN_BUILD=0"
set "FORCE_CONFIGURE=0"
set "RUN_TESTS=0"
set "JOBS="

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
if /I "%~1"=="-c" (
    set "CLEAN_BUILD=1"
    shift
    goto parse_args
)
if /I "%~1"=="--clean" (
    set "CLEAN_BUILD=1"
    shift
    goto parse_args
)
if /I "%~1"=="-r" (
    set "FORCE_CONFIGURE=1"
    shift
    goto parse_args
)
if /I "%~1"=="--reconfigure" (
    set "FORCE_CONFIGURE=1"
    shift
    goto parse_args
)
if /I "%~1"=="-t" (
    set "RUN_TESTS=1"
    shift
    goto parse_args
)
if /I "%~1"=="--test" (
    set "RUN_TESTS=1"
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
if /I "%~1"=="-j" goto parse_jobs
if /I "%~1"=="--jobs" goto parse_jobs
if /I "%~1"=="-h" goto show_help
if /I "%~1"=="--help" goto show_help

echo [cmdeck-shell] ERROR: Unknown argument "%~1" (use --help for usage)
endlocal & exit /b 2

:parse_jobs
if "%~2"=="" (
    echo [cmdeck-shell] ERROR: --jobs requires a number
    endlocal & exit /b 2
)
set "JOBS=%~2"
shift
shift
goto parse_args

:show_help
echo Usage: scripts\windows\build_shell.cmd [Release^|Debug^|RelWithDebInfo^|MinSizeRel] [options]
echo.
echo Options:
echo   Release^|Debug^|RelWithDebInfo^|MinSizeRel  Build configuration ^(default: Release^)
echo   -c, --clean                              Delete build directory before configuring
echo   -r, --reconfigure                        Force CMake re-configuration
echo   -t, --test                               Build and run shell host unit ^& header tests
echo   --build-dir DIR                          Override CMake build directory ^(default: ^<bundle^>\build^)
echo   -j, --jobs N                             Parallel build jobs
echo   -h, --help                               Show this help message
endlocal & exit /b 0

:args_done
echo ============================================================
echo  cmdeck Shell Host Preview Build ^(%CONFIG%^)
echo  Bundle : %BUNDLE_DIR%
echo  Build  : %BUILD_DIR%
echo ============================================================

rem Stop running preview instance so MSVC linker can overwrite cmdeck_shell_host.exe cleanly
taskkill /F /IM cmdeck_shell_host.exe >nul 2>&1

if "%CLEAN_BUILD%"=="1" (
    if exist "%BUILD_DIR%" (
        echo [cmdeck-shell] Removing build directory: "%BUILD_DIR%"
        rmdir /S /Q "%BUILD_DIR%"
    )
)

set "NEEDS_CONFIGURE=%FORCE_CONFIGURE%"
if exist "%BUILD_DIR%\CMakeCache.txt" (
    for /f "tokens=2 delims==" %%R in ('findstr /B /C:"CMAKE_ROOT:INTERNAL=" "%BUILD_DIR%\CMakeCache.txt" 2^>nul') do (
        if not exist "%%~R" (
            echo [cmdeck-shell] Installed CMake version changed ^(stale CMAKE_ROOT: %%~R^). Resetting CMake cache...
            del /F /Q "%BUILD_DIR%\CMakeCache.txt" >nul 2>&1
            if exist "%BUILD_DIR%\CMakeFiles" rmdir /S /Q "%BUILD_DIR%\CMakeFiles"
            set "NEEDS_CONFIGURE=1"
        )
    )
)
if not exist "%BUILD_DIR%\CMakeCache.txt" set "NEEDS_CONFIGURE=1"

if "%NEEDS_CONFIGURE%"=="1" (
    echo [cmdeck-shell] Configuring CMake ^(%CONFIG%^)...
    cmake -S "%BUNDLE_DIR%" -B "%BUILD_DIR%" -DCMAKE_BUILD_TYPE=%CONFIG%
    if errorlevel 1 (
        echo [cmdeck-shell] ERROR: CMake configuration failed!
        endlocal & exit /b 1
    )
)

set "TARGETS=cmdeck_shell_host"
if "%RUN_TESTS%"=="1" set "TARGETS=cmdeck_shell_host test_shell_host"

set "JOB_ARGS=--parallel"
if defined JOBS set "JOB_ARGS=--parallel %JOBS%"

echo [cmdeck-shell] Building %TARGETS% ^(%CONFIG%^)...
cmake --build "%BUILD_DIR%" --config %CONFIG% --target %TARGETS% !JOB_ARGS!
if errorlevel 1 (
    echo [cmdeck-shell] ERROR: Build failed!
    endlocal & exit /b 1
)

if "%RUN_TESTS%"=="1" (
    echo [cmdeck-shell] Running shell host CTest suite ^(%CONFIG%^)...
    ctest --test-dir "%BUILD_DIR%\shell" -C %CONFIG% --output-on-failure
    if errorlevel 1 (
        echo [cmdeck-shell] ERROR: Shell tests failed!
        endlocal & exit /b 1
    )
)

set "EXE_PATH=%BUILD_DIR%\shell\%CONFIG%\cmdeck_shell_host.exe"
if not exist "!EXE_PATH!" if exist "%BUILD_DIR%\shell\cmdeck_shell_host.exe" set "EXE_PATH=%BUILD_DIR%\shell\cmdeck_shell_host.exe"

echo.
echo ============================================================
echo  cmdeck Shell Host build succeeded ^(%CONFIG%^)!
echo  Binary : !EXE_PATH!
echo ============================================================
endlocal & exit /b 0
