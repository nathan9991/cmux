#!/usr/bin/env python3
"""Reject recursive reads of protected roots in actual bash -x execution traces.

This observes the discovery, report and snapshot paths exercised by T49, including
absolute tool calls and Perl File::Find. It does not claim coverage of unrun paths.
"""
import os
from pathlib import Path
import re
import shlex
import signal
import sys


PREFIX = re.compile(r'^\++ ')
READERS = {
    'du', 'find', 'cp', 'ditto', 'tar',
    'path_bytes', 'fingerprint', 'snapshot_copy', 'clone_copy', 'snapshot_verified_copy',
}


def commands(trace):
    pending = None
    quote = None
    escaped = False
    for line in trace.splitlines(keepends=True):
        if pending is None:
            match = PREFIX.match(line)
            if not match:
                continue
            pending = []
            line = line[match.end():]
        pending.append(line)
        # Track quoting once per character; retrying shlex.split after every
        # continuation line made large fingerprint arguments take minutes.
        for char in line:
            if escaped:
                escaped = False
            elif char == '\\' and quote != "'":
                escaped = True
            elif quote is None and char in "'\"":
                quote = char
            elif char == quote:
                quote = None
        if quote is not None or escaped:
            continue
        args = shlex.split(''.join(pending))
        if args:
            yield args
        pending = None
    assert pending is None, f'Incomplete xtrace command: {pending!r}'


def violations(home, rows):
    # Match lexical paths and their parent aliases without opening a container.
    homes = {os.path.abspath(home), os.path.realpath(home)}
    bases = [str(Path(value) / 'Library' / name)
             for value in homes for name in ('Containers', 'Group Containers')]
    found = []
    for args in rows:
        tool = Path(args[0]).name
        recursive = tool in READERS or (tool == 'perl' and any('File::Find' in arg for arg in args[1:]))
        if not recursive:
            continue
        for arg in args[1:]:
            if not arg.startswith('/'):
                continue
            path = os.path.normpath(arg)
            if any(path == base or path.startswith(base + '/') for base in bases):
                found.append(f'{tool} {arg}')
    return found


def parser_checks():
    # Bash traces fingerprint comparisons as thousands of lines in one quoted
    # argument. Also retain command-looking lines inside quotes as data.
    manifest = ''.join(f'Contents/Resources/file-{n}\tf\t644\t42\t' + 'a' * 64 + '\n'
                       for n in range(4500))
    arguments = ['[', manifest, '=', manifest, ']']
    quoted = ['printf', '%s\n', "a'b\\c\n+ find /tmp/data only\n\"quoted\"\n"]
    trace = ('untraced diagnostic\n+ ' + shlex.join(arguments) + '\n++ '
             + shlex.join(quoted) + '\n+ exit 5\n')
    assert list(commands(trace)) == [arguments, quoted, ['exit', '5']]
    assert list(commands('+ printf "a\\\"b\n+ data" c\\ d\n')) == [
        ['printf', 'a"b\n+ data', 'c d']]
    for incomplete in ("+ printf 'unfinished\n", '+ printf "unfinished\n'):
        try:
            list(commands(incomplete))
        except AssertionError:
            pass
        else:
            raise AssertionError('Incomplete trace was accepted')
    home = '/tmp/cmux test home'
    for directory in ('Containers', 'Group Containers'):
        root = f'{home}/Library/{directory}'
        target = f'{root}/com.cmuxterm.app.nightly.share'
        for tool in sorted(READERS):
            for path in (root, target, target + '/blocked/marker'):
                trace = '+ ' + shlex.join(['/bin/' + tool, path])
                assert violations(home, list(commands(trace))), (tool, path)
        trace = '++ /usr/bin/perl -MFile::Find -e \'\nfind({no_chdir=>1}, shift);\n\' ' + shlex.quote(target)
        assert violations(home, list(commands(trace))), trace
        assert not violations(home, [['printf', '%s\n', target], ['find', root + '-other']])
    print('PASS protected-trace checker self-test')


def self_test():
    # Start the deadline after Python has launched. Process startup is not the
    # regression: repeatedly parsing a growing multiline argument is.
    def timeout(_signum, _frame):
        raise AssertionError('Trace parser self-test exceeded 30 seconds')

    previous = signal.signal(signal.SIGALRM, timeout)
    signal.alarm(30)
    try:
        parser_checks()
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, previous)


if __name__ == '__main__':
    if sys.argv[1:] == ['--self-test']:
        self_test()
    else:
        home, *files = sys.argv[1:]
        assert files, 'Expected dry-run and install traces'
        rows = [args for filename in files for args in commands(Path(filename).read_text())]
        observed = {Path(args[0]).name for args in rows}
        assert {'discovered_roots', 'report_roots', 'snapshot_profile'} <= observed, \
            'Missing discovery/report/snapshot execution evidence'
        failures = violations(home, rows)
        assert not failures, 'Protected traversal/sizing/copy calls:\n' + '\n'.join(failures)
        print('PASS no protected traversal in discovery/report/snapshot execution traces')
