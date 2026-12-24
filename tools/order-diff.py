#!/usr/bin/env python3
"""Check that a program's meaning does not hang on what must not matter.

    tools/order-diff.py [--rig BIN] [--tree DIR] [-j N] [--sample M/N]
                        [--modules M/N] [--only REGEX] [--kinds T,R,U] [--most N] [--seeds S]
                        [--seed N] [--grid [M/N]] [--split M/N] [--cuts N] [--run M/N] [--known FILE]
                        [--floor N] [--moved-floor N] [--split-floor N]
                        [--part K/N] [--list] [--out FILE]
    tools/order-diff.py --self-test

The correctness of a program never depends on the numbering or the
declaration order of unrelated types. So each program of the suite,
accepted or refused, of one file or of several modules, is checked again
in copies that differ only there:

  T  1, 2, ... N unused types ahead of the main module's declarations, of
     the other modules', or of both, N past every declaration of one, so
     that each type of one module gets the number of each of another's
  R  the declarations in reverse, and in S random orders (`use`s stay)
  U  unused functions, an API, a type that provides it, and an import
  B  the bounds in other orders, `[M: Mk + Mj]` as `[M: Mj + Mk]`, each
     place apart: an API's method, the type's own, an addition's, a
     caller's, and the APIs a header names. Every one that has two is
     turned alone, all are turned at once, and in S random ways; and an
     accepted program is run each time, with the sanitizer. A message is
     compared by its line and the words it uses, in any order.

--grid adds programs made for it (`grid`): the hole 0.7.9 had, a holder's
`drop` body missed because its generic type had the number of another, was
in none of the suite's programs, nor in their cuts, and is in the grid,
whose programs that ask for it (`drop_reads`) no sample leaves out.

Few programs have several modules, and a number one module takes for its
own when it is another's shows only between two, so with --split a share
of the one-file programs is judged again as two, cut in up to --cuts ways
(`splits`): a type moves with every declaration it needs to a module of
its own, all of it `pub`, and the rest names it there. A cut that does
not get the program's verdict is left out.

`rig check` must give each copy the program's verdict and its messages,
positions mapped back. Any end but accepted or refused (a crash, a time
limit) is reported whatever the copies do. A message that names one of the
types added (`Zq...`) is left out, so an error the compiler wrongly gives
about one is seen where it changes the verdict, and only there. With --run, a sample of the accepted programs is
run too, as T, R, and U change them, and prints the same.

--part K/N judges each Nth of the programs the other options pick, from the
Kth on, so N runs judge each program once, each as one run would (its random
orders hang on its name); --list names the programs and judges none.

The programs are the cases of test/rig as `swarm test/rig.rip tree`
writes them out (--tree, $RIG_TESTS, or .zig-cache/rig-tests/tree).
--sample M/N takes M of every N one-file programs, by a hash of the name,
and --modules M/N of those of several modules, where numbers can clash.
Programs the parser stops at are left out: they have no declarations to
move. In R, a message that names the first of two declarations (ORDERED)
may name the other, and may stand at another of its places.
--grid's programs with bounds (`bounds_grid`) call a method through an API
in each way there is, each over two or three APIs, and print which API's
method they reached, which is known (`EXPECTED`); --bounds M/N takes a
share of these of their own.
--known (test/order-known) lists the differences known, a line each,
`PROGRAM<TAB>KINDS<TAB>WHY`; one no longer seen fails too, where the run
covers it. A line excuses other messages, never another verdict. It prints
each difference, then the tally, and exits 1 on a difference, a stale line,
fewer programs than --floor, or fewer than --moved-floor of which a copy
has a declaration moved."""
import sys, os, re, json, random, itertools, subprocess, shutil, tempfile, collections, multiprocessing as mp, argparse, zlib

DECL = re.compile(r'^(pub |extern |@\w+ )*(obj|enum|error|api|type)\b')

def chunks(text):
    """The file as [kind, lines] chunks: 'use', 'type', or 'other', each with its comments and first line number; None if it cannot be split."""
    lines = text.split('\n')
    if lines and lines[-1] == '': lines.pop()
    out, pend, cur, multi = [], [], None, None
    for i, l in enumerate(lines):
        item = (i + 1, l)
        if multi:
            cur[1].append(item)
            if multi in l: multi = None
            continue
        if l[:1] in ('', ' ', '\t', ')', ']', '}') or l == '\r':
            if l.strip() and cur and pend: cur[1].extend(pend); pend = []  # a comment at the margin inside a body
            (cur[1] if cur and not pend else pend).append(item)
        elif l.startswith('#'):
            pend.append(item)
        else:
            if re.match(r'(else|catch|\|)', l): return None
            kind = 'use' if re.match(r'(pub )?use\b', l) else 'type' if DECL.match(l) else 'other'
            cur = [kind, pend + [item]]; pend = []; out.append(cur)
        for q in ("'''", '"""'):
            if l.count(q) % 2: multi = q
    if pend:
        if out: out[-1][1].extend(pend)
        else: out.append(['other', pend])
    return None if multi else out

