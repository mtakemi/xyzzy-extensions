@echo off
setlocal
rem Usage: set XYZZY=folder of xyzzy (built from the xyzzy repository)
rem        run-tests.bat [TESTS...]   (default: all tests of tramp and xygit)
if "%XYZZY%"=="" (echo Set XYZZY to the folder of xyzzy. 1>&2 & exit /b 2)
if not exist "%XYZZY%\run-tests.bat" (echo run-tests.bat was not found in "%XYZZY%". 1>&2 & exit /b 2)
set ARGS=
if "%~1"=="" (for %%f in ("%~dp0tramp\tests\*-tests.l" "%~dp0xygit\*-tests.l") do call :add "%%~ff") else (for %%f in (%*) do call :add "%%~ff")
call "%XYZZY%\run-tests.bat" -batch %ARGS%
exit /b %ERRORLEVEL%

:add
set ARGS=%ARGS% %1
exit /b 0
