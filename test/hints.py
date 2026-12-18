#!/usr/bin/env python3
"""test/hints.py RIG FILE [--run EXPECT]: every hint of the rule that a
sigil is never put on a path's base compiles.

For each diagnostic of the rule in FILE's check (a sigil on a path's
base, or a written `!` on a slice only read), the hint is applied alone:
its line is replaced by the rewrite, or by the binding and the rewrite
where a temporary is bound first. The rewritten lines must then draw no
error. A diagnostic that gives no rewrite is skipped. With --run, each
rewritten program must also run sanitizer-clean, in debug and with
--release, and print EXPECT. `test/rig.rip` runs it on every `fail` case
that has such a diagnostic. Exits 1, listing each bad hint, if any is.

The fixes of a join's messages (CORE §3, SPEC "A join's messages") are
applied the same way: `` `J` may give … : write `?J` to view it or `+J`
to clone it ``, and each fix on a leaf (`?a` and `?b`, `+a` in its arm,
`?? <d`, `catch +d`), each alternative alone, on the statement's lines.
"""
import os, re, shutil, subprocess, sys, tempfile

BASE_SIGIL = re.compile(r'^(?P<f>.+?):(?P<l>\d+):(?P<c>\d+): error: `(?P<path>[^`]+)`: put the sigil on the whole path, not its base(?P<rest>.*)$')
SLICE = re.compile(r'^(?P<f>.+?):(?P<l>\d+):(?P<c>\d+): error: `[^`]+` here is read, not held: `(?P<path>[^`]+)` only reads the place it reaches\. Write `(?P<fix>[^`]+)`$')
BIND = re.compile(r'bind it to a name first: `(?P<name>\w+) = (?P<made>[^`]+)`, then `(?P<fix>[^`]+)`$')
FIX = re.compile(r'^: `(?P<fix>.+)`$')
ERROR = re.compile(r'^(?P<f>.+?):(?P<l>\d+):(?P<c>\d+): error: (?P<m>.*)$')


GIVE = re.compile(r'^(?P<f>.+?):(?P<l>\d+):(?P<c>\d+): error: `(?P<shown>[^`]+)` may give .*?: write (?P<fixes>.*)$')
ALT = re.compile(r'((?:`[^`]+`(?: and )?)+)(?: in (?:its|their) arms?)? (?:to view it|to clone it|to move it|for a value of its own)')
LEAF_AT = r'(^|= |else |=> |(?<![\w.])\(|\?\? |catch )'
LEAF_END = r'(?=$| if |\)|\s+else|\s+\?\?|\s+catch)'


def check(rig, path):
    r = subprocess.run([rig, 'check', path], capture_output=True, text=True, stdin=subprocess.DEVNULL)
    return r.returncode, r.stderr


def hints(rig, path):
    _, err = check(rig, path)
    base = os.path.basename(path)
    for line in err.splitlines():
        m = BASE_SIGIL.match(line)
        if m and os.path.basename(m.group('f')) == base:
            rest = m.group('rest')
            b = BIND.search(rest)
            f = FIX.match(rest)
            if b:
                yield int(m.group('l')), 'bind', (b.group('name'), b.group('made'), b.group('fix'))
            elif f:
                yield int(m.group('l')), 'line', f.group('fix')
            continue
        m = SLICE.match(line)
        if m and os.path.basename(m.group('f')) == base:
            yield int(m.group('l')), 'path', (m.group('path'), m.group('fix'))
            continue
        m = GIVE.match(line)
        if m and os.path.basename(m.group('f')) == base:
            for alt in ALT.finditer(m.group('fixes')):
                yield int(m.group('l')), 'join', (m.group('shown'), re.findall(r'`([^`]+)`', alt.group(1)))


def column_map(old, new):
    """Each 1-based column of `old` mapped to where it went in `new`."""
    import difflib
    out = {}
    for op, i1, i2, j1, j2 in difflib.SequenceMatcher(None, old, new, autojunk=False).get_opcodes():
        for i in range(i1, max(i2, i1 + 1)):
            out[i + 1] = (j1 + (i - i1) if op == 'equal' else j1) + 1
    return out


def apply(lines, at, kind, fix):
    lines = list(lines)
    text = lines[at - 1]
    indent = text[:len(text) - len(text.lstrip())]
    if kind == 'line':
        lines[at - 1] = indent + fix
        return lines, [at]
    if kind == 'bind':
        name, made, f = fix
        lines[at - 1:at] = [indent + f'{name} = {made}', indent + f]
        return lines, [at, at + 1]
    if kind == 'join':
        return apply_join(lines, at, fix)
    orig, f = fix
    if orig not in text:
        return None, []
    lines[at - 1] = text.replace(orig, f, 1)
    return lines, [at]


