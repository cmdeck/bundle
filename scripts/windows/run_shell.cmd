@echo off
setlocal DisableDelayedExpansion

set "CMDECK_TAG=cmdeck-shell"
set "CMDECK_SCRIPT=scripts\windows\run_shell.cmd"
set "CMDECK_BUILD_SCRIPT=build_shell.cmd"
set "CMDECK_SUBDIR=shell"
set "CMDECK_TARGET=cmdeck_shell_host"
set "CMDECK_ALLOW_RESET_ROOTFS=1"
set "CMDECK_HELP_USAGE=[app args...]"
set "CMDECK_HELP_DETAILS=--root DIR [custom sandbox VFS root] ; --dump-screenshots DIR [render all shell views to PNG]"

call "%~dp0_cmdeck_run.cmd" %*
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%
