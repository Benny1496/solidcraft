#!/usr/bin/env python3
"""Run Cargo to its natural boundary; do not terminate a running compiler on a timer."""
import os
import subprocess
import sys

p = subprocess.Popen(sys.argv[1:], start_new_session=True)
rc = p.wait()
try:
    os.killpg(p.pid, 0)
except ProcessLookupError:
    print("T309_PROCESS_GROUP_QUIESCENT", flush=True)
else:
    print("T309_PROCESS_GROUP_NOT_QUIESCENT; checkpoint forbidden", file=sys.stderr, flush=True)
    sys.exit(90)
sys.exit(rc if rc >= 0 else 128-rc)
