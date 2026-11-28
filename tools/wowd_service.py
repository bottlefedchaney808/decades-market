"""wowd_service.py -- windowless launcher for the watcher (run by the 'DecadesMarket Pipeline' scheduled task).

Sends everything wowd prints to out/wowd.log (line-buffered, trimmed to the last ~1 MB at start) and runs
the daemon with --sync-game. For a console you can watch, use run_watcher.bat instead.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
LOG = os.path.join(ROOT, "out", "wowd.log")

os.makedirs(os.path.dirname(LOG), exist_ok=True)
try:
    if os.path.getsize(LOG) > 2_000_000:
        with open(LOG, "rb") as fh:
            fh.seek(-1_000_000, os.SEEK_END)
            tail = fh.read()
        with open(LOG, "wb") as fh:
            fh.write(tail)
except OSError:
    pass

sys.stdout = sys.stderr = open(LOG, "a", buffering=1, encoding="utf-8", errors="replace")
sys.path.insert(0, HERE)
import time  # noqa: E402
print(f"--- wowd_service start {time.strftime('%Y-%m-%d %H:%M:%S')}")

import wowd  # noqa: E402

wowd.main(["--interval", "300", "--sync-game"])