def build(ch, front, back, order=None):
    """The text of the chunks with `front` after the uses and `back` at the end, and new line -> old line."""
    uses = [c for c in ch if c[0] == 'use']; rest = [c for c in ch if c[0] != 'use']
    if order is not None: rest = [rest[i] for i in order]
    text, m = [], []
    def put(ls):
        for n, l in ls: text.append(l); m.append(n)
    for c in uses: put(c[1])
    put([(0, l) for l in front])
    for c in rest:
        if text and text[-1].strip() and order is not None: put([(0, '')])
        put(c[1])
    if back: put([(0, '')] + [(0, l) for l in back])
    return '\n'.join(text) + '\n', m

def unused(tag, n):
    out = []
    for i in range(n): out += [f'obj Zq{tag}n{i}', '  zq: Int', '']
    return out

MSG = re.compile(r'^(.*?\.rig):(\d+):(\d+):\s+(error|warning|note): (.*)$')
# Messages about two declarations, or said once for the first of several
# places, whose order in the file they follow.
ORDERED = re.compile(r'duplicate (declaration|member)|provides `.*` twice|which both apply to|both have a member|depends on itself|calls itself through|cannot use `|first declared|is used before it has a value|would store a write view')
SYNTAX = re.compile(r': error: (unexpected |hidden character|unterminated|invalid |a keyword is not|`[^`]*` is a keyword|inconsistent indentation|a tab)')

def ordered(msgs):
    """The errors as R compares them: an ORDERED one by the names it has, wherever it stands; no notes."""
    out = collections.Counter()
    for m, n in msgs.items():
        if ': note: ' in m: continue
        if ORDERED.search(m):
            t = m.split(': error: ', 1)[-1]
            m = re.sub(r'`[^`]*`', '``', t) + ' ' + ' '.join(sorted(set(re.findall(r'\w+', ' '.join(re.findall(r'`([^`]*)`', t))))))
            n = 1
        out[m] = n
    return out

def check(rig, d, main, maps, timeout):
    try: p = subprocess.run([rig, 'check', main], cwd=d, capture_output=True, text=True, errors='replace', timeout=timeout, env=ENV)
    except subprocess.TimeoutExpired: return 'timeout', collections.Counter()
    msgs = collections.Counter()
    def back(f, n):
        m = maps.get(f)
        return n if m is None else (m[n - 1] if 0 < n <= len(m) else -1)
    for l in (p.stderr + p.stdout).split('\n'):
        x = MSG.match(l)
        if not x:
            if re.match(r'^(error|warning|note|thread|panic)', l): msgs[l] += 1
            continue
        f, n, c, k, t = os.path.relpath(os.path.join(d, x[1]), d), int(x[2]), int(x[3]), x[4], x[5]
        if 'Zq' in t or 'zq' in t: continue
        t = re.sub(r'\bline (\d+)', lambda q: f'line {back(f, int(q[1]))}', t)
        t = re.sub(r'(\w+\.rig):(\d+)', lambda q: f'{q[1]}:{back(q[1], int(q[2]))}', t)
        msgs[f'{f}:{back(f, n)}:{c}: {k}: {t}'] += 1
    return p.returncode, msgs

# A list of bounds or of APIs: `M: Mk + lib.Mj`, after `[`, `, `, or a
# header's name.
BOUNDS = re.compile(r'(?<=: )[A-Za-z_][\w.]*(?: \+ [A-Za-z_][\w.]*)+(?=[],\s]|$)')
def places(text):
    """Where the program lists two bounds or more: (line, start, end), on the lines that declare."""
    return [(i, m.start(), m.end()) for i, l in enumerate(text.split('\n')) if re.match(r'\s*(pub )?(fun|sub|obj|enum|api|add)\b', l) for m in BOUNDS.finditer(l.split('#')[0])]

def turned(text, which, turn):
    """The text with each list of `which` in the order `turn` gives it."""
    lines = text.split('\n')
    for i, x, y in sorted(which, reverse=True): lines[i] = lines[i][:x] + ' + '.join(turn(lines[i][x:y].split(' + '))) + lines[i][y:]
    return '\n'.join(lines)

def unordered(msgs):
    """The messages as B compares them: by line and the words each uses, since one that names the first of two bounds names the other."""
    out = collections.Counter()
    for m, n in msgs.items():
        x = re.match(r'(.*?:\d+):-?\d+: (.*)$', m)
        out[f'{x[1]}: ' + ' '.join(sorted(set(re.findall(r'\w+', x[2])))) if x else m] += n
    return out

ENV = {**os.environ, 'RIG_NO_CPUQ': '1'}
NAMED = re.compile(r'^(?:pub |extern |@\w+ )*(?:obj|enum|error|api|type|fun|sub)\s+([A-Za-z_]\w*)|^(?:pub )?([A-Za-z_]\w*)(?::[^=]*)? = ')
WORDS = re.compile(r'"(?:[^"\\]|\\.)*"|#.*|(?<![\w.@])[A-Za-z_]\w*')
def splits(text, rnd, most):
    """A one-file program as main.rig and other.rig, cut in at most `most` ways."""
    ch = chunks(text)
    if ch is None or re.search(r"\bother\b|'''|\"\"\"", text): return
    head = lambda c: next(l for _, l in c[1] if l[:1] not in ('', ' ', '#', ')', ']', '}', '\t'))
    words = lambda c: {w for _, l in c[1] for w in WORDS.findall(l) if w[0] not in '"#'}
    named = {}
    for i, c in enumerate(ch):
        m = NAMED.match(head(c)) if c[0] != 'use' and any(l[:1] not in ('', ' ', '#') for _, l in c[1]) else None
        if m: named.setdefault(m[1] or m[2], i)
    types = [n for n, i in named.items() if ch[i][0] == 'type']
    seen = set()
    for t in rnd.sample(types, len(types)):
        if len(seen) == most: return
        move = needed(ch, named, words, t)
        if frozenset(move) in seen or 'main' not in named or named['main'] in move: continue
        seen.add(frozenset(move)); yield cut(ch, named, move, head)

