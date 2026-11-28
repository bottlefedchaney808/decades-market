@echo off
rem Starts the market pipeline watcher in THIS terminal (independent of DSH).
rem Keep this window open while you play; close it to stop the watcher.
cd /d "%~dp0"
python tools\wowd.py --interval 300
pause
