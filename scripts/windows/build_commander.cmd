@echo off
setlocal DisableDelayedExpansion

set "CMDECK_TAG=cmdeck-commander"
set "CMDECK_TITLE=cmdeck Commander"
set "CMDECK_SCRIPT=scripts\windows\build_commander.cmd"
set "CMDECK_SUBDIR=commander"
set "CMDECK_TARGET=cmdeck_commander"
set "CMDECK_TEST_TARGET=test_cmdeck_commander"
set "CMDECK_NEED_STANDALONE=1"

call "%~dp0_cmdeck_build.cmd" %*
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%