def needed(ch, named, words, t):
    """The chunks that declare `t` and all it names."""
    move, todo = set(), [t]
    while todo:
        n = todo.pop()
        if named[n] in move: continue
        move.add(named[n]); todo += [w for w in words(ch[named[n]]) if w in named]
    return move

def cut(ch, named, move, head):
    gone = {n for n, i in named.items() if i in move}
    def public(c):
        out = []; obj = re.match(r'(pub )?obj\b', head(c))
        for _, l in c[1]:
            if l == head(c) and not l.startswith('pub '): l = 'pub ' + l
            elif obj and re.match(r'  (\w+: |fun |sub )', l): l = '  pub ' + l[2:]
            out.append(l)
        return out
    far = [l for i, c in enumerate(ch) if i in move for l in public(c) + ['']]
    near = [WORDS.sub(lambda w: 'other.' + w[0] if w[0] in gone else w[0], l) for i, c in enumerate(ch) if i not in move and c[0] != 'use' for _, l in c[1]]
    uses = [(l, re.split(r'[ .]', l.split('#')[0].strip())[-1]) for c in ch if c[0] == 'use' for _, l in c[1] if l.startswith('use ')]
    needs = lambda ls: [l for l, n in uses if any(re.search(rf'\b{re.escape(n)}\b', x) for x in ls)]
    top = lambda ls: ls + [''] if ls else []
    return {'main.rig': '\n'.join(['use other'] + top(needs(near)) + near) + '\n', 'other.rig': '\n'.join(top(needs(far)) + far) + '\n'}

def moved(maps):
    """Whether a copy has a line of the program after one that stood below it."""
    return any(x > y for m in maps for x, y in zip([n for n in m if n], [n for n in m if n][1:]))

def variants(files, main, a, rnd, kinds):
    if 'B' in kinds:
        sites = [(f, s) for f, t in sorted(files.items()) for s in places(t)]
        def bounds(which, turn): return {f: (turned(t, [s for g, s in which if g == f], turn), list(range(1, t.count('\n') + 2))) for f, t in files.items()}
        back = lambda xs: xs[::-1]
        for f, s in sites if len(sites) > 1 else []: yield f'B {f}:{s[0] + 1}', bounds([(f, s)], back)
        if sites: yield 'B all', bounds(sites, back)
        for n in range(a.seeds if sites else 0): yield f'B seed {n}', bounds(sites, lambda xs: rnd.sample(xs, len(xs)))
    ch = {f: chunks(t) for f, t in files.items()}
    if any(c is None for c in ch.values()): return
    others = [f for f in files if f != main]
    # A declaration takes a number, and so does each of its type parameters.
    types = max(sum(c[0] != 'use' for c in x) + sum(l.count('[') for c in x if c[0] == 'type' for _, l in c[1] if l[:1] not in ' #') for x in ch.values())
    whole = lambda **kw: {f: build(ch[f], kw.get('front', {}).get(f, []), kw.get('back', {}).get(f, []), kw.get('order', {}).get(f)) for f in files}
    tag = {f: chr(97 + i % 26) + str(i) for i, f in enumerate(sorted(files))}
    if 'T' in kinds:
        top = min(types + 1, a.most)
        ns = sorted(set(range(1, top + 1)) | {top + 7}) if others else [1, top + 7]
        for n in ns:
            yield f'T main {n}', whole(front={main: unused(tag[main], n)})
            if others:
                yield f'T others {n}', whole(front={f: unused(tag[f], n) for f in others})
                if n in (1, top): yield f'T both {n}', whole(front={f: unused(tag[f], n) for f in files})
    if 'R' in kinds:
        rest = {f: [i for i, c in enumerate([c for c in ch[f] if c[0] != 'use'])] for f in files}
        if any(len(r) > 1 for r in rest.values()):
            yield 'R reverse', whole(order={f: r[::-1] for f, r in rest.items()})
            for s in range(a.seeds):
                yield f'R seed {s}', whole(order={f: rnd.sample(r, len(r)) for f, r in rest.items()})
    if 'U' in kinds:
        add = {}; fr = {}
        for f, t in files.items():
            g = tag[f]; imp = not re.search(r'\bhint\b', t)
            fr[f] = (['use std.hint', ''] if imp else []) + [f'fun zq{g}a(zqn: Int) -> Int', '  zqn + 1', '', f'api Zq{g}Api', '  fun zqm(?@) -> Int', '']
            add[f] = [f'fun zq{g}b(zqx: Float) -> Float', '  hint.opaque(zqx)' if imp else '  zqx', '', f'obj Zq{g}P: Zq{g}Api', '  zq: Int', '', '  fun zqm(?@) -> Int', '    @zq']
        yield 'U', whole(front=fr, back=add)

