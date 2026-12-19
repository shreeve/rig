#!/usr/bin/env python3
"""zig.py CORPUS.jsonl RESULTS OUT BIN: spec item 4. For each equiv pair (a bare row and its `?` twin) that BIN accepts both of,
compare their Zig -> OUT.KKK, a JSON line each: [id, twin, {"debug": same?, "rel": same?, "rel_emit": same?}, {arm: first
differing lines}]. Shards by RIPSAW_INDEX of RIPSAW_COUNT, which Ripsaw sets; run it through Ripsaw:
ripsaw run -l rig:proj -n N -t 60m -- python3 zig.py ....
RESULTS: chk.py's output for BIN (a build with
the rule on).

- debug: `rig emit` stdout (the root module, place marks taken out), comments stripped, as before.
- rel: the real release Zig. `rig emit --release` is a usage error ("`--release` applies to run, build, and test"), so
  the old arm compared two copies of that error and was vacuous (fixed 12-15, dropviews.md). Now `rig build --release`
  writes its whole package to RIG_OUT_DIR before it calls Zig; ZIG is a stand-in that fails `build-exe`/`build-obj`/
  `run`/`test` (and passes anything else, `zig env`, to the real zig), so nothing compiles. Every file of the package
  but the runtime (rig/), byte for byte, no comment stripping: the modules, __rig_errors.zig, __rig_symbols.zig.
- rel_emit: the bare row's release root module (__rig_main.zig) equals its `rig emit` stdout byte for byte. The only
  emit input a release build changes is `places` (main.zig emitPackage: `.places = mode == .debug`), which adds the
  place marks that placeSites takes out and the site table writePackage appends; release builds are never split.
"""
import sys, os, json, subprocess, re, tempfile, shutil
MIN_PAIRS = 1  # a shard of the 34,370 pairs is never empty: 0 pairs means RESULTS or the slicing is wrong
corpus, res, out, b = sys.argv[1:5]; k = int(os.environ.get('RIPSAW_INDEX', 1)) - 1; n = int(os.environ.get('RIPSAW_COUNT', 1))
if not (os.path.isfile(b) and os.access(b, os.X_OK)): sys.exit(f'zig.py: {b} is not an executable')
V = {}
for l in open(res):
    i, e = json.loads(l); V[i] = e
R = {}; pairs = []
for l in open(corpus):
    r = json.loads(l); R[r['id']] = r
for r in R.values():
    t = r.get('twin')
    if t and r.get('equiv') and V.get(r['id']) == [] and V.get(t) == []: pairs.append((r['id'], t))
pairs = sorted(pairs)[k::n]
if len(pairs) < MIN_PAIRS: sys.exit(f'zig.py: {len(pairs)} pairs in shard {k + 1} of {n}, under {MIN_PAIRS}')
d = tempfile.mkdtemp(prefix='projzig-')
fake = d + '/fakezig'
with open(fake, 'w') as f:
    f.write('#!/bin/sh\ncase "$1" in\n  build-exe|build-obj|build-lib|run|test) exit 3 ;;\nesac\nexec %s "$@"\n' % (shutil.which('zig') or 'zig'))
os.chmod(fake, 0o755)
base = {**os.environ, 'RIG_NO_CPUQ': '1', 'RIG_NO_CRASH_REPORT': '1'}
for v in ('RIG_STD', 'RIG_BUILD_STORE', 'ZIG'): base.pop(v, None)


def emit(src):
    """Debug: `rig emit` stdout, comments stripped."""
    open(d + '/p.rig', 'w').write(src)
    shutil.rmtree(d + '/o', ignore_errors=True)
    p = subprocess.run([b, 'emit', d + '/p.rig'], capture_output=True, text=True, errors='replace', env={**base, 'RIG_OUT_DIR': d + '/o'})
    if p.returncode != 0: return 'EMIT ' + p.stderr[:300], None
    return '\n'.join(re.sub(r'\s*//.*', '', x) for x in p.stdout.split('\n')), p.stdout


def release(src):
    """Release: the package `rig build --release` writes, but the runtime, as one text (each file named)."""
    open(d + '/p.rig', 'w').write(src)
    shutil.rmtree(d + '/r', ignore_errors=True)
    p = subprocess.run([b, 'build', '--release', '-o', d + '/bin', d + '/p.rig'], capture_output=True, text=True, errors='replace',
                       env={**base, 'RIG_OUT_DIR': d + '/r', 'ZIG': fake})
    if not os.path.isfile(d + '/r/__rig_main.zig'): return 'BUILD ' + p.stderr[:300], None
    parts, root = [], None
    for dp, dirs, names in os.walk(d + '/r'):
        dirs[:] = sorted(x for x in dirs if not (dp == d + '/r' and x == 'rig'))
        for nm in sorted(names):
            path = os.path.join(dp, nm); rel = os.path.relpath(path, d + '/r')
            if rel == 'bin': continue
            data = open(path, 'rb').read().decode('utf-8', 'replace')
            if rel == '__rig_main.zig': root = data
            parts.append('==== ' + rel + '\n' + data)
    return '\n'.join(parts), root


def first(x, y):
    return next(([p.strip(), q.strip()] for p, q in zip(x.split('\n'), y.split('\n')) if p != q), ['length'])


try:
    with open(f'{out}.{k:03d}.tmp', 'w') as fo:
        for a, t in pairs:
            same = {}; diff = {}
            (x, xraw), (y, _) = emit(R[a]['src']), emit(R[t]['src'])
            same['debug'] = x == y
            if x != y: diff['debug'] = first(x, y)
            (x, xroot), (y, _) = release(R[a]['src']), release(R[t]['src'])
            same['rel'] = x == y and not x.startswith('BUILD ')
            if not same['rel']: diff['rel'] = first(x, y) if x != y else ['both: ' + x[:200]]
            same['rel_emit'] = xroot is not None and xroot == xraw
            if not same['rel_emit']: diff['rel_emit'] = first(xroot or '', xraw or '')
            fo.write(json.dumps([a, t, same, diff]) + '\n')
    os.rename(f'{out}.{k:03d}.tmp', f'{out}.{k:03d}')
finally: shutil.rmtree(d, ignore_errors=True)
