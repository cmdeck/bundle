@echo off
setlocal DisableDelayedExpansion

rem Shared parameterized build driver for cmdeck desktop applications
rem (cmdeck_inspector, cmdeck_commander, cmdeck_shell_host).

if not defined CMDECK_TAG (
    echo [cmdeck-build] ERROR: _cmdeck_build.cmd must be invoked via build_inspector.cmd, build_commander.cmd, or build_shell.cmd
    endlocal & exit /b 2
)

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
        echo [%CMDECK_TAG%] ERROR: --build-dir requires a path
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

echo [%CMDECK_TAG%] ERROR: Unknown argument "%~1" ^(use --help for usage^)
endlocal & exit /b 2

:parse_jobs
if "%~2"=="" (
    echo [%CMDECK_TAG%] ERROR: --jobs requires a number
    endlocal & exit /b 2
)
set "JOBS=%~2"
shift
shift
goto parse_args

:show_help
echo Usage: %CMDECK_SCRIPT% [Release^|Debug^|RelWithDebInfo^|MinSizeRel] [options]
echo.
echo Options:
echo   Release^|Debug^|RelWithDebInfo^|MinSizeRel  Build configuration ^(default: Release^)
echo   -c, --clean                              Delete build directory before configuring
echo   -r, --reconfigure                        Force CMake re-configuration
echo   -t, --test                               Build and run unit ^& header purity tests ^(KEEL_MEM_DIAG=full^)
echo   --build-dir DIR                          Override CMake build directory ^(default: ^<bundle^>\build^)
echo   -j, --jobs N                             Parallel build jobs
echo   -h, --help                               Show this help message
endlocal & exit /b 0

:args_done
echo ============================================================
echo  %CMDECK_TITLE% Build ^(%CONFIG%^)
echo  Bundle : %BUNDLE_DIR%
echo  Build  : %BUILD_DIR%
echo ============================================================

rem Stop running instance so MSVC linker can overwrite the executable cleanly
taskkill /F /IM "%CMDECK_TARGET%.exe" >nul 2>&1

if "%CLEAN_BUILD%"=="1" (
    if exist "%BUILD_DIR%" (
        echo [%CMDECK_TAG%] Removing build directory: "%BUILD_DIR%"
        rmdir /S /Q "%BUILD_DIR%"
    )
)

set "NEEDS_CONFIGURE=%FORCE_CONFIGURE%"
if exist "%BUILD_DIR%\CMakeCache.txt" (
    for /f "tokens=2 delims==" %%R in ('findstr /B /C:"CMAKE_ROOT:INTERNAL=" "%BUILD_DIR%\CMakeCache.txt" 2^>nul') do (
        if not exist "%%~R" (
            echo [%CMDECK_TAG%] Installed CMake version changed ^(stale CMAKE_ROOT: %%~R^). Resetting CMake cache...
            del /F /Q "%BUILD_DIR%\CMakeCache.txt" >nul 2>&1
            if exist "%BUILD_DIR%\CMakeFiles" rmdir /S /Q "%BUILD_DIR%\CMakeFiles"
            set "NEEDS_CONFIGURE=1"
        )
    )
)
if not exist "%BUILD_DIR%\CMakeCache.txt" set "NEEDS_CONFIGURE=1"

if "%NEEDS_CONFIGURE%"=="0" if exist "%BUILD_DIR%\CMakeCache.txt" (
    findstr /B /C:"CMAKE_CONFIGURATION_TYPES:" "%BUILD_DIR%\CMakeCache.txt" >nul 2>&1
    if errorlevel 1 (
        for /f "tokens=2 delims==" %%T in ('findstr /B /C:"CMAKE_BUILD_TYPE:STRING=" "%BUILD_DIR%\CMakeCache.txt" 2^>nul') do (
            if not "%%~T"=="" if /I not "%%~T"=="%CONFIG%" set "NEEDS_CONFIGURE=1"
        )
    )
    if "%CMDECK_NEED_STANDALONE%"=="1" (
        findstr /B /C:"CMDECK_BUNDLE_BUILD_STANDALONE_APPS:BOOL=OFF" "%BUILD_DIR%\CMakeCache.txt" >nul 2>&1
        if not errorlevel 1 set "NEEDS_CONFIGURE=1"
    )
    if "%RUN_TESTS%"=="1" (
        findstr /B /C:"CMDECK_BUNDLE_BUILD_TESTS:BOOL=OFF" "%BUILD_DIR%\CMakeCache.txt" >nul 2>&1
        if not errorlevel 1 set "NEEDS_CONFIGURE=1"
    )
)

set "CMAKE_EXTRA_ARGS="
if "%CMDECK_NEED_STANDALONE%"=="1" set "CMAKE_EXTRA_ARGS=%CMAKE_EXTRA_ARGS% -DCMDECK_BUNDLE_BUILD_STANDALONE_APPS=ON"
if "%RUN_TESTS%"=="1" set "CMAKE_EXTRA_ARGS=%CMAKE_EXTRA_ARGS% -DCMDECK_BUNDLE_BUILD_TESTS=ON"

if "%NEEDS_CONFIGURE%"=="1" (
    echo [%CMDECK_TAG%] Configuring CMake ^(%CONFIG%^)...
    cmake -S "%BUNDLE_DIR%" -B "%BUILD_DIR%" -DCMAKE_BUILD_TYPE=%CONFIG%%CMAKE_EXTRA_ARGS%
    if errorlevel 1 (
        echo [%CMDECK_TAG%] ERROR: CMake configuration failed!
        endlocal & exit /b 1
    )
)

set "TARGETS=%CMDECK_TARGET%"
if "%RUN_TESTS%"=="1" if defined CMDECK_TEST_TARGET set "TARGETS=%CMDECK_TARGET% %CMDECK_TEST_TARGET%"

set "JOB_ARGS=--parallel"
if defined JOBS set "JOB_ARGS=--parallel %JOBS%"

echo [%CMDECK_TAG%] Building %TARGETS% ^(%CONFIG%^)...
cmake --build "%BUILD_DIR%" --config %CONFIG% --target %TARGETS% %JOB_ARGS%
if errorlevel 1 (
    echo [%CMDECK_TAG%] ERROR: Build failed!
    endlocal & exit /b 1
)

if "%RUN_TESTS%"=="1" (
    echo [%CMDECK_TAG%] Running CTest suite ^(%CONFIG%, KEEL_MEM_DIAG=full^)...
    set "KEEL_MEM_DIAG=full"
    ctest --test-dir "%BUILD_DIR%\%CMDECK_SUBDIR%" -C %CONFIG% --output-on-failure
    if errorlevel 1 (
        echo [%CMDECK_TAG%] ERROR: Tests failed!
        endlocal & exit /b 1
    )
)

set "EXE_PATH=%BUILD_DIR%\%CMDECK_SUBDIR%\%CONFIG%\%CMDECK_TARGET%.exe"
if not exist "%EXE_PATH%" (
    if exist "%BUILD_DIR%\%CMDECK_SUBDIR%\%CMDECK_TARGET%.exe" (
        set "EXE_PATH=%BUILD_DIR%\%CMDECK_SUBDIR%\%CMDECK_TARGET%.exe"
    )
)

echo.
echo ============================================================
echo  %CMDECK_TITLE% build succeeded ^(%CONFIG%^)!
echo  Binary : %EXE_PATH%
echo ============================================================
endlocal & exit /b 0
