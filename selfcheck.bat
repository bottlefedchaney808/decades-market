@echo off
rem Runs the pipeline selfcheck and keeps the window open.
rem Full log lands in wow_market\out\selfcheck.txt — paste that to the agent.
cd /d "%~dp0"
python tools\selfcheck.py
echo.
echo (log saved to out\selfcheck.txt)
pause
