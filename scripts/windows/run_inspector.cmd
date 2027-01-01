@echo off
setlocal DisableDelayedExpansion

set "CMDECK_TAG=cmdeck-inspector"
set "CMDECK_SCRIPT=scripts\windows\run_inspector.cmd"
set "CMDECK_BUILD_SCRIPT=build_inspector.cmd"
set "CMDECK_SUBDIR=inspector"
set "CMDECK_TARGET=cmdeck_inspector"
set "CMDECK_ALLOW_RESET_ROOTFS=0"
set "CMDECK_HELP_USAGE=[files...]"
set "CMDECK_HELP_DETAILS=[file1] [file2 ...]  Files to open in Inspector tabs [.mat, .h5, .fig, .zip, .7z, .tar.*, .dcm, .wav, .json, .xml, .md, ...]"

call "%~dp0_cmdeck_run.cmd" %*
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%