def run(rig, d, main, timeout, **env):
    """What the program prints and how it ends, but the places a panic names."""
    try: p = subprocess.run([rig, 'run', main], cwd=d, capture_output=True, text=True, errors='replace', timeout=timeout, env={**ENV, **env, 'RIG_OUT_DIR': os.path.join(os.path.dirname(d), 'out')})
    except subprocess.TimeoutExpired: return 'timeout'
    return p.returncode, re.sub(r'\S*/\.zig-cache/\S*', 'PROGRAM', p.stdout)

def pick(name, share):
    m, n = map(int, share.split('/')); return zlib.crc32(name.encode()) % n < m

def one(job):
    name, path, a = job; files = {}
    if isinstance(path, dict): main = 'main.rig'; rest = {}; files = path
    elif os.path.isdir(path):
        main = 'main.rig'
        for r, _, fs in os.walk(path):
            for f in fs:
                p = os.path.join(r, f); files[os.path.relpath(p, path)] = open(p, 'rb').read()
        rest = {f: t for f, t in files.items() if not f.endswith('.rig')}
        files = {f: t.decode('utf-8', 'surrogateescape') for f, t in files.items() if f.endswith('.rig')}
    else:
        main = os.path.basename(path); rest = {}; files = {main: open(path, 'rb').read().decode('utf-8', 'surrogateescape')}
    if any(t.startswith('\ufeff') for t in files.values()): return name, 'syntax', 0, 0, [], 0, 0
    tmp = tempfile.mkdtemp(prefix='order-', dir=a.tmp); d = os.path.join(tmp, 'p')
    def lay(fs):
        shutil.rmtree(d, ignore_errors=True)
        for f, t in [*fs.items(), *rest.items()]:
            p = os.path.join(d, f); os.makedirs(os.path.dirname(p), exist_ok=True)
            open(p, 'wb').write(t if isinstance(t, bytes) else t.encode('utf-8', 'surrogateescape'))
    try:
        lay(files); rc, base = check(a.rig, d, main, {}, a.timeout)
        if any(SYNTAX.search(m) for m in base): return name, 'syntax', 0, 0, [], 0, 0
        by = {'RIG_SANITIZE': '1'} if 'B' in a.kinds and any(places(t) for t in files.values()) else {}
        ran = rc == 0 and (bool(by) or pick('run ' + name, a.run)); said = run(a.rig, d, main, 120, **by) if ran else None
        if ran and run(a.rig, d, main, 120, **by) != said: ran = False
        rnd = random.Random(zlib.crc32(name.encode()) ^ a.seed); diffs = []; n = 0
        if ran and name in EXPECTED and said != (0, EXPECTED[name]): diffs.append({'case': name, 'variant': 'B as written', 'rc': [0, said[0]], 'lost': [f'should print: {EXPECTED[name]}'], 'new': [f'ran: {said}'[:400]]})
        seen = set(); halves = 0; shuffled = set()
        def judge(files, main, rc, base, said, note, kinds):
            n = 0
            for v, changed in variants(files, main, a, rnd, kinds):
                lay({f: t for f, (t, _) in changed.items()}); n += 1
                if v[0] == 'R' and moved(m for _, m in changed.values()): shuffled.add(1)
                rc2, got = check(a.rig, d, main, {f: m for f, (_, m) in changed.items()}, a.timeout)
                x, y = [{'R': ordered, 'B': unordered}.get(v[0], lambda m: m)(m) for m in (base, got)]
                diff = None
                if rc2 != rc or x != y: diff = sorted((x - y).elements())[:6], sorted((y - x).elements())[:6]
                elif said is not None and (v[0] == 'B' or v[0] not in seen):
                    seen.add(v[0]); now = run(a.rig, d, main, 120, **by)
                    if now != said: diff = [f'ran: {said}'[:400]], [f'ran: {now}'[:400]]
                if diff: diffs.append({'case': name, 'variant': v + note, 'rc': [rc, rc2], 'lost': diff[0], 'new': diff[1]})
            return n
        n = judge(files, main, rc, base, said if ran else None, '', a.kinds)
        if len(files) == 1 and not rest and pick('split ' + name, a.split):
            for k, two in enumerate(splits(files[main], rnd, a.cuts)):
                lay(two); rc2, base2 = check(a.rig, d, 'main.rig', {}, a.timeout)
                if rc2 == rc and not any(SYNTAX.search(m) for m in base2): halves += 1; n += judge(two, 'main.rig', rc, base2, None, f', cut {k}', ['T'])
        return name, 'accepted' if rc == 0 else 'refused' if rc == 1 else f'ended {rc}', n, int(ran), diffs, halves, len(shuffled)
    finally: shutil.rmtree(tmp, ignore_errors=True)

