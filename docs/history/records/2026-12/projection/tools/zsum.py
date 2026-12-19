#!/usr/bin/env python3
"""zsum.py ZIG.res: zig.py's results: pairs, same debug, same release, release root == emit stdout, the differing ones."""
import sys, json
n = sd = sr = se = 0; bad = []
for l in open(sys.argv[1]):
    a = json.loads(l); n += 1; s = a[2]; sd += bool(s.get('debug')); sr += bool(s.get('rel')); se += bool(s.get('rel_emit'))
    if not (s.get('debug') and s.get('rel') and s.get('rel_emit')): bad.append(a)
MIN_PAIRS = 1  # 0 pairs means ZIG.res is empty
if n < MIN_PAIRS: sys.exit(f'zsum.py: {n} pairs in {sys.argv[1]}, under {MIN_PAIRS}')
print(f'pairs {n} same-debug {sd} same-release {sr} release-root==emit {se}')
for a in sorted(bad, key=lambda a: (a[2].get('rel', False), a[0])):
    print('DIFF', a[0], a[1], json.dumps(a[2]), json.dumps(a[3])[:400])
