#!/usr/bin/env python3
"""Bound a test command; kill only the process group this test created."""
import os
import signal
import subprocess
import sys

child = None


def stop():
    if child is None:
        return
    try:
        os.killpg(child.pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    try:
        child.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass
    # A blocked copier may outlive the shell. This group is test-owned.
    try:
        os.killpg(child.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    try:
        child.wait(timeout=1)
    except subprocess.TimeoutExpired:
        pass


def interrupted(signum, _frame):
    raise SystemExit(128 + signum)


# Do not leave a new session orphaned if the case supervisor terminates us
# between Popen and handler installation. Pending signals run after assignment.
signals = {signal.SIGTERM, signal.SIGINT, signal.SIGHUP}
old_mask = signal.pthread_sigmask(signal.SIG_BLOCK, signals)
for signum in signals:
    signal.signal(signum, interrupted)


def unblock_child():
    signal.pthread_sigmask(signal.SIG_SETMASK, old_mask)


try:
    try:
        child = subprocess.Popen(
            sys.argv[2:], start_new_session=True, stdin=subprocess.DEVNULL,
            preexec_fn=unblock_child,
        )
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, old_mask)
    try:
        code = child.wait(timeout=float(sys.argv[1]))
    except subprocess.TimeoutExpired:
        print(f'TEST TIMEOUT after {sys.argv[1]} seconds: {sys.argv[2:]}', file=sys.stderr)
        code = 124
finally:
    # A completed command may still have background descendants in its group.
    # Ignore repeated signals from both the shell trap and case supervisor.
    for signum in signals:
        signal.signal(signum, signal.SIG_IGN)
    stop()
raise SystemExit(code if code >= 0 else 128 - code)