# The grid (--grid): programs of two modules, by a property a leaf type of
# `other` has, how a type of `other` holds the leaf, and what of `main` holds
# that. What `main` does is right or wrong by the property alone (RIGHT), but
# that a box has no copy and no `==` (`^D`).
VIEW = '  s = String("a text on the heap, long enough")\n'
LEAVES = {  # name: the leaf's declaration, a leaf value `L`, and main's lines, `W` its holder and MK a new value of it
    'drop_reads': ('pub obj D\n  pub v: ?String\n\n  drop(!@)\n    print("drop reads", @v)', 'other.D(v: ?s)', '  k: W? = none\n' + VIEW + '  k = MK\n  print("set")'),
    'views':      ('pub obj D\n  pub v: ?String', 'other.D(v: ?s)', VIEW + '  k = MK\n  <s\n  use_it(?k)'),
    'views_ok':   ('pub obj D\n  pub v: ?String', 'other.D(v: ?s)', VIEW + '  k = MK\n  use_it(?k)\n  <s'),
    'owns':       ('pub obj D\n  pub s: String', 'other.D(s: String("abc"))', '  k = MK\n  a = k\n  use_it(?k)\n  use_it(?a)'),
    'plain':      ('pub obj D\n  pub n: Int', 'other.D(n: 1)', '  k = MK\n  a = k\n  use_it(?k)\n  use_it(?a)'),
    'unique':     ('pub obj D unique\n  pub n: Int', 'other.D(n: 1)', '  k = MK\n  a = +k\n  use_it(?a)'),
    'drops':      ('pub obj D\n  pub n: Int\n\n  drop(!@)\n    print("drop", @n)', 'other.D(n: 1)', '  k = MK\n  a = +k\n  use_it(?a)'),
    'equal':      ('pub obj D\n  pub n: Int', 'other.D(n: 1)', '  a = MK\n  b = MK\n  print(a == b)'),
    'unequal':    ('pub obj D\n  pub n: Int\n\n  drop(!@)\n    print("drop", @n)', 'other.D(n: 1)', '  a = MK\n  b = MK\n  print(a == b)'),
    'float_key':  ('pub obj D\n  pub n: Float', 'other.D(n: 1.5)', '  m: Map[W, Int] = Map()\n  !m.put(MK, 1)\n  print(m.len)'),
    'handle':     ('pub obj D\n  pub n: *Cell[Int]', 'other.D(n: *Cell(1))', '  k = MK\n  t = far(<k)&\n  print(>t)'),
    'callable':   ('pub obj D\n  pub f: *fun(Int) -> Int', 'other.D(f: *|n: Int| n * 2)', '  k = MK\n  print(k)'),
    'cell':       ('pub obj D\n  pub n: Cell[Int]', 'other.D(n: Cell(1))', '  k = MK\n  use_it(?k)'),
}
HOLDS = {  # how G of `other` holds the leaf: its declaration, its type at main, and its value
    'field':    ('pub obj G\n  pub d: D', 'other.G', 'other.G(d: L)'),
    'generic':  ('pub obj G[T]\n  pub t: T\n  pub d: D', 'other.G[Int]', 'other.G(t: 1, d: L)'),
    'argument': ('pub obj G[T]\n  pub t: T', 'other.G[other.D]', 'other.G(t: L)'),
    'optional': ('pub obj G[T]\n  pub t: T\n  pub d: D?', 'other.G[Int]', 'other.G(t: 1, d: L)'),
    'box':      ('pub obj G[T]\n  pub t: T\n  pub d: ^D', 'other.G[Int]', 'other.G(t: 1, d: ^L)'),
    'variant':  ('pub enum G[T]\n  none_\n  one(t: T, d: D)', 'other.G[Int]', 'other.G.one(t: 1, d: L)'),
    'deep':     ('pub obj I[T]\n  pub t: T\n  pub d: D\n\npub obj G[T]\n  pub i: I[T]', 'other.G[Int]', 'other.G(i: other.I(t: 1, d: L))'),
}
KEEPS = {  # what of main holds a G
    'object':  ('obj W\n  g: G', 'W', 'W(g: V)'),
    'generic': ('obj H[T]\n  t: T\n  g: G', 'H[Int]', 'H(t: 1, g: V)'),
    'variant': ('enum W\n  empty\n  one(g: G)', 'W', 'W.one(g: V)'),
    'second':  ('obj X\n  n: Int\n\nobj W\n  x: X\n  g: G', 'W', 'W(x: X(n: 1), g: V)'),
    'none':    ('', 'G', 'V'),
}
RIGHT = {'views_ok', 'plain', 'equal', 'handle', 'callable'}
def right(name):
    leaf, hold, _ = name.split('/')[1].split('.')
    return leaf in RIGHT and not (hold == 'box' and leaf in ('plain', 'equal'))
def grid():
    for l, (leaf, made, body) in LEAVES.items():
        for h, (holder, gty, gv) in HOLDS.items():
            for k, (keep, wty, wv) in KEEPS.items():
                word = lambda t, w, by: re.sub(rf'(?<![\w.]){w}(?![\w(])', lambda _: by, t)
                v = word(gv, 'L', made); mk = word(wv, 'V', v); ty = word(wty, 'G', gty)
                b = word(word(body, 'MK', mk), 'W', ty); parts = ['use other']
                if keep: parts.append(word(keep, 'G', gty))
                if 'use_it' in b: parts.append(f'sub use_it(x: ?{ty})\n  print("used")')
                if 'far(' in b: parts.append(f'fun far(x: {ty}) -> Int\n  1')
                yield f'grid/{l}.{h}.{k}', {'main.rig': '\n\n'.join(parts + ['sub main()\n' + b]) + '\n', 'other.rig': leaf + '\n\n' + holder + '\n'}

