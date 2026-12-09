@echo off
rem Copy input frames from M31_bin into pat\ (run on Windows before zipping)
cd /d "%~dp0"
set SRC=C:\Users\user\Desktop\ICLAB\Final_Project\M31_bin
for %%f in (bias dark flat) do for %%i in (0 1 2 3 4) do copy /Y "%SRC%\%%f_%%i.dat" pat\ >nul
copy /Y "%SRC%\light_0.dat" pat\ >nul
dir /b pat
pause
