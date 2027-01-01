@echo off
setlocal DisableDelayedExpansion

set "CMDECK_TAG=cmdeck-shell"
set "CMDECK_TITLE=cmdeck Shell Host Preview"
set "CMDECK_SCRIPT=scripts\windows\build_shell.cmd"
set "CMDECK_SUBDIR=shell"
set "CMDECK_TARGET=cmdeck_shell_host"
set "CMDECK_TEST_TARGET=test_shell_host"
set "CMDECK_NEED_STANDALONE=0"

call "%~dp0_cmdeck_build.cmd" %*
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%