# The grid of bounds: a type gives two or three APIs that each `tell`, and
# each way of a call prints which one it reached.
EXPECTED = {}
CALLS = {  # how `by` calls the method: its lines
    'direct':  '  x.go(m)',
    'named':   '  Go.go(x, m)',
    'task':    '  t = x.go(m)&\n  >t',
    'closure': '  f = |?x, ?m| x.go(m)\n  f()',
    'default': '  x.twice(m)',
}
GIVES = {  # who gives the method: the type, its header, and an addition
    'own':     ('obj P: Go\n  z: Int\n\nGO', '?P(z: 1)'),
    'added':   ('add Bool: Go\nGO', '?true'),
    'generic': ('obj P[T]: Go\n  z: T\n\nGO', '?P[Int](z: 1)'),
    'default': ('obj P: Go\n  z: Int', '?P(z: 1)'),
}
def bounds_grid():
    for n, shape, by, who in itertools.product((2, 3), ('flat', 'joined', 'modules', 'plain', 'type'), CALLS, GIVES):
        names = ['Mk', 'Mj', 'Mi'][:n]; files = {}; uses = apis = more = ''
        tells = [f'{a}.tell(m)' for a in names]; top = ' + '.join(names); sig = back = f'M: {top}'
        if shape == 'modules':  # each module has an API of one name
            uses = ''.join(f'use m{i}\n' for i in range(n)) + '\n'
            tells = [f'm{i}.Mk.tell(m)' for i in range(n)]; sig = back = 'M: ' + ' + '.join(f'm{i}.Mk' for i in range(n))
            for i, a in enumerate(names): files[f'm{i}.rig'] = f'pub api Mk\n  fun tell(?@) -> Static\n\nadd Int: Mk\n  fun tell(?@) -> Static\n    "{a}"\n'
        elif shape == 'joined':  # equal bounds, one naming what the other reaches
            tells = [f'm.tell{i}()' for i in range(n)]; sig = 'M: Both'; back = f'M: Both + {top}'
            apis = ''.join(f'api {a}\n  fun tell{i}(?@) -> Static\n\n' for i, a in enumerate(names)) + f'api Both: {top}\n  fun other(?@) -> Int\n\nadd Int: Both\n' + ''.join(f'  fun tell{i}(?@) -> Static\n    "{a}"\n\n' for i, a in enumerate(names)) + '  fun other(?@) -> Int\n    1\n\n'
        else:
            item = shape == 'plain'
            for i, a in enumerate(names):
                apis += f'api {a}\n' + ('  type Item\n\n  fun make(?@) -> Item from @\n\n' if item else '') + '  fun tell(?@) -> Static\n\n'
                more += f'add Int: {a}\n' + (f'  fun make(?@) -> {"Int" if i else "String"}\n    {"7" if i else 'String("a text that lives in the heap ", 3)'}\n\n' if item else '') + f'  fun tell(?@) -> Static\n    "{a}"\n\n'
                if item: more += f'fun ask{i}[N: {a}](n: ?N) -> Static\n  v = n.make()\n  if $plain(N.Item)\n    a = v\n    b = v\n    _ = ?a\n    _ = ?b\n    return "plain"\n  "owns"\n\n'
        body = f'  sub go[{back}](?@, m: ?M)\n    print({", ".join(tells)})\n'; said = ' '.join(names) + '\n'
        if shape == 'plain': body += f'    print({", ".join(f"ask{i}(m)" for i in range(n))})\n'; said += ' '.join(['owns'] + ['plain'] * (n - 1)) + '\n'
        if shape == 'type': more += f'obj Q[{sig}]\n  m: ?M\n\n  fun first(?@) -> Static\n    Mk.tell(@m)\n\n'; body += '    q = Q[M](m: m)\n    print(q.first())\n'; said += 'Mk\n'
        # A default asks what its API's method asks, so both do.
        asks = ''.join(f'    _ = ask{i}(m)\n' for i in range(n)) if shape == 'plain' else ''
        own = body if who == 'default' or not asks else f'  sub go[{sig}](?@, m: ?M)\n{asks}'
        go = f'api Go\n{own if who == "default" or asks else f"  sub go[{sig}](?@, m: ?M)" + chr(10)}\n  sub twice[{back}](?@, m: ?M)\n    @go(m)\n\n'
        decl, x = GIVES[who]
        files['main.rig'] = uses + apis + more + go + decl.replace('GO', body).rstrip('\n') + f'\n\nsub by[X: Go, {sig}](x: ?X, m: ?M)\n{CALLS[by]}\n\nsub main()\n  n = 5\n  by({x}, ?n)\n'
        name = f'grid/bounds/{n}.{shape}.{by}.{who}'; EXPECTED[name] = said
        yield name, files

def programs(tree):
    for r, ds, fs in os.walk(tree):
        ds.sort()
        if 'main.rig' in fs:
            ds[:] = []; yield os.path.relpath(r, tree), r
        else:
            for f in sorted(fs):
                if f.endswith('.rig'): yield os.path.relpath(os.path.join(r, f), tree), os.path.join(r, f)

