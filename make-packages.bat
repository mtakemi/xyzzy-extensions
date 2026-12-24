@echo off
setlocal
rem Usage: set XYZZY=folder of xyzzy (built from the xyzzy repository)
rem        make-packages.bat
rem Creates dist\NAME-VERSION.zip for each package in packages.l and writes
rem their SHA-256 into packages.l. Run it before publishing a release.
if "%XYZZY%"=="" (echo Set XYZZY to the folder of xyzzy. 1>&2 & exit /b 2)
if not exist "%XYZZY%\lisp\netinst\setup.l" (echo NetInstaller was not found in "%XYZZY%". 1>&2 & exit /b 2)
set "XYZZYHOME=%XYZZY%"
set XYZZYINIFILE=
set XYZZYCONFIGPATH=
set "MAKE_PACKAGES_REPORT=%TEMP%\make-packages-%RANDOM%%RANDOM%.txt"
rem Do not stop at dialogs: write their messages to this file instead.
set "XYZZY_DIALOG_LOG=%MAKE_PACKAGES_REPORT%.dialog"
"%XYZZY%\xyzzy.exe" -q -trace -l "%~dp0make-packages.l"
set RESULT=%ERRORLEVEL%
for %%f in ("%XYZZY_DIALOG_LOG%" "%MAKE_PACKAGES_REPORT%") do if exist %%f (type %%f & del %%f)
exit /b %RESULT%
