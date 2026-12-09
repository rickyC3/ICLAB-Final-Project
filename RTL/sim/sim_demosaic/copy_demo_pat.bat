@echo off
rem Copy DPC output and Demosaic golden into pat\ (run on Windows before zipping)
rem DATA = Final_Project\data (this file is in Final_Project\hw\sim\demosaic)
cd /d "%~dp0"
set DATA=%~dp0..\..\..\data
if not exist pat mkdir pat
copy /Y "%DATA%\DPC_fix\light_0.dat" pat\dpc_0.dat >nul
copy /Y "%DATA%\Demosaic\light_0_R.dat" pat\demo_0_R.dat >nul
copy /Y "%DATA%\Demosaic\light_0_G.dat" pat\demo_0_G.dat >nul
copy /Y "%DATA%\Demosaic\light_0_B.dat" pat\demo_0_B.dat >nul
dir /b pat
pause
