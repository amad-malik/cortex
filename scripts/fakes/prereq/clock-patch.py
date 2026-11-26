#!/usr/bin/env python3
"""Run stdin Python with a VIRTUAL clock (L12, reviewer-a a9ca8b6a: the shared 45 second budget of one repomd.xml fetch): time.monotonic() is a counter that moves ONLY when a curl subprocess has finished,
by FAKE_CLOCK_STEP seconds. No real waiting; nothing else is changed."""
import os
import subprocess
import sys
import time

clock = [1000.0]
step = float(os.environ["FAKE_CLOCK_STEP"])
real_run = subprocess.run


def run(*args, **kwargs):
    result = real_run(*args, **kwargs)
    command = args[0] if args else kwargs.get("args")
    if command and command[0] == "curl":
        clock[0] += step
    return result


subprocess.run = run
time.monotonic = lambda: clock[0]
sys.argv[0] = "-"
exec(compile(sys.stdin.read(), "<fake-stdin>", "exec"), {"__name__": "__main__"})
