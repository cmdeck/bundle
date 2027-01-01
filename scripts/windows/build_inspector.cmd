@echo off
setlocal DisableDelayedExpansion

set "CMDECK_TAG=cmdeck-inspector"
set "CMDECK_TITLE=cmdeck Inspector"
set "CMDECK_SCRIPT=scripts\windows\build_inspector.cmd"
set "CMDECK_SUBDIR=inspector"
set "CMDECK_TARGET=cmdeck_inspector"
set "CMDECK_TEST_TARGET=test_cmdeck_inspector"
set "CMDECK_NEED_STANDALONE=1"

call "%~dp0_cmdeck_build.cmd" %*
set "EXIT_CODE=%ERRORLEVEL%"
endlocal & exit /b %EXIT_CODE%
