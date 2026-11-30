#!/usr/bin/env python3
"""Hold read-only bundle mappings until the test stops this outside process."""

from contextlib import ExitStack
import mmap
from pathlib import Path
import sys
import time


*resources, ready = map(Path, sys.argv[1:])
assert len(resources) == 2, "Expected localized strings and a Mach-O mapping"
with ExitStack() as stack:
    for resource in resources:
        stream = stack.enter_context(resource.open("rb"))
        mapping = stack.enter_context(mmap.mmap(stream.fileno(), 0, access=mmap.ACCESS_READ))
        # Fault a page in before publishing readiness; keep both mmaps alive.
        assert mapping[0:1], f"Empty mapping: {resource}"
    ready.write_text("mapped\n")
    while True:
        time.sleep(60)
