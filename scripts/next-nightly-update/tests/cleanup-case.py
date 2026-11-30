#!/usr/bin/env python3
"""Detach only mounts inside one case, even after the case was killed."""
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys

case_dir = Path(sys.argv[1]).resolve()
if not case_dir.is_dir():
    raise SystemExit(0)

# run.sh also bounds this whole helper, including the info call and filesystem
# cleanup. No caller DMG path or device-wide detach is used for selection.
info = subprocess.run(
    ['/usr/bin/hdiutil', 'info', '-plist'], stdin=subprocess.DEVNULL,
    stdout=subprocess.PIPE, check=True, timeout=5,
)
failed = False
for image in plistlib.loads(info.stdout).get('images', []):
    for entity in image.get('system-entities', []):
        mount = entity.get('mount-point')
        if not mount:
            continue
        path = Path(mount).resolve()
        if case_dir not in path.parents:
            continue
        detached = False
        for force in ([], ['-force']):
            try:
                result = subprocess.run(
                    ['/usr/bin/hdiutil', 'detach', *force, mount],
                    stdin=subprocess.DEVNULL, timeout=5,
                )
                if result.returncode == 0:
                    detached = True
                    break
            except subprocess.TimeoutExpired:
                pass
        if not detached:
            print(f'Could not detach test mount: {mount}', file=sys.stderr)
            failed = True
if failed:
    raise SystemExit(1)

# T14/T39/T49 can leave unwritable or unreadable scratch on failure. Unlock
# children before os.walk enters them, only after private mounts are gone.
# Never follow fixture symlinks, including the protected-container link fixture.
for root, dirs, _files in os.walk(case_dir, followlinks=False):
    os.chmod(root, os.stat(root).st_mode | 0o700)
    for name in dirs:
        child = Path(root) / name
        mode = child.lstat().st_mode
        if stat.S_ISDIR(mode):
            os.chmod(child, mode | 0o700)
