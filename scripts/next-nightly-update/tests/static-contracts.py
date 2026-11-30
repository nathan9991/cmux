#!/usr/bin/env python3
"""The three deliberately static guards requested in the regression brief.

These are narrow source checks, not claims of runtime signal or I/O coverage.
"""
from pathlib import Path
import re
import sys

mode, package = sys.argv[1], Path(sys.argv[2])


def source(name):
    return '\n'.join(line for line in (package / name).read_text().splitlines()
                     if not line.lstrip().startswith('#'))


if mode == 'hook-order':
    hook = source('reapply-icon.sh')
    # generation() performs PlistBuddy work; approval performs ps/lsof work.
    stamp = re.search(r'(?m)^.*(?:-mmin|stat[^\n]*\$STAMP).*$|^.*\[.*-f.*\$STAMP.*$', hook)
    assert stamp, 'No debounce stamp check found'
    work = list(re.finditer(r'\bgeneration\s+["\$]|\bmain_process_launch_approved\s|(?:/|\b)(?:PlistBuddy|ps|lsof)\s', hook))
    assert work, 'No generation/process work found; update this static guard'
    assert stamp.start() < min(match.start() for match in work), 'Debounce must precede PlistBuddy/ps/lsof work'
    # --check legitimately reports approval before the mutating fast path.
    gates = list(re.finditer(r'if\s+!\s+main_process_launch_approved\b', hook))
    applied = re.search(r'if\s+applied\s*;', hook)
    assert gates and applied, 'Missing approval or already-applied branch'
    assert applied.start() < gates[-1].start(), 'Already-applied hook must return before lsof approval'
elif mode == 'rollback-traps':
    hook = source('rollback-next.sh')
    first = re.search(r'\bmv\s+"\$APP"\s+"\$DISPLACED/', hook)
    second = re.search(r'\bmv\s+"\$RESTORE_FROM"\s+"\$APP"', hook)
    assert first and second, 'Locate both rollback app renames for this guard'
    before = hook[:min(first.start(), second.start())]
    # An exit trap interrupts the pair; require deferred status assignment.
    traps = re.findall(r'''trap\s+(['"])(.*?)\1\s+([^\n;]+)''', before)
    for sig in ('INT', 'TERM'):
        assert any(re.search(r'\b' + sig + r'\b', signals)
                   and re.search(r'\b\w+=\d+', body)
                   and not re.search(r'\bexit\b', body)
                   for _, body, signals in traps), f'Rollback must defer {sig} around both renames'
elif mode == 'discovery':
    common = source('lib/common.sh')
    match = re.search(r'(?ms)^discovered_roots\(\).*?(?=^all_roots\(\))', common)
    assert match, 'Locate discovered_roots for this cheap diagnostic guard'
    assert not re.search(r'\b(?:find|ls)\b[^\n]*2\s*>\s*/dev/null', match[0]), \
        'Discovery suppresses find/ls errors; check and report failed enumeration'
else:
    raise SystemExit(f'Unknown static contract: {mode}')
print('PASS static contract: ' + mode)
