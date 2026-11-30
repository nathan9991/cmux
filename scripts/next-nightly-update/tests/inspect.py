#!/usr/bin/env python3
"""Independent content/metadata oracle; never imports repository or user modules."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import sys

# The system Python on some macOS releases omits os.listxattr/getxattr.
# Read the native API directly; do not follow framework symlinks.
libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
libc.listxattr.argtypes = [ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_int]
libc.listxattr.restype = ctypes.c_ssize_t
libc.getxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_void_p, ctypes.c_size_t, ctypes.c_uint32, ctypes.c_int]
libc.getxattr.restype = ctypes.c_ssize_t

def attrs_for(path):
    encoded = os.fsencode(path)
    size = libc.listxattr(encoded, None, 0, 1)
    if size < 0:
        raise OSError(ctypes.get_errno(), str(path))
    names = ctypes.create_string_buffer(size)
    if libc.listxattr(encoded, names, size, 1) < 0:
        raise OSError(ctypes.get_errno(), str(path))
    result = []
    for name in sorted(filter(None, names.raw.split(b"\0"))):
        count = libc.getxattr(encoded, name, None, 0, 0, 1)
        if count < 0:
            raise OSError(ctypes.get_errno(), str(path))
        value = ctypes.create_string_buffer(count)
        if libc.getxattr(encoded, name, value, count, 0, 1) < 0:
            raise OSError(ctypes.get_errno(), str(path))
        result.append([os.fsdecode(name), hashlib.sha256(value.raw).hexdigest()])
    return result


def tree(root, ignore_logs=False, content_only=False):
    root = Path(root)
    entries = []

    def visit(path):
        relative = str(path.relative_to(root))
        if ignore_logs and ("logs" in Path(relative).parts or path.name == "reapply.log"):
            return
        st = path.lstat()
        kind = "link" if path.is_symlink() else "dir" if path.is_dir() else "file"
        entry = [relative, kind, stat.S_IMODE(st.st_mode)]
        if kind == "file":
            digest = hashlib.sha256()
            with path.open("rb") as stream:
                for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                    digest.update(chunk)
            entry += [st.st_size, digest.hexdigest()]
            if not content_only:
                entry += [st.st_mtime_ns]
        elif kind == "link":
            entry += [os.readlink(path)]
        # Directory mtimes change when a transient lock is created then removed.
        if not content_only:
            entry += [attrs_for(path)]
        entries.append(entry)
        if kind == "dir":
            for child in sorted(path.iterdir()):
                visit(child)

    if os.path.lexists(root):
        visit(root)
    return entries


if __name__ == "__main__":
    if sys.argv[1] == "--expect-pristine":
        before, after = map(Path, sys.argv[2:])
        assert tree(before / "Contents", content_only=True) == tree(after / "Contents", content_only=True), "Contents differs from pristine DMG"
        assert tree(before, content_only=True) == tree(after, content_only=True), "Bundle differs from pristine DMG"
        print("Verified pristine bundle: zero differences")
    elif sys.argv[1] == "--expect-next-patch":
        before, after, icns = map(Path, sys.argv[2:])
        left = {entry[0]: entry[1:] for entry in tree(before, content_only=True)}
        right = {entry[0]: entry[1:] for entry in tree(after, content_only=True)}
        changes = sorted(path for path in left.keys() | right.keys() if left.get(path) != right.get(path))
        expected = ["Contents/Resources/AppIcon-Nightly.icns", "Contents/Resources/Assets.car"]
        assert changes == expected, f"Unexpected bundle differences: {changes}"
        catalog = "Contents/Resources/Assets.car"
        assert (after / catalog).read_bytes() == (before / catalog).read_bytes().replace(b"AppIcon-Nightly", b"AppIcon-Xightly")
        assert (after / expected[0]).read_bytes() == icns.read_bytes()
        print("Verified exact NEXT patch: " + ", ".join(changes))
    elif sys.argv[1] == "--equal-plists":
        # Read the files themselves: defaults/cfprefsd can see a different domain.
        left, right = (plistlib.loads(Path(path).read_bytes()) for path in sys.argv[2:])
        assert left == right, f"Preference values differ: {left!r} != {right!r}"
    else:
        print(json.dumps(tree(sys.argv[1], "--ignore-logs" in sys.argv[2:]), separators=(",", ":")))
