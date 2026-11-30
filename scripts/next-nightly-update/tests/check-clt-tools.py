#!/usr/bin/env python3
"""T19: inspect shipped shell source as data; never execute candidate commands."""
from pathlib import Path
import re
import sys

TOOLS = frozenset('lipo otool strings nm xcrun git python python3 clang cc make swift SetFile GetFileInfo Rez DeRez'.split())
SHIPPED = ('install-next.sh', 'rollback-next.sh', 'reapply-icon.sh', 'build-package.sh', 'lib/common.sh')
ABSOLUTE = re.compile(r'/usr/bin/(' + '|'.join(sorted(TOOLS)) + r')(?![\w./-])')
OPERATOR = re.compile(r'(?:[0-9]+)?(?:<<<|<<-|<<|>>|<>|>&|<&|>\||&>|[<>])|&&|\|\||;;|[;&|()]')
ASSIGNMENT = re.compile(r'[a-zA-Z_][a-zA-Z_0-9]*=')


class ShellTokens:
    """Keep word boundaries and nested commands, discarding comments and quoting.

    This is a source guard for these Bash scripts, not an evaluator. Unsupported
    heredocs fail closed so a future addition cannot silently hide commands.
    """

    def __init__(self, source):
        self.source = source
        self.pos = 0
        self.substitutions = []

    def tokens(self, closing=None):
        result = []
        depth = 0
        while self.pos < len(self.source):
            char = self.source[self.pos]
            if char == closing and depth == 0:
                self.pos += 1
                return result
            if char in ' \t\r':
                self.pos += 1
                continue
            if self.source.startswith('\\\n', self.pos):
                self.pos += 2
                continue
            if char == '#':
                end = self.source.find('\n', self.pos)
                self.pos = len(self.source) if end < 0 else end
                continue
            start = self.pos
            op = OPERATOR.match(self.source, start)
            if char == '\n':
                self.pos += 1
                result.append(('op', '\n', start))
            elif op and not self.source.startswith(('<(', '>('), start):
                value = op.group()
                if value.lstrip('0123456789') in ('<<', '<<-'):
                    raise ValueError('heredoc requires explicit scanner support')
                self.pos = op.end()
                depth += (value == '(') - (value == ')')
                result.append(('op', value, start))
            else:
                result.append(('word', self.word(closing), start))
        if closing:
            raise ValueError(f'unterminated command substitution: expected {closing}')
        return result

    def expansion(self):
        if self.source.startswith(('$(', '<(', '>('), self.pos):
            self.pos += 2
            self.substitutions.append(self.tokens(')'))
            return True
        if self.source[self.pos] == '`':
            self.pos += 1
            self.substitutions.append(self.tokens('`'))
            return True
        return False

    def word(self, closing):
        value = ''
        while self.pos < len(self.source):
            char = self.source[self.pos]
            if char == closing or char.isspace():
                break
            if char == '\\':
                self.pos += 1
                if self.pos < len(self.source):
                    if self.source[self.pos] != '\n':
                        value += self.source[self.pos]
                    self.pos += 1
            elif char == "'":
                end = self.source.find("'", self.pos + 1)
                if end < 0:
                    raise ValueError('unterminated single quote')
                value += self.source[self.pos + 1:end]
                self.pos = end + 1
            elif char == '"':
                self.pos += 1
                while self.pos < len(self.source) and self.source[self.pos] != '"':
                    if self.source[self.pos] == '\\':
                        self.pos += 1
                        if self.pos < len(self.source):
                            value += self.source[self.pos]
                            self.pos += 1
                    elif self.expansion():
                        value += '$SUBSTITUTION'
                    else:
                        value += self.source[self.pos]
                        self.pos += 1
                if self.pos == len(self.source):
                    raise ValueError('unterminated double quote')
                self.pos += 1
            elif self.expansion():
                value += '$SUBSTITUTION'
            elif OPERATOR.match(self.source, self.pos):
                break
            else:
                value += char
                self.pos += 1
        return value