def self_test():
    """Compilers with one fault each, which the one kind of copy named must show, and fair ones, which none may."""
    tmp = tempfile.mkdtemp(prefix='order-self-')
    try:
        tree = os.path.join(tmp, 'tree'); os.makedirs(tree + '/two'); rig = os.path.join(tmp, 'rig'); known = os.path.join(tmp, 'known')
        open(tree + '/one.rig', 'w').write('obj A\n  n: Int\n\n# of b\nfun b() -> Int\n  1\n\nsub main()\n  print(b())\n')
        open(tree + '/two/lib.rig', 'w').write('pub obj G\n  pub n: Int\n'); open(tree + '/two/main.rig', 'w').write('use lib\n\nobj W\n  g: lib.G\n\nsub main()\n  print(1)\n')
        open(tree + '/three.rig', 'w').write('api Ma\n  fun a(?@) -> Int\n\napi Mb\n  fun b(?@) -> Int\n\nfun f[M: Ma + Mb](m: ?M) -> Int\n  m.a()\n\nfun g[M: Ma + Mb](m: ?M) -> Int\n  f(m)\n\nsub main()\n  print(1)\n')
        def tool(script, kinds, listed='', only='', grid=False, part='1/1'):
            """How the whole tool ends on `script` as the compiler."""
            open(rig, 'w').write('#!/bin/bash\n' + script + '\n'); os.chmod(rig, 0o755); open(known, 'w').write(listed)
            if grid:
                a = argparse.Namespace(rig=rig, kinds=['T'], most=12, seeds=2, seed=0, split='0/1', run='0/1', timeout=30, tmp=tmp)
                return [n for n, fs in grid_reads() if not one((n, fs, a))[4]]
            p = subprocess.run([sys.executable, os.path.abspath(__file__), '--rig', rig, '--tree', tree, '-j', '1', '--kinds', kinds, '--known', known, '--tmp', tmp, '--only', only, '--part', part], capture_output=True, text=True)
            if p.returncode not in (0, 1) or 'order-diff: ' not in p.stdout: sys.exit(f'order-diff: self-test: {script!r}: {p.stdout}{p.stderr}')
            return p.returncode == 1
        at = lambda what: f'$(grep -n "{what}" "$2" | head -1 | cut -d: -f1)'
        where = f'n={at("^sub main")}; echo "$2:$n:1: error: at main, line $n" >&2; exit 1'
        counts = '[ -f lib.rig ] && [ $(grep -c "^obj" main.rig) = $(grep -c "obj" lib.rig) ] && exit 0; [ -f lib.rig ] && exit 1; exit 0'
        order = f'grep -q "^fun b" "$2" && [ {at("^sub main")} -lt {at("^fun b")} ] && exit 1; exit 0'
        says = f'grep -q "^fun b" "$2" && [ {at("^sub main")} -lt {at("^fun b")} ] && echo "error: b stands late" >&2; exit 1'
        bound = 'grep -q "^api Ma" "$2" && { n=$(grep -n "M: Mb + Ma" "$2" | wc -l); '
        turns = bound + '[ $n = 1 ] && exit 1; }; exit 0'
        prints = bound + '[ $1 = run ] && echo $n; }; exit 0'
        quotes = 'grep -q "^api Ma" "$2" && { echo "$2:7:$(($(grep -c "Mb + Ma" "$2") + 1)): error: write $(grep -o "M: M. + M." "$2" | head -1)" >&2; exit 1; }; exit 0'
        adds = 'grep -q "^api " "$2" && exit 1; exit 0'
        cases = [('counts types', counts, 'T', '', True), ('hangs on the order', order, 'R', '', True), ('refuses beside an API', adds, 'U', '', True),
                 ('names a line of the copy', where.replace('line $n', 'number $n'), 'T', '', True),
                 ('says more in one order', says, 'R', '', True), ('says more in one order, listed', says, 'R', 'one.rig\tR\tlisted\n', False),
                 ('hangs on the order, listed', order, 'R', 'one.rig\tR\tlisted\n', True),
                 ('refuses two orders of bounds that differ', turns, 'B', '', True), ('runs by the order of bounds', prints, 'B', '', True),
                 ('quotes the bounds, fair', quotes, 'B', '', False),
                 ('crashes', 'kill -SEGV $$', 'T,R,U,B', '', True), ('ends as no compiler does', 'exit 7', 'T,R,U,B', '', True),
                 ('refuses, fair', where, 'T,R,U', '', False), ('accepts, fair', 'exit 0', 'T,R,U,B', '', False)]
        for what, script, kinds, listed, want in cases:
            if tool(script, kinds, listed) != want: sys.exit(f'order-diff: self-test: a compiler that {what} should {"" if want else "not "}be flagged by {kinds}')
        # Of three parts, each has one of the three programs, and shows the fault that program shows.
        for what, script, kinds, at in (('hangs on the order', order, 'R', 1), ('refuses two orders of bounds that differ', turns, 'B', 2), ('counts types', counts, 'T', 3)):
            told = [k for k in (1, 2, 3) if tool(script, kinds, part=f'{k}/3')]
            if told != [at]: sys.exit(f'order-diff: self-test: a compiler that {what} should be flagged by part {at} of 3 alone, not by {told}')
        # The compiler that counts types, by the grid's own files.
        for n in tool(counts.replace('lib.rig', 'other.rig'), 'T', grid=True): sys.exit(f'order-diff: self-test: {n} should be flagged')
        print('order-diff: self-test ok')
    finally: shutil.rmtree(tmp, ignore_errors=True)

