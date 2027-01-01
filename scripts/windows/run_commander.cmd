@echo off
setlocal DisableDelayedExpansion

set "CMDECK_TAG=cmdeck-commander"
set "CMDECK_SCRIPT=scripts\windows\run_commander.cmd"
set "CMDECK_BUILD_SCRIPT=build_commander.cmd"
set "CMDECK_SUBDIR=commander"
set "CMDECK_TARGET=cmdeck_commander"
set "CMDECK_ALLOW_RESET_ROOTFS=0"
set "CMDECK_HELP_USAGE=[left_dir] [right_dir]"
set "CMDECK_HELP_DETAILS=[left_dir] [right_dir]  Optional initial directories for Left and Right Commander panes"

call "%~dp0_cmdeck_run.cmd" %*
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%
