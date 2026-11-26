#!/usr/bin/env python3
"""0.2.3 L2 (W1-303g): a SECOND interrupt while a prerequisite subshell is removing its stage must not leave the stage behind.

The subshells' cleanup ran under 'trap exit 130' for HUP, INT and TERM: a second signal during the rm ran 'exit 130' INSIDE the EXIT trap and cut the removal.
Two legs (the requalify subshell and the package subshell), each with a fake rm (a shell function: it stalls, tells the test, waits for 'go', then removes
with the real rm): a first SIGTERM to this test's private process group while the stage is live, a SECOND signal (TERM in the requalify leg, INT in the
packages leg) while the rm is stalled; the stage must be gone, the removal must have run EXACTLY ONCE (a second signal neither cuts it nor starts it again: the signals are
ignored from its first statement) and the status of the packages subshell must be the first signal's (130).
"""
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import time

if len(sys.argv) != 6 or sys.argv[5] not in ("C", "C.utf8"):
    raise SystemExit("FAIL L2-00: invalid helper arguments")
include, shell, fake_bin, directory, locale = sys.argv[1:6]
directory = Path(directory)

# Each leg: its name, the second signal, the subshell body, the status the subshell must end with (None: the function maps it, only the stage is judged).
# The outer shell ignores the group's signals (a forked subshell can still trap them) and writes the subshell's status to a file.
# Each leg is: The requalify leg runs the real function up to its live stage (prereq_os_ok blocks on the FIFO).
# The packages leg makes a live stage of its own and arms the package subshell's REAL traps through the one function that arms them.
LEGS = (
    ("requalify", signal.SIGTERM, "prereq_requalify_compose", None),
    ("packages", signal.SIGINT,
     'pq_entry_stage=$(/usr/bin/mktemp -d "$HOME/.cortex-prereq.XXXXXXXX") || exit 9; PREREQ_ROOT_STAGE=; pq_requalify_stage=; pq_arm_packages_traps; '
     ': > "$SIGNAL_READY"; IFS= read -r unused < "$SIGNAL_FIFO"; exit 0', 130),
)
PROGRAM = """
. "$1"
say() { :; }
prereq_os_ok() { printf '%s\\n' ready > "$SIGNAL_READY"; IFS= read -r unused < "$SIGNAL_FIFO"; }
rm() {
  case $* in
    *.cortex-prereq.*) printf '%s\\n' "$*" >> "$L2_RM_LOG"; : > "$L2_RM_HERE"; while [ ! -e "$L2_RM_GO" ]; do /usr/bin/sleep 0.02; done ;;
  esac
  /usr/bin/rm "$@"
}
EX_PREREQ=3
trap '' HUP INT TERM
( BODY )
printf '%s\\n' "$?" > "$L2_STATUS"
"""

failures = []
for leg, second, body, want in LEGS:
    home = directory / ("l2-home-" + leg)
    home.mkdir(mode=0o700)
    fifo = directory / ("l2-fifo-" + leg)
    ready = directory / ("l2-ready-" + leg)
    here = directory / ("l2-rm-here-" + leg)
    go = directory / ("l2-go-" + leg)
    status = directory / ("l2-status-" + leg)
    rmlog = directory / ("l2-rmlog-" + leg)
    os.mkfifo(fifo)
    env = {"PATH": fake_bin, "HOME": str(home), "LC_ALL": locale, "SIGNAL_FIFO": str(fifo), "SIGNAL_READY": str(ready),
           "L2_RM_HERE": str(here), "L2_RM_GO": str(go), "L2_STATUS": str(status), "L2_RM_LOG": str(rmlog),
           "FAKE_LOG": str(directory / "log"), "FAKE_STATE_DIR": str(directory / "state")}
    proc = subprocess.Popen([shell, "-c", PROGRAM.replace("BODY", body), "sh", include], env=env, stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL, start_new_session=True)
    handles = []
    problem = None
    try:
        deadline = time.monotonic() + 10
        while not ready.exists() and proc.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        if not ready.exists() or proc.poll() is not None:
            raise RuntimeError("did not reach the live stage")
        # Capture handles of every member of the private session while the stage is live (the outer shell can exit before a cleanup shell does).
        for entry in Path("/proc").iterdir():
            if not entry.name.isdecimal():
                continue
            member = int(entry.name)
            handle = None
            try:
                if os.getpgid(member) != proc.pid or entry.stat().st_uid != os.getuid():
                    continue
                handle = os.pidfd_open(member)
                if os.getpgid(member) != proc.pid:
                    os.close(handle)
                    continue
            except ProcessLookupError:
                if handle is not None:
                    os.close(handle)
                continue
            handles.append(handle)
        deadline = time.monotonic() + 15
        os.killpg(proc.pid, signal.SIGTERM)                       # the FIRST signal
        try:
            writer = os.open(fifo, os.O_WRONLY | os.O_NONBLOCK)
            os.write(writer, b"stop\n")
            os.close(writer)
        except OSError:
            pass
        while not here.exists() and proc.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        if not here.exists():
            raise RuntimeError("the cleanup never reached its rm (the cell would prove nothing)")
        os.killpg(proc.pid, second)                               # the SECOND signal, while the rm is stalled
        time.sleep(0.3)                                           # delivered and acted on before the rm is released
        go.write_text("go\n")
        try:
            proc.wait(timeout=max(0.1, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            raise RuntimeError("the subshell did not end")
        pending = set(handles)
        poller = select.poll()
        for handle in handles:
            poller.register(handle, select.POLLIN)
        while pending:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise RuntimeError("a cleanup shell did not exit within 15 seconds")
            for handle, event in poller.poll(max(1, int(remaining * 1000))):
                if event & select.POLLIN:
                    pending.remove(handle)
                    poller.unregister(handle)
        left = list(home.glob(".cortex-prereq.*"))
        if left:
            problem = "the stage remains after a second signal during its removal (" + left[0].name + ")"
        elif (rmlog.read_text().count("\n") if rmlog.exists() else 0) != 1:
            problem = "the stage removal ran %d times: a second signal must neither cut it nor start it again" % (rmlog.read_text().count("\n") if rmlog.exists() else 0)
        elif want is not None:
            got = status.read_text().strip() if status.exists() else "none"
            if got != str(want):
                problem = "the subshell's status is %s, the first signal's is %d" % (got, want)
    except (OSError, RuntimeError) as error:
        problem = str(error)
    finally:
        go.write_text("go\n")
        for handle in handles:
            try:
                signal.pidfd_send_signal(handle, signal.SIGKILL)
            except (ProcessLookupError, OSError):
                pass
            os.close(handle)
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        for leftover in (fifo, ready, here, go, status, rmlog):
            leftover.unlink(missing_ok=True)
    if problem:
        failures.append(leg + ": " + problem)
if failures:
    raise SystemExit("FAIL L2 second-signal cleanup: " + "; ".join(failures))
print("ok L2 a second interrupt during the stage removal leaves no stage and keeps the first status (requalify and packages subshells)")