def grid_reads():
    return [(n, fs) for n, fs in grid() if n.startswith('grid/drop_reads.')]

def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    ap = argparse.ArgumentParser(); add = ap.add_argument
    add('--rig', default=os.path.join(root, 'bin/rig')); add('--tree', default=os.environ.get('RIG_TESTS') or os.path.join(root, '.zig-cache/rig-tests/tree'))
    add('-j', type=int, default=4); add('--sample', default='1/1'); add('--modules', default='1/1'); add('--only', default=''); add('--kinds', default='T,R,U,B'); add('--most', type=int, default=12)
    add('--seeds', type=int, default=2); add('--seed', type=int, default=0); add('--split', default='0/1'); add('--grid', nargs='?', const='1/1'); add('--bounds'); add('--cuts', type=int, default=6); add('--moved-floor', type=int, default=0); add('--split-floor', type=int, default=0); add('--run', default='0/1'); add('--known', default=os.path.join(root, 'test/order-known'))
    add('--floor', type=int, default=0); add('--out'); add('--timeout', type=int, default=60); add('--tmp'); add('--self-test', action='store_true'); add('--part', default='1/1'); add('--list', action='store_true')
    a = ap.parse_args()
    if a.self_test: return self_test()
    list(bounds_grid())
    a.kinds = a.kinds.split(','); a.rig = os.path.abspath(a.rig); known = {}
    if os.path.exists(a.known):
        for l in open(a.known):
            if l.strip() and not l.startswith('#'):
                p, k, why = l.rstrip('\n').split('\t'); known[p] = set(k.split(','))
    jobs = [(n, p, a) for n, p in programs(os.path.abspath(a.tree)) if re.search(a.only, n) and (pick(n, a.modules if os.path.isdir(p) else a.sample) or n in known)]
    if a.grid and 'B' in a.kinds: jobs += [(n, fs, argparse.Namespace(**{**vars(a), 'kinds': ['B']})) for n, fs in bounds_grid() if re.search(a.only, n) and pick(n, a.bounds or a.grid)]
    if a.grid and a.kinds != ['B']: jobs += [(n, fs, a) for n, fs in grid() if re.search(a.only, n) and (pick(n, a.grid) or n.startswith('grid/drop_reads.'))]
    part, parts = map(int, a.part.split('/'))
    if not 1 <= part <= parts: ap.error(f'--part {a.part}: no such part')
    jobs = jobs[part - 1::parts]
    if a.list: return print('\n'.join(n for n, _, _ in jobs))
    kinds = collections.Counter(); copies = ran = bad = halves = shuffled = 0; seen = collections.defaultdict(set); out = open(a.out, 'w') if a.out else None
    verdicts = {}
    with mp.Pool(a.j) as pool:
        for name, kind, n, r, diffs, h, s in pool.imap_unordered(one, jobs, chunksize=4):
            kinds[kind] += 1; verdicts.update({name: kind} if name.startswith('grid/') else {}); copies += n; ran += r; halves += h; shuffled += s
            if kind.startswith('ended '): bad += 1; print(f'{name}: `rig check` {kind}, which is no verdict')
            for x in diffs:
                if out: out.write(json.dumps(x, ensure_ascii=False) + '\n')
                k = x['variant'][0]; seen[name].add(k)
                if k in known.get(name, ()) and x['rc'][0] == x['rc'][1]: continue
                bad += 1
                if bad <= 40:
                    print(f"{name}: {x['variant']}: `rig check` ended {x['rc'][0]}, now {x['rc'][1]}")
                    for s, ms in (('-', x['lost']), ('+', x['new'])):
                        for m in ms: print(f'  {s} {m[:300]}')
    names = {n for n, _, _ in jobs}
    for n, v in sorted(verdicts.items()):
        if v != ('accepted' if n in EXPECTED or right(n) else 'refused'): bad += 1; print(f'{n}: {v}, and should not be')
    for p, ks in known.items():
        for k in sorted(ks & set(a.kinds)):
            if p in names and k not in seen[p]: bad += 1; print(f'{p}: listed in {os.path.relpath(a.known, root)} for {k}, and no longer differs: delete it')
    judged = kinds['accepted'] + kinds['refused']
    print(f"order-diff: {judged} programs ({', '.join(f'{v} {k}' for k, v in sorted(kinds.items()))}), {shuffled} with declarations moved, {halves} cuts in two, {copies} changed copies checked, {ran} programs run; {bad} not listed or stale")
    if judged < a.floor: bad += 1; print(f'order-diff: fewer than {a.floor} programs judged')
    if shuffled < a.moved_floor: bad += 1; print(f'order-diff: fewer than {a.moved_floor} programs with declarations moved')
    if halves < a.split_floor: bad += 1; print(f'order-diff: fewer than {a.split_floor} cuts')
    sys.exit(1 if bad else 0)

if __name__ == '__main__': main()