def command_words(tokens):
    command = True
    redirect = False
    loop_header = False
    cases = []
    wrapper = None
    skip_operand = False
    index = 0
    while index < len(tokens):
        kind, word, offset = tokens[index]
        following = [token[1] for token in tokens[index + 1:index + 3]]
        index += 1
        if cases and cases[-1] != 'body':
            if cases[-1] == 'subject' and word == 'in':
                cases[-1] = 'pattern'
            elif cases[-1] == 'pattern' and kind == 'op' and word == ')':
                cases[-1] = 'body'
                command = True
            elif word == 'esac':
                cases.pop()
            continue
        if loop_header:
            if word == 'do':
                loop_header = False
                command = True
            continue
        if kind == 'op':
            if word == ';;' and cases:
                cases[-1] = 'pattern'
            if '<' in word or '>' in word:
                redirect = True
            else:
                command = True
                wrapper = None
            continue
        if redirect:
            redirect = False
            continue
        if not command:
            continue
        if skip_operand:
            skip_operand = False
            continue
        if wrapper and word.startswith('-'):
            if wrapper == 'command' and word in ('-v', '-V'):
                command = False  # Lookup does not invoke the tool.
            elif (wrapper, word) in (('env', '-u'), ('env', '--unset'), ('exec', '-a'), ('sudo', '-u'), ('sudo', '-g')):
                skip_operand = True
            continue
        if ASSIGNMENT.match(word):
            continue
        if word == 'case':
            cases.append('subject')
            continue
        if word in ('for', 'select'):
            loop_header = True
            continue
        if word == 'esac' and cases:
            cases.pop()
            command = False
            continue
        if word in ('if', 'then', 'elif', 'else', 'while', 'until', 'do', '{', '!', 'time'):
            continue
        if word == 'function':
            skip_operand = True
            continue
        if following == ['(', ')']:
            index += 2  # Function declaration, not an invocation.
            continue
        name = word.rsplit('/', 1)[-1]
        if name in ('command', 'exec', 'env', 'sudo', 'nohup', 'builtin'):
            wrapper = name
            continue
        yield word, offset
        command = False


def violations(source):
    # Absolute shim paths are forbidden everywhere, even in comments or strings.
    found = [(match.start(), match.group()) for match in ABSOLUTE.finditer(source)]
    lexer = ShellTokens(source)
    tokens = lexer.tokens()
    for group in [tokens] + lexer.substitutions:
        for word, offset in command_words(group):
            if word.rsplit('/', 1)[-1] in TOOLS:
                found.append((offset, word))
    return sorted(set(found))


def check_scanner():
    # Prove both sides of the guard without invoking any developer tools.
    for tool in sorted(TOOLS):
        for template in (
            '{} -v', 'if {} -v; then :; fi', ':; {} -v', ': && {} -v', ': || {} -v',
            'echo x | {}', '( {} )', 'f() {{ {}; }}', 'while :; do {}; done',
            'for item in one two; do {}; done', 'case x in x) {} ;; esac',
            'LANG=C {}', '>out {}', '2>/dev/null {}', 'command -- {}',
            'exec {}', 'exec -a name {}', 'env -u NAME A=b {}',
            '"{}"', "'{}'", 'echo "$({} -v)"', 'x=$({})', 'echo `{}`',
            'cat <({})', 'true && \\\n{}',
            '# /usr/bin/{}', "echo '/usr/bin/{}'", '/usr/bin/{} -v',
        ):
            sample = template.format(tool)
            assert violations(sample), f'Missed forbidden command: {sample!r}'
        for sample in (
            f'# {tool}\necho ok', f'echo "{tool}"', f"echo '{tool}'", f'printf "%s" {tool}',
            f"echo 'if {tool}; then {tool}; fi'", f"echo '$({tool})'", f'command -v {tool}',
            f'for item in {tool}; do echo "$item"; done', f'case x in {tool}) echo ok ;; esac',
            f'{tool}() {{ :; }}', f'VALUE={tool}',
        ):
            assert not violations(sample), f'Prose/data treated as a command: {sample!r}'
    assert not violations('file -b app; /usr/bin/file -b app; ditto source dest; /usr/bin/ditto source dest')
    print('PASS CLT scanner command/prose cases')


def main():
    check_scanner()
    if sys.argv[1:] == ['--self-test']:
        return 0
    package = Path(sys.argv[1])
    failed = False
    for relative in SHIPPED:
        path = package / relative
        source = path.read_text()
        try:
            found = violations(source)
        except ValueError as error:
            print(f'{path}: cannot check shell source: {error}', file=sys.stderr)
            failed = True
            continue
        for offset, word in found:
            line = source.count('\n', 0, offset) + 1
            print(f'{path}:{line}: forbidden CLT shim: {word}', file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == '__main__':
    sys.exit(main())
