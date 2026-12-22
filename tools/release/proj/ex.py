#!/usr/bin/env python3
"""ex.py ROOT OUT BASE HEAD: check+emit every .rig under ROOT/examples and ROOT/bench with base and head
(the rule on and off are compared by test/cli/projection_emit.sh, on a self-check build: a release rig has no off mode)"""
import sys, os, subprocess, hashlib, glob, tempfile
root, out, B, H = sys.argv[1:5]
files = sorted(glob.glob(root + '/examples/**/*.rig', recursive=True) + glob.glob(root + '/bench/**/*.rig', recursive=True))
arms = [('base', B), ('head', H)]
d = tempfile.mkdtemp(prefix='projex-'); res = {}
with open(out, 'w') as fo:
    for f in files:
        rel = os.path.relpath(f, root)
        for a, b in arms:
            env = {**os.environ, 'RIG_OUT_DIR': d + '/o', 'RIG_NO_CPUQ': '1', 'RIG_NO_CRASH_REPORT': '1'}
            c = subprocess.run([b, 'check', f], capture_output=True, text=True, errors='replace', env=env, cwd=root)
            e = subprocess.run([b, 'emit', f], capture_output=True, text=True, errors='replace', env=env, cwd=root)
            h = hashlib.sha256(e.stdout.encode()).hexdigest()[:16]
            res[rel, a] = (c.returncode, e.returncode, h)
            fo.write(f'{rel} {a} check {c.returncode} emit {e.returncode} {h}\n'); fo.flush()
n = len(files); cv = ev = 0
for f in files:
    rel = os.path.relpath(f, root)
    b, h = res[rel, 'base'], res[rel, 'head']
    if b[0] != h[0]: cv += 1; print('CHECK VERDICT CHANGE', rel, b[0], '->', h[0])
    if b[0] == h[0] and b[1:] != h[1:]: ev += 1; print('EMIT DIFF base/head', rel)
print(f'programs {n}; check verdict changes {cv}; emit diffs base/head {ev}')