def apply_join(lines, at, fix):
    """A join message's alternative applied: the whole join prefixed, or
    each leaf the alternative names rewritten where it stands as a leaf,
    on the statement's lines (the one that holds the join, found up from
    the error's line, and those indented below it)."""
    shown, tokens = fix
    head = shown.rstrip(' :')
    # A bare join is quoted in parentheses it was not written with.
    bare = shown[1:-1] if shown.startswith('(') and shown.endswith(')') else None
    def holds(line):
        return head in line or (bare is not None and bare in line)
    start = at
    while start > 1 and not holds(lines[start - 1]):
        start -= 1
    if not holds(lines[start - 1]):
        return None, []
    indent = len(lines[start - 1]) - len(lines[start - 1].lstrip())
    end = start
    def inside(line):
        if not line.strip():
            return True
        deeper = len(line) - len(line.lstrip()) > indent
        # An `else` at the statement's own indent goes on with it.
        return deeper or (len(line) - len(line.lstrip()) == indent and line.lstrip().startswith('else'))
    while end < len(lines) and inside(lines[end]):
        end += 1
    rows = list(range(start, end + 1))
    if len(tokens) == 1 and tokens[0][1:] == shown and tokens[0][0] in '?+':
        text = lines[start - 1]
        if shown in text:
            lines[start - 1] = text.replace(shown, tokens[0], 1)
        elif shown.startswith('(') and shown.endswith(')') and shown[1:-1] in text:
            lines[start - 1] = text.replace(shown[1:-1], tokens[0], 1)
        else:
            return None, []
        return lines, [start]
    for tok in tokens:
        m = re.match(r'^((?:\?\? |catch )?)([?+<!])(.+)$', tok)
        if not m:
            return None, []
        pre, sigil, leaf = m.groups()
        pat = re.compile((re.escape(pre) if pre else LEAF_AT) + re.escape(leaf) + LEAF_END)
        hit = False
        for r in rows:
            body = lines[r - 1]
            lead = body[:len(body) - len(body.lstrip())]
            new = pat.sub(lambda x: (x.group(0)[:len(x.group(0)) - len(leaf)] + sigil + leaf), body.lstrip())
            if new != body.lstrip():
                lines[r - 1] = lead + new
                hit = True
        if not hit:
            return None, []
    return lines, rows


def main():
    args = sys.argv[1:]
    rig, path = args[0], args[1]
    expect = None
    if len(args) > 3 and args[2] == '--run':
        expect = args[3].encode().decode('unicode_escape')
    src = open(path).read().split('\n')
    bad = []
    count = 0
    work = tempfile.mkdtemp(prefix='rig-hints-')
    try:
        # A multi-module test's directory comes along, for the modules it
        # uses; any other test stands alone.
        home = os.path.join(work, 'p')
        if os.path.basename(path) == 'main.rig':
            shutil.copytree(os.path.dirname(os.path.abspath(path)), home, ignore=shutil.ignore_patterns('.zig-cache'))
        else:
            os.makedirs(home)
        target = os.path.join(home, os.path.basename(path))
        _, err0 = check(rig, path)
        original = set()
        for m in map(ERROR.match, err0.splitlines()):
            if m and os.path.basename(m.group('f')) == os.path.basename(path):
                original.add((int(m.group('l')), int(m.group('c')), m.group('m')))
        for at, kind, fix in hints(rig, path):
            count += 1
            lines, rows = apply(src, at, kind, fix)
            if lines is None:
                bad.append(f'{path}:{at}: the hint cannot be applied: {fix}')
                continue
            with open(target, 'w') as out:
                out.write('\n'.join(lines))
            _, err = check(rig, target)
            # An error is the hint's unless the program drew it before, the
            # same text at the same place: a rewritten line's columns are
            # mapped through the rewrite. A sigil-on-base error on another line
            # is that line's own.
            shift = len(rows) - 1 if kind == 'bind' else 0
            fixed = rows[-1]
            cols = column_map(src[at - 1], lines[fixed - 1])
            left = []
            for m in map(ERROR.match, err.splitlines()):
                if not m or os.path.basename(m.group('f')) != os.path.basename(target) or 'never read' in m.group('m'):
                    continue
                line, col, msg = int(m.group('l')), int(m.group('c')), m.group('m')
                if line in rows:
                    if line == fixed and any(l == at and cols.get(c) == col and t == msg for l, c, t in original):
                        continue
                    left.append(f'{line}:{col}: {msg}')
                    continue
                if 'put the sigil on the whole path, not its base' in msg:
                    continue
                if (line - shift if line > at else line, col, msg) not in original:
                    left.append(f'{line}:{col}: {msg}')
            if left:
                bad.append(f'{path}:{at}: the hint `{" and ".join(fix[1]) if kind == "join" else fix if kind != "bind" else fix[2]}` draws: {left[0]}')
                continue
            if expect is not None:
                env = dict(os.environ, RIG_SANITIZE='1', RIG_OUT_DIR=os.path.join(work, 'out'))
                for mode in ([], ['--release']):
                    r = subprocess.run([rig, 'run'] + mode + [target], capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL)
                    if r.returncode != 0 or r.stdout != expect:
                        bad.append(f'{path}:{at}: the hint runs {mode or "debug"}: status {r.returncode}, {r.stdout!r}, want {expect!r}: {r.stderr[-300:]}')
                        break
            with open(target, 'w') as out:
                out.write('\n'.join(src))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    for b in bad:
        print(b)
    if count == 0 and expect is not None:
        print(f'{path}: no hint to apply')
        sys.exit(1)
    sys.exit(1 if bad else 0)


main()
